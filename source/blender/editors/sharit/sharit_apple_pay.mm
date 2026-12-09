/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * SHARiT's Apple Pay donations (only with `WITH_SHARIT_APPLE_PAY`): the payment request, the
 * Apple Pay sheet (`PKPaymentAuthorizationController`) and the hand-over of its token to
 * SHARiT's donation handler (`tools/sharit/donate_server/handler.mjs`), which makes the Stripe
 * charge. PassKit only: no Stripe SDK, no keys in the app.
 *
 * Apple's PassKit (`PKPaymentAuthorizationController.h`, `PKPaymentRequest.h`): the request
 * names the merchant ID, the country, the currency, the networks taken and the merchant's
 * capabilities (3-D Secure, `PKMerchantCapability3DS`, which every request must include); the
 * summary's last item is the total, named for whom it is paid. On authorization the delegate
 * gets the payment and answers with a `PKPaymentAuthorizationResult` (success or failure, shown
 * in Apple's sheet); the sheet is dismissed in `paymentAuthorizationControllerDidFinish:`.
 */

#import <Foundation/Foundation.h>
#import <PassKit/PassKit.h>
#import <UIKit/UIKit.h>

#include <cmath>
#include <string>

#include "BLI_sharit_support.hh"
#include "BKE_context.hh"
#include "BKE_report.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "ED_sharit_apple_pay.hh"

#include "sharit_apple_pay.hh"
#include "sharit_apple_pay_config.hh"

namespace blender::ed::sharit::apple_pay {

/** Bench stand-ins (only with `WITH_SHARIT_APPLE_PAY_BENCH`, never in an iPad build): see
 * `sharit_apple_pay.hh`. Without it they are constants that change nothing. */
#ifdef WITH_SHARIT_APPLE_PAY_BENCH
static int g_can_pay_override = -1;
static std::string g_merchant_id_override;
static std::string g_server_url_override;
static std::string g_payee_override;
static bool g_overrides = false;
#else
static constexpr int g_can_pay_override = -1;
static const std::string g_merchant_id_override;
static const std::string g_server_url_override;
static const std::string g_payee_override;
static constexpr bool g_overrides = false;
#endif

static NSString *merchant_id()
{
  return @(g_overrides ? g_merchant_id_override.c_str() : k_merchant_id);
}

static NSString *server_url()
{
  return @(g_overrides ? g_server_url_override.c_str() : k_server_url);
}

static NSString *payee()
{
  return @(g_overrides ? g_payee_override.c_str() : k_payee);
}

static NSArray<PKPaymentNetwork> *networks()
{
  return @[ PKPaymentNetworkVisa, PKPaymentNetworkMasterCard, PKPaymentNetworkAmex,
            PKPaymentNetworkDiscover ];
}

bool configured()
{
  return merchant_id().length > 0 && server_url().length > 0 && payee().length > 0;
}

bool available()
{
  if (!configured()) {
    return false;
  }
  if (g_can_pay_override >= 0) {
    return g_can_pay_override != 0;
  }
  return [PKPaymentAuthorizationController canMakePaymentsUsingNetworks:networks()
                                                           capabilities:PKMerchantCapability3DS];
}

bool amount_allowed(const int cents)
{
  return cents >= k_custom_min_cents && cents <= k_custom_max_cents;
}

static PKPaymentRequest *request_for(const int cents)
{
  PKPaymentRequest *request = [[PKPaymentRequest alloc] init];
  request.merchantIdentifier = merchant_id();
  request.countryCode = @(k_country);
  request.currencyCode = @(k_currency);
  request.supportedNetworks = networks();
  request.merchantCapabilities = PKMerchantCapability3DS;
  NSDecimalNumber *amount = [NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)cents
                                                              exponent:-2
                                                            isNegative:NO];
  request.paymentSummaryItems = @[ [PKPaymentSummaryItem
      summaryItemWithLabel:[@SHARIT_SUPPORT_SUMMARY_PREFIX stringByAppendingString:payee()]
                    amount:amount] ];
  return request;
}

/** The JSON the handler reads (`handler.mjs`): the token as Stripe's iOS SDK names its fields
 * (`STPAPIClient+ApplePay.swift`, `stp_tokenParameters`), the amount in cents and the currency. */
static NSData *post_body(PKPayment *payment, const int cents)
{
  NSString *token = [[NSString alloc] initWithData:payment.token.paymentData
                                          encoding:NSUTF8StringEncoding] ?: @"";
  NSMutableDictionary *body = [@{
    @"pk_token" : token,
    @"amount" : @(cents),
    @"currency" : [@(k_currency) lowercaseString],
  } mutableCopy];
  if (payment.token.paymentMethod.displayName) {
    body[@"pk_token_instrument_name"] = payment.token.paymentMethod.displayName;
  }
  if (payment.token.paymentMethod.network) {
    body[@"pk_token_payment_network"] = payment.token.paymentMethod.network;
  }
  if (payment.token.transactionIdentifier.length > 0) {
    body[@"pk_token_transaction_id"] = payment.token.transactionIdentifier;
  }
  return [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
}

}  // namespace blender::ed::sharit::apple_pay

using namespace blender::ed::sharit::apple_pay;

/** The Apple Pay sheet's delegate: one donation. It keeps itself (and its controller) alive
 * until the sheet has finished. */
@interface SHApplePayDonation : NSObject <PKPaymentAuthorizationControllerDelegate>
@property(nonatomic) int cents;
@property(nonatomic, strong) PKPaymentAuthorizationController *controller;
@property(nonatomic, strong) SHApplePayDonation *keepAlive;
@property(nonatomic, copy) void (^finished)(bool paid);
@property(nonatomic) bool paid;
@end

@implementation SHApplePayDonation

- (void)paymentAuthorizationController:(PKPaymentAuthorizationController *)controller
                   didAuthorizePayment:(PKPayment *)payment
                               handler:(void (^)(PKPaymentAuthorizationResult *))completion
{
  NSURL *url = [NSURL URLWithString:server_url()];
  if (url == nil) {
    completion([[PKPaymentAuthorizationResult alloc]
        initWithStatus:PKPaymentAuthorizationStatusFailure
                errors:nil]);
    return;
  }
  NSMutableURLRequest *post = [NSMutableURLRequest requestWithURL:url];
  post.HTTPMethod = @"POST";
  post.timeoutInterval = 30.0;
  [post setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  post.HTTPBody = post_body(payment, self.cents);
  __weak SHApplePayDonation *weak_self = self;
  [[NSURLSession.sharedSession
      dataTaskWithRequest:post
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
          NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ?
                                 ((NSHTTPURLResponse *)response).statusCode :
                                 0;
          NSDictionary *answer = data ? [NSJSONSerialization JSONObjectWithData:data
                                                                        options:0
                                                                          error:nil] :
                                        nil;
          const bool paid = error == nil && status == 200 &&
                            [answer isKindOfClass:NSDictionary.class] &&
                            [answer[@"status"] isEqual:@"succeeded"];
          dispatch_async(dispatch_get_main_queue(), ^{
            weak_self.paid = paid;
            completion([[PKPaymentAuthorizationResult alloc]
                initWithStatus:paid ? PKPaymentAuthorizationStatusSuccess :
                                      PKPaymentAuthorizationStatusFailure
                        errors:nil]);
          });
        }] resume];
}

- (void)paymentAuthorizationControllerDidFinish:(PKPaymentAuthorizationController *)controller
{
  [controller dismissWithCompletion:^{
    if (self.finished) {
      self.finished(self.paid);
    }
    self.controller = nil;
    self.keepAlive = nil;
  }];
}

@end

namespace blender::ed::sharit::apple_pay {

bool donate(const int cents, void (^finished)(bool paid))
{
  if (!available() || !amount_allowed(cents)) {
    return false;
  }
  SHApplePayDonation *donation = [[SHApplePayDonation alloc] init];
  donation.cents = cents;
  donation.finished = finished;
  donation.controller =
      [[PKPaymentAuthorizationController alloc] initWithPaymentRequest:request_for(cents)];
  donation.controller.delegate = donation;
  donation.keepAlive = donation;
  [donation.controller presentWithCompletion:^(BOOL shown) {
    if (!shown) {
      donation.controller = nil;
      donation.keepAlive = nil;
      if (finished) {
        finished(false);
      }
    }
  }];
  return true;
}

}  // namespace blender::ed::sharit::apple_pay

/* -------------------------------------------------------------------- */
/** \name The Apple Pay sheet (Preferences > Buy Me Coffee > "Buy Me Coffee with Apple Pay...")
 *
 * A sheet (the Human Interface Guidelines' Sheets page: a grabber, Cancel at the leading end
 * of its bar) holding the amount, the amount choice (the config's presets and Other, which
 * shows a field for a custom amount in US dollars) and, directly under the choice, Apple's own
 * button (`PKPaymentButton`, type Tip: Apple Pay's mark only on Apple's button). Its tap
 * shows Apple's sheet for that amount; when the donation is paid this sheet closes.
 * \{ */

namespace blender::ed::sharit::apple_pay {

static NSString *money(const int cents)
{
  NSNumberFormatter *f = [[NSNumberFormatter alloc] init];
  f.numberStyle = NSNumberFormatterCurrencyStyle;
  f.currencyCode = @(k_currency);
  return [f stringFromNumber:[NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)cents
                                                               exponent:-2
                                                             isNegative:NO]];
}

}  // namespace blender::ed::sharit::apple_pay

@interface SHApplePaySheet : UIViewController <UITextFieldDelegate>
@property(nonatomic, readonly) int cents;
@property(nonatomic, readonly) PKPaymentButton *payButton;
/** Taps on Apple's button that reached it (the bench reads it). */
@property(nonatomic, readonly) int payTaps;
@end

@implementation SHApplePaySheet {
  UILabel *_amount;
  UISegmentedControl *_choice;
  UITextField *_custom;
  UILabel *_range;
  int _cents;
}

- (instancetype)init
{
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    _cents = k_preset_cents[1];
    self.title = @SHARIT_SUPPORT_APPLE_PAY_LABEL;
  }
  return self;
}

- (int)cents
{
  return _cents;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemBackgroundColor;
  self.view.accessibilityIdentifier = @"applepay.sheet";
  self.navigationItem.leftBarButtonItem =
      [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                    target:self
                                                    action:@selector(sk_cancel)];
  self.navigationItem.leftBarButtonItem.accessibilityIdentifier = @"applepay.cancel";

  UILabel *intro = [[UILabel alloc] init];
  intro.text = @"Choose an amount to give to this app's development.";
  intro.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
  intro.textColor = UIColor.secondaryLabelColor;
  intro.numberOfLines = 0;
  intro.adjustsFontForContentSizeCategory = YES;

  _amount = [[UILabel alloc] init];
  _amount.font = [UIFont preferredFontForTextStyle:UIFontTextStyleLargeTitle];
  _amount.adjustsFontForContentSizeCategory = YES;
  _amount.textAlignment = NSTextAlignmentCenter;
  _amount.accessibilityIdentifier = @"applepay.amount";

  NSMutableArray<NSString *> *titles = [NSMutableArray array];
  for (const int cents : k_preset_cents) {
    [titles addObject:money(cents)];
  }
  [titles addObject:@"Other"];
  _choice = [[UISegmentedControl alloc] initWithItems:titles];
  _choice.selectedSegmentIndex = 1;
  _choice.accessibilityIdentifier = @"applepay.amounts";
  [_choice addTarget:self action:@selector(sk_chose) forControlEvents:UIControlEventValueChanged];

  _custom = [[UITextField alloc] init];
  _custom.placeholder = @"Amount in US dollars";
  _custom.keyboardType = UIKeyboardTypeDecimalPad;
  _custom.borderStyle = UITextBorderStyleRoundedRect;
  _custom.accessibilityIdentifier = @"applepay.custom";
  _custom.delegate = self;
  _custom.hidden = YES;
  [_custom addTarget:self action:@selector(sk_typed) forControlEvents:UIControlEventEditingChanged];

  _range = [[UILabel alloc] init];
  _range.text = [NSString stringWithFormat:@"From %@ to %@.", money(k_custom_min_cents),
                                           money(k_custom_max_cents)];
  _range.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  _range.textColor = UIColor.secondaryLabelColor;
  _range.adjustsFontForContentSizeCategory = YES;
  _range.hidden = YES;

  /* Tip, not Donate (the user, 12-07: "Buy Me Coffee"; Apple's Donate button is for approved
   * nonprofits, Human Interface Guidelines > Apple Pay > button types; Tip is for "a
   * gratuity", which a coffee is). */
  _payButton = [PKPaymentButton buttonWithType:PKPaymentButtonTypeTip
                                         style:PKPaymentButtonStyleAutomatic];
  _payButton.accessibilityIdentifier = @"applepay.button";
  [_payButton addTarget:self action:@selector(sk_pay) forControlEvents:UIControlEventTouchUpInside];
  [_payButton.heightAnchor constraintEqualToConstant:50.0].active = YES;

  /* The amount choice (the presets, and the custom field with its range under Other), then
   * Apple's button directly under it. */
  UIStackView *choice = [[UIStackView alloc] initWithArrangedSubviews:@[ _choice, _custom, _range ]];
  choice.axis = UILayoutConstraintAxisVertical;
  choice.spacing = 8.0;
  UIStackView *stack = [[UIStackView alloc]
      initWithArrangedSubviews:@[ intro, _amount, choice, _payButton ]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 20.0;
  [stack setCustomSpacing:16.0 afterView:choice];
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:stack];
  UILayoutGuide *g = self.view.layoutMarginsGuide;
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16.0],
    [stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
    [stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
  ]];
  [self sk_update];
}

- (void)sk_chose
{
  const NSInteger i = _choice.selectedSegmentIndex;
  const bool other = i >= NSInteger(std::size(k_preset_cents));
  _custom.hidden = !other;
  _range.hidden = !other;
  if (other) {
    [_custom becomeFirstResponder];
    [self sk_typed];
    return;
  }
  [_custom resignFirstResponder];
  _cents = k_preset_cents[i];
  [self sk_update];
}

- (void)sk_typed
{
  NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:_custom.text
                                                             locale:NSLocale.currentLocale];
  if (value == nil || [value isEqualToNumber:NSDecimalNumber.notANumber]) {
    _cents = 0;
  }
  else {
    _cents = int(std::lround(value.doubleValue * 100.0));
  }
  [self sk_update];
}

- (void)sk_update
{
  const bool ok = amount_allowed(_cents);
  _amount.text = ok ? money(_cents) : @"—";
  _payButton.enabled = ok;
  _payButton.alpha = ok ? 1.0 : 0.4;
}

- (void)sk_cancel
{
  [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)sk_pay
{
  _payTaps++;
  if (!amount_allowed(_cents)) {
    return;
  }
  [_custom resignFirstResponder];
  __weak SHApplePaySheet *weak_self = self;
  donate(_cents, ^(bool paid) {
    if (paid) {
      [weak_self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
    }
  });
}

@end

namespace blender::ed::sharit::apple_pay {

static __weak SHApplePaySheet *g_sheet = nil;

/** The view controller on top in the key window (Preferences' window in Touch, or the main
 * one), to present the sheet from. */
static UIViewController *top_controller()
{
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    UIWindow *key = ((UIWindowScene *)scene).keyWindow;
    UIViewController *top = key.rootViewController;
    while (top.presentedViewController != nil && !top.presentedViewController.isBeingDismissed) {
      top = top.presentedViewController;
    }
    if (top != nil) {
      return top;
    }
  }
  return nil;
}

static bool sheet_present()
{
  if (g_sheet != nil) {
    return true;
  }
  UIViewController *top = top_controller();
  if (top == nil) {
    return false;
  }
  SHApplePaySheet *sheet = [[SHApplePaySheet alloc] init];
  UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
  nav.modalPresentationStyle = UIModalPresentationFormSheet;
  UISheetPresentationController *presentation = nav.sheetPresentationController;
  presentation.detents = @[ UISheetPresentationControllerDetent.mediumDetent ];
  presentation.prefersGrabberVisible = YES;
  [top presentViewController:nav animated:YES completion:nil];
  g_sheet = sheet;
  return true;
}

static bool donate_poll(bContext * /*C*/)
{
  return available();
}

static wmOperatorStatus donate_exec(bContext * /*C*/, wmOperator *op)
{
  if (!sheet_present()) {
    BKE_report(op->reports, RPT_ERROR, "The Apple Pay sheet could not be shown");
    return OPERATOR_CANCELLED;
  }
  return OPERATOR_FINISHED;
}

static void SHARIT_OT_donate_apple_pay(wmOperatorType *ot)
{
  ot->name = SHARIT_SUPPORT_APPLE_PAY_LABEL;
  ot->idname = "SHARIT_OT_donate_apple_pay";
  ot->description = "Give to this app's development with Apple Pay";
  ot->exec = donate_exec;
  ot->poll = donate_poll;
}

void operatortypes()
{
  WM_operatortype_append(SHARIT_OT_donate_apple_pay);
}

}  // namespace blender::ed::sharit::apple_pay

/** \} */

#ifdef WITH_SHARIT_APPLE_PAY_BENCH

/* -------------------------------------------------------------------- */
/** \name Bench stand-ins (tests only; `_sharit_frame.apple_pay_*`)
 * \{ */

namespace blender::ed::sharit::apple_pay {

void bench_override(const int can_pay,
                    const char *merchant,
                    const char *server,
                    const char *payee)
{
  g_overrides = merchant != nullptr;
  g_merchant_id_override = merchant ? merchant : "";
  g_server_url_override = server ? server : "";
  g_payee_override = payee ? payee : "";
  g_can_pay_override = can_pay;
}

std::string bench_request_json(const int cents)
{
  PKPaymentRequest *request = request_for(cents);
  PKPaymentSummaryItem *total = request.paymentSummaryItems.lastObject;
  NSDictionary *out = @{
    @"merchant_id" : request.merchantIdentifier ?: @"",
    @"country" : request.countryCode ?: @"",
    @"currency" : request.currencyCode ?: @"",
    @"networks" : request.supportedNetworks ?: @[],
    @"three_d_secure" : @((request.merchantCapabilities & PKMerchantCapability3DS) != 0),
    @"total_label" : total.label ?: @"",
    @"total" : total.amount.stringValue ?: @"",
    /* PassKit's own answer for this device, whatever the stand-in says. */
    @"device_can_pay" : @([PKPaymentAuthorizationController
        canMakePaymentsUsingNetworks:networks()
                        capabilities:PKMerchantCapability3DS]),
    @"available" : @(available()),
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
  return std::string((const char *)data.bytes, data.length);
}

}  // namespace blender::ed::sharit::apple_pay

/** A payment as Apple's sheet would give it, for the bench: PassKit's classes have read-only
 * properties, so these subclasses answer them. */
@interface SHBenchPaymentMethod : PKPaymentMethod
@end
@implementation SHBenchPaymentMethod
- (NSString *)displayName
{
  return @"Visa 4242";
}
- (PKPaymentNetwork)network
{
  return PKPaymentNetworkVisa;
}
@end

@interface SHBenchPaymentToken : PKPaymentToken
@end
@implementation SHBenchPaymentToken
- (PKPaymentMethod *)paymentMethod
{
  return [[SHBenchPaymentMethod alloc] init];
}
- (NSString *)transactionIdentifier
{
  return @"SHARIT-BENCH-TRANSACTION";
}
- (NSData *)paymentData
{
  return [@"{\"version\":\"EC_v1\",\"data\":\"bench\"}" dataUsingEncoding:NSUTF8StringEncoding];
}
@end

@interface SHBenchPayment : PKPayment
@end
@implementation SHBenchPayment
- (PKPaymentToken *)token
{
  return [[SHBenchPaymentToken alloc] init];
}
@end

namespace blender::ed::sharit::apple_pay {

std::string bench_sheet_json()
{
  SHApplePaySheet *sheet = g_sheet;
  NSDictionary *out = @{
    @"shown" : @(sheet != nil && sheet.viewIfLoaded.window != nil),
    @"cents" : @(sheet ? sheet.cents : 0),
    @"button_type" : @"tip", /* (`PKPaymentButtonTypeTip`: the only one this file makes) */
    @"button_enabled" : @(sheet ? sheet.payButton.enabled : NO),
    @"pay_taps" : @(sheet ? sheet.payTaps : 0),
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
  return std::string((const char *)data.bytes, data.length);
}

void bench_authorize(const int cents, void (^answered)(bool success))
{
  SHApplePayDonation *donation = [[SHApplePayDonation alloc] init];
  donation.cents = cents;
  donation.keepAlive = donation;
  [donation paymentAuthorizationController:(PKPaymentAuthorizationController *_Nonnull)nil
                       didAuthorizePayment:[[SHBenchPayment alloc] init]
                                   handler:^(PKPaymentAuthorizationResult *result) {
                                     answered(result.status ==
                                              PKPaymentAuthorizationStatusSuccess);
                                     donation.keepAlive = nil;
                                   }];
}

/** \} */

}  // namespace blender::ed::sharit::apple_pay

/* For `_sharit_frame`'s bench functions (`bpy_sharit_frame.cc`, C++): plain C. */
static int g_bench_answer = -1;
static std::string g_bench_text;

extern "C" void SHARIT_apple_pay_bench_override(const int can_pay,
                                                const char *merchant,
                                                const char *server,
                                                const char *payee)
{
  blender::ed::sharit::apple_pay::bench_override(can_pay, merchant, server, payee);
}

extern "C" const char *SHARIT_apple_pay_bench_request(const int cents)
{
  g_bench_text = blender::ed::sharit::apple_pay::bench_request_json(cents);
  return g_bench_text.c_str();
}

extern "C" const char *SHARIT_apple_pay_bench_sheet()
{
  g_bench_text = blender::ed::sharit::apple_pay::bench_sheet_json();
  return g_bench_text.c_str();
}

extern "C" void SHARIT_apple_pay_bench_authorize(const int cents)
{
  g_bench_answer = -1;
  blender::ed::sharit::apple_pay::bench_authorize(cents, ^(bool success) {
    g_bench_answer = success ? 1 : 0;
  });
}

extern "C" int SHARIT_apple_pay_bench_answer()
{
  return g_bench_answer;
}

#endif /* WITH_SHARIT_APPLE_PAY_BENCH */

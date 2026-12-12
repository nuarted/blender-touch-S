/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: an operator's settings dialog as a sheet. What it holds is
 * read from Blender's own dialog by `sharit_popups.mm` (its title, its settings as rows of
 * SHARiT's panel engine on the operator's own properties, its confirm button's name); this file
 * shows it and reports Cancel or the confirm button.
 *
 * A form sheet with Cancel at the leading end of the bar and the confirm button, named by the
 * operator, at the trailing end (the Human Interface Guidelines' Sheets page: a sheet that asks
 * for input gets Cancel and a button named for what it does). A tap outside, a swipe down and
 * Esc cancel, as Esc cancels Blender's dialog; Return confirms.
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <string>

#include "sharit_internal.hh"

#import "SKPanel.h"
#import "SKTheme.h"

namespace blender::ed::sharit {

static UIWindow *g_window = nil;
static UIWindow *g_key_before = nil;
static std::string g_state;
static std::function<void()> g_confirmed;
static std::function<void()> g_cancelled;
/** -=S=- (editors, 12-09): the confirm button off (one Import with no Type chosen yet). */
static bool g_confirm_off = false;
static std::string g_confirm_name;

/** The views go (the rows first: they are bound to the operator's properties, which Blender
 * frees once the dialog is answered); neither callback runs here. */
static void views_close(const bool animated, void (^then)(void));
static void closed_by_user(const bool animated);
static bool confirm_pressed();

}  // namespace blender::ed::sharit

@interface SHSettingsSheetController : UIViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithTitle:(NSString *)title
                      confirm:(NSString *)confirm
                         rows:(void (^)(CGFloat width))rows;
/** The rows asked for at a width arrived (nil: nothing to show). */
- (void)sk_setRows:(UIView *)rows width:(CGFloat)width;
/** The rows taken down now (before the operator they are bound to is freed). */
- (void)sk_dropRows;
- (BOOL)sk_hasRows;
- (UIView *)sk_rowsView;
/** -=S=- (editors, 12-09): the rows taken down now, the sheet kept (another operator's rows come
 * with #sk_reloadWithTitle:). */
- (void)sk_clearRows;
/** A new title and the rows asked for again, for the sheet's width. */
- (void)sk_reloadWithTitle:(NSString *)title;
@end

@implementation SHSettingsSheetController {
  void (^_request_rows)(CGFloat width);
  UIScrollView *_scroll;
  UIView *_rows;
  CGFloat _rows_width;
  CGFloat _asked_width;
  BOOL _dropped;
}

- (instancetype)initWithTitle:(NSString *)title
                      confirm:(NSString *)confirm
                         rows:(void (^)(CGFloat width))rows
{
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    _request_rows = [rows copy];
    self.navigationItem.title = title;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                             target:self
                             action:@selector(sk_cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:confirm
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(sk_confirm)];
  }
  return self;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
  _scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
  _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _scroll.alwaysBounceVertical = YES;
  _scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  [self.view addSubview:_scroll];
}

/** The rows are built for the sheet's real width (and again when it changes: a rotation). */
- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  const CGFloat width = _scroll.bounds.size.width;
  if (_dropped || width < 1.0 || fabs(width - _asked_width) < 0.5) {
    return;
  }
  /* Asked of Blender's loop, where rows are built; they arrive in #sk_setRows:width:. */
  _asked_width = width;
  if (_request_rows) {
    _request_rows(width);
  }
}

- (void)sk_setRows:(UIView *)rows width:(CGFloat)width
{
  if (_dropped || fabs(width - _asked_width) >= 0.5) {
    return; /* (Closed meanwhile, or the width changed again: the newer ones are on their way.) */
  }
  [_rows removeFromSuperview];
  _rows = rows;
  _rows_width = width;
  if (_rows == nil) {
    /* Nothing to show (Blender's dialog, or the place the operator was asked in, is gone):
     * cancelled, not left as an empty sheet. */
    blender::ed::sharit::closed_by_user(false);
    return;
  }
  CGRect frame = _rows.frame;
  frame.origin = CGPointZero;
  _rows.frame = frame;
  [_scroll addSubview:_rows];
  _scroll.contentSize = CGSizeMake(width, frame.size.height);
  /* The sheet as tall as its rows, within the form sheet's own limits. */
  self.navigationController.preferredContentSize = CGSizeMake(
      540.0, MIN(MAX(frame.size.height + 24.0, 160.0), 620.0));
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [self becomeFirstResponder];
}

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

/** A hardware keyboard: Esc cancels, Return confirms (while no text field has the keys). */
- (NSArray<UIKeyCommand *> *)keyCommands
{
  return @[
    [UIKeyCommand keyCommandWithInput:UIKeyInputEscape modifierFlags:0 action:@selector(sk_cancel)],
    [UIKeyCommand keyCommandWithInput:@"\r" modifierFlags:0 action:@selector(sk_confirm)],
  ];
}

- (void)sk_dropRows
{
  _dropped = YES;
  [_rows removeFromSuperview];
  _rows = nil;
  _request_rows = nil;
}

- (void)sk_clearRows
{
  [_rows removeFromSuperview];
  _rows = nil;
}

- (void)sk_reloadWithTitle:(NSString *)title
{
  [self sk_clearRows];
  self.navigationItem.title = title;
  _asked_width = 0.0;
  [self.view setNeedsLayout];
  [self.view layoutIfNeeded];
}

- (BOOL)sk_hasRows
{
  return _rows != nil;
}

- (UIView *)sk_rowsView
{
  return _rows;
}

- (void)sk_cancel
{
  blender::ed::sharit::closed_by_user(true);
}

- (void)sk_confirm
{
  /* (A field being edited gives its text up first.) */
  [self.view endEditing:YES];
  blender::ed::sharit::confirm_pressed();
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)controller
{
  blender::ed::sharit::closed_by_user(false);
}

@end

namespace blender::ed::sharit {

static SHSettingsSheetController *sheet_controller()
{
  UINavigationController *nav = (UINavigationController *)
                                    g_window.rootViewController.presentedViewController;
  if (![nav isKindOfClass:UINavigationController.class]) {
    return nil;
  }
  return (SHSettingsSheetController *)nav.viewControllers.firstObject;
}

static void views_close(const bool animated, void (^then)(void))
{
  [sheet_controller() sk_dropRows];
  UIWindow *window = g_window;
  UIWindow *key = g_key_before;
  g_window = nil;
  g_key_before = nil;
  g_state.clear();
  void (^finish)(void) = ^{
    window.hidden = YES;
    if (key && !key.hidden) {
      [key makeKeyWindow];
    }
    if (then) {
      then();
    }
  };
  UIViewController *presented = window.rootViewController.presentedViewController;
  if (presented && !presented.isBeingDismissed) {
    [window.rootViewController dismissViewControllerAnimated:animated completion:finish];
  }
  else {
    finish();
  }
}

/** Closed without the confirm button (Cancel, a tap outside, a swipe, Esc): the cancel
 * callback, once. */
static void closed_by_user(const bool animated)
{
  if (g_window == nil) {
    return;
  }
  std::function<void()> cancelled = std::move(g_cancelled);
  g_confirmed = nullptr;
  g_cancelled = nullptr;
  views_close(animated, nil);
  if (cancelled) {
    cancelled();
  }
}

/** The confirm button: the sheet goes (its rows at once), then the confirm callback, once. */
static bool confirm_pressed()
{
  if (g_window == nil || !g_confirmed || g_confirm_off) {
    return false;
  }
  std::function<void()> confirmed = std::move(g_confirmed);
  g_confirmed = nullptr;
  g_cancelled = nullptr;
  views_close(true, ^{
    confirmed();
  });
  return true;
}

bool settings_sheet_show(const std::string &title,
                         const std::string &confirm,
                         const std::string &described,
                         std::function<void(float width)> request_rows,
                         std::function<void()> confirmed,
                         std::function<void()> cancelled)
{
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || g_window != nil ||
      scene.activationState == UISceneActivationStateBackground)
  {
    return false;
  }
  SHSettingsSheetController *controller = [[SHSettingsSheetController alloc]
      initWithTitle:[NSString stringWithUTF8String:title.c_str()] ?: @""
            confirm:[NSString stringWithUTF8String:confirm.c_str()] ?: @"OK"
               rows:^(CGFloat width) {
                 request_rows(float(width));
               }];
  UINavigationController *nav = [[UINavigationController alloc]
      initWithRootViewController:controller];
  nav.modalPresentationStyle = UIModalPresentationFormSheet;
  nav.presentationController.delegate = controller;

  UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
  window.frame = scene.coordinateSpace.bounds;
  window.backgroundColor = UIColor.clearColor;
  /* Above every window the scene shows (SHARiT's overlay window sits just above the alert
   * level). */
  CGFloat level = UIWindowLevelAlert;
  for (UIWindow *w in scene.windows) {
    if (!w.hidden) {
      level = MAX(level, w.windowLevel + 1.0);
    }
  }
  window.windowLevel = level;
  window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  window.tintColor = SKTheme.accent;
  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = UIColor.clearColor;
  window.rootViewController = root;
  for (UIWindow *w in scene.windows) {
    if (w.isKeyWindow) {
      g_key_before = w;
    }
  }
  /* The kit's controls (text fields, number pads, menus) work in this window as in SHARiT's own. */
  kit_setup((__bridge void *)window);
  [window makeKeyAndVisible];
  g_window = window;
  g_confirm_off = false;
  g_confirm_name = confirm;
  g_confirmed = std::move(confirmed);
  g_cancelled = std::move(cancelled);
  g_state = "'" + title + "', confirm '" + confirm + "', " + described;
  trace("settings sheet: %s", g_state.c_str());
  /* A turn of the run loop later: the new window's view is in place by then. */
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:nav animated:YES completion:nil];
    }
  });
  return true;
}

void settings_sheet_set_rows(void *retained_view, const float width)
{
  /* (Taken over here whatever happens next: a sheet closed meanwhile just lets it go.) */
  UIView *rows = (__bridge_transfer UIView *)retained_view;
  [sheet_controller() sk_setRows:rows width:CGFloat(width)];
}

void settings_sheet_set_confirm_enabled(const bool enabled)
{
  g_confirm_off = !enabled;
  [sheet_controller() navigationItem].rightBarButtonItem.enabled = enabled;
}

void settings_sheet_rows_clear()
{
  [sheet_controller() sk_clearRows];
}

void settings_sheet_reload(const std::string &title, const std::string &described)
{
  if (g_window == nil) {
    return;
  }
  g_state = "'" + title + "', confirm '" + g_confirm_name + "', " + described;
  trace("settings sheet: %s (reloaded)", g_state.c_str());
  [sheet_controller() sk_reloadWithTitle:[NSString stringWithUTF8String:title.c_str()] ?: @""];
}

bool settings_sheet_showing()
{
  return g_window != nil;
}

void settings_sheet_close()
{
  if (g_window == nil) {
    return;
  }
  g_confirmed = nullptr;
  g_cancelled = nullptr;
  views_close(false, nil);
}

std::string settings_sheet_dev_state()
{
  if (g_window == nil) {
    return "no settings sheet";
  }
  int above = 0;
  for (UIWindow *w in g_window.windowScene.windows) {
    if (w != g_window && !w.hidden && w.windowLevel > g_window.windowLevel) {
      above++;
    }
  }
  return "settings sheet " + g_state + (g_confirm_off ? ", confirm off" : "") +
         ([sheet_controller() sk_hasRows] ? ", rows shown" : ", NO ROWS SHOWN") +
         (above == 0 ? "; top" : "; UNDER " + std::to_string(above) + " windows FAIL") +
         (g_window.isKeyWindow ? ", key" : ", not key");
}

std::string settings_sheet_dev_labels()
{
  UIView *rows = [sheet_controller() sk_rowsView];
  if (g_window == nil || rows == nil) {
    return "no settings sheet";
  }
  /* Every shown row's label and every shown text, in order, " | " between. */
  std::string out;
  std::function<void(UIView *)> walk = [&](UIView *v) {
    if (v.hidden) {
      return;
    }
    NSString *text = nil;
    if ([v isKindOfClass:SKPropertyRow.class]) {
      text = ((SKPropertyRow *)v).label;
    }
    else if ([v isKindOfClass:UILabel.class]) {
      text = ((UILabel *)v).text;
    }
    if (text.length) {
      out += (out.empty() ? "" : " | ") + std::string(text.UTF8String);
    }
    for (UIView *sub in v.subviews) {
      walk(sub);
    }
  };
  walk(rows);
  return out.empty() ? "no rows" : out;
}

std::string settings_sheet_dev_set(const std::string &identifier, const std::string &value)
{
  UIView *rows = [sheet_controller() sk_rowsView];
  if (g_window == nil || rows == nil) {
    return "no settings sheet FAIL";
  }
  /* (The rows host itself, or inside a sheet's own stack below its rows: the Save sheet's.) */
  UIView *host = rows;
  Class host_class = NSClassFromString(@"SHPanelHost");
  if (host_class && ![host isKindOfClass:host_class]) {
    for (UIView *sub in rows.subviews) {
      if ([sub isKindOfClass:host_class]) {
        host = sub;
      }
    }
  }
  return panel_rows_dev_set((__bridge void *)host, identifier, value);
}

bool settings_sheet_dev_press(const bool confirm)
{
  if (g_window == nil) {
    return false;
  }
  if (confirm) {
    return confirm_pressed();
  }
  closed_by_user(false);
  return true;
}

}  // namespace blender::ed::sharit

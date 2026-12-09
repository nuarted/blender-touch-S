/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: a sheet of text and links over everything, for Blender's information dialogs (About:
 * the version, the legal notices, the links). What it says is read from Blender's own popup by
 * `sharit_popups.mm`; this file only shows it and reports the tap.
 *
 * A form sheet with a Close button: a tap outside, a swipe down, Close and Esc close it. The
 * text can be selected (the build's hash is something people copy). A link row says by its
 * symbol that it leaves the app.
 */

#import <UIKit/UIKit.h>

#include "WM_sharit.hh"

#include <functional>
#include <string>
#include <vector>

#include "sharit_internal.hh"

#import "SKItems.h"
#import "SKTheme.h"

namespace blender::ed::sharit {

static UIWindow *g_window = nil;
static UIWindow *g_key_before = nil;
static std::string g_state;
static std::string g_text;
static std::function<void(int id)> g_picked;
static std::function<void()> g_cancelled;

/** The views go; neither callback runs (the caller decides which, if any). */
static void views_close(const bool animated, void (^then)(void))
{
  UIWindow *window = g_window;
  UIWindow *key = g_key_before;
  g_window = nil;
  g_key_before = nil;
  g_state.clear();
  g_text.clear();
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

/** Closed without a link (Close, a tap outside, a swipe, Esc): the cancel callback, once. */
static void closed_by_user(const bool animated)
{
  if (g_window == nil) {
    return;
  }
  std::function<void()> cancelled = std::move(g_cancelled);
  g_picked = nullptr;
  g_cancelled = nullptr;
  views_close(animated, nil);
  if (cancelled) {
    cancelled();
  }
}

/** A link's row tapped: the sheet goes, then the pick callback, once. */
static bool link_picked(const int id)
{
  if (g_window == nil || !g_picked) {
    return false;
  }
  std::function<void(int id)> picked = std::move(g_picked);
  g_picked = nullptr;
  g_cancelled = nullptr;
  views_close(true, ^{
    picked(id);
  });
  return true;
}

}  // namespace blender::ed::sharit

using blender::ed::sharit::InfoSheetLink;

@interface SHInfoSheetController : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithTitle:(NSString *)title
                       marked:(BOOL)marked
                   paragraphs:(NSArray<NSString *> *)paragraphs
                        links:(const std::vector<InfoSheetLink> &)links;
@end

@implementation SHInfoSheetController {
  NSArray<NSString *> *_paragraphs;
  std::vector<InfoSheetLink> _links;
  BOOL _marked;
}

- (instancetype)initWithTitle:(NSString *)title
                       marked:(BOOL)marked
                   paragraphs:(NSArray<NSString *> *)paragraphs
                        links:(const std::vector<InfoSheetLink> &)links
{
  self = [super initWithStyle:UITableViewStyleInsetGrouped];
  if (self) {
    _paragraphs = [paragraphs copy];
    _links = links;
    _marked = marked;
    self.navigationItem.title = marked ? @"S" : title;
  }
  return self;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.navigationItem.largeTitleDisplayMode = _marked ? UINavigationItemLargeTitleDisplayModeNever :
                                                        UINavigationItemLargeTitleDisplayModeAlways;
  if (_marked) {
    /* -=S=-: the title is the S mark in its orange (as the welcome sheet's); VoiceOver "S", a
     * heading. */
    blender::WM_sharit_kit_icons();
    UIImageView *mark = [[UIImageView alloc] initWithImage:[SKIcons icon:@"SHARIT_MARK"
                                                                   size:28.0]];
    mark.contentMode = UIViewContentModeScaleAspectFit;
    mark.isAccessibilityElement = YES;
    mark.accessibilityLabel = @"S";
    mark.accessibilityTraits = UIAccessibilityTraitHeader | UIAccessibilityTraitImage;
    mark.accessibilityIdentifier = @"SHARiTInfoMark";
    [mark.heightAnchor constraintEqualToConstant:28.0].active = YES;
    [mark.widthAnchor constraintEqualToConstant:28.0].active = YES;
    self.navigationItem.titleView = mark;
  }
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                           target:self
                           action:@selector(sk_close)];
  [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"link"];
  self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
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

/** Esc on a hardware keyboard closes the sheet, as the Close button. */
- (NSArray<UIKeyCommand *> *)keyCommands
{
  return @[ [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                modifierFlags:0
                                       action:@selector(sk_close)] ];
}

- (void)sk_close
{
  blender::ed::sharit::closed_by_user(true);
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)controller
{
  blender::ed::sharit::closed_by_user(false);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return _links.empty() ? 1 : 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return section == 0 ? NSInteger(_paragraphs.count) : NSInteger(_links.size());
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)at
{
  if (at.section == 0) {
    /* A paragraph: text that can be selected and copied, in a cell of its own. */
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                   reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UITextView *text = [[UITextView alloc] init];
    text.editable = NO;
    text.scrollEnabled = NO;
    text.backgroundColor = UIColor.clearColor;
    text.textContainerInset = UIEdgeInsetsZero;
    text.textContainer.lineFragmentPadding = 0.0;
    text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    text.adjustsFontForContentSizeCategory = YES;
    text.textColor = UIColor.secondaryLabelColor;
    text.text = _paragraphs[at.row];
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:text];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
      [text.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
      [text.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
      [text.topAnchor constraintEqualToAnchor:margins.topAnchor constant:4.0],
      [text.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor constant:-4.0],
    ]];
    return cell;
  }
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"link" forIndexPath:at];
  UIListContentConfiguration *config = [UIListContentConfiguration cellConfiguration];
  config.text = [NSString stringWithUTF8String:_links[at.row].label.c_str()] ?: @"";
  config.textProperties.color = tableView.tintColor;
  cell.contentConfiguration = config;
  /* (It opens in the browser: the arrow that leaves the app.) */
  UIImageView *out = [[UIImageView alloc]
      initWithImage:[UIImage systemImageNamed:@"arrow.up.right"
                            withConfiguration:[UIImageSymbolConfiguration
                                                  configurationWithTextStyle:UIFontTextStyleFootnote]]];
  out.tintColor = UIColor.tertiaryLabelColor;
  cell.accessoryView = out;
  cell.accessibilityTraits = UIAccessibilityTraitLink;
  return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)at
{
  return at.section == 1;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)at
{
  [tableView deselectRowAtIndexPath:at animated:YES];
  if (at.section == 1 && size_t(at.row) < _links.size()) {
    blender::ed::sharit::link_picked(_links[at.row].id);
  }
}

@end

namespace blender::ed::sharit {

bool info_sheet_show(const std::string &title,
                     const bool marked,
                     const std::vector<std::string> &paragraphs,
                     const std::vector<InfoSheetLink> &links,
                     std::function<void(int id)> picked,
                     std::function<void()> cancelled)
{
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || g_window != nil ||
      scene.activationState == UISceneActivationStateBackground)
  {
    return false;
  }
  NSMutableArray<NSString *> *ns_paragraphs = [NSMutableArray array];
  for (const std::string &p : paragraphs) {
    [ns_paragraphs addObject:[NSString stringWithUTF8String:p.c_str()] ?: @""];
  }
  SHInfoSheetController *controller = [[SHInfoSheetController alloc]
      initWithTitle:[NSString stringWithUTF8String:title.c_str()] ?: @""
             marked:marked
         paragraphs:ns_paragraphs
              links:links];
  UINavigationController *nav = [[UINavigationController alloc]
      initWithRootViewController:controller];
  nav.navigationBar.prefersLargeTitles = YES;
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
  [window makeKeyAndVisible];
  g_window = window;
  g_picked = std::move(picked);
  g_cancelled = std::move(cancelled);
  g_state = "'" + title + "', " + std::to_string(paragraphs.size()) + " paragraphs, links [";
  for (size_t i = 0; i < links.size(); i++) {
    g_state += (i ? ", " : "") + links[i].label;
  }
  g_state += "]";
  g_text.clear();
  for (const std::string &p : paragraphs) {
    g_text += (g_text.empty() ? "" : " / ") + p;
  }
  for (char &c : g_text) {
    c = (c == '\n') ? '|' : c;
  }
  trace("info sheet: %s", g_state.c_str());
  /* A turn of the run loop later: the new window's view is in place by then. */
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:nav animated:YES completion:nil];
    }
  });
  return true;
}

bool info_sheet_showing()
{
  return g_window != nil;
}

void info_sheet_close()
{
  if (g_window == nil) {
    return;
  }
  g_picked = nullptr;
  g_cancelled = nullptr;
  views_close(false, nil);
}

std::string info_sheet_dev_state()
{
  if (g_window == nil) {
    return "no info sheet";
  }
  int above = 0;
  for (UIWindow *w in g_window.windowScene.windows) {
    if (w != g_window && !w.hidden && w.windowLevel > g_window.windowLevel) {
      above++;
    }
  }
  return "info sheet " + g_state +
         (above == 0 ? "; top" : "; UNDER " + std::to_string(above) + " windows FAIL") +
         (g_window.isKeyWindow ? ", key" : ", not key");
}

std::string info_sheet_dev_text()
{
  return g_window == nil ? "no info sheet" : g_text;
}

bool info_sheet_dev_cancel()
{
  if (g_window == nil) {
    return false;
  }
  closed_by_user(false);
  return true;
}

}  // namespace blender::ed::sharit

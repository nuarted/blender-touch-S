/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * -=S=- (12-06, the user's iPad test): Touch's window bar shows a small controller icon while a
 * game controller is connected (a Switch 2 Joy-Con, or one iPadOS knows); a tap shows its battery
 * in a popover, one row per connected controller.
 *
 * - The controller is the one gamepad navigation reads (#WM_gamepad_state_get, which the native
 *   interface already reads each tick, so watching it starts nothing new): looked at once a second
 *   and at once on GameController's connect and disconnect notifications (a Switch 2 controller
 *   speaks its own Bluetooth protocol and posts none: the second's look finds it).
 * - The battery is the Joy-Con's own reading (`GHOST_Switch2ControllerIOS.mm`, #BatterySampler):
 *   while the popover shows the driver is told the battery is wanted (renewed each second, as the
 *   Gamepad preferences do), so it samples at once and then each minute, and lets go when the
 *   popover closes. The same switch-back rules hold: its input comes back at once after a sample.
 * - The line is Preferences > Navigation > Gamepad's (`space_userpref.py`,
 *   `USERPREF_PT_navigation_gamepad.battery_text`): "About N%" with N the level 0-9 as a percent
 *   rounded to 10, then Charging, Charged, Plugged In, Not Charging or Low.
 * - VoiceOver says the controller and its battery: "Joy-Con, battery about 90%".
 */

#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <cmath>
#include <cstring>

#include "WM_api.hh"

#include "sharit_internal.hh"

#import "SKButton.h"
#import "SKLabel.h"
#import "SKPopover.h"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

namespace blender::ed::sharit {

/** The battery's words without "Battery: ", or nil while none was read (`battery_text` in
 * `space_userpref.py`, the same rules). */
static NSString *battery_words(const wmGamepadState &pad)
{
  if (pad.battery_lost) {
    /* Its input did not come back after a reading: never a silent dead controller. */
    return @"Reconnect the controller";
  }
  const int power = pad.power_info;
  if (power < 0) {
    /* -=S=- (12-07): a controller iPadOS knows, by its own battery (`GCController.battery`). */
    if (pad.battery_level >= 0.0f) {
      const int percent = int(std::lround(pad.battery_level * 10.0)) * 10;
      NSMutableString *text = [NSMutableString stringWithFormat:@"About %d%%", percent];
      if (pad.battery_state == 1) {
        [text appendString:@" \u00b7 Charging"];
      }
      else if (pad.battery_state == 2) {
        [text appendString:@" \u00b7 Full"];
      }
      else if (percent <= 20) {
        [text appendString:@" \u00b7 Low"];
      }
      return text;
    }
    return nil;
  }
  const int level = (power >> 2) & 0x0F;
  if (level > 9) {
    return nil;
  }
  const int percent = int(std::lround(level * 10.0 / 9.0)) * 10;
  NSMutableString *text = [NSMutableString stringWithFormat:@"About %d%%", percent];
  if (power & 0x02) {
    [text appendString:@" · Charging"];
  }
  else if (power & 0x01) {
    [text appendString:level == 9 ? @" · Charged" : @" · Plugged In, Not Charging"];
  }
  else if (percent <= 20) {
    [text appendString:@" · Low"];
  }
  return text;
}

/** Whether its level will come (a Switch 2 Joy-Con's, sampled while asked: `BatterySampler`). A
 * controller that reports none says so (the user, 12-07: "battery level not supported"). */
static bool battery_comes(const wmGamepadState &pad)
{
  NSString *name = [NSString stringWithUTF8String:pad.name] ?: @"";
  return [name rangeOfString:@"Joy-Con"].location != NSNotFound;
}

/** What the controller is called: "Joy-Con" for either Joy-Con 2, otherwise its own name. */
static NSString *pad_kind(const wmGamepadState &pad)
{
  NSString *name = [NSString stringWithUTF8String:pad.name] ?: @"";
  if ([name rangeOfString:@"Joy-Con"].location != NSNotFound) {
    return @"Joy-Con";
  }
  return name.length ? name : @"Game Controller";
}

}  // namespace blender::ed::sharit

using namespace blender;
using namespace blender::ed::sharit;

/** The button's watcher: owned by the button (an associated object), so it lives as long as the
 * window bar does. */
@interface SHGamepadStatus : NSObject
@property(nonatomic, weak) SKButton *button;
@property(nonatomic, strong) NSTimer *timer;
/** The popover's rows while it shows (nil otherwise). */
@property(nonatomic, weak) UIStackView *rows;
@end

@implementation SHGamepadStatus

- (instancetype)initWithButton:(SKButton *)button
{
  self = [super init];
  if (self) {
    _button = button;
    __weak SHGamepadStatus *weak_self = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                             repeats:YES
                                               block:^(NSTimer *) { [weak_self refresh]; }];
    for (NSNotificationName name in @[ GCControllerDidConnectNotification,
                                       GCControllerDidDisconnectNotification ])
    {
      [NSNotificationCenter.defaultCenter addObserver:self
                                             selector:@selector(controllersChanged:)
                                                 name:name
                                               object:nil];
    }
    [self refresh];
  }
  return self;
}

- (void)dealloc
{
  [_timer invalidate];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (_rows != nil) {
    WM_gamepad_battery_wanted(false);
  }
}

- (void)controllersChanged:(NSNotification *)note
{
  /* GameController's list changes with the notification; its state may lag a moment. */
  [self refresh];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.3 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{ [self refresh]; });
}

- (void)refresh
{
  SKButton *button = self.button;
  if (button == nil) {
    return;
  }
  wmGamepadState pad;
  const bool connected = WM_gamepad_state_get(&pad) && pad.connected;
  if (self.rows != nil) {
    /* The lease: the driver samples while it is renewed (it lapses after 3 s). */
    WM_gamepad_battery_wanted(connected);
  }
  if (button.hidden == connected) {
    button.hidden = !connected;
    if (!connected) {
      /* Its popover goes with it. */
      if (self.rows != nil && self.rows.window != nil) {
        [SKPopover dismissCurrentAnimated:YES];
      }
    }
  }
  if (!connected) {
    return;
  }
  NSString *kind = pad_kind(pad);
  NSString *words = battery_words(pad);
  NSString *label = words ? [NSString stringWithFormat:@"%@, battery %@",
                                                       kind,
                                                       [words lowercaseString]] :
                            kind;
  if (![button.accessibilityLabel isEqualToString:label]) {
    button.accessibilityLabel = label;
    button.tooltip = kind;
  }
  [self fillRows:pad];
}

/** The popover's rows: one per connected controller (gamepad navigation reads one at a time:
 * the first connected, `GHOST_SystemIOS.mm`). */
- (void)fillRows:(const wmGamepadState &)pad
{
  UIStackView *rows = self.rows;
  if (rows == nil) {
    return;
  }
  NSString *name = [NSString stringWithUTF8String:pad.name] ?: @"";
  if (name.length == 0) {
    name = pad_kind(pad);
  }
  NSString *words = battery_words(pad);
  NSString *battery = words           ? [@"Battery: " stringByAppendingString:words] :
                      battery_comes(pad) ? @"Battery: Reading\u2026" :
                                           @"Battery level not supported";
  SKLabel *title = rows.arrangedSubviews.count > 0 ? (SKLabel *)rows.arrangedSubviews[0] : nil;
  SKLabel *line = rows.arrangedSubviews.count > 1 ? (SKLabel *)rows.arrangedSubviews[1] : nil;
  if (title == nil) {
    title = [SKLabel labelWithText:name icon:nil];
    [rows addArrangedSubview:title];
    line = [SKLabel labelWithText:battery icon:nil];
    line.style = SKLabelStyleSecondary;
    line.accessibilityIdentifier = @"main.bar.gamepad.battery";
    [rows addArrangedSubview:line];
  }
  if (![title.text isEqualToString:name]) {
    title.text = name;
  }
  if (![line.text isEqualToString:battery]) {
    line.text = battery;
  }
  /* VoiceOver reads the row as one: the controller and its battery. */
  rows.isAccessibilityElement = YES;
  rows.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", name, battery];
}

- (void)showPopover
{
  SKButton *button = self.button;
  wmGamepadState pad;
  if (button == nil || !(WM_gamepad_state_get(&pad) && pad.connected)) {
    return;
  }
  UIStackView *rows = [[UIStackView alloc] init];
  rows.axis = UILayoutConstraintAxisVertical;
  rows.spacing = 4.0;
  rows.translatesAutoresizingMaskIntoConstraints = NO;
  rows.accessibilityIdentifier = @"main.bar.gamepad.rows";
  UIView *content = [[UIView alloc] init];
  [content addSubview:rows];
  [NSLayoutConstraint activateConstraints:@[
    [rows.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16.0],
    [rows.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16.0],
    [rows.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
  ]];
  self.rows = rows;
  [self fillRows:pad];
  /* The battery is read while the popover shows: once now, then each minute. */
  WM_gamepad_battery_wanted(true);
  __weak SHGamepadStatus *weak_self = self;
  [SKPopover presentContent:content
              preferredSize:CGSizeMake(300.0, 76.0)
                   fromView:button
                  onDismiss:^{
                    SHGamepadStatus *status = weak_self;
                    if (status != nil) {
                      status.rows = nil;
                    }
                    WM_gamepad_battery_wanted(false);
                  }];
}

@end

namespace blender::ed::sharit {

SKButton *gamepad_status_button()
{
  SKButton *button = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleBareIcon];
  button.symbol = @"gamecontroller";
  button.accessibilityLabel = @"Game Controller";
  button.accessibilityIdentifier = @"main.bar.gamepad";
  button.hidden = YES;
  [button.widthAnchor constraintEqualToConstant:38.0].active = YES;
  [button.heightAnchor constraintEqualToConstant:38.0].active = YES;
  SHGamepadStatus *status = [[SHGamepadStatus alloc] initWithButton:button];
  static char k_status;
  objc_setAssociatedObject(button, &k_status, status, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  __weak SHGamepadStatus *weak_status = status;
  [button addAction:[UIAction actionWithHandler:^(UIAction *) { [weak_status showPopover]; }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  return button;
}

/* -------------------------------------------------------------------- */
/** \name Preferences > Navigation > Gamepad's lines (12-07): the controller and its battery
 *
 * `USERPREF_PT_navigation_gamepad` shows "Connected: <name>" and the battery line while it is
 * on screen, its battery read meanwhile (a lease renewed each second, as its own timer does).
 * The same here, live, in the native sheet (the `"auto": "gamepad_status"` row).
 * \{ */

}  // namespace blender::ed::sharit

@interface SHGamepadLiveView : UIStackView
@property(nonatomic, strong) SKLabel *connection;
@property(nonatomic, strong) SKLabel *battery;
@property(nonatomic, strong) NSTimer *timer;
@end

@implementation SHGamepadLiveView

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  [self.timer invalidate];
  self.timer = nil;
  if (self.window == nil) {
    WM_gamepad_battery_wanted(false);
    return;
  }
  __weak SHGamepadLiveView *weak_self = self;
  self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                               repeats:YES
                                                 block:^(NSTimer *) { [weak_self refresh]; }];
  [self refresh];
}

- (void)refresh
{
  wmGamepadState pad;
  const bool connected = WM_gamepad_state_get(&pad) && pad.connected;
  WM_gamepad_battery_wanted(connected);
  NSString *line1 = @"No controller connected";
  NSString *line2 = nil;
  if (connected) {
    NSString *name = [NSString stringWithUTF8String:pad.name] ?: @"";
    line1 = [@"Connected: " stringByAppendingString:name.length ? name : pad_kind(pad)];
    NSString *words = battery_words(pad);
    line2 = words              ? [@"Battery: " stringByAppendingString:words] :
            battery_comes(pad) ? @"Battery: Reading\u2026" :
                                 @"Battery level not supported";
  }
  if (![self.connection.text isEqualToString:line1]) {
    self.connection.text = line1;
  }
  self.battery.hidden = line2 == nil;
  if (line2 && ![self.battery.text isEqualToString:line2]) {
    self.battery.text = line2;
  }
}

@end

namespace blender::ed::sharit {

UIView *gamepad_status_live_view()
{
  SHGamepadLiveView *view = [[SHGamepadLiveView alloc] init];
  view.axis = UILayoutConstraintAxisVertical;
  view.spacing = 4.0;
  view.connection = [SKLabel labelWithText:@"" icon:nil];
  view.connection.accessibilityIdentifier = @"prefs.gamepad.connection";
  view.battery = [SKLabel labelWithText:@"" icon:nil];
  view.battery.style = SKLabelStyleSecondary;
  view.battery.accessibilityIdentifier = @"prefs.gamepad.battery";
  [view addArrangedSubview:view.connection];
  [view addArrangedSubview:view.battery];
  [view refresh];
  return view;
}

/** \} */

}  // namespace blender::ed::sharit

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: the bar of a running tool (T3). While a tool runs that a keyboard would steer (Bevel,
 * Inset, Loop Cut, a move started from a menu), the keys of its own list stand at the bottom of
 * the screen as controls: Cancel at the leading end, Confirm at the trailing end, both always
 * there, and between them a button for each key, in Blender's order and by Blender's names. A
 * tap presses the key in Blender (`WM_ios_input_send_key`), so what it does is the tool's own.
 *
 * What the list is comes from `sharit_running_tool.cc`; nothing here knows any tool.
 * Apple's guidelines: one bar for the task at hand, targets of 44 points, the action that
 * finishes at the trailing end and prominent, Cancel always in reach.
 */

#import <UIKit/UIKit.h>

#include <string>

#import "SKButton.h"
#import "SKGlass.h"
#import "SKLabel.h"
#import "SKNumberField.h"
#import "SKNumberPad.h"

#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_context.hh"
#include "BKE_screen.hh"
#include "BKE_unit.hh"

#include "BLI_time.hh"

#include "WM_api.hh"
#include "WM_ios_input_table.hh"
#include "WM_types.hh"
#include "wm_event_types.hh"

#include "ED_numinput.hh"
#include "ED_sharit_running_tool.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"

using namespace blender;
using namespace blender::ed::sharit;

static const CGFloat k_button = 44.0;
static const CGFloat k_bar = 52.0;
static const CGFloat k_gap = 6.0;
static const CGFloat k_side = 76.0;   /* Clear of the tool column and the dock's buttons. */
static const CGFloat k_bottom = 10.0; /* As the status row. */

/** Presses (and releases) a key of the running tool, inside Blender's loop. */
static void key_send(const short type, const uint8_t modifier, const bool press, const bool release)
{
  enqueue_edit(nullptr, [type, modifier, press, release](bContext *C) {
    wmWindowManager *wm = CTX_wm_manager(C);
    wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
    if (win == nullptr) {
      return;
    }
    if (press) {
      WM_ios_input_send_key(win, type, true, modifier);
    }
    if (release && !ISMOUSE_WHEEL(type)) {
      WM_ios_input_send_key(win, type, false, modifier);
    }
  });
}

/** Asks the tool again whether it takes numbers and which value it is on (after a key that can
 * change that). */
static bool g_numbers_ask_again = false;

/** The whole typed text to the running tool's number input (`ED_numinput_sharit_text_set`): one
 * evaluation in Blender, with its units and expressions. */
static void number_send(NSString *text)
{
  const std::string typed = text.UTF8String ?: "";
  if (typed.empty()) {
    return;
  }
  enqueue_edit(nullptr, [typed](bContext *C) {
    wmWindowManager *wm = CTX_wm_manager(C);
    wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
    if (win == nullptr) {
      return;
    }
    ED_numinput_sharit_text_set(typed.c_str());
    WM_ios_input_send_key(win, EVT_UNKNOWNKEY, true, 0);
    g_numbers_ask_again = true;
  });
}

@interface SHRunningToolBar : UIView
- (void)sh_show:(const running_tool::Tool &)tool;
- (void)sh_hide;
- (void)sh_place;
@end

@implementation SHRunningToolBar {
  SKGlassView *_glass;
  SKButton *_cancel;
  SKButton *_confirm;
  UIScrollView *_scroll;
  UIStackView *_keys;
  /** The modifier keys the bar holds down now (their `wmEvent` types). */
  NSMutableSet<NSNumber *> *_held;
  CGFloat _keys_width;
  /** The text of the edit that runs (the pad's expression, as Blender reads it). */
  NSString *_typing;
}

- (instancetype)init
{
  self = [super initWithFrame:CGRectZero];
  if (self == nil) {
    return nil;
  }
  self.hidden = YES;
  self.accessibilityIdentifier = @"tool.bar";
  self.accessibilityLabel = @"Running tool";
  _held = [NSMutableSet set];

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_glass];

  _cancel = [SKButton buttonWithTitle:@"Cancel" icon:nil style:SKButtonStyleField];
  _cancel.accessibilityIdentifier = @"tool.cancel";
  _cancel.accessibilityLabel = @"Cancel";
  [_cancel addAction:[UIAction actionWithHandler:^(UIAction *) {
             key_send(EVT_ESCKEY, 0, true, true);
           }]
      forControlEvents:UIControlEventPrimaryActionTriggered];

  _confirm = [SKButton buttonWithTitle:@"Confirm" icon:nil style:SKButtonStyleProminent];
  _confirm.accessibilityIdentifier = @"tool.confirm";
  _confirm.accessibilityLabel = @"Confirm";
  [_confirm addAction:[UIAction actionWithHandler:^(UIAction *) {
              key_send(EVT_RETKEY, 0, true, true);
            }]
       forControlEvents:UIControlEventPrimaryActionTriggered];

  _scroll = [[UIScrollView alloc] init];
  _scroll.showsHorizontalScrollIndicator = NO;
  _scroll.showsVerticalScrollIndicator = NO;
  _scroll.alwaysBounceVertical = NO;
  _keys = [[UIStackView alloc] init];
  _keys.axis = UILayoutConstraintAxisHorizontal;
  _keys.alignment = UIStackViewAlignmentCenter;
  _keys.spacing = k_gap;
  _keys.translatesAutoresizingMaskIntoConstraints = NO;
  [_scroll addSubview:_keys];

  for (UIView *view in @[ _cancel, _scroll, _confirm ]) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [_glass.contentView addSubview:view];
  }
  UIView *content = _glass.contentView;
  UILayoutGuide *inner = _scroll.contentLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [_glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [_glass.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    [_cancel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:4.0],
    [_cancel.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    [_cancel.heightAnchor constraintEqualToConstant:k_button],
    [_cancel.widthAnchor constraintGreaterThanOrEqualToConstant:k_button],
    [_confirm.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-4.0],
    [_confirm.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    [_confirm.heightAnchor constraintEqualToConstant:k_button],
    [_confirm.widthAnchor constraintGreaterThanOrEqualToConstant:k_button],
    [_scroll.leadingAnchor constraintEqualToAnchor:_cancel.trailingAnchor constant:k_gap],
    [_scroll.trailingAnchor constraintEqualToAnchor:_confirm.leadingAnchor constant:-k_gap],
    [_scroll.topAnchor constraintEqualToAnchor:content.topAnchor],
    [_scroll.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    [_keys.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor],
    [_keys.trailingAnchor constraintEqualToAnchor:inner.trailingAnchor],
    [_keys.topAnchor constraintEqualToAnchor:inner.topAnchor],
    [_keys.bottomAnchor constraintEqualToAnchor:inner.bottomAnchor],
    [inner.heightAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.heightAnchor],
  ]];
  return self;
}

- (SKButton *)sh_small:(NSString *)symbol label:(NSString *)label ident:(NSString *)ident
{
  SKButton *button = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleField];
  button.symbol = symbol;
  button.accessibilityLabel = label;
  button.accessibilityIdentifier = ident;
  button.translatesAutoresizingMaskIntoConstraints = NO;
  [button.widthAnchor constraintEqualToConstant:k_button].active = YES;
  [button.heightAnchor constraintEqualToConstant:k_button].active = YES;
  return button;
}

- (UIView *)sh_entry:(const running_tool::Entry &)entry
{
  NSString *name = [NSString stringWithUTF8String:entry.label.c_str()] ?: @"";
  NSString *ident = [@"tool.key." stringByAppendingString:name];
  const short type = entry.type;
  const short type_down = entry.type_down;
  const uint8_t modifier = entry.modifier;

  if (entry.kind == running_tool::EntryKind::Stepper) {
    /* What Blender puts on the wheel or on two keys: its name, one step down, one step up. */
    SKLabel *label = [SKLabel labelWithText:name icon:nil];
    label.style = SKLabelStyleBody;
    SKButton *less = [self sh_small:@"minus"
                              label:[name stringByAppendingString:@", decrease"]
                              ident:[ident stringByAppendingString:@".less"]];
    SKButton *more = [self sh_small:@"plus"
                              label:[name stringByAppendingString:@", increase"]
                              ident:[ident stringByAppendingString:@".more"]];
    [less addAction:[UIAction actionWithHandler:^(UIAction *) {
            key_send(type_down, modifier, true, true);
          }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
    [more addAction:[UIAction actionWithHandler:^(UIAction *) {
            key_send(type, modifier, true, true);
          }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ label, less, more ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 4.0;
    row.layoutMargins = UIEdgeInsetsMake(0.0, 8.0, 0.0, 0.0);
    row.layoutMarginsRelativeArrangement = YES;
    row.accessibilityIdentifier = ident;
    return row;
  }

  if (entry.kind == running_tool::EntryKind::Hold) {
    /* A key that acts while it is held (Ctrl for Snap, Shift for Precision): the button holds
     * it, and shows that it does. */
    SKToggleButton *toggle = [SKToggleButton buttonWithTitle:name icon:nil style:SKButtonStyleField];
    toggle.showsOnState = YES;
    toggle.tintsWhenOn = YES;
    toggle.value = [_held containsObject:@(type)];
    toggle.accessibilityLabel = name;
    toggle.accessibilityIdentifier = ident;
    __weak SHRunningToolBar *weak = self;
    __weak SKToggleButton *weak_toggle = toggle;
    [toggle addAction:[UIAction actionWithHandler:^(UIAction *) {
              SHRunningToolBar *bar = weak;
              SKToggleButton *t = weak_toggle;
              if (bar == nil || t == nil) {
                return;
              }
              if (t.value) {
                [bar->_held addObject:@(type)];
                key_send(type, 0, true, false);
              }
              else {
                [bar->_held removeObject:@(type)];
                key_send(type, 0, false, true);
              }
            }]
        forControlEvents:UIControlEventValueChanged];
    [toggle.heightAnchor constraintEqualToConstant:k_button].active = YES;
    [toggle.widthAnchor constraintGreaterThanOrEqualToConstant:k_button].active = YES;
    return toggle;
  }

  /* A key: a tap presses it. Lit where Blender's status bar lights it (a toggle that is on);
   * a choice carries its value in its name, as Blender writes it ("Affect (Edges)"). */
  SKToggleButton *button = [SKToggleButton buttonWithTitle:name icon:nil style:SKButtonStyleField];
  button.showsOnState = YES;
  button.tintsWhenOn = YES;
  button.value = entry.on;
  button.accessibilityLabel = name;
  button.accessibilityIdentifier = ident;
  const BOOL on = entry.on;
  __weak SKToggleButton *weak_button = button;
  [button addAction:[UIAction actionWithHandler:^(UIAction *) {
            /* Blender says what is on: the look follows its list at the next turn. */
            weak_button.value = on;
            key_send(type, modifier, true, true);
          }]
      forControlEvents:UIControlEventValueChanged];
  [button.heightAnchor constraintEqualToConstant:k_button].active = YES;
  [button.widthAnchor constraintGreaterThanOrEqualToConstant:k_button].active = YES;
  return button;
}

/** Typed numbers: a field that opens SHARiT's number pad; Done hands the whole text to
 * Blender's number input, which reads it with the scene's units and as an expression. With
 * more than one value (Move's X, Y, Z) the field says which one it is on. */
- (UIView *)sh_number_field:(const running_tool::Tool &)tool
{
  const int index = tool.number_index;
  SKNumberField *field = [[SKNumberField alloc] init];
  field.label = tool.number_count > 1 ?
                    [NSString stringWithFormat:@"Value %d of %d", index + 1, tool.number_count] :
                    @"Value";
  field.accessibilityLabel = field.label;
  field.accessibilityIdentifier = @"tool.value";
  /* The pad's unit keys, in Blender's own spelling (its number input reads the text): lengths
   * and angles; other values have none. */
  if (tool.number_unit == B_UNIT_LENGTH) {
    [SKNumberPad setUnits:@[
      [SKNumberPadUnit unitWithSymbol:@"m" factor:1.0],
      [SKNumberPadUnit unitWithSymbol:@"cm" factor:0.01],
      [SKNumberPadUnit unitWithSymbol:@"mm" factor:0.001]
    ]
                 forField:field];
  }
  else if (tool.number_unit == B_UNIT_ROTATION) {
    [SKNumberPad setUnits:@[ [SKNumberPadUnit unitWithSymbol:@"°" factor:1.0] ] forField:field];
  }
  else {
    [SKNumberPad setUnits:@[] forField:field];
  }
  /* Not a value to drag: the view is where the tool's value is dragged. */
  field.step = 0.0;
  __weak SHRunningToolBar *weak = self;
  /* The field shows Blender's text for the value, never a copy of what was typed. */
  NSString *shown = tool.number_text.empty() ? @"Type" : @(tool.number_text.c_str());
  field.formatter = ^NSString *(double) {
    return shown ?: @"Type";
  };
  field.parser = ^BOOL(NSString *text, double *r_value) {
    SHRunningToolBar *bar = weak;
    if (bar) {
      bar->_typing = [text copy];
    }
    *r_value = 0.0;
    return text.length > 0;
  };
  [field addAction:[UIAction actionWithHandler:^(UIAction *) {
           SHRunningToolBar *bar = weak;
           if (bar == nil || bar->_typing.length == 0) {
             return;
           }
           number_send(bar->_typing);
           bar->_typing = nil;
         }]
      forControlEvents:UIControlEventEditingDidEnd];
  [field addAction:[UIAction actionWithHandler:^(UIAction *) {
           [weak sh_typing_clear];
         }]
      forControlEvents:SKControlEventEditingCancelled];
  field.translatesAutoresizingMaskIntoConstraints = NO;
  [field.heightAnchor constraintEqualToConstant:k_button].active = YES;
  [field.widthAnchor constraintGreaterThanOrEqualToConstant:tool.number_count > 1 ? 190.0 : 130.0].active = YES;
  if (tool.number_count <= 1) {
    return field;
  }
  /* Blender's own key for the next value: Tab. */
  SKButton *next = [SKButton buttonWithTitle:@"Next Value" icon:nil style:SKButtonStyleField];
  next.accessibilityLabel = @"Next Value";
  next.accessibilityIdentifier = @"tool.value.next";
  [next addAction:[UIAction actionWithHandler:^(UIAction *) {
          enqueue_edit(nullptr, [](bContext *C) {
            wmWindowManager *wm = CTX_wm_manager(C);
            wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
            if (win) {
              WM_ios_input_send_key(win, EVT_TABKEY, true, 0);
              WM_ios_input_send_key(win, EVT_TABKEY, false, 0);
              g_numbers_ask_again = true;
            }
          });
        }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  [next.heightAnchor constraintEqualToConstant:k_button].active = YES;
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ field, next ]];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.alignment = UIStackViewAlignmentCenter;
  row.spacing = 4.0;
  return row;
}

- (void)sh_typing_clear
{
  _typing = nil;
}

- (void)sh_show:(const running_tool::Tool &)tool
{
  const CGPoint offset = _scroll.contentOffset;
  for (UIView *view in [_keys.arrangedSubviews copy]) {
    [_keys removeArrangedSubview:view];
    [view removeFromSuperview];
  }
  if (tool.numbers) {
    [_keys addArrangedSubview:[self sh_number_field:tool]];
  }
  for (const running_tool::Entry &entry : tool.entries) {
    [_keys addArrangedSubview:[self sh_entry:entry]];
  }
  [_keys layoutIfNeeded];
  _keys_width = [_keys systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width;
  self.hidden = NO;
  [self sh_place];
  [self layoutIfNeeded];
  const CGFloat most = MAX(0.0, _scroll.contentSize.width - _scroll.bounds.size.width);
  _scroll.contentOffset = CGPointMake(MIN(offset.x, most), 0.0);
}

- (void)sh_hide
{
  /* A key the bar still holds is let go with the tool. */
  for (NSNumber *type in _held) {
    key_send(short(type.intValue), 0, false, true);
  }
  [_held removeAllObjects];
  _typing = nil;
  self.hidden = YES;
}

/** At the bottom of the screen, in the middle, as wide as its keys need and no wider than the
 * room between the tool column and the dock; above the row of reports while that shows. */
- (void)sh_place
{
  UIView *host = self.superview;
  if (host == nil) {
    return;
  }
  const CGRect bounds = host.bounds;
  const UIEdgeInsets safe = host.safeAreaInsets;
  const CGFloat room = bounds.size.width - 2.0 * k_side;
  [_cancel layoutIfNeeded];
  [_confirm layoutIfNeeded];
  const CGFloat ends = [_cancel systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width +
                       [_confirm systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width +
                       8.0 + 2.0 * k_gap;
  const CGFloat width = MIN(room, ends + _keys_width);
  CGFloat bottom = bounds.size.height - safe.bottom - k_bottom;
  /* The row of reports and progress (the frame's), when it shows: the bar stands above it. */
  for (UIWindow *window in self.window.windowScene.windows) {
    for (UIView *view in window.rootViewController.view.subviews ?: window.subviews) {
      if (!view.hidden && [view.accessibilityLabel isEqualToString:@"Reports and progress"]) {
        const CGRect row = [view convertRect:view.bounds toView:host];
        if (row.size.height > 0.0) {
          bottom = MIN(bottom, CGRectGetMinY(row) - 8.0);
        }
      }
    }
  }
  self.frame = CGRectMake(CGRectGetMidX(bounds) - width / 2.0, bottom - k_bar, width, k_bar);
}

@end

/* -------------------------------------------------------------------- */

static SHRunningToolBar *g_bar = nil;
/** What the bar on screen was built from, and what was last asked for. */
static std::string g_shown;
static bool g_bar_shown = false;

static std::string signature(const running_tool::Tool &tool)
{
  if (tool.kind == running_tool::Kind::None) {
    return "";
  }
  std::string text = tool.idname;
  if (tool.numbers) {
    text += "#" + std::to_string(tool.number_index) + "/" + std::to_string(tool.number_count) +
            "u" + std::to_string(tool.number_unit) + "=" + tool.number_text;
  }
  for (const running_tool::Entry &entry : tool.entries) {
    text += "|" + entry.label + (entry.on ? "+" : "-") + std::to_string(int(entry.kind)) + ":" +
            std::to_string(entry.type) + ":" + std::to_string(entry.type_down) + ":" +
            std::to_string(entry.modifier);
  }
  return text;
}

namespace blender::ed::sharit::running_tool {

bool bar_shown()
{
  return g_bar_shown;
}

/**
 * The door prepares a tool's start with this (#door::tool_start_hook_set). A menu opened from a
 * header runs its operator in the editor's main region, so the start is placed there.
 */
static void tool_start_prepare(bContext *C)
{
  ScrArea *area = CTX_wm_area(C);
  ARegion *region = CTX_wm_region(C);
  if (area && (region == nullptr || region->regiontype != RGN_TYPE_WINDOW)) {
    ARegion *main_region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
    if (main_region == nullptr) {
      return;
    }
    const door::Scope scope(C, door::Where::region_of(CTX_wm_window(C), area, main_region));
    if (scope.ok()) {
      start_cursor_place(C);
    }
    return;
  }
  start_cursor_place(C);
}

void bar_tick(bContext *C)
{
  static bool hook_given = false;
  if (!hook_given) {
    hook_given = true;
    door::tool_start_hook_set(tool_start_prepare);
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  const wmWindow *win = wm ? static_cast<const wmWindow *>(wm->windows.first()) : nullptr;
  Tool tool = read(C, win);

  /* Typed numbers: Blender's number input itself says whether the tool takes them. Asked when
   * the tool's rows come up or change, and after a key that moves it to another value; the
   * answer is there one turn later (the press goes through Blender's event handling). */
  ED_numinput_sharit_turn();
  static std::string asked_for;
  static bool asking = false;
  static bool numbers = false;
  static int number_index = 0, number_count = 1, number_unit = 0;
  static std::string number_text;
  const std::string rows = signature(tool);
  if (asking) {
    asking = false;
    int idx = 0, idx_max = 0, unit = 0;
    char text[256] = "";
    numbers = ED_numinput_sharit_probe_take(&idx, &idx_max, &unit, text, sizeof(text)) &&
              !rows.empty();
    number_text = numbers ? text : "";
    number_index = numbers ? idx : 0;
    number_count = numbers ? idx_max + 1 : 1;
    number_unit = numbers ? unit : 0;
  }
  else if (rows.empty()) {
    asked_for.clear();
    numbers = false;
    g_numbers_ask_again = false;
  }
  else if (tool.blender_own && win && (rows != asked_for || g_numbers_ask_again)) {
    asked_for = rows;
    g_numbers_ask_again = false;
    asking = true;
    ED_numinput_sharit_probe_set();
    WM_ios_input_send_key(const_cast<wmWindow *>(win), EVT_UNKNOWNKEY, true, 0);
  }
  tool.numbers = numbers && !rows.empty();
  tool.number_index = number_index;
  tool.number_count = number_count;
  tool.number_unit = number_unit;
  tool.number_text = tool.numbers ? number_text : "";

  const std::string now = signature(tool);
  /* Placed again once a second while it shows (time, not turns: the main loop's rate changes and
   * it stops while idle, F7 step 4). */
  static double placed_time = 0.0;
  const double time_now = BLI_time_now_seconds();
  const bool replace = !now.empty() && time_now - placed_time >= 1.0;
  if (now == g_shown && !replace) {
    return;
  }
  const bool changed = now != g_shown;
  placed_time = time_now;
  g_shown = now;
  g_bar_shown = !now.empty();
  /* UIKit's views are never made or moved inside Blender's turn. */
  next_turn([tool = std::move(tool), now, changed](bContext * /*C*/) {
    if (now != g_shown) {
      return; /* (It changed again meanwhile: that turn's call follows.) */
    }
    if (now.empty()) {
      [g_bar sh_hide];
      return;
    }
    if (g_bar == nil) {
      g_bar = [[SHRunningToolBar alloc] init];
    }
    UIView *host = native_container();
    if (host == nil) {
      return;
    }
    if (g_bar.superview != host) {
      [host addSubview:g_bar];
    }
    [host bringSubviewToFront:g_bar];
    if (changed) {
      [g_bar sh_show:tool];
    }
    else {
      [g_bar sh_place];
    }
  });
}

}  // namespace blender::ed::sharit::running_tool

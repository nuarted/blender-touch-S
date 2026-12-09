/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The SHARiT style's sculpting rail (the user, 12-03; `notes/master-sharit-sculpt-ui-1203.md`):
 * a column of three toggle buttons at the right edge of the 3D view, Objects, Divide, Brush. A
 * tap opens the button's panel to the left of the rail, a second tap closes it; any number may
 * be open, stacked top-down in the rail's order. The panels are other files'
 * (`sharit_sculpt_rail.hh`).
 *
 * Its glass is Touch's at the same level (`notes/sharit_sculpt_rail_glass.md`): the column is
 * Touch's tool column (Clear glass over the 3D view, bare icon buttons, the tool in use's accent
 * backing); a panel's card is Touch's popover glass (overlay), its content clipped to the glass's
 * own shape.
 */

#import <UIKit/UIKit.h>

#import "SKButton.h"
#import "SKGlass.h"
#import "SKItems.h"
#import "SKLabel.h"
#import "SKTheme.h"

#include <atomic>

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_context.hh"

#include "BLI_sharit_dev_switch.hh"

#include "WM_api.hh"

#include "ED_sharit_frame.hh"
#include "ED_sharit_sculpt_rail.hh"

#include "sharit_internal.hh"
#include "sharit_sculpt_rail.hh"

using namespace blender;
using namespace blender::ed::sharit;


namespace {

constexpr int k_panels = 3;
/** Touch's right column and dock (`sharit_touch_layout.mm`, `sharit_screen_frame.cc`): the
 * column's distance from the safe trailing edge and its stack's spacing; the dock's spacing from
 * the column and from the window's bottom and the gap between two parts (the frame's own
 * numbers, which it keeps to itself: kept equal here). */
constexpr CGFloat k_column_edge = 16.0;
constexpr CGFloat k_column_spacing = 2.0;
constexpr CGFloat k_dock_spacing = 10.0;
constexpr CGFloat k_dock_gap = 8.0;

struct PanelInfo {
  const char *key;
  NSString *name;
  NSString *symbol;
  NSString *cls;
};

const PanelInfo &panel_info(const int index)
{
  static const PanelInfo infos[k_panels] = {
      {"objects", @"Objects", @"list.bullet", @"SHSculptObjectsPanel"},
      {"divide", @"Divide", @"divide", @"SHSculptDividePanel"},
      {"brush", @"Brush", @"paintbrush.pointed.fill", @"SHSculptBrushPanel"},
  };
  return infos[index];
}

/** Which panels are open: kept while the app runs (the rail's view comes and goes with the
 * style), not in the file. */
bool g_open[k_panels] = {false, false, false};
std::atomic<bool> g_shown{false};
std::atomic<bool> g_refresh_asked{false};

}  // namespace

/* -------------------------------------------------------------------- */
/** \name The buttons and the cards
 * \{ */

/** One of the rail's toggles: one of Touch's right column's (`touch_column_toggle`), with the
 * rail's glyph; on, the toggle's own look (the blue glyph of Touch's Properties button). */
static SKToggleButton *rail_button(const PanelInfo &info)
{
  SKToggleButton *b = touch_column_toggle(nil, info.name);
  b.symbol = info.symbol;
  return b;
}

/** A panel's card: a part of Touch's dock (its glass, `sharit_host_glass`), the panel inside a
 * view clipped to the glass's own rounded shape, so nothing that scrolls inside can show a
 * square corner (the user's "sharp, pointy corners": a rectangle clip on a rounded glass). */
@interface SHSculptRailCard : UIView
@property(nonatomic, readonly) UIView *content;
@end

@implementation SHSculptRailCard

- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    sharit_host_glass(self);
    _content = [[UIView alloc] initWithFrame:self.bounds];
    _content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _content.backgroundColor = UIColor.clearColor;
    _content.clipsToBounds = YES;
    [self addSubview:_content];
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  /* The glass's own shape (`sharit_host_glass`: concentric, the kit's 12 pt minimum). */
  for (UIView *sub in self.subviews) {
    if ([sub isKindOfClass:SKGlassView.class]) {
      SKApplyShape(_content, SKGlassShapeConcentric, ((SKGlassView *)sub).minimumCornerRadius);
    }
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name A panel that is not in the build
 * \{ */

@interface SHSculptRailEmptyPanel : UIView <SHSculptRailPanel>
- (instancetype)initWithName:(NSString *)name;
@end

@implementation SHSculptRailEmptyPanel {
  UILabel *_label;
}

- (instancetype)initWithName:(NSString *)name
{
  self = [super initWithFrame:CGRectZero];
  if (self) {
    _label = [[UILabel alloc] initWithFrame:CGRectZero];
    _label.text = name;
    _label.textColor = SKTheme.labelSecondary;
    _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _label.textAlignment = NSTextAlignmentCenter;
    _label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_label];
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _label.frame = self.bounds;
}

- (void)refreshWithContext:(blender::bContext *)C
{
  (void)C;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
  (void)width;
  return sculpt_rail::k_row_height + 2.0 * sculpt_rail::k_panel_margin;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The rail
 * \{ */

@interface SHSculptRailView : UIView
- (void)sk_setPanel:(int)index open:(BOOL)open;
- (void)sk_refreshWithContext:(bContext *)C;
@end

@implementation SHSculptRailView {
  /** The column: Touch's right column (`touch_column_glass`) holding the three toggles. */
  SKGlassView *_column;
  UIStackView *_stack;
  SKToggleButton *_buttons[k_panels];
  UIView<SHSculptRailPanel> *_panels[k_panels];
  SHSculptRailCard *_cards[k_panels];
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = UIColor.clearColor;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityIdentifier = @"sculpt.rail";
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    for (int i = 0; i < k_panels; i++) {
      const PanelInfo &info = panel_info(i);
      SKToggleButton *button = rail_button(info);
      button.accessibilityIdentifier = [@"sculpt.rail." stringByAppendingString:@(info.key)];
      button.tag = i;
      [button addTarget:self
                 action:@selector(sk_tapped:)
       forControlEvents:UIControlEventValueChanged];
      [items addObject:button];
      _buttons[i] = button;
    }
    _stack = [[UIStackView alloc] initWithArrangedSubviews:items];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = k_column_spacing;
    _column = touch_column_glass(_stack);
    _column.accessibilityIdentifier = @"sculpt.rail.column";
    [self addSubview:_column];
    UILayoutGuide *safe = self.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
      [_column.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-k_column_edge],
      [_column.topAnchor constraintEqualToAnchor:safe.topAnchor constant:touch_right_column_top()],
    ]];
    for (int i = 0; i < k_panels; i++) {
      if (g_open[i]) {
        [self sk_setPanel:i open:YES];
      }
    }
  }
  return self;
}

/** Touches beside the rail and its panels go on to the 3D view. */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  return (hit == self) ? nil : hit;
}

- (void)sk_tapped:(SKToggleButton *)button
{
  const int index = int(button.tag);
  [self sk_setPanel:index open:!g_open[index]];
  if (bContext *C = main_context()) {
    [self sk_refreshWithContext:C];
  }
}

- (void)sk_setPanel:(int)index open:(BOOL)open
{
  g_open[index] = open;
  if (bool(_buttons[index].value) != bool(open)) {
    _buttons[index].value = open;
  }
  if (open) {
    const PanelInfo &info = panel_info(index);
    if (_panels[index] == nil) {
      /* The panel's class, by name (`sharit_sculpt_rail.hh`): its file need not be in the build. */
      Class cls = NSClassFromString(info.cls);
      if (cls != Nil && [cls conformsToProtocol:@protocol(SHSculptRailPanel)]) {
        _panels[index] = [[cls alloc] init];
      }
      else {
        _panels[index] = [[SHSculptRailEmptyPanel alloc] initWithName:info.name];
      }
    }
    if (_cards[index] == nil) {
      SHSculptRailCard *card = [[SHSculptRailCard alloc] initWithFrame:CGRectZero];
      card.accessibilityIdentifier = [@"sculpt.rail.panel." stringByAppendingString:@(info.key)];
      _cards[index] = card;
    }
    SHSculptRailCard *card = _cards[index];
    UIView *panel = _panels[index];
    if (panel.superview != card.content) {
      panel.frame = card.content.bounds;
      panel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
      [card.content addSubview:panel];
    }
    if (card.superview != self) {
      [self addSubview:card];
    }
  }
  else {
    [_cards[index] removeFromSuperview];
  }
  [self setNeedsLayout];
}

- (void)sk_refreshWithContext:(bContext *)C
{
  for (int i = 0; i < k_panels; i++) {
    if (bool(g_open[i]) != bool(_buttons[i].value)) {
      [self sk_setPanel:i open:g_open[i]];
    }
    if (g_open[i] && _panels[i]) {
      [_panels[i] refreshWithContext:C];
    }
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews]; /* (The column's place, by its constraints, first.) */
  const UIEdgeInsets safe = self.safeAreaInsets;
  const CGRect bounds = self.bounds;
  /* The open panels where Touch's dock goes (`frame_set_dock_bounds`): from the column's top,
   * their right edge the dock's spacing left of the column, the dock's width (narrower only on a
   * window without the room), stacked top-down in the rail's order with the dock's gap, never
   * past the dock's bottom (the dock's spacing above the window's bottom). Each as tall as its
   * content asks (the Objects list grows to seven rows, then scrolls: the master, 12-03); when
   * the room is short, the one asking least is served first and the others share the rest,
   * scrolling inside. */
  const CGRect column = _column.frame;
  const CGFloat right = CGRectGetMinX(column) - k_dock_spacing;
  const CGFloat width = MIN(sculpt_rail::k_panel_width, MAX(120.0, right - safe.left - k_dock_spacing));
  const CGFloat top = CGRectGetMinY(column);
  const CGFloat bottom = CGRectGetMaxY(bounds) - safe.bottom - k_dock_spacing;
  CGFloat wanted[k_panels] = {0.0, 0.0, 0.0};
  int open_num = 0;
  for (int i = 0; i < k_panels; i++) {
    if (g_open[i] && _panels[i] && _cards[i].superview == self) {
      wanted[i] = MAX(44.0, ceil([_panels[i] heightForWidth:width]));
      open_num++;
    }
  }
  if (open_num == 0) {
    return;
  }
  CGFloat room = MAX(44.0 * open_num, bottom - top - (open_num - 1) * k_dock_gap);
  CGFloat given[k_panels] = {0.0, 0.0, 0.0};
  bool done[k_panels] = {false, false, false};
  for (int left = open_num; left > 0; left--) {
    int least = -1;
    for (int i = 0; i < k_panels; i++) {
      if (wanted[i] > 0.0 && !done[i] && (least < 0 || wanted[i] < wanted[least])) {
        least = i;
      }
    }
    given[least] = MIN(wanted[least], floor(room / left));
    room -= given[least];
    done[least] = true;
  }
  CGFloat y = top;
  for (int i = 0; i < k_panels; i++) {
    if (given[i] > 0.0) {
      _cards[i].frame = CGRectMake(right - width, y, width, given[i]);
      y += given[i] + k_dock_gap;
    }
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Blender's side
 * \{ */

static SHSculptRailView *g_rail = nil;

namespace blender::ed::sharit {

bool sculpt_rail_shown()
{
  return g_shown.load();
}

namespace sculpt_rail {

void refresh_soon()
{
  g_refresh_asked.store(true);
}

void panel_set_open(const Panel panel, const bool open)
{
  const int index = int(panel);
  if (index < 0 || index >= k_panels) {
    return;
  }
  g_open[index] = open;
  [g_rail sk_setPanel:index open:open];
  refresh_soon();
}

bool panel_is_open(const Panel panel)
{
  const int index = int(panel);
  return index >= 0 && index < k_panels && g_open[index];
}

}  // namespace sculpt_rail

void sculpt_rail_tick(bContext *C)
{
  /* Shown in the SHARiT style while the window's main editor is a 3D view. */
  bool want = U.interface_style.style == USER_INTERFACE_STYLE_NATIVE_IOS &&
              !SHARIT_DEV_SWITCH("sculpt_rail_off_");
  if (want) {
    wmWindowManager *wm = CTX_wm_manager(C);
    wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
    bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
    ScrArea *area = screen ? frame_main_area(screen) : nullptr;
    want = area != nullptr && area->spacetype == SPACE_VIEW3D;
  }
  g_shown.store(want);

  static double last = 0.0;
  const double now = CACurrentMediaTime();
  const bool asked = g_refresh_asked.exchange(false);
  if (!asked && now - last < 0.2) {
    return;
  }
  last = now;
  /* UIKit work on the next run-loop turn, outside Blender's draw. */
  dispatch_async(dispatch_get_main_queue(), ^{
    bContext *C2 = main_context();
    if (C2 == nullptr) {
      return;
    }
    if (want && g_rail == nil) {
      if (UIWindow *blender = blender_window()) {
        kit_setup((__bridge void *)blender);
      }
      if (UIView *container = native_container()) {
        g_rail = [[SHSculptRailView alloc] initWithFrame:container.bounds];
        [container addSubview:g_rail];
        trace("sculpt rail: shown");
      }
    }
    else if (!want && g_rail != nil) {
      [g_rail removeFromSuperview];
      g_rail = nil;
      native_container_tidy();
      trace("sculpt rail: removed");
    }
    if (g_rail) {
      [g_rail sk_refreshWithContext:C2];
    }
  });
}

}  // namespace blender::ed::sharit

/** \} */

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * What the native panels (`sharit_panels.mm`) share with their development self-test
 * (`sharit_panels_check.mm`, bench-only): a live row, the host view's interface, the helpers the
 * self-test calls and the entry point between the two files, in the namespace
 * `blender::ed::sharit::panels_private` (the Objective-C class is at global scope: it cannot be
 * in one). Private to those two files; nothing else includes it.
 */

#pragma once

#import <UIKit/UIKit.h>

#include <functional>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include "BKE_context.hh"

#import "SKPanel.h"

#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"

/* Blender's own lines that make a new panel and give it its place, lifted out of
 * `ui::panel_begin` (`interface_panel.cc`, marked SHARiT there; it is defined above
 * `panel_begin`, which calls it). Declared here and not in Blender's `UI_interface_c.hh`, so the
 * fix touches one file of Blender's. Used by a section's first header tap
 * (`sharit_panels.mm`, #blender_panel_ensure). */
namespace blender {
struct Panel;
struct PanelType;
namespace ui {
Panel *panel_ensure(ListBaseT<Panel> *lb, PanelType *pt, Panel *after);
}  // namespace ui
}  // namespace blender

using namespace blender;
using namespace blender::ed::sharit;

/* -------------------------------------------------------------------- */
/** \name Live Rows
 * \{ */

namespace blender::ed::sharit::panels_private {

struct LiveRow {
  const RowDesc *desc = nullptr;
  std::string key; /* Section id + row index (+ property for automatic rows). */
  Binding binding;
  PropInfo info;
  double factor = 1.0; /* Display units per internal unit. */
  bool active = true;
  /** Blender's `enabled` (the row's condition): false, the controls can't be edited. */
  bool enabled = true;
  /** The row's leading switch (`leading`): the controls are dimmed while it is off. */
  Binding leading;
  /* Controls: one per component for vectors. */
  NSMutableArray<UIView *> *controls = nil;
  NSMutableArray<UIView *> *decorators = nil;
  /* Trailing toggles (lock icons) and their bindings. */
  std::vector<Binding> trailing;
  std::vector<int> trailing_index;
  NSMutableArray<SKToggleButton *> *trailing_views = nil;
  /* Per trailing toggle: (enum_on, enum_off) for an enum's toggle, (-1, -1) for a boolean. */
  std::vector<std::pair<int, int>> trailing_enum;
  /* (editors, 12-09) Per trailing toggle: the boolean gating it (#TrailingDesc::active; invalid:
   * none), and whether it gates while off ("not <prop>"). */
  std::vector<Binding> trailing_gate;
  std::vector<bool> trailing_gate_not;
  SKPropertyRow *row_view = nil;
};

}  // namespace blender::ed::sharit::panels_private

/** \} */

/* -------------------------------------------------------------------- */
/** \name Host View
 * \{ */

@interface SHPanelHost : UIView
/** Blender's region, editor and window, found now from the host's place (F2: the host keeps
 * their names, `keys::Place`, never their pointers; null when gone). Use at once. (`wmWin`, not
 * `window`: that would override UIView's `-window`, and UIKit would get this C pointer where it
 * expects a UIWindow; it crashed retaining it during trait updates.) */
- (ARegion *)region;
- (ScrArea *)area;
- (wmWindow *)wmWin;
/** The host's place: these three as they are now, named. */
- (void)sk_setWin:(wmWindow *)win area:(ScrArea *)area region:(ARegion *)region;
- (const blender::ed::sharit::keys::Place &)place;
/** The address of the region this host registered as native with the frame
 * (`frame_region_native_set`), to take it off again: a number, never read through (the region
 * may be freed by then). 0: none. */
@property(nonatomic) uintptr_t nativeRegionAddress;
@property(nonatomic, strong) SKSectionStack *stack;
@property(nonatomic, copy) NSString *signature;
/** The panel description this host shows ("properties_object", "properties_modifiers", ...). */
@property(nonatomic, copy) NSString *panelSetName;
/** A row's property changed on Blender's message bus since the last refresh. */
@property(nonatomic) BOOL messagePending;
/** Refreshes that message-bus changes caused (development count). */
@property(nonatomic) int messageRefreshCount;
/** Refreshes in place if a message-bus change is pending (returns whether it did). */
- (BOOL)sk_applyPendingMessagesWithContext:(bContext *)C;
/** Drops this host's message-bus subscriptions (before it goes away). */
- (void)sk_unsubscribe;
@property(nonatomic) double lastRefreshMs;
@property(nonatomic) double lastBuildMs;
@property(nonatomic) int buildCount;
@property(nonatomic) int refreshCount;
- (std::vector<panels_private::LiveRow> &)rows;
/** Operator buttons built, as (section id, operator idname), for the parity check. */
- (std::vector<std::pair<std::string, std::string>> &)operatorRows;
/** The Blender panel a section's rows belong to (an `each` section's parent). */
- (std::string)panelIdFor:(const std::string &)section_id;
- (void)refreshWithContext:(bContext *)C;
/** While it is the open popover's content: the popover as tall as the rows (-=S=- 12-06). */
- (void)sk_fitPopoverAnimated:(BOOL)animated;
/** A rows host (#panel_rows_view): the node its `node` and `tree` roots are, no background and no
 * scrolling of its own (the view that holds it sizes it by #sk_rowsHeight). */
- (void)sk_setRowsNode:(const PointerRNA &)node;
- (CGFloat)sk_rowsHeight;
- (NSString *)sk_curvePointsKey;
- (void)sk_decoratorTapped:(size_t)row_index component:(int)component;
- (door::Where)sk_where;
- (void)sk_queueOperator:(const char *)idname
                     row:(size_t)row_index
               component:(int)component
                     all:(int)all;
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Helpers of `sharit_panels.mm` the self-test calls
 * \{ */

namespace blender::ed::sharit::panels_private {

/** The hosts showing, by their region. */
std::map<keys::Place, SHPanelHost *> &hosts();
/** Runs `fn` with the context's window, area and region set, then restores them. */
void with_region_context(bContext *C,
                         wmWindow *win,
                         ScrArea *area,
                         ARegion *region,
                         const std::function<void()> &fn);
/** A row by its property identifier, generated rows included. */
LiveRow *st_find_any(SHPanelHost *host, const char *identifier);
/** Whether any window's screen has a temporary region open other than its tooltip. */
bool blender_popup_open();
/** The window running one of Blender's eyedroppers (they all set the eyedropper cursor). */
wmWindow *blender_eyedropper_window();
/** Ends a running eyedropper as Esc does (its modal map's Cancel). */
void blender_eyedropper_cancel();
/** The eyedropper's native bar was shown (the self-test clears it, then looks). */
extern bool g_eyedropper_bar_seen;

}  // namespace blender::ed::sharit::panels_private

/** \} */

/* -------------------------------------------------------------------- */
/** \name Self-test (`sharit_panels_check.mm`; asked for by the panels' tick)
 * \{ */

namespace blender::ed::sharit::panels_private {

/** Looks for `Documents/sharit_panels_selftest_request` (once a second) and runs the self-test. */
void selftest_poll(bContext *C);

}  // namespace blender::ed::sharit::panels_private

/** \} */

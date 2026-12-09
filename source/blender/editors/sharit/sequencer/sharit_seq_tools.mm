/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline: the tool control. A glass segmented control over the
 * canvas with the timeline's tools from Blender's toolbar (`SEQUENCER_PT_tools_active`, the
 * timeline's view): Select | Blade | Slip. It sets the workspace's tool as Blender's toolbar does
 * (`WM_toolsystem_ref_set_by_id`), so the tool's own keymap runs: with Blade or Slip, every touch
 * on the strips goes to Blender (a tap with Blade cuts there, a drag with Slip slips the strip's
 * contents). It follows the tool when it is changed elsewhere. One control per region, made on
 * the next run-loop turn (never inside Blender's draw) and handed to the canvas host, which keeps
 * it over the canvas and removes it with the host.
 */

#import <UIKit/UIKit.h>

#include <cstring>
#include <string>

#include "BLI_map.hh"
#include "BLI_set.hh"

#include "BKE_context.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_workspace_types.h"

#include "ED_screen.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"

#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn. */
#include "../node/sharit_node_intern.hh" /* find_region. */
#include "sharit_seq_intern.hh"

#import "SKItems.h"
#import "SKSegmented.h"

using namespace blender;
using namespace blender::ed::sharit;

/** Blender's names and ids of the timeline's tools, in the control's order. */
static const char *const g_tool_ids[] = {"builtin.select_box", "builtin.blade", "builtin.slip"};

@interface SHSeqToolTarget : NSObject
@property(nonatomic, assign) const ARegion *region;
- (void)toolChanged:(SKSegmentedControl *)control;
@end

@implementation SHSeqToolTarget
- (void)toolChanged:(SKSegmentedControl *)control
{
  const NSInteger index = control.selectedIndex;
  if (index < 0 || index >= NSInteger(std::size(g_tool_ids))) {
    return;
  }
  seq_tool_set(*self.region, g_tool_ids[index]);
}
@end

namespace blender::ed::sharit {

namespace {

struct Control {
  SKSegmentedControl *control;
  SHSeqToolTarget *target;
};

Map<const ARegion *, Control> &controls()
{
  static Map<const ARegion *, Control> map;
  return map;
}

/** The active tool's id the gestures last saw (`seq_tool_note`). */
std::string &tool_seen()
{
  static std::string id;
  return id;
}

}  // namespace

SeqTool seq_tool()
{
  const std::string &id = tool_seen();
  if (id == "builtin.blade") {
    return SeqTool::Blade;
  }
  if (id == "builtin.slip") {
    return SeqTool::Slip;
  }
  return SeqTool::Select;
}

void seq_tool_note(const bContext &C, const ARegion &region)
{
  const bToolRef *tref = WM_toolsystem_ref_from_context(&C);
  tool_seen() = tref ? tref->idname : "";
  const Control *c = controls().lookup_ptr(&region);
  if (c == nullptr) {
    return;
  }
  const NSInteger index = NSInteger(seq_tool());
  SKSegmentedControl *control = c->control;
  if (control.selectedIndex != index) {
    dispatch_async(dispatch_get_main_queue(), ^{
      control.selectedIndex = index;
    });
  }
}

void seq_tool_set(const ARegion &region, const char *idname)
{
  const ARegion *region_ptr = &region;
  next_turn([region_ptr, idname = std::string(idname)](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_SEQ) {
      return;
    }
    ARegion *region = const_cast<ARegion *>(region_ptr);
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
    WM_toolsystem_ref_set_by_id(C, idname.c_str());
    tool_seen() = idname;
    ED_region_tag_redraw(region);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

void seq_tools_ensure(ARegion &region)
{
  /* The host removes its overlay views with it; a new host (a new region) gets a new control. */
  static Set<const ARegion *> placed;
  if (!placed.add(&region)) {
    return;
  }
  ARegion *region_ptr = &region;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!node::find_region(region_ptr, nullptr, nullptr)) {
      placed.remove(region_ptr);
      return;
    }
    NSArray<SKEnumItem *> *items = @[
      [SKEnumItem itemWithIdentifier:@"SELECT" name:@"Select" icon:nil],
      [SKEnumItem itemWithIdentifier:@"BLADE" name:@"Blade" icon:nil],
      [SKEnumItem itemWithIdentifier:@"SLIP" name:@"Slip" icon:nil],
    ];
    SKSegmentedControl *control = [[SKSegmentedControl alloc] initWithItems:items];
    control.content = SKSegmentContentText;
    control.glassBackground = YES;
    control.selectedIndex = NSInteger(seq_tool());
    SHSeqToolTarget *target = [[SHSeqToolTarget alloc] init];
    target.region = region_ptr;
    [control addTarget:target
                  action:@selector(toolChanged:)
        forControlEvents:UIControlEventValueChanged];
    /* (The kit's control gives its size as its intrinsic size, as the node canvas's.) */
    CGSize size = control.intrinsicContentSize;
    if (size.width < 44.0 || size.height < 28.0) {
      size = CGSizeMake(MAX(size.width, 240.0), MAX(size.height, 36.0));
    }
    control.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                               UIViewAutoresizingFlexibleRightMargin;
    /* Under the ruler band, at the canvas's top left (points). */
    control.frame = CGRectMake(16.0, 48.0, size.width, size.height);
    canvas::overlay_view_add(*region_ptr, (__bridge void *)control);
    controls().add_overwrite(region_ptr, Control{control, target});
  });
}

}  // namespace blender::ed::sharit

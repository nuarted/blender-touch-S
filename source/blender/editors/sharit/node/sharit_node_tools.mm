/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: the tool-mode control (P2). A glass segmented control over the
 * canvas, with Blender's names: Select | Cut Links | Mute Links | Add Reroute. In Select, touches on
 * nodes and sockets go to Blender's own operators; in the others a stroke runs Blender's gesture
 * operator with the stroke as its path (`sharit_node_gestures.cc`). One control per region, made on
 * the next run-loop turn (never inside Blender's draw) and handed to the canvas host, which keeps
 * it over the canvas and removes it with the host.
 */

#import <UIKit/UIKit.h>

#include <string>

#include "BLI_listbase_iterator.hh"
#include "BLI_map.hh"
#include "BLI_set.hh"

#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"

#include "RNA_access.hh"

#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"

#include "WM_api.hh"

#include "../sharit_door.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_keys.hh"
#include "sharit_node_intern.hh"

#import "SKItems.h"
#import "SKSegmented.h"


using namespace blender;
using namespace blender::ed::sharit;

@interface SHNodeToolTarget : NSObject
- (void)modeChanged:(SKSegmentedControl *)control;
@end

@implementation SHNodeToolTarget
- (void)modeChanged:(SKSegmentedControl *)control
{
  const NSInteger index = control.selectedIndex;
  node::tool_mode() = index >= 0 && index <= 6 ? node::ToolMode(index) : node::ToolMode::Select;
}
@end

namespace blender::ed::sharit::node {

bool node_part_on(const char * /*part*/)
{
  /* Every part is on. (Each had a development switch, `sharit_nodes_<part>_off_`, back to
   * Blender's drawing of it, for comparisons: gone with F6, 12-05.) */
  return true;
}

bool find_region(const ARegion *region, wmWindow **r_win, ScrArea **r_area)
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      for (const ARegion &r : area.regionbase) {
        if (&r == region) {
          if (r_win) {
            *r_win = &win;
          }
          if (r_area) {
            *r_area = &area;
          }
          return true;
        }
      }
    }
  }
  return false;
}

keys::Place region_place(const ARegion &region)
{
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  if (!find_region(&region, &win, &area)) {
    return {};
  }
  return keys::Place::of(win, area, &region);
}

std::optional<keys::PlaceFound> place_found(const keys::Place &place)
{
  const bContext *C = door::context();
  if (C == nullptr || !place.is_set()) {
    return std::nullopt;
  }
  std::optional<keys::PlaceFound> found = place.resolve(C);
  if (!found || found->area == nullptr || found->region == nullptr) {
    return std::nullopt;
  }
  return found;
}

ARegion *place_region(const keys::Place &place)
{
  const std::optional<keys::PlaceFound> found = place_found(place);
  return found ? found->region : nullptr;
}

bool place_alive(const keys::Place &place)
{
  return place_region(place) != nullptr;
}

keys::Data tree_key(const bNodeTree &ntree)
{
  const PointerRNA ptr = RNA_id_pointer_create(const_cast<ID *>(&ntree.id));
  return keys::Data::of(ptr).value_or(keys::Data{});
}

NodeKey NodeKey::of(const bNodeTree &ntree, const bNode &node)
{
  NodeKey key;
  key.tree = tree_key(ntree);
  key.identifier = node.identifier;
  return key;
}

bool NodeKey::is_tree(const bNodeTree &ntree) const
{
  return tree.is_set() && tree_key(ntree) == tree;
}

bNode *NodeKey::in(bNodeTree &ntree) const
{
  return is_tree(ntree) ? ntree.node_by_id(identifier) : nullptr;
}

static SHNodeToolTarget *tool_target()
{
  static SHNodeToolTarget *target = [[SHNodeToolTarget alloc] init];
  return target;
}

/** The control placed for each region (F2: by the region's place, not its address). */
static Map<keys::Place, SKSegmentedControl *> &tool_controls()
{
  static Map<keys::Place, SKSegmentedControl *> map;
  return map;
}

void tools_set_mode(const ARegion &region, const int mode)
{
  SKSegmentedControl *control = tool_controls().lookup_default(region_place(region), nil);
  if (control != nil) {
    control.selectedIndex = mode;
    [control sendActionsForControlEvents:UIControlEventValueChanged];
  }
  else {
    tool_mode() = ToolMode(std::clamp(mode, 0, 6));
  }
}

float tools_top_room_pt(const ARegion &region)
{
  /* (The control at 16 pt from the top, the path label beside it in the same row; 8 pt under.) */
  SKSegmentedControl *control = tool_controls().lookup_default(region_place(region), nil);
  const CGFloat bottom = (control != nil && !control.hidden) ? CGRectGetMaxY(control.frame) :
                                                               16.0 + 50.0;
  return float(bottom + 8.0);
}

void tools_ensure(ARegion &region)
{
  /* The host removes its overlay views with it, and a host is made anew whenever the region
   * comes back to native drawing (a tree after none, back from Blender's own drawing, an editor
   * put full screen): so the test is whether the host holds the control NOW, not whether one was
   * ever placed for this region. (Until 11-29 it was "placed once per region address": the strip
   * was missing for good after the host was remade, and a freed region's address reused by a new
   * one got none at all.) */
  const keys::Place place = region_place(region);
  if (!place.is_set()) {
    return;
  }
  SKSegmentedControl *held = tool_controls().lookup_default(place, nil);
  if (held != nil && canvas::overlay_view_held(region, (__bridge const void *)held)) {
    return;
  }
  /* One placing on its way per region. (Static: the block below reaches it.) */
  static Set<keys::Place> pending;
  if (!pending.add(place)) {
    return;
  }
  /* (The block keeps the place, found again when it runs: the region may be gone by then.) */
  dispatch_async(dispatch_get_main_queue(), ^{
    pending.remove(place);
    ARegion *region_now = place_region(place);
    if (region_now == nullptr) {
      tool_controls().remove(place);
      return;
    }
    /* Controls of places gone (a file load, a closed editor) go now. */
    drop_gone_places(tool_controls());
    SKSegmentedControl *now = tool_controls().lookup_default(place, nil);
    if (now != nil && canvas::overlay_view_held(*region_now, (__bridge const void *)now)) {
      return;
    }
    NSArray<SKEnumItem *> *items = @[
      [SKEnumItem itemWithIdentifier:@"SELECT" name:@"Select" icon:nil],
      [SKEnumItem itemWithIdentifier:@"LINKS_CUT" name:@"Cut Links" icon:nil],
      [SKEnumItem itemWithIdentifier:@"LINKS_MUTE" name:@"Mute Links" icon:nil],
      [SKEnumItem itemWithIdentifier:@"ADD_REROUTE" name:@"Add Reroute" icon:nil],
      [SKEnumItem itemWithIdentifier:@"SELECT_LASSO" name:@"Lasso" icon:nil],
      [SKEnumItem itemWithIdentifier:@"SELECT_CIRCLE" name:@"Circle" icon:nil],
      [SKEnumItem itemWithIdentifier:@"ANNOTATE" name:@"Annotate" icon:nil],
    ];
    SKSegmentedControl *control = [[SKSegmentedControl alloc] initWithItems:items];
    control.content = SKSegmentContentText;
    control.glassBackground = YES;
    control.selectedIndex = NSInteger(tool_mode());
    [control addTarget:tool_target()
                  action:@selector(modeChanged:)
        forControlEvents:UIControlEventValueChanged];
    /* The kit's control gives its size as its intrinsic size (`sizeToFit` leaves it empty: the
     * control was there but nothing showed, first device run 2026-11-23). */
    CGSize size = control.intrinsicContentSize;
    if (size.width < 44.0 || size.height < 28.0) {
      size = CGSizeMake(MAX(size.width, 420.0), MAX(size.height, 36.0));
    }
    /* Top center of the canvas, under the editor's header group (the host keeps overlay views
     * where they are put, in the canvas view's points). */
    control.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                               UIViewAutoresizingFlexibleRightMargin;
    control.frame = CGRectMake(16.0, 16.0, size.width, size.height);
    /* The host keeps its own reference. */
    canvas::overlay_view_add(*region_now, (__bridge void *)control);
    tool_controls().add_overwrite(place, control);
  });
}

}  // namespace blender::ed::sharit::node

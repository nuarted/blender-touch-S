/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the live node bodies. Where the native layout placed a node's
 * buttons (`LayoutReport::bodies`), the panel engine's rows for that node (`panel_rows_view`, the
 * SHARiT's panel engine) are shown in the canvas, in the editor's 2D space (the host's canvas views), when
 * they are large enough to touch: a row of the kit is 44 pt and stands for one row of Blender's,
 * so the rows are live once one of Blender's rows is 44 pt on screen (the level-of-detail rule:
 * every touch target at least 44 pt, HIG). Below that the canvas draws the node without live
 * controls and its settings are edited in the node inspector.
 *
 * Views are never made inside Blender's draw: the draw hands over what the layout placed, and the
 * next run-loop turn makes, moves, refreshes and removes views (a few new ones per turn).
 *
 * Development (`sharit_nodes_bodies_check_`): what is live is written to
 * `Documents/run/sharit_nodes_bodies.txt` (each body's node, its rows' texts, its controls with
 * their size on screen and whether a touch at their middle reaches them), and a request in
 * `Documents/sharit_nodes_bodies_request` ("toggle <node name>") flips that node's first switch
 * through the control's own value-changed action, as a tap does, and answers in
 * `Documents/run/sharit_nodes_bodies_answer.txt`.
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <string>

#include "BLI_map.hh"
#include "BLI_rect.hh"
#include "BLI_fileops.hh"
#include "BLI_time.hh"
#include "BLI_vector.hh"

#include "BKE_node.hh"
#include "BKE_node_runtime.hh"

#include "DNA_ID.h"
#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_screen.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"

#include "../../space_node/node_intern.hh" /* NODE_DY. */
#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh"
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"

#import "sharit_node_dev.hh"

using namespace blender;
using namespace blender::ed::sharit;


/** The kit's standard row, in points. (The body sets are plain rows: no margins of their own.) */
static const CGFloat kKitRowPt = 44.0;
/** New rows views made per run-loop turn (each builds controls). */
static const int kNewBodiesPerTurn = 8;

/**
 * A node body in the canvas: sized as the layout's button area (one unit of the editor's 2D space
 * is one point at the host's zoom 1), holding the rows view scaled so that a kit row is one of
 * Blender's rows. Touches outside the rows' controls pass through to the canvas (pan, select, the
 * node's own drag): only a control takes a touch.
 */
@interface SHNodeBodyView : UIView
@end

@implementation SHNodeBodyView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  for (UIView *v = hit; v != nil && v != self; v = v.superview) {
    if ([v isKindOfClass:UIControl.class]) {
      return hit;
    }
  }
  return nil;
}
@end

namespace blender::ed::sharit::node {

namespace {

struct BodyKey {
  int32_t node_identifier;
  int layout_index;
  uint64_t hash() const
  {
    return get_default_hash(node_identifier, layout_index);
  }
  friend bool operator==(const BodyKey &a, const BodyKey &b)
  {
    return a.node_identifier == b.node_identifier && a.layout_index == b.layout_index;
  }
};

struct LiveBody {
  SHNodeBodyView *wrapper = nil;
  UIView *rows = nil;
  float width_pt = 0.0f;
  float2 anchor = float2(0.0f);
  float2 size = float2(0.0f);
};

struct RegionBodies {
  uint32_t tree_uid = 0;
  Map<BodyKey, LiveBody> live;
  /** The last draw's bodies and zoom, waiting for the next turn. */
  Vector<BodyRect> wanted;
  float points_per_unit = 0.0f;
  rctf visible = {};
  bool pass_pending = false;
  double last_refresh_time = 0.0;
};

/** Each region's bodies (F2: by the region's place, not its address). */
Map<keys::Place, RegionBodies> &regions()
{
  static Map<keys::Place, RegionBodies> map;
  return map;
}

/** Blender's view space per kit point in a node body (as `sharit_node_body.cc`). */
float view_per_point()
{
  return float(NODE_DY) / float(kKitRowPt);
}

void body_remove(ARegion &region, LiveBody &body)
{
  if (body.wrapper) {
    canvas::canvas_view_remove(region, (__bridge void *)body.wrapper);
  }
  body.wrapper = nil;
  body.rows = nil;
}

/* -------------------------------------------------------------------- */
/** \name Development check
 * \{ */

void dev_report(RegionBodies &rb, bNodeTree &ntree, const bool zoom_live, const int wanted)
{
  static double last = 0.0;
  const double now = BLI_time_now_seconds();
  NSString *docs = @(documents_dir().c_str());
  NSString *request_path = [docs stringByAppendingPathComponent:@"sharit_nodes_bodies_request"];
  NSString *request = [NSString stringWithContentsOfFile:request_path
                                                encoding:NSUTF8StringEncoding
                                                   error:nil];
  if (request == nil && now - last < 0.5) {
    return;
  }
  last = now;
  NSMutableString *out = [NSMutableString string];
  [out appendFormat:@"row %.1f pt (live from 43.1), live rows %d, wanted %d, live %d\n",
                    float(NODE_DY) * rb.points_per_unit,
                    zoom_live ? 1 : 0,
                    wanted,
                    int(rb.live.size())];
  NSString *answer = nil;
  NSString *toggle_name = nil;
  if ([request hasPrefix:@"toggle "]) {
    toggle_name = [[request substringFromIndex:7]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    answer = [NSString stringWithFormat:@"no live body with a switch on node '%@'", toggle_name];
  }
  for (const auto &item : rb.live.items()) {
    const bNode *node = ntree.node_by_id(item.key.node_identifier);
    const LiveBody &body = item.value;
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSMutableArray<UIControl *> *controls = [NSMutableArray array];
    dev_walk(body.rows, texts, controls);
    [out appendFormat:@"body %s|%d view %.0fx%.0f rows %.0fx%.0f pt texts [%@]\n",
                      node ? node->name : "?",
                      item.key.layout_index,
                      body.size.x,
                      body.size.y,
                      body.rows.bounds.size.width,
                      body.rows.bounds.size.height,
                      [texts componentsJoinedByString:@" | "]];
    for (UIControl *control in controls) {
      [out appendFormat:@"  %@ '%@' value '%@' %@\n",
                        NSStringFromClass(control.class),
                        control.accessibilityLabel ?: @"",
                        control.accessibilityValue ?: @"",
                        dev_touch(control)];
    }
    if (toggle_name && node && [toggle_name isEqualToString:@(node->name)]) {
      if (NSString *done = dev_toggle_first_switch(body.rows)) {
        answer = [NSString stringWithFormat:@"toggled on node '%@': %@", toggle_name, done];
        toggle_name = nil;
      }
    }
  }
  NSString *run = [docs stringByAppendingPathComponent:@"run"];
  [out writeToFile:[run stringByAppendingPathComponent:@"sharit_nodes_bodies.txt"]
        atomically:YES
          encoding:NSUTF8StringEncoding
             error:nil];
  if (request != nil) {
    [NSFileManager.defaultManager removeItemAtPath:request_path error:nil];
    [(answer ?: [@"unknown request: " stringByAppendingString:request])
        writeToFile:[run stringByAppendingPathComponent:@"sharit_nodes_bodies_answer.txt"]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
  }
}

/** \} */

/** Development (`sharit_nodes_timing_`): a pass's start and duration in the timing file. */
struct PassTiming {
  const char *name;
  double start;
  int *count;
  PassTiming(const char *n, int *c) : name(n), start(BLI_time_now_seconds()), count(c) {}
  ~PassTiming()
  {
    if (!SHARIT_DEV_SWITCH("sharit_nodes_timing_")) {
      return;
    }
    const double end = BLI_time_now_seconds();
    const std::string path = documents_dir() + "/run/sharit_nodes_timing.txt";
    if (FILE *f = BLI_fopen(path.c_str(), "a")) {
      fprintf(f, "pass %s %.6f %.3f %d\n", name, start, (end - start) * 1000.0, count ? *count : 0);
      fclose(f);
    }
  }
};

void sync_pass(const keys::Place &place)
{
  int timed_made = 0;
  PassTiming timing("bodies", &timed_made);
  RegionBodies *found = regions().lookup_ptr(place);
  if (found == nullptr) {
    return;
  }
  RegionBodies &rb = *found;
  rb.pass_pending = false;
  const std::optional<keys::PlaceFound> at = place_found(place);
  if (!at || at->area->spacetype != SPACE_NODE) {
    /* The region is gone: the host removed its views with it. Bodies of other places gone (a
     * file load, a closed editor) go too. */
    regions().remove(place);
    drop_gone_places(regions());
    return;
  }
  ScrArea *area = at->area;
  ARegion &region = *at->region;
  SpaceNode *snode = reinterpret_cast<SpaceNode *>(area->spacedata.first());
  bNodeTree *ntree = snode ? snode->edittree : nullptr;
  if (ntree == nullptr || ntree->id.session_uid != rb.tree_uid) {
    /* Another tree is shown now: its draw hands over its own bodies. */
    for (LiveBody &body : rb.live.values()) {
      body_remove(region, body);
    }
    rb.live.clear();
    return;
  }

  /* Live once one of Blender's rows is a kit row (44 pt) on screen. */
  const float k = view_per_point();
  const bool zoom_live = float(NODE_DY) * rb.points_per_unit >= float(kKitRowPt) * 0.98f;
  const double now = BLI_time_now_seconds();
  const bool refresh = now - rb.last_refresh_time >= 0.25;
  if (refresh) {
    rb.last_refresh_time = now;
  }

  Map<BodyKey, const BodyRect *> wanted;
  if (zoom_live) {
    for (const BodyRect &rect : rb.wanted) {
      rctf r;
      BLI_rctf_init(&r, rect.x, rect.x + rect.width, rect.y_top - rect.height, rect.y_top);
      if (BLI_rctf_isect(&rb.visible, &r, nullptr)) {
        wanted.add({rect.node_identifier, rect.layout_index}, &rect);
      }
    }
  }

  /* Bodies no longer wanted (out of view, zoomed out, the node gone). */
  Vector<BodyKey> gone;
  for (const auto &item : rb.live.items()) {
    if (!wanted.contains(item.key) || ntree->node_by_id(item.key.node_identifier) == nullptr) {
      gone.append(item.key);
    }
  }
  for (const BodyKey &key : gone) {
    body_remove(region, *rb.live.lookup_ptr(key));
    rb.live.remove(key);
  }

  int made = 0;
  bool more = false;
  for (const auto &item : wanted.items()) {
    const BodyRect &rect = *item.value;
    bNode *node = ntree->node_by_id(rect.node_identifier);
    if (node == nullptr) {
      continue;
    }
    PointerRNA node_ptr = body_root_pointer(*ntree, *node, rect.layout_index);
    const float2 anchor(rect.x, rect.y_top);
    const float2 size(rect.width, rect.height);
    const float width_pt = rect.width / k;
    LiveBody *body = rb.live.lookup_ptr(item.key);
    if (body && std::abs(body->width_pt - width_pt) > 0.5f) {
      /* The node was resized: rows for the new width. */
      body_remove(region, *body);
      rb.live.remove(item.key);
      body = nullptr;
    }
    if (body == nullptr) {
      if (made >= kNewBodiesPerTurn) {
        more = true;
        continue;
      }
      const std::string set_name = body_set_name(*node, rect.layout_index);
      if (set_name.empty()) {
        continue;
      }
      UIView *rows = (__bridge_transfer UIView *)panel_rows_view(
          set_name.c_str(), node_ptr, at->win, area, &region, width_pt);
      if (rows == nil) {
        continue;
      }
      made++;
      timed_made = made;
      LiveBody fresh;
      fresh.rows = rows;
      fresh.width_pt = width_pt;
      fresh.anchor = anchor;
      fresh.size = size;
      fresh.wrapper = [[SHNodeBodyView alloc] initWithFrame:CGRectMake(0, 0, size.x, size.y)];
      /* The rows at their own size, scaled about their top left corner (plain rows: their
       * controls start where Blender's buttons do). */
      rows.layer.anchorPoint = CGPointZero;
      rows.layer.position = CGPointZero;
      rows.transform = CGAffineTransformMakeScale(k, k);
      [fresh.wrapper addSubview:rows];
      canvas::canvas_view_add(region, (__bridge void *)fresh.wrapper, anchor, size);
      rb.live.add_new(item.key, fresh);
      continue;
    }
    if (refresh) {
      /* Values from Blender again; 0 back: the engine lost the region. */
      const float rows_height = panel_rows_refresh((__bridge void *)body->rows, node_ptr);
      if (!(rows_height > 0.0f)) {
        body_remove(region, *body);
        rb.live.remove(item.key);
        continue;
      }
      /* The rows view as tall as its rows are now: it clips to its bounds, so a row that appeared
       * (Mix with another data type) was cut off until the view was built again (seen in the
       * first device run, 2026-11-23). Its top left corner stays where it is (the anchor point). */
      CGRect rows_bounds = body->rows.bounds;
      if (std::abs(rows_bounds.size.height - CGFloat(rows_height)) > 0.5) {
        rows_bounds.size.height = CGFloat(rows_height);
        body->rows.bounds = rows_bounds;
      }
    }
    if (body->anchor != anchor || body->size != size) {
      body->anchor = anchor;
      body->size = size;
      canvas::canvas_view_move(region, (__bridge void *)body->wrapper, anchor, size);
    }
  }
  if (more) {
    /* The rest on the following turns: the next draw hands the bodies over again. */
    ED_region_tag_redraw(&region);
  }
  if (SHARIT_DEV_SWITCH("sharit_nodes_bodies_check_")) {
    dev_report(rb, *ntree, zoom_live, int(wanted.size()));
  }
}

}  // namespace

void bodies_sync(const ARegion &region,
                 const bNodeTree &ntree,
                 const Span<BodyRect> bodies,
                 const float points_per_view_unit)
{
  const keys::Place place = region_place(region);
  if (!place.is_set()) {
    return;
  }
  RegionBodies &rb = regions().lookup_or_add_default(place);
  rb.tree_uid = ntree.id.session_uid;
  rb.wanted = Vector<BodyRect>(bodies);
  rb.points_per_unit = points_per_view_unit;
  rb.visible = region.v2d.cur;
  if (rb.pass_pending) {
    return;
  }
  rb.pass_pending = true;
  next_turn([place](bContext * /*C*/) { sync_pass(place); });
}

bool bodies_is_live(const keys::Place &place,
                    const int32_t node_identifier,
                    const int layout_index)
{
  const RegionBodies *rb = regions().lookup_ptr(place);
  return rb != nullptr && rb->live.contains({node_identifier, layout_index});
}

void bodies_clear(const ARegion &region)
{
  /* No live rows for the region now. When the canvas went with it the host removed its views
   * with itself; when only the rows went off (the switch, the native layout) the canvas is still
   * there and they are taken out of it (the host does that on the main queue, and does nothing
   * for a region it no longer has). */
  const keys::Place place = region_place(region);
  if (RegionBodies *rb = regions().lookup_ptr(place)) {
    ARegion &mutable_region = const_cast<ARegion &>(region);
    for (LiveBody &body : rb->live.values()) {
      body_remove(mutable_region, body);
    }
    regions().remove(place);
  }
}

}  // namespace blender::ed::sharit::node

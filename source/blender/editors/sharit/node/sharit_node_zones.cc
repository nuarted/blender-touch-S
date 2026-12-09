/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P4: the outlines of Geometry Nodes' zones (Repeat, Simulation, For
 * Each Element, Closure, ...). As Blender's `find_bounds_by_zone_recursive` and
 * `node_draw_zones_and_frames`: a zone's outline is the convex hull around its nodes (padded), its
 * child zones' outlines and three quarters of its input and output nodes, with rounded corners;
 * the canvas fills it with the zone's theme color over the ground and strokes it (red while the
 * zone is invalid). Smaller zones and frames are drawn over larger ones.
 */

#include <cfloat>
#include <cmath>
#include <optional>

#include "BLI_convexhull_2d.hh"
#include "BLI_math_vector.hh"
#include "BLI_rect.hh"
#include "BLI_vector.hh"

#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_node_tree_zones.hh"

#include "DNA_node_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_node.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"

#include "../../space_node/node_intern.hh" /* BASIS_RAD, the dragged link's points. */
#include "sharit_node_intern.hh"

namespace blender::ed::sharit::node {

using bke::bNodeTreeZone;
using bke::bNodeTreeZones;

namespace {

/* Blender's `NODE_ZONE_PADDING` and `ZONE_ZONE_PADDING` (`node_draw.cc`). */
float node_zone_padding()
{
  return float(UI_UNIT_X);
}
float zone_zone_padding()
{
  return 0.3f * float(UI_UNIT_X);
}

void add_rect_corners(Vector<float2> &points, const rctf &rect)
{
  points.append({rect.xmin, rect.ymin});
  points.append({rect.xmin, rect.ymax});
  points.append({rect.xmax, rect.ymin});
  points.append({rect.xmax, rect.ymax});
}

void zone_hull(const SpaceNode &snode,
               const bNodeTreeZone &zone,
               MutableSpan<Vector<float2>> hull_by_zone)
{
  Vector<float2> &hull = hull_by_zone[zone.index];
  if (!hull.is_empty()) {
    return;
  }
  Vector<float2> points;
  for (const bNodeTreeZone *child : zone.child_zones) {
    zone_hull(snode, *child, hull_by_zone);
    for (const float2 &pos : hull_by_zone[child->index]) {
      rctf rect;
      BLI_rctf_init_pt_radius(&rect, pos, zone_zone_padding());
      add_rect_corners(points, rect);
    }
  }
  for (const int node_id : zone.child_node_ids) {
    const bNode *node = snode.edittree->node_by_id(node_id);
    if (node == nullptr) {
      continue;
    }
    rctf rect = node->runtime->draw_bounds;
    BLI_rctf_pad(&rect, node_zone_padding(), node_zone_padding());
    add_rect_corners(points, rect);
  }
  if (const bNode *input = zone.input_node()) {
    const rctf &bounds = input->runtime->draw_bounds;
    rctf rect = bounds;
    BLI_rctf_pad(&rect, node_zone_padding(), node_zone_padding());
    rect.xmin = math::interpolate(bounds.xmin, bounds.xmax, 0.25f);
    add_rect_corners(points, rect);
  }
  if (const bNode *output = zone.output_node()) {
    const rctf &bounds = output->runtime->draw_bounds;
    rctf rect = bounds;
    BLI_rctf_pad(&rect, node_zone_padding(), node_zone_padding());
    rect.xmax = math::interpolate(bounds.xmin, bounds.xmax, 0.75f);
    add_rect_corners(points, rect);
  }
  /* A link being dragged out of the zone stretches it, as Blender's. */
  if (snode.runtime && snode.runtime->linkdrag) {
    for (const bNodeLink &link : snode.runtime->linkdrag->links) {
      if (link.fromnode == nullptr) {
        continue;
      }
      if (zone.contains_node_recursively(*link.fromnode) &&
          zone.output_node_id != link.fromnode->identifier)
      {
        const float2 pos = space_node::node_link_bezier_points_dragged(snode, link)[3];
        rctf rect;
        BLI_rctf_init_pt_radius(&rect, pos, node_zone_padding());
        add_rect_corners(points, rect);
      }
    }
  }
  if (points.size() < 3) {
    return;
  }
  Vector<int> indices(points.size());
  const int hull_num = BLI_convexhull_2d(points, indices.data());
  for (const int i : IndexRange(hull_num)) {
    hull.append(points[indices[i]]);
  }
}

/** The hull with its corners rounded (five segments each, Blender's fillet of `BASIS_RAD`). */
Vector<float2> rounded(const Span<float2> hull)
{
  Vector<float2> out;
  const int num = int(hull.size());
  const float radius = BASIS_RAD;
  constexpr int segments = 5;
  for (const int i : IndexRange(num)) {
    const float2 prev = hull[(i + num - 1) % num], cur = hull[i], next = hull[(i + 1) % num];
    const float len_in = math::distance(prev, cur), len_out = math::distance(cur, next);
    if (len_in < 1e-4f || len_out < 1e-4f) {
      out.append(cur);
      continue;
    }
    const float r = std::min({radius, 0.5f * len_in, 0.5f * len_out});
    const float2 a = cur + (prev - cur) * (r / len_in);
    const float2 b = cur + (next - cur) * (r / len_out);
    /* A quadratic curve from `a` to `b` with the corner as its control point. */
    for (int s = 0; s <= segments; s++) {
      const float t = float(s) / float(segments), u = 1.0f - t;
      out.append(u * u * a + 2.0f * u * t * cur + t * t * b);
    }
  }
  return out;
}

}  // namespace

Vector<ZoneOutline> zone_outlines(const SpaceNode &snode, const bNodeTree &ntree)
{
  Vector<ZoneOutline> outlines;
  const bNodeTreeZones *zones = ntree.zones();
  if (zones == nullptr) {
    /* The last valid ones while the tree's zones are broken (Blender's backup). */
    zones = ntree.runtime->last_valid_zones.get();
  }
  if (zones == nullptr || zones->zones.is_empty() || snode.edittree == nullptr) {
    return outlines;
  }
  Array<Vector<float2>> hull_by_zone(zones->zones.size());
  for (const int zone_i : zones->zones.index_range()) {
    const bNodeTreeZone &zone = *zones->zones[zone_i];
    zone_hull(snode, zone, hull_by_zone);
    const Span<float2> hull = hull_by_zone[zone_i];
    if (hull.size() < 3) {
      continue;
    }
    ZoneOutline outline;
    outline.points = rounded(hull);
    float xmin = FLT_MAX, xmax = -FLT_MAX;
    for (const float2 &p : hull) {
      xmin = std::min(xmin, p.x);
      xmax = std::max(xmax, p.x);
    }
    outline.width = xmax - xmin;
    const bNode *output = zone.output_node();
    const bke::bNodeZoneType *type = output ? bke::zone_type_by_node_type(output->type_legacy) :
                                              nullptr;
    outline.theme_id = type ? type->theme_id : int(TH_REDALERT);
    outline.invalid = zone.output_node_id.has_value() &&
                      ntree.runtime->invalid_zone_output_node_ids.contains(*zone.output_node_id);
    outlines.append(std::move(outline));
  }
  return outlines;
}

}  // namespace blender::ed::sharit::node

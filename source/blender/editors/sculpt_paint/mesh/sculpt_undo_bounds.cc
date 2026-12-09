/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: see `sculpt_undo_bounds.hh`.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <limits>
#include <string>

#include "BLI_index_mask.hh"
#include "BLI_math_vector.hh"
#include "BLI_string.hh"

#include "BKE_paint_bvh.hh"
#include "BKE_sharit_preset_bounds.hh"

#include "sculpt_undo_bounds.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender::ed::sculpt_paint::undo::sharit_bounds {

bool enabled()
{
  return !SHARIT_DEV_SWITCH("undo_bounds_off_");
}

void record_push(StepBounds &step,
                 const bke::pbvh::Tree &pbvh,
                 const int node,
                 const Bounds<float3> &bounds,
                 const int64_t verts_num)
{
  if (step.tree != &pbvh) {
    step.next.clear();
    step.tree = &pbvh;
  }
  /* Not known exact: a node's bounds can already be stale before the stroke (seen on the device:
   * a few nodes per stroke), so the first undo makes them again too. */
  step.next.add(node, {bounds, verts_num, false, 0});
}

const Map<int, KeptBounds> *pushed_nodes(const StepBounds &step, const bke::pbvh::Tree &pbvh)
{
  if (step.tree != &pbvh || step.restores != 0 || step.next.is_empty()) {
    return nullptr;
  }
  /* (A node index beyond the tree: not this tree's nodes.) */
  const int nodes_num = pbvh.nodes_num();
  for (const int node : step.next.keys()) {
    if (node < 0 || node >= nodes_num) {
      return nullptr;
    }
  }
  return &step.next;
}

void before_bounds_update(StepBounds &step,
                          const bke::pbvh::Tree &pbvh,
                          const IndexMask &changed_nodes,
                          const Span<float3> positions)
{
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  if (step.tree != &pbvh) {
    step.next.clear();
    step.last_changed.clear();
    step.tree = &pbvh;
  }
  step.restores++;
  /* Development (`sculpt_verify_`): each preset against the (already restored) vertices. */
  const bool verify = bke::pbvh::sculpt_debug_verify();
  int64_t verify_bad = 0;
  std::string verify_text;
  Map<int, Bounds<float3>> presets;
  Map<int, KeptBounds> next;
  Set<int> changed;
  presets.reserve(changed_nodes.size());
  next.reserve(changed_nodes.size());
  changed.reserve(changed_nodes.size());
  changed_nodes.foreach_index([&](const int i) {
    const int64_t verts_num = nodes[i].all_verts().size();
    if (const KeptBounds *kept = step.next.lookup_ptr(i)) {
      if (kept->exact && kept->verts_num == verts_num) {
        presets.add_new(i, kept->bounds);
        if (verify) {
          Bounds<float3> computed{float3(std::numeric_limits<float>::max()),
                                  float3(std::numeric_limits<float>::lowest())};
          for (const int vert : nodes[i].all_verts()) {
            math::min_max(positions[vert], computed.min, computed.max);
          }
          if (computed.min != kept->bounds.min || computed.max != kept->bounds.max) {
            verify_bad++;
            if (verify_text.size() < 160) {
              verify_text += " node " + std::to_string(i) + " from " +
                             (kept->origin == 0 ? std::string("push") :
                                                  "restore " + std::to_string(kept->origin));
            }
          }
        }
      }
    }
    next.add_new(i, {nodes[i].bounds(), verts_num, step.last_changed.contains(i), step.restores});
    changed.add_new(i);
  });
  step.next = std::move(next);
  step.last_changed = std::move(changed);
  if (verify) {
    char line[256];
    SNPRINTF(line,
             "undo bounds restore %d: %d changed, %d preset, %lld stale%s",
             step.restores,
             int(changed_nodes.size()),
             int(presets.size()),
             (long long)verify_bad,
             verify_text.c_str());
    bke::pbvh::sculpt_debug_log(line);
  }
  bke::pbvh::sharit_preset::set(pbvh, std::move(presets));
}

std::optional<IndexMask> cached_changed_nodes(const StepBounds &step,
                                              const bke::pbvh::Tree &pbvh,
                                              IndexMaskMemory &memory)
{
  if (step.tree != &pbvh || step.changed_nodes.is_empty() ||
      step.changed_nodes_tree_size != pbvh.nodes_num())
  {
    return std::nullopt;
  }
  return IndexMask::from_indices<int>(step.changed_nodes, memory);
}

void cache_changed_nodes(StepBounds &step,
                         const bke::pbvh::Tree &pbvh,
                         const IndexMask &changed_nodes)
{
  if (step.tree != &pbvh) {
    return;
  }
  step.changed_nodes.resize(changed_nodes.size());
  changed_nodes.to_indices<int>(step.changed_nodes);
  step.changed_nodes_tree_size = pbvh.nodes_num();
}

void after_bounds_update()
{
  bke::pbvh::sharit_preset::clear();
}

}  // namespace blender::ed::sculpt_paint::undo::sharit_bounds

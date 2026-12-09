/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup edsculpt
 *
 * SHARiT (plan section A, dense undo): a position undo step keeps, per BVH node, the bounds the
 * node will have after the step's next restore, so an undo or redo doesn't read every vertex of
 * every changed node to make them again (see `BKE_sharit_preset_bounds.hh`).
 *
 * - Each undo or redo hands the kept bounds of the nodes it changes to the bounds update, then
 *   keeps those nodes' bounds from before it: what the next restore (the other way) brings back.
 * - Only bounds known exact are handed on: a stroke can leave a node's bounds stale (before it, or
 *   a neighbor moving a shared vertex), so the first undo and the first redo make them from the
 *   vertices, and every restore after that takes them. (Push-time bounds are recorded, not used:
 *   on the device a few nodes per stroke had stale ones.)
 *
 * Nodes it has nothing for (neighbors sharing a vertex that the step didn't push) are made from
 * their vertices as before. Dense meshes without deform modifiers or shape keys only.
 */

#include "BLI_bounds_types.hh"
#include <optional>

#include "BLI_index_mask.hh"
#include "BLI_vector.hh"
#include "BLI_map.hh"
#include "BLI_set.hh"
#include "BLI_span.hh"
#include "BLI_math_vector_types.hh"

namespace blender::bke::pbvh {
class Tree;
}

namespace blender::ed::sculpt_paint::undo::sharit_bounds {

struct KeptBounds {
  Bounds<float3> bounds;
  /** The node's vertex count when kept: a rebuilt tree's node with the same index can't match. */
  int64_t verts_num;
  /**
   * Whether #bounds are known to be exactly what the node's vertices give. Bounds kept at a
   * restore are when the step's previous restore made that node's bounds; a stroke can leave a
   * node's bounds stale (a neighbor moved a shared vertex without tagging it), so bounds kept at
   * the first restore are not, and the restore after it makes them again.
   */
  bool exact;
  /** Where they came from (development log): 0 the push, else the restore that kept them. */
  int origin;
};

struct StepBounds {
  /** The tree the node indices refer to (a rebuilt tree drops them all). */
  const bke::pbvh::Tree *tree = nullptr;
  /** Per node index: its bounds after the step's next restore. */
  Map<int, KeptBounds> next;
  /** Restores so far, and the nodes the last one changed (their bounds are exact now). */
  int restores = 0;
  Set<int> last_changed;
  /**
   * The nodes every restore of this step changes, sorted (empty: not known yet). A restore
   * marks the same vertices whichever way it goes, so after the first, the scan of all nodes
   * for them is skipped.
   */
  Vector<int> changed_nodes;
  int64_t changed_nodes_tree_size = 0;
};

/** The changed nodes a previous restore of this step found, if they still apply. */
std::optional<IndexMask> cached_changed_nodes(const StepBounds &step,
                                              const bke::pbvh::Tree &pbvh,
                                              IndexMaskMemory &memory);
/** Keep them (after the first restore's scan). */
void cache_changed_nodes(StepBounds &step,
                         const bke::pbvh::Tree &pbvh,
                         const IndexMask &changed_nodes);

/**
 * The nodes the step pushed, when nothing has been restored yet and the tree is the one they were
 * pushed from; null otherwise. For the first restore's scan: a node with own vertices is changed
 * exactly when the step pushed it (a restore moves the pushed nodes' own vertices, and every
 * vertex is one node's own), so only the vertices a node shares with others need reading.
 */
const Map<int, KeptBounds> *pushed_nodes(const StepBounds &step, const bke::pbvh::Tree &pbvh);

/** A node first pushed in this step (main thread). */
void record_push(StepBounds &step,
                 const bke::pbvh::Tree &pbvh,
                 int node,
                 const Bounds<float3> &bounds,
                 int64_t verts_num);

/** Right before the restore's bounds update: presets for `changed_nodes`, and the bounds they
 * have now kept for the next restore. */
void before_bounds_update(StepBounds &step,
                          const bke::pbvh::Tree &pbvh,
                          const IndexMask &changed_nodes,
                          Span<float3> positions);

/** Right after it (whatever it used). */
void after_bounds_update();

/** Off switch `undo_bounds_off_`. */
bool enabled();

}  // namespace blender::ed::sculpt_paint::undo::sharit_bounds

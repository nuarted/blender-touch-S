/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup bke
 *
 * SHARiT (plan section A, dense undo): node bounds known without scanning the nodes' vertices.
 * An undo or redo restores positions exactly to a state whose node bounds the undo step kept, so
 * the next #bke::pbvh::Tree::update_bounds takes those instead of reading every vertex of every
 * changed node (memory bound: 2-3 ms for 800 nodes of a 5.24M-face mesh).
 *
 * Set on the main thread right before the bounds update, read (only) by its parallel loop,
 * cleared by it. With `sculpt_verify_` on, each preset node is also computed the usual way: the
 * computed bounds are used, and mismatches are logged.
 */

#include "BLI_bounds_types.hh"
#include "BLI_map.hh"
#include "BLI_math_vector_types.hh"

namespace blender::bke::pbvh {
class Tree;
}

namespace blender::bke::pbvh::sharit_preset {

/** Main thread: these nodes' bounds for the next mesh bounds update of `tree`. */
void set(const Tree &tree, Map<int, Bounds<float3>> &&bounds);
/** The preset of `node`, or null. Any thread, while nothing calls #set or #clear. */
const Bounds<float3> *find(const Tree &tree, int node);
/** Main thread: forget the presets (the bounds update did). */
void clear();
/** Whether any are set (for `tree`). */
bool any(const Tree &tree);

}  // namespace blender::bke::pbvh::sharit_preset

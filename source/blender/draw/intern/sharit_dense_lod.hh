/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * SHARiT (plan step F4): a coarser level of detail for dense sculpt meshes, drawn only while the
 * view moves. Per BVH node and level, an index-only triangle list over the same vertices: the
 * node's vertices are clustered on a grid 2, 4 or 8 times the node's mean edge length (levels 1
 * to 3), each cluster drawn through one of its own vertices, and degenerate or repeated triangles
 * dropped. Vertices on an edge only one
 * of the node's triangles uses (the node's border or the mesh's) never move, so neighboring nodes
 * still meet without cracks, whichever level each is drawn at. The lists read the live position
 * array, so they follow sculpting; they are made again only when the topology or visibility does.
 */

#pragma once

#include "BLI_array.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_offset_indices.hh"
#include "BLI_span.hh"

namespace blender::draw {

struct DenseLod {
  static constexpr int levels_num = 3;
  /** All coarse triangles, three vertex indices each: level 1 node after node, then level 2, ... */
  Array<uint> indices;
  /** Per level and node (`(level - 1) * nodes_num + node`), the first index in #indices; the
   * total at the end. */
  Array<int64_t> offsets;
  /** Each node's mean edge length at full detail (object space), for choosing the level. */
  Array<float> mean_edge;
};

/**
 * \param node_faces: each node's faces (#bke::pbvh::MeshNode::faces), in node order.
 * \param hide_poly: empty, or which faces are hidden (left out, as in the full-detail lists).
 */
void sharit_dense_lod_build(Span<float3> positions,
                            OffsetIndices<int> faces,
                            Span<int3> corner_tris,
                            Span<int> corner_verts,
                            Span<bool> hide_poly,
                            Span<Span<int>> node_faces,
                            DenseLod &r_lod);

/** Appends \a line to `Documents/dense_lod.log` (dev switch `dense_lod_log_`). */
void sharit_dense_lod_log(const char *line);

}  // namespace blender::draw

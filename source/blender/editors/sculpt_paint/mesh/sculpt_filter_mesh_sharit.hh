/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup edsculpt
 *
 * SHARiT (plan step F6, dense mesh filters): each filter node's vertex neighbors, found once per
 * Mesh Filter run and kept on its #filter::Cache, for the filters that otherwise find them again
 * on every pass (Sharpen in its setup and its steps, Surface Smooth twice a step). The neighbors
 * only depend on the topology and the hidden faces, which a filter run doesn't change, so the
 * filters' results are the same bit for bit. Off switch `filter_neighbors_off_`. See
 * `sculpt_filter_mesh_sharit.cc`.
 */

#include "BLI_array.hh"
#include "BLI_index_mask_fwd.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_offset_indices.hh"
#include "BLI_span.hh"
#include "BLI_vector.hh"

struct Depsgraph;
struct Object;

namespace blender::ed::sculpt_paint::filter {

struct Cache;

namespace sharit {

/** Each filter node's (unique) vertices' neighbors, in node mask order, as #calc_vert_neighbors
 * gives them. */
struct MeshNeighbors {
  Array<Vector<int>> offsets;
  Array<Vector<int>> data;
  GroupedSpan<int> get(const int pos) const
  {
    return GroupedSpan<int>(OffsetIndices<int>(offsets[pos]), data[pos]);
  }
};

/**
 * The neighbors of the filter run's nodes on a dense mesh, found on the first call of the run;
 * `node_mask` is the mask the caller loops over. Null when not a mesh, when `node_mask` isn't the
 * run's own (`cache.node_mask`) or with the off switch: the caller finds them itself. Called
 * outside the parallel loops.
 *
 * The neighbors are the same bit for bit (switch `filter_neighbors_verify_` checks it), but note
 * that stock Surface Smooth's first step and Sharpen's curvature smoothing read their neighbors'
 * values while other nodes write them, so those two differ a little from run to run, with or
 * without the kept neighbors.
 */
const MeshNeighbors *mesh_neighbors(const Object &object,
                                    Cache &cache,
                                    const IndexMask &node_mask);

/**
 * #calc_smooth_translations over `cache.node_mask` on a dense mesh, with the kept neighbors. False
 * when not handled (#mesh_neighbors is null).
 */
bool smooth_translations_mesh(const Depsgraph &depsgraph,
                              const Object &object,
                              Cache &cache,
                              MutableSpan<float3> translations);

/**
 * Development (`sculpt_verify_`, called by the GPU Sharpen step): #calc_sharpen_filter's Mesh case
 * computed again with every position read from `before` (the positions before the step; stock reads
 * neighbors other threads are moving), compared bit for bit with the mesh's positions now. Writes
 * "sharpen gpu vs cpu (mesh): N of M vertices differ, max X" to `sculpt_verify.log`.
 */
void sharpen_verify_mesh(const Object &object,
                         const Cache &cache,
                         float strength,
                         const IndexMask &node_mask,
                         Span<float3> before);

/**
 * Development (`sculpt_verify_`, called by the GPU Surface Smooth step): #calc_surface_smooth_filter's
 * Mesh case computed again from `before` (the positions before the step) and `laplacian_before`
 * (the filter cache's Laplacian displacements before it), compared bit for bit with the mesh's
 * positions and the cache's displacements now. Writes "surface smooth gpu vs cpu (mesh): N of M
 * vertices differ, max X, laplacian L differ" to `sculpt_verify.log`.
 */
void surface_smooth_verify_mesh(const Object &object,
                                const Cache &cache,
                                float strength,
                                const IndexMask &node_mask,
                                Span<float3> before,
                                Span<float3> laplacian_before);

/**
 * Development (`sculpt_verify_`, called by the GPU Relax / Relax Face Sets step): the step's
 * translations by stock's #smooth::calc_relaxed_translations_faces from `before` and `normals` (the
 * positions and normals before the step), with #calc_relax_filter's (#calc_relax_face_sets_filter's)
 * factors, compared bit for bit with the mesh's positions now. Writes "relax gpu vs cpu (mesh): N of
 * M vertices differ, max X" to `sculpt_verify.log`.
 */
void relax_verify_mesh(const Object &object,
                       float strength,
                       const IndexMask &node_mask,
                       Span<float3> before,
                       Span<float3> normals,
                       bool face_sets_filter,
                       bool relax_face_sets);

}  // namespace sharit
}  // namespace blender::ed::sculpt_paint::filter

/* SPDX-FileCopyrightText: 2024 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 */

#include "editors/sculpt_paint/mesh/brushes/brushes.hh"

#include "DNA_brush_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"

#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_ccg.hh"

#include "BLI_array.hh"
#include "BLI_bit_vector.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {

inline namespace multires_displacement_smear_cc {

struct LocalData {
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  /** The node's vertices a dab can reach (#sparse_grid_verts). */
  Vector<int> node_verts;
  Vector<float3> new_positions;
};

/** The smeared position of one grid vertex (before the factor is applied). */
static float3 smeared_position(const SubdivCCG &subdiv_ccg,
                               const CCGKey &key,
                               const StrokeCache &cache,
                               const Span<float3> limit,
                               const Brush &brush,
                               const int grid,
                               const int x,
                               const int y)
{
  const Span<float3> ccg_positions = subdiv_ccg.positions;
  const int vert = grid * key.grid_area + CCG_grid_xy_to_index(key.grid_size, x, y);
  float3 current_disp;
  switch (brush.smear_deform_type) {
    case BRUSH_SMEAR_DEFORM_DRAG:
      current_disp = cache.location_symm - cache.last_location_symm;
      break;
    case BRUSH_SMEAR_DEFORM_PINCH:
      current_disp = cache.location_symm - ccg_positions[vert];
      break;
    case BRUSH_SMEAR_DEFORM_EXPAND:
      current_disp = ccg_positions[vert] - cache.location_symm;
      break;
  }

  const float3 current_disp_norm = math::normalize(current_disp);

  SubdivCCGCoord coord{};
  coord.grid_index = grid;
  coord.x = x;
  coord.y = y;

  float3 interp_limit_surface_disp = cache.displacement_smear.prev_displacement[vert];
  float weights_accum = 1.0f;

  SubdivCCGNeighbors neighbors;
  BKE_subdiv_ccg_neighbor_coords_get(subdiv_ccg, coord, false, neighbors);

  for (const SubdivCCGCoord neighbor : neighbors.coords) {
    const int neighbor_index = neighbor.to_index(key);
    const float3 vert_disp = limit[neighbor_index] -
                             limit[vert];
    const float3 &neighbor_limit_surface_disp =
        cache.displacement_smear.prev_displacement[neighbor_index];
    const float3 vert_disp_norm = math::normalize(vert_disp);

    if (math::dot(current_disp_norm, vert_disp_norm) >= 0.0f) {
      continue;
    }

    const float disp_interp = std::clamp(
        -math::dot(current_disp_norm, vert_disp_norm), 0.0f, 1.0f);
    interp_limit_surface_disp += neighbor_limit_surface_disp * disp_interp;
    weights_accum += disp_interp;
  }

  interp_limit_surface_disp *= math::rcp(weights_accum);

  return limit[vert] + interp_limit_surface_disp;
}

static void calc_node(const Depsgraph &depsgraph,
                      Object &object,
                      const Brush &brush,
                      const float strength,
                      const Span<float3> limit,
                      const bke::pbvh::GridsNode &node,
                      LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  MutableSpan<float3> ccg_positions = subdiv_ccg.positions;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);

  const Span<int> grids = node.grids();

  /* iPad: only the vertices the dab can reach, when nothing needs the whole node. A vertex out of
   * reach has a zero factor, which leaves its position exactly as it is. Positions are written
   * directly (no translations), so the moved tiles are recorded here. */
  if (sparse_grid_verts(ss, brush, node, tls.node_verts)) {
    const Span<int> node_verts = tls.node_verts;
    Array<float3> dense;
    if (bke::pbvh::sculpt_debug_verify()) {
      /* The full computation, not applied, as translations to check the sparse one against. */
      const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
      calc_factors_common_grids(
          depsgraph, brush, object, positions, node, tls.factors, tls.distances);
      scale_factors(tls.factors, strength);
      dense.reinitialize(positions.size());
      for (const int i : grids.index_range()) {
        for (const int offset : IndexRange(key.grid_area)) {
          const int node_vert = i * key.grid_area + offset;
          const float3 new_co = smeared_position(subdiv_ccg,
                                                 key,
                                                 cache,
                                                 limit,
                                                 brush,
                                                 grids[i],
                                                 offset % key.grid_size,
                                                 offset / key.grid_size);
          dense[node_vert] = math::interpolate(
                                 positions[node_vert], new_co, tls.factors[node_vert]) -
                             positions[node_vert];
        }
      }
    }
    const MutableSpan positions = gather_grids_positions_sparse(
        subdiv_ccg, grids, node_verts, tls.positions);
    calc_factors_common_grids_sparse(
        brush, object, positions, grids, node_verts, tls.factors, tls.distances);
    scale_factors(tls.factors, strength);
    tls.new_positions.resize(node_verts.size());
    for (const int64_t k : node_verts.index_range()) {
      const int offset = node_verts[k] % key.grid_area;
      const float3 new_co = smeared_position(subdiv_ccg,
                                             key,
                                             cache,
                                             limit,
                                             brush,
                                             grids[node_verts[k] / key.grid_area],
                                             offset % key.grid_size,
                                             offset / key.grid_size);
      tls.new_positions[k] = math::interpolate(positions[k], new_co, tls.factors[k]);
    }
    if (!dense.is_empty()) {
      Array<float3> sparse(node_verts.size());
      for (const int64_t k : node_verts.index_range()) {
        sparse[k] = tls.new_positions[k] - positions[k];
      }
      verify_sparse_translations("displacement_smear", dense, node_verts, sparse);
    }
    /* Written after all are made, as the whole-node path does per vertex (each vertex reads only
     * its own position). */
    const int grid_size = key.grid_size;
    const int tiles = bke::pbvh::grid_tiles(grid_size);
    const int last_tile = tiles - 1;
    BitVector<> moved(grids.size() * tiles * tiles, false);
    for (const int64_t k : node_verts.index_range()) {
      const int grid_i = node_verts[k] / key.grid_area;
      const int offset = node_verts[k] % key.grid_area;
      float3 &position = ccg_positions[grids[grid_i] * key.grid_area + offset];
      if (tls.new_positions[k] == position) {
        continue;
      }
      position = tls.new_positions[k];
      const int x = offset % grid_size, y = offset / grid_size;
      const int tx1 = std::min(x / bke::pbvh::GRID_TILE, last_tile);
      const int ty1 = std::min(y / bke::pbvh::GRID_TILE, last_tile);
      const int tx0 = x > 0 ? std::min((x - 1) / bke::pbvh::GRID_TILE, last_tile) : tx1;
      const int ty0 = y > 0 ? std::min((y - 1) / bke::pbvh::GRID_TILE, last_tile) : ty1;
      const int64_t base = int64_t(grid_i) * tiles * tiles;
      moved[base + ty0 * tiles + tx0].set();
      moved[base + ty0 * tiles + tx1].set();
      moved[base + ty1 * tiles + tx0].set();
      moved[base + ty1 * tiles + tx1].set();
    }
    bke::pbvh::record_grid_moved_tiles(grids, std::move(moved));
    return;
  }

  const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);

  calc_factors_common_grids(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  scale_factors(tls.factors, strength);

  for (const int i : grids.index_range()) {
    const IndexRange node_grid_range = bke::ccg::grid_range(key.grid_area, i);
    const IndexRange grid_range = bke::ccg::grid_range(key.grid_area, grids[i]);
    const int grid = grids[i];
    for (const int y : IndexRange(key.grid_size)) {
      for (const int x : IndexRange(key.grid_size)) {
        const int offset = CCG_grid_xy_to_index(key.grid_size, x, y);
        const int node_vert = node_grid_range[offset];
        const int vert = grid_range[offset];
        const float3 new_co = smeared_position(subdiv_ccg, key, cache, limit, brush, grid, x, y);
        ccg_positions[vert] = math::interpolate(
            ccg_positions[vert], new_co, tls.factors[node_vert]);
      }
    }
  }
}

BLI_NOINLINE static void eval_all_limit_positions(const SubdivCCG &subdiv_ccg,
                                                  const MutableSpan<float3> limit_positions)
{
  PRF_scope(ProfileCategory::Editor);
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  /* About 64k points a task (a fixed 1024 grids put a low-poly base on one thread). */
  const int64_t grain = std::clamp<int64_t>(65536 / std::max(key.grid_area, 1), 1, 1024);
  threading::parallel_for(IndexRange(subdiv_ccg.grids_num), grain, [&](const IndexRange range) {
    for (const int grid : range) {
      const MutableSpan grid_limit_positions = limit_positions.slice(
          bke::ccg::grid_range(key.grid_area, grid));
      BKE_subdiv_ccg_eval_limit_positions(subdiv_ccg, key, grid, grid_limit_positions);
    }
  });
}

BLI_NOINLINE static void store_node_prev_displacement(const Span<float3> limit_positions,
                                                      const Span<float3> positions,
                                                      const CCGKey &key,
                                                      const bke::pbvh::GridsNode &node,
                                                      const MutableSpan<float3> prev_displacement)
{
  PRF_scope(ProfileCategory::Editor);
  for (const int grid : node.grids()) {
    for (const int i : bke::ccg::grid_range(key.grid_area, grid)) {
      prev_displacement[i] = positions[i] - limit_positions[i];
    }
  }
}

}  // namespace multires_displacement_smear_cc

void do_displacement_smear_brush(const Depsgraph &depsgraph,
                                 const Sculpt &sd,
                                 Object &ob,
                                 const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);
  SculptSession &ss = *ob.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(ob);
  MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();

  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  MutableSpan<float3> positions = subdiv_ccg.positions;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);

  /* SHARiT: the limit positions kept between strokes (#BKE_subdiv_ccg_limit_positions_begin, the
   * same values), all grids filled (at once on first use; each grid once). Checked every dab: a
   * memory warning may have freed them. Without the cache: evaluated once per stroke. */
  const Span<float3> cached_limit = BKE_subdiv_ccg_limit_positions_begin(subdiv_ccg);
  if (!cached_limit.is_empty()) {
    const int64_t grain = std::clamp<int64_t>(65536 / std::max(key.grid_area, 1), 1, 1024);
    threading::parallel_for(IndexRange(subdiv_ccg.grids_num), grain, [&](const IndexRange range) {
      for (const int grid : range) {
        BKE_subdiv_ccg_limit_positions_fill(subdiv_ccg, grid);
      }
    });
  }
  if (ss.cache->displacement_smear.prev_displacement.is_empty()) {
    ss.cache->displacement_smear.prev_displacement = Array<float3>(positions.size(), float3(0.0f));
  }
  if (cached_limit.is_empty() && ss.cache->displacement_smear.limit_surface_co.is_empty()) {
    ss.cache->displacement_smear.limit_surface_co = Array<float3>(positions.size());
    eval_all_limit_positions(subdiv_ccg, ss.cache->displacement_smear.limit_surface_co);
  }
  const Span<float3> limit = cached_limit.is_empty() ?
                                 ss.cache->displacement_smear.limit_surface_co.as_span() :
                                 cached_limit;

  node_mask.foreach_index(
      [&](const int i) {
        store_node_prev_displacement(limit,
                                     subdiv_ccg.positions,
                                     key,
                                     nodes[i],
                                     ss.cache->displacement_smear.prev_displacement);
      },
      exec_mode::grain_size(1));

  const float strength = std::clamp(ss.cache->bstrength, 0.0f, 1.0f);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT (brushes): on the GPU when it can take the dab (bounds and normals there too). */
  if (gpu_sculpt::grids_smear_displacement_brush(sd,
                                                 ob,
                                                 brush,
                                                 strength,
                                                 limit,
                                                 ss.cache->displacement_smear.prev_displacement,
                                                 node_mask))
  {
    pbvh.tag_positions_changed(node_mask);
    pbvh.flush_bounds_to_parents();
    return;
  }
#endif

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int i) {
        LocalData &tls = all_tls.local();
        calc_node(depsgraph, ob, brush, strength, limit, nodes[i], tls);
        bke::pbvh::update_node_bounds_grids(subdiv_ccg.grid_area, positions, nodes[i]);
      },
      exec_mode::grain_size(1));
  pbvh.tag_positions_changed(node_mask);
  pbvh.flush_bounds_to_parents();
}

}  // namespace blender::ed::sculpt_paint::brushes

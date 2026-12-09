/* SPDX-FileCopyrightText: 2024 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 */

#include "editors/sculpt_paint/mesh/brushes/brushes.hh"

#include "DNA_brush_types.h"
#include "DNA_mesh_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"

#include "BKE_mesh.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_ccg.hh"

#include <atomic>
#include <cstdio>
#include <mutex>

#include "BKE_appdir.hh"

#include "BLI_array.hh"
#include "BLI_fileops.hh"
#include "BLI_fileops_types.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"
#include "BLI_time.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_boundary.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#include "editors/sculpt_paint/mesh/sculpt_smooth.hh"

#include "bmesh.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {

inline namespace smooth_cc {

static Vector<float> iteration_strengths(const float strength)
{
  constexpr int max_iterations = 4;

  BLI_assert_msg(strength >= 0.0f,
                 "The smooth brush expects a non-negative strength to behave properly");
  const float clamped_strength = std::min(strength, 1.0f);

  const int count = int(clamped_strength * max_iterations);
  const float last = max_iterations * (clamped_strength - float(count) / max_iterations);
  Vector<float> result;
  result.append_n_times(1.0f, count);
  result.append(last);
  return result;
}

struct LocalData {
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<int> neighbor_offsets;
  Vector<int> neighbor_data;
  Vector<float3> new_positions;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts). */
  Vector<int> node_verts;
  Vector<float3> translations;
};

BLI_NOINLINE static void apply_positions_faces(const Sculpt &sd,
                                               const bke::pbvh::MeshNode &node,
                                               Object &object,
                                               LocalData &tls,
                                               const Span<float> factors,
                                               const Span<float3> new_positions,
                                               const PositionDeformData &position_data)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;

  const Span<int> verts = node.verts();

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_new_positions(new_positions, verts, position_data.eval, translations);
  scale_translations(translations, factors);

  clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
  position_data.deform(translations, verts);
}

BLI_NOINLINE static void do_smooth_brush_mesh(const Depsgraph &depsgraph,
                                              const Sculpt &sd,
                                              const Brush &brush,
                                              Object &object,
                                              const IndexMask &node_mask,
                                              const float brush_strength)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  const OffsetIndices faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const MeshAttributeData attribute_data(mesh);

  const PositionDeformData position_data(depsgraph, object);
  const Span<float3> vert_normals = bke::pbvh::vert_normals_eval(depsgraph, object);

  Array<int> node_offset_data;
  const OffsetIndices<int> node_vert_offsets = create_node_vert_offsets(
      nodes, node_mask, node_offset_data);
  Array<float3> new_positions(node_vert_offsets.total_size());
  Array<float> all_factors(node_vert_offsets.total_size());
  Array<float> all_distances(node_vert_offsets.total_size());

  threading::EnumerableThreadSpecific<LocalData> all_tls;

  /* Calculate the new positions into a separate array in a separate loop because multiple loops
   * are updated in parallel. Without this there would be non-threadsafe access to changing
   * positions in other bke::pbvh::Tree nodes. */
  for (const float strength : iteration_strengths(brush_strength)) {
    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Span<int> verts = nodes[i].verts();
          const MutableSpan<float> node_factors = all_factors.as_mutable_span().slice(
              node_vert_offsets[pos]);
          calc_factors_common_mesh_indexed(
              depsgraph,
              brush,
              object,
              attribute_data,
              position_data.eval,
              vert_normals,
              nodes[i],
              node_factors,
              all_distances.as_mutable_span().slice(node_vert_offsets[pos]));
          scale_factors(node_factors, strength);
          const GroupedSpan<int> neighbors = calc_vert_neighbors_interior(
              faces,
              corner_verts,
              vert_to_face_map,
              ss.boundary_info_cache->verts,
              ss.boundary_info_cache->edges,
              attribute_data.hide_poly,
              verts,
              node_factors,
              tls.neighbor_offsets,
              tls.neighbor_data);
          smooth::neighbor_data_average_mesh_check_loose(
              position_data.eval,
              verts,
              neighbors,
              new_positions.as_mutable_span().slice(node_vert_offsets[pos]));
        },
        exec_mode::grain_size(1));

    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          apply_positions_faces(sd,
                                nodes[i],
                                object,
                                tls,
                                all_factors.as_mutable_span().slice(node_vert_offsets[pos]),
                                new_positions.as_span().slice(node_vert_offsets[pos]),
                                position_data);
        },
        exec_mode::grain_size(1));
  }
}

/**
 * The vertices of a grids node a smooth dab can reach: those of the node's 8x8 tiles whose bounds
 * meet the brush sphere (#bke::pbvh::GridsNode::tile_bounds_), as node vertex indices (the node's
 * grid number times the grid area, plus the vertex's offset in its grid). Each vertex is taken
 * from one tile, its own (the tile its quads start in; the last row and column of a grid go to
 * the last tiles). A vertex in the sphere is in a tile whose bounds meet it, so none is missed.
 * Empty when the node can't be restricted (no tile bounds, or another falloff shape).
 */
static bool sparse_grid_verts(const SculptSession &ss,
                              const Brush &brush,
                              const bke::pbvh::GridsNode &node,
                              const CCGKey &key,
                              Vector<int> &r_verts)
{
  r_verts.clear();
  if (eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_SPHERE) {
    return false;
  }
  const Span<int> grids = node.grids();
  const int grid_size = key.grid_size;
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  const int tiles_per_grid = tiles * tiles;
  /* The first dab to reach the node makes its tiles; the bounds updates keep them after. */
  bke::pbvh::ensure_grid_tile_bounds(key.grid_area, ss.subdiv_ccg->positions, node);
  if (node.tile_bounds_.size() != int64_t(grids.size()) * tiles_per_grid) {
    return false;
  }
  const float3 center = ss.cache->location_symm;
  const float radius = ss.cache->radius;
  const float radius_sq = radius * radius * (1.0f + 1e-5f) + 1e-12f;
  for (const int i : grids.index_range()) {
    for (const int tile : IndexRange(tiles_per_grid)) {
      const Bounds<float3> &bounds = node.tile_bounds_[i * tiles_per_grid + tile];
      const float3 nearest = math::clamp(center, bounds.min, bounds.max);
      if (math::distance_squared(nearest, center) > radius_sq) {
        continue;
      }
      const int tx = tile % tiles, ty = tile / tiles;
      const int x0 = tx * bke::pbvh::GRID_TILE, y0 = ty * bke::pbvh::GRID_TILE;
      const int x1 = tx == tiles - 1 ? grid_size : x0 + bke::pbvh::GRID_TILE;
      const int y1 = ty == tiles - 1 ? grid_size : y0 + bke::pbvh::GRID_TILE;
      for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
          r_verts.append(i * key.grid_area + CCG_grid_xy_to_index(grid_size, x, y));
        }
      }
    }
  }
  return true;
}

/**
 * #calc_grids for the vertices a dab can reach only (#sparse_grid_verts): the same steps, factors
 * and neighbor average, on those vertices. At high multires levels a node is one grid of hundreds
 * of thousands of vertices, and a dab reaches a small part of it.
 */
static void calc_grids_sparse(const Sculpt &sd,
                              const OffsetIndices<int> faces,
                              const Span<int> corner_verts,
                              const BitSpan boundary_verts,
                              const Set<OrderedEdge> &boundary_edges,
                              Object &object,
                              const Brush &brush,
                              const float strength,
                              const bke::pbvh::GridsNode &node,
                              const Span<int> node_verts,
                              LocalData &tls,
                              const bool apply = true)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<int> grids = node.grids();
  const int grid_size = key.grid_size;
  const int64_t count = node_verts.size();
  MutableSpan<float3> all_positions = subdiv_ccg.positions;

  auto coord_of = [&](const int node_vert) {
    const int offset = node_vert % key.grid_area;
    return SubdivCCGCoord{grids[node_vert / key.grid_area],
                          short(offset % grid_size),
                          short(offset / grid_size)};
  };

  tls.positions.resize(count);
  const MutableSpan<float3> positions = tls.positions;
  tls.factors.resize(count);
  const MutableSpan<float> factors = tls.factors;
  for (const int64_t k : IndexRange(count)) {
    const SubdivCCGCoord coord = coord_of(node_verts[k]);
    const int vert = coord.to_index(key);
    positions[k] = all_positions[vert];
    /* #fill_factor_from_hide_and_mask. */
    factors[k] = subdiv_ccg.masks.is_empty() ? 1.0f : 1.0f - subdiv_ccg.masks[vert];
    if (!subdiv_ccg.grid_hidden.is_empty() &&
        subdiv_ccg.grid_hidden[coord.grid_index][CCG_grid_xy_to_index(grid_size, coord.x, coord.y)])
    {
      factors[k] = 0.0f;
    }
  }
  /* #calc_factors_common_grids (without front faces and auto-masking: those take the full path). */
  filter_region_clip_factors(ss, positions, factors);
  tls.distances.resize(count);
  const MutableSpan<float> distances = tls.distances;
  calc_brush_distances(ss, positions, eBrushFalloffShape(brush.falloff_shape), distances);
  filter_distances_with_radius(cache.radius, distances, factors);
  apply_hardness_to_distances(cache, distances);
  calc_brush_strength_factors(cache, brush, distances, factors);
  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

  scale_factors(factors, strength);

  /* #smooth::neighbor_position_average_interior_grids, vertex by vertex. */
  tls.new_positions.resize(count);
  const MutableSpan<float3> new_positions = tls.new_positions;
  for (const int64_t k : IndexRange(count)) {
    if (factors[k] == 0.0f) {
      new_positions[k] = positions[k];
      continue;
    }
    const SubdivCCGCoord coord = coord_of(node_verts[k]);
    SubdivCCGNeighbors neighbors;
    BKE_subdiv_ccg_neighbor_coords_get(subdiv_ccg, coord, false, neighbors);
    if (boundary::vert_is_boundary(
            faces, corner_verts, boundary_verts, boundary_edges, subdiv_ccg, coord))
    {
      if (neighbors.coords.size() == 2) {
        neighbors.coords.clear();
      }
      else {
        neighbors.coords.remove_if([&](const SubdivCCGCoord neighbor) {
          return !boundary::vert_is_boundary(
              faces, corner_verts, boundary_verts, boundary_edges, subdiv_ccg, neighbor);
        });
      }
    }
    if (neighbors.coords.is_empty()) {
      new_positions[k] = positions[k];
      continue;
    }
    const float factor = math::rcp(float(neighbors.coords.size()));
    float3 average(0);
    for (const SubdivCCGCoord neighbor : neighbors.coords) {
      average += all_positions[neighbor.to_index(key)] * factor;
    }
    new_positions[k] = average;
  }

  tls.translations.resize(count);
  const MutableSpan<float3> translations = tls.translations;
  translations_from_new_positions(new_positions, positions, translations);
  scale_translations(translations, factors);
  clip_and_lock_translations(sd, ss, positions, translations);
  if (!apply) {
    return;
  }

  /* #apply_translations, recording the moved tiles for the node's bounds update. */
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  const int last_tile = tiles - 1;
  BitVector<> moved(grids.size() * tiles * tiles, false);
  for (const int64_t k : IndexRange(count)) {
    const float3 &translation = translations[k];
    if (translation.x == 0.0f && translation.y == 0.0f && translation.z == 0.0f) {
      continue;
    }
    const SubdivCCGCoord coord = coord_of(node_verts[k]);
    all_positions[coord.to_index(key)] += translation;
    const int grid_i = node_verts[k] / key.grid_area;
    const int x = coord.x, y = coord.y;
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
}

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const OffsetIndices<int> faces,
                       const Span<int> corner_verts,
                       const BitSpan boundary_verts,
                       const Set<OrderedEdge> &boundary_edges,
                       Object &object,
                       const Brush &brush,
                       const float strength,
                       const bke::pbvh::GridsNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  /* Only the vertices the dab can reach, when nothing needs the whole node. */
  if (!(brush.flag & BRUSH_FRONTFACE) && !ss.cache->automasking &&
      sparse_grid_verts(ss, brush, node, BKE_subdiv_ccg_key_top_level(subdiv_ccg), tls.node_verts))
  {
    if (bke::pbvh::sculpt_debug_verify()) {
      /* The full computation, not applied, against the sparse one. */
      const Span<int> grids = node.grids();
      Vector<float3> dense_positions;
      const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, dense_positions);
      Vector<float> factors, distances;
      calc_factors_common_grids(depsgraph, brush, object, positions, node, factors, distances);
      scale_factors(factors, strength);
      Array<float3> new_positions(positions.size());
      smooth::neighbor_position_average_interior_grids(faces,
                                                       corner_verts,
                                                       boundary_verts,
                                                       boundary_edges,
                                                       subdiv_ccg,
                                                       grids,
                                                       factors,
                                                       new_positions);
      Array<float3> dense(positions.size());
      translations_from_new_positions(new_positions, positions, dense);
      scale_translations(dense, factors);
      clip_and_lock_translations(sd, ss, positions, dense);

      calc_grids_sparse(sd,
                        faces,
                        corner_verts,
                        boundary_verts,
                        boundary_edges,
                        object,
                        brush,
                        strength,
                        node,
                        tls.node_verts,
                        tls,
                        false);
      BitVector<> in_sparse(dense.size(), false);
      int64_t differ = 0, missed = 0, moved = 0;
      float worst = 0.0f;
      for (const int64_t k : tls.node_verts.index_range()) {
        const int v = tls.node_verts[k];
        in_sparse[v].set();
        const float d = math::distance(dense[v], tls.translations[k]);
        worst = std::max(worst, d);
        differ += d > 1e-6f ? 1 : 0;
        moved += math::length_squared(dense[v]) > 0.0f ? 1 : 0;
      }
      for (const int64_t v : dense.index_range()) {
        if (!in_sparse[v] && math::length_squared(dense[v]) > 0.0f) {
          missed++;
        }
      }
      char line[256];
      SNPRINTF(line,
               "smooth node: %lld verts, sparse %lld (%.1f%%), moved %lld, differ %lld (worst %g), "
               "missed %lld",
               (long long)dense.size(),
               (long long)tls.node_verts.size(),
               100.0 * tls.node_verts.size() / std::max<int64_t>(1, dense.size()),
               (long long)moved,
               (long long)differ,
               worst,
               (long long)missed);
      bke::pbvh::sculpt_debug_log(line);
    }
    calc_grids_sparse(sd,
                      faces,
                      corner_verts,
                      boundary_verts,
                      boundary_edges,
                      object,
                      brush,
                      strength,
                      node,
                      tls.node_verts,
                      tls);
    return;
  }

  const Span<int> grids = node.grids();
  const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);

  calc_factors_common_grids(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  scale_factors(tls.factors, strength);

  tls.new_positions.resize(positions.size());
  const MutableSpan<float3> new_positions = tls.new_positions;
  smooth::neighbor_position_average_interior_grids(faces,
                                                   corner_verts,
                                                   boundary_verts,
                                                   boundary_edges,
                                                   subdiv_ccg,
                                                   grids,
                                                   tls.factors,
                                                   new_positions);

  tls.translations.resize(positions.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_new_positions(new_positions, positions, translations);
  scale_translations(translations, tls.factors);

  clip_and_lock_translations(sd, ss, positions, translations);
  apply_translations(translations, grids, subdiv_ccg);
}

static void calc_bmesh(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float strength,
                       bke::pbvh::BMeshNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;

  const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&node);
  const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

  calc_factors_common_bmesh(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  scale_factors(tls.factors, strength);

  tls.new_positions.resize(verts.size());
  const MutableSpan<float3> new_positions = tls.new_positions;
  smooth::neighbor_position_average_interior_bmesh(verts, tls.factors, new_positions);

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_new_positions(new_positions, positions, translations);
  scale_translations(translations, tls.factors);

  clip_and_lock_translations(sd, ss, positions, translations);
  apply_translations(translations, verts);
}

#ifdef WITH_APPLE_CROSSPLATFORM
/**
 * SHARiT: the neighbors #smooth::neighbor_position_average_interior_grids averages for the
 * vertices on grid edges (other grids' vertices, the mesh boundary's rules), as grid vertices in
 * its order. They don't change in a stroke, so they are kept for it: by edge slot (the grid, then
 * the place on its border), made the first time a dab reaches the vertex.
 */
struct EdgeNeighborCache {
  uint64_t stroke_generation = 0;
  const SubdivCCG *subdiv_ccg = nullptr;
  int grid_size = 0;
  int grids_num = 0;
  /** Where the slot's neighbors start in #pool; -1: not made yet. */
  Array<int> first;
  Array<int> count;
  Vector<uint32_t> pool;
};

static int edge_slot(const int grid, const int grid_size, const int x, const int y)
{
  const int place = y == 0             ? x :
                    y == grid_size - 1 ? grid_size + x :
                    x == 0             ? 2 * grid_size + y :
                                         3 * grid_size + y;
  return grid * 4 * grid_size + place;
}

/**
 * The dab's grid-edge band for #gpu_sculpt::grids_smooth_dab: its vertices (grid vertices, node by
 * node as `tiles.node_edge_verts` lists them) and each one's neighbors (`r_first`: one more value
 * than vertices).
 */
static void edge_band_neighbors(const OffsetIndices<int> faces,
                                const Span<int> corner_verts,
                                const BitSpan boundary_verts,
                                const Set<OrderedEdge> &boundary_edges,
                                const Object &object,
                                const gpu_sculpt::GridsDabTiles &tiles,
                                Vector<int> &r_verts,
                                Vector<uint32_t> &r_first,
                                Vector<uint32_t> &r_neighbors)
{
  static EdgeNeighborCache cache;
  const SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const Span<bke::pbvh::GridsNode> nodes = bke::object::pbvh_get(object)->nodes<bke::pbvh::GridsNode>();
  const int64_t slots = int64_t(subdiv_ccg.grids_num) * 4 * grid_size;
  const uint64_t generation = gpu_sculpt::grids_stroke_generation();
  if (cache.stroke_generation != generation || cache.subdiv_ccg != &subdiv_ccg ||
      cache.grid_size != grid_size || cache.grids_num != subdiv_ccg.grids_num ||
      cache.first.size() != slots)
  {
    cache.stroke_generation = generation;
    cache.subdiv_ccg = &subdiv_ccg;
    cache.grid_size = grid_size;
    cache.grids_num = subdiv_ccg.grids_num;
    cache.first.reinitialize(slots);
    cache.first.fill(-1);
    cache.count.reinitialize(slots);
    cache.pool.clear();
  }

  auto coord_of = [&](const Span<int> grids, const int node_vert) {
    const int offset = node_vert % key.grid_area;
    return SubdivCCGCoord{
        grids[node_vert / key.grid_area], short(offset % grid_size), short(offset / grid_size)};
  };

  /* The vertices not seen yet in this stroke: their neighbors, node by node, then kept. */
  const int64_t nodes_num = tiles.node_indices.size();
  struct NodeNew {
    Vector<int> slots;
    Vector<int> counts;
    Vector<uint32_t> neighbors;
  };
  Array<NodeNew> node_new(nodes_num);
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int64_t k : range) {
      const Span<int> grids = nodes[tiles.node_indices[k]].grids();
      NodeNew &made = node_new[k];
      for (const int node_vert : tiles.node_edge_verts[k]) {
        const SubdivCCGCoord coord = coord_of(grids, node_vert);
        const int slot = edge_slot(coord.grid_index, grid_size, coord.x, coord.y);
        if (cache.first[slot] != -1) {
          continue;
        }
        /* As #calc_grids_sparse. */
        SubdivCCGNeighbors neighbors;
        BKE_subdiv_ccg_neighbor_coords_get(subdiv_ccg, coord, false, neighbors);
        if (boundary::vert_is_boundary(
                faces, corner_verts, boundary_verts, boundary_edges, subdiv_ccg, coord))
        {
          if (neighbors.coords.size() == 2) {
            neighbors.coords.clear();
          }
          else {
            neighbors.coords.remove_if([&](const SubdivCCGCoord neighbor) {
              return !boundary::vert_is_boundary(
                  faces, corner_verts, boundary_verts, boundary_edges, subdiv_ccg, neighbor);
            });
          }
        }
        made.slots.append(slot);
        made.counts.append(int(neighbors.coords.size()));
        for (const SubdivCCGCoord neighbor : neighbors.coords) {
          made.neighbors.append(uint32_t(neighbor.to_index(key)));
        }
      }
    }
  });
  for (const NodeNew &made : node_new) {
    int64_t at = 0;
    for (const int64_t i : made.slots.index_range()) {
      /* (A grid corner is in its node's list once: no slot is made twice.) */
      cache.first[made.slots[i]] = int(cache.pool.size());
      cache.count[made.slots[i]] = made.counts[i];
      cache.pool.extend(made.neighbors.as_span().slice(at, made.counts[i]));
      at += made.counts[i];
    }
  }

  r_verts.clear();
  r_first.clear();
  r_neighbors.clear();
  for (const int64_t k : IndexRange(nodes_num)) {
    const Span<int> grids = nodes[tiles.node_indices[k]].grids();
    for (const int node_vert : tiles.node_edge_verts[k]) {
      const SubdivCCGCoord coord = coord_of(grids, node_vert);
      const int slot = edge_slot(coord.grid_index, grid_size, coord.x, coord.y);
      r_verts.append(coord.to_index(key));
      r_first.append(uint32_t(r_neighbors.size()));
      r_neighbors.extend(cache.pool.as_span().slice(cache.first[slot], cache.count[slot]));
    }
  }
  r_first.append(uint32_t(r_neighbors.size()));
}

/**
 * SHARiT: the multires Smooth dab on the GPU. Each iteration: the vertices on grid edges (whose
 * neighbors are in other grids, and which may be on the mesh boundary) get their moves on the CPU
 * (#calc_grids_sparse, not applied), the inner vertices are smoothed on the GPU, then the edge
 * moves are applied; both read the positions from before the iteration. Returns the iterations
 * done: fewer than all when the GPU failed (the CPU does the rest).
 */
static int smooth_grids_gpu(const Sculpt &sd,
                            const OffsetIndices<int> faces,
                            const Span<int> corner_verts,
                            const BitSpan boundary_verts,
                            const Set<OrderedEdge> &boundary_edges,
                            Object &object,
                            const Brush &brush,
                            const Span<float> strengths,
                            gpu_sculpt::GridsDabTiles &tiles)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const int64_t nodes_num = tiles.node_indices.size();
  if (gpu_sculpt::grids_smooth_band_on_gpu()) {
    /* The band on the GPU too (its neighbors listed here): every iteration in one submission. */
    Vector<int> band_verts;
    Vector<uint32_t> band_first;
    Vector<uint32_t> band_neighbors;
    edge_band_neighbors(faces,
                        corner_verts,
                        boundary_verts,
                        boundary_edges,
                        object,
                        tiles,
                        band_verts,
                        band_first,
                        band_neighbors);
    if (gpu_sculpt::grids_smooth_dab(
            object, brush, tiles, strengths, band_verts, band_first, band_neighbors))
    {
      return int(strengths.size());
    }
    /* Nothing moved: an iteration a submission, as below. */
  }
  Array<Vector<float3>> edge_translations(nodes_num);
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  int done = 0;
  Vector<int> edge_verts;
  Vector<float3> edge_moves;
  for (const int iteration : strengths.index_range()) {
    const float strength = strengths[iteration];
    threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
      LocalData &tls = all_tls.local();
      for (const int k : range) {
        const Span<int> node_edge_verts = tiles.node_edge_verts[k];
        if (node_edge_verts.is_empty()) {
          edge_translations[k].clear();
          continue;
        }
        calc_grids_sparse(sd,
                          faces,
                          corner_verts,
                          boundary_verts,
                          boundary_edges,
                          object,
                          brush,
                          strength,
                          nodes[tiles.node_indices[k]],
                          node_edge_verts,
                          tls,
                          false);
        edge_translations[k] = tls.translations;
      }
    });
    /* The band's moves go to the GPU with the iteration (one submission: the inner moves, then
     * these, then on the last iteration the dab's bounds). */
    edge_verts.clear();
    edge_moves.clear();
    for (const int64_t k : IndexRange(nodes_num)) {
      const Span<int> grids = nodes[tiles.node_indices[k]].grids();
      const Span<int> node_edge_verts = tiles.node_edge_verts[k];
      const Span<float3> translations = edge_translations[k];
      for (const int64_t i : node_edge_verts.index_range()) {
        const int node_vert = node_edge_verts[i];
        edge_verts.append(grids[node_vert / key.grid_area] * key.grid_area +
                          node_vert % key.grid_area);
        edge_moves.append(translations[i]);
      }
    }
    const bool last = iteration == strengths.size() - 1;
    if (!gpu_sculpt::grids_smooth_iteration(
            object, brush, tiles, strength, edge_verts, edge_moves, last))
    {
      break;
    }
    done++;
  }
  if (done != strengths.size()) {
    /* The GPU stopped early: the last finished iteration's bounds weren't made with it. */
    gpu_sculpt::grids_dab_finish(object, tiles);
  }
  return done;
}
#endif

}  // namespace smooth_cc

void do_smooth_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const IndexMask &node_mask,
                     const float brush_strength)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

  boundary::ensure_boundary_info(object);

  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh:
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (the node bounds are made then). */
      if (gpu_sculpt::mesh_smooth_brush(
              depsgraph, sd, object, brush, iteration_strengths(brush_strength), node_mask))
      {
        pbvh.tag_positions_changed(node_mask);
        pbvh.flush_bounds_to_parents();
        return;
      }
#endif
      do_smooth_brush_mesh(depsgraph, sd, brush, object, node_mask, brush_strength);
      break;
    case bke::pbvh::Type::Grids: {
      const Mesh &base_mesh = *id_cast<const Mesh *>(object.data);
      const OffsetIndices faces = base_mesh.faces();
      const Span<int> corner_verts = base_mesh.corner_verts();

      const Vector<float> all_strengths = iteration_strengths(brush_strength);
      Span<float> strengths = all_strengths;
#ifdef WITH_APPLE_CROSSPLATFORM
      /* Front faces: #calc_grids_sparse (the edge band) doesn't do them. */
      if (!(brush.flag & BRUSH_FRONTFACE)) {
        gpu_sculpt::GridsDabTiles tiles;
        if (gpu_sculpt::grids_dab_tiles(sd, object, brush, node_mask, true, tiles)) {
          const int done = smooth_grids_gpu(sd,
                                            faces,
                                            corner_verts,
                                            ss.boundary_info_cache->verts,
                                            ss.boundary_info_cache->edges,
                                            object,
                                            brush,
                                            strengths,
                                            tiles);
          if (done == strengths.size()) {
            /* The node bounds are made: only the parents are left. */
            pbvh.tag_positions_changed(node_mask);
            pbvh.flush_bounds_to_parents();
            return;
          }
          strengths = strengths.drop_front(done);
        }
      }
#endif
      threading::EnumerableThreadSpecific<LocalData> all_tls;
      for (const float strength : strengths) {
        MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
        node_mask.foreach_index(
            [&](const int i) {
              LocalData &tls = all_tls.local();
              calc_grids(depsgraph,
                         sd,
                         faces,
                         corner_verts,
                         ss.boundary_info_cache->verts,
                         ss.boundary_info_cache->edges,
                         object,
                         brush,
                         strength,
                         nodes[i],
                         tls);
            },
            exec_mode::grain_size(1));
      }
      break;
    }
    case bke::pbvh::Type::BMesh: {
      vert_random_access_ensure(object);
      threading::EnumerableThreadSpecific<LocalData> all_tls;
      for (const float strength : iteration_strengths(brush_strength)) {
        MutableSpan<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
        node_mask.foreach_index(
            [&](const int i) {
              LocalData &tls = all_tls.local();
              calc_bmesh(depsgraph, sd, object, brush, strength, nodes[i], tls);
            },
            exec_mode::grain_size(1));
      }
      break;
    }
  }
  pbvh.tag_positions_changed(node_mask);
  pbvh.update_bounds(depsgraph, object);
}

}  // namespace blender::ed::sculpt_paint::brushes

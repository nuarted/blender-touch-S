/* SPDX-FileCopyrightText: 2024 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * The Clay Strips brush displaces vertices toward the brush plane.
 * The displacement occurs in the direction of the plane's normal.
 * Only vertices located below the plane (in brush-local space) are affected.
 *
 * The magnitude of the displacement is determined by the product of the following factors:
 * - A falloff factor based on the XY distance from the center of the plane
 * - A parabolic falloff factor based on the local Z distance from the plane
 * - Additional standard modifiers such as masking, brush strength, texture masking, etc.
 */

#include "editors/sculpt_paint/mesh/brushes/brushes.hh"

#include "DNA_brush_types.h"
#include "DNA_mesh_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"

#include "BKE_brush.hh"
#include "BKE_mesh.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_ccg.hh"

#include "BLI_enumerable_thread_specific.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#include "editors/sculpt_paint/mesh/sculpt_undo.hh"

#include "bmesh.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#  include "editors/sculpt_paint/mesh/sculpt_undo.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {

inline namespace clay_strips_cc {

struct LocalData {
  Vector<float3> positions;
  Vector<float2> xy_positions;
  Vector<float> z_positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<float3> translations;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts_in_local_box). */
  Vector<int> node_verts;
};

static void apply_z_axis_factors(const Span<float> z_positions, const MutableSpan<float> factors)
{
  PRF_scope(ProfileCategory::Editor);
  BLI_assert(factors.size() == z_positions.size());

  for (const int i : factors.index_range()) {
    const float local_z = z_positions[i];

    /* Note: if `local_z > 1`, then `1 - local_z < 0` and the product is negative. */
    factors[i] *= math::max(0.0f, local_z * (1.0f - local_z));
  }
}

/**
 * If plane trim is enabled, vertices with `z` values greater than the
 * specified `plane_trim` threshold are ignored (i.e., their factors are set to zero).
 */
static void apply_plane_trim_factors(const Brush &brush,
                                     const Span<float> z_positions,
                                     const MutableSpan<float> factors)
{
  PRF_scope(ProfileCategory::Editor);
  BLI_assert(factors.size() == z_positions.size());

  const bool use_plane_trim = brush.flag & BRUSH_PLANE_TRIM;
  if (!use_plane_trim) {
    return;
  }

  for (const int i : factors.index_range()) {
    if (z_positions[i] > brush.plane_trim) {
      factors[i] = 0.0f;
    }
  }
}

static void calc_faces(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       const float4x4 &mat,
                       const float3 &offset,
                       const Span<float3> vert_normals,
                       const MeshAttributeData &attribute_data,
                       const bke::pbvh::MeshNode &node,
                       Object &object,
                       const PositionDeformData &position_data)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;

  const Span<int> verts = node.verts();

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> factors(verts.size());
  fill_factor_from_hide_and_mask(attribute_data.hide_vert, attribute_data.mask, verts, factors);
  filter_region_clip_factors(ss, position_data.eval, verts, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, vert_normals, verts, factors);
  }

  Array<float2, bke::pbvh::MESH_LEAF_LIMIT> xy_positions(verts.size());
  Array<float, bke::pbvh::MESH_LEAF_LIMIT> z_positions(verts.size());

  calc_local_positions(position_data.eval,
                       verts,
                       mat,
                       cache.location_symm,
                       cache.view_normal_symm,
                       eBrushFalloffShape(brush.falloff_shape),
                       xy_positions,
                       z_positions);
  if (eBrushFalloffShape(brush.falloff_shape) == PAINT_FALLOFF_SHAPE_TUBE) {
    z_positions.as_mutable_span().fill(brush.plane_offset);
  }
  apply_z_axis_factors(z_positions, factors);
  apply_plane_trim_factors(brush, z_positions, factors);

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> distances(verts.size());
  calc_brush_cube_distances<float2>(brush, xy_positions, distances);
  filter_distances_with_radius(1.0f, distances, factors);
  apply_hardness_to_distances(1.0f, cache.hardness, distances);
  BKE_brush_calc_curve_factors(eBrushCurvePreset(brush.curve_distance_falloff_preset),
                               brush.curve_distance_falloff,
                               distances,
                               1.0f,
                               factors);

  auto_mask::calc_vert_factors(depsgraph, object, cache.automasking.get(), node, verts, factors);

  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, position_data.eval, verts, factors);

  Array<float3, bke::pbvh::MESH_LEAF_LIMIT> translations(verts.size());
  translations_from_offset_and_factors(offset, factors, translations);

  clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
  position_data.deform(translations, verts);
}

static void calc_grids_whole(const Depsgraph &depsgraph,
                             const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const float3 &offset,
                             const bke::pbvh::GridsNode &node,
                             LocalData &tls,
                             bool apply);

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float4x4 &mat,
                       const float3 &offset,
                       const bke::pbvh::GridsNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const Span<int> grids = node.grids();

  /* Only the vertices the dab can reach: inside the strip's square across, and between the plane
   * and one radius above it (#apply_z_axis_factors). The tube shape measures differently. */
  if (eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_TUBE &&
      sparse_grid_verts_in_local_box(ss,
                                     brush,
                                     node,
                                     mat,
                                     float3(-1.0f, -1.0f, 0.0f),
                                     float3(1.0f, 1.0f, 1.0f),
                                     tls.node_verts))
  {
    const Span<int> node_verts = tls.node_verts;
    Array<float3> dense;
    if (bke::pbvh::sculpt_debug_verify()) {
      /* The full computation, not applied, to check the sparse one against. */
      calc_grids_whole(depsgraph, sd, object, brush, mat, offset, node, tls, false);
      dense = Array<float3>(tls.translations.as_span());
    }
    const MutableSpan positions = gather_grids_positions_sparse(
        subdiv_ccg, grids, node_verts, tls.positions);
    tls.factors.resize(positions.size());
    const MutableSpan<float> factors = tls.factors;
    fill_factor_from_hide_and_mask_sparse(subdiv_ccg, grids, node_verts, factors);
    filter_region_clip_factors(ss, positions, factors);
    tls.xy_positions.resize(positions.size());
    tls.z_positions.resize(positions.size());
    MutableSpan<float2> xy_positions = tls.xy_positions;
    MutableSpan<float> z_positions = tls.z_positions;
    calc_local_positions(positions,
                         mat,
                         cache.location_symm,
                         cache.view_normal_symm,
                         eBrushFalloffShape(brush.falloff_shape),
                         xy_positions,
                         z_positions);
    apply_z_axis_factors(z_positions, factors);
    apply_plane_trim_factors(brush, z_positions, factors);
    tls.distances.resize(positions.size());
    const MutableSpan<float> distances = tls.distances;
    calc_brush_cube_distances<float2>(brush, xy_positions, distances);
    filter_distances_with_radius(1.0f, distances, factors);
    apply_hardness_to_distances(1.0f, cache.hardness, distances);
    BKE_brush_calc_curve_factors(eBrushCurvePreset(brush.curve_distance_falloff_preset),
                                 brush.curve_distance_falloff,
                                 distances,
                                 1.0f,
                                 factors);
    calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);
    tls.translations.resize(positions.size());
    translations_from_offset_and_factors(offset, factors, tls.translations);
    clip_and_lock_translations(sd, ss, positions, tls.translations);
    if (!dense.is_empty()) {
      verify_sparse_translations("clay_strips", dense, node_verts, tls.translations);
    }
    apply_translations_sparse(tls.translations, grids, node_verts, subdiv_ccg);
    return;
  }
  calc_grids_whole(depsgraph, sd, object, brush, mat, offset, node, tls, true);
}

/** The whole node; with #apply false, the translations are left in #LocalData::translations. */
static void calc_grids_whole(const Depsgraph &depsgraph,
                             const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const float3 &offset,
                             const bke::pbvh::GridsNode &node,
                             LocalData &tls,
                             const bool apply)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const Span<int> grids = node.grids();
  const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);

  tls.factors.resize(positions.size());
  const MutableSpan<float> factors = tls.factors;
  fill_factor_from_hide_and_mask(subdiv_ccg, grids, factors);
  filter_region_clip_factors(ss, positions, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, subdiv_ccg, grids, factors);
  }

  tls.xy_positions.resize(positions.size());
  tls.z_positions.resize(positions.size());
  MutableSpan<float2> xy_positions = tls.xy_positions;
  MutableSpan<float> z_positions = tls.z_positions;

  calc_local_positions(positions,
                       mat,
                       cache.location_symm,
                       cache.view_normal_symm,
                       eBrushFalloffShape(brush.falloff_shape),
                       xy_positions,
                       z_positions);
  if (eBrushFalloffShape(brush.falloff_shape) == PAINT_FALLOFF_SHAPE_TUBE) {
    z_positions.fill(brush.plane_offset);
  }
  apply_z_axis_factors(z_positions, factors);
  apply_plane_trim_factors(brush, z_positions, factors);

  tls.distances.resize(positions.size());
  const MutableSpan<float> distances = tls.distances;
  calc_brush_cube_distances<float2>(brush, xy_positions, distances);
  filter_distances_with_radius(1.0f, distances, factors);
  apply_hardness_to_distances(1.0f, cache.hardness, distances);
  BKE_brush_calc_curve_factors(eBrushCurvePreset(brush.curve_distance_falloff_preset),
                               brush.curve_distance_falloff,
                               distances,
                               1.0f,
                               factors);

  auto_mask::calc_grids_factors(depsgraph, object, cache.automasking.get(), node, grids, factors);

  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

  tls.translations.resize(positions.size());
  translations_from_offset_and_factors(offset, factors, tls.translations);

  clip_and_lock_translations(sd, ss, positions, tls.translations);
  if (!apply) {
    return;
  }
  apply_translations(tls.translations, grids, subdiv_ccg);
}

static void calc_bmesh(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float4x4 &mat,
                       const float3 &offset,
                       bke::pbvh::BMeshNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;

  const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&node);
  const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

  tls.factors.resize(verts.size());
  const MutableSpan<float> factors = tls.factors;
  fill_factor_from_hide_and_mask(*ss.bm, verts, factors);
  filter_region_clip_factors(ss, positions, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, verts, factors);
  }

  tls.xy_positions.resize(positions.size());
  tls.z_positions.resize(positions.size());
  MutableSpan<float2> xy_positions = tls.xy_positions;
  MutableSpan<float> z_positions = tls.z_positions;

  calc_local_positions(positions,
                       mat,
                       cache.location_symm,
                       cache.view_normal_symm,
                       eBrushFalloffShape(brush.falloff_shape),
                       xy_positions,
                       z_positions);
  if (eBrushFalloffShape(brush.falloff_shape) == PAINT_FALLOFF_SHAPE_TUBE) {
    z_positions.fill(brush.plane_offset);
  }
  apply_z_axis_factors(z_positions, factors);
  apply_plane_trim_factors(brush, z_positions, factors);

  tls.distances.resize(positions.size());
  const MutableSpan<float> distances = tls.distances;
  calc_brush_cube_distances<float2>(brush, xy_positions, distances);
  filter_distances_with_radius(1.0f, distances, factors);
  apply_hardness_to_distances(1.0f, cache.hardness, distances);
  BKE_brush_calc_curve_factors(eBrushCurvePreset(brush.curve_distance_falloff_preset),
                               brush.curve_distance_falloff,
                               distances,
                               1.0f,
                               factors);

  auto_mask::calc_vert_factors(depsgraph, object, cache.automasking.get(), node, verts, factors);

  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

  tls.translations.resize(positions.size());
  translations_from_offset_and_factors(offset, factors, tls.translations);

  clip_and_lock_translations(sd, ss, positions, tls.translations);
  apply_translations(tls.translations, verts);
}

}  // namespace clay_strips_cc

#ifdef WITH_APPLE_CROSSPLATFORM
/**
 * SHARiT: the box a fused dab's strip is expected to lie in: the strip's box (-1..1, -1..1, 0..1
 * in its space) as the last step's normal places it at the cursor, grown by a margin of the
 * radius on every side.
 */
static void fused_expected_box(const SculptSession &ss,
                               const Brush &brush,
                               const float displace,
                               const bool flip,
                               float4x4 &r_mat,
                               float3 &r_half_lengths)
{
  const StrokeCache &cache = *ss.cache;
  const float3 expected_normal = cache.sculpt_normal;
  float3 expected_center = cache.location_symm;
  expected_center += expected_normal * cache.scale * displace;
  r_mat = clay_strips::calc_local_matrix(brush, cache, expected_normal, expected_center, flip);
  const float margin = gpu_sculpt::mesh_plane_fused_margin();
  r_half_lengths = float3(
      1.0f + margin, 1.0f + margin / std::max(brush.tip_scale_x, 0.01f), 0.5f + margin);
}

/**
 * SHARiT: a dense mesh's dab whose plane was left to the brush pass
 * (#clay_strips::calc_node_mask): the area sample, the plane and the brush in one GPU submission
 * (#gpu_sculpt::mesh_plane_fused_dab). `node_mask` holds the nodes the strip was expected to
 * reach; the ones it really reaches are found once the plane is known, as the usual search does.
 */
static void do_clay_strips_brush_fused_mesh(const Depsgraph &depsgraph,
                                            const Sculpt &sd,
                                            Object &object,
                                            const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  StrokeCache &cache = *ss.cache;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);
  const bool flip = cache.bstrength < 0.0f;
  const float displace = cache.radius * brush_plane_offset_get(brush, ss) * (flip ? -1.0f : 1.0f);
  IndexMaskMemory memory;
  /* The sample's nodes, the plane from the sample and the nodes it reaches, as
   * #clay_strips::calc_node_mask makes them. */
  const IndexMask sample_mask = gather_nodes(pbvh,
                                             eBrushFalloffShape(brush.falloff_shape),
                                             !cache.accum,
                                             cache.location_symm,
                                             math::square(cache.radius * std::numbers::sqrt2),
                                             cache.view_normal_symm,
                                             memory);
  /* The box the expected nodes were searched with (before this step sets the sculpt normal). */
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  float4x4 expected_mat;
  float3 expected_half_lengths;
  fused_expected_box(ss, brush, displace, flip, expected_mat, expected_half_lengths);
  float3 plane_normal(0.0f);
  float3 plane_center(0.0f);
  const auto plane_from_sample = [&](const float3 &area_no, const float3 &area_co) {
    plane_normal = tilt_apply_to_normal(area_no, cache, brush.tilt_strength_factor);
    plane_center = area_co;
    plane_center += plane_normal * cache.scale * displace;
  };
  const auto reached = [&]() {
    const float4x4 mat = clay_strips::calc_local_matrix(
        brush, cache, plane_normal, plane_center, flip);
    /* While the strip's box lies inside the expected one, every node it reaches is among the
     * expected ones (the box test is exact): those are picked from them without walking the tree
     * again. */
    const float4x4 strip_to_expected = expected_mat * math::invert(mat);
    bool inside = true;
    for (int corner = 0; corner < 8 && inside; corner++) {
      const float3 local = math::transform_point(
          strip_to_expected,
          float3((corner & 1) ? 1.0f : -1.0f, (corner & 2) ? 1.0f : -1.0f, (corner & 4) ? 1.0f : 0.0f));
      const float3 excess = math::abs(local - float3(0.0f, 0.0f, 0.5f)) -
                            expected_half_lengths * 0.999f;
      /* (False for a strip space that isn't finite.) */
      inside = math::reduce_max(excess) <= 0.0f;
    }
    if (inside) {
      return IndexMask::from_predicate(node_mask, memory, [&](const int i) {
        return node_in_box_positive_z(mat, nodes[i].bounds());
      });
    }
    return bke::pbvh::search_nodes(pbvh, memory, [&](const bke::pbvh::Node &node) {
      if (node_fully_masked_or_hidden(node)) {
        return false;
      }
      return node_in_box_positive_z(mat, node.bounds());
    });
  };
  gpu_sculpt::MeshFusedResult result;
  IndexMask exact;
  const bool fused = gpu_sculpt::mesh_plane_fused_dab(
      depsgraph,
      sd,
      object,
      brush,
      gpu_sculpt::MeshFusedKind::ClayStrips,
      sample_mask,
      node_mask,
      displace,
      cache.bstrength,
      0.0f,
      0.0f,
      result,
      [&](const gpu_sculpt::MeshFusedResult &r) {
        plane_from_sample(r.area_no, r.area_co);
        if (r.valid) {
          exact = reached();
        }
      });
  if (fused) {
    /* As #calc_brush_plane leaves them. */
    cache.sculpt_normal = result.area_no;
    cache.last_center = result.area_co;
  }
  else {
    float3 area_no;
    float3 area_co;
    calc_brush_plane(depsgraph, brush, object, sample_mask, area_no, area_co);
    plane_from_sample(area_no, area_co);
  }
  if (math::is_zero(plane_normal)) {
    /* No plane: the usual search finds no nodes, and the step ends there. */
    return;
  }
  /* As #update_sculpt_normal with the plane's normal (a cube tip needs it). */
  if (BKE_brush_has_cube_tip(&brush, PaintMode::Sculpt)) {
    cache.sculpt_normal = plane_normal;
    cache.sculpt_normal_symm = plane_normal;
  }
  if (fused && result.valid) {
    /* Nodes the strip reaches outside the expected ones get the usual dab with the same plane. */
    const IndexMask missed = IndexMask::from_difference(exact, node_mask, memory);
    if (!missed.is_empty()) {
      gpu_sculpt::mesh_plane_fused_missed();
      undo::push_nodes(depsgraph, object, missed, undo::Type::Position);
      do_clay_strips_brush(depsgraph, sd, object, missed, plane_normal, plane_center);
    }
    pbvh.tag_positions_changed(IndexMask::from_intersection(exact, node_mask, memory));
    pbvh.flush_bounds_to_parents();
    return;
  }
  /* Not fused, or no strip space to work with: the usual dab over the nodes the strip reaches. */
  exact = reached();
  const IndexMask missed = IndexMask::from_difference(exact, node_mask, memory);
  if (!missed.is_empty()) {
    undo::push_nodes(depsgraph, object, missed, undo::Type::Position);
  }
  do_clay_strips_brush(depsgraph, sd, object, exact, plane_normal, plane_center);
}
#endif

void do_clay_strips_brush_deferred(const Depsgraph &depsgraph,
                                   const Sculpt &sd,
                                   Object &object,
                                   const IndexMask &node_mask)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* A dense mesh's fused dab (false for multires). */
  if (gpu_sculpt::mesh_plane_fused_take(object)) {
    do_clay_strips_brush_fused_mesh(depsgraph, sd, object, node_mask);
    return;
  }
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);
  SculptSession &ss = *object.runtime->sculpt_session;
  StrokeCache &cache = *ss.cache;
  IndexMaskMemory memory;
  Vector<int> reach_nodes;
  float3 plane_normal;
  float3 plane_center;
  switch (gpu_sculpt::grids_clay_strips_deferred(
      object, brush, reach_nodes, plane_normal, plane_center))
  {
    case gpu_sculpt::StripsDab::Done:
      return;
    case gpu_sculpt::StripsDab::Refused: {
      /* The strip reaches past the nodes undo was pushed for: the rest pushed (nothing has moved),
       * then the dab with the GPU's plane, over every node it could reach. */
      const IndexMask reach_mask = IndexMask::from_indices<int>(reach_nodes, memory);
      undo::push_nodes(depsgraph, object, reach_mask, undo::Type::Position);
      do_clay_strips_brush(depsgraph, sd, object, reach_mask, plane_normal, plane_center);
      return;
    }
    case gpu_sculpt::StripsDab::Declined:
      break;
  }
  /* The GPU declined: the plane and the exact node mask on the CPU (#clay_strips::calc_node_mask),
   * undo for those nodes, the sculpt normal as #update_sculpt_normal sets it, then the dab. */
  const CursorSampleResult exact = clay_strips::calc_node_mask(depsgraph, object, brush, memory);
  if (exact.node_mask.is_empty()) {
    return;
  }
  undo::push_nodes(depsgraph, object, exact.node_mask, undo::Type::Position);
  cache.sculpt_normal = *exact.plane_normal;
  cache.sculpt_normal_symm = *exact.plane_normal;
  do_clay_strips_brush(
      depsgraph, sd, object, exact.node_mask, *exact.plane_normal, *exact.plane_center);
#else
  UNUSED_VARS(depsgraph, sd, object, node_mask);
#endif
}

void do_clay_strips_brush(const Depsgraph &depsgraph,
                          const Sculpt &sd,
                          Object &object,
                          const IndexMask &node_mask,
                          const float3 &plane_normal,
                          const float3 &plane_center)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const bool flip = (ss.cache->bstrength < 0.0f);

  /* Note: This return has to happen *after* the call to calc_brush_plane for now, as
   * the method is not idempotent and sets variables inside the stroke cache. */
  if (math::is_zero(ss.cache->grab_delta_symm)) {
    return;
  }

  const float3 &tip_normal = eBrushFalloffShape(brush.falloff_shape) ==
                                     PAINT_FALLOFF_SHAPE_SPHERE ?
                                 plane_normal :
                                 ss.cache->view_normal_symm;
  const float4x4 mat = clay_strips::calc_local_matrix(
      brush, *ss.cache, tip_normal, plane_center, flip);

  const float3 offset = plane_normal * ss.cache->bstrength * ss.cache->radius;

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (the tube shape measures differently). */
      if (eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_TUBE &&
          gpu_sculpt::mesh_clay_strips_brush(depsgraph, sd, object, brush, mat, offset, node_mask))
      {
        break;
      }
#endif
      Mesh &mesh = *id_cast<Mesh *>(object.data);
      MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      const PositionDeformData position_data(depsgraph, object);
      const MeshAttributeData attribute_data(mesh);
      const Span<float3> vert_normals = bke::pbvh::vert_normals_eval(depsgraph, object);
      node_mask.foreach_index(
          [&](const int i) {
            calc_faces(depsgraph,
                       sd,
                       brush,
                       mat,
                       offset,
                       vert_normals,
                       attribute_data,
                       nodes[i],
                       object,
                       position_data);
            bke::pbvh::update_node_bounds_mesh(position_data.eval, nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::Grids: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (the tube shape measures differently). */
      if (eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_TUBE &&
          gpu_sculpt::grids_clay_strips_brush(sd, object, brush, mat, offset, node_mask))
      {
        break;
      }
#endif
      SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      MutableSpan<float3> positions = subdiv_ccg.positions;
      MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_grids(depsgraph, sd, object, brush, mat, offset, nodes[i], tls);
            bke::pbvh::update_node_bounds_grids(subdiv_ccg.grid_area, positions, nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::BMesh: {
      MutableSpan<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_bmesh(depsgraph, sd, object, brush, mat, offset, nodes[i], tls);
            bke::pbvh::update_node_bounds_bmesh(nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
  }
  pbvh.tag_positions_changed(node_mask);
  pbvh.flush_bounds_to_parents();
}

namespace clay_strips {

float4x4 calc_local_matrix(const Brush &brush,
                           const StrokeCache &cache,
                           const float3 &tip_normal,
                           const float3 &plane_center,
                           const bool flip)
{
  /* TODO: the current calculations always behave as if Rake is enabled. Use similar logic to
   * calc_brush_local_mat in sculpt.cc to fix the issue. */

  float4x4 mat = float4x4::identity();
  mat.x_axis() = math::cross(tip_normal, cache.grab_delta_symm);
  mat.y_axis() = math::cross(tip_normal, mat.x_axis());
  mat.z_axis() = tip_normal;

  /* Flip the z-axis so that the vertices below the plane have positive z-coordinates. When the
   * brush is inverted, the affected z-coordinates are already positive. */
  if (!flip) {
    mat.z_axis() *= -1.0f;
  }

  mat.location() = plane_center;
  mat = math::normalize(mat);

  /* Scale brush local space matrix. */
  const float4x4 scale = math::from_scale<float4x4>(float3(cache.radius));
  float4x4 tmat = mat * scale;
  tmat.y_axis() *= brush.tip_scale_x;
  mat = math::invert(tmat);
  return mat;
}

CursorSampleResult calc_node_mask(const Depsgraph &depsgraph,
                                  Object &object,
                                  const Brush &brush,
                                  IndexMaskMemory &memory)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const SculptSession &ss = *object.runtime->sculpt_session;

  const eBrushFalloffShape falloff_shape = eBrushFalloffShape(brush.falloff_shape);

  const bool flip = (ss.cache->bstrength < 0.0f);
  const float displace = ss.cache->radius * brush_plane_offset_get(brush, ss) *
                         (flip ? -1.0f : 1.0f);

  /* TODO: Test to see if the sqrt2 extra factor can be removed */
  const float initial_radius_squared = math::square(ss.cache->radius * std::numbers::sqrt2);

  const bool use_original = !ss.cache->accum;
#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: a dense mesh's dab in one GPU submission makes the plane with its brush pass
   * (#do_clay_strips_brush_fused_mesh), so the nodes can't follow from it here: the ones the strip
   * is expected to reach, its box as the last step's normal places it at the cursor, grown by a
   * margin of the radius on every side. */
  if (pbvh.type() == bke::pbvh::Type::Mesh && falloff_shape == PAINT_FALLOFF_SHAPE_SPHERE &&
      !math::is_zero(ss.cache->sculpt_normal) && ss.cache->vc && ss.cache->vc->scene &&
      ss.cache->vc->scene->toolsettings && ss.cache->vc->scene->toolsettings->sculpt)
  {
    const Sculpt &sd = *ss.cache->vc->scene->toolsettings->sculpt;
    if (gpu_sculpt::mesh_plane_fused_wanted(
            sd, object, brush, gpu_sculpt::MeshFusedKind::ClayStrips, nullptr))
    {
      float4x4 mat;
      float3 half_lengths;
      fused_expected_box(ss, brush, displace, flip, mat, half_lengths);
      const IndexMask expected = bke::pbvh::search_nodes(
          pbvh, memory, [&](const bke::pbvh::Node &node) {
            if (node_fully_masked_or_hidden(node)) {
              return false;
            }
            return node_in_box(mat, node.bounds(), float3(0.0f, 0.0f, 0.5f), half_lengths, true);
          });
      if (gpu_sculpt::mesh_plane_fused_wanted(
              sd, object, brush, gpu_sculpt::MeshFusedKind::ClayStrips, &expected))
      {
        gpu_sculpt::mesh_plane_fused_defer(object);
        CursorSampleResult result;
        result.node_mask = expected;
        result.plane_deferred = true;
        return result;
      }
    }
  }
#endif
  const IndexMask initial_node_mask = gather_nodes(pbvh,
                                                   falloff_shape,
                                                   use_original,
                                                   ss.cache->location_symm,
                                                   initial_radius_squared,
                                                   ss.cache->view_normal_symm,
                                                   memory);

  float3 plane_center;
  float3 plane_normal;
  calc_brush_plane(depsgraph, brush, object, initial_node_mask, plane_normal, plane_center);
  plane_normal = tilt_apply_to_normal(plane_normal, *ss.cache, brush.tilt_strength_factor);
  plane_center += plane_normal * ss.cache->scale * displace;

  if (math::is_zero(ss.cache->grab_delta_symm) || math::is_zero(plane_normal)) {
    /* The brush local matrix is degenerate: return an empty index mask. */
    return {IndexMask(), plane_center, plane_normal};
  }

  switch (falloff_shape) {
    case PAINT_FALLOFF_SHAPE_SPHERE: {
      const float4x4 mat = calc_local_matrix(brush, *ss.cache, plane_normal, plane_center, flip);
      const IndexMask plane_mask = bke::pbvh::search_nodes(
          pbvh, memory, [&](const bke::pbvh::Node &node) {
            if (node_fully_masked_or_hidden(node)) {
              return false;
            }
            return node_in_box_positive_z(mat, node.bounds());
          });
      return {plane_mask, plane_center, plane_normal};
    }

    case PAINT_FALLOFF_SHAPE_TUBE: {
      const float4x4 mat = calc_local_matrix(
          brush, *ss.cache, ss.cache->view_normal_symm, plane_center, flip);
      const IndexMask plane_mask = bke::pbvh::search_nodes(
          pbvh, memory, [&](const bke::pbvh::Node &node) {
            if (node_fully_masked_or_hidden(node)) {
              return false;
            }
            return node_in_box(mat, node.bounds(), float3(0.0f), float3(1.0f, 1.0f, 1.0f), false);
          });
      return {plane_mask, plane_center, plane_normal};
    }
  }

  BLI_assert_unreachable();
  return {};
}
}  // namespace clay_strips

}  // namespace blender::ed::sculpt_paint::brushes

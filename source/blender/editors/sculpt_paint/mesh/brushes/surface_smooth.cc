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

#include "BLI_array.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#include "editors/sculpt_paint/mesh/sculpt_smooth.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "BLI_string.hh"

#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#endif

#include "bmesh.hh"

namespace blender::ed::sculpt_paint::brushes {

inline namespace surface_smooth_cc {

struct LocalData {
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<int> neighbor_offsets;
  Vector<int> neighbor_data;
  Vector<float3> laplacian_disp;
  Vector<float3> average_positions;
  Vector<float3> translations;
};

BLI_NOINLINE static void clamp_factors(const MutableSpan<float> factors)
{
  PRF_scope(ProfileCategory::Editor);
  for (float &factor : factors) {
    factor = std::clamp(factor, 0.0f, 1.0f);
  }
}

BLI_NOINLINE static void do_surface_smooth_brush_mesh(const Depsgraph &depsgraph,
                                                      const Sculpt &sd,
                                                      const Brush &brush,
                                                      const IndexMask &node_mask,
                                                      Object &object,
                                                      const MutableSpan<float3> all_laplacian_disp)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const StrokeCache &cache = *ss.cache;
  const float alpha = brush.surface_smooth_shape_preservation;
  const float beta = brush.surface_smooth_current_vertex;
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();

  Mesh &mesh = *id_cast<Mesh *>(object.data);
  const OffsetIndices faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const MeshAttributeData attribute_data(mesh);

  const PositionDeformData position_data(depsgraph, object);
  const Span<float3> vert_normals = bke::pbvh::vert_normals_eval(depsgraph, object);

  Array<int> node_offset_data;
  const OffsetIndices node_offsets = create_node_vert_offsets(nodes, node_mask, node_offset_data);
  Array<float> all_factors(node_offsets.total_size());

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[i].verts();

        const MutableSpan<float> factors = all_factors.as_mutable_span().slice(node_offsets[pos]);
        fill_factor_from_hide_and_mask(
            attribute_data.hide_vert, attribute_data.mask, verts, factors);
        filter_region_clip_factors(ss, position_data.eval, verts, factors);
        if (brush.flag & BRUSH_FRONTFACE) {
          calc_front_face(cache.view_normal_symm, vert_normals, verts, factors);
        }

        tls.distances.resize(verts.size());
        const MutableSpan<float> distances = tls.distances;
        calc_brush_distances(
            ss, position_data.eval, verts, eBrushFalloffShape(brush.falloff_shape), distances);
        filter_distances_with_radius(cache.radius, distances, factors);
        apply_hardness_to_distances(cache, distances);
        calc_brush_strength_factors(cache, brush, distances, factors);

        auto_mask::calc_vert_factors(
            depsgraph, object, cache.automasking.get(), nodes[i], verts, factors);

        calc_brush_texture_factors(
            PaintMode::Sculpt, ss, brush, position_data.eval, verts, factors);

        scale_factors(factors, cache.bstrength);
        clamp_factors(factors);
      },
      exec_mode::grain_size(1));

  for ([[maybe_unused]] const int iteration : IndexRange(brush.surface_smooth_iterations)) {
    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Span<int> verts = nodes[i].verts();
          const MutableSpan positions = gather_data_mesh(position_data.eval, verts, tls.positions);
          const OrigPositionData orig_data = orig_position_data_get_mesh(object, nodes[i]);
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          const GroupedSpan<int> neighbors = calc_vert_neighbors(faces,
                                                                 corner_verts,
                                                                 vert_to_face_map,
                                                                 attribute_data.hide_poly,
                                                                 verts,
                                                                 tls.neighbor_offsets,
                                                                 tls.neighbor_data);

          tls.average_positions.resize(verts.size());
          const MutableSpan<float3> average_positions = tls.average_positions;
          smooth::neighbor_data_average_mesh(position_data.eval, neighbors, average_positions);

          tls.laplacian_disp.resize(verts.size());
          const MutableSpan<float3> laplacian_disp = tls.laplacian_disp;
          tls.translations.resize(verts.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_laplacian_step(positions,
                                                orig_data.positions,
                                                average_positions,
                                                alpha,
                                                laplacian_disp,
                                                translations);
          scale_translations(translations, factors);

          scatter_data_mesh(laplacian_disp.as_span(), verts, all_laplacian_disp);

          clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
          position_data.deform(translations, verts);
        },
        exec_mode::grain_size(1));

    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Span<int> verts = nodes[i].verts();
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          const MutableSpan<float3> laplacian_disp = gather_data_mesh(
              all_laplacian_disp.as_span(), verts, tls.laplacian_disp);

          const GroupedSpan<int> neighbors = calc_vert_neighbors(faces,
                                                                 corner_verts,
                                                                 vert_to_face_map,
                                                                 attribute_data.hide_poly,
                                                                 verts,
                                                                 tls.neighbor_offsets,
                                                                 tls.neighbor_data);

          tls.average_positions.resize(verts.size());
          const MutableSpan<float3> average_laplacian_disps = tls.average_positions;
          smooth::neighbor_data_average_mesh(
              all_laplacian_disp.as_span(), neighbors, average_laplacian_disps);

          tls.translations.resize(verts.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_displace_step(
              laplacian_disp, average_laplacian_disps, beta, translations);
          scale_translations(translations, factors);

          clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
          position_data.deform(translations, verts);
        },
        exec_mode::grain_size(1));
  }
}

BLI_NOINLINE static void do_surface_smooth_brush_grids(
    const Depsgraph &depsgraph,
    const Sculpt &sd,
    const Brush &brush,
    const IndexMask &node_mask,
    Object &object,
    const MutableSpan<float3> all_laplacian_disp,
    /* SHARiT: each Laplacian step's neighbors from the positions before it (the GPU's order; the
     * self-check's reference). */
    const bool from_snapshot = false)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const StrokeCache &cache = *ss.cache;
  const float alpha = brush.surface_smooth_shape_preservation;
  const float beta = brush.surface_smooth_current_vertex;
  MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();

  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  Array<int> node_offset_data;
  const OffsetIndices node_offsets = create_node_vert_offsets(
      BKE_subdiv_ccg_key_top_level(subdiv_ccg), nodes, node_mask, node_offset_data);
  Array<float> all_factors(node_offsets.total_size());

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        LocalData &tls = all_tls.local();
        const Span<int> grids = nodes[i].grids();
        const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);

        const MutableSpan<float> factors = all_factors.as_mutable_span().slice(node_offsets[pos]);
        fill_factor_from_hide_and_mask(subdiv_ccg, grids, factors);
        filter_region_clip_factors(ss, positions, factors);
        if (brush.flag & BRUSH_FRONTFACE) {
          calc_front_face(cache.view_normal_symm, subdiv_ccg, grids, factors);
        }

        tls.distances.resize(positions.size());
        const MutableSpan<float> distances = tls.distances;
        calc_brush_distances(ss, positions, eBrushFalloffShape(brush.falloff_shape), distances);
        filter_distances_with_radius(cache.radius, distances, factors);
        apply_hardness_to_distances(cache, distances);
        calc_brush_strength_factors(cache, brush, distances, factors);

        auto_mask::calc_grids_factors(
            depsgraph, object, cache.automasking.get(), nodes[i], grids, factors);

        calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

        scale_factors(factors, cache.bstrength);
        clamp_factors(factors);
      },
      exec_mode::grain_size(1));

  for ([[maybe_unused]] const int iteration : IndexRange(brush.surface_smooth_iterations)) {
    Array<float3> snapshot;
    if (from_snapshot) {
      snapshot = Array<float3>(subdiv_ccg.positions.as_span());
    }
    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Span<int> grids = nodes[i].grids();
          const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
          const OrigPositionData orig_data = orig_position_data_get_grids(object, nodes[i]);
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          tls.average_positions.resize(positions.size());
          const MutableSpan<float3> average_positions = tls.average_positions;
          smooth::average_data_grids(subdiv_ccg,
                                     from_snapshot ? snapshot.as_span() :
                                                     subdiv_ccg.positions.as_span(),
                                     grids,
                                     average_positions);

          tls.laplacian_disp.resize(positions.size());
          const MutableSpan<float3> laplacian_disp = tls.laplacian_disp;
          tls.translations.resize(positions.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_laplacian_step(positions,
                                                orig_data.positions,
                                                average_positions,
                                                alpha,
                                                laplacian_disp,
                                                translations);
          scale_translations(translations, factors);

          scatter_data_grids(subdiv_ccg, laplacian_disp.as_span(), grids, all_laplacian_disp);

          clip_and_lock_translations(sd, ss, positions, translations);
          apply_translations(translations, grids, subdiv_ccg);
        },
        exec_mode::grain_size(1));

    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Span<int> grids = nodes[i].grids();
          const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          const MutableSpan<float3> laplacian_disp = gather_data_grids(
              subdiv_ccg, all_laplacian_disp.as_span(), grids, tls.laplacian_disp);

          tls.average_positions.resize(positions.size());
          const MutableSpan<float3> average_laplacian_disps = tls.average_positions;
          smooth::average_data_grids(
              subdiv_ccg, all_laplacian_disp.as_span(), grids, average_laplacian_disps);

          tls.translations.resize(positions.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_displace_step(
              laplacian_disp, average_laplacian_disps, beta, translations);
          scale_translations(translations, factors);

          clip_and_lock_translations(sd, ss, positions, translations);
          apply_translations(translations, grids, subdiv_ccg);
        },
        exec_mode::grain_size(1));
  }
}

BLI_NOINLINE static void do_surface_smooth_brush_bmesh(
    const Depsgraph &depsgraph,
    const Sculpt &sd,
    const Brush &brush,
    const IndexMask &node_mask,
    Object &object,
    const MutableSpan<float3> all_laplacian_disp)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const StrokeCache &cache = *ss.cache;
  const float alpha = brush.surface_smooth_shape_preservation;
  const float beta = brush.surface_smooth_current_vertex;
  MutableSpan<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();

  Array<int> node_offset_data;
  const OffsetIndices node_offsets = create_node_vert_offsets_bmesh(
      nodes, node_mask, node_offset_data);
  Array<float> all_factors(node_offsets.total_size());

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        LocalData &tls = all_tls.local();
        const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&nodes[i]);
        const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

        const MutableSpan<float> factors = all_factors.as_mutable_span().slice(node_offsets[pos]);
        fill_factor_from_hide_and_mask(*ss.bm, verts, factors);
        filter_region_clip_factors(ss, positions, factors);
        if (brush.flag & BRUSH_FRONTFACE) {
          calc_front_face(cache.view_normal_symm, verts, factors);
        }

        tls.distances.resize(positions.size());
        const MutableSpan<float> distances = tls.distances;
        calc_brush_distances(ss, positions, eBrushFalloffShape(brush.falloff_shape), distances);
        filter_distances_with_radius(cache.radius, distances, factors);
        apply_hardness_to_distances(cache, distances);
        calc_brush_strength_factors(cache, brush, distances, factors);

        auto_mask::calc_vert_factors(
            depsgraph, object, cache.automasking.get(), nodes[i], verts, factors);

        calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

        scale_factors(factors, cache.bstrength);
        clamp_factors(factors);
      },
      exec_mode::grain_size(1));

  for ([[maybe_unused]] const int iteration : IndexRange(brush.surface_smooth_iterations)) {
    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&nodes[i]);
          const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);
          Array<float3> orig_positions(verts.size());
          Array<float3> orig_normals(verts.size());
          orig_position_data_gather_bmesh(*ss.bm_log, verts, orig_positions, orig_normals);
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          tls.average_positions.resize(positions.size());
          const MutableSpan<float3> average_positions = tls.average_positions;
          smooth::neighbor_position_average_bmesh(verts, average_positions);

          tls.laplacian_disp.resize(positions.size());
          const MutableSpan<float3> laplacian_disp = tls.laplacian_disp;
          tls.translations.resize(positions.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_laplacian_step(
              positions, orig_positions, average_positions, alpha, laplacian_disp, translations);
          scale_translations(translations, factors);

          scatter_data_bmesh(laplacian_disp.as_span(), verts, all_laplacian_disp);

          clip_and_lock_translations(sd, ss, positions, translations);
          apply_translations(translations, verts);
        },
        exec_mode::grain_size(1));

    node_mask.foreach_index(
        [&](const int i, const int pos) {
          LocalData &tls = all_tls.local();
          const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&nodes[i]);
          const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);
          const Span<float> factors = all_factors.as_span().slice(node_offsets[pos]);

          const MutableSpan<float3> laplacian_disp = gather_data_bmesh(
              all_laplacian_disp.as_span(), verts, tls.laplacian_disp);

          tls.average_positions.resize(positions.size());
          const MutableSpan<float3> average_laplacian_disps = tls.average_positions;
          smooth::average_data_bmesh(all_laplacian_disp.as_span(), verts, average_laplacian_disps);

          tls.translations.resize(positions.size());
          const MutableSpan<float3> translations = tls.translations;
          smooth::surface_smooth_displace_step(
              laplacian_disp, average_laplacian_disps, beta, translations);
          scale_translations(translations, factors);

          clip_and_lock_translations(sd, ss, positions, translations);
          apply_translations(translations, verts);
        },
        exec_mode::grain_size(1));
  }
}

}  // namespace surface_smooth_cc

void do_surface_smooth_brush(const Depsgraph &depsgraph,
                             const Sculpt &sd,
                             Object &object,
                             const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

  if (ss.cache->surface_smooth_laplacian_disp.is_empty()) {
    BLI_assert_msg(stroke_is_first_brush_step(*ss.cache),
                   "Should only be allocated on the first step");
    ss.cache->surface_smooth_laplacian_disp = Array<float3>(vertex_count_get(object), float3(0));
  }

  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh:
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (the node bounds are made then). */
      if (gpu_sculpt::mesh_surface_smooth_brush(
              depsgraph, sd, object, brush, ss.cache->surface_smooth_laplacian_disp, node_mask))
      {
        pbvh.tag_positions_changed(node_mask);
        pbvh.flush_bounds_to_parents();
        return;
      }
#endif
      do_surface_smooth_brush_mesh(
          depsgraph, sd, brush, node_mask, object, ss.cache->surface_smooth_laplacian_disp);
      break;
    case bke::pbvh::Type::Grids: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT (brushes): on the GPU when it can take the dab. With `sculpt_verify_` on, the CPU
       * also runs from the same positions and displacements, each Laplacian step's neighbors from
       * before it (as the GPU reads them), and the two are compared (the CPU's kept). */
      {
        SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
        MutableSpan<float3> laplacian = ss.cache->surface_smooth_laplacian_disp;
        const bool verify = bke::pbvh::sculpt_debug_verify();
        Array<float3> before_positions, before_laplacian;
        if (verify) {
          before_positions = Array<float3>(subdiv_ccg.positions.as_span());
          before_laplacian = Array<float3>(laplacian.as_span());
        }
        if (gpu_sculpt::grids_surface_smooth_brush(sd, object, brush, laplacian, node_mask)) {
          if (verify) {
            const Array<float3> gpu_positions(subdiv_ccg.positions.as_span());
            const Array<float3> gpu_laplacian(laplacian.as_span());
            subdiv_ccg.positions.as_mutable_span().copy_from(before_positions);
            laplacian.copy_from(before_laplacian);
            do_surface_smooth_brush_grids(
                depsgraph, sd, brush, node_mask, object, laplacian, true);
            int64_t differ = 0;
            float max_diff = 0.0f;
            for (const int64_t v : gpu_positions.index_range()) {
              const float d = std::max(math::reduce_max(math::abs(gpu_positions[v] -
                                                                  subdiv_ccg.positions[v])),
                                       math::reduce_max(math::abs(gpu_laplacian[v] - laplacian[v])));
              if (gpu_positions[v] != subdiv_ccg.positions[v] || gpu_laplacian[v] != laplacian[v]) {
                differ++;
                max_diff = std::max(max_diff, d);
              }
            }
            char line[160];
            SNPRINTF(line,
                     "surface smooth gpu vs cpu: %lld of %lld vertices differ, max %g",
                     (long long)differ,
                     (long long)gpu_positions.size(),
                     double(max_diff));
            bke::pbvh::sculpt_debug_log(line);
          }
          break;
        }
      }
#endif
      do_surface_smooth_brush_grids(
          depsgraph, sd, brush, node_mask, object, ss.cache->surface_smooth_laplacian_disp);
      break;
    }
    case bke::pbvh::Type::BMesh: {
      vert_random_access_ensure(object);
      do_surface_smooth_brush_bmesh(
          depsgraph, sd, brush, node_mask, object, ss.cache->surface_smooth_laplacian_disp);
      break;
    }
  }
  pbvh.tag_positions_changed(node_mask);
  pbvh.update_bounds(depsgraph, object);
}

}  // namespace blender::ed::sculpt_paint::brushes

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

#include "BKE_attribute.hh"
#include "BKE_mesh.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_ccg.hh"

#include "BLI_array.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/paint_mask.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"

#include "bmesh.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {

inline namespace layer_cc {

struct LocalData {
  Vector<float3> persistent_positions;
  Vector<float3> persistent_normals;
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<float> masks;
  Vector<float> displacement_factors;
  Vector<float3> translations;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts_orig). */
  Vector<int> node_verts;
  Vector<float3> orig_positions;
  Vector<float3> orig_normals;
};

BLI_NOINLINE static void offset_displacement_factors(const MutableSpan<float> displacement_factors,
                                                     const Span<float> factors,
                                                     const float strength)
{
  PRF_scope(ProfileCategory::Editor);
  for (const int i : displacement_factors.index_range()) {
    displacement_factors[i] += factors[i] * strength * (1.05f - std::abs(displacement_factors[i]));
  }
}

/**
 * When using persistent base, the layer brush (holding Control) invert mode resets the
 * height of the layer to 0. This makes possible to clean edges of previously added layers
 * on top of the base.
 *
 * The main direction of the layers is inverted using the regular brush strength with the
 * brush direction property.
 */
BLI_NOINLINE static void reset_displacement_factors(const MutableSpan<float> displacement_factors,
                                                    const Span<float> factors,
                                                    const float strength)
{
  PRF_scope(ProfileCategory::Editor);
  for (const int i : displacement_factors.index_range()) {
    displacement_factors[i] += std::abs(factors[i] * strength * displacement_factors[i]) *
                               (displacement_factors[i] > 0.0f ? -1.0f : 1.0f);
  }
}

BLI_NOINLINE static void clamp_displacement_factors(const MutableSpan<float> displacement_factors,
                                                    const Span<float> masks)
{
  PRF_scope(ProfileCategory::Editor);
  if (masks.is_empty()) {
    for (const int i : displacement_factors.index_range()) {
      displacement_factors[i] = std::clamp(displacement_factors[i], -1.0f, 1.0f);
    }
  }
  else {
    for (const int i : displacement_factors.index_range()) {
      const float clamp_mask = 1.0f - masks[i];
      displacement_factors[i] = std::clamp(displacement_factors[i], -clamp_mask, clamp_mask);
    }
  }
}

BLI_NOINLINE static void calc_translations(const Span<float3> orig_positions,
                                           const Span<float3> orig_normals,
                                           const Span<float3> positions,
                                           const Span<float> displacement_factors,
                                           const Span<float> factors,
                                           const float height,
                                           const MutableSpan<float3> r_translations)
{
  PRF_scope(ProfileCategory::Editor);
  for (const int i : positions.index_range()) {
    const float3 offset = orig_normals[i] * height * displacement_factors[i];
    const float3 translation = orig_positions[i] + offset - positions[i];
    r_translations[i] = translation * factors[i];
  }
}

BLI_NOINLINE static void calc_translations(const Span<float3> base_positions,
                                           const Span<float3> base_normals,
                                           const Span<int> verts,
                                           const Span<float3> positions,
                                           const Span<float> displacement_factors,
                                           const Span<float> factors,
                                           const float height,
                                           const MutableSpan<float3> r_translations)
{
  PRF_scope(ProfileCategory::Editor);
  for (const int i : positions.index_range()) {
    const float3 offset = base_normals[verts[i]] * height * displacement_factors[i];
    const float3 translation = base_positions[verts[i]] + offset - positions[i];
    r_translations[i] = translation * factors[i];
  }
}

static void calc_faces(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       const MeshAttributeData &attribute_data,
                       const Span<float3> vert_normals,
                       const bool use_persistent_base,
                       const Span<float3> persistent_base_positions,
                       const Span<float3> persistent_base_normals,
                       Object &object,
                       bke::pbvh::MeshNode &node,
                       MutableSpan<float> layer_displacement_factor,
                       const PositionDeformData &position_data)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;

  const Span<int> verts = node.verts();
  const OrigPositionData orig_data = orig_position_data_get_mesh(object, node);
  Array<float3, bke::pbvh::MESH_LEAF_LIMIT> positions(verts.size());
  gather_data_mesh<float3>(position_data.eval, verts, positions);

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> factors(verts.size());
  fill_factor_from_hide_and_mask(attribute_data.hide_vert, attribute_data.mask, verts, factors);
  filter_region_clip_factors(ss, positions, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, vert_normals, verts, factors);
  }

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> distances(verts.size());
  calc_brush_distances(
      ss, orig_data.positions, eBrushFalloffShape(brush.falloff_shape), distances);
  filter_distances_with_radius(cache.radius, distances, factors);
  apply_hardness_to_distances(cache, distances);
  calc_brush_strength_factors(cache, brush, distances, factors);

  auto_mask::calc_vert_factors(depsgraph, object, cache.automasking.get(), node, verts, factors);

  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> masks(attribute_data.mask.is_empty() ? 0 :
                                                                                  verts.size());
  if (!attribute_data.mask.is_empty()) {
    gather_data_mesh<float>(attribute_data.mask, verts, masks);
  }

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> displacement_factors(verts.size());
  gather_data_mesh<float>(layer_displacement_factor.as_span(), verts, displacement_factors);

  if (use_persistent_base) {
    if (cache.toggle_settings.invert) {
      reset_displacement_factors(displacement_factors, factors, cache.bstrength);
    }
    else {
      offset_displacement_factors(displacement_factors, factors, cache.bstrength);
    }
    clamp_displacement_factors(displacement_factors, masks);

    scatter_data_mesh(displacement_factors.as_span(), verts, layer_displacement_factor);

    Array<float3, bke::pbvh::MESH_LEAF_LIMIT> translations(verts.size());
    calc_translations(persistent_base_positions,
                      persistent_base_normals,
                      verts,
                      positions,
                      displacement_factors,
                      factors,
                      brush.height,
                      translations);

    clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
    position_data.deform(translations, verts);
  }
  else {
    offset_displacement_factors(displacement_factors, factors, cache.bstrength);
    clamp_displacement_factors(displacement_factors, masks);

    scatter_data_mesh(displacement_factors.as_span(), verts, layer_displacement_factor);

    Array<float3, bke::pbvh::MESH_LEAF_LIMIT> translations(verts.size());
    calc_translations(orig_data.positions,
                      orig_data.normals,
                      positions,
                      displacement_factors,
                      factors,
                      brush.height,
                      translations);

    clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
    position_data.deform(translations, verts);
  }
}

/** The grid data of the vertices #LocalData::node_verts names (node vertex indices). */
template<typename T>
static MutableSpan<T> gather_data_grids_sparse(const SubdivCCG &subdiv_ccg,
                                               const Span<T> src,
                                               const Span<int> grids,
                                               const Span<int> node_verts,
                                               Vector<T> &dst)
{
  const int grid_area = subdiv_ccg.grid_area;
  dst.resize(node_verts.size());
  for (const int64_t k : node_verts.index_range()) {
    dst[k] = src[grids[node_verts[k] / grid_area] * grid_area + node_verts[k] % grid_area];
  }
  return dst;
}

template<typename T>
static void scatter_data_grids_sparse(const SubdivCCG &subdiv_ccg,
                                      const Span<T> src,
                                      const Span<int> grids,
                                      const Span<int> node_verts,
                                      MutableSpan<T> dst)
{
  const int grid_area = subdiv_ccg.grid_area;
  for (const int64_t k : node_verts.index_range()) {
    dst[grids[node_verts[k] / grid_area] * grid_area + node_verts[k] % grid_area] = src[k];
  }
}

/**
 * The layer step for a set of vertices: the displacement factors (changed in place) and the
 * translations. All spans are for the same vertices.
 */
static void calc_layer(const Sculpt &sd,
                       const Brush &brush,
                       const SculptSession &ss,
                       const bool use_persistent_base,
                       const Span<float3> base_positions,
                       const Span<float3> base_normals,
                       const Span<float3> positions,
                       const Span<float> factors,
                       const Span<float> masks,
                       const MutableSpan<float> displacement_factors,
                       const MutableSpan<float3> translations)
{
  const StrokeCache &cache = *ss.cache;
  if (use_persistent_base && cache.toggle_settings.invert) {
    reset_displacement_factors(displacement_factors, factors, cache.bstrength);
  }
  else {
    offset_displacement_factors(displacement_factors, factors, cache.bstrength);
  }
  clamp_displacement_factors(displacement_factors, masks);
  calc_translations(base_positions,
                    base_normals,
                    positions,
                    displacement_factors,
                    factors,
                    brush.height,
                    translations);
  clip_and_lock_translations(sd, ss, positions, translations);
}

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       Object &object,
                       const bool use_persistent_base,
                       const Span<float3> persistent_base_positions,
                       const Span<float3> persistent_base_normals,
                       bke::pbvh::GridsNode &node,
                       LocalData &tls,
                       MutableSpan<float> layer_displacement_factor)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const Span<int> grids = node.grids();
  const OrigPositionData orig_data = orig_position_data_get_grids(object, node);

  /* Dense (whole node) factors: as before. */
  auto calc_dense_factors = [&](const Span<float3> positions) {
    tls.factors.resize(positions.size());
    const MutableSpan<float> factors = tls.factors;
    fill_factor_from_hide_and_mask(subdiv_ccg, grids, factors);
    filter_region_clip_factors(ss, positions, factors);
    if (brush.flag & BRUSH_FRONTFACE) {
      calc_front_face(cache.view_normal_symm, subdiv_ccg, grids, factors);
    }

    tls.distances.resize(positions.size());
    const MutableSpan<float> distances = tls.distances;
    calc_brush_distances(
        ss, orig_data.positions, eBrushFalloffShape(brush.falloff_shape), distances);
    filter_distances_with_radius(cache.radius, distances, factors);
    apply_hardness_to_distances(cache, distances);
    calc_brush_strength_factors(cache, brush, distances, factors);

    auto_mask::calc_grids_factors(
        depsgraph, object, cache.automasking.get(), node, grids, factors);

    calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

    if (subdiv_ccg.masks.is_empty()) {
      tls.masks.clear();
    }
    else {
      tls.masks.resize(positions.size());
      gather_data_grids(
          subdiv_ccg, subdiv_ccg.masks.as_span(), grids, tls.masks.as_mutable_span());
    }
  };

  /* iPad: only the vertices the dab can reach (measured at their original positions, like the
   * brush distances), when nothing needs the whole node. Those out of reach get a zero factor,
   * which leaves their displacement factor and position as they are. */
  if (sparse_grid_verts_orig(ss, brush, node, orig_data.positions, tls.node_verts)) {
    const Span<int> node_verts = tls.node_verts;
    Array<float3> dense;
    if (bke::pbvh::sculpt_debug_verify()) {
      /* The full computation on copies, not applied, to check the sparse one against. */
      const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
      calc_dense_factors(positions);
      Array<float> displacement_factors(positions.size());
      gather_data_grids(subdiv_ccg,
                        layer_displacement_factor.as_span(),
                        grids,
                        displacement_factors.as_mutable_span());
      Array<float3> base_positions(positions.size()), base_normals(positions.size());
      if (use_persistent_base) {
        gather_data_grids(
            subdiv_ccg, persistent_base_positions, grids, base_positions.as_mutable_span());
        gather_data_grids(
            subdiv_ccg, persistent_base_normals, grids, base_normals.as_mutable_span());
      }
      dense.reinitialize(positions.size());
      calc_layer(sd,
                 brush,
                 ss,
                 use_persistent_base,
                 use_persistent_base ? base_positions.as_span() : orig_data.positions,
                 use_persistent_base ? base_normals.as_span() : orig_data.normals,
                 positions,
                 tls.factors,
                 tls.masks,
                 displacement_factors,
                 dense);
    }

    const MutableSpan<float3> positions = gather_grids_positions_sparse(
        subdiv_ccg, grids, node_verts, tls.positions);
    tls.orig_positions.resize(node_verts.size());
    tls.orig_normals.resize(node_verts.size());
    for (const int64_t k : node_verts.index_range()) {
      tls.orig_positions[k] = orig_data.positions[node_verts[k]];
      tls.orig_normals[k] = orig_data.normals[node_verts[k]];
    }

    /* #calc_factors_common_grids_sparse, but the distances from the original positions. */
    tls.factors.resize(node_verts.size());
    const MutableSpan<float> factors = tls.factors;
    fill_factor_from_hide_and_mask_sparse(subdiv_ccg, grids, node_verts, factors);
    filter_region_clip_factors(ss, positions, factors);
    tls.distances.resize(node_verts.size());
    const MutableSpan<float> distances = tls.distances;
    calc_brush_distances(
        ss, tls.orig_positions.as_span(), eBrushFalloffShape(brush.falloff_shape), distances);
    filter_distances_with_radius(cache.radius, distances, factors);
    apply_hardness_to_distances(cache, distances);
    calc_brush_strength_factors(cache, brush, distances, factors);
    calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

    if (subdiv_ccg.masks.is_empty()) {
      tls.masks.clear();
    }
    else {
      gather_data_grids_sparse(
          subdiv_ccg, subdiv_ccg.masks.as_span(), grids, node_verts, tls.masks);
    }
    const MutableSpan<float> displacement_factors = gather_data_grids_sparse(
        subdiv_ccg,
        layer_displacement_factor.as_span(),
        grids,
        node_verts,
        tls.displacement_factors);
    if (use_persistent_base) {
      gather_data_grids_sparse(
          subdiv_ccg, persistent_base_positions, grids, node_verts, tls.persistent_positions);
      gather_data_grids_sparse(
          subdiv_ccg, persistent_base_normals, grids, node_verts, tls.persistent_normals);
    }
    tls.translations.resize(node_verts.size());
    calc_layer(sd,
               brush,
               ss,
               use_persistent_base,
               use_persistent_base ? tls.persistent_positions.as_span() :
                                     tls.orig_positions.as_span(),
               use_persistent_base ? tls.persistent_normals.as_span() :
                                     tls.orig_normals.as_span(),
               positions,
               factors,
               tls.masks,
               displacement_factors,
               tls.translations);
    scatter_data_grids_sparse(subdiv_ccg,
                              displacement_factors.as_span(),
                              grids,
                              node_verts,
                              layer_displacement_factor);
    if (!dense.is_empty()) {
      verify_sparse_translations("layer", dense, node_verts, tls.translations);
    }
    apply_translations_sparse(tls.translations, grids, node_verts, subdiv_ccg);
    return;
  }

  const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
  calc_dense_factors(positions);
  const MutableSpan<float> displacement_factors = gather_data_grids(
      subdiv_ccg, layer_displacement_factor.as_span(), grids, tls.displacement_factors);
  tls.translations.resize(positions.size());
  const MutableSpan<float3> translations = tls.translations;
  if (use_persistent_base) {
    calc_layer(sd,
               brush,
               ss,
               true,
               gather_data_grids(
                   subdiv_ccg, persistent_base_positions, grids, tls.persistent_positions),
               gather_data_grids(
                   subdiv_ccg, persistent_base_normals, grids, tls.persistent_normals),
               positions,
               tls.factors,
               tls.masks,
               displacement_factors,
               translations);
  }
  else {
    calc_layer(sd,
               brush,
               ss,
               false,
               orig_data.positions,
               orig_data.normals,
               positions,
               tls.factors,
               tls.masks,
               displacement_factors,
               translations);
  }
  scatter_data_grids(subdiv_ccg, displacement_factors.as_span(), grids, layer_displacement_factor);
  apply_translations(translations, grids, subdiv_ccg);
}

static void calc_bmesh(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       Object &object,
                       bke::pbvh::BMeshNode &node,
                       LocalData &tls,
                       MutableSpan<float> layer_displacement_factor)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;

  const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&node);

  Array<float3> orig_positions(verts.size());
  Array<float3> orig_normals(verts.size());
  orig_position_data_gather_bmesh(*ss.bm_log, verts, orig_positions, orig_normals);

  const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

  tls.factors.resize(verts.size());
  const MutableSpan<float> factors = tls.factors;
  fill_factor_from_hide_and_mask(*ss.bm, verts, factors);
  filter_region_clip_factors(ss, positions, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, verts, factors);
  }

  tls.distances.resize(verts.size());
  const MutableSpan<float> distances = tls.distances;
  calc_brush_distances(ss, orig_positions, eBrushFalloffShape(brush.falloff_shape), distances);
  filter_distances_with_radius(cache.radius, distances, factors);
  apply_hardness_to_distances(cache, distances);
  calc_brush_strength_factors(cache, brush, distances, factors);

  auto_mask::calc_vert_factors(depsgraph, object, cache.automasking.get(), node, verts, factors);

  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, factors);

  const MutableSpan<float> displacement_factors = gather_data_bmesh(
      layer_displacement_factor.as_span(), verts, tls.displacement_factors);

  offset_displacement_factors(displacement_factors, tls.factors, cache.bstrength);

  tls.masks.resize(verts.size());
  const MutableSpan<float> masks = tls.masks;
  mask::gather_mask_bmesh(*ss.bm, verts, masks);
  clamp_displacement_factors(displacement_factors, masks);

  scatter_data_bmesh(displacement_factors.as_span(), verts, layer_displacement_factor);

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;
  calc_translations(orig_positions,
                    orig_normals,
                    positions,
                    displacement_factors,
                    tls.factors,
                    brush.height,
                    translations);

  clip_and_lock_translations(sd, ss, positions, translations);
  apply_translations(translations, verts);
}

}  // namespace layer_cc

void do_layer_brush(const Depsgraph &depsgraph,
                    const Sculpt &sd,
                    Object &object,
                    const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
      Mesh &mesh = *id_cast<Mesh *>(object.data);
      const PositionDeformData position_data(depsgraph, object);
      const Span<float3> vert_normals = bke::pbvh::vert_normals_eval(depsgraph, object);

      const MeshAttributeData attribute_data(mesh);
      bke::MutableAttributeAccessor attributes = mesh.attributes_for_write();
      const VArraySpan persistent_position = *attributes.lookup<float3>(".sculpt_persistent_co",
                                                                        bke::AttrDomain::Point);
      const VArraySpan persistent_normal = *attributes.lookup<float3>(".sculpt_persistent_no",
                                                                      bke::AttrDomain::Point);

      bke::SpanAttributeWriter<float> persistent_disp_attr;
      bool use_persistent_base = false;
      MutableSpan<float> displacement;
      if (brush.flag & BRUSH_PERSISTENT) {
        if (!persistent_position.is_empty() && !persistent_normal.is_empty()) {
          persistent_disp_attr = attributes.lookup_or_add_for_write_span<float>(
              ".sculpt_persistent_disp", bke::AttrDomain::Point);
          if (persistent_disp_attr) {
            use_persistent_base = true;
            displacement = persistent_disp_attr.span;
          }
        }
      }

      if (displacement.is_empty()) {
        if (ss.cache->layer_displacement_factor.is_empty()) {
          ss.cache->layer_displacement_factor = Array<float>(vertex_count_get(object), 0.0f);
        }
        displacement = ss.cache->layer_displacement_factor;
      }

#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab. */
      if (gpu_sculpt::mesh_layer_brush(
              depsgraph,
              sd,
              object,
              brush,
              displacement,
              use_persistent_base ? Span<float3>(persistent_position) : Span<float3>(),
              use_persistent_base ? Span<float3>(persistent_normal) : Span<float3>(),
              node_mask))
      {
        persistent_disp_attr.finish();
        break;
      }
#endif
      MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      node_mask.foreach_index(
          [&](const int i) {
            calc_faces(depsgraph,
                       sd,
                       brush,
                       attribute_data,
                       vert_normals,
                       use_persistent_base,
                       persistent_position,
                       persistent_normal,
                       object,
                       nodes[i],
                       displacement,
                       position_data);
            bke::pbvh::update_node_bounds_mesh(position_data.eval, nodes[i]);
          },
          exec_mode::grain_size(1));
      persistent_disp_attr.finish();
      break;
    }
    case bke::pbvh::Type::Grids: {
      SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      MutableSpan<float3> positions = subdiv_ccg.positions;

      const std::optional<PersistentMultiresData> persistent_multires_data =
          ss.persistent_multires_data();

      Span<float3> persistent_position;
      Span<float3> persistent_normal;

      bool use_persistent_base = false;
      MutableSpan<float> displacement;
      if (brush.flag & BRUSH_PERSISTENT) {
        if (persistent_multires_data) {
          use_persistent_base = true;
          persistent_position = persistent_multires_data->positions;
          persistent_normal = persistent_multires_data->normals;
          displacement = persistent_multires_data->displacements;
        }
      }

      if (displacement.is_empty()) {
        if (ss.cache->layer_displacement_factor.is_empty()) {
          ss.cache->layer_displacement_factor = Array<float>(positions.size(), 0.0f);
        }
        displacement = ss.cache->layer_displacement_factor;
      }

#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (not with a persistent base yet). */
      if (!use_persistent_base &&
          gpu_sculpt::grids_layer_brush(sd, object, brush, displacement, node_mask))
      {
        break;
      }
#endif
      MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_grids(depsgraph,
                       sd,
                       brush,
                       object,
                       use_persistent_base,
                       persistent_position,
                       persistent_normal,
                       nodes[i],
                       tls,
                       displacement);
            bke::pbvh::update_node_bounds_grids(subdiv_ccg.grid_area, positions, nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::BMesh: {
      if (ss.cache->layer_displacement_factor.is_empty()) {
        ss.cache->layer_displacement_factor = Array<float>(vertex_count_get(object), 0.0f);
      }
      const MutableSpan<float> displacement = ss.cache->layer_displacement_factor;
      MutableSpan<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_bmesh(depsgraph, sd, brush, object, nodes[i], tls, displacement);
            bke::pbvh::update_node_bounds_bmesh(nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
  }
  pbvh.tag_positions_changed(node_mask);
  pbvh.flush_bounds_to_parents();
}

}  // namespace blender::ed::sculpt_paint::brushes

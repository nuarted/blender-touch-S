/* SPDX-FileCopyrightText: 2024 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 */

#include "editors/sculpt_paint/mesh/brushes/brushes.hh"

#include "DNA_brush_types.h"
#include "DNA_mesh_types.h"

#include "BKE_object_types.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_ccg.hh"

#include "BLI_enumerable_thread_specific.hh"
#include "BLI_math_geom_c.hh"

#include "PRF_profile.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"

#include "bmesh.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {
inline namespace clay_cc {
struct LocalData {
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<float3> translations;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts). */
  Vector<int> node_verts;
};

BLI_NOINLINE static void calc_closest_to_plane(const float4 &test_plane,
                                               const Span<float3> positions,
                                               const Span<int> verts,
                                               const MutableSpan<float3> translations)
{
  PRF_scope(ProfileCategory::Editor);
  /* Equivalent to #closest_to_plane_normalized_v3 */
  BLI_assert(verts.size() == translations.size());
  for (const int i : verts.index_range()) {
    const float side = plane_point_side_v3(test_plane, positions[verts[i]]);
    translations[i] = float3(test_plane) * -side;
  }
}

BLI_NOINLINE static void calc_closest_to_plane(const float4 &test_plane,
                                               const Span<float3> positions,
                                               const MutableSpan<float3> translations)
{
  PRF_scope(ProfileCategory::Editor);
  /* Equivalent to #closest_to_plane_normalized_v3 */
  BLI_assert(positions.size() == translations.size());
  for (const int i : positions.index_range()) {
    const float side = plane_point_side_v3(test_plane, positions[i]);
    translations[i] = float3(test_plane) * -side;
  }
}

static void calc_faces(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       const float4 &test_plane,
                       const float strength,
                       const MeshAttributeData &attribute_data,
                       const Span<float3> vert_normals,
                       const bke::pbvh::MeshNode &node,
                       Object &object,
                       const PositionDeformData &position_data)
{
  SculptSession &ss = *object.runtime->sculpt_session;

  const Span<int> verts = node.verts();

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> factors(verts.size());
  Array<float, bke::pbvh::MESH_LEAF_LIMIT> distances(verts.size());
  calc_factors_common_mesh_indexed(depsgraph,
                                   brush,
                                   object,
                                   attribute_data,
                                   position_data.eval,
                                   vert_normals,
                                   node,
                                   factors,
                                   distances);

  Array<float3, bke::pbvh::MESH_LEAF_LIMIT> translations(verts.size());

  calc_closest_to_plane(test_plane, position_data.eval, verts, translations);
  scale_translations(translations, strength);
  scale_translations(translations, factors);

  clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
  position_data.deform(translations, verts);
}

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float4 &test_plane,
                       const float strength,
                       bke::pbvh::GridsNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const Span<int> grids = node.grids();
  auto calc_translations = [&](const Span<float3> positions,
                               const Span<float> factors,
                               const MutableSpan<float3> translations) {
    calc_closest_to_plane(test_plane, positions, translations);
    scale_translations(translations, strength);
    scale_translations(translations, factors);
    clip_and_lock_translations(sd, ss, positions, translations);
  };

  /* Only the vertices the dab can reach, when nothing needs the whole node. */
  if (sparse_grid_verts(ss, brush, node, tls.node_verts)) {
    const Span<int> node_verts = tls.node_verts;
    Array<float3> dense;
    if (bke::pbvh::sculpt_debug_verify()) {
      /* The full computation, not applied, to check the sparse one against. */
      const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);
      calc_factors_common_grids(
          depsgraph, brush, object, positions, node, tls.factors, tls.distances);
      dense.reinitialize(positions.size());
      calc_translations(positions, tls.factors, dense);
    }
    const MutableSpan positions = gather_grids_positions_sparse(
        subdiv_ccg, grids, node_verts, tls.positions);
    calc_factors_common_grids_sparse(
        brush, object, positions, grids, node_verts, tls.factors, tls.distances);
    tls.translations.resize(positions.size());
    calc_translations(positions, tls.factors, tls.translations);
    if (!dense.is_empty()) {
      verify_sparse_translations("clay", dense, node_verts, tls.translations);
    }
    apply_translations_sparse(tls.translations, grids, node_verts, subdiv_ccg);
    return;
  }

  const MutableSpan positions = gather_grids_positions(subdiv_ccg, grids, tls.positions);

  calc_factors_common_grids(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  tls.translations.resize(positions.size());
  calc_translations(positions, tls.factors, tls.translations);
  apply_translations(tls.translations, grids, subdiv_ccg);
}

static void calc_bmesh(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float4 &test_plane,
                       const float strength,
                       bke::pbvh::BMeshNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;

  const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&node);
  const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

  calc_factors_common_bmesh(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;

  calc_closest_to_plane(test_plane, positions, translations);
  scale_translations(translations, strength);
  scale_translations(translations, tls.factors);

  clip_and_lock_translations(sd, ss, positions, translations);
  apply_translations(translations, verts);
}

}  // namespace clay_cc

void do_clay_brush(const Depsgraph &depsgraph,
                   const Sculpt &sd,
                   Object &object,
                   const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: a dense mesh's dab in one GPU submission: the area sample, the test plane and the
   * brush (#gpu_sculpt::mesh_plane_fused_dab). The brush's nodes don't depend on the plane. */
  if (pbvh.type() == bke::pbvh::Type::Mesh) {
    /* As below. */
    float fused_displace = fabsf(fabsf(ss.cache->initial_radius) * brush_plane_offset_get(brush, ss));
    if (ss.cache->bstrength < 0.0f) {
      fused_displace = -fused_displace;
    }
    gpu_sculpt::MeshFusedResult result;
    if (gpu_sculpt::mesh_plane_fused_dab(depsgraph,
                                         sd,
                                         object,
                                         brush,
                                         gpu_sculpt::MeshFusedKind::Clay,
                                         node_mask,
                                         node_mask,
                                         fused_displace,
                                         fabsf(ss.cache->bstrength),
                                         0.0f,
                                         0.0f,
                                         result))
    {
      /* As #calc_brush_plane leaves them. */
      ss.cache->sculpt_normal = result.area_no;
      ss.cache->last_center = result.area_co;
      pbvh.tag_positions_changed(node_mask);
      pbvh.flush_bounds_to_parents();
      return;
    }
  }
#endif

  float3 area_no;
  float3 area_co;
  calc_brush_plane(depsgraph, brush, object, node_mask, area_no, area_co);

  const float initial_radius = fabsf(ss.cache->initial_radius);
  const float offset = brush_plane_offset_get(brush, ss);

  /* This implementation skips a factor calculation as it currently has
   * no user-facing impact (i.e. is effectively a constant)
   * See: #123518 */
  float displace = fabsf(initial_radius * offset);

  const bool flip = ss.cache->bstrength < 0.0f;
  if (flip) {
    displace = -displace;
  }

  const float3 modified_area_co = ss.cache->location_symm + (area_no * ss.cache->scale * displace);

  float4 test_plane;
  plane_from_point_normal_v3(test_plane, modified_area_co, area_no);
  BLI_ASSERT_UNIT_V3(test_plane);

  const float bstrength = fabsf(ss.cache->bstrength);
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab. */
      if (gpu_sculpt::mesh_clay_brush(
              depsgraph, sd, object, brush, test_plane, bstrength, node_mask))
      {
        break;
      }
#endif
      const Mesh &mesh = *id_cast<Mesh *>(object.data);
      const MeshAttributeData attribute_data(mesh);
      const PositionDeformData position_data(depsgraph, object);
      const Span<float3> vert_normals = bke::pbvh::vert_normals_eval(depsgraph, object);
      MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      node_mask.foreach_index(
          [&](const int i) {
            calc_faces(depsgraph,
                       sd,
                       brush,
                       test_plane,
                       bstrength,
                       attribute_data,
                       vert_normals,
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
      /* SHARiT: on the GPU when it can take the dab. */
      if (gpu_sculpt::grids_clay_brush(sd, object, brush, test_plane, bstrength, node_mask)) {
        break;
      }
#endif
      SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      MutableSpan<float3> positions = subdiv_ccg.positions;
      MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_grids(depsgraph, sd, object, brush, test_plane, bstrength, nodes[i], tls);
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
            calc_bmesh(depsgraph, sd, object, brush, test_plane, bstrength, nodes[i], tls);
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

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
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"

#include "bmesh.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

namespace blender::ed::sculpt_paint::brushes {

inline namespace thumb_cc {

struct LocalData {
  Vector<float> factors;
  Vector<float> distances;
  Vector<float3> translations;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts_orig), and their original
   * positions and normals. */
  Vector<int> node_verts;
  Vector<float3> orig_positions;
  Vector<float3> orig_normals;
};

static void calc_faces(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       const float3 &offset,
                       const MeshAttributeData &attribute_data,
                       const bke::pbvh::MeshNode &node,
                       Object &object,
                       const PositionDeformData &position_data)
{
  SculptSession &ss = *object.runtime->sculpt_session;

  const OrigPositionData orig_data = orig_position_data_get_mesh(object, node);
  const Span<int> verts = node.verts();

  Array<float, bke::pbvh::MESH_LEAF_LIMIT> factors(verts.size());
  Array<float, bke::pbvh::MESH_LEAF_LIMIT> distances(verts.size());
  calc_factors_common_from_orig_data_mesh(depsgraph,
                                          brush,
                                          object,
                                          attribute_data,
                                          orig_data.positions,
                                          orig_data.normals,
                                          node,
                                          factors,
                                          distances);

  Array<float3, bke::pbvh::MESH_LEAF_LIMIT> translations(verts.size());
  translations_from_offset_and_factors(offset, factors, translations);

  clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
  position_data.deform(translations, verts);
}

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       bke::pbvh::GridsNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const OrigPositionData orig_data = orig_position_data_get_grids(object, node);
  const Span<int> grids = node.grids();

  /* Only the vertices the dab can reach (measured at their original positions), when nothing
   * needs the whole node: those out of reach get nothing. */
  const bool sparse = sparse_grid_verts_orig(ss, brush, node, orig_data.positions, tls.node_verts);
  Span<float3> orig_positions = orig_data.positions;
  Span<float3> orig_normals = orig_data.normals;
  if (sparse) {
    const Span<int> node_verts = tls.node_verts;
    tls.orig_positions.resize(node_verts.size());
    tls.orig_normals.resize(node_verts.size());
    for (const int64_t k : node_verts.index_range()) {
      tls.orig_positions[k] = orig_data.positions[node_verts[k]];
      tls.orig_normals[k] = orig_data.normals[node_verts[k]];
    }
    orig_positions = tls.orig_positions;
    orig_normals = tls.orig_normals;
    calc_factors_common_grids_sparse(
        brush, object, orig_positions, grids, node_verts, tls.factors, tls.distances);
  }
  else {
    calc_factors_common_from_orig_data_grids(depsgraph,
                                             brush,
                                             object,
                                             orig_data.positions,
                                             orig_data.normals,
                                             node,
                                             tls.factors,
                                             tls.distances);
  }

  tls.translations.resize(orig_positions.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_offset_and_factors(offset, tls.factors, translations);

  clip_and_lock_translations(sd, ss, orig_positions, translations);
  if (sparse) {
    apply_translations_sparse(translations, grids, tls.node_verts, subdiv_ccg);
  }
  else {
    apply_translations(translations, grids, subdiv_ccg);
  }
}

static void calc_bmesh(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       bke::pbvh::BMeshNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;

  const Set<BMVert *, 0> &verts = BKE_pbvh_bmesh_node_unique_verts(&node);

  Array<float3> orig_positions(verts.size());
  Array<float3> orig_normals(verts.size());
  orig_position_data_gather_bmesh(*ss.bm_log, verts, orig_positions, orig_normals);

  calc_factors_common_from_orig_data_bmesh(
      depsgraph, brush, object, orig_positions, orig_normals, node, tls.factors, tls.distances);

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_offset_and_factors(offset, tls.factors, translations);

  clip_and_lock_translations(sd, ss, orig_positions, translations);
  apply_translations(translations, verts);
}

}  // namespace thumb_cc

void do_thumb_brush(const Depsgraph &depsgraph,
                    const Sculpt &sd,
                    Object &object,
                    const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  const SculptSession &ss = *object.runtime->sculpt_session;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

  const float3 &grab_delta = ss.cache->grab_delta_symm;
  const float3 &normal = ss.cache->sculpt_normal_symm;
  const float3 offset = math::cross(math::cross(normal, grab_delta), normal) * ss.cache->bstrength;

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab (Draw Sharp's pass: the same math). */
      if (gpu_sculpt::mesh_thumb_brush(depsgraph, sd, object, brush, offset, node_mask)) {
        break;
      }
#endif
      const Mesh &mesh = *id_cast<Mesh *>(object.data);
      const MeshAttributeData attribute_data(mesh);
      const PositionDeformData position_data(depsgraph, object);
      MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      node_mask.foreach_index(
          [&](const int i) {
            calc_faces(
                depsgraph, sd, brush, offset, attribute_data, nodes[i], object, position_data);
            bke::pbvh::update_node_bounds_mesh(position_data.eval, nodes[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::Grids: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab. */
      if (gpu_sculpt::grids_draw_sharp_brush(sd, object, brush, offset, node_mask)) {
        break;
      }
#endif
      SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      MutableSpan<float3> positions = subdiv_ccg.positions;
      MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      node_mask.foreach_index(
          [&](const int i) {
            LocalData &tls = all_tls.local();
            calc_grids(depsgraph, sd, object, brush, offset, nodes[i], tls);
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
            calc_bmesh(depsgraph, sd, object, brush, offset, nodes[i], tls);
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

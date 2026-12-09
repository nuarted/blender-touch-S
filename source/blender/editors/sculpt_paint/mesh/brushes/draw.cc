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

#include "BLI_enumerable_thread_specific.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#ifdef WITH_APPLE_CROSSPLATFORM
#  include "editors/sculpt_paint/mesh/sculpt_gpu.hh"
#  include "editors/sculpt_paint/mesh/sculpt_gpu_mesh.hh"
#endif

#include "bmesh.hh"

namespace blender::ed::sculpt_paint::brushes {

inline namespace draw_cc {

struct LocalData {
  Vector<float3> positions;
  Vector<float> factors;
  Vector<float> distances;
  Vector<float3> translations;
  /** Grids: the node's vertices a dab can reach (#sparse_grid_verts). */
  Vector<int> node_verts;
};

static void calc_faces(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       const Brush &brush,
                       const float3 &offset,
                       const MeshAttributeData &attribute_data,
                       const Span<float3> vert_normals,
                       const bke::pbvh::MeshNode &node,
                       Object &object,
                       const PositionDeformData &position_data)
{
  const SculptSession &ss = *object.runtime->sculpt_session;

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
  translations_from_offset_and_factors(offset, factors, translations);

  clip_and_lock_translations(sd, ss, position_data.eval, verts, translations);
  position_data.deform(translations, verts);
}

static void calc_grids(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       const bke::pbvh::GridsNode &node,
                       LocalData &tls)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  const Span<int> grids = node.grids();
  /* Only the vertices the dab can reach (#sparse_grid_verts), when nothing needs the whole
   * node: those out of reach get nothing. */
  const bool sparse = sparse_grid_verts(ss, brush, node, tls.node_verts);
  const MutableSpan<float3> positions = sparse ? gather_grids_positions_sparse(
                                                    subdiv_ccg, grids, tls.node_verts, tls.positions) :
                                                gather_grids_positions(subdiv_ccg, grids, tls.positions);

  if (sparse) {
    calc_factors_common_grids_sparse(
        brush, object, positions, grids, tls.node_verts, tls.factors, tls.distances);
  }
  else {
    calc_factors_common_grids(
        depsgraph, brush, object, positions, node, tls.factors, tls.distances);
  }

  tls.translations.resize(positions.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_offset_and_factors(offset, tls.factors, translations);

  clip_and_lock_translations(sd, ss, positions, translations);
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
  const MutableSpan positions = gather_bmesh_positions(verts, tls.positions);

  calc_factors_common_bmesh(depsgraph, brush, object, positions, node, tls.factors, tls.distances);

  tls.translations.resize(verts.size());
  const MutableSpan<float3> translations = tls.translations;
  translations_from_offset_and_factors(offset, tls.factors, translations);

  clip_and_lock_translations(sd, ss, positions, translations);
  apply_translations(translations, verts);
}

}  // namespace draw_cc

static void offset_positions(const Depsgraph &depsgraph,
                             const Sculpt &sd,
                             Object &object,
                             const float3 &offset,
                             const IndexMask &node_mask)
{
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

  threading::EnumerableThreadSpecific<LocalData> all_tls;
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: on the GPU when it can take the dab. */
      if (gpu_sculpt::mesh_offset_brush(depsgraph, sd, object, brush, offset, node_mask)) {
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
                       offset,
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
      if (gpu_sculpt::grids_offset_brush(depsgraph, sd, object, brush, offset, node_mask)) {
        if (gpu_sculpt::grids_queue_pending()) {
          /* Queued: the moved nodes are tagged when the queue drains. */
          return;
        }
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

void do_draw_brush(const Depsgraph &depsgraph,
                   const Sculpt &sd,
                   Object &object,
                   const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  const SculptSession &ss = *object.runtime->sculpt_session;
  const Brush &brush = *BKE_paint_brush_for_read(&sd.paint);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: the area sample left to the GPU (`update_sculpt_normal`): sample, normal, offset and
   * brush in one submission; if the GPU can't, the normal first, on the CPU. */
  if (gpu_sculpt::grids_sculpt_normal_deferred(object)) {
    if (gpu_sculpt::grids_draw_deferred(object, brush)) {
      if (!gpu_sculpt::grids_queue_pending()) {
        bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
        pbvh.tag_positions_changed(node_mask);
        pbvh.flush_bounds_to_parents();
      }
      return;
    }
    calc_deferred_sculpt_normal(depsgraph, sd, object, node_mask);
  }
#endif

  const float3 effective_normal = tilt_effective_normal_get(ss, brush);

  const float3 offset = effective_normal * ss.cache->radius * ss.cache->scale *
                        ss.cache->bstrength;

  offset_positions(depsgraph, sd, object, offset, node_mask);
}

void do_nudge_brush(const Depsgraph &depsgraph,
                    const Sculpt &sd,
                    Object &object,
                    const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  const SculptSession &ss = *object.runtime->sculpt_session;

  const float3 offset = math::cross(
      math::cross(ss.cache->sculpt_normal_symm, ss.cache->grab_delta_symm),
      ss.cache->sculpt_normal_symm);

  offset_positions(depsgraph, sd, object, offset * ss.cache->bstrength, node_mask);
}

void do_gravity_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Editor);
  const SculptSession &ss = *object.runtime->sculpt_session;

  const float3 offset = ss.cache->gravity_direction_symm * -ss.cache->radius_squared *
                        ss.cache->scale * sd.gravity_factor;

  offset_positions(depsgraph, sd, object, offset, node_mask);
}

}  // namespace blender::ed::sculpt_paint::brushes

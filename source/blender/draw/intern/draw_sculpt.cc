/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "draw_sculpt.hh"
#include "sharit_view_motion.hh"

#include "DNA_material_types.h"
#include "DNA_mesh_types.h"
#include "DNA_view3d_types.h"
#include "DNA_scene_types.h"
#include "draw_attributes.hh"
#include "draw_context_private.hh"
#include "draw_view.hh"

#include "BKE_attribute.hh"
#include "BKE_attribute_legacy_convert.hh"
#include "BKE_customdata.hh"
#include "BKE_material.hh"
#include "BKE_object.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_subdiv_ccg.hh"

#include "BLI_math_matrix.hh"

#include "bmesh_class.hh"

#include "DRW_pbvh.hh"
#include "DRW_render.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
/* Development switches (`mtl_ios_shader_stats.mm`). */
#include "BLI_sharit_dev_switch.hh"
#endif

namespace blender::draw {

#ifdef WITH_APPLE_CROSSPLATFORM
/**
 * iPad: how long a quad edge of each visible multires node is on screen, in pixels, for
 * #pbvh::DrawCache::ensure_tris_batches_lod. Measured at the middle of a few of the node's grids
 * (in 3D, so slanted surfaces count at full length) and projected at the node's center.
 */
static Array<float> grids_node_quad_pixels(const Object &ob,
                                           const bke::pbvh::Tree &pbvh,
                                           const RegionView3D &rv3d,
                                           const IndexMask &visible_nodes)
{
  const SubdivCCG &subdiv_ccg = *ob.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<float3> positions = subdiv_ccg.positions;
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const float4x4 &object_to_world = ob.object_to_world();
  const int mid = key.grid_size / 2;
  Array<float> pixels(nodes.size(), FLT_MAX);
  visible_nodes.foreach_index(
      [&](const int i) {
        const Span<int> grids = nodes[i].grids();
        if (grids.is_empty()) {
          return;
        }
        float edge = 0.0f;
        int samples = 0;
        const int step = std::max<int>(1, int(grids.size()) / 4);
        for (int g = 0; g < grids.size(); g += step) {
          const int vert = grids[g] * key.grid_area + mid * key.grid_size + mid;
          const float3 &co = positions[vert];
          edge += math::length(
              math::transform_direction(object_to_world, positions[vert + 1] - co));
          edge += math::length(
              math::transform_direction(object_to_world, positions[vert + key.grid_size] - co));
          samples += 2;
        }
        const Bounds<float3> &bounds = nodes[i].bounds();
        const float3 center = math::transform_point(object_to_world,
                                                    (bounds.min + bounds.max) * 0.5f);
        /* World units per pixel at `center` (#ED_view3d_pixel_size_no_ui_scale). */
        const float zfac = rv3d.persmat[0][3] * center.x + rv3d.persmat[1][3] * center.y +
                           rv3d.persmat[2][3] * center.z + rv3d.persmat[3][3];
        const float world_per_pixel = zfac * rv3d.pixsize;
        if (world_per_pixel > 0.0f) {
          pixels[i] = edge / float(samples) / world_per_pixel;
        }
      },
      exec_mode::grain_size(64));
  return pixels;
}
#endif

#ifdef WITH_APPLE_CROSSPLATFORM
/**
 * SHARiT (F4): object-space units per pixel at each visible dense node's center (indexed by
 * node, 0 elsewhere), for the coarse level while the view moves
 * (#pbvh::DrawCache::ensure_merged_tris_batches).
 */
static Array<float> mesh_node_units_per_pixel(const Object &ob,
                                              const bke::pbvh::Tree &pbvh,
                                              const RegionView3D &rv3d,
                                              const IndexMask &visible_nodes)
{
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const float4x4 &object_to_world = ob.object_to_world();
  const float scale = math::reduce_max(math::to_scale(object_to_world));
  Array<float> units(nodes.size(), 0.0f);
  if (scale <= 0.0f) {
    return units;
  }
  visible_nodes.foreach_index(
      [&](const int i) {
        const Bounds<float3> &bounds = nodes[i].bounds();
        const float3 center = math::transform_point(object_to_world,
                                                    (bounds.min + bounds.max) * 0.5f);
        /* World units per pixel at `center` (#ED_view3d_pixel_size_no_ui_scale). */
        const float zfac = rv3d.persmat[0][3] * center.x + rv3d.persmat[1][3] * center.y +
                           rv3d.persmat[2][3] * center.z + rv3d.persmat[3][3];
        const float world_per_pixel = zfac * rv3d.pixsize;
        if (world_per_pixel > 0.0f) {
          units[i] = world_per_pixel / scale;
        }
      },
      exec_mode::grain_size(64));
  return units;
}

/**
 * Back-face culling of dense mesh nodes, where it can't change a pixel: opaque solid shading
 * without X-ray or clipping region, positive scale, and the whole object beyond the near plane
 * (so the eye is outside it). The cache adds the mesh conditions (closed, outward).
 */
static std::optional<pbvh::DrawCache::BackfaceCull> backface_cull_get(const Object &ob,
                                                                      const bke::pbvh::Tree &pbvh,
                                                                      const DRWContext *drwctx)
{
  const View3D *v3d = drwctx->v3d;
  const RegionView3D *rv3d = drwctx->rv3d;
  if (v3d == nullptr || rv3d == nullptr || v3d->shading.type != OB_SOLID ||
      (v3d->shading.flag & V3D_SHADING_XRAY) || (rv3d->rflag & RV3D_CLIPPING) ||
      SHARIT_DEV_SWITCH("backface_cull_off_"))
  {
    return std::nullopt;
  }
  const float4x4 &object_to_world = ob.object_to_world();
  if (math::determinant(object_to_world) <= 0.0f || ob.color[3] < 1.0f) {
    return std::nullopt;
  }
  /* Transparent materials show back faces. */
  Object *ob_mut = const_cast<Object *>(&ob);
  for (int i = 1; i <= BKE_object_material_count_eval(&ob); i++) {
    const Material *ma = BKE_object_material_get_eval(ob_mut, short(i));
    if (ma && ma->a < 1.0f) {
      return std::nullopt;
    }
  }
  const View &view = View::default_get();
  const float4x4 &viewmat = view.viewmat();
  const float4x4 &winmat = view.winmat();
  const bool persp = view.is_persp();
  const float near = persp ? winmat[3][2] / (winmat[2][2] - 1.0f) :
                             (winmat[3][2] + 1.0f) / winmat[2][2];
  /* The whole object beyond the near plane (with a margin of 1% of its size). */
  const Bounds<float3> bounds = bke::pbvh::bounds_get(pbvh);
  const float4x4 object_to_view = viewmat * object_to_world;
  float3 corners[8];
  for (int i = 0; i < 8; i++) {
    corners[i] = float3(i & 1 ? bounds.max.x : bounds.min.x,
                        i & 2 ? bounds.max.y : bounds.min.y,
                        i & 4 ? bounds.max.z : bounds.min.z);
  }
  const float size = math::distance(math::transform_point(object_to_world, bounds.min),
                                    math::transform_point(object_to_world, bounds.max));
  for (const float3 &corner : corners) {
    const float depth = -math::transform_point(object_to_view, corner).z;
    if (!(depth > near + 0.01f * size + 1e-4f)) {
      return std::nullopt;
    }
  }
  const float4x4 world_to_object = math::invert(object_to_world);
  pbvh::DrawCache::BackfaceCull cull;
  cull.ortho = !persp;
  cull.painting = (rv3d->rflag & RV3D_PAINTING) != 0;
  if (persp) {
    cull.eye_or_dir = math::transform_point(world_to_object, view.viewinv().location());
  }
  else {
    cull.eye_or_dir = math::normalize(
        math::transform_direction(world_to_object, -view.viewinv().z_axis()));
  }
  return cull;
}
#endif

/** SHARiT (F3): see #sharit_sculpt_cull_planes_set. */
static const std::array<float4, 6> *g_sharit_cull_planes = nullptr;

void sharit_sculpt_cull_planes_set(const std::array<float4, 6> *planes)
{
  g_sharit_cull_planes = planes;
}

/** SHARiT (F6): see #sharit_sculpt_lod_block_set. */
static bool g_sharit_lod_block = false;

void sharit_sculpt_lod_block_set(const bool block)
{
  g_sharit_lod_block = block;
}

/** SHARiT (F6): see #sharit_sculpt_wire_edges_set. */
static bool g_sharit_wire_edges = false;

void sharit_sculpt_wire_edges_set(const bool wanted)
{
  g_sharit_wire_edges = wanted;
}

bool sharit_sculpt_wire_edges_wanted()
{
  return g_sharit_wire_edges;
}

float3 SculptBatch::debug_color()
{
  static float3 colors[9] = {
      {1.0f, 0.2f, 0.2f},
      {0.2f, 1.0f, 0.2f},
      {0.2f, 0.2f, 1.0f},
      {1.0f, 1.0f, 0.2f},
      {0.2f, 1.0f, 1.0f},
      {1.0f, 0.2f, 1.0f},
      {1.0f, 0.7f, 0.2f},
      {0.2f, 1.0f, 0.7f},
      {0.7f, 0.2f, 1.0f},
  };

  return colors[debug_index % 9];
}

static Vector<SculptBatch> sculpt_batches_get_ex(const Object *ob,
                                                 const bool use_wire,
                                                 const Span<pbvh::AttributeRequest> attrs,
                                                 const bool flat_from_derivatives = true)
{
  /* pbvh::Tree should always exist for non-empty meshes, created by depsgraph eval. */
  bke::pbvh::Tree *pbvh = ob->runtime->sculpt_session ?
                              const_cast<bke::pbvh::Tree *>(bke::object::pbvh_get(*ob)) :
                              nullptr;
  if (!pbvh) {
    return {};
  }

  /* TODO(Miguel Pozo): Don't use global context. */
  const DRWContext *drwctx = DRW_context_get();
  RegionView3D *rv3d = drwctx->rv3d;
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Also the benchmarks' forced navigation (`DRWContext::is_navigating`), but not painting. */
  const bool navigating = rv3d && ((rv3d->rflag & RV3D_NAVIGATING) ||
                                   SHARIT_DEV_SWITCH("force_navigating_") ||
                                   sharit_view_motion_moved(rv3d));
#else
  const bool navigating = rv3d && (rv3d->rflag & RV3D_NAVIGATING);
#endif

  Paint *paint = nullptr;
  if (drwctx->evil_C != nullptr) {
    paint = BKE_paint_get_active_from_context(drwctx->evil_C);
  }

  /* TODO: take into account partial redraw for clipping planes. */
  /* Frustum planes to show only visible pbvh::Tree nodes. */
  std::array<float4, 6> draw_frustum_planes = View::default_get().frustum_planes_get();
  /* SHARiT (F3): a partial frame's rectangle instead (#sharit_sculpt_cull_planes_set). */
  if (g_sharit_cull_planes != nullptr) {
    draw_frustum_planes = *g_sharit_cull_planes;
  }
  /* Transform clipping planes to object space. Transforming a plane with a
   * 4x4 matrix is done by multiplying with the transpose inverse.
   * The inverse cancels out here since we transform by inverse(obmat). */
  float4x4 tmat = math::transpose(ob->object_to_world());
  for (int i : IndexRange(draw_frustum_planes.size())) {
    draw_frustum_planes[i] = tmat * draw_frustum_planes[i];
  }

  /* Fast mode to show low poly multires while navigating. */
  bool fast_mode = false;
  if (paint && (paint->flags & PAINT_FAST_NAVIGATE)) {
    fast_mode = navigating;
  }
#ifdef WITH_APPLE_CROSSPLATFORM
  /* iPad: high multires levels draw one level coarser while the view moves (always; see
   * #create_tri_index_grids), since their quads are smaller than a pixel there anyway. */
  if (navigating && pbvh->type() == bke::pbvh::Type::Grids) {
    const SubdivCCG *subdiv_ccg = ob->runtime->sculpt_session->subdiv_ccg;
    if (subdiv_ccg && subdiv_ccg->level >= 8) {
      fast_mode = true;
    }
  }
#endif

  /* Update draw buffers only for visible nodes while painting.
   * But do update them otherwise so navigating stays smooth. */
  bool update_only_visible = rv3d && !(rv3d->rflag & RV3D_PAINTING);
  if (paint && (paint->flags & PAINT_SCULPT_DELAY_UPDATES)) {
    update_only_visible = true;
  }

  bke::pbvh::update_normals_from_eval(*const_cast<Object *>(ob), *pbvh);

  pbvh::DrawCache &draw_data = pbvh::ensure_draw_data(pbvh->draw_data);

  IndexMaskMemory memory;
  const IndexMask visible_nodes = bke::pbvh::search_nodes(
      *pbvh, memory, [&](const bke::pbvh::Node &node) {
        return !BKE_pbvh_node_fully_hidden_get(node) &&
               bke::pbvh::node_frustum_contain_aabb(node, draw_frustum_planes);
      });

  const IndexMask nodes_to_update = update_only_visible ? visible_nodes :
                                                          bke::pbvh::all_leaf_nodes(*pbvh, memory);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* iPad, dense meshes drawn directly: runs of visible nodes as single draws. */
  if (!use_wire && pbvh->type() == bke::pbvh::Type::Mesh) {
    const std::optional<pbvh::DrawCache::BackfaceCull> cull =
        flat_from_derivatives ? backface_cull_get(*ob, *pbvh, drwctx) : std::nullopt;
    /* SHARiT (F4): while the view moves, the size of a pixel at each visible node. */
    const Array<float> units_per_pixel = (navigating && rv3d && flat_from_derivatives &&
                                          !g_sharit_lod_block) ?
                                             mesh_node_units_per_pixel(*ob, *pbvh, *rv3d,
                                                                       visible_nodes) :
                                             Array<float>();
    if (std::optional<Vector<pbvh::DrawCache::MergedBatch>> merged =
            draw_data.ensure_merged_tris_batches(*ob,
                                                 {attrs, fast_mode, flat_from_derivatives},
                                                 visible_nodes,
                                                 cull,
                                                 units_per_pixel))
    {
      const int max_material = std::max(0, BKE_object_material_count_eval(ob) - 1);
      Vector<SculptBatch> result_batches(merged->size());
      for (const int i : merged->index_range()) {
        const pbvh::DrawCache::MergedBatch &m = (*merged)[i];
        result_batches[i] = {};
        result_batches[i].batch = m.batch;
        result_batches[i].material_slot = std::clamp(m.material_index, 0, max_material);
        result_batches[i].debug_index = m.first_node;
        result_batches[i].face_set_tri_colors = m.face_set_tri_colors;
        result_batches[i].first_tri = m.first_tri;
        result_batches[i].wire_edge_tris = m.wire_edge_tris;
        result_batches[i].flat_normals = m.flat_normals;
        result_batches[i].face_colors = m.face_colors;
        result_batches[i].face_normals = m.face_normals;
        result_batches[i].first_normal_tri = m.first_normal_tri;
        result_batches[i].pull_corner_verts = m.pull_corner_verts;
        result_batches[i].pull_positions = m.pull_positions;
        result_batches[i].pull_normals = m.pull_normals;
      }
      return result_batches;
    }
  }
#endif

  Span<gpu::Batch *> batches;
  Vector<gpu::Batch *> lod_batches;
  if (use_wire) {
    batches = draw_data.ensure_lines_batches(*ob, {{}, fast_mode}, nodes_to_update);
  }
  else {
#ifdef WITH_APPLE_CROSSPLATFORM
    /* iPad: where a high multires level's quads are far below a pixel on screen, draw that node
     * one level coarser, also while sculpting (`lod_off_` switch to compare). */
    const SubdivCCG *subdiv_ccg = ob->runtime->sculpt_session->subdiv_ccg;
    if (!fast_mode && rv3d && rv3d->pixsize > 0.0f && pbvh->type() == bke::pbvh::Type::Grids &&
        subdiv_ccg && subdiv_ccg->level >= 7 && !SHARIT_DEV_SWITCH("lod_off_"))
    {
      const Array<float> quad_pixels = grids_node_quad_pixels(*ob, *pbvh, *rv3d, visible_nodes);
      lod_batches = draw_data.ensure_tris_batches_lod(
          *ob, {attrs, false, flat_from_derivatives}, nodes_to_update, visible_nodes, quad_pixels);
      batches = lod_batches;
    }
    else
#endif
    {
      batches = draw_data.ensure_tris_batches(
          *ob, {attrs, fast_mode, flat_from_derivatives}, nodes_to_update);
    }
  }

#ifdef WITH_APPLE_CROSSPLATFORM
  /* iPad, multires: grids whose triangles all face away from the eye left out. */
  if (!use_wire && pbvh->type() == bke::pbvh::Type::Grids && flat_from_derivatives) {
    if (const std::optional<pbvh::DrawCache::BackfaceCull> cull = backface_cull_get(
            *ob, *pbvh, drwctx))
    {
      if (std::optional<Vector<pbvh::DrawCache::MergedBatch>> culled = draw_data.cull_grids(
              *ob, batches, visible_nodes, *cull))
      {
        const int max_material = std::max(0, BKE_object_material_count_eval(ob) - 1);
        Vector<SculptBatch> result_batches(culled->size());
        for (const int i : culled->index_range()) {
          const pbvh::DrawCache::MergedBatch &m = (*culled)[i];
          result_batches[i] = {};
          result_batches[i].batch = m.batch;
          result_batches[i].material_slot = std::clamp(m.material_index, 0, max_material);
          result_batches[i].debug_index = m.first_node;
        }
        return result_batches;
      }
    }
  }
#endif

  const Span<int> material_indices = draw_data.ensure_material_indices(*ob);

  const int max_material = std::max(0, BKE_object_material_count_eval(ob) - 1);
  Vector<SculptBatch> result_batches(visible_nodes.size());
  visible_nodes.foreach_index([&](const int i, const int pos) {
    result_batches[pos] = {};
    result_batches[pos].batch = batches[i];
    result_batches[pos].material_slot = material_indices.is_empty() ?
                                            0 :
                                            std::clamp(material_indices[i], 0, max_material);
    result_batches[pos].debug_index = pos;
  });

  return result_batches;
}

Vector<SculptBatch> sculpt_batches_get(const Object *ob, SculptBatchFeature features)
{
  Vector<pbvh::AttributeRequest, 16> attrs;

  attrs.append(pbvh::CustomRequest::Position);
  attrs.append(pbvh::CustomRequest::Normal);
  if (features & SCULPT_BATCH_MASK) {
    attrs.append(pbvh::CustomRequest::Mask);
  }
  if (features & SCULPT_BATCH_FACE_SET) {
    attrs.append(pbvh::CustomRequest::FaceSet);
  }

  const Mesh *mesh = BKE_object_get_original_mesh(ob);
  if (features & SCULPT_BATCH_VERTEX_COLOR) {
    if (const char *name = mesh->active_color_attribute) {
      attrs.append(pbvh::GenericRequest(name));
    }
  }

  if (features & SCULPT_BATCH_UV) {
    const StringRef uv_name = mesh->active_uv_map_name();
    if (!uv_name.is_empty()) {
      attrs.append(pbvh::GenericRequest(uv_name));
    }
  }

  return sculpt_batches_get_ex(ob, features & SCULPT_BATCH_WIREFRAME, attrs);
}

Vector<SculptBatch> sculpt_batches_per_material_get(const Object *ob,
                                                    Span<const GPUMaterial *> materials)
{
  BLI_assert(ob->type == OB_MESH);
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(*ob);

  VectorSet<std::string> draw_attrs;
  DRW_MeshCDMask cd_needed;
  DRW_mesh_get_attributes(*ob, mesh, materials, &draw_attrs, &cd_needed);

  Vector<pbvh::AttributeRequest, 16> attrs;

  attrs.append(pbvh::CustomRequest::Position);
  attrs.append(pbvh::CustomRequest::Normal);

  for (const StringRef name : draw_attrs) {
    attrs.append(pbvh::GenericRequest(name));
  }

  for (const StringRef name : cd_needed.uv) {
    attrs.append(pbvh::GenericRequest(name));
  }

  /* EEVEE shades with the normals: no flat shading from derivatives. */
  return sculpt_batches_get_ex(ob, false, attrs, false);
}

}  // namespace blender::draw

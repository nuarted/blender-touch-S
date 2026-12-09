/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "editors/sculpt_paint/paint_cursor.hh"

#include "DNA_mesh_types.h"
#include "DNA_userdef_types.h"

#include "BKE_brush.hh"
#include "BKE_colortools.hh"
#include "BKE_object.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_types.hh"

#include "BLI_math_axis_angle.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_matrix_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_math_vector_c.hh"

#include "ED_view3d.hh"

#include "GPU_immediate.hh"
#include "GPU_matrix.hh"
#include "GPU_state.hh"
#ifdef WITH_APPLE_CROSSPLATFORM
#  include "GPU_shader.hh"
#  include "GPU_texture.hh"
#  include "GPU_viewport.hh"
#  include "gpu/intern/gpu_shader_create_info.hh"

#  include "ED_screen.hh"
#  include "engines/sharit_sculpt/sharit_frame.hh"

#include "BLI_sharit_dev_switch.hh"
#endif

#include "PRF_profile.hh"

#include "WM_api.hh"

#include "sculpt_boundary.hh"
#include "sculpt_cloth.hh"
#include "sculpt_expand.hh"
#include "sculpt_intern.hh"
#include "sculpt_pose.hh"

#include "brushes/brushes.hh"

#include "editors/sculpt_paint/paint_intern.hh"

#include "bmesh.hh"

namespace blender::ed::sculpt_paint {
static int brush_radius_project(ViewContext *vc, float radius, const float location[3])
{
  float view[3], nonortho[3], ortho[3], offset[3], p1[2], p2[2];

  ED_view3d_global_to_vector(vc->rv3d, location, view);

  /* Create a vector that is not orthogonal to view. */

  if (fabsf(view[0]) < 0.1f) {
    nonortho[0] = view[0] + 1.0f;
    nonortho[1] = view[1];
    nonortho[2] = view[2];
  }
  else if (fabsf(view[1]) < 0.1f) {
    nonortho[0] = view[0];
    nonortho[1] = view[1] + 1.0f;
    nonortho[2] = view[2];
  }
  else {
    nonortho[0] = view[0];
    nonortho[1] = view[1];
    nonortho[2] = view[2] + 1.0f;
  }

  /* Get a vector in the plane of the view. */
  cross_v3_v3v3(ortho, nonortho, view);
  normalize_v3(ortho);

  /* Make a point on the surface of the brush tangent to the view. */
  mul_v3_fl(ortho, radius);
  add_v3_v3v3(offset, location, ortho);

  /* Project the center of the brush, and the tangent point to the view onto the screen. */
  if ((ED_view3d_project_float_global(vc->region, location, p1, V3D_PROJ_TEST_NOP) ==
       V3D_PROJ_RET_OK) &&
      (ED_view3d_project_float_global(vc->region, offset, p2, V3D_PROJ_TEST_NOP) ==
       V3D_PROJ_RET_OK))
  {
    /* The distance between these points is the size of the projected brush in pixels. */
    return len_v2v2(p1, p2);
  }
  /* Assert because the code that sets up the vectors should disallow this. */
  BLI_assert(0);
  return 0;
}

static void pixel_radius_update(PaintCursorContext &pcontext)
{
  if (pcontext.is_cursor_over_mesh) {
    pcontext.pixel_radius = brush_radius_project(
        &pcontext.vc,
        BKE_brush_unprojected_radius_get(pcontext.paint, pcontext.brush),
        pcontext.location);

    if (pcontext.pixel_radius == 0) {
      pcontext.pixel_radius = BKE_brush_radius_get(pcontext.paint, pcontext.brush);
    }

    pcontext.scene_space_location = math::transform_point(pcontext.vc.obact->object_to_world(),
                                                          pcontext.location);
  }
  else {
    pcontext.pixel_radius = BKE_brush_radius_get(pcontext.paint, pcontext.brush);
  }
}

/* Special actions taken when paint cursor goes over mesh */
/* TODO: We should not be updating data as part of the drawing callbacks. */
static void brush_unprojected_size_update(Paint &paint,
                                          Brush &brush,
                                          const ViewContext &vc,
                                          const float location[3])
{
  const bke::PaintRuntime &paint_runtime = *paint.runtime;
  /* Update the brush's cached 3D radius. */
  if (!BKE_brush_use_locked_size(&paint, &brush)) {
    float projected_radius;
    /* Get 2D brush radius. */
    if (paint_runtime.draw_anchored) {
      projected_radius = paint_runtime.anchored_size;
    }
    else {
      if (brush.stroke_method == BRUSH_STROKE_ANCHORED) {
        projected_radius = 8;
      }
      else {
        projected_radius = BKE_brush_radius_get(&paint, &brush);
      }
    }

    /* Convert brush radius from 2D to 3D. */
    float unprojected_radius = paint_calc_object_space_radius(vc, location, projected_radius);

    /* Scale 3D brush radius by pressure. */
    if (paint_runtime.stroke_active && BKE_brush_use_size_pressure(&brush)) {
      unprojected_radius *= paint_runtime.size_pressure_value;
    }

    /* Set cached value in either Brush or UnifiedPaintSettings. */
    BKE_brush_unprojected_size_set(&paint, &brush, unprojected_radius * 2.0f);
  }
}

void mesh_cursor_update_and_init(PaintCursorContext &pcontext)
{
  PRF_scope(ProfileCategory::Editor);
  BLI_assert(pcontext.ss != nullptr);

  SculptSession &ss = *pcontext.ss;
  Brush &brush = *pcontext.brush;
  bke::PaintRuntime &paint_runtime = *pcontext.paint->runtime;
  ViewContext &vc = pcontext.vc;

  const float2 mval_fl = {
      float(pcontext.mval.x - pcontext.region->winrct.xmin),
      float(pcontext.mval.y - pcontext.region->winrct.ymin),
  };

  /* Ensure that the PBVH is generated before we call #cursor_geometry_info_update because
   * the PBVH is needed to do a ray-cast to find the active vertex. */
  bke::object::pbvh_ensure(*pcontext.depsgraph, *pcontext.vc.obact);

  /* This updates the active vertex, which is needed for most of the Sculpt/Vertex Colors tools to
   * work correctly */
  vert_random_access_ensure(*vc.obact);
  pcontext.prev_active_vert_index = ss.active_vert_index();
  if (!paint_runtime.stroke_active) {
    const std::optional<CursorGeometryInfo> gi = cursor_geometry_info_update(
        *pcontext.depsgraph,
        *pcontext.paint,
        pcontext.sd,
        pcontext.vc,
        pcontext.base,
        mval_fl,
        (pcontext.brush->falloff_shape == PAINT_FALLOFF_SHAPE_SPHERE));

    pcontext.is_cursor_over_mesh = gi.has_value();
    const CursorGeometryInfo info = gi.value_or(CursorGeometryInfo{});
    pcontext.location = info.location;
    pcontext.normal = info.normal;
  }
  else {
    pcontext.is_cursor_over_mesh = paint_runtime.last_hit;
    pcontext.location = paint_runtime.last_location;
  }

  if (bke::paint::supports_scene_size(pcontext.mode, brush)) {
    pixel_radius_update(pcontext);

    if (BKE_brush_use_locked_size(pcontext.paint, &brush)) {
      BKE_brush_size_set(pcontext.paint, &brush, pcontext.pixel_radius * 2.0f);
    }

    if (pcontext.is_cursor_over_mesh) {
      brush_unprojected_size_update(*pcontext.paint, brush, vc, pcontext.scene_space_location);
    }
  }
}

static void geometry_preview_lines_draw(const Depsgraph &depsgraph,
                                        const uint gpuattr,
                                        const Brush &brush,
                                        const Object &object)
{
  if (!(brush.flag & BRUSH_GRAB_ACTIVE_VERTEX)) {
    return;
  }

  const SculptSession &ss = *object.runtime->sculpt_session;
  if (bke::object::pbvh_get(object)->type() != bke::pbvh::Type::Mesh) {
    return;
  }

  if (!ss.deform_modifiers_active) {
    return;
  }

  immUniformColor4f(1.0f, 1.0f, 1.0f, 0.6f);

  /* Cursor normally draws on top, but for this part we need depth tests. */
  const GPUDepthTest depth_test = GPU_depth_test_get();
  if (!depth_test) {
    GPU_depth_test(GPU_DEPTH_LESS_EQUAL);
  }

  GPU_line_width(1.0f);
  if (!ss.preview_verts.is_empty()) {
    const Span<float3> positions = vert_positions_for_grab_active_get(depsgraph, object);
    immBegin(GPU_PRIM_LINES, ss.preview_verts.size());
    for (const int vert : ss.preview_verts) {
      immVertex3fv(gpuattr, positions[vert]);
    }
    immEnd();
  }

  /* Restore depth test value. */
  if (!depth_test) {
    GPU_depth_test(GPU_DEPTH_NONE);
  }
}

#ifdef WITH_APPLE_CROSSPLATFORM
static void falloff_gradient_draw(const Brush &brush,
                                  float radius,
                                  float strength,
                                  const float2 &offset = float2(0.0f));
static void falloff_surface_draw(const PaintCursorContext &pcontext,
                                 const float3 &location,
                                 float radius,
                                 const float3 &normal);
#endif

void mesh_cursor_active_draw(PaintCursorContext &pcontext)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* No falloff gradient while stroking: SHARiT's frame needn't write the mesh's depth. */
  draw::sharit_frame::depth_wanted_set(false);
#endif
  PRF_scope(ProfileCategory::Draw);
  BLI_assert(pcontext.ss != nullptr);

  SculptSession &ss = *pcontext.ss;
  Brush &brush = *pcontext.brush;

  /* Only Sculpt Mode currently has active brush overlays. */
  if (pcontext.mode != PaintMode::Sculpt) {
    return;
  }

  /* The cursor can be marked as active before creating the StrokeCache. */
  if (!ss.cache) {
    return;
  }

  /* Most of the brushes initialize the necessary data for the custom cursor drawing after the
   * first brush step. */
  if (stroke_is_first_brush_step_of_symmetry_pass(*ss.cache)) {
    return;
  }

  /* Setup drawing. */
  wmViewport(&pcontext.region->winrct);
  GPU_matrix_push_projection();
  ED_view3d_draw_setup_view(pcontext.wm,
                            pcontext.win,
                            pcontext.depsgraph,
                            pcontext.scene,
                            pcontext.region,
                            pcontext.vc.v3d,
                            nullptr,
                            nullptr,
                            nullptr);
  GPU_matrix_push();
  GPU_matrix_mul(pcontext.vc.obact->object_to_world().ptr());

#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: while sculpting the falloff gradient and the dot go away and only the
   * ring stays, faint (a quarter of its opacity), so the stroke itself is clear. */
  if (sharit_cursor_look(pcontext) &&
      !BKE_brush_has_cube_tip(&brush, pcontext.mode) && ss.cache->radius > 0.0f &&
      math::length_squared(ss.cache->sculpt_normal) > 1e-12f)
  {
    WMIOSSculptLook look;
    WM_ios_sculpt_look(&look);
    GPU_matrix_push();
    GPU_matrix_translate_3fv(ss.cache->location);
    const math::AxisAngle between_vecs(float3(0.0f, 0.0f, 1.0f),
                                       math::normalize(ss.cache->sculpt_normal));
    GPU_matrix_mul(math::from_rotation<float4x4>(between_vecs).ptr());
    immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha * 0.25f);
    GPU_line_width(look.ring_width);
    imm_draw_circle_wire_3d(pcontext.pos, 0.0f, 0.0f, ss.cache->radius, 80);
    GPU_line_width(1.0f);
    GPU_matrix_pop();
  }
#endif

  switch (brush.sculpt_brush_type) {
    case SCULPT_BRUSH_TYPE_GRAB:
      geometry_preview_lines_draw(*pcontext.depsgraph, pcontext.pos, brush, *pcontext.vc.obact);
      break;
    case SCULPT_BRUSH_TYPE_MULTIPLANE_SCRAPE:
      brushes::multiplane_scrape_preview_draw(
          pcontext.pos, brush, ss, pcontext.outline_col, pcontext.outline_alpha);
      break;
    case SCULPT_BRUSH_TYPE_CLOTH: {
      if (brush.cloth_force_falloff_type == BRUSH_CLOTH_FORCE_FALLOFF_PLANE) {
        /* By definition, the 'Plane Falloff' mode does not have drawable limits. */
        cloth::plane_falloff_preview_draw(
            pcontext.pos, brush, ss, pcontext.outline_col, pcontext.outline_alpha);
      }
      else if (brush.cloth_force_falloff_type == BRUSH_CLOTH_FORCE_FALLOFF_RADIAL &&
               brush.cloth_simulation_area_type == BRUSH_CLOTH_SIMULATION_AREA_LOCAL)
      {
        /* Display the simulation limits if sculpting outside them. */
        if (math::distance(ss.cache->location, ss.cache->initial_location) >
            ss.cache->radius * (1.0f + brush.cloth_sim_limit))
        {
          const float3 red = {1.0f, 0.2f, 0.2f};
          cloth::simulation_limits_draw(pcontext.pos,
                                        brush,
                                        ss.cache->initial_location,
                                        ss.cache->initial_normal,
                                        ss.cache->radius,
                                        2.0f,
                                        red,
                                        0.8f);
        }
      }
      break;
    }
    default:
      break;
  }

  GPU_matrix_pop();

  GPU_matrix_pop_projection();
  wmWindowViewport(pcontext.win);
}

static void screen_space_point_draw(const uint gpuattr,
                                    const ARegion *region,
                                    const float true_location[3],
                                    const float obmat[4][4],
                                    const int size)
{
  float translation_vertex_cursor[3], location[3];
  copy_v3_v3(location, true_location);
  mul_m4_v3(obmat, location);
  ED_view3d_project_v3(region, location, translation_vertex_cursor);
  /* Do not draw points behind the view. Z [near, far] is mapped to [-1, 1]. */
  if (translation_vertex_cursor[2] <= 1.0f) {
    imm_draw_circle_fill_3d(
        gpuattr, translation_vertex_cursor[0], translation_vertex_cursor[1], size, 10);
  }
}

static void tiling_preview_draw(const uint gpuattr,
                                const ARegion *region,
                                const float true_location[3],
                                const Paint &paint,
                                const Object &ob,
                                const float radius)
{
  BLI_assert(ob.type == OB_MESH);
  const Mesh *mesh = BKE_object_get_evaluated_mesh_no_subsurf(&ob);
  if (!mesh) {
    mesh = id_cast<const Mesh *>(ob.data);
  }
  const Bounds<float3> bounds = *mesh->bounds_min_max();
  float orgLoc[3], location[3];
  int tile_pass = 0;
  int start[3];
  int end[3];
  int cur[3];
  const float *step = paint.tile_offset;

  copy_v3_v3(orgLoc, true_location);
  for (int dim = 0; dim < 3; dim++) {
    if ((paint.symmetry_flags & (PAINT_TILE_X << dim)) && step[dim] > 0) {
      start[dim] = (bounds.min[dim] - orgLoc[dim] - radius) / step[dim];
      end[dim] = (bounds.max[dim] - orgLoc[dim] + radius) / step[dim];
    }
    else {
      start[dim] = end[dim] = 0;
    }
  }
  copy_v3_v3_int(cur, start);
  for (cur[0] = start[0]; cur[0] <= end[0]; cur[0]++) {
    for (cur[1] = start[1]; cur[1] <= end[1]; cur[1]++) {
      for (cur[2] = start[2]; cur[2] <= end[2]; cur[2]++) {
        if (!cur[0] && !cur[1] && !cur[2]) {
          /* Skip tile at orgLoc, this was already handled before all others. */
          continue;
        }
        tile_pass++;
        for (int dim = 0; dim < 3; dim++) {
          location[dim] = cur[dim] * step[dim] + orgLoc[dim];
        }
        screen_space_point_draw(gpuattr, region, location, ob.object_to_world().ptr(), 3);
      }
    }
  }
  (void)tile_pass; /* Quiet set-but-unused warning (may be removed). */
}

static void point_with_symmetry_draw(const PaintMode paint_mode,
                                     const Brush &brush,
                                     const uint gpuattr,
                                     const ARegion *region,
                                     const float true_location[3],
                                     const Paint &paint,
                                     const Object &ob,
                                     const float radius)
{
  const Mesh *mesh = id_cast<const Mesh *>(ob.data);
  const char symm = mesh_symmetry_xyz_get(ob);
  float3 location;
  float symm_rot_mat[4][4];

  for (int i = 0; i <= symm; i++) {
    if (is_symmetry_iteration_valid(i, symm)) {

      /* Axis Symmetry. */
      location = symmetry_flip(true_location, ePaintSymmetryFlags(i));
      screen_space_point_draw(gpuattr, region, location, ob.object_to_world().ptr(), 3);

      /* Tiling. */
      if (bke::paint::supports_symmetry_tiling(paint_mode, brush)) {
        tiling_preview_draw(gpuattr, region, location, paint, ob, radius);
      }

      /* Radial Symmetry. */
      for (char raxis = 0; raxis < 3; raxis++) {
        for (int r = 1; r < mesh->radial_symmetry[raxis]; r++) {
          float angle = 2 * M_PI * r / mesh->radial_symmetry[int(raxis)];
          location = symmetry_flip(true_location, ePaintSymmetryFlags(i));
          unit_m4(symm_rot_mat);
          rotate_m4(symm_rot_mat, raxis + 'X', angle);
          mul_m4_v3(symm_rot_mat, location);

          if (bke::paint::supports_symmetry_tiling(paint_mode, brush)) {
            tiling_preview_draw(gpuattr, region, location, paint, ob, radius);
          }
          screen_space_point_draw(gpuattr, region, location, ob.object_to_world().ptr(), 3);
        }
      }
    }
  }
}

static void inactive_cursor_draw(PaintCursorContext &pcontext)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: off the mesh the cursor looks as it does on it (falloff gradient,
   * ring, center dot), flat on the screen; no strength circle. */
  if (sharit_cursor_look(pcontext) &&
      !BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode))
  {
    WMIOSSculptLook look;
    WM_ios_sculpt_look(&look);
    if (pcontext.mode == PaintMode::Sculpt && pcontext.is_brush_active) {
      falloff_gradient_draw(*pcontext.brush,
                            pcontext.final_radius,
                            BKE_brush_alpha_get(pcontext.paint, pcontext.brush),
                            pcontext.translation);
    }
    immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha);
    GPU_line_width(look.ring_width);
    imm_draw_circle_wire_3d(
        pcontext.pos, pcontext.translation[0], pcontext.translation[1], pcontext.final_radius, 80);
    GPU_line_width(1.0f);
    immUniformColor4f(0.0f, 0.0f, 0.0f, 1.0f);
    imm_draw_circle_fill_3d(pcontext.pos, pcontext.translation[0], pcontext.translation[1], 3, 10);
    return;
  }
#endif
  const bool has_cube_tip = BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode);
  const float roundness = has_cube_tip ? pcontext.brush->tip_roundness : 1.0f;
  const float tip_scale_x = has_cube_tip ? pcontext.brush->tip_scale_x : 1.0f;
  const float alpha = std::clamp(BKE_brush_alpha_get(pcontext.paint, pcontext.brush), 0.0f, 1.0f);

  GPU_line_width(1.0f);
  /* Reduce alpha to increase the contrast when the cursor is over the mesh. */
  immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha * 0.8);
  gpu::imm_draw_rounded_box_wire_3d(
      pcontext.pos,
      pcontext.translation[0],
      pcontext.translation[1],
      float2(pcontext.final_radius, pcontext.final_radius * tip_scale_x),
      float2(pcontext.final_radius * roundness, pcontext.final_radius * roundness * tip_scale_x),
      80);
  immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha * 0.35f);
  gpu::imm_draw_rounded_box_wire_3d(
      pcontext.pos,
      pcontext.translation[0],
      pcontext.translation[1],
      float2(pcontext.final_radius * alpha, pcontext.final_radius * alpha * tip_scale_x),
      float2(pcontext.final_radius * alpha * roundness,
             pcontext.final_radius * alpha * roundness * tip_scale_x),
      80);
}

static void object_space_radius_update(PaintCursorContext &pcontext)
{
  pcontext.radius = object_space_radius_get(
      pcontext.vc, *pcontext.paint, *pcontext.brush, pcontext.location);
}

static void pose_brush_segments_draw(const PaintCursorContext &pcontext)
{
  SculptSession &ss = *pcontext.ss;
  immUniformColor4f(1.0f, 1.0f, 1.0f, 0.8f);
  GPU_line_width(2.0f);

  BLI_assert(ss.pose_ik_chain_preview->initial_head_coords.size() ==
             ss.pose_ik_chain_preview->initial_orig_coords.size());

  immBegin(GPU_PRIM_LINES, ss.pose_ik_chain_preview->initial_head_coords.size() * 2);
  for (const int i : ss.pose_ik_chain_preview->initial_head_coords.index_range()) {
    immVertex3fv(pcontext.pos, ss.pose_ik_chain_preview->initial_orig_coords[i]);
    immVertex3fv(pcontext.pos, ss.pose_ik_chain_preview->initial_head_coords[i]);
  }

  immEnd();
}

static void pose_brush_origins_draw(const PaintCursorContext &pcontext)
{

  SculptSession &ss = *pcontext.ss;
  immUniformColor4f(1.0f, 1.0f, 1.0f, 0.8f);
  for (const int i : ss.pose_ik_chain_preview->initial_orig_coords.index_range()) {
    screen_space_point_draw(pcontext.pos,
                            pcontext.region,
                            ss.pose_ik_chain_preview->initial_orig_coords[i],
                            pcontext.vc.obact->object_to_world().ptr(),
                            3);
  }
}

static void boundary_preview_pivot_draw(const PaintCursorContext &pcontext)
{
  if (!pcontext.ss->boundary_preview) {
    /* There is no guarantee that a boundary preview exists as there may be no boundaries
     * inside the brush radius. */
    return;
  }
  immUniformColor4f(1.0f, 1.0f, 1.0f, 0.8f);
  screen_space_point_draw(pcontext.pos,
                          pcontext.region,
                          pcontext.ss->boundary_preview->pivot_position,
                          pcontext.vc.obact->object_to_world().ptr(),
                          3);
}

static void boundary_preview_update(const PaintCursorContext &pcontext)
{
  SculptSession &ss = *pcontext.ss;
  /* Needed for updating the necessary SculptSession data in order to initialize the
   * boundary data for the preview. */
  BKE_sculptsession_update_for_edit(pcontext.depsgraph, pcontext.vc.obact, false);

  ss.boundary_preview = boundary::preview_data_init(
      *pcontext.depsgraph, *pcontext.vc.obact, pcontext.brush, pcontext.radius);
}

static float3 get_active_vertex_position(const PaintCursorContext &pcontext)
{
  Object &active_object = *pcontext.vc.obact;

  if (pcontext.mode != PaintMode::Sculpt) {
    return pcontext.ss->active_vert_position(*pcontext.depsgraph, active_object);
  }

  const Brush &brush = *pcontext.brush;
  const SculptSession &ss = *pcontext.ss;

  if (brush.sculpt_brush_type == SCULPT_BRUSH_TYPE_GRAB && brush.flag & BRUSH_GRAB_ACTIVE_VERTEX &&
      bke::object::pbvh_get(active_object)->type() == bke::pbvh::Type::Mesh)
  {
    const Span<float3> positions = vert_positions_for_grab_active_get(*pcontext.depsgraph,
                                                                      active_object);
    return positions[std::get<int>(ss.active_vert())];
  }

  return pcontext.ss->active_vert_position(*pcontext.depsgraph, active_object);
}

static void screen_space_overlays_draw(const PaintCursorContext &pcontext)
{
  const Brush &brush = *pcontext.brush;
  Object &active_object = *pcontext.vc.obact;

  float3 active_vertex_co = get_active_vertex_position(pcontext);
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: the center dot sits where the Pencil meets the surface, so it glides
   * with the cursor instead of jumping between vertices (the Grab brush's active vertex stays,
   * it is the one that moves). */
  if (sharit_cursor_look(pcontext) &&
      !(brush.sculpt_brush_type == SCULPT_BRUSH_TYPE_GRAB &&
        (brush.flag & BRUSH_GRAB_ACTIVE_VERTEX)))
  {
    active_vertex_co = pcontext.location;
  }
#endif

  /* Cursor location symmetry points. */
  if (math::distance(active_vertex_co, pcontext.location) < pcontext.radius) {
    immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha);
#ifdef WITH_APPLE_CROSSPLATFORM
    /* Native iOS interface: a solid black center dot. */
    if (sharit_cursor_look(pcontext)) {
      immUniformColor4f(0.0f, 0.0f, 0.0f, 1.0f);
    }
#endif
    point_with_symmetry_draw(pcontext.mode,
                             brush,
                             pcontext.pos,
                             pcontext.region,
                             active_vertex_co,
                             *pcontext.paint,
                             active_object,
                             pcontext.radius);
  }

  if (pcontext.mode != PaintMode::Sculpt) {
    return;
  }

  /* Expand operation origin. */
  if (pcontext.ss->expand_cache) {
    const int vert = pcontext.ss->expand_cache->initial_active_vert;

    float3 position;
    switch (bke::object::pbvh_get(active_object)->type()) {
      case bke::pbvh::Type::Mesh: {
        const Span<float3> positions = bke::pbvh::vert_positions_eval(*pcontext.depsgraph,
                                                                      active_object);
        position = positions[vert];
        break;
      }
      case bke::pbvh::Type::Grids: {
        const SubdivCCG &subdiv_ccg = *pcontext.ss->subdiv_ccg;
        position = subdiv_ccg.positions[vert];
        break;
      }
      case bke::pbvh::Type::BMesh: {
        BMesh &bm = *pcontext.ss->bm;
        position = BM_vert_at_index(&bm, vert)->co;
        break;
      }
    }
    screen_space_point_draw(
        pcontext.pos, pcontext.region, position, active_object.object_to_world().ptr(), 2);
  }

  if (!pcontext.is_brush_active) {
    return;
  }

  switch (brush.sculpt_brush_type) {
    case SCULPT_BRUSH_TYPE_POSE: {
      /* Pose brush updates and rotation origins. */
      /* Just after switching to the Pose Brush, the active vertex can be the same and the
       * cursor won't be tagged to update, so always initialize the preview chain if it is
       * nullptr before drawing it. */
      SculptSession &ss = *pcontext.ss;
      const bool update_previews = pcontext.prev_active_vert_index !=
                                   pcontext.ss->active_vert_index();
      if (update_previews || !ss.pose_ik_chain_preview) {
        BKE_sculptsession_update_for_edit(pcontext.depsgraph, &active_object, false);

        /* Free the previous pose brush preview. */
        if (ss.pose_ik_chain_preview) {
          ss.pose_ik_chain_preview.reset();
        }

        /* Generate a new pose brush preview from the current cursor location. */
        ss.pose_ik_chain_preview = pose::preview_ik_chain_init(
            *pcontext.depsgraph, active_object, ss, brush, pcontext.location, pcontext.radius);
      }

      /* Draw the pose brush rotation origins. */
      pose_brush_origins_draw(pcontext);
      break;
    }
    case SCULPT_BRUSH_TYPE_BOUNDARY:
      boundary_preview_update(pcontext);
      boundary_preview_pivot_draw(pcontext);
      break;
    default:
      break;
  }
}

static void object_space_overlays_draw(const PaintCursorContext &pcontext)
{
  if (pcontext.mode != PaintMode::Sculpt) {
    return;
  }

  if (!pcontext.is_brush_active) {
    return;
  }

  const Brush &brush = *pcontext.brush;
  const Object &active_object = *pcontext.vc.obact;

  switch (brush.sculpt_brush_type) {
    case SCULPT_BRUSH_TYPE_GRAB:
      if (brush.flag & BRUSH_GRAB_ACTIVE_VERTEX) {
        geometry_preview_lines_update(
            *pcontext.depsgraph, *pcontext.vc.obact, *pcontext.ss, pcontext.radius);
        geometry_preview_lines_draw(
            *pcontext.depsgraph, pcontext.pos, *pcontext.brush, active_object);
      }
      break;
    case SCULPT_BRUSH_TYPE_POSE:
      pose_brush_segments_draw(pcontext);
      break;
    case SCULPT_BRUSH_TYPE_BOUNDARY:
      boundary::edges_preview_draw(
          pcontext.pos, *pcontext.ss, pcontext.outline_col, pcontext.outline_alpha);
      boundary::pivot_line_preview_draw(pcontext.pos, *pcontext.ss);
      break;
    default:
      break;
  }
}

static void cursor_space_drawing_setup(const PaintCursorContext &pcontext)
{
  const float3 normal = bke::brush::supports_tilt(*pcontext.brush) ?
                            tilt_apply_to_normal(*pcontext.vc.obact,
                                                 float4x4(pcontext.vc.rv3d->viewinv),
                                                 pcontext.normal,
                                                 pcontext.tilt,
                                                 pcontext.brush->tilt_strength_factor) :
                            pcontext.normal;

  if (BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode)) {
    float local_mat[4][4];
    float local_mat_inv[4][4];

    /* TODO: For brushes that does not support rake, we should allow users to set a starting
     * rotation. Should be implemented after moving Rake and Rotation settings from the texture
     * datablock. */
    const float tip_rotation = pcontext.paint->runtime->brush_rotation;
    const float3 motion_normal = calc_motion_normal_from_angle(
        pcontext.vc, pcontext.location, tip_rotation);
    calc_brush_local_mat(normal, motion_normal, pcontext.location, 1.0f, local_mat, local_mat_inv);

    GPU_matrix_mul(pcontext.vc.obact->object_to_world().ptr());
    GPU_matrix_mul(local_mat_inv);
    return;
  }

  const float4x4 cursor_trans = math::translate(pcontext.vc.obact->object_to_world(),
                                                pcontext.location);

  const float3 z_axis = {0.0f, 0.0f, 1.0f};

  const math::AxisAngle between_vecs(z_axis, normal);
  const float4x4 cursor_rot = math::from_rotation<float4x4>(between_vecs);

  GPU_matrix_mul(cursor_trans.ptr());
  GPU_matrix_mul(cursor_rot.ptr());
}

#ifdef WITH_APPLE_CROSSPLATFORM
/**
 * Native iOS interface: the brush's reach shown on the surface as an orange gradient, strongest
 * at the center and fading out with the brush falloff (like proportional editing's highlight),
 * drawn in cursor space under the brush outline. Leaves the uniform color shader bound.
 */
static void falloff_gradient_draw(const Brush &brush,
                                  const float radius,
                                  const float strength,
                                  const float2 &offset)
{
  if (radius <= 0.0f) {
    return;
  }
  const float hardness = std::clamp(brush.hardness, 0.0f, 0.999f);
  /* A custom falloff curve's table is made on first use (a brush just picked may not have it:
   * the Blur brush's curve, read without it, crashed the app). */
  BKE_curvemapping_init(brush.curve_distance_falloff);
  auto falloff = [&](const float t) {
    /* Same remapping the sculpt brushes use: full strength inside the hardness radius. */
    if (t <= hardness) {
      return 1.0f;
    }
    const float p = (t - hardness) / (1.0f - hardness);
    return std::clamp(BKE_brush_curve_strength(&brush, p, 1.0f), 0.0f, 1.0f);
  };

  constexpr int rings = 24;
  constexpr int segments = 72;
  WMIOSSculptLook look;
  WM_ios_sculpt_look(&look);
  const float3 inner_col(look.falloff_center);
  const float3 outer_col(look.falloff_edge);
  /* Strength shows as the gradient's opacity: clear at 0, the set opacity at full strength. */
  const float max_alpha = look.falloff_opacity * std::clamp(strength, 0.0f, 1.0f);
  if (max_alpha <= 0.0f) {
    return;
  }

  immUnbindProgram();
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  const uint col = GPU_vertformat_attr_add(format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_SMOOTH_COLOR);

  /* Same as on the surface: part flat color, part tint (multiplied: what's under it shows). */
  const float shading = std::clamp(look.falloff_shading, 0.0f, 1.0f);
  auto draw_pass = [&](const bool tint, const float pass_alpha) {
    immBegin(GPU_PRIM_TRIS, rings * segments * 6);
    auto vertex = [&](const float t, const float angle) {
      const float3 c = math::interpolate(inner_col, outer_col, t);
      const float a = pass_alpha * falloff(t);
      if (tint) {
        const float3 m = math::interpolate(float3(1.0f), c, a);
        immAttr4f(col, m.x, m.y, m.z, 1.0f);
      }
      else {
        immAttr4f(col, c.x, c.y, c.z, a);
      }
      immVertex3f(pos,
                  offset.x + std::cos(angle) * radius * t,
                  offset.y + std::sin(angle) * radius * t,
                  0.0f);
    };
    for (int r = 0; r < rings; r++) {
      const float t0 = float(r) / rings;
      const float t1 = float(r + 1) / rings;
      for (int s = 0; s < segments; s++) {
        const float a0 = 2.0f * float(M_PI) * s / segments;
        const float a1 = 2.0f * float(M_PI) * (s + 1) / segments;
        vertex(t0, a0);
        vertex(t1, a0);
        vertex(t1, a1);
        vertex(t0, a0);
        vertex(t1, a1);
        vertex(t0, a1);
      }
    }
    immEnd();
  };
  const GPUBlend old_blend = GPU_blend_get();
  if (shading > 0.0f) {
    GPU_blend(GPU_BLEND_MULTIPLY);
    draw_pass(true, max_alpha * shading);
  }
  if (shading < 1.0f) {
    GPU_blend(GPU_BLEND_ALPHA);
    draw_pass(false, max_alpha * (1.0f - shading));
  }
  GPU_blend(old_blend);
  immUnbindProgram();

  /* Back to the outline drawing's shader and format ("pos" is the first attribute again). */
  const uint outline_pos = GPU_vertformat_attr_add(
      immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  BLI_assert(outline_pos == 0);
  UNUSED_VARS_NDEBUG(outline_pos);
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
}

/* Native iOS interface: the falloff gradient laid onto the surface itself. A screen space square
 * around the brush reads the 3D Viewport's depth, finds the surface point under each pixel and
 * colors it by its distance from the brush center (the brush's falloff, sphere or tube), so the
 * gradient follows every bump and crease instead of floating as a flat disc. */

static constexpr int FALLOFF_LUT_SIZE = 17;

/* In SHARiT's own frame (`draw/engines/sharit_sculpt/sharit_frame.hh`) there is no depth texture:
 * the frame's mesh writes its depth (window depth 0..1, 1 off the mesh) to color attachment 2,
 * read here as a subpass input at the fragment's own pixel. The square goes through the bound
 * matrices (region pixel space), so it gets the frame's flip to the drawable's rows. */
static const char *falloff_surface_frame_vert = R"(
void main()
{
  region_co = pos;
  gl_Position = ModelViewProjectionMatrix * vec4(pos, 0.0, 1.0);
}
)";

static const char *falloff_surface_vert = R"(
void main()
{
  region_co = pos;
  gl_Position = vec4(pos / region_size * 2.0 - 1.0, 0.0, 1.0);
}
)";

static const char *falloff_surface_frag = R"(
void main()
{
  ivec2 texel = ivec2(region_co);
  if (texel.x < 0 || texel.y < 0 || texel.x >= int(region_size.x) || texel.y >= int(region_size.y)) {
    discard;
    return;
  }
#ifdef SHARIT_FRAME
  float depth = mesh_depth;
  if (debug_depth != 0) {
    /* Development (`sharit_cursor_depth_view_`): green where the frame's depth has the mesh, red
     * where it reads 1 (nothing written). */
    frag_color = depth < 1.0 ? vec4(0.0, 1.0, 0.0, 1.0) : vec4(1.0, 0.0, 0.0, 1.0);
    return;
  }
#else
  float depth = texelFetch(depth_tx, texel, 0).r;
#endif
  if (depth >= 1.0) {
    discard;
    return;
  }
  vec2 ndc = (vec2(texel) + 0.5) / region_size * 2.0 - 1.0;
  vec4 p = ndc_to_object * vec4(ndc, depth * 2.0 - 1.0, 1.0);
  vec3 offset = p.xyz / p.w - center;
  if (use_tube != 0) {
    offset -= view_dir * dot(offset, view_dir);
  }
  float t = length(offset) / radius;
  if (t >= 1.0) {
    discard;
    return;
  }
  float x = t * float(LUT_LAST);
  int i = min(int(x), LUT_LAST - 1);
  float falloff = mix(falloff_lut[i], falloff_lut[i + 1], x - float(i));
  vec3 color = mix(center_color.rgb, edge_color.rgb, t);
  float alpha = max_alpha * falloff;
  if (tint != 0) {
    /* Multiplied over the surface: its lights and darks stay. */
    frag_color = vec4(mix(vec3(1.0), color, alpha), 1.0);
  }
  else {
    frag_color = vec4(color, alpha);
  }
}
)";

static gpu::Shader *falloff_surface_shader(const bool in_frame = false)
{
  static gpu::Shader *shaders[2] = {nullptr, nullptr};
  static bool tried[2] = {false, false};
  gpu::Shader *&shader = shaders[in_frame ? 1 : 0];
  if (tried[in_frame ? 1 : 0]) {
    return shader;
  }
  tried[in_frame ? 1 : 0] = true;
  using namespace gpu::shader;
  /* One interface and one create-info for each variant: each is filled once (filling a shared one
   * again declared `region_co` twice, and the second variant failed to compile). */
  static StageInterfaceInfo ifaces[2] = {StageInterfaceInfo("ios_falloff_surface_iface", ""),
                                         StageInterfaceInfo("ios_falloff_surface_frame_iface", "")};
  StageInterfaceInfo &iface = ifaces[in_frame ? 1 : 0];
  iface.smooth(Type::float2_t, "region_co");
  static ShaderCreateInfo infos[2] = {ShaderCreateInfo("ios_falloff_surface"),
                                      ShaderCreateInfo("ios_falloff_surface_frame")};
  ShaderCreateInfo &info = infos[in_frame ? 1 : 0];
  info.vertex_in(0, Type::float2_t, "pos");
  info.vertex_out(iface);
  info.fragment_out(0, Type::float4_t, "frag_color");
  if (in_frame) {
    info.subpass_in(2, Type::float_t, ImageType::Float2D, "mesh_depth", 0);
    info.push_constant(Type::int_t, "debug_depth");
    info.push_constant(Type::float4x4_t, "ModelViewProjectionMatrix");
    info.define("SHARIT_FRAME");
  }
  else {
    info.sampler(0, ImageType::Depth2D, "depth_tx");
  }
  info.push_constant(Type::float4x4_t, "ndc_to_object");
  info.push_constant(Type::float4_t, "center_color");
  info.push_constant(Type::float4_t, "edge_color");
  info.push_constant(Type::float3_t, "center");
  info.push_constant(Type::float_t, "radius");
  info.push_constant(Type::float3_t, "view_dir");
  info.push_constant(Type::int_t, "use_tube");
  info.push_constant(Type::float2_t, "region_size");
  info.push_constant(Type::float_t, "max_alpha");
  info.push_constant(Type::int_t, "tint");
  info.push_constant(Type::float_t, "falloff_lut", FALLOFF_LUT_SIZE);
  static_assert(FALLOFF_LUT_SIZE == 17, "LUT_LAST below");
  info.define("LUT_LAST", "16");
  info.vertex_source("gpu_shader_python_base.glsl");
  info.vertex_source_generated = in_frame ? falloff_surface_frame_vert : falloff_surface_vert;
  info.fragment_source("gpu_shader_python_base.glsl");
  info.fragment_source_generated = falloff_surface_frag;
  shader = GPU_shader_create_from_info_python(reinterpret_cast<const GPUShaderCreateInfo *>(&info));
  return shader;
}

/** The surface gradient can't be drawn (no shader): the flat disc stands in. */
static bool falloff_surface_unavailable()
{
  return falloff_surface_shader() == nullptr;
}

static void falloff_surface_draw(const PaintCursorContext &pcontext,
                                 const float3 &location,
                                 const float radius,
                                 const float3 & /*normal*/)
{
  ARegion *region = pcontext.region;
  RegionView3D *rv3d = pcontext.vc.rv3d;
  const Brush &brush = *pcontext.brush;
  if (radius <= 0.0f || rv3d == nullptr || region == nullptr) {
    return;
  }
  WMIOSSculptLook look;
  WM_ios_sculpt_look(&look);
  const float strength = std::clamp(BKE_brush_alpha_get(pcontext.paint, &brush), 0.0f, 1.0f);
  /* Strength shows as the gradient's opacity: clear at 0, the set opacity at full strength. */
  const float max_alpha = look.falloff_opacity * strength;
  if (max_alpha <= 0.0f) {
    return;
  }
  /* In SHARiT's frame the depth is the frame's (a subpass input: the paint cursor asks for it,
   * #mesh_cursor_inactive_draw); elsewhere the viewport's depth texture. */
  const bool in_frame = draw::sharit_frame::is_drawing(region);
  /* Development (`sharit_cursor_log_`): what the frame path sees, a line a draw. */
  const bool log = SHARIT_DEV_SWITCH("sharit_cursor_log_");
  if (log) {
    char line[160];
    snprintf(line,
             sizeof(line),
             "cursor gradient: in_frame %d depth_written %d frame_shader %d",
             int(in_frame),
             int(in_frame && draw::sharit_frame::depth_written()),
             int(in_frame && falloff_surface_shader(true) != nullptr));
    bke::pbvh::sculpt_debug_log(line);
  }
  if (in_frame && !draw::sharit_frame::depth_written()) {
    /* The frame before this one didn't ask for the depth (the cursor just came onto the mesh):
     * the next one has it. */
    ED_region_tag_redraw(region);
    return;
  }
  gpu::Shader *shader = falloff_surface_shader(in_frame);
  GPUViewport *viewport = in_frame ? nullptr : WM_draw_region_get_viewport(region);
  gpu::Texture *depth = viewport ? GPU_viewport_depth_texture(viewport) : nullptr;
  if (shader == nullptr || (depth == nullptr && !in_frame)) {
    return;
  }

  /* Where the brush sphere lands on screen (region pixels), with room for perspective. */
  const float4x4 &object_to_world = pcontext.vc.obact->object_to_world();
  const float3 world_center = math::transform_point(object_to_world, location);
  float2 screen_center;
  if (ED_view3d_project_float_global(region, world_center, screen_center, V3D_PROJ_TEST_NOP) !=
      V3D_PROJ_RET_OK)
  {
    return;
  }
  const float pixel_size = ED_view3d_pixel_size_no_ui_scale(rv3d, world_center);
  if (pixel_size <= 0.0f) {
    return;
  }
  const float world_radius = radius * mat4_to_scale(object_to_world.ptr());
  const float half = world_radius / pixel_size * 1.6f + 4.0f;

  /* Same remapping the sculpt brushes use: full strength inside the hardness radius. */
  const float hardness = std::clamp(brush.hardness, 0.0f, 0.999f);
  /* (The custom curve's table, as in #falloff_gradient_draw.) */
  BKE_curvemapping_init(brush.curve_distance_falloff);
  float lut[FALLOFF_LUT_SIZE];
  for (int i = 0; i < FALLOFF_LUT_SIZE; i++) {
    const float t = float(i) / float(FALLOFF_LUT_SIZE - 1);
    if (t <= hardness) {
      lut[i] = 1.0f;
      continue;
    }
    const float p = (t - hardness) / (1.0f - hardness);
    lut[i] = std::clamp(BKE_brush_curve_strength(&brush, p, 1.0f), 0.0f, 1.0f);
  }

  const float3 center_color(look.falloff_center);
  const float3 edge_color(look.falloff_edge);
  /* Shading: the share of the gradient that tints the surface (multiplied, its lights and darks
   * show through) instead of covering it with flat color. */
  const float shading = std::clamp(look.falloff_shading, 0.0f, 1.0f);

  const float4x4 persmat(rv3d->persmat);
  const float4x4 ndc_to_object = math::invert(persmat * object_to_world);
  const float3 world_view_dir = math::normalize(float3(rv3d->viewinv[2]));
  const float3 view_dir = math::normalize(
      math::transform_direction(math::invert(object_to_world), world_view_dir));
  const float2 region_size(region->winx, region->winy);

  const GPUBlend old_blend = GPU_blend_get();
  const GPUDepthTest old_depth_test = GPU_depth_test_get();
  GPU_blend(GPU_BLEND_ALPHA);
  GPU_depth_test(GPU_DEPTH_NONE);

  immUnbindProgram();
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindShader(shader);
  GPU_shader_uniform_mat4(shader, "ndc_to_object", ndc_to_object.ptr());
  GPU_shader_uniform_4f(shader, "center_color", center_color.x, center_color.y, center_color.z, 1.0f);
  GPU_shader_uniform_4f(shader, "edge_color", edge_color.x, edge_color.y, edge_color.z, 1.0f);
  GPU_shader_uniform_3fv(shader, "center", location);
  GPU_shader_uniform_1f(shader, "radius", radius);
  GPU_shader_uniform_3fv(shader, "view_dir", view_dir);
  GPU_shader_uniform_1i(shader, "use_tube", brush.falloff_shape == PAINT_FALLOFF_SHAPE_TUBE);
  GPU_shader_uniform_2fv(shader, "region_size", region_size);
  GPU_shader_uniform_1f_array(shader, "falloff_lut", FALLOFF_LUT_SIZE, lut);
  if (in_frame) {
    GPU_shader_uniform_1i(
        shader, "debug_depth", SHARIT_DEV_SWITCH("sharit_cursor_depth_view_") ? 1 : 0);
  }
  if (depth) {
    GPU_texture_bind(depth, GPU_shader_get_sampler_binding(shader, "depth_tx"));
  }

  auto draw_square = [&]() {
    immBegin(GPU_PRIM_TRI_STRIP, 4);
    immVertex2f(pos, screen_center.x - half, screen_center.y - half);
    immVertex2f(pos, screen_center.x + half, screen_center.y - half);
    immVertex2f(pos, screen_center.x - half, screen_center.y + half);
    immVertex2f(pos, screen_center.x + half, screen_center.y + half);
    immEnd();
  };
  if (shading > 0.0f) {
    GPU_blend(GPU_BLEND_MULTIPLY);
    GPU_shader_uniform_1i(shader, "tint", 1);
    GPU_shader_uniform_1f(shader, "max_alpha", max_alpha * shading);
    draw_square();
  }
  if (shading < 1.0f) {
    GPU_blend(GPU_BLEND_ALPHA);
    GPU_shader_uniform_1i(shader, "tint", 0);
    GPU_shader_uniform_1f(shader, "max_alpha", max_alpha * (1.0f - shading));
    draw_square();
  }
  if (depth) {
    GPU_texture_unbind(depth);
  }
  immUnbindProgram();

  GPU_blend(old_blend);
  GPU_depth_test(old_depth_test);

  /* Back to the cursor drawing's shader and format ("pos" is the first attribute again). */
  const uint outline_pos = GPU_vertformat_attr_add(
      immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  BLI_assert(outline_pos == 0);
  UNUSED_VARS_NDEBUG(outline_pos);
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha);
}
#endif

static void main_inactive_cursor_draw(const PaintCursorContext &pcontext)
{
  bool has_cube_tip = BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode);
  const float roundness = has_cube_tip ? pcontext.brush->tip_roundness : 1.0f;
  const float tip_scale_x = has_cube_tip ? pcontext.brush->tip_scale_x : 1.0f;
  const float alpha = std::clamp(BKE_brush_alpha_get(pcontext.paint, pcontext.brush), 0.0f, 1.0f);

#ifdef WITH_APPLE_CROSSPLATFORM
  const bool native_look = sharit_cursor_look(pcontext);
  /* The flat disc only when the surface gradient can't be drawn (see #falloff_surface_draw). */
  if (native_look && !has_cube_tip && pcontext.mode == PaintMode::Sculpt &&
      pcontext.is_brush_active && falloff_surface_unavailable())
  {
    falloff_gradient_draw(
        *pcontext.brush, pcontext.radius, BKE_brush_alpha_get(pcontext.paint, pcontext.brush));
  }
#endif

  immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha);
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: a bolder ring (it is half transparent). */
  float ring_width = 2.0f;
  if (native_look) {
    WMIOSSculptLook look;
    WM_ios_sculpt_look(&look);
    ring_width = look.ring_width;
  }
  GPU_line_width(ring_width);
#else
  GPU_line_width(2.0f);
#endif

  gpu::imm_draw_rounded_box_wire_3d(
      pcontext.pos,
      0,
      0,
      float2(pcontext.radius, pcontext.radius * tip_scale_x),
      float2(pcontext.radius * roundness, pcontext.radius * roundness * tip_scale_x),
      80);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: no inner (strength) ring, the gradient shows the brush. */
  if (sharit_cursor_look(pcontext) && !has_cube_tip) {
    return;
  }
#endif
  GPU_line_width(1.0f);
  immUniformColor3fvAlpha(pcontext.outline_col, pcontext.outline_alpha * 0.5f);
  gpu::imm_draw_rounded_box_wire_3d(
      pcontext.pos,
      0,
      0,
      float2(pcontext.radius * alpha, pcontext.radius * alpha * tip_scale_x),
      float2(pcontext.radius * alpha * roundness,
             pcontext.radius * alpha * roundness * tip_scale_x),
      80);
}

static void layer_brush_height_preview_draw(const uint gpuattr,
                                            const Brush &brush,
                                            const float rds,
                                            const float line_width,
                                            const float3 &outline_col,
                                            const float alpha)
{
  const float4x4 cursor_trans = math::translate(float4x4::identity(),
                                                float3(0.0f, 0.0f, brush.height));
  GPU_matrix_push();
  GPU_matrix_mul(cursor_trans.ptr());

  GPU_line_width(line_width);
  immUniformColor3fvAlpha(outline_col, alpha * 0.5f);
  imm_draw_circle_wire_3d(gpuattr, 0, 0, rds, 80);
  GPU_matrix_pop();
}

static void cursor_space_overlays_draw(const PaintCursorContext &pcontext)
{
  const Brush &brush = *pcontext.brush;
  /* Main inactive cursor. */
  main_inactive_cursor_draw(pcontext);

  if (pcontext.mode != PaintMode::Sculpt) {
    return;
  }

  if (!pcontext.is_brush_active) {
    return;
  }

  switch (brush.sculpt_brush_type) {
    case SCULPT_BRUSH_TYPE_CLOTH:
      /* Cloth brush local simulation areas. */
      if (brush.cloth_simulation_area_type != BRUSH_CLOTH_SIMULATION_AREA_GLOBAL) {
        const float3 white = {1.0f, 1.0f, 1.0f};
        const float3 zero_v = float3(0.0f);
        /* This functions sets its own drawing space in order to draw the simulation limits when
         * the cursor is active. When used here, this cursor overlay is already in cursor space, so
         * its position and normal should be set to 0. */
        cloth::simulation_limits_draw(
            pcontext.pos, brush, zero_v, zero_v, pcontext.radius, 1.0f, white, 0.25f);
      }
      break;
    case SCULPT_BRUSH_TYPE_LAYER:
      layer_brush_height_preview_draw(pcontext.pos,
                                      brush,
                                      pcontext.radius,
                                      1.0f,
                                      pcontext.outline_col,
                                      pcontext.outline_alpha);
      break;
    default:
      break;
  }
}

void mesh_cursor_inactive_draw(PaintCursorContext &pcontext)
{
  PRF_scope(ProfileCategory::Draw);
#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT's frame writes the mesh's depth for the next frame's falloff gradient when asked
   * (#falloff_surface_draw reads it there). */
  const bool depth_wanted = sharit_cursor_look(pcontext) &&
                            !BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode) &&
                            pcontext.mode == PaintMode::Sculpt && pcontext.is_brush_active;
  draw::sharit_frame::depth_wanted_set(depth_wanted);
  if (SHARIT_DEV_SWITCH("sharit_cursor_log_")) {
    char line[128];
    snprintf(line,
             sizeof(line),
             "cursor inactive draw: depth_wanted %d over_mesh %d",
             int(depth_wanted),
             int(pcontext.is_cursor_over_mesh));
    bke::pbvh::sculpt_debug_log(line);
  }
#endif
  if (!pcontext.is_cursor_over_mesh) {
    inactive_cursor_draw(pcontext);
    return;
  }

  BLI_assert(pcontext.vc.obact);
  Object &active_object = *pcontext.vc.obact;
  object_space_radius_update(pcontext);

  vert_random_access_ensure(active_object);

  /* Setup drawing. */
  wmViewport(&pcontext.region->winrct);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* Native iOS interface: the falloff gradient on the surface, under the dot and the ring. */
  if (sharit_cursor_look(pcontext) &&
      !BKE_brush_has_cube_tip(pcontext.brush, pcontext.mode) && pcontext.mode == PaintMode::Sculpt &&
      pcontext.is_brush_active)
  {
    falloff_surface_draw(pcontext, pcontext.location, pcontext.radius, pcontext.normal);
  }
#endif

  /* Drawing of Cursor overlays in 2D screen space. */
  screen_space_overlays_draw(pcontext);

  /* Setup 3D perspective drawing. */
  GPU_matrix_push_projection();
  ED_view3d_draw_setup_view(pcontext.wm,
                            pcontext.win,
                            pcontext.depsgraph,
                            pcontext.scene,
                            pcontext.region,
                            pcontext.vc.v3d,
                            nullptr,
                            nullptr,
                            nullptr);

  GPU_matrix_push();
  GPU_matrix_mul(active_object.object_to_world().ptr());

  /* Drawing Cursor overlays in 3D object space. */
  object_space_overlays_draw(pcontext);

  GPU_matrix_pop();

  /* Drawing Cursor overlays in Paint Cursor space (as additional info on top of the brush cursor)
   */
  GPU_matrix_push();
  cursor_space_drawing_setup(pcontext);
  cursor_space_overlays_draw(pcontext);

  GPU_matrix_pop();

  /* Reset drawing. */
  GPU_matrix_pop_projection();
  wmWindowViewport(pcontext.win);
}

}  // namespace blender::ed::sculpt_paint

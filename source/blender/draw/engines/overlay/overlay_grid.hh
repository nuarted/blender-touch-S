/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup overlay
 */

#pragma once

#include "DEG_depsgraph_query.hh"

#include "DNA_camera_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "BLI_math_color_c.hh"
#include "BLI_math_vector.hh"

#include "ED_image.hh"
#include "ED_view3d.hh"
#include "GPU_texture.hh"

#include "draw_shader_shared.hh"
#include "overlay_base.hh"

namespace blender::draw::overlay {

/**
 * Draw 2D or 3D grid as well at global X, Y and Z axes.
 */
class Grid : Overlay {
 private:
  /* Shader data */
  PassSimple grid_ps_ = {"grid_ps_"};
  UniformBuffer<OVERLAY_GridData> grid_ubo_;
  StorageVectorBuffer<float4> tile_pos_buf_;

  /* Config data */
  int grid_flag_ = 0;
  int axis_flag_ = 0;
  uint num_iters_ = 0;

 public:
  /**
   * SHARiT's own frame (F2, `sharit_sculpt/sharit_frame_grid.cc`): this grid's data and flags for
   * \a state, as #begin_sync computes them, without a pass. False: no grid or axis to draw.
   */
  bool sharit_frame_setup(const State &state,
                          OVERLAY_GridData &r_data,
                          int &r_grid_flag,
                          int &r_axis_flag)
  {
    if (!init(state)) {
      return false;
    }
    r_data = grid_ubo_;
    r_grid_flag = grid_flag_;
    r_axis_flag = axis_flag_;
    return true;
  }

  void begin_sync(Resources &res, const State &state) final
  {
    enabled_ = init(state);
    if (!enabled_) {
      grid_ps_.init();
      return;
    }

    DRWState ps_draw_state = DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_ALPHA;

    grid_ps_.init();
    grid_ps_.bind_ubo(OVERLAY_GLOBALS_SLOT, &res.globals_buf);
    grid_ps_.bind_ubo(DRW_CLIPPING_UBO_SLOT, &res.clip_planes_buf);
    grid_ps_.state_set(ps_draw_state);

    /* Background quad draw in UV/Image editor. */
    if (state.is_space_image()) {
      float3 tile_scale(grid_ubo_.clip_rect.x, grid_ubo_.clip_rect.y, 0.0f);
      const float4 color_back = math::interpolate(
          res.theme.colors.background, res.theme.colors.grid, 0.5f);

      auto &sub = grid_ps_.sub("grid_background");
      sub.shader_set(res.shaders->grid_background.get());
      sub.state_set(ps_draw_state | DRW_STATE_DEPTH_LESS_EQUAL);
      sub.push_constant("ucolor", color_back);
      sub.push_constant("tile_scale", tile_scale);
      sub.draw(res.shapes.quad_solid.get());
    }

    /* Grid and axis line draws. */
    {
      const uint axis_vertex_count = 6;
      const uint grid_vertex_count = 4 * OVERLAY_GRID_STEPS_DRAW * grid_ubo_.num_lines;
      const auto grid_draw_state = ps_draw_state | DRW_STATE_DEPTH_LESS_EQUAL |
                                   DRW_STATE_BLEND_ADD;
      /* SHARiT sculpt renderer frames (`sharit_grid_direct`): straight into the output,
       * alpha-blended as the line buffers' resolve composites them, in one iteration whose
       * shader combines the others' alpha (`GRID_SMOOTH`). It writes depth as iteration 0 does. */
      const auto direct_draw_state = DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_ALPHA |
                                     DRW_STATE_DEPTH_LESS_EQUAL | DRW_STATE_WRITE_DEPTH;

      auto &sub = grid_ps_.sub("grid");
      /* SHARiT sculpt renderer frames: lines as quads with their own soft edges. */
      const bool smooth_quads = state.sharit_grid_direct;
      sub.shader_set(smooth_quads ? res.shaders->grid_smooth.get() : res.shaders->grid.get());
      if (smooth_quads) {
        sub.push_constant("do_smooth_lines",
                          (U.gpu_flag & USER_GPU_FLAG_OVERLAY_SMOOTH_WIRE) != 0);
      }
      sub.state_set(grid_draw_state);
      sub.bind_ubo("grid_buf", &grid_ubo_);

      const int iter_count = smooth_quads ? 1 : int(num_iters_);
      for (int grid_iter = 0; grid_iter < iter_count; grid_iter++) {
        /* NOTE(not_mark): Only the first iteration draws to depth as a workaround for
         * clipping with the mesh edit overlay while it's drawn after (See #154540). */
        if (smooth_quads) {
          sub.state_set(direct_draw_state);
        }
        else if (grid_iter == 0) {
          sub.state_set(grid_draw_state | DRW_STATE_WRITE_DEPTH);
        }
        else {
          sub.state_set(grid_draw_state);
        }

        sub.push_constant("grid_iter", grid_iter);
        /* Smooth quads: six vertices per line instead of two. */
        const GPUPrimType prim = smooth_quads ? GPUPrimType::GPU_PRIM_TRIS :
                                                GPUPrimType::GPU_PRIM_LINES;
        const uint vertex_factor = smooth_quads ? 3 : 1;
        if (axis_flag_) {
          sub.push_constant("grid_flag", &axis_flag_);
          sub.draw_procedural(prim, -1, axis_vertex_count * vertex_factor, 0);
        }
        if (grid_flag_) {
          sub.push_constant("grid_flag", &grid_flag_);
          sub.draw_procedural(prim, -1, grid_vertex_count * vertex_factor, 0);
        }
      }
    }

    /* Outline draw in UV/Image editors. */
    if (state.is_space_image()) {
      float4 theme_color;
      ui::theme::get_color_shade_4fv(TH_BACK, 60, theme_color);
      srgb_to_linearrgb_v4(theme_color, theme_color);

      auto &sub = grid_ps_.sub("wire_border");
      sub.shader_set(res.shaders->grid_image.get());
      sub.push_constant("ucolor", theme_color);
      sub.bind_ssbo("tile_pos_buf", &tile_pos_buf_);
      sub.draw(res.shapes.quad_wire.get(), tile_pos_buf_.size());
    }
  }

  void draw_line(Framebuffer &framebuffer, Manager &manager, View &view) final
  {
    if (!enabled_) {
      return;
    }

    grid_ubo_.push_update();
    GPU_framebuffer_bind(framebuffer);
    manager.submit(grid_ps_, view);
  }

 private:
  bool init(const State &state)
  {
    /* Set config flags to default values. */
    grid_flag_ = axis_flag_ = 0;

    if (state.hide_overlays) {
      return false;
    }

    if (state.is_space_v3d()) {
      return init_v3d(state);
    }
    if (state.is_space_image()) {
      return init_space_image(state);
    }
    /* Grid is currently unsupported in SPACE_NODE and such. */
    return false;
  }

  bool init_space_image(const State &state)
  {
    const View2D *v2d = &state.region->v2d;
    SpaceImage *sima = (SpaceImage *)state.space_data;

    /* Grid is currently visible in UV and Image editors, if enabled. */
    const bool show_grid = bool(sima->overlay.flag & SI_OVERLAY_SHOW_GRID_BACKGROUND);
    if (!show_grid) {
      return false;
    }

    /* Configure grid flags s.t. GRID_OVER_IMAGE is taken into account. */
    grid_flag_ = SHOW_GRID | GRID_SIMA;
    if (sima->flag & SI_GRID_OVER_IMAGE) {
      grid_flag_ |= GRID_OVER_IMAGE;
    }

    /* Query grid step/level scaling; these can differ per axis. */
    std::array<float, SI_GRID_STEPS_LEN> steps_x, steps_y;
    ED_space_image_grid_steps(sima, steps_x.data(), steps_y.data(), SI_GRID_STEPS_LEN);
    for (int i : IndexRange(SI_GRID_STEPS_LEN)) {
      /* NOTE(not_mark): grid steps data appears to be flipped on X/Y. */
      grid_ubo_.steps[i].x = steps_x[i];
      grid_ubo_.steps[i].y = grid_ubo_.steps[i].z = steps_y[i];
    }

    /* Clip rectangle can be specified in UV editor view. */
    grid_ubo_.clip_rect.x = float(sima->tile_grid_shape[0]);
    grid_ubo_.clip_rect.y = float(sima->tile_grid_shape[1]);
    /* Outline draws lines around tile grid */
    tile_pos_buf_.clear();
    for (const int x : IndexRange(sima->tile_grid_shape[0])) {
      for (const int y : IndexRange(sima->tile_grid_shape[1])) {
        tile_pos_buf_.append(float4(x, y, 0.0f, 0.0f));
      }
    }
    tile_pos_buf_.push_update();

    /* Align the grid to the camera center. */
    grid_ubo_.offset.x = 0.5f * (v2d->cur.xmax + v2d->cur.xmin);
    grid_ubo_.offset.y = 0.5f * (v2d->cur.ymax + v2d->cur.ymin);
    /* Restrict center to the clip rect. */
    grid_ubo_.offset = math::clamp(grid_ubo_.offset, float2(0.0f), grid_ubo_.clip_rect);

    /* Query grid image zoom level. Then find the lowest relevant grid level + fractional. */
    float dist = ED_space_image_zoom_level(v2d, SI_GRID_STEPS_LEN) * 4.0f;
    for (int i : IndexRange(SI_GRID_STEPS_LEN + 1)) {
      float prev = (i > 0) ? std::min(grid_ubo_.steps[i - 1].x, grid_ubo_.steps[i - 1].y) : 0.0f;
      float curr = (i < OVERLAY_GRID_STEPS_LEN) ?
                       std::min(grid_ubo_.steps[i].x, grid_ubo_.steps[i].y) :
                       std::numeric_limits<float>::infinity();
      if (curr >= dist || i == OVERLAY_GRID_STEPS_LEN) {
        grid_ubo_.level = static_cast<float>(i) + safe_divide(dist - prev, curr - prev);
        break;
      }
    }

    /* Determine the practical size of the viewport in line steps. */
    const uint lowest_level = std::min(uint(grid_ubo_.level), uint(OVERLAY_GRID_STEPS_LEN - 1));
    const float2 lowest_step = grid_ubo_.steps[lowest_level].xy();
    float2 viewport_size = float2((v2d->cur.xmax - v2d->cur.xmin),
                                  (v2d->cur.ymax - v2d->cur.ymin));
    viewport_size = math::min(viewport_size, grid_ubo_.clip_rect);

    /* We limit to 8192 lines per axis. This hits the current maximum framebuffer size on
     * the VK roadmap. In addition, lines are faded when they are 2-4 pixels apart. */
    const float viewport_extent = math::reduce_max(viewport_size);
    uint max_lines_x = 2u * uint(ceilf(viewport_extent / lowest_step.x)) + 1u;
    uint max_lines_y = 2u * uint(ceilf(viewport_extent / lowest_step.y)) + 1u;
    grid_ubo_.num_lines = std::min(std::max(max_lines_x, max_lines_y), 8192u);
    num_iters_ = 1u;

    return true;
  }

  bool init_v3d(const State &state)
  {
    /* Query different options from overlay state */
    const bool show_axis_x = (state.v3d_gridflag & V3D_SHOW_X) != 0;
    const bool show_axis_y = (state.v3d_gridflag & V3D_SHOW_Y) != 0;
    const bool show_axis_z = (state.v3d_gridflag & V3D_SHOW_Z) != 0;
    const bool show_persp = (state.v3d_gridflag & V3D_SHOW_FLOOR) != 0;
    const bool show_ortho = (state.v3d_gridflag & V3D_SHOW_ORTHO_GRID) != 0;

    if (!(show_axis_x || show_axis_y || show_axis_z || show_persp || show_ortho)) {
      return false;
    }

    const View3D *v3d = state.v3d;
    const RegionView3D *rv3d = state.rv3d;

    /* Set `grid_flag_` dependent on view configuration. */
    if (rv3d->is_persp || rv3d->view == RV3D_VIEW_USER) {
      /* Perspective/orthographic; set selected axes and plane (floor = XY) bits. */
      axis_flag_ |= (show_axis_x ? AXIS_X : OVERLAY_GridBits(0));
      axis_flag_ |= (show_axis_y ? AXIS_Y : OVERLAY_GridBits(0));
      axis_flag_ |= (show_axis_z ? AXIS_Z : OVERLAY_GridBits(0));
      grid_flag_ |= (show_persp ? PLANE_XY : OVERLAY_GridBits(0));

      /* If any options were set, set SHOW_AXES/SHOW_GRID. */
      axis_flag_ |= (axis_flag_ ? SHOW_AXES : OVERLAY_GridBits(0));
      grid_flag_ |= (grid_flag_ ? SHOW_GRID : OVERLAY_GridBits(0));

      /* Axes are passed to the grid flag for correct occlusion. */
      if (grid_flag_) {
        grid_flag_ |= (show_axis_x ? AXIS_X : OVERLAY_GridBits(0));
        grid_flag_ |= (show_axis_y ? AXIS_Y : OVERLAY_GridBits(0));
        grid_flag_ |= (show_axis_z ? AXIS_Z : OVERLAY_GridBits(0));
      }
    }
    else {
      /* Fixed plane orthographic: set axis/plane bits dependent on the view
       * (top, right, left, etc.) that is selected. */
      if (ELEM(rv3d->view, RV3D_VIEW_RIGHT, RV3D_VIEW_LEFT)) {
        axis_flag_ = (show_axis_y ? (AXIS_Y | GRID_ALIGNED) : OVERLAY_GridBits(0)) |
                     (show_axis_z ? (AXIS_Z | GRID_ALIGNED) : OVERLAY_GridBits(0));
        grid_flag_ = (show_ortho ? (PLANE_YZ | GRID_ALIGNED) : OVERLAY_GridBits(0));
      }
      else if (ELEM(rv3d->view, RV3D_VIEW_TOP, RV3D_VIEW_BOTTOM)) {
        axis_flag_ = (show_axis_x ? (AXIS_X | GRID_ALIGNED) : OVERLAY_GridBits(0)) |
                     (show_axis_y ? (AXIS_Y | GRID_ALIGNED) : OVERLAY_GridBits(0));
        grid_flag_ = (show_ortho ? (PLANE_XY | GRID_ALIGNED) : OVERLAY_GridBits(0));
      }
      else if (ELEM(rv3d->view, RV3D_VIEW_FRONT, RV3D_VIEW_BACK)) {
        axis_flag_ = (show_axis_x ? (AXIS_X | GRID_ALIGNED) : OVERLAY_GridBits(0)) |
                     (show_axis_z ? (AXIS_Z | GRID_ALIGNED) : OVERLAY_GridBits(0));
        grid_flag_ = (show_ortho ? (PLANE_XZ | GRID_ALIGNED) : OVERLAY_GridBits(0));
      }

      /* If any axes are set, set SHOW_AXES. If `grid` is toggled, set SHOW_GRID.
       * We also set `GRID_BEHIND_GEOMETRY` for fixed plane views, to place it on
       * the far plane. */
      axis_flag_ |= (axis_flag_ ? (SHOW_AXES | GRID_BEHIND_GEOMETRY) : OVERLAY_GridBits(0));
      grid_flag_ |= (grid_flag_ ? (SHOW_GRID | GRID_BEHIND_GEOMETRY) : OVERLAY_GridBits(0));

      /* Axes are passed to the grid flag for correct occlusion. */
      if (grid_flag_) {
        grid_flag_ |= (show_axis_x ? AXIS_X : OVERLAY_GridBits(0));
        grid_flag_ |= (show_axis_y ? AXIS_Y : OVERLAY_GridBits(0));
        grid_flag_ |= (show_axis_z ? AXIS_Z : OVERLAY_GridBits(0));
      }
    }

    /* Disable grid rendering when no axis or grid is enabled. */
    if (grid_flag_ == 0 && axis_flag_ == 0) {
      return false;
    }

    /* Query grid scales from unit/scaling; this range suffices for user-visible levels. */
    Array<float, SI_GRID_STEPS_LEN> steps(SI_GRID_STEPS_LEN);
    ED_view3d_grid_steps(state.scene, v3d, rv3d, steps.data());
    for (int i : IndexRange(SI_GRID_STEPS_LEN)) {
      /* If the current level is not specified, or the same size as the previous level,
       * we apply a 10x scale to the previous level and use that. */
      if (i > 0 && (steps[i] == 0.0f || steps[i] == steps[i - 1])) {
        grid_ubo_.steps[i] = grid_ubo_.steps[i - 1] * 10.0f;
      }
      else {
        grid_ubo_.steps[i] = float4(steps[i]);
      }
    }

    /* Camera parameters. */
    float3 drw_view_position = rv3d->viewinv[3], drw_view_forward = rv3d->viewinv[2];

    /* Compute distance to a relevant floor point-of-interest from the camera. The grid translates
     * with this point and is only drawn around it. */
    float dist;
    if (rv3d->is_persp) {
      /* Scale depends on distance to a point on the floor plane; we interpolate between the
       * point viewed by the camera and the point directly below it, dependent on azimuth. */
      dist = interpolate(abs(drw_view_position.z / drw_view_forward.z),
                         abs(drw_view_position.z),
                         1.0f - abs(drw_view_forward.z));
    }
    else if (bool(grid_flag_ & GRID_ALIGNED) || bool(axis_flag_ & GRID_ALIGNED)) {
      /* #155497: use the same zoom-derived distance as `ED_view3d_grid_view_scale()` for
       * axis-aligned orthographic views. */
      dist = 10.0f * 12.0f / (state.region->sizex * rv3d->winmat[0][0]);
      /* Keep the selected level from going below the smallest available grid step. */
      const float min_step = std::min(grid_ubo_.steps[0].x, grid_ubo_.steps[0].y);
      dist = std::max(dist, min_step);
    }
    else {
      /* Scale is simply specified by orthographic view. */
      dist = rv3d->dist;
    }

    /* Extract 2D grid offset for moving grid "with the camera" on the floor plane. */
    if (ELEM(rv3d->view, RV3D_VIEW_RIGHT, RV3D_VIEW_LEFT)) {
      grid_ubo_.offset = drw_view_position.yz();
    }
    else if (ELEM(rv3d->view, RV3D_VIEW_TOP, RV3D_VIEW_BOTTOM)) {
      grid_ubo_.offset = drw_view_position.xy();
    }
    else if (ELEM(rv3d->view, RV3D_VIEW_FRONT, RV3D_VIEW_BACK)) {
      grid_ubo_.offset = float2(drw_view_position.x, drw_view_position.z);
    }
    else if (rv3d->is_persp) {
      float3 camera_offs = drw_view_position - dist * drw_view_forward;
      grid_ubo_.offset = camera_offs.xy();
    }
    else { /* Orthographic. */
      const float forward_z = drw_view_forward.z;
      constexpr float eps = 1e-6f;
      if (abs(forward_z) > eps) {
        /* Center the grid on the intersection of the orthographic view ray with the XY plane. */
        float3 camera_offs = drw_view_position -
                             drw_view_forward * safe_divide(drw_view_position.z, forward_z);
        grid_ubo_.offset = camera_offs.xy();
      }
      else {
        grid_ubo_.offset = drw_view_position.xy();
      }
    }

    /* Find the lowest relevant grid level for the above distance. */
    for (int i : IndexRange(SI_GRID_STEPS_LEN)) {
      float curr = std::min(grid_ubo_.steps[i].x, grid_ubo_.steps[i].y);
      float next = (i < SI_GRID_STEPS_LEN - 1) ?
                       std::min(grid_ubo_.steps[i + 1].x, grid_ubo_.steps[i + 1].y) :
                       curr * 10.0f;
      if (next >= dist || i == OVERLAY_GRID_STEPS_LEN - 1) {
        grid_ubo_.level = static_cast<float>(i) + safe_divide(dist - curr, next - curr);
        break;
      }
    }

    /* Set clipping rectangle for lines, dependent on camera/viewport. */
    /* TODO(not_mark): use for finite grid clipping. */
    if (rv3d->persp == RV3D_CAMOB && v3d->camera && v3d->camera->type == OB_CAMERA) {
      Object *camera_object = DEG_get_evaluated(state.depsgraph, v3d->camera);
      /* Only set the GRID_CAMERA flag when the grid/axis is being drawn. Otherwise this could lead
       * to an out of bound access in the shader. */
      if (grid_flag_) {
        grid_flag_ |= GRID_CAMERA;
      }
      if (axis_flag_) {
        axis_flag_ |= GRID_CAMERA;
      }

      float clip_dist = ((Camera *)(camera_object->data))->clip_end;
      grid_ubo_.clip_rect = float2(clip_dist);
    }
    else {
      bool use_clip_end = rv3d->is_persp ||
                          ((v3d->flag & (V3D_XR_SESSION_SURFACE | V3D_XR_SESSION_MIRROR)) != 0);
      grid_ubo_.clip_rect = use_clip_end ? float2(v3d->clip_end) :
                                           float2(std::max(4.0f / rv3d->winmat[0][0],
                                                           4.0f / rv3d->winmat[1][1]));
    }

    /* This suffices for most cases, and in others we fade to hide it. */
    if (rv3d->is_persp) {
      /* In perspective views, we draw a fixed number of lines, but draw them N times
       * at different Z to mitigate flickering. */
      grid_ubo_.num_lines = 151u;
      num_iters_ = OVERLAY_GRID_ITER_LEN;
    }
    else if ((grid_flag_ & GRID_ALIGNED) != 0) {
      /* Determine the practical size of the viewport in line steps. */
      const uint lowest_level = std::min(uint(grid_ubo_.level), uint(OVERLAY_GRID_STEPS_LEN - 1));
      const float2 lowest_step = grid_ubo_.steps[lowest_level].xy();
      float2 viewport_size = float2(1.0f / rv3d->winmat[0][0], 1.0f / rv3d->winmat[1][1]);

      /* We limit to 8192 lines per axis. This hits the current maximum framebuffer size on
       * the VK roadmap. In addition, lines are faded when they are 2-4 pixels apart. */
      uint max_lines_x = 2u * uint(ceilf(viewport_size.x / lowest_step.x)) + 1u;
      uint max_lines_y = 2u * uint(ceilf(viewport_size.y / lowest_step.y)) + 1u;
      grid_ubo_.num_lines = std::min(std::max(max_lines_x, max_lines_y), 8192u);
      num_iters_ = 1u;
    }
    else {
      /* In other orthographic views, we draw a fixed number of lines. */
      grid_ubo_.num_lines = 301u;
      num_iters_ = 1;
    }

    return true;
  }
};
}  // namespace blender::draw::overlay

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame (F2 step 5): the grid in the frame's overlay layer. See
 * `sharit_frame_grid.hh`.
 */

#include "BLI_math_color_c.hh"
#include "BLI_math_vector.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"

#include "UI_resources.hh"

#include "../overlay/overlay_private.hh"

#include "../overlay/overlay_grid.hh"

#include "sharit_frame_grid.hh"

namespace blender::draw::sharit_frame {

struct FrameGrid::Impl {
  overlay::Grid grid;
  UniformBuffer<OVERLAY_GridData> grid_ubo;
  UniformBuffer<::UniformData> globals;
  int grid_flag = 0;
  int axis_flag = 0;
  bool smooth_lines = false;
};

FrameGrid::FrameGrid() : impl_(new Impl()) {}

FrameGrid::~FrameGrid()
{
  delete impl_;
}

/**
 * The theme values `overlay_grid_next` reads, as `overlay::Resources::update_theme_settings`
 * computes them: the grid, emphasis and axis colors (scene linear), the pixel size, the pixel
 * fraction and the viewport size. The rest of the block stays zero (unread).
 */
static void globals_fill(::UniformData &gb,
                         const RegionView3D *rv3d,
                         const float2 &target_size)
{
  gb = {};
  float4 background;
  ui::theme::get_color_4fv(TH_BACK, background);
  ui::theme::get_color_shade_4fv(TH_GRID, 10, gb.colors.grid);
  /* Emphasize division lines lighter instead of darker, if background is darker than grid. */
  const bool is_bg_darker = math::reduce_add(gb.colors.grid.xyz()) + 0.12f >
                            math::reduce_add(background.xyz());
  ui::theme::get_color_shade_4fv(
      rv3d ? TH_GRID_MAJOR : TH_GRID, is_bg_darker ? 20 : -10, gb.colors.grid_emphasis);
  const bTheme *btheme = ui::theme::theme_get();
  const float grid_axis_brightness = btheme->space_view3d.grid_axis_brightness;
  const int grid_axis_offset_i = int((grid_axis_brightness * 2.0f - 1.0f) * 255.0f);
  ui::theme::get_color_blend_shade_4fv(
      TH_GRID, TH_AXIS_X, 0.85, grid_axis_offset_i, gb.colors.grid_axis_x);
  ui::theme::get_color_blend_shade_4fv(
      TH_GRID, TH_AXIS_Y, 0.85, grid_axis_offset_i, gb.colors.grid_axis_y);
  ui::theme::get_color_blend_shade_4fv(
      TH_GRID, TH_AXIS_Z, 0.85, grid_axis_offset_i, gb.colors.grid_axis_z);
  for (float4 *color : {&gb.colors.grid,
                        &gb.colors.grid_emphasis,
                        &gb.colors.grid_axis_x,
                        &gb.colors.grid_axis_y,
                        &gb.colors.grid_axis_z})
  {
    srgb_to_linearrgb_v4(&color->x, &color->x);
  }
  gb.sizes.pixel = U.pixelsize;
  gb.pixel_fac = rv3d ? rv3d->pixsize : 1.0f;
  gb.size_viewport = target_size;
  gb.size_viewport_inv = 1.0f / target_size;
}

bool FrameGrid::sync(PassSimple &ps,
                     gpu::Shader *shader,
                     const Depsgraph *depsgraph,
                     const Scene *scene,
                     const View3D *v3d,
                     const ARegion *region,
                     const RegionView3D *rv3d,
                     const float2 &target_size)
{
  Impl &d = *impl_;
  if (v3d == nullptr || rv3d == nullptr) {
    return false;
  }
  /* What #overlay::Grid::init_v3d reads from the Overlay engine's state. */
  overlay::State state;
  state.depsgraph = const_cast<Depsgraph *>(depsgraph);
  state.scene = scene;
  state.v3d = v3d;
  state.region = region;
  state.rv3d = rv3d;
  state.space_type = SPACE_VIEW3D;
  state.hide_overlays = (v3d->flag2 & V3D_HIDE_OVERLAYS) != 0;
  state.v3d_gridflag = v3d->gridflag;
  OVERLAY_GridData data;
  if (!d.grid.sharit_frame_setup(state, data, d.grid_flag, d.axis_flag)) {
    return false;
  }
  static_cast<OVERLAY_GridData &>(d.grid_ubo) = data;
  d.grid_ubo.push_update();
  globals_fill(d.globals, rv3d, target_size);
  d.globals.push_update();

  /* As `overlay::Grid::begin_sync` for the sculpt renderer's frames (`sharit_grid_direct`): one
   * iteration of quads with their own soft edges, alpha-blended, writing depth. */
  ps.shader_set(shader);
  ps.state_set(DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_ALPHA | DRW_STATE_DEPTH_LESS_EQUAL |
               DRW_STATE_WRITE_DEPTH);
  ps.bind_ubo(OVERLAY_GLOBALS_SLOT, &d.globals);
  ps.bind_ubo("grid_buf", &d.grid_ubo);
  d.smooth_lines = (U.gpu_flag & USER_GPU_FLAG_OVERLAY_SMOOTH_WIRE) != 0;
  ps.push_constant("do_smooth_lines", d.smooth_lines);
  ps.push_constant("grid_iter", 0);
  const uint axis_vertex_count = 6;
  const uint grid_vertex_count = 4 * OVERLAY_GRID_STEPS_DRAW * data.num_lines;
  /* Six vertices per line (two triangles) instead of two. */
  if (d.axis_flag) {
    ps.push_constant("grid_flag", &d.axis_flag);
    ps.draw_procedural(GPU_PRIM_TRIS, -1, axis_vertex_count * 3, 0);
  }
  if (d.grid_flag) {
    ps.push_constant("grid_flag", &d.grid_flag);
    ps.draw_procedural(GPU_PRIM_TRIS, -1, grid_vertex_count * 3, 0);
  }
  return true;
}

uint64_t FrameGrid::state_hash() const
{
  const Impl &d = *impl_;
  uint64_t hash = 1469598103934665603ull;
  const auto mix = [&](const void *data, const size_t len) {
    const uint8_t *bytes = static_cast<const uint8_t *>(data);
    for (size_t i = 0; i < len; i++) {
      hash = (hash ^ bytes[i]) * 1099511628211ull;
    }
  };
  /* The buffers' own copies of the shader's blocks (explicitly padded, so every byte is set). */
  const OVERLAY_GridData &grid = d.grid_ubo;
  const ::UniformData &globals = d.globals;
  mix(&grid, sizeof(grid));
  mix(&globals, sizeof(globals));
  const int flags[3] = {d.grid_flag, d.axis_flag, int(d.smooth_lines)};
  mix(flags, sizeof(flags));
  return hash;
}

}  // namespace blender::draw::sharit_frame

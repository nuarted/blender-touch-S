/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup overlay
 */

#pragma once

#include "DNA_world_types.h"

#include "draw_cache.hh"

#include "overlay_base.hh"

namespace blender::draw::overlay {

/**
 * Draw background color .
 */
class Background : Overlay {
 private:
  PassSimple bg_ps_ = {"Background"};
  /** iPad: the same fill for the freshly cleared output, written without blending. */
  PassSimple bg_cleared_ps_ = {"Background on cleared output"};
  PassSimple bg_vignette_ps_ = {"Background Vignette"};

  gpu::FrameBuffer *framebuffer_ref_ = nullptr;

  /* Padded bbox vertices. */
  UniformArrayBuffer<float4, 8> bbox_;

  /** iPad: the fill can be done by the resolve pass (`AntiAliasing::draw_output_bg`). */
  bool mergeable_ = false;
  int merge_bg_type_ = 0;
  float4 merge_color_override_ = float4(0.0f);

 public:
  /**
   * The fill is a plain solid, gradient or radial background on the cleared output (no clipping
   * box, no vignette, not a node or image editor): the resolve pass can draw it too.
   */
  bool mergeable(int &r_bg_type, float4 &r_color_override) const
  {
    r_bg_type = merge_bg_type_;
    r_color_override = merge_color_override_;
    return mergeable_;
  }

  void begin_sync(Resources &res, const State &state) final
  {
    DRWState pass_state = DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_BACKGROUND;
    float4 color_override(0.0f, 0.0f, 0.0f, 0.0f);
    int background_type;

    if (state.is_viewport_image_render && !state.draw_background) {
      background_type = BG_SOLID;
      color_override[3] = 1.0f;
    }
    else if (state.is_space_image()) {
      background_type = BG_SOLID_CHECKER;
    }
    else if (state.is_space_node()) {
      background_type = BG_MASK;
      pass_state = DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_MUL;
    }
    else if (!state.draw_background) {
      background_type = BG_CHECKER;
    }
    else if (state.v3d->shading.background_type == V3D_SHADING_BACKGROUND_WORLD &&
             state.v3d->shading.type <= OB_SOLID && state.scene->world)
    {
      background_type = BG_SOLID;
      /* TODO(fclem): this is a scene referred linear color. we should convert
       * it to display linear here. */
      color_override = float4(UNPACK3(&state.scene->world->horr), 1.0f);
    }
    else if (state.v3d->shading.background_type == V3D_SHADING_BACKGROUND_VIEWPORT &&
             state.v3d->shading.type <= OB_SOLID)
    {
      background_type = BG_SOLID;
      color_override = float4(UNPACK3(state.v3d->shading.background_color), 1.0f);
    }
    else {
      switch (ui::theme::get_value(TH_BACKGROUND_TYPE)) {
        case TH_BACKGROUND_GRADIENT_LINEAR:
          background_type = BG_GRADIENT;
          break;
        case TH_BACKGROUND_GRADIENT_RADIAL:
          background_type = BG_RADIAL;
          break;
        default:
        case TH_BACKGROUND_SINGLE_COLOR:
          background_type = BG_SOLID;
          break;
      }
    }

    mergeable_ = pass_state == (DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_BACKGROUND) &&
                 ELEM(background_type, BG_SOLID, BG_GRADIENT, BG_RADIAL) &&
                 !((state.clipping_plane_count != 0) && state.rv3d && state.rv3d->clipbb) &&
                 !state.vignette_enabled && state.is_space_v3d();
    merge_bg_type_ = background_type;
    merge_color_override_ = color_override;
    if (mergeable_) {
      /* Blending onto the cleared output gives the fill's color with alpha 0: written directly
       * instead (no read of the output, no depth read). */
      bg_cleared_ps_.init();
      bg_cleared_ps_.framebuffer_set(&framebuffer_ref_);
      bg_cleared_ps_.state_set(DRW_STATE_WRITE_COLOR);
      bg_cleared_ps_.shader_set(res.shaders->background_fill_cleared.get());
      bg_cleared_ps_.bind_ubo(OVERLAY_GLOBALS_SLOT, &res.globals_buf);
      bg_cleared_ps_.bind_ubo(DRW_CLIPPING_UBO_SLOT, &res.clip_planes_buf);
      bg_cleared_ps_.bind_texture("color_buffer", &res.color_render_tx);
      bg_cleared_ps_.bind_texture("depth_buffer", &res.depth_tx);
      bg_cleared_ps_.push_constant("color_override", color_override);
      bg_cleared_ps_.push_constant("bg_type", background_type);
      bg_cleared_ps_.push_constant("vignette_enabled", false);
      bg_cleared_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);
    }

    bg_ps_.init();
    bg_ps_.framebuffer_set(&framebuffer_ref_);

    if ((state.clipping_plane_count != 0) && (state.rv3d) && (state.rv3d->clipbb)) {
      for (int i : IndexRange(8)) {
        bbox_[i] = float4(float3(state.rv3d->clipbb->vec[i]), 1.0f);
      }
      bbox_.push_update();

      bg_ps_.state_set(DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_ALPHA | DRW_STATE_CULL_BACK);
      bg_ps_.shader_set(res.shaders->background_clip_bound.get());
      bg_ps_.bind_ubo("boundbox", &bbox_);
      bg_ps_.push_constant("ucolor", res.theme.colors.clipping_border);
      bg_ps_.draw(res.shapes.cube_solid.get());
    }

    bg_ps_.state_set(pass_state);
    bg_ps_.shader_set(res.shaders->background_fill.get());
    bg_ps_.bind_ubo(OVERLAY_GLOBALS_SLOT, &res.globals_buf);
    bg_ps_.bind_ubo(DRW_CLIPPING_UBO_SLOT, &res.clip_planes_buf);
    bg_ps_.bind_texture("color_buffer", &res.color_render_tx);
    bg_ps_.bind_texture("depth_buffer", &res.depth_tx);
    bg_ps_.push_constant("color_override", color_override);
    bg_ps_.push_constant("bg_type", background_type);
    bg_ps_.push_constant("vignette_enabled", false);
    bg_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);

    if (state.vignette_enabled) {
      const float vignette_aperture = state.v3d ? state.v3d->xr_vignette_aperture : 1.0f;

      bg_vignette_ps_.init();
      bg_vignette_ps_.framebuffer_set(&framebuffer_ref_);

      bg_vignette_ps_.state_set(DRW_STATE_WRITE_COLOR | DRW_STATE_BLEND_ALPHA);
      bg_vignette_ps_.shader_set(res.shaders->background_fill.get());
      bg_vignette_ps_.bind_ubo(OVERLAY_GLOBALS_SLOT, &res.globals_buf);
      bg_vignette_ps_.bind_ubo(DRW_CLIPPING_UBO_SLOT, &res.clip_planes_buf);
      bg_vignette_ps_.bind_texture("color_buffer", &res.color_render_tx);
      bg_vignette_ps_.bind_texture("depth_buffer", &res.depth_tx);
      bg_vignette_ps_.push_constant("color_override", color_override);
      bg_vignette_ps_.push_constant("bg_type", background_type);
      bg_vignette_ps_.push_constant("vignette_enabled", true);
      bg_vignette_ps_.push_constant("vignette_aperture", vignette_aperture);
      bg_vignette_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);
    }
  }

  void draw_output(Framebuffer &framebuffer, Manager &manager, View &view) final
  {
    framebuffer_ref_ = framebuffer;
    manager.submit(bg_ps_, view);
  }

  /** #draw_output on the freshly cleared output, when #mergeable. */
  void draw_output_cleared(Framebuffer &framebuffer, Manager &manager, View &view)
  {
    framebuffer_ref_ = framebuffer;
    manager.submit(bg_cleared_ps_, view);
  }

  void draw_vignette(Framebuffer &framebuffer, Manager &manager, View &view)
  {
    framebuffer_ref_ = framebuffer;
    manager.submit(bg_vignette_ps_, view);
  }
};

}  // namespace blender::draw::overlay

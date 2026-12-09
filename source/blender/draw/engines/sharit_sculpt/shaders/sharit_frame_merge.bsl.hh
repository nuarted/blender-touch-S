/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/**
 * SHARiT's own frame (F2): merges the frame's overlay layer (the grid, the sculpt cursor: linear,
 * premultiplied, as the Overlay engine's color texture) into its display values, in the same pass
 * (both read from tile memory). The math is the display shader's overlay merge
 * (`gpu_shader_display_transform_frag.glsl`, `do_overlay_merge` with exponent 1 and an SDR
 * display): display values to display linear with a 2.2 power, blended, back with 1 / 2.2.
 */

#pragma once

#include "gpu_shader_compat.hh"
#include "gpu_shader_fullscreen.bsl.hh"

namespace sharit_frame::merge {

[[vertex]] void vert([[vertex_id]] const int &vert_id, [[position]] float4 &out_pos)
{
  fullscreen_vertex(vert_id, out_pos);
}

struct MergeIn {
  /** The frame's display values (mesh and background). */
  [[subpass_input(0, sampler2D), raster_order_group(0)]] float4 in_display;
  /** The overlay layer, premultiplied. */
  [[subpass_input(1, sampler2D), raster_order_group(0)]] float4 in_overlay;
};

struct FragOut {
  [[frag_color(0)]] float4 color;
};

[[fragment]] void frag([[subpass_in]] const MergeIn &frag_in, [[out]] FragOut &frag_out)
{
  const float4 overlay = frag_in.in_overlay;
  float3 col = frag_in.in_display.rgb;
  /* The sign kept for extended sRGB values, as the display shader does. */
  col = sign(col) * pow(abs(col), float3(2.2f));
  col = col * (1.0f - overlay.a) + overlay.rgb;
  col = sign(col) * pow(abs(col), float3(1.0f / 2.2f));
  frag_out.color = float4(col, 1.0f);
}

PipelineGraphic draw(vert, frag);

}  // namespace sharit_frame::merge

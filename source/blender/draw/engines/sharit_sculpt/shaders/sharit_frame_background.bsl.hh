/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/**
 * SHARiT's own frame (F2): the viewport's background in the same pass as the mesh, drawn after
 * it at the far depth (only the pixels the mesh left), with the Overlay engine's background math
 * (`overlay_background_frag.glsl`: solid, linear or radial gradient, dithered), then written as
 * the drawable's display values the way Blender's path writes overlays: the display shader merges
 * them in display linear and encodes with a 2.2 power (`gpu_shader_display_transform_frag.glsl`),
 * not the sRGB curve the mesh's render pixels get. (Darks differ by up to 8/255 between the two.)
 */

#pragma once

#include "gpu_shader_compat.hh"
#include "gpu_shader_fullscreen.bsl.hh"
#include "gpu_shader_math_constants.bsl.hh"

namespace sharit_frame::background {

[[vertex]] void vert([[vertex_id]] const int &vert_id, [[position]] float4 &out_pos)
{
  fullscreen_vertex(vert_id, out_pos);
}

struct Resources {
  /** 0: solid, 1: linear gradient, 2: radial gradient (`TH_BACKGROUND_TYPE`). */
  [[push_constant]] const int bg_type;
  /** The theme's background and its gradient color, scene-linear (as the Overlay's globals). */
  [[push_constant]] const float3 color_high;
  [[push_constant]] const float3 color_low;
  [[push_constant]] const float2 target_size;
};

struct FragOut {
  [[frag_color(0)]] float4 color;
};

/** The Overlay engine's 4x4 Bayer dither, prepared for 8-bit precision. */
float dither(int2 co)
{
  const float4 row0 = float4(0.0f, 8.0f, 2.0f, 10.0f);
  const float4 row1 = float4(12.0f, 4.0f, 14.0f, 6.0f);
  const float4 row2 = float4(3.0f, 11.0f, 1.0f, 9.0f);
  const float4 row3 = float4(15.0f, 7.0f, 13.0f, 5.0f);
  const float4 row = (co.x == 0) ? row0 : (co.x == 1) ? row1 : (co.x == 2) ? row2 : row3;
  const float p = row[co.y];
  return ((p + 0.5f) * (1.0f / 16.0f) - 0.5f) * (1.0f / 255.0f);
}

/** As the display shader's overlay merge: a 2.2 power, its sign kept (extended range). */
float3 overlay_encode(float3 v)
{
  return sign(v) * pow(abs(v), float3(1.0f / 2.2f));
}

[[fragment]] void frag([[frag_coord]] const float4 &frag_coord,
                       [[resource_table]] Resources &srt,
                       [[out]] FragOut &frag_out)
{
  /* The drawable's rows run top to bottom: Blender's screen uv has y up. */
  const float2 uv = float2(frag_coord.x / srt.target_size.x,
                           1.0f - frag_coord.y / srt.target_size.y);
  /* Blender's pixel coordinate (y up), for the dither pattern. */
  const int2 co = int2(int(frag_coord.x), int(srt.target_size.y - frag_coord.y)) % 4;
  float3 bg_col = srt.color_high;
  if (srt.bg_type != 0) {
    const float3 col_high = pow(srt.color_high, float3(1.0f / 2.2f));
    const float3 col_low = pow(srt.color_low, float3(1.0f / 2.2f));
    bg_col = (srt.bg_type == 1) ? mix(col_low, col_high, uv.y) :
                                  mix(col_high, col_low, length(uv - 0.5f) * M_SQRT2);
    bg_col = pow(bg_col, float3(2.2f)) + dither(co);
  }
  frag_out.color = float4(overlay_encode(bg_col), 1.0f);
}

PipelineGraphic draw(vert, frag);

}  // namespace sharit_frame::background

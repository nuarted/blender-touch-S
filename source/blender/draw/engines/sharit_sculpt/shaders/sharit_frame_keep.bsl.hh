/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/**
 * SHARiT's own frame (F3, "Redraw only what changed"): the kept image (the last frame's display
 * values, without the paint cursors) copied into the frame's target, pixel for pixel. The paint
 * cursors are drawn after it in the same pass.
 */

#pragma once

#include "gpu_shader_compat.hh"
#include "gpu_shader_fullscreen.bsl.hh"

namespace sharit_frame::keep {

[[vertex]] void vert([[vertex_id]] const int &vert_id, [[position]] float4 &out_pos)
{
  fullscreen_vertex(vert_id, out_pos);
}

struct Resources {
  [[sampler(0)]] sampler2D keep_tx;
};

struct FragOut {
  [[frag_color(0)]] float4 color;
};

[[fragment]] void frag([[frag_coord]] const float4 &frag_coord,
                       [[resource_table]] Resources &srt,
                       [[out]] FragOut &frag_out)
{
  frag_out.color = texelFetch(srt.keep_tx, int2(frag_coord.xy), 0);
}

PipelineGraphic draw(vert, frag);

}  // namespace sharit_frame::keep

/* SPDX-FileCopyrightText: 2020-2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

#include "gpu_shader_compat.hh"

namespace workbench::color {

struct Materials {
  [[storage(WB_MATERIAL_SLOT, read)]] const float4 (&materials_data)[];

  void material_data_get(int handle,
                         float3 vertex_color,
                         float3 &color,
                         float &alpha,
                         float &roughness,
                         float &metallic) const
  {
    float4 data = materials_data[handle];
    color = (data.r == -1) ? vertex_color : data.rgb;

    uint encoded_data = floatBitsToUint(data.w);
    alpha = float((encoded_data >> 16u) & 0xFFu) * (1.0f / 255.0f);
    roughness = float((encoded_data >> 8u) & 0xFFu) * (1.0f / 255.0f);
    metallic = float(encoded_data & 0xFFu) * (1.0f / 255.0f);
  }

  /**
   * iPad, dense sculpt meshes with face-domain colors: a material whose red is -2 takes its
   * color per triangle, from `face_colors[first + primitive]`; its green's bits hold the first
   * triangle plus 0x40000000 (a normal float, never flushed). -1 otherwise.
   */
  int face_color_first_tri(int handle) const
  {
    float4 data = materials_data[handle];
    return (data.r == -2.0f) ? int(floatBitsToUint(data.g) - 0x40000000u) : -1;
  }

  /**
   * iPad, dense sculpt meshes with flat and smooth faces (`WB_FACE_NORMAL_FLAG`): the entry after
   * the material holds the draw's first triangle in `face_normals` (red's bits, plus 0x40000000).
   */
  int face_normal_first_tri(int handle) const
  {
    return int(floatBitsToUint(materials_data[handle + 1].r) - 0x40000000u);
  }
};

}  // namespace workbench::color

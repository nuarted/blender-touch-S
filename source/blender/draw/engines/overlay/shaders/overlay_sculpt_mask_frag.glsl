/* SPDX-FileCopyrightText: 2020-2022 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#include "infos/overlay_sculpt_infos.hh"

FRAGMENT_SHADER_CREATE_INFO(overlay_sculpt_mask)

void main()
{
#ifdef FACE_SETS_PER_TRIANGLE
  const uint fset_bits = fset_tri_colors[fset_tri_offset + gl_PrimitiveID];
  /* As the per-node buffers' UNORM8 vertex fetch decodes it, to the last bit. `c * (1/255)` is
   * one bit off for half of the byte values, which changed a pixel by 1/255 in about one face
   * set picture in eight. */
  const float3 fset = unpackUnorm4x8(fset_bits).rgb;
  frag_color = float4(mix(float3(1.0f), fset, face_sets_opacity) * mask_color, 1.0f);
#else
  frag_color = float4(faceset_color * mask_color, 1.0f);
#endif
}

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/**
 * SHARiT sculpt renderer: Sculpt Mode's mask and face-set tints, applied to the shaded color in
 * the one surface pass (plan phase S2). They replace the Overlay engine's
 * `SculptMaskAndFaceSet` pass for the objects this renderer tints (`overlay_sculpt.hh`).
 *
 * The math is the overlay's (`overlay_sculpt_mask_vert/frag.glsl`), step by step: the face-set
 * factor `mix(1, fset, face_sets_opacity)` (flat), the mask factor `1 - msk * mask_opacity`
 * (interpolated), their product, multiplied into the color. The overlay multiplies the color
 * already stored in the 16-bit float target with its blend, so both operands are rounded to half
 * precision first, as the blend sees them.
 */

#pragma once

#include "gpu_shader_compat.hh"
#include "sharit_sculpt_defines.hh"

namespace sharit_sculpt {

/** \a v rounded to half precision, as a 16-bit float target stores it. */
float3 tint_half(float3 v)
{
  const float2 xy = unpackHalf2x16(packHalf2x16(v.xy));
  const float z = unpackHalf2x16(packHalf2x16(float2(v.z, 0.0f))).x;
  return float3(xy, z);
}

struct Tint {
  /** Face set colors per triangle (packed RGBA8; dummy where no draw reads it). */
  [[storage(SS_FACE_SET_TRI_SLOT, read)]] const uint (&fset_tri_colors)[];
  /** The overlay's opacities: 0 where the overlay option is off. */
  [[push_constant]] const float mask_opacity;
  [[push_constant]] const float face_sets_opacity;

  /** The flat face-set factor of a vertex, as `overlay_sculpt_mask_vert.glsl`. */
  float3 face_set_factor(float3 fset) const
  {
    return mix(float3(1.0f), fset, face_sets_opacity);
  }

  /** The interpolated mask factor of a vertex, as `overlay_sculpt_mask_vert.glsl`. */
  float mask_factor(float msk) const
  {
    return 1.0f - (msk * mask_opacity);
  }

  /**
   * The final color of a fragment from its matcap-shaded color (scene-linear).
   * \param mode: #SS_TINT_NONE, #SS_TINT_VERTEX or #SS_TINT_TRIANGLE.
   * \param first_tri: the draw's first triangle (#SculptBatch::first_tri), and \a primitive the
   * triangle within the draw (`[[primitive_id]]`): `first_tri + primitive` indexes per-triangle
   * data exactly as the overlay's `fset_tri_offset + gl_PrimitiveID` does.
   */
  float3 apply(float3 shaded,
               int mode,
               float3 vertex_face_set_factor,
               float vertex_mask_factor,
               int first_tri,
               int primitive) const
  {
    if (mode == SS_TINT_NONE) {
      return shaded;
    }
    float3 factor;
    if (mode == SS_TINT_TRIANGLE) {
      /* As `overlay_sculpt_mask_frag.glsl` (FACE_SETS_PER_TRIANGLE): decoded as the per-node
       * buffers' UNORM8 vertex fetch does, to the last bit. */
      const uint fset_bits = fset_tri_colors[first_tri + primitive];
      const float3 fset = unpackUnorm4x8(fset_bits).rgb;
      factor = mix(float3(1.0f), fset, face_sets_opacity) * vertex_mask_factor;
    }
    else {
      factor = vertex_face_set_factor * vertex_mask_factor;
    }
    /* The overlay's multiply blend: the stored color and the factor at half precision. */
    return tint_half(shaded) * tint_half(factor);
  }
};

}  // namespace sharit_sculpt

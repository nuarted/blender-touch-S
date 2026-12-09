/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: the sculpt brush texture on the GPU, the host side (the MSL source is
 * `sculpt_gpu_texture_msl.hh`).
 */

#pragma once

#include <cstddef>

namespace blender {
struct Brush;
struct SculptSession;
}  // namespace blender

namespace blender::ed::sculpt_paint::gpu_sculpt {

/** Matches `SculptTexParams` in #texture_msl: plain 4-byte members only. */
struct TextureParams {
  /** 0: no texture (#sculpt_texture_value returns 1). */
  int enabled;
  /** #MTEX_MAP_MODE_VIEW, _TILED, _3D, _AREA or _RANDOM. */
  int map_mode;
  /** #StrokeCache::radial_symmetry_pass != 0, #StrokeCache::mirror_symmetry_pass. */
  int radial;
  int flip;
  float plane_offset[3];
  /** #Brush::texture_sample_bias. */
  float bias;
  /** #StrokeCache::symm_rot_mat_inv, ::brush_local_mat, ::projection_mat. */
  float symm_rot_inv[16];
  float local_mat[16];
  float projection[16];
  /** The region's size / 2. */
  float win_half[2];
  /** #PaintRuntime::tex_mouse, 1 / its (start) pixel radius, the rotation and whether to apply
   * it (as #BKE_brush_sample_tex_3d computes them). */
  float tex_mouse[2];
  float invradius;
  float rotation;
  int use_rotation;
  /** #MTex. */
  int proj[3];
  float size[3];
  float ofs[3];
  /** #Tex: image flags, #TEX_NEGALPHA, #TEX_NO_CLAMP, extend, repeat and mirror, crop. */
  int imarot;
  int interpol;
  int talpha;
  int calcalpha;
  int negalpha;
  int no_clamp;
  int extend;
  int xrepeat;
  int yrepeat;
  int xmir;
  int ymir;
  float crop[4];
  /** `imagewrap`'s filter half sizes (in 0..1 image space). */
  float filter[2];
  float bright;
  float contrast;
  float rgb_fac[3];
  /** #IMB_colormanagement_get_luminance's coefficients. */
  float luma[3];
  /** The image buffer: its size and format (0 bytes RGBA, 1/2/3 floats with 4/3/1 channels). */
  int width;
  int height;
  int format;
};
static_assert(sizeof(TextureParams) == 100 * 4, "keep in step with SculptTexParams");

/** The pixels the kernels sample (bind as `device const uchar *`); valid for the stroke (the
 * stroke's image pool holds the buffer). */
struct TextureImage {
  const void *data = nullptr;
  size_t size = 0;
};

/**
 * The sculpt brush's texture for the current dab and symmetry pass, for #sculpt_texture_value.
 * False when the GPU can't sample it as the CPU does (the caller must take the CPU path): a
 * texture that isn't an image (or uses nodes, a color ramp, saturation, the checker extend, a
 * mapping other than flat, a UDIM image), the stencil map mode, or no image buffer.
 * Without a texture it returns true with `enabled` 0 and no image.
 */
bool texture_params(const Brush &brush,
                    const SculptSession &ss,
                    TextureParams &r_params,
                    TextureImage &r_image);

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

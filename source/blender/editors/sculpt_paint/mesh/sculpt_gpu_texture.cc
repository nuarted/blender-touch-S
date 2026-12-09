/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: the sculpt brush texture on the GPU, the host side. See `sculpt_gpu_texture_msl.hh`.
 */

#include <cstring>

#include "DNA_brush_types.h"
#include "DNA_image_types.h"
#include "DNA_screen_types.h"
#include "DNA_texture_types.h"

#include "BKE_brush.hh"
#include "BKE_image.hh"
#include "BKE_paint.hh"
#include "BKE_paint_types.hh"

#include "IMB_colormanagement.hh"
#include "IMB_imbuf_types.hh"

#include "ED_view3d.hh"

#include "editors/sculpt_paint/mesh/sculpt_intern.hh"

#include "sculpt_gpu_texture.hh"

namespace blender::ed::sculpt_paint::gpu_sculpt {

static void copy_matrix(float dst[16], const float4x4 &src)
{
  memcpy(dst, src.ptr(), sizeof(float[16]));
}

bool texture_params(const Brush &brush,
                    const SculptSession &ss,
                    TextureParams &r_params,
                    TextureImage &r_image)
{
  r_params = {};
  r_image = {};
  const MTex *mtex = BKE_brush_mask_texture_get(&brush, PaintMode::Sculpt);
  if (mtex == nullptr || mtex->tex == nullptr) {
    return true;
  }
  const StrokeCache *cache = ss.cache;
  Tex *tex = mtex->tex;
  if (cache == nullptr || ss.tex_pool == nullptr) {
    return false;
  }

  /* The cases done exactly (anything else: the CPU). */
  if (!ELEM(mtex->brush_map_mode,
            MTEX_MAP_MODE_VIEW,
            MTEX_MAP_MODE_TILED,
            MTEX_MAP_MODE_3D,
            MTEX_MAP_MODE_AREA,
            MTEX_MAP_MODE_RANDOM))
  {
    return false;
  }
  if (tex->type != TEX_IMAGE || (tex->use_nodes && tex->nodetree) ||
      (tex->flag & TEX_COLORBAND) || tex->saturation != 1.0f || tex->extend == TEX_CHECKER ||
      !ELEM(tex->extend, TEX_EXTEND, TEX_CLIP, TEX_REPEAT, TEX_CLIPCUBE) ||
      mtex->mapping != MTEX_FLAT)
  {
    return false;
  }
  for (const int proj : {int(mtex->projx), int(mtex->projy), int(mtex->projz)}) {
    if (proj < 0 || proj > 3) {
      return false;
    }
  }
  Image *ima = tex->ima;
  if (ima == nullptr || ima->source == IMA_SRC_TILED) {
    return false;
  }
  const bool screen_space = mtex->brush_map_mode != MTEX_MAP_MODE_3D &&
                            mtex->brush_map_mode != MTEX_MAP_MODE_AREA;
  if (screen_space && (cache->vc == nullptr || cache->vc->region == nullptr ||
                       cache->paint == nullptr || cache->paint->runtime == nullptr))
  {
    return false;
  }

  /* As `imagewrap` gets it (the stroke's pool keeps the buffer until the stroke ends). */
  ImBuf *ibuf = BKE_image_pool_acquire_ibuf(ima, &tex->iuser, ss.tex_pool);
  ima->flag |= IMA_USED_FOR_RENDER;
  if (ibuf == nullptr || (ibuf->byte_data() == nullptr && ibuf->float_data() == nullptr) ||
      ibuf->x <= 0 || ibuf->y <= 0)
  {
    BKE_image_pool_release_ibuf(ima, ibuf, ss.tex_pool);
    return false;
  }
  const size_t pixels = size_t(ibuf->x) * size_t(ibuf->y);
  if (ibuf->float_data()) {
    if (!ELEM(ibuf->channels, 1, 3, 4)) {
      BKE_image_pool_release_ibuf(ima, ibuf, ss.tex_pool);
      return false;
    }
    r_params.format = ibuf->channels == 4 ? 1 : ibuf->channels == 3 ? 2 : 3;
    r_image.data = ibuf->float_data();
    r_image.size = pixels * size_t(ibuf->channels) * sizeof(float);
  }
  else {
    r_params.format = 0;
    r_image.data = ibuf->byte_data();
    r_image.size = pixels * 4;
  }
  r_params.width = ibuf->x;
  r_params.height = ibuf->y;
  /* `imagewrap`'s filter sizes, computed as it does. */
  r_params.filter[0] = (0.5f * tex->filtersize) / ibuf->x;
  r_params.filter[1] = (0.5f * tex->filtersize) / ibuf->y;
  BKE_image_pool_release_ibuf(ima, ibuf, ss.tex_pool);

  r_params.enabled = 1;
  r_params.map_mode = int(mtex->brush_map_mode);
  r_params.radial = cache->radial_symmetry_pass != 0 ? 1 : 0;
  r_params.flip = int(cache->mirror_symmetry_pass);
  for (int i = 0; i < 3; i++) {
    r_params.plane_offset[i] = cache->plane_offset[i];
  }
  r_params.bias = brush.texture_sample_bias;
  copy_matrix(r_params.symm_rot_inv, cache->symm_rot_mat_inv);
  copy_matrix(r_params.local_mat, cache->brush_local_mat);
  copy_matrix(r_params.projection, cache->projection_mat);

  if (screen_space) {
    const ARegion &region = *cache->vc->region;
    const bke::PaintRuntime &runtime = *cache->paint->runtime;
    r_params.win_half[0] = region.winx / 2.0f;
    r_params.win_half[1] = region.winy / 2.0f;
    /* #BKE_brush_sample_tex_3d. */
    float rotation = -mtex->rot;
    if (mtex->brush_map_mode == MTEX_MAP_MODE_TILED) {
      r_params.invradius = 1.0f / runtime.start_pixel_radius;
    }
    else {
      rotation -= runtime.brush_rotation;
      r_params.tex_mouse[0] = runtime.tex_mouse[0];
      r_params.tex_mouse[1] = runtime.tex_mouse[1];
      r_params.invradius = 1.0f / runtime.pixel_radius;
    }
    r_params.rotation = rotation;
    r_params.use_rotation = (rotation > 0.001f || rotation < -0.001f) ? 1 : 0;
  }

  r_params.proj[0] = int(mtex->projx);
  r_params.proj[1] = int(mtex->projy);
  r_params.proj[2] = int(mtex->projz);
  for (int i = 0; i < 3; i++) {
    r_params.size[i] = mtex->size[i];
    r_params.ofs[i] = mtex->ofs[i];
  }

  r_params.imarot = (tex->imaflag & TEX_IMAROT) ? 1 : 0;
  r_params.interpol = (tex->imaflag & TEX_INTERPOL) ? 1 : 0;
  r_params.calcalpha = (tex->imaflag & TEX_CALCALPHA) ? 1 : 0;
  r_params.talpha = ((tex->imaflag & TEX_USEALPHA) && ima->alpha_mode != IMA_ALPHA_IGNORE &&
                     !(tex->imaflag & TEX_CALCALPHA)) ?
                        1 :
                        0;
  r_params.negalpha = (tex->flag & TEX_NEGALPHA) ? 1 : 0;
  r_params.no_clamp = (tex->flag & TEX_NO_CLAMP) ? 1 : 0;
  r_params.extend = int(tex->extend);
  r_params.xrepeat = tex->xrepeat;
  r_params.yrepeat = tex->yrepeat;
  r_params.xmir = (tex->flag & TEX_REPEAT_XMIR) ? 1 : 0;
  r_params.ymir = (tex->flag & TEX_REPEAT_YMIR) ? 1 : 0;
  r_params.crop[0] = tex->cropxmin;
  r_params.crop[1] = tex->cropxmax;
  r_params.crop[2] = tex->cropymin;
  r_params.crop[3] = tex->cropymax;
  r_params.bright = tex->bright;
  r_params.contrast = tex->contrast;
  r_params.rgb_fac[0] = tex->rfac;
  r_params.rgb_fac[1] = tex->gfac;
  r_params.rgb_fac[2] = tex->bfac;
  IMB_colormanagement_get_luminance_coefficients(r_params.luma);
  return true;
}

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: the sculpt brush texture, sampled on the GPU (Metal Shading Language source).
 *
 * Shared by the GPU sculpting modules: put #texture_msl before a module's own kernel source (it
 * includes `metal_stdlib` itself), add a `SculptTexParams` (filled by #texture_params, see
 * `sculpt_gpu_texture.hh`) to the kernels' parameters, bind #TextureImage::data as a
 * `device const uchar *`, and multiply each vertex's factor by #sculpt_texture_value where the
 * CPU calls #calc_brush_texture_factors (after auto-masking, skipping factors of 0), with the same
 * positions the CPU passes there.
 *
 * It follows the CPU step by step (#apply_brush_texture, #BKE_brush_sample_tex_3d,
 * #RE_texture_evaluate, `do_2d_mapping`, `imagewrap`, `boxsample`, `boxsampleclip`,
 * `ibuf_get_color`, `BRICONTRGB`, #IMB_colormanagement_get_luminance), in the same operation
 * order, for the cases #texture_params accepts (divisions with `precise::divide`: Metal's `/` isn't
 * correctly rounded; no fused multiply-adds: `fp contract(off)`). Compile it without fast
 * math.
 */

#pragma once

namespace blender::ed::sculpt_paint::gpu_sculpt {

inline constexpr const char *texture_msl = R"MSL(
#include <metal_stdlib>
using namespace metal;
/* No fused multiply-adds: the CPU code is built with `-ffp-contract=off`. */
#pragma METAL fp contract(off)

/* Matches #TextureParams in `sculpt_gpu_texture.hh`: plain 4-byte members only. Matrices are
 * Blender's `float[4][4]` (`m[column * 4 + row]`). */
struct SculptTexParams {
  int enabled;
  int map_mode;
  int radial;
  int flip;
  float plane_offset[3];
  float bias;
  float symm_rot_inv[16];
  float local_mat[16];
  float projection[16];
  float win_half[2];
  float tex_mouse[2];
  float invradius;
  float rotation;
  int use_rotation;
  int proj[3];
  float size[3];
  float ofs[3];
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
  float filter[2];
  float bright;
  float contrast;
  float rgb_fac[3];
  float luma[3];
  int width;
  int height;
  int format;
};

/* `rctf`. */
struct STexRect {
  float xmin, xmax, ymin, ymax;
};

/* #mul_m4_v3. */
static float3 stex_mul_m4_v3(constant float *m, const float3 v)
{
  return float3(v.x * m[0] + v.y * m[4] + m[8] * v.z + m[12],
                v.x * m[1] + v.y * m[5] + m[9] * v.z + m[13],
                v.x * m[2] + v.y * m[6] + m[10] * v.z + m[14]);
}

/* `ibuf_get_color`: format 0 bytes (RGBA, straight, made pre-multiplied), 1/2/3 floats with
 * 4/3/1 channels. */
static float4 stex_texel(constant SculptTexParams &t,
                         device const uchar *pixels,
                         const int x,
                         const int y)
{
  const long ofs = long(y) * long(t.width) + long(x);
  if (t.format == 1) {
    device const float *fp = reinterpret_cast<device const float *>(pixels) + 4 * ofs;
    return float4(fp[0], fp[1], fp[2], fp[3]);
  }
  if (t.format == 2) {
    device const float *fp = reinterpret_cast<device const float *>(pixels) + 3 * ofs;
    return float4(fp[0], fp[1], fp[2], 1.0f);
  }
  if (t.format == 3) {
    const float v = reinterpret_cast<device const float *>(pixels)[ofs];
    return float4(v, v, v, v);
  }
  device const uchar *rect = pixels + 4 * ofs;
  float4 col;
  col.x = float(rect[0]) * (1.0f / 255.0f);
  col.y = float(rect[1]) * (1.0f / 255.0f);
  col.z = float(rect[2]) * (1.0f / 255.0f);
  col.w = float(rect[3]) * (1.0f / 255.0f);
  col.x *= col.w;
  col.y *= col.w;
  col.z *= col.w;
  return col;
}

/* `clipx_rctf_swap`. */
static void stex_clipx_swap(thread STexRect *stack, thread int &count, const float x1, const float x2)
{
  int a = count;
  for (int k = 0; a > 0; a--, k++) {
    thread STexRect &rf = stack[k];
    if (rf.xmin < x1) {
      if (rf.xmax < x1) {
        rf.xmin += (x2 - x1);
        rf.xmax += (x2 - x1);
      }
      else {
        rf.xmax = min(rf.xmax, x2);
        thread STexRect &newrct = stack[count];
        count++;
        newrct.xmax = x2;
        newrct.xmin = rf.xmin + (x2 - x1);
        newrct.ymin = rf.ymin;
        newrct.ymax = rf.ymax;
        if (newrct.xmin == newrct.xmax) {
          count--;
        }
        rf.xmin = x1;
      }
    }
    else if (rf.xmax > x2) {
      if (rf.xmin > x2) {
        rf.xmin -= (x2 - x1);
        rf.xmax -= (x2 - x1);
      }
      else {
        rf.xmin = max(rf.xmin, x1);
        thread STexRect &newrct = stack[count];
        count++;
        newrct.xmin = x1;
        newrct.xmax = rf.xmax - (x2 - x1);
        newrct.ymin = rf.ymin;
        newrct.ymax = rf.ymax;
        if (newrct.xmin == newrct.xmax) {
          count--;
        }
        rf.xmax = x2;
      }
    }
  }
}

/* `clipy_rctf_swap`. */
static void stex_clipy_swap(thread STexRect *stack, thread int &count, const float y1, const float y2)
{
  int a = count;
  for (int k = 0; a > 0; a--, k++) {
    thread STexRect &rf = stack[k];
    if (rf.ymin < y1) {
      if (rf.ymax < y1) {
        rf.ymin += (y2 - y1);
        rf.ymax += (y2 - y1);
      }
      else {
        rf.ymax = min(rf.ymax, y2);
        thread STexRect &newrct = stack[count];
        count++;
        newrct.ymax = y2;
        newrct.ymin = rf.ymin + (y2 - y1);
        newrct.xmin = rf.xmin;
        newrct.xmax = rf.xmax;
        if (newrct.ymin == newrct.ymax) {
          count--;
        }
        rf.ymin = y1;
      }
    }
    else if (rf.ymax > y2) {
      if (rf.ymin > y2) {
        rf.ymin -= (y2 - y1);
        rf.ymax -= (y2 - y1);
      }
      else {
        rf.ymin = max(rf.ymin, y1);
        thread STexRect &newrct = stack[count];
        count++;
        newrct.ymin = y1;
        newrct.ymax = rf.ymax - (y2 - y1);
        newrct.xmin = rf.xmin;
        newrct.xmax = rf.xmax;
        if (newrct.ymin == newrct.ymax) {
          count--;
        }
        rf.ymax = y2;
      }
    }
  }
}

/* `clipx_rctf`. */
static float stex_clipx(thread STexRect &rf, const float x1, const float x2)
{
  const float size = rf.xmax - rf.xmin;
  rf.xmin = max(rf.xmin, x1);
  rf.xmax = min(rf.xmax, x2);
  if (rf.xmin > rf.xmax) {
    rf.xmin = rf.xmax;
    return 0.0f;
  }
  if (size != 0.0f) {
    return precise::divide(rf.xmax - rf.xmin, size);
  }
  return 1.0f;
}

/* `clipy_rctf`. */
static float stex_clipy(thread STexRect &rf, const float y1, const float y2)
{
  const float size = rf.ymax - rf.ymin;
  rf.ymin = max(rf.ymin, y1);
  rf.ymax = min(rf.ymax, y2);
  if (rf.ymin > rf.ymax) {
    rf.ymin = rf.ymax;
    return 0.0f;
  }
  if (size != 0.0f) {
    return precise::divide(rf.ymax - rf.ymin, size);
  }
  return 1.0f;
}

/* `boxsampleclip`. */
static float4 stex_boxsampleclip(constant SculptTexParams &t,
                                 device const uchar *pixels,
                                 const STexRect rf)
{
  int startx = int(floor(rf.xmin));
  int endx = int(floor(rf.xmax));
  int starty = int(floor(rf.ymin));
  int endy = int(floor(rf.ymax));
  startx = max(startx, 0);
  starty = max(starty, 0);
  if (endx >= t.width) {
    endx = t.width - 1;
  }
  if (endy >= t.height) {
    endy = t.height - 1;
  }
  if (starty == endy && startx == endx) {
    return stex_texel(t, pixels, startx, starty);
  }
  float4 sum = float4(0.0f);
  float div = 0.0f;
  for (int y = starty; y <= endy; y++) {
    float muly = 1.0f;
    if (starty != endy) {
      if (y == starty) {
        muly = 1.0f - (rf.ymin - float(y));
      }
      if (y == endy) {
        muly = (rf.ymax - float(y));
      }
    }
    if (startx == endx) {
      const float mulx = muly;
      const float4 col = stex_texel(t, pixels, startx, y);
      sum.x += col.x * mulx;
      sum.y += col.y * mulx;
      sum.z += col.z * mulx;
      sum.w += col.w * mulx;
      div += mulx;
    }
    else {
      for (int x = startx; x <= endx; x++) {
        float mulx = muly;
        if (x == startx) {
          mulx *= 1.0f - (rf.xmin - float(x));
        }
        if (x == endx) {
          mulx *= (rf.xmax - float(x));
        }
        const float4 col = stex_texel(t, pixels, x, y);
        /* `add_v4_v4` when `mulx` is 1 gives the same sums. */
        sum.x += col.x * mulx;
        sum.y += col.y * mulx;
        sum.z += col.z * mulx;
        sum.w += col.w * mulx;
        div += mulx;
      }
    }
  }
  if (div != 0.0f) {
    div = precise::divide(1.0f, div);
    return float4(sum.x * div, sum.y * div, sum.z * div, sum.w * div);
  }
  return float4(0.0f);
}

/* `boxsample`, for extend 1 (#TEX_EXTEND), 3 (#TEX_REPEAT) or the clipping ones. */
static float4 stex_boxsample(constant SculptTexParams &t,
                             device const uchar *pixels,
                             const float minx,
                             const float miny,
                             const float maxx,
                             const float maxy)
{
  STexRect stack[8];
  int count = 1;
  float alphaclip = 1.0f;
  const bool imapextend = t.extend == 1;
  const bool imaprepeat = t.extend == 3;
  stack[0].xmin = minx * float(t.width);
  stack[0].xmax = maxx * float(t.width);
  stack[0].ymin = miny * float(t.height);
  stack[0].ymax = maxy * float(t.height);

  if (imapextend) {
    stack[0].xmin = clamp(stack[0].xmin, 0.0f, float(t.width - 1));
    stack[0].xmax = clamp(stack[0].xmax, 0.0f, float(t.width - 1));
  }
  else if (imaprepeat) {
    stex_clipx_swap(stack, count, 0.0f, float(t.width));
  }
  else {
    alphaclip = stex_clipx(stack[0], 0.0f, float(t.width));
    if (alphaclip <= 0.0f) {
      return float4(0.0f);
    }
  }
  if (imapextend) {
    stack[0].ymin = clamp(stack[0].ymin, 0.0f, float(t.height - 1));
    stack[0].ymax = clamp(stack[0].ymax, 0.0f, float(t.height - 1));
  }
  else if (imaprepeat) {
    stex_clipy_swap(stack, count, 0.0f, float(t.height));
  }
  else {
    alphaclip *= stex_clipy(stack[0], 0.0f, float(t.height));
    if (alphaclip <= 0.0f) {
      return float4(0.0f);
    }
  }

  float4 res;
  if (count > 1) {
    res = float4(0.0f);
    float tot = 0.0f;
    for (int k = 0; k < count; k++) {
      const float4 texr = stex_boxsampleclip(t, pixels, stack[k]);
      const float opp = (stack[k].xmax - stack[k].xmin) * (stack[k].ymax - stack[k].ymin);
      tot += opp;
      res.x += opp * texr.x;
      res.y += opp * texr.y;
      res.z += opp * texr.z;
      if (t.talpha != 0) {
        res.w += opp * texr.w;
      }
    }
    if (tot != 0.0f) {
      res.x = precise::divide(res.x, tot);
      res.y = precise::divide(res.y, tot);
      res.z = precise::divide(res.z, tot);
      if (t.talpha != 0) {
        res.w = precise::divide(res.w, tot);
      }
    }
  }
  else {
    res = stex_boxsampleclip(t, pixels, stack[0]);
  }
  if (t.talpha == 0) {
    res.w = 1.0f;
  }
  if (alphaclip != 1.0f) {
    res.x *= alphaclip;
    res.y *= alphaclip;
    res.z *= alphaclip;
    res.w *= alphaclip;
  }
  return res;
}

/* #RE_texture_evaluate of an image texture (placement, `do_2d_mapping` with flat mapping,
 * `imagewrap`), returning the color (`texres.trgba` after `BRICONTRGB`; #paint_get_tex_pixel's
 * `r_rgba`). */
static float4 stex_evaluate_rgba(constant SculptTexParams &t, device const uchar *pixels,
                                 const float3 vec)
{
  float texvec[3];
  for (int i = 0; i < 3; i++) {
    texvec[i] = t.proj[i] != 0 ? t.size[i] * (vec[t.proj[i] - 1] + t.ofs[i]) :
                                 t.size[i] * (t.ofs[i]);
  }

  /* `do_2d_mapping`. */
  float fx = precise::divide(texvec[0] + 1.0f, 2.0f);
  float fy = precise::divide(texvec[1] + 1.0f, 2.0f);
  if (t.extend == 3) {
    if (t.xrepeat > 1) {
      fx *= float(t.xrepeat);
      const float origf = fx;
      if (fx > 1.0f) {
        fx -= float(int(fx));
      }
      else if (fx < 0.0f) {
        fx += float(1 - int(fx));
      }
      if (t.xmir != 0 && (int(floor(origf)) & 1) != 0) {
        fx = 1.0f - fx;
      }
    }
    if (t.yrepeat > 1) {
      fy *= float(t.yrepeat);
      const float origf = fy;
      if (fy > 1.0f) {
        fy -= float(int(fy));
      }
      else if (fy < 0.0f) {
        fy += float(1 - int(fy));
      }
      if (t.ymir != 0 && (int(floor(origf)) & 1) != 0) {
        fy = 1.0f - fy;
      }
    }
  }
  if (t.crop[0] != 0.0f || t.crop[1] != 1.0f) {
    const float fac1 = t.crop[1] - t.crop[0];
    fx = t.crop[0] + fx * fac1;
  }
  if (t.crop[2] != 0.0f || t.crop[3] != 1.0f) {
    const float fac1 = t.crop[3] - t.crop[2];
    fy = t.crop[2] + fy * fac1;
  }

  /* `imagewrap`. */
  if (t.imarot != 0) {
    const float tmp = fx;
    fx = fy;
    fy = tmp;
  }
  const int xi = int(floor(fx * float(t.width)));
  const int yi = int(floor(fy * float(t.height)));
  int x = xi;
  int y = yi;
  if (t.extend == 4) {
    if (x < 0 || y < 0 || x >= t.width || y >= t.height || texvec[2] < -1.0f || texvec[2] > 1.0f)
    {
      return float4(0.0f); /* (clipped: no color; the intensity 0) */
    }
  }
  else if (t.extend == 2) {
    if (x < 0 || y < 0 || x >= t.width || y >= t.height) {
      return float4(0.0f); /* (clipped: no color; the intensity 0) */
    }
  }
  else {
    if (t.extend == 1) {
      if (x >= t.width) {
        x = t.width - 1;
      }
      else if (x < 0) {
        x = 0;
      }
      if (y >= t.height) {
        y = t.height - 1;
      }
      else if (y < 0) {
        y = 0;
      }
    }
    else {
      x = x % t.width;
      if (x < 0) {
        x += t.width;
      }
      y = y % t.height;
      if (y < 0) {
        y += t.height;
      }
    }
  }

  float4 c;
  if (t.interpol != 0) {
    if (t.extend == 1) {
      fx = clamp(fx, 0.0f, 1.0f);
      fy = clamp(fy, 0.0f, 1.0f);
    }
    else {
      fx -= precise::divide(float(xi - x), float(t.width));
      fy -= precise::divide(float(yi - y), float(t.height));
    }
    c = stex_boxsample(
        t, pixels, fx - t.filter[0], fy - t.filter[1], fx + t.filter[0], fy + t.filter[1]);
  }
  else {
    c = stex_texel(t, pixels, x, y);
  }

  if (t.talpha != 0) {
    /* `tin` is the alpha: unused, the luminance replaces it. */
  }
  else if (t.calcalpha != 0) {
    c.w = max(max(c.x, c.y), c.z);
  }
  else {
    c.w = 1.0f;
  }
  if (t.negalpha != 0) {
    c.w = 1.0f - c.w;
  }
  if (c.w != 1.0f && c.w > 1e-4f && t.calcalpha == 0) {
    const float f = precise::divide(1.0f, c.w);
    c.x *= f;
    c.y *= f;
    c.z *= f;
  }

  /* `BRICONTRGB` (saturation 1). */
  c.x = t.rgb_fac[0] * ((c.x - 0.5f) * t.contrast + t.bright - 0.5f);
  c.y = t.rgb_fac[1] * ((c.y - 0.5f) * t.contrast + t.bright - 0.5f);
  c.z = t.rgb_fac[2] * ((c.z - 0.5f) * t.contrast + t.bright - 0.5f);
  if (t.no_clamp == 0) {
    if (c.x < 0.0f) {
      c.x = 0.0f;
    }
    if (c.y < 0.0f) {
      c.y = 0.0f;
    }
    if (c.z < 0.0f) {
      c.z = 0.0f;
    }
  }

  return c;
}

/* #RE_texture_evaluate of an image texture, returning the intensity: the luminance of the color. */
static float stex_evaluate(constant SculptTexParams &t, device const uchar *pixels, const float3 vec)
{
  const float4 c = stex_evaluate_rgba(t, pixels, vec);
  /* #IMB_colormanagement_get_luminance (#dot_v3v3). */
  return t.luma[0] * c.x + t.luma[1] * c.y + t.luma[2] * c.z;
}

/**
 * #apply_brush_texture's value for a vertex at `position` (object space): what
 * #calc_brush_texture_factors multiplies the factor by. 1 without a texture.
 */
static float sculpt_texture_value(constant SculptTexParams &t,
                                  device const uchar *pixels,
                                  const float3 position)
{
  if (t.enabled == 0) {
    return 1.0f;
  }
  float3 point = float3(position.x - t.plane_offset[0],
                        position.y - t.plane_offset[1],
                        position.z - t.plane_offset[2]);
  /* #MTEX_MAP_MODE_3D. */
  if (t.map_mode == 2) {
    return stex_evaluate(t, pixels, point) + t.bias;
  }
  if (t.radial != 0) {
    point = stex_mul_m4_v3(t.symm_rot_inv, point);
  }
  /* #symmetry_flip. */
  if ((t.flip & 1) != 0) {
    point.x = -point.x;
  }
  if ((t.flip & 2) != 0) {
    point.y = -point.y;
  }
  if ((t.flip & 4) != 0) {
    point.z = -point.z;
  }
  /* #MTEX_MAP_MODE_AREA. */
  if (t.map_mode == 3) {
    const float3 local = stex_mul_m4_v3(t.local_mat, point);
    float x = local.x;
    float y = local.y;
    x *= t.size[0];
    y *= t.size[1];
    x += t.ofs[0];
    y += t.ofs[1];
    return stex_evaluate(t, pixels, float3(x, y, 0.0f)) - t.bias;
  }
  /* View, tiled, random: #ED_view3d_project_float_v2_m4, then #BKE_brush_sample_tex_3d. */
  constant float *m = t.projection;
  const float v0 = point.x * m[0] + point.y * m[4] + point.z * m[8] + m[12] * 1.0f;
  const float v1 = point.x * m[1] + point.y * m[5] + point.z * m[9] + m[13] * 1.0f;
  const float v3 = point.x * m[3] + point.y * m[7] + point.z * m[11] + m[15] * 1.0f;
  float px = 0.0f;
  float py = 0.0f;
  if (v3 > 1.1920928955078125e-07f) {
    px = t.win_half[0] + precise::divide(t.win_half[0] * v0, v3);
    py = t.win_half[1] + precise::divide(t.win_half[1] * v1, v3);
  }
  float x;
  float y;
  if (t.map_mode == 1) {
    x = px;
    y = py;
  }
  else {
    x = px - t.tex_mouse[0];
    y = py - t.tex_mouse[1];
  }
  x *= t.invradius;
  y *= t.invradius;
  if (t.use_rotation != 0) {
    const float angle = precise::atan2(y, x) + t.rotation;
    const float flen = precise::sqrt(x * x + y * y);
    x = flen * precise::cos(angle);
    y = flen * precise::sin(angle);
  }
  return stex_evaluate(t, pixels, float3(x, y, 0.0f)) + t.bias;
}

/**
 * #apply_brush_texture's color for a vertex at `position` with the area plane mapping (what the
 * vector displacement brush moves a vertex by, before its factor): 1 without a texture.
 */
static float3 sculpt_texture_rgb_area(constant SculptTexParams &t,
                                      device const uchar *pixels,
                                      const float3 position)
{
  if (t.enabled == 0) {
    return float3(1.0f);
  }
  float3 point = float3(position.x - t.plane_offset[0],
                        position.y - t.plane_offset[1],
                        position.z - t.plane_offset[2]);
  if (t.radial != 0) {
    point = stex_mul_m4_v3(t.symm_rot_inv, point);
  }
  if ((t.flip & 1) != 0) {
    point.x = -point.x;
  }
  if ((t.flip & 2) != 0) {
    point.y = -point.y;
  }
  if ((t.flip & 4) != 0) {
    point.z = -point.z;
  }
  const float3 local = stex_mul_m4_v3(t.local_mat, point);
  float x = local.x;
  float y = local.y;
  x *= t.size[0];
  y *= t.size[1];
  x += t.ofs[0];
  y += t.ofs[1];
  const float4 c = stex_evaluate_rgba(t, pixels, float3(x, y, 0.0f));
  /* `add_v3_fl(r_rgba, brush.texture_sample_bias)`. */
  return float3(c.x + t.bias, c.y + t.bias, c.z + t.bias);
}
)MSL";

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

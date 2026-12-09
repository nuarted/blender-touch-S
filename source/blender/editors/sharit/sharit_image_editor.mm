/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native Image Editor for Touch (style 1), stage S1 (View mode): a native canvas
 * (`sharit_editor_canvas`) over Blender's image, drawn with Blender's GPU texture of it and
 * Blender's OCIO display processor, with native navigation. Blender keeps all logic: the image and
 * its buffers, color management, every operator. On by default in Touch for what S1 covers (since
 * 2026-11-23, with the native Image Editor header in `sharit_header.mm`).
 *
 * S2 (UV mode): the UV overlay drawn natively; Blender's own UV tools get one-finger and Pencil
 * gestures whole through the canvas's hand-over to GHOST; what those tools draw while they run
 * (gestures, the transform's help line, proportional circle and snap, tool cursors, the stitch
 * preview, gizmos, the 2D cursor, the custom region) is drawn natively from their state. The
 * header text ("D: ...") is the native header's (`sharit_header.mm`).
 *
 * Not yet (later stages): Paint (S3), Mask and compositor gizmos (S4), display channels other
 * than color with alpha, UDIM arrays, images too big for one GPU texture (Blender draws those
 * meanwhile: the canvas declines them).
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <cstring>
#include <limits>
#include <map>

#include "BLI_math_matrix.hh"
#include "BLI_math_vector.hh"
#include "BLI_rect.hh"

#include "BLI_listbase.hh"
#include "BLI_math_color.hh"

#include "BLF_api.hh"

#include "BKE_brush.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_image.hh"
#include "BKE_image_gpu.hh"
#include "BKE_colortools.hh"

#include "DNA_image_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_gpencil_legacy.hh"
#include "ED_image.hh"
#include "BIF_glutil.hh"
#include "ED_paint.hh"
#include "ED_render.hh"
#include "ED_util.hh"
#include "RE_engine.h"
#include "RE_pipeline.h"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_image.hh"

#include "BLI_threads.hh"
#include "DRW_engine.hh"
#include "GPU_viewport.hh"
#include "GPU_framebuffer.hh"
#include "GPU_immediate.hh"
#include "GPU_immediate_util.hh"
#include "GPU_state.hh"
#include "GPU_texture.hh"

#include "IMB_cache.hh"
#include "IMB_colormanagement.hh"
#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "BKE_editmesh.hh"
#include "BKE_layer.hh"
#include "BKE_main.hh"
#include "BKE_scene.hh"
#include "BKE_mask.hh"
#include "DNA_mask_types.h"
#include "MEM_guardedalloc.h"
#include "BKE_attribute.hh"
#include "BKE_mesh.hh"
#include "BKE_object.hh"
#include "DEG_depsgraph_query.hh"
#include "DNA_layer_types.h"
#include "DNA_mesh_types.h"
#include "GPU_batch.hh"
#include "GPU_vertex_buffer.hh"
#include "BKE_paint.hh"
#include "BKE_paint_types.hh"
#include "DNA_brush_types.h"
#include "BKE_screen.hh"
#include "BLI_vector.hh"
#include "bmesh.hh"
#include "ED_uvedit.hh"
#include "GPU_matrix.hh"
#include "DNA_object_types.h"

#include "RNA_access.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "ED_gizmo_library.hh"

#include "DNA_workspace_types.h"
#include "BLI_string.hh"

#import "SKGlass.h"

#include "../sculpt_paint/paint_intern.hh"
#include "ED_mask.hh"

#include "../mask/mask_intern.hh"
#include "../uvedit/uvedit_intern.hh"
#include "WM_ios_input_table.hh"
#include "../space_image/image_intern.hh"
#include "../transform/transform.hh"
#include "../transform/transform_snap.hh"
#include "wm_event_system.hh"

#include "sharit_editor_canvas.hh"


namespace blender::ed::sharit::canvas {

/* -------------------------------------------------------------------- */
/** \name Shared image drawing (`sharit_editor_canvas.hh`)
 * \{ */

const ColorManagedDisplaySettings *color_settings(const ColorSource &color,
                                                  ColorManagedViewSettings &r_view)
{
  const ColorManagedDisplaySettings *display = color.display ? color.display :
                                                               &color.scene->display_settings;
  if (color.view) {
    r_view = *color.view;
  }
  else if (color.use_default_view) {
    BKE_color_managed_view_settings_init(&r_view, display, nullptr);
  }
  else {
    r_view = color.scene->view_settings;
  }
  return display;
}

/**
 * A theme color as Blender's image space shows it. The Overlay engine takes theme colors to linear
 * (`srgb_to_linearrgb`, overlay_instance.cc) and draws the background, the checker and the
 * overlays into the viewport's overlay texture; the display shader merges that texture after the
 * display transform and encodes the result with a plain 2.2 gamma (`OCIO_ProcessColor`'s overlay
 * merge, `gpu_shader_display_transform_frag.glsl`). So the view transform doesn't touch these
 * colors, and the piecewise sRGB decode against the 2.2 encode shows dark ones a little lighter:
 * the background (28 in the theme) shows as 34, the checker (38 and 51) as 42 and 54. The native
 * canvas shows them the same, so a mode drawn natively and one still Blender's look the same.
 * (Until 11-23 this ran the color through the display transform, which gives the raw theme color
 * back: found by the land test on the device.) `color` isn't needed for it and is kept for the
 * API.
 */
float4 theme_as_displayed(const int colorid, const ColorSource & /*color*/)
{
  float4 c;
  ui::theme::get_color_4fv(colorid, c);
  srgb_to_linearrgb_v4(c, c);
  return float4(powf(c.x, 1.0f / 2.2f), powf(c.y, 1.0f / 2.2f), powf(c.z, 1.0f / 2.2f), 1.0f);
}

/**
 * One of Blender's other display channels: Color (opaque, the colour times its alpha), or Alpha,
 * Red, Green or Blue (that channel in gray), as the image engine's
 * `image_engine_apply_parameters` gives them to the display transform. In two steps with
 * Blender's own shaders: the image into a frame of the target's size, in scene linear, its
 * colour times its alpha where Blender multiplies it (a straight texture whose alpha affects its
 * colour: by the blend); then that frame through the display shader, the channel picked by the
 * frame's swizzle, alpha 1.
 */
static void image_draw_channels(gpu::Texture *texture,
                                const float2 c00,
                                const float2 c11,
                                const ColorSource *display,
                                const int channels,
                                const bool multiply_alpha)
{
  int viewport[4];
  GPU_viewport_size_get_i(viewport);
  const int w = viewport[2], h = viewport[3];
  if (w <= 0 || h <= 0) {
    return;
  }
  /* The target's rectangle in the caller's coordinates (region pixels), from its matrices. */
  float4x4 mvp;
  GPU_matrix_model_view_projection_get(mvp.ptr());
  const float4x4 inv = math::invert(mvp);
  const float3 p0 = math::project_point(inv, float3(-1.0f, -1.0f, 0.0f));
  const float3 p1 = math::project_point(inv, float3(1.0f, 1.0f, 0.0f));
  if (fabsf(p1.x - p0.x) < 1e-6f || fabsf(p1.y - p0.y) < 1e-6f) {
    return;
  }
  static gpu::Texture *frame = nullptr;
  static gpu::FrameBuffer *frame_fb = nullptr;
  if (frame == nullptr || GPU_texture_width(frame) != w || GPU_texture_height(frame) != h) {
    if (frame) {
      GPU_texture_free(frame);
    }
    frame = GPU_texture_create_2d("sharit_image_channels",
                                  w,
                                  h,
                                  1,
                                  gpu::TextureFormat::SFLOAT_16_16_16_16,
                                  GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_SHADER_READ,
                                  nullptr);
    if (frame == nullptr) {
      return;
    }
  }
  /* 1. The image into the frame, rows bottom to top (the target's rows may run the other way:
   * the second step draws with the target's flip again). */
  gpu::FrameBuffer *target_fb = GPU_framebuffer_active_get();
  const bool flip = GPU_matrix_sharit_flip_y_get();
  GPU_framebuffer_ensure_config(&frame_fb, {GPU_ATTACHMENT_NONE, GPU_ATTACHMENT_TEXTURE(frame)});
  GPU_framebuffer_bind(frame_fb);
  GPU_matrix_sharit_flip_y_set(false);
  GPU_viewport(0, 0, w, h);
  GPU_scissor_test(false);
  GPU_framebuffer_clear_color(frame_fb, double4(0.0, 0.0, 0.0, 0.0));
  GPU_texture_swizzle_set(frame, "rgba");
  {
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    const uint texco = GPU_vertformat_attr_add(
        format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    GPU_blend(multiply_alpha ? GPU_BLEND_ALPHA : GPU_BLEND_NONE);
    immBindBuiltinProgram(GPU_SHADER_3D_IMAGE);
    immBindTextureSampler("image", texture, GPUSamplerState::default_sampler());
    immBegin(GPU_PRIM_TRI_FAN, 4);
    immAttr2f(texco, 0.0f, 0.0f);
    immVertex2f(pos, c00.x, c00.y);
    immAttr2f(texco, 1.0f, 0.0f);
    immVertex2f(pos, c11.x, c00.y);
    immAttr2f(texco, 1.0f, 1.0f);
    immVertex2f(pos, c11.x, c11.y);
    immAttr2f(texco, 0.0f, 1.0f);
    immVertex2f(pos, c00.x, c11.y);
    immEnd();
    immUnbindProgram();
    GPU_texture_unbind(texture);
  }
  /* 2. The frame's part under the image onto the target, through the display shader. */
  GPU_framebuffer_bind(target_fb);
  GPU_matrix_sharit_flip_y_set(flip);
  GPU_viewport(viewport[0], viewport[1], w, h);
  GPU_texture_swizzle_set(frame,
                          (channels & SI_SHOW_ALPHA) ? "aaa1" :
                          (channels & SI_SHOW_R)     ? "rrr1" :
                          (channels & SI_SHOW_G)     ? "ggg1" :
                          (channels & SI_SHOW_B)     ? "bbb1" :
                                                       "rgb1");
  const float2 t00((c00.x - p0.x) / (p1.x - p0.x), (c00.y - p0.y) / (p1.y - p0.y));
  const float2 t11((c11.x - p0.x) / (p1.x - p0.x), (c11.y - p0.y) / (p1.y - p0.y));
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  const uint texco = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
  GPU_blend(GPU_BLEND_NONE);
  auto quad = [&]() {
    immBegin(GPU_PRIM_TRI_FAN, 4);
    immAttr2f(texco, t00.x, t00.y);
    immVertex2f(pos, c00.x, c00.y);
    immAttr2f(texco, t11.x, t00.y);
    immVertex2f(pos, c11.x, c00.y);
    immAttr2f(texco, t11.x, t11.y);
    immVertex2f(pos, c11.x, c11.y);
    immAttr2f(texco, t00.x, t11.y);
    immVertex2f(pos, c00.x, c11.y);
    immEnd();
  };
  if (display == nullptr) {
    /* As it is, scene linear: for a target the display transform is applied to later (the color
     * target of Blender's viewport structure). */
    immBindBuiltinProgram(GPU_SHADER_3D_IMAGE);
    immBindTextureSampler("image", frame, GPUSamplerState::default_sampler());
    quad();
    immUnbindProgram();
    GPU_texture_unbind(frame);
    return;
  }
  ColorManagedViewSettings view_settings;
  const ColorManagedDisplaySettings *display_settings = color_settings(*display, view_settings);
  const float dither = display->use_default_view ? 0.0f : display->scene->r.dither_intensity;
  if (IMB_colormanagement_setup_glsl_draw(&view_settings, display_settings, dither, false)) {
    GPU_texture_filter_mode(frame, false);
    GPU_texture_extend_mode(frame, GPU_SAMPLER_EXTEND_MODE_EXTEND);
    GPU_texture_bind(frame, 0);
    quad();
    GPU_texture_unbind(frame);
    IMB_colormanagement_finish_glsl_draw();
  }
}

/**
 * The image as Blender's viewport structure takes it, for a client drawing through the host's
 * color and overlay targets (#ContentDrawer::draw_viewport):
 * - into the color target, scene linear, what the image engine writes
 *   (`image_engine_apply_parameters`): with "Color and Alpha" the color times its alpha and the
 *   alpha; with the other channels that channel (or the color times its alpha where Blender
 *   multiplies it), alpha 1;
 * - into the overlay, what the Overlay engine's background pass leaves under the picture
 *   (`overlay_background_frag.glsl`, "alpha under"): the transparency checker times one minus the
 *   picture's alpha, with alpha 0; nothing under an opaque picture.
 * Leaves the overlay target bound. (Declared in `sharit_editor_canvas.hh`: the compositor's
 * backdrop under the node canvas draws its Viewer image the same way.)
 */
void image_draw_viewport(Image *image,
                                ImageUser *iuser,
                                const float3x3 &image_to_target,
                                const int sima_channels,
                                gpu::FrameBuffer *color_fb,
                                gpu::FrameBuffer *overlay_fb,
                                const float4 *under_color)
{
  gpu::Texture *texture = image ? BKE_image_acquire_gpu_viewer_texture(image, iuser, true) :
                                  nullptr;
  if (texture == nullptr) {
    return;
  }
  bool premultiplied = false, alpha_affects_rgb = false;
  int channels = sima_channels;
  {
    void *lock = nullptr;
    ImBuf *ibuf = BKE_image_acquire_ibuf(image, iuser, &lock);
    premultiplied = BKE_image_has_gpu_texture_premultiplied_alpha(image, ibuf);
    channels = sima_channels & ED_space_image_get_display_channel_mask(ibuf);
    alpha_affects_rgb = IMB_alpha_affects_rgb(ibuf);
    BKE_image_release_ibuf(image, ibuf, lock);
  }
  const bool use_alpha = (channels & SI_USE_ALPHA) != 0;
  const bool multiply = !premultiplied &&
                        (use_alpha || ((channels & SI_SHOW_ALPHA) == 0 && alpha_affects_rgb));
  const float2 c00 = math::transform_point(image_to_target, float2(0.0f, 0.0f));
  const float2 c11 = math::transform_point(image_to_target, float2(1.0f, 1.0f));
  auto image_quad = [&]() {
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    const uint texco = GPU_vertformat_attr_add(
        format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_IMAGE);
    immBindTextureSampler("image", texture, GPUSamplerState::default_sampler());
    immBegin(GPU_PRIM_TRI_FAN, 4);
    immAttr2f(texco, 0.0f, 0.0f);
    immVertex2f(pos, c00.x, c00.y);
    immAttr2f(texco, 1.0f, 0.0f);
    immVertex2f(pos, c11.x, c00.y);
    immAttr2f(texco, 1.0f, 1.0f);
    immVertex2f(pos, c11.x, c11.y);
    immAttr2f(texco, 0.0f, 1.0f);
    immVertex2f(pos, c00.x, c11.y);
    immEnd();
    immUnbindProgram();
    GPU_texture_unbind(texture);
  };
  auto plain_rect = [&](const float4 &color) {
    const uint pos = GPU_vertformat_attr_add(
        immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(color);
    immRectf(pos, c00.x, c00.y, c11.x, c11.y);
    immUnbindProgram();
  };

  /* The picture. */
  GPU_framebuffer_bind(color_fb);
  if (use_alpha) {
    GPU_blend(multiply ? GPU_BLEND_ALPHA : GPU_BLEND_NONE);
    image_quad();
    GPU_blend(GPU_BLEND_NONE);
  }
  else {
    image_draw_channels(texture, c00, c11, nullptr, channels, multiply);
  }

  /* What shows under it. */
  GPU_framebuffer_bind(overlay_fb);
  GPU_blend(GPU_BLEND_NONE);
  if (use_alpha) {
    if (under_color != nullptr) {
      /* One color under the picture (the uniform color shader takes it to linear itself). */
      plain_rect(float4(under_color->x, under_color->y, under_color->z, 1.0f));
    }
    else {
      /* (The checker's shader writes its colors as they are: linear for this target.) */
      float4 primary, secondary;
      ui::theme::get_color_4fv(TH_TRANSPARENT_CHECKER_PRIMARY, primary);
      ui::theme::get_color_4fv(TH_TRANSPARENT_CHECKER_SECONDARY, secondary);
      srgb_to_linearrgb_v4(primary, primary);
      srgb_to_linearrgb_v4(secondary, secondary);
      primary.w = secondary.w = 1.0f;
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_2D_CHECKER);
      /* The squares as the Overlay engine's background pass has them: the theme's size times the
       * pixel size twice (`overlay_instance.cc` scales every size by it, and the shader takes
       * `sizes.checker * sizes.pixel`: 72 pixels on the iPad for the theme's 8), the primary
       * color in the square at the target's origin (this shader gives its `color2` there). The
       * squares count from the target's corner: the visible rectangle's here, the region's in
       * Blender. */
      immUniform4fv("color1", secondary);
      immUniform4fv("color2", primary);
      immUniform1i("size",
                   math::max(1,
                             int(ui::theme::get_value_f(TH_TRANSPARENT_CHECKER_SIZE) *
                                 U.pixelsize * U.pixelsize)));
      immRectf(pos, c00.x, c00.y, c11.x, c11.y);
      immUnbindProgram();
    }
    /* Times one minus the picture's alpha, then the overlay's own alpha back to 0 there. */
    GPU_blend(GPU_BLEND_OVERLAY_MASK_FROM_ALPHA);
    image_quad();
    GPU_blend(GPU_BLEND_NONE);
    GPU_color_mask(false, false, false, true);
    plain_rect(float4(0.0f, 0.0f, 0.0f, 0.0f));
    GPU_color_mask(true, true, true, true);
  }
  else {
    plain_rect(float4(0.0f, 0.0f, 0.0f, 0.0f));
  }
  GPU_texture_free(texture);
}

void image_draw(const bContext & /*C*/,
                gpu::Texture * /*target*/,
                Image *image,
                ImageUser *iuser,
                const ImageDrawParams &params,
                const ColorSource &color)
{
  if (image == nullptr || color.scene == nullptr) {
    return;
  }
  /* Blender's GPU texture of the image (a render result or the compositor's viewer too), scene
   * linear, as Blender's image engine draws it. */
  gpu::Texture *texture = BKE_image_acquire_gpu_viewer_texture(image, iuser, true);
  if (texture == nullptr) {
    return;
  }
  /* Its alpha as Blender stored it (`BKE_image_has_gpu_texture_premultiplied_alpha`): a
   * premultiplied texture goes through the display shader's pre-divide; a straight one (a byte
   * image, a generated one) doesn't, or its transparent pixels' leftover colour would show. The
   * shader's result is straight alpha either way. */
  bool premultiplied = false;
  /* The channels Blender's image engine would show (`get_shader_parameters`,
   * image_space_image.hh): the ones asked for that the buffer has. */
  int channels = SI_USE_ALPHA;
  bool has_alpha = false, alpha_affects_rgb = false;
  {
    void *lock = nullptr;
    ImBuf *ibuf = BKE_image_acquire_ibuf(image, iuser, &lock);
    premultiplied = BKE_image_has_gpu_texture_premultiplied_alpha(image, ibuf);
    if (params.channels_as_blender) {
      channels = params.channels & ED_space_image_get_display_channel_mask(ibuf);
      has_alpha = ibuf && ibuf->channels == 4;
      alpha_affects_rgb = IMB_alpha_affects_rgb(ibuf);
    }
    BKE_image_release_ibuf(image, ibuf, lock);
  }
  const float2 c00 = math::transform_point(params.image_to_target, float2(0.0f, 0.0f));
  const float2 c11 = math::transform_point(params.image_to_target, float2(1.0f, 1.0f));

  /* An opacity below 1 (the clone source): the picture under the quad goes to (1 - alpha) and the
   * frame's alpha to (1 - alpha) there; the image is then added "under" that alpha, so the result
   * is image * alpha + picture * (1 - alpha), with Blender's own blend modes and the display
   * shader as it is. The frame's alpha goes back to 1 after. */
  const float opacity = clamp_f(params.alpha, 0.0f, 1.0f);
  const bool see_through = opacity < 1.0f;
  /* Another display channel than Color and Alpha (`image_draw_channels`). Color of an image
   * without alpha is the same picture by the way below, and stays there. */
  const bool one_channel = (channels & (SI_SHOW_ALPHA | SI_SHOW_R | SI_SHOW_G | SI_SHOW_B)) != 0;
  if (!see_through && (channels & SI_USE_ALPHA) == 0 && (one_channel || has_alpha)) {
    image_draw_channels(texture,
                        c00,
                        c11,
                        &color,
                        channels,
                        alpha_affects_rgb && !premultiplied && (channels & SI_SHOW_ALPHA) == 0);
    GPU_texture_free(texture);
    return;
  }
  if (see_through) {
    if (opacity <= 0.0f) {
      GPU_texture_free(texture);
      return;
    }
    const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    GPU_blend(GPU_BLEND_ALPHA);
    immUniformColor4f(0.0f, 0.0f, 0.0f, opacity);
    immRectf(pos, c00.x, c00.y, c11.x, c11.y);
    GPU_blend(GPU_BLEND_NONE);
    GPU_color_mask(false, false, false, true);
    immUniformColor4f(0.0f, 0.0f, 0.0f, 1.0f - opacity);
    immRectf(pos, c00.x, c00.y, c11.x, c11.y);
    GPU_color_mask(true, true, true, true);
    immUnbindProgram();
  }

  if (params.alpha_checker && !see_through) {
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_2D_CHECKER);
    /* The checker as Blender's image space shows it (`theme_as_displayed`). */
    const float4 primary = theme_as_displayed(TH_TRANSPARENT_CHECKER_PRIMARY, color);
    const float4 secondary = theme_as_displayed(TH_TRANSPARENT_CHECKER_SECONDARY, color);
    immUniform4fv("color1", primary);
    immUniform4fv("color2", secondary);
    immUniform1i("size", int(ui::theme::get_value_f(TH_TRANSPARENT_CHECKER_SIZE)));
    GPU_blend(GPU_BLEND_NONE);
    immRectf(pos, c00.x, c00.y, c11.x, c11.y);
    immUnbindProgram();
  }
  GPU_blend(see_through ? GPU_BLEND_ALPHA_UNDER_PREMUL : GPU_BLEND_ALPHA);

  /* Blender's color management: the OCIO display shader from scene linear, as the viewport's own
   * display transform for an image space (`draw_color_management.cc`). */
  ColorManagedViewSettings view_settings;
  const ColorManagedDisplaySettings *display = color_settings(color, view_settings);
  const float dither = color.use_default_view ? 0.0f : color.scene->r.dither_intensity;
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  const uint texco = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
  if (IMB_colormanagement_setup_glsl_draw(&view_settings, display, dither, premultiplied)) {
    GPU_texture_filter_mode(texture, false);
    GPU_texture_extend_mode(texture,
                            params.repeat ? GPU_SAMPLER_EXTEND_MODE_REPEAT :
                                            GPU_SAMPLER_EXTEND_MODE_EXTEND);
    GPU_texture_bind(texture, 0);
    immBegin(GPU_PRIM_TRI_FAN, 4);
    immAttr2f(texco, 0.0f, 0.0f);
    immVertex2f(pos, c00.x, c00.y);
    immAttr2f(texco, 1.0f, 0.0f);
    immVertex2f(pos, c11.x, c00.y);
    immAttr2f(texco, 1.0f, 1.0f);
    immVertex2f(pos, c11.x, c11.y);
    immAttr2f(texco, 0.0f, 1.0f);
    immVertex2f(pos, c00.x, c11.y);
    immEnd();
    GPU_texture_unbind(texture);
    IMB_colormanagement_finish_glsl_draw();
  }
  GPU_blend(GPU_BLEND_NONE);
  if (see_through) {
    const uint pos2 = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    GPU_color_mask(false, false, false, true);
    immUniformColor4f(0.0f, 0.0f, 0.0f, 1.0f);
    immRectf(pos2, c00.x, c00.y, c11.x, c11.y);
    GPU_color_mask(true, true, true, true);
    immUnbindProgram();
  }
  GPU_texture_free(texture);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Mask splines (S4)
 *
 * A port of Blender's `mask_draw.cc` (`draw_mask_layers` and what it calls): the same data from
 * BKE's spline evaluation, the same colors and the theme's handle colors and sizes, in the same
 * order (the other layers, then the active one; per spline the feather, the curve, then the
 * points over it). Lines get their width from the preferences' pixel size, as the UV overlay's
 * here (Blender asks for 3 and 1 pixel lines, which the iPad's GPU draws one pixel wide).
 * \{ */

static float4 mask_rgb(const uchar rgb[4])
{
  return float4(rgb[0] / 255.0f, rgb[1] / 255.0f, rgb[2] / 255.0f, rgb[3] / 255.0f);
}

/** `mask_spline_color_get`. */
static void mask_spline_color(const MaskLayer *layer,
                              const MaskSpline *spline,
                              const bool selected,
                              uchar r_rgb[4])
{
  if (selected) {
    if (layer->act_spline == spline) {
      r_rgb[0] = r_rgb[1] = r_rgb[2] = 255;
    }
    else {
      r_rgb[0] = 255;
      r_rgb[1] = r_rgb[2] = 0;
    }
  }
  else {
    r_rgb[0] = 128;
    r_rgb[1] = r_rgb[2] = 0;
  }
  r_rgb[3] = 255;
}

/** `mask_spline_feather_color_get`. */
static void mask_feather_color(const bool selected, uchar r_rgb[4])
{
  r_rgb[0] = r_rgb[2] = 0;
  r_rgb[1] = selected ? 255 : 128;
  r_rgb[3] = 255;
}

/** `mask_color_active_tint`: the layers that aren't active go half way to gray. */
static void mask_active_tint(uchar r_rgb[4], const uchar rgb[4], const bool is_active)
{
  for (int i = 0; i < 3; i++) {
    r_rgb[i] = is_active ? rgb[i] : uchar((int(rgb[i]) + 128) / 2);
  }
  r_rgb[3] = rgb[3];
}

static void mask_polyline(const float (*points)[2],
                          const uint points_num,
                          const bool cyclic,
                          const float4 &color,
                          const float width_px,
                          const bool smooth = true)
{
  if (points_num < 2) {
    return;
  }
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  immUniform1f("lineWidth", width_px);
  immUniform1i("lineSmooth", smooth ? 1 : 0);
  immUniformColor4fv(color);
  immBegin(cyclic ? GPU_PRIM_LINE_LOOP : GPU_PRIM_LINE_STRIP, points_num);
  for (uint i = 0; i < points_num; i++) {
    immVertex2fv(pos, points[i]);
  }
  immEnd();
  if (!smooth) {
    /* (The shader keeps the setting: back to its default for whoever draws with it next.) */
    immUniform1i("lineSmooth", 1);
  }
  immUnbindProgram();
}

/** `mask_draw_curve_type`. */
static void mask_curve(const MaskSpline *spline,
                       const float (*points)[2],
                       const uint points_num,
                       const bool is_feather,
                       const bool is_active,
                       const uchar rgb_spline[4],
                       const int draw_type)
{
  const bool cyclic = (spline->flag & MASK_SPLINE_CYCLIC) != 0;
  const uchar rgb_black[4] = {0x00, 0x00, 0x00, 0xff};
  uchar rgb_tmp[4];
  switch (draw_type) {
    case MASK_DT_BLACK:
    case MASK_DT_WHITE: {
      rgb_tmp[0] = rgb_tmp[1] = rgb_tmp[2] = (draw_type == MASK_DT_BLACK) ? 0 : 255;
      rgb_tmp[3] = is_feather ? 64 : 128;
      if (is_feather) {
        for (int i = 0; i < 3; i++) {
          rgb_tmp[i] = uchar((short(rgb_tmp[i]) + short(rgb_spline[i])) / 2);
        }
      }
      mask_active_tint(rgb_tmp, rgb_tmp, is_active);
      mask_polyline(points, points_num, cyclic, mask_rgb(rgb_tmp), U.pixelsize);
      break;
    }
    case MASK_DT_DASH: {
      if (points_num < 2) {
        break;
      }
      float colors[2][4];
      mask_active_tint(rgb_tmp, rgb_spline, is_active);
      rgba_uchar_to_float(colors[0], rgb_tmp);
      mask_active_tint(rgb_tmp, rgb_black, is_active);
      rgba_uchar_to_float(colors[1], rgb_tmp);
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_LINE_DASHED_UNIFORM_COLOR);
      float viewport[4];
      GPU_viewport_size_get_f(viewport);
      immUniform2f("viewport_size", viewport[2] / UI_SCALE_FAC, viewport[3] / UI_SCALE_FAC);
      immUniform1i("colors_len", 2);
      immUniform4fv("color", colors[0]);
      immUniform4fv("color2", colors[1]);
      immUniform1f("dash_width", 4.0f);
      immUniform1f("udash_factor", 0.5f);
      immBegin(cyclic ? GPU_PRIM_LINE_LOOP : GPU_PRIM_LINE_STRIP, points_num);
      for (uint i = 0; i < points_num; i++) {
        immVertex2fv(pos, points[i]);
      }
      immEnd();
      immUnbindProgram();
      break;
    }
    case MASK_DT_OUTLINE:
    default: {
      mask_active_tint(rgb_tmp, rgb_black, is_active);
      mask_polyline(points, points_num, cyclic, mask_rgb(rgb_tmp), 3.0f * U.pixelsize);
      mask_active_tint(rgb_tmp, rgb_spline, is_active);
      mask_polyline(points, points_num, cyclic, mask_rgb(rgb_tmp), U.pixelsize);
      break;
    }
  }
}

/** Evaluated points (BKE's, in mask space) to region pixels, in place. */
static void mask_points_to_target(float (*points)[2], const uint points_num, const float3x3 &m)
{
  for (uint i = 0; i < points_num; i++) {
    const float2 p = math::transform_point(m, float2(points[i]));
    points[i][0] = p.x;
    points[i][1] = p.y;
  }
}

/** `draw_spline_curve`. */
static void mask_spline_curve(MaskLayer *layer,
                              MaskSpline *spline,
                              const MaskDrawParams &params,
                              const bool is_active)
{
  const uint resol = max_ii(BKE_mask_spline_feather_resolution(spline, params.width, params.height),
                            BKE_mask_spline_resolution(spline, params.width, params.height));
  const bool selected = (spline->flag & SELECT) && (layer->visibility_flag & MASK_HIDE_SELECT) == 0;
  const bool is_fill = (spline->flag & MASK_SPLINE_NOFILL) == 0;
  uint diff_num = 0;
  float (*diff_points)[2] = BKE_mask_spline_differentiate_with_resolution(spline, resol, &diff_num);
  if (diff_points == nullptr) {
    return;
  }
  uint feather_num = 0;
  float (*feather_points)[2] = BKE_mask_spline_feather_differentiated_points_with_resolution(
      spline, resol, is_fill, &feather_num);
  uchar rgb[4];
  mask_feather_color(selected, rgb);
  if (feather_points) {
    if (!is_fill && feather_num == diff_num) {
      /* An open spline has its feather on both sides: the mirrored one too. */
      float (*mirrored)[2] = MEM_new_array_uninitialized<float[2]>(feather_num, __func__);
      for (uint i = 0; i < feather_num; i++) {
        mirrored[i][0] = 2.0f * diff_points[i][0] - feather_points[i][0];
        mirrored[i][1] = 2.0f * diff_points[i][1] - feather_points[i][1];
      }
      mask_points_to_target(feather_points, feather_num, params.mask_to_target);
      mask_curve(spline, feather_points, feather_num, true, is_active, rgb, params.draw_type);
      mask_points_to_target(mirrored, feather_num, params.mask_to_target);
      mask_curve(spline, mirrored, feather_num, true, is_active, rgb, params.draw_type);
      MEM_delete(mirrored);
    }
    else {
      mask_points_to_target(feather_points, feather_num, params.mask_to_target);
      mask_curve(spline, feather_points, feather_num, true, is_active, rgb, params.draw_type);
    }
    MEM_delete(feather_points);
  }
  mask_spline_color(layer, spline, selected, rgb);
  mask_points_to_target(diff_points, diff_num, params.mask_to_target);
  mask_curve(spline, diff_points, diff_num, false, is_active, rgb, params.draw_type);
  MEM_delete(diff_points);
}

static void mask_point(const float2 &p, const float size, const float4 &color)
{
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_2D_POINT_UNIFORM_SIZE_UNIFORM_COLOR_AA);
  immUniform1f("size", size);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_POINTS, 1);
  immVertex2fv(pos, p);
  immEnd();
  immUnbindProgram();
}

static void mask_point_outlined(const float2 &p,
                                const float size,
                                const float4 &color,
                                const float4 &outline)
{
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_2D_POINT_UNIFORM_SIZE_UNIFORM_COLOR_OUTLINE_AA);
  immUniform1f("size", size);
  immUniform1f("outlineWidth", 1.5f);
  immUniform4fv("outlineColor", outline);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_POINTS, 1);
  immVertex2fv(pos, p);
  immEnd();
  immUnbindProgram();
}

static float4 mask_theme(const int colorid)
{
  float4 c;
  ui::theme::get_color_4fv(colorid, c);
  const float4 shown = theme_as_displayed(colorid, ColorSource());
  return float4(shown.x, shown.y, shown.z, 1.0f);
}

/** `draw_single_handle`. */
static void mask_handle(const MaskLayer *layer,
                        const MaskSplinePoint *point,
                        const eMaskWhichHandle which,
                        const int draw_type,
                        const float handle_size,
                        const float2 &point_pos,
                        const float2 &handle_pos)
{
  const BezTriple *bezt = &point->bezt;
  const char handle_type = ELEM(which, MASK_WHICH_HANDLE_STICK, MASK_WHICH_HANDLE_LEFT) ? bezt->h1 :
                                                                                         bezt->h2;
  if (handle_type == HD_VECT) {
    return;
  }
  const float segment[2][2] = {{point_pos.x, point_pos.y}, {handle_pos.x, handle_pos.y}};
  if (draw_type == MASK_DT_OUTLINE) {
    mask_polyline(segment, 2, false, float4(0x60 / 255.0f, 0x60 / 255.0f, 0x60 / 255.0f, 1.0f),
                  3.0f * U.pixelsize);
  }
  float4 line(0x60 / 255.0f, 0x60 / 255.0f, 0x60 / 255.0f, 1.0f);
  switch (handle_type) {
    case HD_FREE:
      line = mask_theme(TH_HANDLE_FREE);
      break;
    case HD_AUTO:
      line = mask_theme(TH_HANDLE_AUTO);
      break;
    case HD_ALIGN:
    case HD_ALIGN_DOUBLESIDE:
      line = mask_theme(TH_HANDLE_ALIGN);
      break;
  }
  mask_polyline(segment, 2, false, line, U.pixelsize);

  float4 color(1.0f, 1.0f, 1.0f, 1.0f); /* The active point's. */
  if (BKE_mask_point_is_handle_selected(point, which)) {
    if (point != layer->act_point) {
      color = mask_theme(TH_HANDLE_VERTEX_SELECT);
    }
  }
  else {
    color = mask_theme(TH_HANDLE_VERTEX);
  }
  mask_point_outlined(handle_pos, handle_size, float4(color.x, color.y, color.z, 0.25f), color);
}

/** `draw_spline_points`. */
static void mask_spline_points(MaskLayer *layer, MaskSpline *spline, const MaskDrawParams &params)
{
  if (spline->tot_point == 0) {
    return;
  }
  const float3x3 &m = params.mask_to_target;
  const bool selected = (spline->flag & SELECT) && (layer->visibility_flag & MASK_HIDE_SELECT) == 0;
  MaskSplinePoint *points_array = BKE_mask_spline_point_array(spline);
  const float handle_size = 2.0f * ui::theme::get_value_f(TH_HANDLE_VERTEX_SIZE) * U.pixelsize;
  const float4 white(1.0f, 1.0f, 1.0f, 1.0f);
  const float4 vertex = mask_theme(TH_HANDLE_VERTEX);
  const float4 vertex_select = mask_theme(TH_HANDLE_VERTEX_SELECT);

  /* Feather points. */
  int feather_num = 0;
  float (*feather_points)[2] = BKE_mask_spline_feather_points(spline, &feather_num);
  if (feather_points) {
    int f = 0;
    for (int i = 0; i < spline->tot_point; i++) {
      /* Not the deformed array: only the selection is read here (as Blender's). */
      const MaskSplinePoint *point = &spline->points[i];
      for (int j = 0; j <= point->tot_uw && f < feather_num; j++, f++) {
        const bool sel = (j == 0) ? BKE_mask_point_selected(point) :
                                    (point->uw[j - 1].flag & SELECT) != 0;
        const float4 &color = sel ? (point == layer->act_point ? white : vertex_select) : vertex;
        mask_point(math::transform_point(m, float2(feather_points[f])), 0.7f * handle_size, color);
      }
    }
    MEM_delete(feather_points);
  }

  /* Control points and their handles. */
  float2 min(FLT_MAX), max(-FLT_MAX);
  for (int i = 0; i < spline->tot_point; i++) {
    const MaskSplinePoint *point = &spline->points[i];
    const MaskSplinePoint *point_deform = &points_array[i];
    const float2 vert = math::transform_point(m, float2(point_deform->bezt.vec[1]));
    if (BKE_mask_point_handles_mode_get(point) == MASK_HANDLE_MODE_STICK) {
      float handle[2];
      BKE_mask_point_handle(point_deform, MASK_WHICH_HANDLE_STICK, handle);
      mask_handle(layer, point, MASK_WHICH_HANDLE_STICK, params.draw_type, handle_size, vert,
                  math::transform_point(m, float2(handle)));
    }
    else {
      float handle_left[2], handle_right[2];
      BKE_mask_point_handle(point_deform, MASK_WHICH_HANDLE_LEFT, handle_left);
      BKE_mask_point_handle(point_deform, MASK_WHICH_HANDLE_RIGHT, handle_right);
      mask_handle(layer, point, MASK_WHICH_HANDLE_LEFT, params.draw_type, handle_size, vert,
                  math::transform_point(m, float2(handle_left)));
      mask_handle(layer, point, MASK_WHICH_HANDLE_RIGHT, params.draw_type, handle_size, vert,
                  math::transform_point(m, float2(handle_right)));
    }
    const float4 &color = BKE_mask_point_selected_knot(point) ?
                              (point == layer->act_point ? white : vertex_select) :
                              vertex;
    mask_point(vert, 0.7f * handle_size, color);
    min = math::min(min, vert);
    max = math::max(max, vert);
  }

  /* A selected spline's middle mark. */
  if (selected) {
    const float4 mark = (layer->act_spline == spline) ? white : float4(1.0f, 1.0f, 0.0f, 1.0f);
    mask_point_outlined((min + max) * 0.5f, 4.0f * U.pixelsize, mark, float4(0.0f, 0.0f, 0.0f, 1.0f));
  }
}

static void mask_layer_splines(MaskLayer *layer, const MaskDrawParams &params, const bool is_active)
{
  for (MaskSpline &spline : layer->splines) {
    mask_spline_curve(layer, &spline, params, is_active);
    if ((layer->visibility_flag & MASK_HIDE_SELECT) == 0) {
      mask_spline_points(layer, &spline, params);
    }
  }
}

void mask_draw(const bContext & /*C*/, Mask *mask_eval, const MaskDrawParams &params)
{
  if (mask_eval == nullptr) {
    return;
  }
  GPU_blend(GPU_BLEND_ALPHA);
  GPU_program_point_size(true);
  MaskLayer *active = nullptr;
  for (const auto [i, layer] : mask_eval->masklayers.enumerate()) {
    if (layer.visibility_flag & MASK_HIDE_VIEW) {
      continue;
    }
    if (i == mask_eval->masklay_act) {
      active = &layer;
      continue;
    }
    mask_layer_splines(&layer, params, false);
  }
  if (active != nullptr) {
    mask_layer_splines(active, params, true);
  }
  GPU_program_point_size(false);
  GPU_blend(GPU_BLEND_NONE);
}

/**
 * True when Blender's left press at \a region_px would take a point of the mask: what
 * `mask.slide_point` looks for (`slide_point_customdata`, mask_ops.cc: a point or handle, a
 * feather point) and `mask.slide_spline_curvature` (a spline's segment), at their 19 pixels.
 */
bool mask_item_at(bContext &C, const float2 region_px)
{
  ScrArea *area = CTX_wm_area(&C);
  ARegion *region = CTX_wm_region(&C);
  Mask *mask = CTX_data_edit_mask(&C);
  if (mask == nullptr || area == nullptr || region == nullptr) {
    return false;
  }
  const float threshold = 19.0f;
  const int mval[2] = {int(region_px.x), int(region_px.y)};
  float co[2];
  ED_mask_mouse_pos(area, region, mval, co);
  if (ED_mask_point_find_nearest(&C, mask, co, threshold, nullptr, nullptr, nullptr, nullptr)) {
    return true;
  }
  if (ED_mask_feather_find_nearest(
          &C, mask, co, threshold, nullptr, nullptr, nullptr, nullptr, nullptr))
  {
    return true;
  }
  MaskLayer *layer = nullptr;
  MaskSpline *spline = nullptr;
  MaskSplinePoint *point = nullptr;
  float u = 0.0f;
  return ED_mask_find_nearest_diff_point(&C,
                                         mask,
                                         co,
                                         int(threshold),
                                         false,
                                         nullptr,
                                         true,
                                         false,
                                         &layer,
                                         &spline,
                                         &point,
                                         &u,
                                         nullptr);
}

bool mask_finger_reach(const bContext &C,
                       Mask *mask,
                       const float2 touch_px,
                       const float reach_px,
                       float2 &r_region_px)
{
  ScrArea *area = CTX_wm_area(&C);
  ARegion *region = CTX_wm_region(&C);
  if (mask == nullptr || area == nullptr || region == nullptr) {
    return false;
  }
  /* Blender's own pick at a region pixel, at the distance its select and slide operators use
   * (`mask_select.cc`, `mask_ops.cc`: 19 pixels), a point or handle first, then a feather point. */
  const float blender_threshold = 19.0f;
  auto blender_picks = [&](const float2 px) {
    const int mval[2] = {int(roundf(px.x)), int(roundf(px.y))};
    float co[2];
    ED_mask_mouse_pos(area, region, mval, co);
    return ED_mask_point_find_nearest(
               &C, mask, co, blender_threshold, nullptr, nullptr, nullptr, nullptr) != nullptr ||
           ED_mask_feather_find_nearest(
               &C, mask, co, blender_threshold, nullptr, nullptr, nullptr, nullptr, nullptr);
  };
  if (blender_picks(touch_px)) {
    return false; /* An exact hit is Blender's. */
  }

  /* The nearest thing Blender's pick looks at (as its two functions do: the evaluated mask's
   * points, their handles, the feather points; no hidden or unselectable layer), in whole region
   * pixels, as the event will carry it. */
  Depsgraph *depsgraph = CTX_data_ensure_evaluated_depsgraph(&C);
  Mask *mask_eval = DEG_get_evaluated(depsgraph, mask);
  if (mask_eval == nullptr) {
    return false;
  }
  float best_sq = reach_px * reach_px;
  float2 best_px = touch_px;
  bool found = false;
  auto consider = [&](const float co[2]) {
    float x, y;
    ED_mask_point_pos__reverse(area, region, co[0], co[1], &x, &y);
    const float2 px(roundf(x), roundf(y));
    const float dist_sq = math::distance_squared(px, touch_px);
    if (dist_sq <= best_sq) {
      best_sq = dist_sq;
      best_px = px;
      found = true;
    }
  };
  for (MaskLayer &layer : mask_eval->masklayers) {
    if (layer.visibility_flag & (MASK_HIDE_VIEW | MASK_HIDE_SELECT)) {
      continue;
    }
    for (MaskSpline &spline : layer.splines) {
      MaskSplinePoint *points = BKE_mask_spline_point_array(&spline);
      for (int i = 0; i < spline.tot_point; i++) {
        MaskSplinePoint *point = &points[i];
        consider(point->bezt.vec[1]);
        float handle[2];
        if (BKE_mask_point_handles_mode_get(point) == MASK_HANDLE_MODE_STICK) {
          BKE_mask_point_handle(point, MASK_WHICH_HANDLE_STICK, handle);
          consider(handle);
        }
        else {
          if (point->bezt.h1 != HD_VECT) {
            BKE_mask_point_handle(point, MASK_WHICH_HANDLE_LEFT, handle);
            consider(handle);
          }
          if (point->bezt.h2 != HD_VECT) {
            BKE_mask_point_handle(point, MASK_WHICH_HANDLE_RIGHT, handle);
            consider(handle);
          }
        }
      }
      int tot_feather = 0;
      float (*feather)[2] = BKE_mask_spline_feather_points(&spline, &tot_feather);
      for (int i = 0; i < tot_feather; i++) {
        consider(feather[i]);
      }
      if (feather != nullptr) {
        MEM_delete(feather);
      }
    }
  }
  /* Blender's pick has the last word: no move when it would take nothing there either. */
  if (!found || !blender_picks(best_px)) {
    return false;
  }
  r_region_px = best_px;
  return true;
}

/** \} */

}  // namespace blender::ed::sharit::canvas

/** The pixel readout while the Sample tool is held (Blender's info bar at the region's bottom,
 * `ED_image_draw_info`), as a glass capsule over the canvas. */
@interface SHImageReadout : SKGlassView
@property(nonatomic, strong) UILabel *label;
@end

@implementation SHImageReadout
- (instancetype)init
{
  self = [super initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  if (self) {
    _label = [[UILabel alloc] init];
    _label.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightMedium];
    _label.textColor = UIColor.labelColor;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
      [_label.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:18],
      [_label.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-18],
      [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
      [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
    ]];
    self.hidden = YES;
    self.userInteractionEnabled = NO;
    self.accessibilityLabel = @"Pixel sample";
  }
  return self;
}
@end

namespace blender::ed::sharit {

using namespace canvas;

/* -------------------------------------------------------------------- */
/** \name The space adapter: SpaceImage zoom and offset
 *
 * The editor's 2D space is the image's normalized space (0..1 over the image, as `region->v2d.cur`
 * and UV coordinates). Mapping and limits are Blender's own (`image_main_region_set_view2d`,
 * `sima_zoom_set` in `image_ops.cc`), kept in step with them.
 * \{ */

static SpaceImage *space_image_of(ScrArea *area)
{
  if (area == nullptr || area->spacetype != SPACE_IMAGE) {
    return nullptr;
  }
  return reinterpret_cast<SpaceImage *>(area->spacedata.first());
}

/** Image size in pixels with the aspect applied, as `image_main_region_set_view2d` uses it. */
static float2 image_size_aspect(SpaceImage *sima)
{
  int width, height;
  ED_space_image_get_size(sima, &width, &height);
  float2 size(width, height);
  if (Image *ima = ED_space_image(sima)) {
    if (ima->aspx > 0.0f) {
      size.y *= ima->aspy / ima->aspx;
    }
  }
  return size;
}

/** Region px -> image normalized space (the inverse of the image's placement). */
static float3x3 region_to_image(SpaceImage *sima, const ARegion &region)
{
  const float2 size = image_size_aspect(sima);
  const float winx = BLI_rcti_size_x(&region.winrct) + 1;
  const float winy = BLI_rcti_size_y(&region.winrct) + 1;
  const float corrective = std::numeric_limits<float>::epsilon() * 10e3f;
  const float x1 = (winx - sima->zoom * size.x) / 2.0f -
                   sima->zoom * (sima->xof + 0.5f - corrective);
  const float y1 = (winy - sima->zoom * size.y) / 2.0f -
                   sima->zoom * (sima->yof + 0.5f - corrective);
  float3x3 m = float3x3::identity();
  m[0][0] = 1.0f / (sima->zoom * size.x);
  m[1][1] = 1.0f / (sima->zoom * size.y);
  m[2][0] = -x1 / (sima->zoom * size.x);
  m[2][1] = -y1 / (sima->zoom * size.y);
  return m;
}

/** `image_main_region_set_view2d`'s result, for operators that read `region->v2d` between draws. */
static void view2d_update(SpaceImage *sima, ARegion &region)
{
  const float3x3 r2i = region_to_image(sima, region);
  const float2 a = math::transform_point(r2i, float2(0.0f, 0.0f));
  const float2 b = math::transform_point(
      r2i, float2(BLI_rcti_size_x(&region.winrct) + 1, BLI_rcti_size_y(&region.winrct) + 1));
  region.v2d.cur.xmin = a.x;
  region.v2d.cur.ymin = a.y;
  region.v2d.cur.xmax = b.x;
  region.v2d.cur.ymax = b.y;
}

class ImageAdapter : public SpaceAdapter {
 public:
  /* The area this adapter was made for (the host is removed with it). */
  ScrArea *area = nullptr;

  float3x3 region_to_view(const ARegion &region) const override
  {
    SpaceImage *sima = space_image_of(area);
    return sima ? region_to_image(sima, region) : float3x3::identity();
  }

  void pan(bContext &C_, ARegion &region, const float2 delta_px) override
  {
    SpaceImage *sima = CTX_wm_space_image(&C_);
    if (sima == nullptr || sima->zoom <= 0.0f) {
      return;
    }
    /* As `image.view_pan`: dragging right moves the image right. */
    sima->xof -= delta_px.x / sima->zoom;
    sima->yof -= delta_px.y / sima->zoom;
    this->store(sima, region);
  }

  void zoom(bContext &C_, ARegion &region, const float factor, const float2 about_px) override
  {
    SpaceImage *sima = CTX_wm_space_image(&C_);
    if (sima == nullptr || factor <= 0.0f) {
      return;
    }
    /* `sima_zoom_set` with the location under the fingers kept in place. */
    const float2 location = math::transform_point(region_to_image(sima, region), about_px);
    const float oldzoom = sima->zoom;
    sima->zoom = oldzoom * factor;
    int width, height;
    ED_space_image_get_size(sima, &width, &height);
    const float comp_image = std::max(width, height);
    const float comp_screen = std::max(BLI_rcti_size_x(&region.winrct),
                                       BLI_rcti_size_y(&region.winrct));
    if (comp_image * sima->zoom < comp_screen * (1.0f / 100.0f) && sima->zoom < oldzoom) {
      sima->zoom = oldzoom;
    }
    else if (comp_screen * 10.0f <= sima->zoom && sima->zoom > oldzoom) {
      sima->zoom = oldzoom;
    }
    float aspx, aspy;
    ED_space_image_get_aspect(sima, &aspx, &aspy);
    const float w = width * aspx;
    const float h = height * aspy;
    sima->xof += ((location.x - 0.5f) * w - sima->xof) * (sima->zoom - oldzoom) / sima->zoom;
    sima->yof += ((location.y - 0.5f) * h - sima->yof) * (sima->zoom - oldzoom) / sima->zoom;
    this->store(sima, region);
  }

 private:
  static void store(SpaceImage *sima, ARegion &region)
  {
    if (Image *ima = ED_space_image(sima)) {
      /* As `sima_zoom_set`: kept per image (switching images keeps each one's view). */
      ima->runtime->view_zoom = sima->zoom;
      ima->runtime->view_offset[0] = sima->xof;
      ima->runtime->view_offset[1] = sima->yof;
    }
    view2d_update(sima, region);
    ED_region_tag_redraw(&region);
  }
};

/** \} */

/* -------------------------------------------------------------------- */
/** \name What is under a touch (Blender's own picks, read only)
 * \{ */

/**
 * True when `uv.select` at \a region_px would find an element: the search of
 * `uv_mouse_select_multi` (uvedit_select.cc), by the same functions with the same distances (75
 * pixels, the 3 pixel penalty for selected elements, the island and inside-the-face second
 * passes). Nothing is selected or made active here.
 */
static bool uv_item_at(bContext &C, const float2 region_px)
{
  const ARegion *region = CTX_wm_region(&C);
  Scene *scene = CTX_data_scene(&C);
  ViewLayer *view_layer = CTX_data_view_layer(&C);
  if (region == nullptr || scene == nullptr || view_layer == nullptr) {
    return false;
  }
  const ToolSettings *ts = scene->toolsettings;
  Vector<Object *> objects = BKE_view_layer_array_from_objects_in_edit_mode_unique_data_with_uvs(
      *CTX_data_main(&C), scene, view_layer, nullptr);
  if (objects.is_empty()) {
    return false;
  }
  float co[2];
  ui::view2d_region_to_view(
      &region->v2d, int(region_px.x), int(region_px.y), &co[0], &co[1]);
  UvNearestHit hit = uv_nearest_hit_init_dist_px(&region->v2d, 75.0f);
  const float penalty_dist = 3.0f * U.pixelsize;
  int selectmode;
  if (ts->uv_flag & UV_FLAG_SELECT_SYNC) {
    selectmode = (ts->selectmode & SCE_SELECT_FACE) ? UV_SELECT_FACE :
                 (ts->selectmode & SCE_SELECT_EDGE) ? UV_SELECT_EDGE :
                                                      UV_SELECT_VERT;
  }
  else {
    selectmode = ts->uv_selectmode;
  }
  bool found = false;
  if (selectmode == UV_SELECT_FACE) {
    found = uv_find_nearest_face_multi(scene, objects, co, &hit);
    if (!found) {
      hit.dist_sq = FLT_MAX;
      found = uv_find_nearest_face_multi_ex(scene, objects, co, &hit, true);
    }
    return found;
  }
  if (selectmode == UV_SELECT_EDGE) {
    found = uv_find_nearest_edge_multi(scene, objects, co, penalty_dist, &hit);
  }
  else {
    found = uv_find_nearest_vert_multi(scene, objects, co, penalty_dist, &hit);
  }
  if (!found && ED_uvedit_select_island_check(ts)) {
    hit.dist_sq = FLT_MAX;
    found = uv_find_nearest_face_multi_ex(scene, objects, co, &hit, true);
  }
  return found;
}

/** True when a handle of one of Blender's gizmos in this region is at \a region_px, by Blender's
 * own pick, asked of the window manager (#WM_ios_gizmo_group_at). The navigation gizmo is not
 * drawn in the canvas (`draw_gizmos`): nothing to touch. */
static bool gizmo_at(bContext &C, const float2 region_px)
{
  const int mval[2] = {int(region_px.x), int(region_px.y)};
  const char *group = WM_ios_gizmo_group_at(&C, mval);
  return group != nullptr && !STREQ(group, "VIEW2D_GGT_navigate");
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Gestures (S1: View mode)
 * \{ */


class ImageGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  __strong SHImageReadout *readout = nil;

  ~ImageGestures() override
  {
    [readout removeFromSuperview];
  }

  /** The Sample tool (View mode's default): a drag samples the pixel under it continuously. */
  bool drag_claim(bContext &C, const Touch & /*start*/) override
  {
    const bToolRef *tref = CTX_wm_workspace(&C) ? WM_toolsystem_ref_from_context(&C) : nullptr;
    return tref && STREQ(tref->idname, "builtin.sample");
  }

  void drag(bContext &C, const DragPhase phase, const Touch &t) override
  {
    if (ELEM(phase, DragPhase::Ended, DragPhase::Cancelled)) {
      readout.hidden = YES;
      return;
    }
    this->sample(C, t);
  }

  const char *view_all_operator() const override
  {
    return "IMAGE_OT_view_all";
  }
  const char *menu_name(const Touch & /*t*/) const override
  {
    /* What Blender's right click opens in each mode: UV mode its UV context menu, Mask mode its
     * mask context menu (keymap "Mask Editing"); View mode has none in Blender, so the View menu
     * (frame all/selected, zoom ratios, render slots). Paint mode's is a panel (#long_press). */
    if (this->uv_mode()) {
      return "IMAGE_MT_uvs_context_menu";
    }
    if (this->mask_mode()) {
      return "IMAGE_MT_mask_context_menu";
    }
    return "IMAGE_MT_view";
  }

  /** Paint mode: Blender's right click opens the context panel `VIEW3D_PT_paint_texture_context_menu`
   * (keymap "Image Paint", `wm.call_panel`, kept open), shared with the 3D view's texture paint;
   * a panel, so not through the host's menu path. It opens where the finger is. */
  bool long_press(bContext &C, const Touch &t) override
  {
    if (!this->paint_mode() || this->annotate_tool()) {
      return false;
    }
    wmWindow *win = CTX_wm_window(&C);
    ARegion *region = CTX_wm_region(&C);
    if (win && region && win->runtime->eventstate) {
      win->runtime->eventstate->xy[0] = region->winrct.xmin + int(t.region_px.x);
      win->runtime->eventstate->xy[1] = region->winrct.ymin + int(t.region_px.y);
    }
    wmOperatorType *ot = WM_operatortype_find("WM_OT_call_panel", true);
    if (ot == nullptr) {
      return false;
    }
    PointerRNA ptr = WM_operator_properties_create_ptr(ot);
    RNA_string_set(&ptr, "name", "VIEW3D_PT_paint_texture_context_menu");
    RNA_boolean_set(&ptr, "keep_open", true);
    WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::InvokeRegionWin, &ptr, nullptr);
    WM_operator_properties_free(&ptr);
    return true;
  }

  /** S2: in UV mode, Blender's own UV tools take one-finger and Pencil drags and taps whole (select,
   * box/circle/lasso select, the transform tools and their gizmo, rip, UV sculpt, the 2D cursor,
   * annotations): the host hands them to GHOST's touch-to-event path. Two fingers still navigate
   * natively. */
  bool forward_to_blender(const Touch & /*start*/) const override
  {
    return (this->uv_mode() || this->paint_mode() || this->mask_mode() || this->annotate_tool()) &&
           !this->sample_tool();
  }

  /**
   * What is under a touch, for the input table (F4 step 3; decision 32: on empty content a finger
   * moves the view, on an item it touches its drag is Blender's left drag, the Pencil's drag is
   * always Blender's). "An item" is asked of Blender's own pick at Blender's own distance, and
   * only where Blender's left drag takes hold of what is under it:
   * - UV mode, the Tweak tool (`km_image_editor_tool_uv_select`: `uv.select` on the press with
   *   `select_passthrough`, then `transform.translate` on the drag): the element `uv.select`
   *   would pick (#uv_item_at). The Select Box, Circle and Lasso tools start their shape wherever
   *   the drag starts (`uv.select_box` has no pass-through), so nothing is an item to them.
   * - A handle of the active tool's gizmo (Move, Rotate, Scale, Transform), by Blender's own
   *   gizmo pick; beside the handles those tools run their fallback, Tweak unless the user
   *   chose another, so a UV is an item there too (#tweak_takes_press).
   * - Mask mode (`km_mask_editing`: `mask.slide_point`, `mask.slide_spline_curvature` on the
   *   press): a point, handle, feather point or spline segment those operators would take.
   * - Paint mode: a click paints, so a finger moves the view and its tap paints nothing.
   * The Sample tool stays native (`drag_claim`).
   */
  Under under(bContext &C, const Touch &t) override
  {
    if (this->sample_tool()) {
      return Under::Unconverted;
    }
    if (this->annotate_tool()) {
      return Under::Empty;
    }
    if (this->paint_mode()) {
      return Under::Paint;
    }
    if (this->mask_mode()) {
      return canvas::mask_item_at(C, t.region_px) ? Under::Item : Under::Empty;
    }
    if (this->uv_mode()) {
      if (gizmo_at(C, t.region_px)) {
        return Under::Item;
      }
      if (this->tweak_takes_press(CTX_data_scene(&C)) && uv_item_at(C, t.region_px)) {
        return Under::Item;
      }
      return Under::Empty;
    }
    return Under::Unconverted;
  }

  /** Mask mode: a finger reaches the mask's points, handles and feather points
   * (`canvas::mask_finger_reach`). The other modes pick at Blender's distances. */
  bool finger_reach(bContext &C,
                    const Touch &t,
                    const float reach_px,
                    float2 &r_region_px) override
  {
    if (!this->mask_mode() || this->annotate_tool()) {
      return false;
    }
    return canvas::mask_finger_reach(C, CTX_data_edit_mask(&C), t.region_px, reach_px, r_region_px);
  }

  /** The Sample tool is native in every mode (its readout is a native view). */
  bool sample_tool() const
  {
    return STREQ(this->tool_idname(), "builtin.sample");
  }

  /** The Annotate tools (S3b) are Blender's own in every mode: the strokes they make are drawn in
   * the canvas by `draw_annotations`. */
  bool annotate_tool() const
  {
    return STRPREFIX(this->tool_idname(), "builtin.annotate");
  }

  /** The active tool of this editor's mode ("" when there is none). */
  /** The editor's active tool in its mode. */
  const bToolRef *tool_ref() const
  {
    wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
    if (wm == nullptr || area == nullptr) {
      return nullptr;
    }
    for (wmWindow &win : wm->windows) {
      const bScreen *screen = WM_window_get_active_screen(&win);
      bool here = false;
      for (const ScrArea &a : screen ? screen->areabase : ListBaseT<ScrArea>{}) {
        here = here || &a == area;
      }
      if (!here) {
        continue;
      }
      WorkSpace *workspace = WM_window_get_active_workspace(&win);
      const SpaceImage *sima = reinterpret_cast<const SpaceImage *>(area->spacedata.first());
      bToolKey key = {SPACE_IMAGE, int(sima->mode)};
      return workspace ? WM_toolsystem_ref_find(workspace, &key) : nullptr;
    }
    return nullptr;
  }

  const char *tool_idname() const
  {
    const bToolRef *tref = this->tool_ref();
    return tref ? tref->idname : "";
  }

  /**
   * True when a left press takes hold of the UV under it and the drag moves it: the Tweak tool
   * (`km_image_editor_tool_uv_select`), or a tool whose fallback is Tweak where Blender reads
   * the fallback's keymap (`wm_event_get_keymap_from_toolsystem_ex`, wm_event_system.cc: the
   * tool has a fallback keymap, the scene's drag action is the fallback, and the tool has a
   * gizmo or asks for the fallback; beside the gizmo's handles the fallback's `uv.select` takes
   * the press and its `transform.translate` the drag, `_template_items_tool_select`).
   */
  bool tweak_takes_press(const Scene *scene) const
  {
    const bToolRef *tref = this->tool_ref();
    if (tref == nullptr) {
      return false;
    }
    if (STREQ(tref->idname, "builtin.select")) {
      return true;
    }
    const bToolRef_Runtime *rt = tref->runtime;
    return rt && rt->keymap_fallback[0] != '\0' && scene &&
           scene->toolsettings->workspace_tool_type == SCE_WORKSPACE_TOOL_FALLBACK &&
           ((rt->flag & TOOLREF_FLAG_FALLBACK_KEYMAP) || rt->gizmo_group[0] != '\0') &&
           STREQ(tref->idname_fallback, "builtin.select");
  }

  /** S4: Mask mode's tools are Blender's own (select, slide a point or a handle, add a point by a
   * drag, the transforms): handed over whole. */
  bool mask_mode() const
  {
    const SpaceImage *sima = area ? reinterpret_cast<const SpaceImage *>(area->spacedata.first()) :
                                    nullptr;
    return sima && sima->mode == SI_MODE_MASK;
  }

  /** S3: Paint mode's strokes are Blender's own (`paint.image_paint`), handed over whole with the
   * Pencil's pressure and tilt. */
  bool paint_mode() const
  {
    const SpaceImage *sima = area ? reinterpret_cast<const SpaceImage *>(area->spacedata.first()) :
                                    nullptr;
    return sima && sima->mode == SI_MODE_PAINT;
  }

  bool uv_mode() const
  {
    const SpaceImage *sima = area ? reinterpret_cast<const SpaceImage *>(area->spacedata.first()) :
                                    nullptr;
    return sima && sima->mode == SI_MODE_UV;
  }

 private:
  void sample(bContext &C, const Touch &t)
  {
    SpaceImage *sima = CTX_wm_space_image(&C);
    if (sima == nullptr || region == nullptr) {
      return;
    }
    const int mval[2] = {int(t.region_px.x), int(t.region_px.y)};
    float col[3];
    bool is_data = false;
    NSString *text;
    if (ED_space_image_color_sample(sima, region, mval, col, &is_data)) {
      int width, height;
      ED_space_image_get_size(sima, &width, &height);
      /* The pixel as Blender's own Sample tool finds it (`image_sample_apply`): the same integer
       * region position and View2D as the color above. */
      float fx, fy;
      ui::view2d_region_to_view(&region->v2d, mval[0], mval[1], &fx, &fy);
      text = [NSString stringWithFormat:@"X %d   Y %d    R %.3f   G %.3f   B %.3f",
                                        int(fx * width),
                                        int(fy * height),
                                        col[0],
                                        col[1],
                                        col[2]];
    }
    else {
      text = @"Outside the image";
    }
    if (readout == nil) {
      readout = [[SHImageReadout alloc] init];
      canvas::overlay_view_add(*region, (__bridge void *)readout);
    }
    readout.label.text = text;
    readout.hidden = NO;
    UIView *host = readout.superview;
    if (host) {
      const CGSize size = [readout systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
      readout.frame = CGRectMake(16, host.bounds.size.height - size.height - 16, size.width,
                                 size.height);
    }
  }
};

/** \} */

/* -------------------------------------------------------------------- */
/** \name Drawing
 * \{ */

/* -------------------------------------------------------------------- */
/** \name The UV overlay (S2): drawn natively from the edit meshes
 *
 * What Blender's overlay engine draws for the UV editor (`overlay_mesh.hh` `MeshUVs`), from the
 * same data and tests (`uvedit_face_visible_test`, `uvedit_edge_select_test`,
 * `uvedit_uv_select_test`), in Blender's theme colors and its default edge style (an outline
 * under the colored line). Sizes follow the preferences' pixel size.
 * \{ */

static float4 theme_color(const int id)
{
  /* As Blender's overlay shows it (`theme_as_displayed`), with the theme's alpha. */
  float4 c;
  ui::theme::get_color_4fv(id, c);
  const float4 shown = canvas::theme_as_displayed(id, canvas::ColorSource());
  return float4(shown.x, shown.y, shown.z, c.w);
}

/* -------------------------------------------------------------------- */
/** \name Tool feedback (S2): what Blender's running tools draw, drawn natively
 * \{ */

/** The 2D cursor (UV and Mask modes, as the overlay engine shows it: `is_cursor_visible_2d`): a
 * ring with four ticks, white with a dark edge. */
static void draw_2d_cursor(const SpaceImage *sima, const DrawInfo &info)
{
  const float2 c = math::transform_point(info.view_to_region, float2(sima->cursor[0], sima->cursor[1]));
  const float pt = info.point_px, r = 9.0f * pt;
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  for (int pass = 0; pass < 2; pass++) {
    immUniform1f("lineWidth", (pass == 0 ? 3.5f : 1.5f) * pt);
    if (pass == 0) {
      immUniformColor4f(0.0f, 0.0f, 0.0f, 0.5f);
    }
    else {
      immUniformColor4f(1.0f, 1.0f, 1.0f, 1.0f);
    }
    imm_draw_circle_wire_2d(pos, c.x, c.y, r, 32);
    immBegin(GPU_PRIM_LINES, 8);
    for (const float2 d : {float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1)}) {
      immVertex2f(pos, c.x + d.x * r * 0.45f, c.y + d.y * r * 0.45f);
      immVertex2f(pos, c.x + d.x * r * 1.45f, c.y + d.y * r * 1.45f);
    }
    immEnd();
  }
  immUnbindProgram();
  GPU_blend(GPU_BLEND_NONE);
}

/** The active tool's cursor where the finger or the hovering Pencil is, as its Python
 * `draw_cursor` draws it (`space_toolsystem_toolbar.py`): the UV sculpt brushes' circle (the brush
 * size) and Circle Select's circle (its radius), in pixels. */
static void draw_tool_cursor(const bContext &C, const DrawInfo &info)
{
  const ARegion *region = CTX_wm_region(&C);
  float2 p;
  if (region == nullptr || !canvas::pointer_px(*region, p)) {
    return;
  }
  bToolRef *tref = WM_toolsystem_ref_from_context(&C);
  if (tref == nullptr) {
    return;
  }
  float radius = 0.0f;
  if (STRPREFIX(tref->idname, "sculpt.uv_sculpt_")) {
    radius = CTX_data_scene(&C)->toolsettings->uvsculpt.size / 2.0f;
  }
  else if (STREQ(tref->idname, "builtin.select_circle")) {
    if (wmOperatorType *ot = WM_operatortype_find("UV_OT_select_circle", true)) {
      PointerRNA ptr;
      WM_toolsystem_ref_properties_ensure_from_operator(tref, ot, &ptr);
      radius = float(RNA_int_get(&ptr, "radius"));
    }
  }
  if (radius <= 0.0f) {
    return;
  }
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  for (int pass = 0; pass < 2; pass++) {
    immUniform1f("lineWidth", (pass == 0 ? 3.0f : 1.25f) * info.point_px);
    if (pass == 0) {
      immUniformColor4f(0.0f, 0.0f, 0.0f, 0.4f);
    }
    else {
      immUniformColor4f(1.0f, 1.0f, 1.0f, 0.95f);
    }
    imm_draw_circle_wire_2d(pos, p.x, p.y, radius, 48);
  }
  immUnbindProgram();
  GPU_blend(GPU_BLEND_NONE);
}

/**
 * Paint mode's brush ring (S3), as Blender's paint cursor draws it for 2D painting
 * (`paint_draw_cursor`, its `Cursor2D` case, drawn by the window manager under the canvas): at the
 * pointer, the brush's radius at the image's zoom; while a stroke with size pressure runs, the
 * pressed size inside and the full size at half strength; at the anchored place and size for an
 * anchored stroke. Not shown when the brush cursor is off or for the Fill brush, as there.
 */
static void draw_paint_cursor(const bContext &C, SpaceImage *sima, const DrawInfo &info)
{
  const ARegion *region = CTX_wm_region(&C);
  const Paint *paint = BKE_paint_get_active_from_context(&C);
  const Brush *brush = paint ? BKE_paint_brush_for_read(paint) : nullptr;
  float2 p;
  if (region == nullptr || brush == nullptr || paint->runtime == nullptr ||
      !canvas::pointer_px(*region, p))
  {
    return;
  }
  if ((paint->flags & PAINT_SHOW_BRUSH) == 0 ||
      brush->image_brush_type == IMAGE_PAINT_BRUSH_TYPE_FILL ||
      brush->stroke_method == BRUSH_STROKE_CURVE)
  {
    return;
  }
  float zoomx, zoomy;
  ED_space_image_get_zoom(sima, region, &zoomx, &zoomy);
  float radius = BKE_brush_radius_get(paint, brush) * max_ff(zoomx, zoomy);
  const bke::PaintRuntime &runtime = *paint->runtime;
  if (runtime.draw_anchored) {
    radius = float(runtime.anchored_size);
    p = runtime.anchored_initial_mouse;
  }
  if (radius <= 0.0f) {
    return;
  }
  const bool pressed = runtime.stroke_active && BKE_brush_use_size_pressure(brush);
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  /* A dark line under a white one (as the UV tools' cursors here): seen over any image. */
  for (int pass = 0; pass < 2; pass++) {
    immUniform1f("lineWidth", (pass == 0 ? 3.0f : 1.25f) * info.point_px);
    const float4 color = pass == 0 ? float4(0.0f, 0.0f, 0.0f, 0.4f) : float4(1.0f, 1.0f, 1.0f, 0.95f);
    if (pressed) {
      immUniformColor4fv(color);
      imm_draw_circle_wire_2d(pos, p.x, p.y, radius * runtime.size_pressure_value, 48);
      immUniformColor4f(color.x, color.y, color.z, color.w * 0.5f);
    }
    else {
      immUniformColor4fv(color);
    }
    imm_draw_circle_wire_2d(pos, p.x, p.y, radius, 48);
  }
  immUnbindProgram();
  GPU_blend(GPU_BLEND_NONE);
}

/**
 * The brush's texture, mask and stencil overlays in Paint mode (S3): Blender's own drawing of
 * them (`ED_paint_draw_alpha_overlay_region`, the paint cursor's overlay step: the brush's own
 * texture as a quad, content rather than interface), under the native ring. A stencil or a tiled
 * texture doesn't follow the pointer and shows without one; the ones that follow it are drawn
 * only while there is a pointer (given a place far outside the region otherwise).
 */
static void draw_paint_brush_overlays(const bContext &C)
{
  const ARegion *region = CTX_wm_region(&C);
  if (region == nullptr) {
    return;
  }
  float2 p;
  if (!canvas::pointer_px(*region, p)) {
    p = float2(-100000.0f);
  }
  ED_paint_draw_alpha_overlay_region(const_cast<bContext *>(&C), p);
}

/** This window's running paint stroke (`paint.image_paint`'s own data), or null. */
static const ed::sculpt_paint::PaintStroke *running_paint_stroke(const bContext &C)
{
  wmWindow *win = CTX_wm_window(&C);
  if (win == nullptr) {
    return nullptr;
  }
  for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
    if (handler_base.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op;
    if (op && op->type && op->customdata && STREQ(op->type->idname, "PAINT_OT_image_paint")) {
      /* `paint_invoke` stores its `PaintStroke *` there. */
      return static_cast<const ed::sculpt_paint::PaintStroke *>(op->customdata);
    }
  }
  return nullptr;
}

/**
 * A running stroke's helper line (S3), from the stroke's own state, where Blender's stroke cursors
 * draw it (`paint_draw_smooth_cursor`, `paint_draw_line_cursor` in `paint_stroke.cc`, drawn by the
 * window manager under the canvas): Stabilize Stroke's line from the pointer back to where the
 * paint is, and a Line stroke's line from its start to the pointer (or to its constrained end).
 */
static void draw_paint_stroke_line(const bContext &C, const DrawInfo &info)
{
  const ARegion *region = CTX_wm_region(&C);
  const ed::sculpt_paint::PaintStroke *stroke = running_paint_stroke(C);
  float2 p;
  if (region == nullptr || stroke == nullptr || stroke->brush == nullptr ||
      stroke->vc.region != region || !canvas::pointer_px(*region, p))
  {
    return;
  }
  const Brush &brush = *stroke->brush;
  float2 a, b;
  if (brush.stroke_method == BRUSH_STROKE_LINE) {
    a = stroke->last_mouse_position;
    b = stroke->constrain_line ? stroke->constrained_pos : p;
  }
  else if (ed::sculpt_paint::paint_supports_smooth_stroke(
               brush, stroke->paint_mode, BrushSwitchMode::None))
  {
    a = p;
    b = stroke->last_mouse_position;
  }
  else {
    return;
  }
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  for (int pass = 0; pass < 2; pass++) {
    immUniform1f("lineWidth", (pass == 0 ? 3.0f : 1.25f) * info.point_px);
    if (pass == 0) {
      immUniformColor4f(0.0f, 0.0f, 0.0f, 0.4f);
    }
    else {
      immUniformColor4f(1.0f, 1.0f, 1.0f, 0.95f);
    }
    immBegin(GPU_PRIM_LINES, 2);
    immVertex2fv(pos, a);
    immVertex2fv(pos, b);
    immEnd();
  }
  immUnbindProgram();
  GPU_blend(GPU_BLEND_NONE);
}

/**
 * Blender's 2D gizmos in this region (the UV Transform tool's arrows, cage and buttons): their
 * preparation runs as Blender's region draw would run it (`WM_gizmomap_prepare`: poll, refresh,
 * draw_prepare: the "gizmo-prepare pass"), so Blender's own highlighting and
 * picking of a handed-over touch stay right; each visible gizmo is drawn natively from its
 * matrix, size and color. The navigation gizmo is left out (native gestures navigate).
 */
static void draw_gizmos(const bContext &C, const DrawInfo &info)
{
  ARegion *region = CTX_wm_region(&C);
  wmGizmoMap *gzmap = region ? region->runtime->gizmo_map : nullptr;
  if (gzmap == nullptr) {
    return;
  }
  Vector<wmGizmo *> visible;
  WM_gizmomap_prepare(gzmap, &C, WM_GIZMOMAP_DRAWSTEP_2D, &visible);
  if (visible.is_empty()) {
    return;
  }
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  const float pt = info.point_px;
  for (wmGizmo *gz : visible) {
    if (STREQ(gz->parent_gzgroup->type->idname, "VIEW2D_GGT_navigate")) {
      continue;
    }
    float4x4 m;
    WM_gizmo_calc_matrix_final(gz, m.ptr());
    const bool highlight = (gz->state & WM_GIZMO_STATE_HIGHLIGHT) != 0;
    const float4 color = highlight ? float4(gz->color_hi) : float4(gz->color);
    auto at = [&](const float x, const float y, const float z) {
      return math::transform_point(m, float3(x, y, z)).xy();
    };
    const float2 origin = at(0.0f, 0.0f, 0.0f);
    const StringRefNull type = gz->type->idname;
    if (type == "GIZMO_GT_arrow_3d") {
      const float length = RNA_float_get(gz->ptr, "length");
      const float2 tip = at(0.0f, 0.0f, length);
      const float tip_len = math::length(tip - origin);
      const float2 dir = tip_len > 0.0f ? (tip - origin) / tip_len : float2(0.0f, 1.0f);
      const float2 side(-dir.y, dir.x);
      const bool box = RNA_enum_get(gz->ptr, "draw_style") == ED_GIZMO_ARROW_STYLE_BOX;
      immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
      immUniform2fv("viewportSize", &viewport[2]);
      immUniform1f("lineWidth", (highlight ? 3.0f : 2.0f) * pt);
      immUniformColor4fv(color);
      immBegin(GPU_PRIM_LINES, 2);
      immVertex2fv(pos, origin);
      immVertex2fv(pos, tip);
      immEnd();
      immUnbindProgram();
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4fv(color);
      const float h = 6.0f * pt;
      if (box) {
        immRectf(pos, tip.x - h * 0.7f, tip.y - h * 0.7f, tip.x + h * 0.7f, tip.y + h * 0.7f);
      }
      else {
        immBegin(GPU_PRIM_TRIS, 3);
        immVertex2fv(pos, tip + dir * h * 1.6f);
        immVertex2fv(pos, tip + side * h);
        immVertex2fv(pos, tip - side * h);
        immEnd();
      }
      immUnbindProgram();
    }
    else if (type == "GIZMO_GT_cage_2d") {
      float dims[2];
      RNA_float_get_array(gz->ptr, "dimensions", dims);
      const float2 c[4] = {at(-dims[0] / 2, -dims[1] / 2, 0), at(dims[0] / 2, -dims[1] / 2, 0),
                           at(dims[0] / 2, dims[1] / 2, 0), at(-dims[0] / 2, dims[1] / 2, 0)};
      immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
      immUniform2fv("viewportSize", &viewport[2]);
      immUniform1f("lineWidth", 1.5f * pt);
      immUniformColor4fv(color);
      immBegin(GPU_PRIM_LINE_LOOP, 4);
      for (const float2 &v : c) {
        immVertex2fv(pos, v);
      }
      immEnd();
      immUnbindProgram();
      /* Handles: corners and edge middles, touch-sized. */
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      const float h = 4.5f * pt;
      for (int i = 0; i < 4; i++) {
        for (const float2 &v : {c[i], (c[i] + c[(i + 1) % 4]) * 0.5f}) {
          immUniformColor4f(0.0f, 0.0f, 0.0f, 0.5f);
          immRectf(pos, v.x - h - pt, v.y - h - pt, v.x + h + pt, v.y + h + pt);
          immUniformColor4f(1.0f, 1.0f, 1.0f, 1.0f);
          immRectf(pos, v.x - h, v.y - h, v.x + h, v.y + h);
        }
      }
      immUnbindProgram();
    }
    else if (type == "GIZMO_GT_button_2d") {
      const float r = std::max(math::length(at(1.0f, 0.0f, 0.0f) - origin), 6.0f * pt);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4f(color.x, color.y, color.z, highlight ? 0.55f : 0.3f);
      imm_draw_circle_fill_2d(pos, origin.x, origin.y, r, 32);
      immUnbindProgram();
      immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
      immUniform2fv("viewportSize", &viewport[2]);
      immUniform1f("lineWidth", 1.5f * pt);
      immUniformColor4f(1.0f, 1.0f, 1.0f, 0.9f);
      imm_draw_circle_wire_2d(pos, origin.x, origin.y, r, 32);
      immUnbindProgram();
    }
  }
  GPU_blend(GPU_BLEND_NONE);
}

/** The UV custom region (packing and some UV tools work inside it; `draw_image_main_helpers`): its
 * rectangle in the 2D space, a dashed-looking light outline drawn as a thin tinted frame. */
static void draw_uv_custom_region(const rctf &r, const DrawInfo &info)
{
  const float2 a = math::transform_point(info.view_to_region, float2(r.xmin, r.ymin));
  const float2 b = math::transform_point(info.view_to_region, float2(r.xmax, r.ymax));
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  immUniform2fv("viewportSize", &viewport[2]);
  immUniform1f("lineWidth", 1.5f * info.point_px);
  immUniformColor4f(1.0f, 1.0f, 1.0f, 0.7f);
  imm_draw_box_wire_2d(pos, a.x, a.y, b.x, b.y);
  immUnbindProgram();
  GPU_blend(GPU_BLEND_NONE);
}

/** A running Stitch's preview (`stitch_draw`, through `ED_uvedit_stitch_preview_get`), with the
 * theme's stitch colors; points and edges touch-sized. */
static void draw_stitch_preview(const bContext &C, const DrawInfo &info)
{
  wmWindow *win = CTX_wm_window(&C);
  const wmOperator *stitch = nullptr;
  for (wmEventHandler &handler_base : win ? win->runtime->modalhandlers : ListBaseT<wmEventHandler>{}) {
    if (handler_base.type == WM_HANDLER_TYPE_OP) {
      const wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op;
      if (op && op->type && STREQ(op->type->idname, "UV_OT_stitch")) {
        stitch = op;
      }
    }
  }
  UVStitchPreview preview;
  if (stitch == nullptr || !ED_uvedit_stitch_preview_get(stitch, preview)) {
    return;
  }
  auto to_region = [&](const float2 &p) { return math::transform_point(info.view_to_region, p); };
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  const uint pos = GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  float col[4];
  auto tris = [&](const Vector<float2> &v, const int theme) {
    if (v.size() < 3) {
      return;
    }
    ui::theme::get_color_4fv(theme, col);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(col);
    immBegin(GPU_PRIM_TRIS, uint(v.size() / 3 * 3));
    for (int i = 0; i < v.size() / 3 * 3; i++) {
      immVertex2fv(pos, to_region(v[i]));
    }
    immEnd();
    immUnbindProgram();
  };
  auto lines = [&](const Vector<float2> &v, const int theme, const float width) {
    if (v.size() < 2) {
      return;
    }
    ui::theme::get_color_4fv(theme, col);
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    immUniform2fv("viewportSize", &viewport[2]);
    immUniform1f("lineWidth", width * info.point_px);
    immUniformColor4fv(col);
    immBegin(GPU_PRIM_LINES, uint(v.size() / 2 * 2));
    for (int i = 0; i < v.size() / 2 * 2; i++) {
      immVertex2fv(pos, to_region(v[i]));
    }
    immEnd();
    immUnbindProgram();
  };
  auto points = [&](const Vector<float2> &v, const int theme) {
    if (v.is_empty()) {
      return;
    }
    ui::theme::get_color_4fv(theme, col);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(col);
    for (const float2 &p : v) {
      const float2 r = to_region(p);
      imm_draw_circle_fill_2d(pos, r.x, r.y, 4.0f * info.point_px, 16);
    }
    immUnbindProgram();
  };
  tris(preview.static_tris, TH_STITCH_PREVIEW_ACTIVE);
  tris(preview.face_tris, TH_STITCH_PREVIEW_FACE);
  lines(preview.face_edges, TH_STITCH_PREVIEW_EDGE, 1.0f);
  if (preview.vert_mode) {
    points(preview.stitchable, TH_STITCH_PREVIEW_STITCHABLE);
    points(preview.unstitchable, TH_STITCH_PREVIEW_UNSTITCHABLE);
  }
  else {
    lines(preview.stitchable, TH_STITCH_PREVIEW_STITCHABLE, 2.5f);
    lines(preview.unstitchable, TH_STITCH_PREVIEW_UNSTITCHABLE, 2.5f);
  }
  GPU_blend(GPU_BLEND_NONE);
}

using transform::TransInfo;

/** The transform running in the window (a move, rotate or scale of UVs, a rip's move), if any. */
static TransInfo *running_transform(const bContext &C)
{
  wmWindow *win = CTX_wm_window(&C);
  if (win == nullptr) {
    return nullptr;
  }
  for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
    if (handler_base.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op;
    if (op && op->type && op->customdata && STRPREFIX(op->type->idname, "TRANSFORM_OT_")) {
      return static_cast<TransInfo *>(op->customdata);
    }
  }
  return nullptr;
}

/**
 * A running transform's feedback in this region, as Blender draws it for an image space
 * (`drawTransformView`, `transform_draw_cursor_draw`; constraint lines Blender doesn't draw here):
 * the help line from the pivot to the finger (scale, rotate), the proportional-editing circle and
 * the snap target. In Touch's style: the system tint, white with a dark edge for the help line.
 */
static void draw_transform_feedback(const bContext &C, const DrawInfo &info)
{
  TransInfo *t = running_transform(C);
  if (t == nullptr || t->region != CTX_wm_region(&C) || t->spacetype != SPACE_IMAGE) {
    return;
  }
  const float4 tint(0.0f, 122.0f / 255.0f, 1.0f, 1.0f);
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  const float pt = info.point_px;
  auto to_region = [&](const float x, const float y) {
    return math::transform_point(info.view_to_region,
                                 float2(x / t->aspect[0], y / t->aspect[1]));
  };
  const float2 center = to_region(t->center_global[0], t->center_global[1]);

  /* Proportional editing: its radius around the pivot (an ellipse for a non-square image). */
  if (t->flag & transform::T_PROP_EDIT) {
    const float2 rx = to_region(t->center_global[0] + t->prop_size, t->center_global[1]) - center;
    const float2 ry = to_region(t->center_global[0], t->center_global[1] + t->prop_size) - center;
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    immUniform2fv("viewportSize", &viewport[2]);
    immUniform1f("lineWidth", 1.5f * pt);
    immUniformColor4f(1.0f, 1.0f, 1.0f, 0.85f);
    immBegin(GPU_PRIM_LINE_LOOP, 64);
    for (int i = 0; i < 64; i++) {
      const float a = 2.0f * float(M_PI) * float(i) / 64.0f;
      immVertex2f(pos, center.x + cosf(a) * math::length(rx), center.y + sinf(a) * math::length(ry));
    }
    immEnd();
    immUnbindProgram();
  }

  /* The help line: pivot to finger, a dot at the pivot, a ring at the finger. */
  if (t->helpline != transform::HLP_NONE) {
    const float2 a(t->center2d[0], t->center2d[1]);
    const float2 b = t->mval;
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    immUniform2fv("viewportSize", &viewport[2]);
    for (int pass = 0; pass < 2; pass++) {
      immUniform1f("lineWidth", (pass == 0 ? 3.5f : 1.5f) * pt);
      if (pass == 0) {
        immUniformColor4f(0.0f, 0.0f, 0.0f, 0.45f);
      }
      else {
        immUniformColor4f(1.0f, 1.0f, 1.0f, 1.0f);
      }
      immBegin(GPU_PRIM_LINES, 2);
      immVertex2f(pos, a.x, a.y);
      immVertex2f(pos, b.x, b.y);
      immEnd();
      imm_draw_circle_wire_2d(pos, b.x, b.y, 14.0f * pt, 32);
    }
    immUnbindProgram();
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(tint);
    imm_draw_circle_fill_2d(pos, a.x, a.y, 4.0f * pt, 24);
    immUnbindProgram();
  }

  /* Snapping: the target found. */
  if (transform::transform_snap_is_active(t) && (t->tsnap.status & transform::SNAP_TARGET_FOUND)) {
    const float2 s = to_region(t->tsnap.snap_target[0], t->tsnap.snap_target[1]);
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    immUniform2fv("viewportSize", &viewport[2]);
    immUniform1f("lineWidth", 2.0f * pt);
    immUniformColor4fv(tint);
    imm_draw_circle_wire_2d(pos, s.x, s.y, 7.0f * pt, 24);
    immUnbindProgram();
  }
  GPU_blend(GPU_BLEND_NONE);
}

/** \} */

static void draw_uv_overlay(const bContext &C, SpaceImage *sima, const DrawInfo &info)
{
  Main *bmain = CTX_data_main(&C);
  Scene *scene = CTX_data_scene(&C);
  ViewLayer *view_layer = CTX_data_view_layer(&C);
  if (bmain == nullptr || scene == nullptr || view_layer == nullptr) {
    return;
  }
  const Vector<Object *> objects = BKE_view_layer_array_from_objects_in_edit_mode_unique_data_with_uvs(
      *bmain, scene, view_layer, nullptr);
  if (objects.is_empty()) {
    return;
  }
  const ToolSettings *ts = scene->toolsettings;
  const float opacity = sima->uv_opacity;
  const float4 wire = theme_color(TH_WIRE_EDIT);
  const float4 edge_sel = theme_color(TH_EDGE_SELECT);
  const float4 face = theme_color(TH_FACE);
  const float4 face_sel = theme_color(TH_FACE_SELECT);
  const float4 vert_sel = theme_color(TH_VERTEX_SELECT);
  const float vert_size = ui::theme::get_value_f(TH_VERTEX_SIZE) * U.pixelsize * 2.0f;
  const float facedot_size = ui::theme::get_value_f(TH_FACEDOT_SIZE) * U.pixelsize * 2.0f;
  const bool vert_mode = (ts->uv_flag & UV_FLAG_SELECT_SYNC) ?
                             (ts->selectmode & SCE_SELECT_VERTEX) :
                             (ts->uv_selectmode == UV_SELECT_VERT);
  const bool face_mode = (ts->uv_flag & UV_FLAG_SELECT_SYNC) ?
                             (ts->selectmode & SCE_SELECT_FACE) :
                             (ts->uv_selectmode == UV_SELECT_FACE);

  /* UV space -> region pixels, as the model matrix (Blender's matrices: the drawable's flip). */
  const float3x3 &m = info.view_to_region;
  float4x4 model = float4x4::identity();
  model[0][0] = m[0][0];
  model[0][1] = m[0][1];
  model[1][0] = m[1][0];
  model[1][1] = m[1][1];
  model[3][0] = m[2][0];
  model[3][1] = m[2][1];
  GPU_matrix_push();
  GPU_matrix_mul(model.ptr());
  GPU_blend(GPU_BLEND_ALPHA);

  for (Object *ob : objects) {
    BMEditMesh *em = BKE_editmesh_from_object(ob);
    if (em == nullptr || em->bm == nullptr) {
      continue;
    }
    BMesh *bm = em->bm;
    const BMUVOffsets offsets = BM_uv_map_offsets_get(bm);
    if (offsets.uv == -1) {
      continue;
    }
    BMIter iter, liter;
    BMFace *efa;
    BMLoop *l;

    /* Faces. */
    if ((sima->flag & SI_NO_DRAWFACES) == 0) {
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint col = GPU_vertformat_attr_add(format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_FLAT_COLOR);
      int tris = 0;
      BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
        if (uvedit_face_visible_test(scene, efa)) {
          tris += efa->len - 2;
        }
      }
      if (tris > 0) {
        immBegin(GPU_PRIM_TRIS, tris * 3);
        BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
          if (!uvedit_face_visible_test(scene, efa)) {
            continue;
          }
          float4 c = uvedit_face_select_test(scene, bm, efa) ? face_sel : face;
          c.w *= sima->uv_face_opacity * opacity;
          const float *uv0 = BM_ELEM_CD_GET_FLOAT_P(BM_FACE_FIRST_LOOP(efa), offsets.uv);
          BMLoop *la = BM_FACE_FIRST_LOOP(efa)->next;
          for (int i = 0; i < efa->len - 2; i++, la = la->next) {
            const float *uv1 = BM_ELEM_CD_GET_FLOAT_P(la, offsets.uv);
            const float *uv2 = BM_ELEM_CD_GET_FLOAT_P(la->next, offsets.uv);
            for (const float *uv : {uv0, uv1, uv2}) {
              immAttr4fv(col, c);
              immVertex3f(pos, uv[0], uv[1], 0.0f);
            }
          }
        }
        immEnd();
      }
      immUnbindProgram();
    }

    /* Edges: an outline, then the colored line (Blender's default "Outline" style). */
    {
      int edges = 0;
      BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
        if (uvedit_face_visible_test(scene, efa)) {
          edges += efa->len;
        }
      }
      if (edges > 0) {
        GPUVertFormat *format = immVertexFormat();
        const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
        const uint col = GPU_vertformat_attr_add(format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
        for (int pass = 0; pass < 2; pass++) {
          immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_FLAT_COLOR);
          float viewport[4];
          GPU_viewport_size_get_f(viewport);
          immUniform2f("viewportSize", viewport[2], viewport[3]);
          immUniform1f("lineWidth", (pass == 0 ? 3.0f : 1.0f) * U.pixelsize);
          immBegin(GPU_PRIM_LINES, edges * 2);
          BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
            if (!uvedit_face_visible_test(scene, efa)) {
              continue;
            }
            BM_ITER_ELEM (l, &liter, efa, BM_LOOPS_OF_FACE) {
              float4 c;
              if (pass == 0) {
                c = float4(0.0f, 0.0f, 0.0f, opacity);
              }
              else {
                c = uvedit_edge_select_test(scene, bm, l, offsets) ? edge_sel : wire;
                c.w *= opacity;
              }
              const float *a = BM_ELEM_CD_GET_FLOAT_P(l, offsets.uv);
              const float *b = BM_ELEM_CD_GET_FLOAT_P(l->next, offsets.uv);
              immAttr4fv(col, c);
              immVertex3f(pos, a[0], a[1], 0.0f);
              immAttr4fv(col, c);
              immVertex3f(pos, b[0], b[1], 0.0f);
            }
          }
          immEnd();
          immUnbindProgram();
        }
      }
    }

    /* Vertices (vertex mode) and face dots (face mode). */
    if (vert_mode || face_mode) {
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      for (int selected = 0; selected < 2; selected++) {
        immBindBuiltinProgram(GPU_SHADER_3D_POINT_UNIFORM_SIZE_UNIFORM_COLOR_AA);
        const float4 c = selected ? (face_mode ? face_sel : vert_sel) : float4(0, 0, 0, 1);
        immUniform4f("color", c.x, c.y, c.z, c.w * opacity);
        immUniform1f("size", face_mode ? facedot_size : vert_size);
        int count = 0;
        BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
          if (!uvedit_face_visible_test(scene, efa)) {
            continue;
          }
          if (face_mode) {
            count += (uvedit_face_select_test(scene, bm, efa) == bool(selected)) ? 1 : 0;
          }
          else {
            BM_ITER_ELEM (l, &liter, efa, BM_LOOPS_OF_FACE) {
              count += (uvedit_uv_select_test(scene, bm, l, offsets) == bool(selected)) ? 1 : 0;
            }
          }
        }
        if (count > 0) {
          immBegin(GPU_PRIM_POINTS, count);
          BM_ITER_MESH (efa, &iter, bm, BM_FACES_OF_MESH) {
            if (!uvedit_face_visible_test(scene, efa)) {
              continue;
            }
            if (face_mode) {
              if (uvedit_face_select_test(scene, bm, efa) != bool(selected)) {
                continue;
              }
              float2 center(0.0f);
              BM_ITER_ELEM (l, &liter, efa, BM_LOOPS_OF_FACE) {
                center += float2(BM_ELEM_CD_GET_FLOAT_P(l, offsets.uv));
              }
              center /= float(efa->len);
              immVertex3f(pos, center.x, center.y, 0.0f);
            }
            else {
              BM_ITER_ELEM (l, &liter, efa, BM_LOOPS_OF_FACE) {
                if (uvedit_uv_select_test(scene, bm, l, offsets) == bool(selected)) {
                  const float *uv = BM_ELEM_CD_GET_FLOAT_P(l, offsets.uv);
                  immVertex3f(pos, uv[0], uv[1], 0.0f);
                }
              }
            }
          }
          immEnd();
        }
        immUnbindProgram();
      }
    }
  }
  GPU_blend(GPU_BLEND_NONE);
  GPU_matrix_pop();
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The UV guide (S3c)
 *
 * In Paint and UV modes Blender's overlay shows the UVs of the active and the selected meshes that
 * aren't being edited: thin wires in the theme's UV shadow color at the editor's edge opacity (a
 * quarter of it for the objects that aren't the active one) over a face fill at the editor's face
 * opacity (`overlay_mesh.hh`, `MeshUVs::object_sync`, the `uv_wireframe` and face passes; off with
 * `SI_NO_DRAW_UV_GUIDE` and over a render result or viewer). Here: the same UVs (the evaluated
 * mesh's active UV map), kept as GPU batches per mesh and rebuilt when its UVs change.
 * \{ */

struct GuideBatches {
  const void *uv_data = nullptr;
  int corners = 0;
  int faces = 0;
  uint64_t stamp = 0;
  gpu::Batch *wires = nullptr;
  gpu::Batch *fill = nullptr;
};

static std::map<const Mesh *, GuideBatches> &guide_cache()
{
  static std::map<const Mesh *, GuideBatches> cache;
  return cache;
}

static void guide_discard(GuideBatches &entry)
{
  GPU_BATCH_DISCARD_SAFE(entry.wires);
  GPU_BATCH_DISCARD_SAFE(entry.fill);
  entry = GuideBatches();
}

/** The mesh's UV guide batches (null: no UV map or no faces). Called with the GPU context active. */
static const GuideBatches *guide_batches(const Mesh &mesh)
{
  const VArraySpan<float2> uvs = *mesh.attributes().lookup<float2>(
      mesh.active_or_default_uv_map_name(), bke::AttrDomain::Corner);
  const OffsetIndices<int> faces = mesh.faces();
  if (uvs.is_empty() || faces.is_empty() || uvs.size() != mesh.corners_num) {
    return nullptr;
  }
  /* A cheap stamp of the UVs (up to 4096 of them): the array can be written in place. */
  uint64_t stamp = 1469598103934665603ull;
  const int64_t step = std::max<int64_t>(1, uvs.size() / 4096);
  for (int64_t i = 0; i < uvs.size(); i += step) {
    uint32_t bits[2];
    memcpy(bits, &uvs[i], sizeof(bits));
    stamp = (stamp ^ bits[0]) * 1099511628211ull;
    stamp = (stamp ^ bits[1]) * 1099511628211ull;
  }
  auto &cache = guide_cache();
  if (cache.size() > 16 && cache.find(&mesh) == cache.end()) {
    /* Meshes come and go (evaluated copies): start over rather than keep stale ones. */
    for (auto &item : cache) {
      guide_discard(item.second);
    }
    cache.clear();
  }
  GuideBatches &entry = cache[&mesh];
  if (entry.wires && entry.uv_data == uvs.data() && entry.corners == int(uvs.size()) &&
      entry.faces == int(faces.size()) && entry.stamp == stamp)
  {
    return &entry;
  }
  guide_discard(entry);
  GPUVertFormat format = {0};
  GPU_vertformat_attr_add(&format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  /* Wires: every face's edges, as line pairs. */
  gpu::VertBuf *wire_vbo = GPU_vertbuf_create_with_format(format);
  GPU_vertbuf_data_alloc(*wire_vbo, uint(uvs.size()) * 2);
  MutableSpan<float3> wire = wire_vbo->data<float3>();
  int tris = 0;
  int64_t w = 0;
  for (const int f : faces.index_range()) {
    const IndexRange face = faces[f];
    tris += std::max<int>(0, int(face.size()) - 2);
    for (const int64_t c : face) {
      const int64_t next = (c == face.last()) ? face.first() : c + 1;
      wire[w++] = float3(uvs[c].x, uvs[c].y, 0.0f);
      wire[w++] = float3(uvs[next].x, uvs[next].y, 0.0f);
    }
  }
  /* The fill: a fan per face (as Blender's own UV face batch triangulates quads and n-gons). */
  gpu::VertBuf *fill_vbo = GPU_vertbuf_create_with_format(format);
  GPU_vertbuf_data_alloc(*fill_vbo, uint(std::max(tris, 1)) * 3);
  MutableSpan<float3> fill = fill_vbo->data<float3>();
  int64_t t = 0;
  for (const int f : faces.index_range()) {
    const IndexRange face = faces[f];
    for (int64_t i = 1; i + 1 < face.size(); i++) {
      for (const int64_t c : {face.first(), face.first() + i, face.first() + i + 1}) {
        fill[t++] = float3(uvs[c].x, uvs[c].y, 0.0f);
      }
    }
  }
  for (; t < fill.size(); t++) {
    fill[t] = float3(0.0f);
  }
  entry.uv_data = uvs.data();
  entry.corners = int(uvs.size());
  entry.faces = int(faces.size());
  entry.stamp = stamp;
  entry.wires = GPU_batch_create_ex(GPU_PRIM_LINES, wire_vbo, nullptr, GPU_BATCH_OWNS_VBO);
  entry.fill = GPU_batch_create_ex(GPU_PRIM_TRIS, fill_vbo, nullptr, GPU_BATCH_OWNS_VBO);
  return &entry;
}

static void draw_uv_guide(const bContext &C, SpaceImage *sima, const DrawInfo &info)
{
  if (!ELEM(sima->mode, SI_MODE_PAINT, SI_MODE_UV) || (sima->flag & SI_NO_DRAW_UV_GUIDE) ||
      (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS) == 0)
  {
    return;
  }
  const Image *image = sima->image;
  if (image && ELEM(image->type, IMA_TYPE_R_RESULT, IMA_TYPE_COMPOSITE)) {
    return;
  }
  const Scene *scene = CTX_data_scene(&C);
  ViewLayer *view_layer = CTX_data_view_layer(&C);
  Depsgraph *depsgraph = CTX_data_depsgraph_pointer(&C);
  if (scene == nullptr || view_layer == nullptr) {
    return;
  }
  BKE_view_layer_synced_ensure(*CTX_data_main(&C), scene, view_layer);
  const Object *active = BKE_view_layer_active_object_get(view_layer);

  const float3x3 &m = info.view_to_region;
  float4x4 model = float4x4::identity();
  model[0][0] = m[0][0];
  model[0][1] = m[0][1];
  model[1][0] = m[1][0];
  model[1][1] = m[1][1];
  model[3][0] = m[2][0];
  model[3][1] = m[2][1];
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  const float4 wire_color = theme_color(TH_UV_SHADOW);
  const float4 face_color = theme_color(TH_FACE);
  GPU_matrix_push();
  GPU_matrix_mul(model.ptr());
  GPU_blend(GPU_BLEND_ALPHA);
  for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
    Object *ob = base.object;
    if (ob == nullptr || ob->type != OB_MESH ||
        (base.flag & BASE_ENABLED_AND_VISIBLE_IN_DEFAULT_VIEWPORT) == 0 ||
        !((base.flag & BASE_SELECTED) || ob == active))
    {
      continue;
    }
    /* A mesh being edited in UV mode is the UV overlay's (`draw_uv_overlay`). */
    if (sima->mode == SI_MODE_UV && (ob->mode & OB_MODE_EDIT)) {
      continue;
    }
    const Object *ob_eval = depsgraph ? DEG_get_evaluated(depsgraph, ob) : nullptr;
    const Mesh *mesh = ob_eval ? BKE_object_get_evaluated_mesh(ob_eval) : nullptr;
    if (mesh == nullptr) {
      mesh = id_cast<const Mesh *>(ob->data);
    }
    const GuideBatches *batches = mesh ? guide_batches(*mesh) : nullptr;
    if (batches == nullptr) {
      continue;
    }
    if (sima->uv_face_opacity > 0.0f && batches->fill) {
      float4 c = face_color;
      c.w *= sima->uv_face_opacity;
      GPU_batch_program_set_builtin(batches->fill, GPU_SHADER_3D_UNIFORM_COLOR);
      GPU_batch_uniform_4fv(batches->fill, "color", c);
      GPU_batch_draw(batches->fill);
    }
    float4 c = wire_color;
    c.w = sima->uv_edge_opacity * (ob == active ? 1.0f : 0.25f);
    GPU_batch_program_set_builtin(batches->wires, GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    GPU_batch_uniform_4fv(batches->wires, "color", c);
    GPU_batch_uniform_2f(batches->wires, "viewportSize", viewport[2], viewport[3]);
    GPU_batch_uniform_1f(batches->wires, "lineWidth", U.pixelsize);
    GPU_batch_draw(batches->wires);
  }
  GPU_blend(GPU_BLEND_NONE);
  GPU_matrix_pop();
}

/** \} */

/**
 * Paint mode's clone source (S3b): with the Clone brush and a clone image, Blender's overlay
 * shows that image over the picture at the clone offset, see-through by the clone opacity
 * (`overlay_mesh.hh`, the brush stencil pass: a quad from `clone_offset`, the clone image's size
 * over the picture's). Here: the same image and place through `image_draw` with that opacity
 * (mixed by display values; Blender's merge mixes with a 2.2 gamma, so mid mixes differ a little).
 */
static void draw_clone_source(const bContext &C,
                              SpaceImage *sima,
                              const DrawInfo &info,
                              const ColorSource &color)
{
  if (sima->mode != SI_MODE_PAINT) {
    return;
  }
  ImagePaintSettings &settings = CTX_data_scene(&C)->toolsettings->imapaint;
  const Brush *brush = BKE_paint_brush_for_read(&settings.paint);
  if (brush == nullptr || brush->image_brush_type != IMAGE_PAINT_BRUSH_TYPE_CLONE ||
      settings.clone == nullptr)
  {
    return;
  }
  int width, height;
  ED_space_image_get_size(sima, &width, &height);
  float2 clone_size;
  BKE_image_get_size_fl(settings.clone, nullptr, clone_size);
  if (width <= 0 || height <= 0 || clone_size.x <= 0.0f || clone_size.y <= 0.0f) {
    return;
  }
  /* The clone image's own 0..1 square -> the picture's 0..1 space -> region pixels. */
  float3x3 place = float3x3::identity();
  place[0][0] = clone_size.x / float(width);
  place[1][1] = clone_size.y / float(height);
  place[2][0] = settings.clone_offset[0];
  place[2][1] = settings.clone_offset[1];
  ImageDrawParams params;
  params.image_to_target = info.view_to_region * place;
  params.alpha = settings.clone_alpha;
  image_draw(C, info.target, settings.clone, nullptr, params, color);
}

/* -------------------------------------------------------------------- */
/** \name Mask mode (S4)
 *
 * The mask's splines through the canvas's `mask_draw` (the port of `mask_draw.cc`), placed as
 * `ED_mask_draw_region` places them over the image, and the mask's overlay as the Overlay engine
 * shows it (`overlay_mesh.hh`, the paint-mask pass): the mask rasterized by BKE, as a gray picture
 * over the image ("Alpha Channel") or multiplied onto it by the blend factor ("Combined").
 * \{ */

/** The rasterized mask as a texture, kept until the mask, the size or the look changes (Blender
 * rasterizes on every redraw; a stamp of the mask's points saves that here). */
struct MaskOverlayCache {
  uint64_t stamp = 0;
  gpu::Texture *texture = nullptr;
};

static MaskOverlayCache &mask_overlay_cache()
{
  static MaskOverlayCache cache;
  return cache;
}

static uint64_t mask_stamp(const Mask *mask, const int width, const int height, const int mode,
                           const float factor)
{
  uint64_t stamp = 1469598103934665603ull;
  auto add = [&](const void *data, const size_t size) {
    const uchar *bytes = static_cast<const uchar *>(data);
    for (size_t i = 0; i < size; i++) {
      stamp = (stamp ^ bytes[i]) * 1099511628211ull;
    }
  };
  add(&width, sizeof(width));
  add(&height, sizeof(height));
  add(&mode, sizeof(mode));
  add(&factor, sizeof(factor));
  for (const MaskLayer &layer : mask->masklayers) {
    add(&layer.alpha, sizeof(layer.alpha));
    add(&layer.blend, sizeof(layer.blend));
    add(&layer.blend_flag, sizeof(layer.blend_flag));
    add(&layer.falloff, sizeof(layer.falloff));
    add(&layer.visibility_flag, sizeof(layer.visibility_flag));
    add(&layer.flag, sizeof(layer.flag));
    for (MaskSpline &spline : const_cast<MaskLayer &>(layer).splines) {
      /* Without the selection flag: selecting doesn't change the picture. */
      const short shape_flag = spline.flag & ~SELECT;
      add(&shape_flag, sizeof(shape_flag));
      add(&spline.offset_mode, sizeof(spline.offset_mode));
      add(&spline.weight_interp, sizeof(spline.weight_interp));
      const MaskSplinePoint *points = BKE_mask_spline_point_array(&spline);
      for (int i = 0; i < spline.tot_point; i++) {
        add(points[i].bezt.vec, sizeof(points[i].bezt.vec));
        add(&points[i].bezt.weight, sizeof(points[i].bezt.weight));
        add(&points[i].bezt.h1, sizeof(points[i].bezt.h1));
        add(&points[i].bezt.h2, sizeof(points[i].bezt.h2));
        for (int j = 0; j < points[i].tot_uw; j++) {
          add(&points[i].uw[j].u, sizeof(float));
          add(&points[i].uw[j].w, sizeof(float));
        }
      }
    }
  }
  return stamp;
}

static void draw_mask_overlay(Mask *mask_eval,
                              const SpaceImage *sima,
                              const int width,
                              const int height,
                              const DrawInfo &info)
{
  /* A preview: no larger than 2048 on a side (Blender rasterizes at the image's size). */
  const float shrink = math::min(1.0f, 2048.0f / float(math::max(width, height)));
  const int w = math::max(1, int(width * shrink)), h = math::max(1, int(height * shrink));
  const bool combined = sima->mask_info.overlay_mode == MASK_OVERLAY_COMBINED;
  const float opacity = combined ? sima->mask_info.blend_factor : 1.0f;
  MaskOverlayCache &cache = mask_overlay_cache();
  const uint64_t stamp = mask_stamp(mask_eval, w, h, int(combined), opacity);
  if (cache.texture == nullptr || cache.stamp != stamp) {
    if (cache.texture) {
      GPU_texture_free(cache.texture);
      cache.texture = nullptr;
    }
    float *buffer = MEM_new_array_uninitialized<float>(size_t(w) * size_t(h), __func__);
    MaskRasterHandle *handle = BKE_maskrasterize_handle_new();
    BKE_maskrasterize_handle_init(handle, mask_eval, w, h, true, true, true);
    BKE_maskrasterize_buffer(handle, w, h, buffer);
    BKE_maskrasterize_handle_free(handle);
    /* To what the screen shows: Blender's shader gives mix(1, mask, opacity) in linear, shown
     * through a 2.2 gamma (the overlay's merge; for "Combined", multiplied onto the linear image,
     * which is the same factor on the display values to that gamma). */
    uchar *bytes = MEM_new_array_uninitialized<uchar>(size_t(w) * size_t(h), __func__);
    for (size_t i = 0; i < size_t(w) * size_t(h); i++) {
      const float value = 1.0f + (clamp_f(buffer[i], 0.0f, 1.0f) - 1.0f) * opacity;
      bytes[i] = uchar(powf(value, 1.0f / 2.2f) * 255.0f + 0.5f);
    }
    cache.texture = GPU_texture_create_2d(
        "sharit_mask_overlay", w, h, 1, gpu::TextureFormat::UNORM_8, GPU_TEXTURE_USAGE_SHADER_READ,
        nullptr);
    if (cache.texture) {
      GPU_texture_update(cache.texture, GPU_DATA_UBYTE, bytes);
      GPU_texture_swizzle_set(cache.texture, "rrr1");
    }
    MEM_delete(bytes);
    MEM_delete(buffer);
    cache.stamp = stamp;
  }
  if (cache.texture == nullptr) {
    return;
  }
  const float2 c00 = math::transform_point(info.view_to_region, float2(0.0f, 0.0f));
  const float2 c11 = math::transform_point(info.view_to_region, float2(1.0f, 1.0f));
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  const uint texco = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
  GPU_blend(combined ? GPU_BLEND_MULTIPLY : GPU_BLEND_NONE);
  immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
  immUniformColor4f(1.0f, 1.0f, 1.0f, 1.0f);
  immBindTextureSampler("image", cache.texture, GPUSamplerState::default_sampler());
  immBegin(GPU_PRIM_TRI_FAN, 4);
  immAttr2f(texco, 0.0f, 0.0f);
  immVertex2f(pos, c00.x, c00.y);
  immAttr2f(texco, 1.0f, 0.0f);
  immVertex2f(pos, c11.x, c00.y);
  immAttr2f(texco, 1.0f, 1.0f);
  immVertex2f(pos, c11.x, c11.y);
  immAttr2f(texco, 0.0f, 1.0f);
  immVertex2f(pos, c00.x, c11.y);
  immEnd();
  immUnbindProgram();
  GPU_texture_unbind(cache.texture);
  GPU_blend(GPU_BLEND_NONE);
}

/** The mask of Mask mode with its evaluated copy and the frame's size (aspect applied, as
 * `ED_mask_draw_region` takes it). False when there is nothing to draw. */
static bool mask_of(const bContext &C, SpaceImage *sima, Mask *&r_mask_eval, float2 &r_size)
{
  if (sima->mode != SI_MODE_MASK || (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS) == 0) {
    return false;
  }
  Mask *mask = ED_space_image_get_mask(sima);
  if (mask == nullptr) {
    return false;
  }
  Depsgraph *depsgraph = CTX_data_depsgraph_pointer(&C);
  r_mask_eval = depsgraph ? DEG_get_evaluated(depsgraph, mask) : mask;
  int width, height;
  float aspx, aspy;
  ED_space_image_get_size(sima, &width, &height);
  ED_space_image_get_aspect(sima, &aspx, &aspy);
  r_size = float2(float(width), float(height) * (aspy / aspx));
  return r_mask_eval != nullptr && r_size.x >= 1.0f && r_size.y >= 1.0f;
}

static void draw_mask_picture(const bContext &C, SpaceImage *sima, const DrawInfo &info)
{
  Mask *mask_eval;
  float2 size;
  if (mask_of(C, sima, mask_eval, size) && (sima->mask_info.draw_flag & MASK_DRAWFLAG_OVERLAY)) {
    draw_mask_overlay(mask_eval, sima, int(size.x), int(size.y), info);
  }
}

static void draw_mask_splines(const bContext &C, SpaceImage *sima, const DrawInfo &info)
{
  Mask *mask_eval;
  float2 size;
  if (!mask_of(C, sima, mask_eval, size) || (sima->mask_info.draw_flag & MASK_DRAWFLAG_SPLINE) == 0)
  {
    return;
  }
  /* The mask's space is 0..1 over the frame's larger side, the frame centred in it
   * (`ED_mask_draw_region`'s frame offsets): to the image's 0..1, then to region pixels. */
  const float maxdim = math::max(size.x, size.y);
  float3x3 to_image = float3x3::identity();
  to_image[0][0] = maxdim / size.x;
  to_image[1][1] = maxdim / size.y;
  to_image[2][0] = -0.5f * (maxdim - size.x) / size.x;
  to_image[2][1] = -0.5f * (maxdim - size.y) / size.y;
  canvas::MaskDrawParams params;
  params.mask_to_target = info.view_to_region * to_image;
  params.width = int(size.x);
  params.height = int(size.y);
  params.draw_type = int(sima->mask_info.draw_type);
  canvas::mask_draw(C, mask_eval, params);
}

/** \} */

/**
 * Annotations (S3b): the strokes are the document's content, drawn by Blender's own stroke
 * drawing in its two passes, as the draw manager runs them for a 2D editor
 * (`drw_callbacks_post_scene_2D`): the strokes kept in the image's space with the view as the
 * matrix, then the ones kept in region pixels and the stroke being drawn.
 */
static void draw_annotations(const bContext &C, const SpaceImage *sima, const DrawInfo &info)
{
  if ((sima->flag & SI_SHOW_GPENCIL) == 0 || ED_annotation_data_get_active(&C) == nullptr) {
    return;
  }
  const float3x3 &m = info.view_to_region;
  float4x4 model = float4x4::identity();
  model[0][0] = m[0][0];
  model[0][1] = m[0][1];
  model[1][0] = m[1][0];
  model[1][1] = m[1][1];
  model[3][0] = m[2][0];
  model[3][1] = m[2][1];
  GPU_depth_test(GPU_DEPTH_NONE);
  GPU_matrix_push();
  GPU_matrix_mul(model.ptr());
  ED_annotation_draw_view2d(&C, true);
  GPU_matrix_pop();
  ED_annotation_draw_view2d(&C, false);
  GPU_blend(GPU_BLEND_NONE);
}

/* -------------------------------------------------------------------- */
/** \name Tiled images (UDIM)
 * \{ */

/** Where a tile sits in the image's space: ten to a row from 1001, each one unit square. */
static float2 udim_tile_place(const ImageTile &tile)
{
  return float2(float((tile.tile_number - 1001) % 10), float((tile.tile_number - 1001) / 10));
}

/**
 * The tiles' marks, as the Overlay engine draws them for a tiled image (`overlay_mesh.hh`, "UDIM
 * Overlay"): each tile's border in the background's color shaded by 60, the active tile's in the
 * face-select color and drawn last; with `labels`, each tile's number beside its lower left
 * corner instead (Blender's text cache: 10 pixels right and up, the widget font, that same shade
 * as the theme has it; the active tile's too: Blender only keeps from writing it twice). The
 * active tile's border is the theme's color as it is; Blender adds it onto what is under it by
 * the theme's alpha, in linear, which shows lighter over a light picture. The borders get their width from the preferences' pixel size, as
 * the UV overlay's here.
 */
static void draw_udim_tiles(const SpaceImage *sima,
                            const DrawInfo &info,
                            const bool labels,
                            const bool on_overlay = false)
{
  const Image *image = sima->image;
  if (image == nullptr || image->source != IMA_SRC_TILED) {
    return;
  }
  /* With overlays off Blender keeps the borders and leaves the numbers out (seen on the device,
   * 11-23). */
  if (labels && (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS) == 0) {
    return;
  }
  const ImageTile *active_tile = nullptr;
  int index = 0;
  for (const ImageTile &tile : image->tiles) {
    if (index++ == image->active_tile_index) {
      active_tile = &tile;
    }
  }
  if (labels) {
    uchar text_color[4];
    ui::theme::get_color_shade_4ubv(TH_BACK, 60, text_color);
    BLF_default_size(ui::style_get()->widget.points);
    const int font_id = BLF_set_default();
    BLF_disable(font_id, BLF_SHADOW);
    BLF_color4ubv(font_id, text_color);
    for (const ImageTile &tile : image->tiles) {
      const float2 corner = math::transform_point(info.view_to_region, udim_tile_place(tile));
      const std::string text = std::to_string(tile.tile_number);
      BLF_draw_default(
          float(int(corner.x) + 10), float(int(corner.y) + 10), 0.0f, text.c_str(), text.size());
    }
    GPU_blend(GPU_BLEND_NONE);
    return;
  }
  float4 border, selected;
  ui::theme::get_color_shade_4fv(TH_BACK, 60, border);
  if (on_overlay) {
    /* On the overlay target, as the Overlay engine writes them (its pass has no blending): the
     * theme's colors as they are (the shader takes them to linear), the border opaque, the
     * active tile's with the theme's alpha written as it is. Blender's merge then shows the
     * active border added onto the picture by that alpha: paler over a light picture. */
    border.w = 1.0f;
    ui::theme::get_color_4fv(TH_FACE_SELECT, selected);
  }
  else {
    srgb_to_linearrgb_v4(border, border);
    border = float4(powf(border.x, 1.0f / 2.2f),
                    powf(border.y, 1.0f / 2.2f),
                    powf(border.z, 1.0f / 2.2f),
                    1.0f);
    selected = theme_color(TH_FACE_SELECT);
    selected.w = 1.0f;
  }
  auto tile_border = [&](const ImageTile &tile, const float4 &color) {
    const float2 o = udim_tile_place(tile);
    const float2 corners[4] = {o, o + float2(1.0f, 0.0f), o + float2(1.0f, 1.0f),
                               o + float2(0.0f, 1.0f)};
    float points[4][2];
    for (int i = 0; i < 4; i++) {
      const float2 p = math::transform_point(info.view_to_region, corners[i]);
      points[i][0] = p.x;
      points[i][1] = p.y;
    }
    /* (Hard edges on the overlay: written without blending, a soft edge's alpha would let the
     * picture through beside the line.) */
    canvas::mask_polyline(points, 4, true, color, U.pixelsize, !on_overlay);
  };
  GPU_blend(GPU_BLEND_NONE);
  for (const ImageTile &tile : image->tiles) {
    tile_border(tile, border);
  }
  if (active_tile) {
    tile_border(*active_tile, selected);
  }
}

/** \} */

}  // namespace blender::ed::sharit

/* -------------------------------------------------------------------- */
/** \name What Blender's region draw adds after the picture (`image_main_region_draw`)
 * \{ */

/* (A render's status line, Blender's bar at the region's top, is the host's native status line:
 * `canvas::status_text_set`.) */

namespace blender::ed::sharit {

/** The picture's origin in region pixels and its zoom, as Blender's own helpers take them. */
static void image_origin_zoom(SpaceImage *sima, ARegion *region, int r_origin[2], float r_zoom[2])
{
  ui::view2d_view_to_region(&region->v2d, 0.0f, 0.0f, &r_origin[0], &r_origin[1]);
  ED_space_image_get_zoom(sima, region, &r_zoom[0], &r_zoom[1]);
}

/**
 * A render shown in the editor (`draw_render_info`): the parts being rendered, marked at their
 * corners in the face-select color as Blender marks them; the render's status line is returned
 * for the native capsule (empty: none).
 */
static std::string draw_render_marks(const bContext &C, SpaceImage *sima, ARegion *region)
{
  Image *image = ED_space_image(sima);
  if (image == nullptr || image->source != IMA_SRC_VIEWER || image->type != IMA_TYPE_R_RESULT) {
    return "";
  }
  Scene *scene = sima->iuser.scene;
  Scene *stats_scene = ED_render_job_get_scene(&C);
  if (stats_scene == nullptr) {
    stats_scene = scene;
  }
  std::string text;
  if (stats_scene) {
    RenderResult *rr = BKE_image_acquire_renderresult(stats_scene, image);
    if (rr && rr->text) {
      text = rr->text;
    }
    BKE_image_release_renderresult(stats_scene, image, rr);
  }
  Render *re = scene ? RE_GetSceneRender(scene) : nullptr;
  if (re) {
    int total_tiles = 0;
    const rcti *tiles = RE_engine_get_current_tiles(re, &total_tiles);
    if (total_tiles) {
      int origin[2];
      float zoom[2];
      image_origin_zoom(sima, region, origin, zoom);
      GPU_matrix_push();
      GPU_matrix_translate_2f(origin[0], origin[1]);
      GPU_matrix_scale_2f(zoom[0], zoom[1]);
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformThemeColor(TH_FACE_SELECT);
      GPU_line_width(1.0f);
      for (int i = 0; i < total_tiles; i++) {
        immDrawBorderCorners(pos, &tiles[i], zoom[0], zoom[1]);
      }
      immUnbindProgram();
      GPU_matrix_pop();
    }
  }
  return text;
}

/** The image's metadata above and below it (`SI_DRAW_METADATA`), by Blender's own drawing. */
static void draw_image_metadata(SpaceImage *sima, ARegion *region)
{
  if ((sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS) == 0 || (sima->flag & SI_DRAW_METADATA) == 0)
  {
    return;
  }
  /* (The zoom first: it locks the image for a moment, as Blender's region draw notes.) */
  int origin[2];
  float zoom[2];
  image_origin_zoom(sima, region, origin, zoom);
  void *lock = nullptr;
  ImBuf *ibuf = ED_space_image_acquire_buffer(sima, &lock, 0, false);
  if (ibuf) {
    rctf frame;
    BLI_rctf_init(&frame, 0.0f, ibuf->x, 0.0f, ibuf->y);
    ED_region_image_metadata_draw(origin[0], origin[1], ibuf, &frame, zoom[0], zoom[1]);
  }
  ED_space_image_release_buffer(sima, ibuf, lock);
  GPU_blend(GPU_BLEND_NONE);
}

/** The scopes' sample line (`draw_image_sample_line`), kept in the image's space. */
static void draw_sample_line(SpaceImage *sima, const DrawInfo &info)
{
  if ((sima->sample_line_hist.flag & HISTO_FLAG_SAMPLELINE) == 0) {
    return;
  }
  const float3x3 &m = info.view_to_region;
  float4x4 model = float4x4::identity();
  model[0][0] = m[0][0];
  model[0][1] = m[0][1];
  model[1][0] = m[1][0];
  model[1][1] = m[1][1];
  model[3][0] = m[2][0];
  model[3][1] = m[2][1];
  GPU_matrix_push();
  GPU_matrix_mul(model.ptr());
  draw_image_sample_line(sima);
  GPU_matrix_pop();
}

/** \} */

/**
 * The frame strip (interface, so native; 2026-11-24): what `draw_image_cache` draws
 * along the region's bottom, said to the host instead (`canvas::frame_strip_set`): for an image
 * sequence or a movie the cached frames; in Mask mode the active mask layer's shape keys; the
 * scene's current frame. None for a still image outside Mask mode, as in Blender.
 */
static void image_frame_strip_set(const bContext &C, SpaceImage *sima, ARegion *region)
{
  const Scene *scene = CTX_data_scene(&C);
  ScrArea *area = CTX_wm_area(&C);
  const bool show = scene != nullptr && ED_space_image_show_cache(sima);
  if (area) {
    /* (As `draw_image_cache`: the floating region keeps clear of the strip.) */
    ED_area_hud_region_set_padding_flag(area, region, show);
  }
  if (!show) {
    canvas::frame_strip_set(*region, nullptr);
    return;
  }
  canvas::FrameStrip strip;
  strip.sfra = scene->r.sfra;
  strip.efra = scene->r.efra;
  strip.cfra = scene->r.cfra;
  strip.change_frame_operator = "IMAGE_OT_change_frame";
  Image *image = ED_space_image(sima);
  if (image != nullptr && image->runtime->cache != nullptr &&
      ELEM(image->source, IMA_SRC_SEQUENCE, IMA_SRC_MOVIE))
  {
    int num_segments = 0;
    int *points = nullptr;
    std::scoped_lock lock(image->runtime->cache_mutex);
    IMB_cache_get_cache_segments(image->runtime->cache, IMB_PROXY_NONE, 0, &num_segments, &points);
    /* (The cache counts the image's own frames: the image user's offset from the scene's.) */
    const int offset = sima->iuser.offset;
    for (int a = 0; a < num_segments; a++) {
      const int from = math::max(points[a * 2] - offset, strip.sfra);
      const int to = math::min(points[a * 2 + 1] - offset, strip.efra);
      if (from <= to) {
        strip.ranges.push_back({from, to, canvas::FrameStripKind::Cached});
      }
    }
  }
  if (sima->mode == SI_MODE_MASK) {
    if (Mask *mask = ED_space_image_get_mask(sima)) {
      if (const MaskLayer *layer = BKE_mask_layer_active(mask)) {
        for (const MaskLayerShape &shape : layer->splines_shapes) {
          if (shape.frame >= strip.sfra && shape.frame <= strip.efra) {
            canvas::frame_strip_add(strip.ranges, shape.frame, canvas::FrameStripKind::MaskKey);
          }
        }
      }
    }
  }
  canvas::frame_strip_set(*region, &strip);
}

/** A compositor's Viewer image with the overlays on, in View or Mask mode (where Blender shows its
 * render region and Text Info). */
static bool viewer_extras_shown(const SpaceImage *sima, const Image *image)
{
  return image && image->source == IMA_SRC_VIEWER && image->type == IMA_TYPE_COMPOSITE &&
         (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS) && ELEM(sima->mode, SI_MODE_MASK, SI_MODE_VIEW);
}

/** The render region over a compositor's Viewer image, as `image_main_region_draw` draws it. */
static void draw_viewer_render_region(const bContext &C, SpaceImage *sima, ARegion *region)
{
  Scene *scene = CTX_data_scene(&C);
  Image *image = ED_space_image(sima);
  if (scene == nullptr || region == nullptr || !viewer_extras_shown(sima, image) ||
      (sima->overlay.flag & SI_OVERLAY_DRAW_RENDER_REGION) == 0)
  {
    return;
  }
  int render_size_x, render_size_y;
  BKE_render_resolution(&scene->r, true, &render_size_x, &render_size_y);
  float zoomx, zoomy;
  ED_space_image_get_zoom(sima, region, &zoomx, &zoomy);
  int width, height;
  ED_space_image_get_size(sima, &width, &height);
  const int center_x = width / 2, center_y = height / 2;
  int x, y;
  rcti render_region;
  BLI_rcti_init(&render_region, center_x, render_size_x + center_x, center_y, render_size_y + center_y);
  ui::view2d_view_to_region(&region->v2d, 0.0f, 0.0f, &x, &y);
  /* (The line state as the draw manager leaves it before Blender draws this: 1 raw pixel; land
   * 27360's GPU_line_width(1.0f) was U.pixelsize pixels, 3 px and smoothed.) */
  GPU_line_smooth(false);
  GPU_line_width(0.0f);
  ED_region_render_region_draw(x, y, &render_region, zoomx, zoomy, sima->overlay.passepartout_alpha);
  GPU_blend(GPU_BLEND_NONE);
}

/** The Text Info of a compositor's Viewer image, for the native status line ("" when not shown). */
static std::string viewer_text_info(const bContext &C, SpaceImage *sima)
{
  Scene *scene = CTX_data_scene(&C);
  Image *image = ED_space_image(sima);
  if (scene == nullptr || !viewer_extras_shown(sima, image) ||
      (sima->overlay.flag & SI_OVERLAY_DRAW_TEXT_INFO) == 0)
  {
    return "";
  }
  int render_x, render_y, viewer_x, viewer_y;
  BKE_render_resolution(&scene->r, true, &render_x, &render_y);
  ED_space_image_get_size(sima, &viewer_x, &viewer_y);
  char text[128];
  snprintf(text, sizeof(text), "Render Size %d \u00d7 %d    Image Size %d \u00d7 %d", render_x, render_y,
           viewer_x, viewer_y);
  return text;
}

/** A render's status first; else the viewer's Text Info. */
static std::string status_with_viewer_info(const std::string &render_status, const std::string &info)
{
  return render_status.empty() ? info : render_status;
}

class ImageDrawer : public ContentDrawer {
 public:
  ImageAdapter *adapter = nullptr;

  /** A render's status line in the host's native capsule at the canvas's top (none: hidden). */
  static void status_show(ARegion *region, const std::string &text)
  {
    if (region) {
      canvas::status_text_set(*region, text.c_str());
    }
  }

  /** `drw_color_management_type_for_space_image`: the render settings for an image shown "as
   * render" (color channels only), the default view otherwise. */
  static ColorSource color_source(const SpaceImage *sima, Scene *scene, const Image *image)
  {
    ColorSource color;
    color.scene = scene;
    const bool color_channels = (sima->flag & (SI_SHOW_ALPHA | SI_SHOW_ZBUF)) == 0;
    color.use_default_view = !(image && color_channels && image->source != IMA_SRC_GENERATED &&
                               (image->flag & IMA_VIEW_AS_RENDER));
    return color;
  }

  /** The image's pictures with where each goes: the image itself, or each tile of a tiled image
   * that has a buffer, at its place (Blender's image engine skips the others). */
  template<typename Fn>
  static void each_picture(SpaceImage *sima, Image *image, const float3x3 &image_to_target, Fn fn)
  {
    if (image->source != IMA_SRC_TILED) {
      fn(&sima->iuser, image_to_target);
      return;
    }
    for (const ImageTile &tile : image->tiles) {
      ImageUser iuser = sima->iuser;
      iuser.tile = tile.tile_number;
      void *lock = nullptr;
      ImBuf *ibuf = BKE_image_acquire_ibuf(image, &iuser, &lock);
      const bool has_buffer = ibuf != nullptr;
      BKE_image_release_ibuf(image, ibuf, lock);
      if (!has_buffer) {
        continue;
      }
      const float2 place = udim_tile_place(tile);
      float3x3 tile_to_image = float3x3::identity();
      tile_to_image[2][0] = place.x;
      tile_to_image[2][1] = place.y;
      fn(&iuser, image_to_target * tile_to_image);
    }
  }

  /** Blender's viewport structure (the host's color and overlay targets, its merge): the picture,
   * what shows under it and what Blender's region draw adds after it blend as in Blender's own
   * drawing. On by default since 2026-11-24 (after the pictures matched Blender's own drawing with
   * it on); the development switch `sharit_image_native_linear_off_`
   * "on" brings the plain target's path back (`sharit_image_native_linear_` is no longer
   * read). */
  bool wants_viewport(const bContext &C) override
  {
    return CTX_wm_space_image(&C) && CTX_data_scene(&C);
  }

  /**
   * The content by Blender's own draw manager (v1.7, 2026-11-25): `DRW_draw_view` into the
   * region's bound GPUViewport, as `image_main_region_draw` runs it (the image engine and the
   * overlay engine, the region's PRE_VIEW and POST_VIEW callbacks, annotations), then its two
   * textures copied into the host's targets. False (the native content is drawn instead) without
   * a bound viewport of the targets' size.
   */
  static bool drw_content(const bContext &C, const SpaceImage *sima, const DrawInfo &info)
  {
    if (info.color_tx == nullptr || info.overlay_tx == nullptr)
    {
      return false;
    }
    ARegion *region = CTX_wm_region(&C);
    GPUViewport *viewport = region ? WM_draw_region_get_bound_viewport(region) : nullptr;
    if (viewport == nullptr) {
      return false;
    }
    gpu::Texture *color = GPU_viewport_color_texture(viewport, 0);
    gpu::Texture *overlay = GPU_viewport_overlay_texture(viewport, 0);
    if (color == nullptr || overlay == nullptr ||
        GPU_texture_width(color) != GPU_texture_width(info.color_tx) ||
        GPU_texture_height(color) != GPU_texture_height(info.color_tx) ||
        GPU_texture_width(overlay) != GPU_texture_width(info.overlay_tx) ||
        GPU_texture_height(overlay) != GPU_texture_height(info.overlay_tx))
    {
      return false;
    }
    const Image *image = ED_space_image(sima);
    const bool show_viewer = image && image->source == IMA_SRC_VIEWER;
    GPU_matrix_push_projection();
    GPU_matrix_push();
    if (show_viewer) {
      BLI_thread_lock(LOCK_DRAW_IMAGE);
    }
    DRW_draw_view(&C);
    if (show_viewer) {
      BLI_thread_unlock(LOCK_DRAW_IMAGE);
    }
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_texture_copy(info.color_tx, color);
    GPU_texture_copy(info.overlay_tx, overlay);
    info.view_callbacks_drawn = true;
    return true;
  }

  bool draw_viewport(const bContext &C,
                     const ARegion & /*region*/,
                     const DrawInfo &info,
                     ColorSource &r_color) override
  {
    SpaceImage *sima = CTX_wm_space_image(&C);
    Scene *scene = CTX_data_scene(&C);
    if (sima == nullptr || scene == nullptr) {
      return false;
    }
    Image *image = ED_space_image(sima);
    r_color = color_source(sima, scene, image);
    const bool drw = drw_content(C, sima, info);
    /* The background, as the Overlay engine's background pass leaves it on the cleared overlay:
     * the theme's color (the shader takes it to linear for this target), alpha 0. */
    if (!drw) {
      float4 bg;
      ui::theme::get_color_4fv(TH_BACK, bg);
      bg.w = 0.0f;
      const float2 a = math::transform_point(
          info.view_to_region, float2(info.visible_view.xmin, info.visible_view.ymin));
      const float2 b = math::transform_point(
          info.view_to_region, float2(info.visible_view.xmax, info.visible_view.ymax));
      GPU_framebuffer_bind(info.overlay_fb);
      GPU_blend(GPU_BLEND_NONE);
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4fv(bg);
      immRectf(pos, a.x - 1.0f, a.y - 1.0f, b.x + 1.0f, b.y + 1.0f);
      immUnbindProgram();
    }
    if (image && !drw) {
      const int channels = sima->flag & (SI_USE_ALPHA | SI_SHOW_ALPHA | SI_SHOW_ZBUF | SI_SHOW_R |
                                         SI_SHOW_G | SI_SHOW_B);
      each_picture(
          sima, image, info.view_to_region, [&](ImageUser *iuser, const float3x3 &to_target) {
            canvas::image_draw_viewport(
                image, iuser, to_target, channels, info.color_fb, info.overlay_fb);
          });
    }
    GPU_framebuffer_bind(info.overlay_fb);
    GPU_blend(GPU_BLEND_NONE);
    /* A tiled image's marks, where the Overlay engine draws them: on the overlay. */
    if (!drw) {
      draw_udim_tiles(sima, info, false, true);
      GPU_blend(GPU_BLEND_ALPHA);
      draw_udim_tiles(sima, info, true, true);
      GPU_blend(GPU_BLEND_NONE);
    }
    /* What Blender's region draw adds after the picture, where Blender draws it: on the
     * overlay. */
    if (ARegion *region = CTX_wm_region(&C)) {
      const std::string render_status = draw_render_marks(C, sima, region);
      this->status_show(region, status_with_viewer_info(render_status, viewer_text_info(C, sima)));
      /* The compositor viewer's render region: on the overlay, where Blender's region draw puts
       * what it draws after DRW_draw_view (blended in linear light; land 27260 drew it after the
       * merge and its passepartout came out too dark). */
      draw_viewer_render_region(C, sima, region);
      draw_image_metadata(sima, region);
      draw_sample_line(sima, info);
      image_frame_strip_set(C, sima, region);
      GPU_blend(GPU_BLEND_NONE);
    }
    return true;
  }

  void draw(const bContext &C, const ARegion &region, const DrawInfo &info) override
  {
    SpaceImage *sima = CTX_wm_space_image(&C);
    Scene *scene = CTX_data_scene(&C);
    if (sima == nullptr || scene == nullptr) {
      return;
    }
    Image *image = ED_space_image(sima);
    const ColorSource color = color_source(sima, scene, image);
    /* With the viewport layer on the target already (`draw_viewport`): only what is still drawn
     * in display values, on top. */
    const bool merged = info.viewport_merged;
    if (!merged) {
      /* The background, as the Overlay engine's for an image space shows it. */
      const float4 bg = theme_as_displayed(TH_BACK, color);
      GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(bg.x, bg.y, bg.z, 1.0));
    }
    if (image == nullptr) {
      if (!merged) {
        this->status_show(CTX_wm_region(&C), "");
      }
      this->draw_overlays(C, sima, info);
      return;
    }
    if (!merged) {
      ImageDrawParams params;
      params.channels = sima->flag & (SI_USE_ALPHA | SI_SHOW_ALPHA | SI_SHOW_ZBUF | SI_SHOW_R |
                                      SI_SHOW_G | SI_SHOW_B);
      params.channels_as_blender = true;
      params.alpha_checker = (sima->flag & SI_USE_ALPHA) != 0;
      params.repeat = (sima->flag & SI_DRAW_TILE) != 0;
      each_picture(
          sima, image, info.view_to_region, [&](ImageUser *iuser, const float3x3 &to_target) {
            ImageDrawParams picture_params = params;
            picture_params.image_to_target = to_target;
            image_draw(C, info.target, image, iuser, picture_params, color);
          });
    }
    if (!info.view_callbacks_drawn) {
      /* (The draw manager's overlay engine draws both: the brush stencil pass, the mask overlay.) */
      draw_clone_source(C, sima, info, color);
      draw_mask_picture(C, sima, info);
    }
    this->draw_overlays(C, sima, info);
  }

  void draw_overlays(const bContext &C, SpaceImage *sima, const DrawInfo &info)
  {
    /* With the draw manager's content (v1.7) what it draws is left out here: the UDIM marks, the
     * UV guide and overlay, the 2D cursor (the overlay engine), a running Stitch's preview and the
     * transform's feedback (POST_VIEW callbacks), the annotations (its 2D post-scene step). */
    const bool drw = info.view_callbacks_drawn;
    if (!info.viewport_merged) {
      draw_udim_tiles(sima, info, false);
    }
    Object *obedit = CTX_data_edit_object(&C);
    if (!drw) {
      draw_uv_guide(C, sima, info);
      if (ED_space_image_show_uvedit(sima, obedit) &&
          (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS))
      {
        draw_uv_overlay(C, sima, info);
      }
      if (ELEM(sima->mode, SI_MODE_UV, SI_MODE_MASK) &&
          (sima->overlay.flag & SI_OVERLAY_SHOW_OVERLAYS))
      {
        draw_2d_cursor(sima, info);
      }
    }
    if (sima->mode == SI_MODE_UV) {
      const ToolSettings *ts = CTX_data_scene(&C)->toolsettings;
      if (ts->uv_flag & UV_FLAG_CUSTOM_REGION) {
        draw_uv_custom_region(ts->uv_custom_region, info);
      }
      draw_tool_cursor(C, info);
      if (!drw) {
        draw_stitch_preview(C, info);
      }
    }
    if (sima->mode == SI_MODE_PAINT) {
      draw_paint_brush_overlays(C);
      draw_paint_stroke_line(C, info);
      draw_paint_cursor(C, sima, info);
    }
    if (!drw) {
      draw_annotations(C, sima, info);
    }
    draw_mask_splines(C, sima, info);
    if (!info.viewport_merged) {
      draw_udim_tiles(sima, info, true);
    }
    /* What Blender's region draw adds after the picture: a render's marks and status line, the
     * metadata, the scopes' sample line; and the frame strip, said to the host. */
    ARegion *extras_region = info.viewport_merged ? nullptr : CTX_wm_region(&C);
    if (ARegion *region = extras_region) {
      /* The compositor viewer's render region, over the picture (the plain path; the viewport path
       * draws it on the overlay, in `draw_viewport`). */
      draw_viewer_render_region(C, sima, region);
      const std::string render_status = draw_render_marks(C, sima, region);
      this->status_show(region, status_with_viewer_info(render_status, viewer_text_info(C, sima)));
      draw_image_metadata(sima, region);
      draw_sample_line(sima, info);
    }
    if (!drw) {
      draw_transform_feedback(C, info);
    }
    draw_gizmos(C, info);
    if (ARegion *region = extras_region) {
      image_frame_strip_set(C, sima, region);
    }
  }
};

/** \} */

/* -------------------------------------------------------------------- */
/** \name The client and the switch
 * \{ */

struct ImageClient : public CanvasClient {};

static std::unique_ptr<CanvasClient> make_client(ScrArea &area, ARegion &region)
{
  auto client = std::make_unique<ImageClient>();
  auto adapter = std::make_unique<ImageAdapter>();
  adapter->area = &area;
  auto drawer = std::make_unique<ImageDrawer>();
  drawer->adapter = adapter.get();
  client->adapter = std::move(adapter);
  auto gestures = std::make_unique<ImageGestures>();
  gestures->area = &area;
  gestures->region = &region;
  client->gestures = std::move(gestures);
  client->drawer = std::move(drawer);
  return client;
}

/** What S1 covers: View mode (or a viewer/render image) with one GPU texture's worth of image,
 * color with alpha or color only. Anything else stays Blender-drawn for now. */
static bool s1_covers(const bContext *C)
{
  SpaceImage *sima = CTX_wm_space_image(C);
  if (sima == nullptr) {
    return false;
  }
  /* View (S1), UV (S2), Paint (S3) and Mask (S4) are native, the last three with Blender's own
   * tools through the hand-over (Paint on by default since 2026-11-23, after its checks and a
   * frame-pace run; Mask after its checks). The development switches back to Blender's drawing
   * (the whole editor, Paint, Mask, the channels, UDIM, the draw manager's content, the linear
   * targets) are gone with F6, 12-05. */
  if (!ELEM(sima->mode, SI_MODE_VIEW, SI_MODE_UV, SI_MODE_PAINT, SI_MODE_MASK)) {
    return false;
  }
  /* The other display channels: Alpha, Red, Green and Blue (and Color of an image with alpha as
   * Blender shows it: opaque) are native, on by default since 2026-11-23 (after the channels'
   * check); the development switch `sharit_image_native_channels_off_` "on" brings
   * Blender's drawing of those four back and the canvas's earlier Color
   * (`sharit_image_native_channels_` is no longer read). Z stays Blender's (its depth range needs
   * a shader of its own). */
  if (sima->flag & SI_SHOW_ZBUF) {
    return false;
  }
  /* Tiled images (UDIM): native, on by default since 2026-11-23 (after the UDIM check); the
   * development switch `sharit_image_native_udim_off_` "on" brings Blender's drawing of a tiled
   * image back (`sharit_image_native_udim_` is no longer read). */
  return true;
}

bool image_editor_region_draw(const bContext *C, ARegion *region)
{
  const bool native = U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active() && s1_covers(C);
  return region_draw(*C, *region, native, make_client);
}

/** \} */

}  // namespace blender::ed::sharit

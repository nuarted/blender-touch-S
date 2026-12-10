/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * Classic Touch's glass dock (interface style 1 only; see `wm_sharit_dock_glass.hh`).
 *
 * The dock's editors (Outliner, Properties) float over the 3D view, which stays the whole
 * window. They are put on the window here, in place of the plain blit:
 * - A region SHARiT shows with native views: nothing is drawn. The 3D view stays visible there
 *   and the native host's own UIKit glass blurs it.
 * - A region Blender draws (a Properties tab with no native version yet): the 3D view behind it,
 *   blurred (drawn again at a quarter size, halved a few times and scaled back up), with the
 *   region over it. The region's plain background lets the blur through; everything drawn on it
 *   (panels, text, fields) stays as opaque as Blender drew it.
 *
 * Nothing of this runs in Classic Desktop or in SHARiT's interface: the one caller asks
 * `ed::sharit::frame_active()` first.
 */

#if defined(WITH_APPLE_CROSSPLATFORM) || defined(WITH_GHOST_ANDROID)

#  include <algorithm>

#  include "BLI_listbase.hh"
#  include "BLI_math_vector.hh"
#  include "BLI_math_vector_types.hh"
#  include "BLI_rect.hh"
#  include "BLI_utildefines.hh"

#  include "DNA_screen_types.h"
#  include "DNA_space_types.h"
#  include "DNA_windowmanager_types.h"

#  include "BKE_global.hh"
#  include "BKE_main.hh"
#  include "BKE_screen.hh"

#  include "ED_screen.hh"
#  include "ED_sharit_frame.hh"

#  include "GPU_viewport.hh"

#  include "GPU_batch.hh"
#  include "GPU_batch_presets.hh"
#  include "GPU_framebuffer.hh"
#  include "GPU_immediate.hh"
#  include "GPU_matrix.hh"
#  include "GPU_shader.hh"
#  include "GPU_state.hh"
#  include "BLI_string.hh"
#  include "BLI_time.hh"
#  include "GPU_texture.hh"
#  include "intern/gpu_shader_create_info.hh"

#  include "UI_resources.hh"

#  include "WM_api.hh"

#  include "wm_draw.hh"
#  include "wm_sharit_dock_glass.hh"

#  include "BLI_sharit_dev_switch.hh"

#  ifndef WITH_APPLE_CROSSPLATFORM
/* Android: no iOS lifecycle log (development switches only). */
#    define WM_ios_lifecycle_log(line) ((void)(line))
#  endif

namespace blender {

/** How much of the region's own background colour stays over the blur (the rest is the blurred
 * 3D view): dark enough to read white text on, clear enough to see the view move. */
static constexpr float DOCK_GLASS_BACK = 0.38f;

static constexpr int DOCK_LEVELS = 6;
static GPUOffScreen *g_levels[DOCK_LEVELS] = {nullptr};
static int2 g_sizes[DOCK_LEVELS];

static GPUOffScreen *dock_level(const int i, const int2 size)
{
  if (g_levels[i] && g_sizes[i] == size) {
    return g_levels[i];
  }
  if (g_levels[i]) {
    GPU_offscreen_free(g_levels[i]);
  }
  char err[256];
  g_levels[i] = GPU_offscreen_create(size.x,
                                     size.y,
                                     false,
                                     gpu::TextureFormat::UNORM_8_8_8_8,
                                     GPU_TEXTURE_USAGE_SHADER_READ | GPU_TEXTURE_USAGE_ATTACHMENT,
                                     true,
                                     err);
  g_sizes[i] = size;
  if (g_levels[i]) {
    GPU_texture_filter_mode(GPU_offscreen_color_texture(g_levels[i]), true);
  }
  return g_levels[i];
}

/** Frees the blur's images (the dock closed, glass switched off, or another interface style):
 * nothing stays allocated while no Blender-drawn dock region needs them. */
static void dock_levels_free()
{
  if (g_levels[0] == nullptr) {
    return;
  }
  for (int i = 0; i < DOCK_LEVELS; i++) {
    if (g_levels[i]) {
      GPU_offscreen_free(g_levels[i]);
      g_levels[i] = nullptr;
    }
    g_sizes[i] = int2(0);
  }
}

/** A whole texture over the whole of the bound target. */
static void dock_draw_full(gpu::Texture *texture)
{
  GPU_matrix_push_projection();
  GPU_matrix_push();
  GPU_matrix_ortho_set(0.0f, 1.0f, 0.0f, 1.0f, -1.0f, 1.0f);
  GPU_matrix_identity_set();
  gpu::Shader *shader = GPU_shader_get_builtin_shader(GPU_SHADER_2D_IMAGE_RECT_COLOR);
  GPU_shader_bind(shader);
  const float rect[4] = {0.0f, 0.0f, 1.0f, 1.0f};
  GPU_shader_uniform_float_ex(shader, GPU_shader_get_uniform(shader, "rect_icon"), 4, 1, rect);
  GPU_shader_uniform_float_ex(shader, GPU_shader_get_uniform(shader, "rect_geom"), 4, 1, rect);
  GPU_shader_uniform_float_ex(
      shader, GPU_shader_get_builtin_uniform(shader, GPU_UNIFORM_COLOR), 4, 1, float4(1.0f));
  GPU_texture_bind(texture, GPU_shader_get_sampler_binding(shader, "image"));
  gpu::Batch *quad = GPU_batch_preset_quad();
  GPU_batch_set_shader(quad, shader);
  GPU_batch_draw(quad);
  GPU_texture_unbind(texture);
  GPU_matrix_pop();
  GPU_matrix_pop_projection();
}

/** The window's editors under the dock (every area but the floating ones), blurred; or null. */
static gpu::Texture *dock_backdrop(wmWindow *win, bScreen *screen)
{
  const int2 win_size = WM_window_native_pixel_size(win);
  if (win_size.x < 64 || win_size.y < 64) {
    return nullptr;
  }
  const int divisors[DOCK_LEVELS] = {4, 8, 16, 32, 16, 8};
  for (int i = 0; i < DOCK_LEVELS; i++) {
    if (!dock_level(i, math::max(win_size / divisors[i], int2(2)))) {
      return nullptr;
    }
  }
  /* Mid-frame: no scissor or blending left over from the regions just put on the window. */
  GPU_scissor_test(false);
  GPU_blend(GPU_BLEND_NONE);
  GPU_offscreen_bind(g_levels[0], true);
  GPU_scissor_test(false);
  GPU_clear_color(0.0f, 0.0f, 0.0f, 1.0f);
  GPU_matrix_push_projection();
  GPU_matrix_push();
  GPU_matrix_ortho_set(0.0f, float(win_size.x), 0.0f, float(win_size.y), -1.0f, 1.0f);
  GPU_matrix_identity_set();
  ED_screen_areas_iter (win, screen, area) {
    if (ed::sharit::frame_area_floats(area)) {
      continue;
    }
    for (ARegion &region : area->regionbase) {
      if (region.runtime->visible && !region.overlap && region.runtime->draw_buffer) {
        wm_draw_region_blend(&region, 0, false);
      }
    }
  }
  GPU_matrix_pop();
  GPU_matrix_pop_projection();
  GPU_offscreen_unbind(g_levels[0], true);
  for (int i = 1; i < DOCK_LEVELS; i++) {
    GPU_offscreen_bind(g_levels[i], true);
    GPU_scissor_test(false);
    dock_draw_full(GPU_offscreen_color_texture(g_levels[i - 1]));
    GPU_offscreen_unbind(g_levels[i], true);
  }
  wmWindowViewport(win);
  return GPU_offscreen_color_texture(g_levels[DOCK_LEVELS - 1]);
}

static gpu::Shader *dock_shader()
{
  static gpu::Shader *shader = nullptr;
  static bool tried = false;
  if (tried) {
    return shader;
  }
  tried = true;
  using namespace gpu::shader;
  StageInterfaceInfo iface("sharit_dock_glass_iface", "");
  iface.smooth(Type::float2_t, "uv");
  iface.smooth(Type::float2_t, "blur_uv");
  ShaderCreateInfo info("sharit_dock_glass");
  info.vertex_in(0, Type::float2_t, "pos");
  info.vertex_out(iface);
  info.fragment_out(0, Type::float4_t, "fragColor");
  info.push_constant(Type::float4_t, "rect_geom");
  info.push_constant(Type::float2_t, "win_size");
  info.push_constant(Type::float4_t, "back");
  info.push_constant(Type::float_t, "blur_gamma");
  info.push_constant(Type::float4_t, "box_a");
  info.push_constant(Type::float4_t, "box_b");
  info.push_constant(Type::float4_t, "box_c");
  info.sampler(0, ImageType::Float2D, "image");
  info.sampler(1, ImageType::Float2D, "blur_image");
  info.vertex_source_generated =
      "void main()\n"
      "{\n"
      "  uv = pos;\n"
      "  vec2 p = mix(rect_geom.xy, rect_geom.zw, pos);\n"
      "  blur_uv = p / win_size;\n"
      "  gl_Position = vec4(blur_uv * 2.0 - 1.0, 0.0, 1.0);\n"
      "}\n";
  /* The region's pixels as far from its background colour as drawn content is are opaque; its
   * background lets the blur through (brighter and more saturated, as Liquid Glass shows what
   * is behind it), tinted with the background colour so text over it stays readable. */
  info.fragment_source_generated =
      "void main()\n"
      "{\n"
      "  vec3 own = texture(image, uv).rgb;\n"
      /* A 3D view's image is kept in linear light (its display transform runs when it is put
       * on the window): brought to display values here, near enough for a blur. */
      "  vec3 blur = pow(max(texture(blur_image, blur_uv).rgb, vec3(0.0)), vec3(blur_gamma));\n"
      "  float luma = dot(blur, vec3(0.2126, 0.7152, 0.0722));\n"
      "  blur = clamp(mix(vec3(luma), blur, 1.3) * 1.05, 0.0, 1.0);\n"
      /* The background and the panels' own boxes (panel, sub-panel, panel header, as they come
       * out over the background): the nearest of them is the glass's tint here; a pixel further
       * from all of them than drawn content is (text, fields, icons) stays as drawn. */
      "  vec3 key = back.rgb;\n"
      "  float d = distance(own, back.rgb);\n"
      "  float da = distance(own, box_a.rgb);\n"
      "  float db = distance(own, box_b.rgb);\n"
      "  float dc = distance(own, box_c.rgb);\n"
      "  if (da < d) { d = da; key = box_a.rgb; }\n"
      "  if (db < d) { d = db; key = box_b.rgb; }\n"
      "  if (dc < d) { d = dc; key = box_c.rgb; }\n"
      /* Never darker than the plain region: the backdrop still comes out black on the device
       * (open, see the redesign report), and then this is the plain look. */
      "  vec3 glass = max(mix(blur, key, back.a), key);\n"
      "  float drawn = smoothstep(0.012, 0.06, d);\n"
      "  fragColor = vec4(mix(glass, own, drawn), 1.0);\n"
      "}\n";
  shader = GPU_shader_create_from_info_python(reinterpret_cast<const GPUShaderCreateInfo *>(&info));
  return shader;
}

/** A region's image inside its area's rounded rectangle (the area floats over the 3D view). */
static gpu::Shader *dock_round_shader()
{
  static gpu::Shader *shader = nullptr;
  static bool tried = false;
  if (tried) {
    return shader;
  }
  tried = true;
  using namespace gpu::shader;
  StageInterfaceInfo iface("sharit_dock_round_iface", "");
  iface.smooth(Type::float2_t, "uv");
  iface.smooth(Type::float2_t, "win_pos");
  ShaderCreateInfo info("sharit_dock_round");
  info.vertex_in(0, Type::float2_t, "pos");
  info.vertex_out(iface);
  info.fragment_out(0, Type::float4_t, "fragColor");
  info.push_constant(Type::float4_t, "rect_geom");
  info.push_constant(Type::float2_t, "win_size");
  info.push_constant(Type::float4_t, "area_rect");
  info.push_constant(Type::float4_t, "radii");
  info.push_constant(Type::float_t, "solid");
  info.sampler(0, ImageType::Float2D, "image");
  info.vertex_source_generated =
      "void main()\n"
      "{\n"
      "  uv = pos;\n"
      "  win_pos = mix(rect_geom.xy, rect_geom.zw, pos);\n"
      "  gl_Position = vec4(win_pos / win_size * 2.0 - 1.0, 0.0, 1.0);\n"
      "}\n";
  /* Distance to the area's rounded rectangle: inside it the region as drawn, outside nothing,
   * one pixel of blend between. */
  info.fragment_source_generated =
      "void main()\n"
      "{\n"
      "  vec2 half_size = (area_rect.zw - area_rect.xy) * 0.5;\n"
      "  vec2 p = win_pos - (area_rect.xy + half_size);\n"
      /* Each corner its own radius: counter-clockwise from the top right. */
      "  float radius = (p.x > 0.0) ? ((p.y > 0.0) ? radii.x : radii.w) :\n"
      "                               ((p.y > 0.0) ? radii.y : radii.z);\n"
      "  vec2 q = abs(p) - half_size + vec2(radius);\n"
      "  float d = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;\n"
      "  float inside = clamp(0.5 - d, 0.0, 1.0);\n"
      /* (`solid`: development, this pass's pixels in one colour, to tell them on a picture.) */
      "  fragColor = vec4(mix(texture(image, uv).rgb, vec3(1.0, 0.0, 1.0), solid), inside);\n"
      "}\n";
  shader = GPU_shader_create_from_info_python(reinterpret_cast<const GPUShaderCreateInfo *>(&info));
  return shader;
}

#  ifdef WITH_GHOST_ANDROID
/** Android: the region's image on a triangle fan of its area's rounded rectangle (kept inside the
 * region), with a built-in shader: #dock_round_shader does not compile on the tablets' Vulkan. */
static bool dock_draw_rounded_fan(ScrArea *area, ARegion *region, gpu::Texture *texture)
{
  float radii[4];
  ed::sharit::frame_area_corner_radii(area, radii);
  const rcti &a = area->totrct;
  const rcti &r = region->winrct;
  const float rx0 = float(r.xmin), ry0 = float(r.ymin);
  const float rx1 = float(r.xmax + 1), ry1 = float(r.ymax + 1);
  const float w = rx1 - rx0, h = ry1 - ry0;
  if (w < 1.0f || h < 1.0f) {
    return false;
  }
  const float ax0 = float(a.xmin), ay0 = float(a.ymin);
  const float ax1 = float(a.xmax + 1), ay1 = float(a.ymax + 1);
  /* The arcs' centres, counter-clockwise from the top right (the order of the radii). */
  const float cx[4] = {ax1 - radii[0], ax0 + radii[1], ax0 + radii[2], ax1 - radii[3]};
  const float cy[4] = {ay1 - radii[0], ay1 - radii[1], ay0 + radii[2], ay0 + radii[3]};
  constexpr int steps = 12;
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
  const uint texco = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
  GPU_blend(GPU_BLEND_NONE);
  immBindBuiltinProgram(GPU_SHADER_3D_IMAGE);
  immBindTextureSampler("image", texture, GPUSamplerState::default_sampler());
  immBegin(GPU_PRIM_TRI_FAN, 2 + 4 * (steps + 1));
  auto vert = [&](float x, float y) {
    x = std::clamp(x, rx0, rx1);
    y = std::clamp(y, ry0, ry1);
    immAttr2f(texco, (x - rx0) / w, (y - ry0) / h);
    immVertex2f(pos, x, y);
  };
  vert((rx0 + rx1) * 0.5f, (ry0 + ry1) * 0.5f);
  for (int c = 0; c < 4; c++) {
    for (int i = 0; i <= steps; i++) {
      const float t = (float(c) + float(i) / float(steps)) * float(M_PI_2);
      vert(cx[c] + radii[c] * cosf(t), cy[c] + radii[c] * sinf(t));
    }
  }
  vert(cx[0] + radii[0], cy[0]); /* Closes the fan where it began. */
  immEnd();
  immUnbindProgram();
  GPU_texture_unbind(texture);
  return true;
}
#  endif

/** A floating area's region with the area's corners rounded. False: not drawn (draw it plain). */
static bool dock_draw_rounded(ScrArea *area, ARegion *region, const int2 win_size)
{
  gpu::Shader *shader = dock_round_shader();
  /* Every editor the frame rounds (hand test 11-22 issue 10B: the dock's, the drawer's with its
   * bottom corners square on the status bar, another editor as the main one). */
  if (!ed::sharit::frame_area_rounded(area)) {
    return false;
  }
  /* A viewport's image needs its display transform and overlay (drawn plain, see the caller). */
#  ifdef WITH_GHOST_ANDROID
  if (shader == nullptr && region->runtime->draw_buffer &&
      !region->runtime->draw_buffer->viewport)
  {
    gpu::Texture *fan_texture = wm_draw_region_texture(region, 0);
    return fan_texture && dock_draw_rounded_fan(area, region, fan_texture);
  }
#  endif
  if (shader == nullptr || !region->runtime->draw_buffer || region->runtime->draw_buffer->viewport)
  {
    return false;
  }
  gpu::Texture *texture = wm_draw_region_texture(region, 0);
  if (texture == nullptr) {
    return false;
  }
  const rcti &r = region->winrct;
  const rcti &a = area->totrct;
  const float rectg[4] = {float(r.xmin), float(r.ymin), float(r.xmax + 1), float(r.ymax + 1)};
  const float rect_area[4] = {float(a.xmin), float(a.ymin), float(a.xmax + 1), float(a.ymax + 1)};
  const float size[2] = {float(win_size.x), float(win_size.y)};
  GPU_blend(GPU_BLEND_ALPHA);
  GPU_shader_bind(shader);
  GPU_shader_uniform_4fv(shader, "rect_geom", rectg);
  GPU_shader_uniform_2fv(shader, "win_size", size);
  GPU_shader_uniform_4fv(shader, "area_rect", rect_area);
  float radii[4];
  ed::sharit::frame_area_corner_radii(area, radii);
  GPU_shader_uniform_4fv(shader, "radii", radii);
  GPU_shader_uniform_1f(shader, "solid", SHARIT_DEV_SWITCH("touch_round_solid_") ? 0.6f : 0.0f);
  GPU_texture_bind(texture, GPU_shader_get_sampler_binding(shader, "image"));
  gpu::Batch *quad = GPU_batch_preset_quad();
  GPU_batch_set_shader(quad, shader);
  GPU_batch_draw(quad);
  GPU_texture_unbind(texture);
  GPU_blend(GPU_BLEND_NONE);
  return true;
}

/** The parts of the area's rounded corners that fall in `region`, painted in `color` (what is
 * behind another editor as the main one): for a region drawn as Blender draws it (a viewport's
 * image, with its display transform), which the rounded pass can't take. */
static void draw_corner_masks(const ScrArea *area, const ARegion *region, const float color[4])
{
  float radii[4];
  ed::sharit::frame_area_corner_radii(area, radii);
  const rcti &a = area->totrct;
  /* Counter-clockwise from the top right: the corner point and the arc's centre's direction. */
  const float corners[4][2] = {{float(a.xmax + 1), float(a.ymax + 1)},
                               {float(a.xmin), float(a.ymax + 1)},
                               {float(a.xmin), float(a.ymin)},
                               {float(a.xmax + 1), float(a.ymin)}};
  const float dirs[4][2] = {{-1.0f, -1.0f}, {1.0f, -1.0f}, {1.0f, 1.0f}, {-1.0f, 1.0f}};
  const uint pos = GPU_vertformat_attr_add(
      immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor4fv(color);
  constexpr int steps = 12;
  for (int c = 0; c < 4; c++) {
    const float r = radii[c];
    const float cx = corners[c][0], cy = corners[c][1];
    if (r < 1.0f || !BLI_rcti_isect_pt(&region->winrct, int(cx - (dirs[c][0] < 0 ? 1 : 0)),
                                       int(cy - (dirs[c][1] < 0 ? 1 : 0))))
    {
      continue;
    }
    /* The arc's centre, then a fan from the corner point along the arc. */
    const float ox = cx + dirs[c][0] * r, oy = cy + dirs[c][1] * r;
    immBegin(GPU_PRIM_TRI_FAN, steps + 2);
    immVertex2f(pos, cx, cy);
    for (int i = 0; i <= steps; i++) {
      const float t = float(i) / float(steps) * float(M_PI_2);
      /* From the corner's horizontal edge to its vertical one. */
      immVertex2f(pos, ox - dirs[c][0] * r * cosf(t), oy - dirs[c][1] * r * sinf(t));
    }
    immEnd();
  }
  immUnbindProgram();
}

/** A Blender-drawn dock region over the blur. */
static void dock_draw_region(
    ScrArea *area, ARegion *region, gpu::Texture *blur, const int2 win_size)
{
  gpu::Shader *shader = dock_shader();
  /* Glass for the dock's panel editors only. The drawer's editors (timelines, node editors,
   * images) draw their whole background themselves and stay as Blender draws them. */
  const bool panel_editor = ELEM(area->spacetype, SPACE_PROPERTIES, SPACE_OUTLINER);
  if (shader == nullptr || blur == nullptr || !region->runtime->draw_buffer || !panel_editor) {
    const bool rounded = dock_draw_rounded(area, region, win_size);
    if (!rounded) {
      if (region->runtime->draw_buffer && region->runtime->draw_buffer->viewport) {
        /* A viewport's image (an Image Editor or a 3D view as the main editor): through its
         * display transform and with its overlay, as #wm_draw_region_blit draws it. The raw color
         * texture (#wm_draw_region_blend) is scene linear without the overlay: Touch's Image
         * Editor showed dark colors, a black background and no checkerboard (11-23). */
        GPU_color_mask(true, true, true, false);
        GPU_viewport_draw_to_screen(region->runtime->draw_buffer->viewport, 0, &region->winrct);
        GPU_color_mask(true, true, true, true);
      }
      else {
        wm_draw_region_blend(region, 0, false);
      }
      if (ed::sharit::frame_area_rounded(area) && !ed::sharit::frame_area_floats(area)) {
        /* Another editor as the main one, its region a viewport's image: its corners cut. */
        float color[4];
        ui::theme::get_color_type_4fv(TH_BACK, SPACE_VIEW3D, color);
        color[3] = 1.0f;
        GPU_blend(GPU_BLEND_NONE);
        draw_corner_masks(area, region, color);
      }
    }
    /* Development (`touch_round_log_`): what was drawn how, every few seconds, to find why the
     * drawer's corners stayed square on the iPad. */
    if (SHARIT_DEV_SWITCH("touch_round_log_")) {
      static double last = 0.0;
      static int lines = 0;
      const double now = BLI_time_now_seconds();
      if (now - last > 4.0) {
        last = now;
        lines = 0;
      }
      if (lines++ < 12) {
        char line[256];
        SNPRINTF(line,
                 "round: space %d region %d %s, region %d..%d x %d..%d, area %d..%d x %d..%d, "
                 "buffer %d viewport %d",
                 int(area->spacetype), int(region->regiontype), rounded ? "rounded" : "plain",
                 region->winrct.xmin, region->winrct.xmax, region->winrct.ymin, region->winrct.ymax,
                 area->totrct.xmin, area->totrct.xmax, area->totrct.ymin, area->totrct.ymax,
                 int(region->runtime->draw_buffer != nullptr),
                 int(region->runtime->draw_buffer && region->runtime->draw_buffer->viewport));
        WM_ios_lifecycle_log(line);
      }
    }
    return;
  }
  /* The background colour the region cleared with (its editor's theme). */
  float back[4];
  ui::theme::theme_set(area->spacetype, region->regiontype);
  ui::theme::get_color_4fv(
      ELEM(region->regiontype, RGN_TYPE_HEADER, RGN_TYPE_TOOL_HEADER) ? TH_HEADER : TH_BACK, back);
  back[3] = DOCK_GLASS_BACK;
  /* The panels' boxes as they come out on the region (each theme colour over what is under it:
   * the panel over the background, the sub-panel and the panel's header over the panel). */
  float panel[4], sub[4], header[4], box_a[4], box_b[4], box_c[4];
  ui::theme::get_color_4fv(TH_PANEL_BACK, panel);
  ui::theme::get_color_4fv(TH_PANEL_SUB_BACK, sub);
  ui::theme::get_color_4fv(TH_PANEL_HEADER, header);
  for (int i = 0; i < 3; i++) {
    box_a[i] = back[i] * (1.0f - panel[3]) + panel[i] * panel[3];
    box_b[i] = box_a[i] * (1.0f - sub[3]) + sub[i] * sub[3];
    box_c[i] = box_a[i] * (1.0f - header[3]) + header[i] * header[3];
  }
  box_a[3] = box_b[3] = box_c[3] = 1.0f;
  const rcti &r = region->winrct;
  const float rectg[4] = {float(r.xmin), float(r.ymin), float(r.xmax + 1), float(r.ymax + 1)};
  const float size[2] = {float(win_size.x), float(win_size.y)};
  gpu::Texture *texture = wm_draw_region_texture(region, 0);

  GPU_blend(GPU_BLEND_NONE);
  GPU_shader_bind(shader);
  GPU_shader_uniform_4fv(shader, "rect_geom", rectg);
  GPU_shader_uniform_2fv(shader, "win_size", size);
  GPU_shader_uniform_4fv(shader, "back", back);
  /* The editor behind the dock: a 3D view (linear light) or another editor (display values). */
  float blur_gamma = 1.0f;
  if (wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first())) {
    wmWindow *win = wm->windows.first();
    bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
    ScrArea *main = screen ? ed::sharit::frame_main_area(screen) : nullptr;
    ARegion *main_region = main ? BKE_area_find_region_type(main, RGN_TYPE_WINDOW) : nullptr;
    if (main_region && main_region->runtime->draw_buffer &&
        main_region->runtime->draw_buffer->viewport)
    {
      blur_gamma = 1.0f / 2.2f;
    }
  }
  GPU_shader_uniform_1f(shader, "blur_gamma", blur_gamma);
  GPU_shader_uniform_4fv(shader, "box_a", box_a);
  GPU_shader_uniform_4fv(shader, "box_b", box_b);
  GPU_shader_uniform_4fv(shader, "box_c", box_c);
  GPU_texture_bind(texture, GPU_shader_get_sampler_binding(shader, "image"));
  GPU_texture_bind(blur, GPU_shader_get_sampler_binding(shader, "blur_image"));
  gpu::Batch *quad = GPU_batch_preset_quad();
  GPU_batch_set_shader(quad, shader);
  GPU_batch_draw(quad);
  GPU_texture_unbind(blur);
  GPU_texture_unbind(texture);
}

static bool dock_glass_on()
{
  return ed::sharit::frame_active() && !SHARIT_DEV_SWITCH("touch_glass_off_");
}

/** One of the dock's regions is Blender's own drawing (a native tab needs no backdrop here). */
static bool dock_any_blender(wmWindow *win, bScreen *screen)
{
  ED_screen_areas_iter (win, screen, area) {
    if (!ed::sharit::frame_area_floats(area)) {
      continue;
    }
    for (ARegion &region : area->regionbase) {
      if (region.runtime->visible && !region.overlap &&
          !ed::sharit::frame_region_native(&region) &&
          ELEM(area->spacetype, SPACE_PROPERTIES, SPACE_OUTLINER))
      {
        return true;
      }
    }
  }
  return false;
}

bool wm_sharit_dock_glass_draw(wmWindow *win, bScreen *screen)
{
  if (!dock_glass_on()) {
    dock_levels_free(); /* One pointer test once they are gone. */
    return false;
  }
  /* No backdrop is made: on the iPad it comes out black whether it is made halfway through the
   * window's drawing or before it (2026-11-21, see the redesign report), so the six passes a
   * frame bought nothing. #dock_backdrop and the glass shader stay for when the cause is found;
   * until then the dock's and the drawer's regions get rounded corners only. */
  (void)dock_any_blender;
  (void)dock_backdrop;
  dock_levels_free();
  /* View 0 throughout (the old blit took the window's `view`): the iPad has no stereo views. */
  gpu::Texture *blur = nullptr;
  const int2 win_size = WM_window_native_pixel_size(win);
  ED_screen_areas_iter (win, screen, area) {
    if (!ed::sharit::frame_area_rounded(area)) {
      continue;
    }
    if (!ed::sharit::frame_area_floats(area)) {
      /* Another editor as the main one: nothing is drawn under its corners (no 3D view behind
       * it): the gaps' colour there first, as around it. */
      float color[4];
      ui::theme::get_color_type_4fv(TH_BACK, SPACE_VIEW3D, color);
      color[3] = 1.0f;
      GPU_blend(GPU_BLEND_NONE);
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4fv(color);
      immRectf(pos, float(area->totrct.xmin), float(area->totrct.ymin),
               float(area->totrct.xmax + 1), float(area->totrct.ymax + 1));
      immUnbindProgram();
    }
    for (ARegion &region : area->regionbase) {
      if (!region.runtime->visible || region.overlap) {
        if (SHARIT_DEV_SWITCH("touch_round_log_") && region.runtime->visible) {
          static double last_skipped = 0.0;
          const double now = BLI_time_now_seconds();
          if (now - last_skipped > 0.3) {
            last_skipped = now;
            char line[200];
            SNPRINTF(line, "round: space %d region %d OVERLAPPING (Blender's own loop draws it), %d..%d x %d..%d",
                     int(area->spacetype), int(region.regiontype), region.winrct.xmin,
                     region.winrct.xmax, region.winrct.ymin, region.winrct.ymax);
            WM_ios_lifecycle_log(line);
          }
        }
        continue;
      }
      if (ed::sharit::frame_region_native(&region)) {
        continue; /* The 3D view stays; the native host's glass is over it. */
      }
      dock_draw_region(area, &region, blur, win_size);
    }
  }
  return true;
}

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM || WITH_GHOST_ANDROID */

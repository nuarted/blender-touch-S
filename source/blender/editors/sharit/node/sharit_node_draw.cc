/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: the drawer (P1, read-only). Everything is drawn here with
 * Blender's GPU module (shaders, immediate mode) from the tree's data and the positions Blender's
 * layout pass wrote (`bNode::runtime->draw_bounds`, `bNodeSocket::runtime->location`, both in the
 * editor's 2D space), so what is drawn and what Blender's operators hit-test agree. No Blender UI
 * drawing code is used (no widgets, roundbox or font code of the interface module): rounded cards,
 * sockets and links are this file's own geometry, the labels are Core Text's
 * (`sharit_node_text.mm`), the colors are the theme's (Preferences > Themes still controls them,
 * design language D4).
 *
 * Level of detail by on-screen size: below a few pixels per unit only cards and links; titles from
 * a readable header height; socket labels from a readable row height. P1 draws sockets as circles
 * (Blender's other shapes come in P3 with the rows).
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <string>

#include "BKE_context.hh"
#include "WM_api.hh" /* C4. */
#include "RNA_access.hh" /* C4. */
#include "BKE_screen.hh" /* C4. */
#include "BKE_image.hh"
#include "BKE_main.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_scene.hh"

#include "BLT_translation.hh"

#include "BLI_fileops.hh"
#include "BLI_math_matrix.hh"

#include "DNA_image_types.h"
#include "DNA_node_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "BIF_glutil.hh"

#include "ED_gpencil_legacy.hh"
#include "ED_node.hh"
#include "ED_node_c.hh"
#include "ED_space_api.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "NOD_node_declaration.hh"
#include "NOD_socket.hh"

#include "GPU_framebuffer.hh"
#include "GPU_immediate.hh"
#include "GPU_matrix.hh"
#include "GPU_state.hh"

#include "UI_resources.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* documents_dir. */
#include "../../space_node/node_intern.hh" /* NODE_DY, NODE_SOCKSIZE, NODE_LINK_RESOL, the link bezier points. */
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"


namespace blender::ed::sharit::node {

namespace {

/** The view's scale: region pixels per unit of the editor's 2D space. */
float pixels_per_unit(const canvas::DrawInfo &info)
{
  return math::length(float2(info.view_to_region[0][0], info.view_to_region[0][1]));
}

/** The model matrix from the editor's 2D space to region pixels; the host has set Blender's usual
 * region-pixel projection (`wmOrtho2`, origin bottom left, the drawable's Y flip on). */
float4x4 view_model_matrix(const canvas::DrawInfo &info)
{
  const float3x3 &m = info.view_to_region;
  float4x4 r = float4x4::identity();
  r[0][0] = m[0][0];
  r[0][1] = m[0][1];
  r[1][0] = m[1][0];
  r[1][1] = m[1][1];
  r[3][0] = m[2][0];
  r[3][1] = m[2][1];
  return r;
}

uint pos_attr()
{
  return GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32_32);
}

/** A filled rounded rectangle (corners as fans of `segments` steps), in the editor's 2D space. */
void fill_round_rect(const rctf &r, float radius, const float4 &color, const int corners = 0xF)
{
  radius = std::min({radius, BLI_rctf_size_x(&r) / 2.0f, BLI_rctf_size_y(&r) / 2.0f});
  constexpr int segments = 6;
  /* Corner centers: bottom-left, bottom-right, top-right, top-left (corner bits 1, 2, 4, 8). */
  const std::array<float2, 4> centers = {float2(r.xmin + radius, r.ymin + radius),
                                         float2(r.xmax - radius, r.ymin + radius),
                                         float2(r.xmax - radius, r.ymax - radius),
                                         float2(r.xmin + radius, r.ymax - radius)};
  const std::array<float2, 4> sharp = {float2(r.xmin, r.ymin),
                                       float2(r.xmax, r.ymin),
                                       float2(r.xmax, r.ymax),
                                       float2(r.xmin, r.ymax)};
  const uint pos = pos_attr();
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_TRI_FAN, 2 + 4 * (segments + 1));
  immVertex3f(pos, BLI_rctf_cent_x(&r), BLI_rctf_cent_y(&r), 0.0f);
  for (int c = 0; c < 4; c++) {
    const bool round = (corners >> c) & 1;
    for (int s = 0; s <= segments; s++) {
      const float a = float(M_PI) * (1.0f + 0.5f * c) + float(M_PI_2) * s / segments;
      const float2 p = round ? centers[c] + radius * float2(std::cos(a), std::sin(a)) : sharp[c];
      immVertex3f(pos, p.x, p.y, 0.0f);
    }
  }
  {
    /* Close the fan on the first corner's first point. */
    const float a = float(M_PI);
    const float2 p = (corners & 1) ? centers[0] + radius * float2(std::cos(a), std::sin(a)) :
                                     sharp[0];
    immVertex3f(pos, p.x, p.y, 0.0f);
  }
  immEnd();
  immUnbindProgram();
}

/** A rounded rectangle's outline, `width_px` pixels wide. */
void outline_round_rect(const rctf &r,
                        float radius,
                        const float4 &color,
                        const float width_px,
                        const canvas::DrawInfo &info)
{
  radius = std::min({radius, BLI_rctf_size_x(&r) / 2.0f, BLI_rctf_size_y(&r) / 2.0f});
  constexpr int segments = 6;
  const std::array<float2, 4> centers = {float2(r.xmin + radius, r.ymin + radius),
                                         float2(r.xmax - radius, r.ymin + radius),
                                         float2(r.xmax - radius, r.ymax - radius),
                                         float2(r.xmin + radius, r.ymax - radius)};
  const uint pos = pos_attr();
  immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
  const float viewport[2] = {float(info.size_px.x), float(info.size_px.y)};
  immUniform2fv("viewportSize", viewport);
  immUniform1f("lineWidth", width_px);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_LINE_STRIP, 4 * (segments + 1) + 1);
  float2 first{};
  for (int c = 0; c < 4; c++) {
    for (int s = 0; s <= segments; s++) {
      const float a = float(M_PI) * (1.0f + 0.5f * c) + float(M_PI_2) * s / segments;
      const float2 p = centers[c] + radius * float2(std::cos(a), std::sin(a));
      if (c == 0 && s == 0) {
        first = p;
      }
      immVertex3f(pos, p.x, p.y, 0.0f);
    }
  }
  immVertex3f(pos, first.x, first.y, 0.0f);
  immEnd();
  immUnbindProgram();
}

void fill_triangle(const float2 a, const float2 b, const float2 c, const float4 &color)
{
  const uint pos = pos_attr();
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_TRIS, 3);
  immVertex3f(pos, a.x, a.y, 0.0f);
  immVertex3f(pos, b.x, b.y, 0.0f);
  immVertex3f(pos, c.x, c.y, 0.0f);
  immEnd();
  immUnbindProgram();
}

void fill_circle(const float2 center, const float radius, const float4 &color)
{
  constexpr int segments = 16;
  const uint pos = pos_attr();
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_TRI_FAN, segments + 2);
  immVertex3f(pos, center.x, center.y, 0.0f);
  for (int s = 0; s <= segments; s++) {
    const float a = 2.0f * float(M_PI) * s / segments;
    immVertex3f(pos, center.x + radius * std::cos(a), center.y + radius * std::sin(a), 0.0f);
  }
  immEnd();
  immUnbindProgram();
}

float4 theme_color(const int id, const float alpha = 1.0f)
{
  float4 c;
  ui::theme::get_color_4fv(id, c);
  c.w *= alpha;
  return c;
}

/** The header color of a node, by its class, as Blender's `node_get_colorid` chooses it (the
 * viewer's and the output's active states come in P4 with the overlays). */
int node_header_color_id(const bNode &node)
{
  const int nclass = node.typeinfo->ui_class ? node.typeinfo->ui_class(&node) :
                                               node.typeinfo->nclass;
  switch (nclass) {
    case NODE_CLASS_INPUT:
      return TH_NODE_INPUT;
    case NODE_CLASS_OUTPUT:
      return (node.flag & NODE_DO_OUTPUT) ? TH_NODE_OUTPUT : TH_NODE;
    case NODE_CLASS_CONVERTER:
      return TH_NODE_CONVERTER;
    case NODE_CLASS_OP_COLOR:
      return TH_NODE_COLOR;
    case NODE_CLASS_OP_VECTOR:
      return TH_NODE_VECTOR;
    case NODE_CLASS_OP_FILTER:
      return TH_NODE_FILTER;
    case NODE_CLASS_GROUP:
      return TH_NODE_GROUP;
    case NODE_CLASS_INTERFACE:
      return TH_NODE_INTERFACE;
    case NODE_CLASS_MATTE:
      return TH_NODE_MATTE;
    case NODE_CLASS_DISTORT:
      return TH_NODE_DISTORT;
    case NODE_CLASS_TEXTURE:
      return TH_NODE_TEXTURE;
    case NODE_CLASS_SHADER:
      return TH_NODE_SHADER;
    case NODE_CLASS_SCRIPT:
      return TH_NODE_SCRIPT;
    case NODE_CLASS_GEOMETRY:
      return TH_NODE_GEOMETRY;
    case NODE_CLASS_ATTRIBUTE:
      return TH_NODE_ATTRIBUTE;
    default:
      return TH_NODE;
  }
}

float4 socket_color(const bNodeSocket &socket)
{
  float4 c(0.6f, 0.6f, 0.6f, 1.0f);
  if (socket.typeinfo && socket.typeinfo->draw_color_simple) {
    socket.typeinfo->draw_color_simple(socket.typeinfo, c);
  }
  return c;
}

/** A label quad: `text` at `px` pixels, its left edge at `x`, centered on `center_y` (2D space). */
void draw_label(const std::string &text,
                const int px,
                const bool bold,
                const float x,
                const float center_y,
                const float max_width,
                const float4 &color,
                const float ppu,
                const bool align_right = false)
{
  int2 size;
  gpu::Texture *tex = text_texture(text, px, bold, size);
  if (tex == nullptr || ppu <= 0.0f) {
    return;
  }
  const float w = std::min(float(size.x) / ppu, max_width);
  const float h = float(size.y) / ppu;
  const float u1 = std::min(1.0f, w * ppu / float(size.x));
  const float x0 = align_right ? x - w : x;
  GPUVertFormat *format = immVertexFormat();
  const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
  immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
  immUniformColor4fv(color);
  immBindTexture("image", tex);
  immBegin(GPU_PRIM_TRI_STRIP, 4);
  /* The bitmap's first row is its top (texture coordinate v = 0 at the first row). */
  immAttr2f(uv, 0.0f, 1.0f);
  immVertex3f(pos, x0, center_y - h / 2, 0.0f);
  immAttr2f(uv, u1, 1.0f);
  immVertex3f(pos, x0 + w, center_y - h / 2, 0.0f);
  immAttr2f(uv, 0.0f, 0.0f);
  immVertex3f(pos, x0, center_y + h / 2, 0.0f);
  immAttr2f(uv, u1, 0.0f);
  immVertex3f(pos, x0 + w, center_y + h / 2, 0.0f);
  immEnd();
  immUnbindProgram();
}

}  // namespace

bool node_backdrop_shows(const SpaceNode &snode)
{
  /* Blender's conditions in `draw_nodespace_back_pix`: Backdrop on, the scene's compositor tree,
   * and the tree path's level whose viewer is the active one. */
  if (!(snode.flag & SNODE_BACKDRAW) || !ED_node_is_compositor(&snode) ||
      snode.node_tree_sub_type != SNODE_COMPOSITOR_SCENE)
  {
    return false;
  }
  const bNodeTreePath *path = snode.treepath.last();
  const bNodeInstanceKey active_key = snode.nodetree ? snode.nodetree->active_viewer_key :
                                                       bke::NODE_INSTANCE_KEY_NONE;
  const bNodeInstanceKey parent_key = path ? path->parent_key : bke::NODE_INSTANCE_KEY_NONE;
  return parent_key.value == active_key.value;
}

namespace {

class NodeDrawer final : public canvas::ContentDrawer {
 public:
  /**
   * Blender's viewport structure (the host's v1.1, 2026-11-24): the node editor's main region is
   * a viewport region in Blender, drawn into the viewport's overlay and merged without color
   * management (the theme's colors show as they are; the plain target gives the same picture, as
   * measured on the iPad). The one thing that needs the two targets is the compositor's backdrop:
   * Blender's draw manager draws the Viewer image into the color target and turns the viewport's
   * color management on while it shows (`draw_nodespace_back_pix`), and the nodes lie over it in
   * the overlay. So the canvas asks for the two targets only while the backdrop is to show (they
   * cost 12 bytes a pixel). Since C3 (2026-11-25) every tree is drawn on them by default (see
   * `wants_viewport`).
   */
  bool wants_viewport(const bContext &C) override
  {
    /* C3 (2026-11-25): the viewport targets for every tree, as Blender's node region is a viewport
     * region (the viewport's plain-target probe: a translucent add-on rectangle over the ground came
     * out 141 on the plain target where Blender's reads 188, display-value blending against the
     * viewport overlay's). (Its switch back to the plain target is gone with F6, 12-05.) */
    UNUSED_VARS(C);
    return true;
  }

  bool draw_viewport(const bContext &C,
                     const ARegion &region,
                     const canvas::DrawInfo &info,
                     canvas::ColorSource &r_color) override
  {
    const Scene *scene = CTX_data_scene(&C);
    if (scene == nullptr || info.overlay_fb == nullptr) {
      return false;
    }
    /* The merge, as Blender's for this region: color managed only while the compositor's backdrop
     * shows (the Viewer image in the color target, shown through the scene's view and display);
     * else Blender's plain merge, where a theme color stays what it is. */
    const SpaceNode *snode = CTX_wm_space_node(&C);
    r_color.managed = snode != nullptr && node_backdrop_shows(*snode);
    r_color.scene = scene;
    /* The overlay as Blender's node editor binds it (`node_draw_space`): without the sRGB
     * conversion, so the theme's colors go in as they are and what is translucent blends in
     * display values, as on the plain target and on Desktop. (Bound with the conversion, the
     * hardware blended in linear light: the passepartout over the ground came out 25 where
     * Blender's own reads 22; the iPad, 2026-11-24.) */
    GPU_framebuffer_bind_no_srgb(info.overlay_fb);
    this->draw_content(C, region, info, true);
    return true;
  }

  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo &info) override
  {
    if (info.viewport_merged) {
      /* Everything is in the overlay already. */
      return;
    }
    this->draw_content(C, region, info, false);
  }

 private:
  /** The whole picture. `overlay`: into the viewport's overlay target, bound without the sRGB
   * conversion as Blender's node editor binds it (the theme's colors go in as they are), else
   * onto the plain target in display values. The same drawing either way. */
  /**
   * C4: the backdrop's gizmos (the active node's Crop, Box or Ellipse Mask, Glare, Corner Pin or
   * Split, the Viewer's transform), drawn by Blender's own gizmo drawing as `node_draw_space` draws
   * them: in region pixels after the backdrop and its render region, under the nodes. Their boxes
   * are kept for routing a touch (#backdrop_gizmo_boxes).
   */
  void draw_backdrop_gizmos(const bContext &C,
                            const SpaceNode &snode,
                            const ARegion &region,
                            const canvas::DrawInfo &info)
  {
    Vector<rctf> &boxes = backdrop_gizmo_boxes();
    boxes.clear();
    wmGizmoMap *gzmap = region.runtime->gizmo_map;
    if (gzmap == nullptr || !node_backdrop_shows(snode)) {
      return;
    }
    Vector<wmGizmo *> visible;
    WM_gizmomap_prepare(gzmap, &C, WM_GIZMOMAP_DRAWSTEP_2D, &visible);
    const float touch = 22.0f * info.point_px;
    for (wmGizmo *gz : visible) {
      float4x4 m;
      WM_gizmo_calc_matrix_final(gz, m.ptr());
      const float2 o = math::transform_point(m, float3(0.0f)).xy();
      rctf box;
      BLI_rctf_init(&box, o.x - touch, o.x + touch, o.y - touch, o.y + touch);
      if (STREQ(gz->type->idname, "GIZMO_GT_cage_2d")) {
        float dims[2];
        RNA_float_get_array(gz->ptr, "dimensions", dims);
        for (const float2 c : {float2(-0.5f, -0.5f), float2(0.5f, -0.5f), float2(0.5f, 0.5f), float2(-0.5f, 0.5f)}) {
          const float2 p = math::transform_point(m, float3(c.x * dims[0], c.y * dims[1], 0.0f)).xy();
          BLI_rctf_do_minmax_v(&box, p);
        }
        BLI_rctf_pad(&box, touch, touch);
      }
      boxes.append(box);
    }
    /* Development (`sharit_nodes_log_`): the gizmos drawn, their type and unpadded box (region
     * pixels), in Documents/run/sharit_backdrop_gizmos.txt when they change. */
    if (SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
      std::string text;
      for (const int64_t i : visible.index_range()) {
        const rctf &bx = boxes[i];
        char line[256];
        snprintf(line, sizeof(line), "gizmo %s %s %.1f %.1f %.1f %.1f\n", visible[i]->parent_gzgroup->type->idname,
                 visible[i]->type->idname, bx.xmin + touch, bx.ymin + touch, bx.xmax - touch, bx.ymax - touch);
        text += line;
      }
      static std::string last;
      if (text != last) {
        last = text;
        const std::string path = documents_dir() + "/run/sharit_backdrop_gizmos.txt";
        if (FILE *f = fopen(path.c_str(), "w")) {
          fputs(text.empty() ? "none\n" : text.c_str(), f);
          fclose(f);
        }
      }
    }
    if (visible.is_empty()) {
      return;
    }
    /* Region pixels over the visible part (the targets are as large as that). */
    const float2 a = math::transform_point(info.view_to_region, float2(info.visible_view.xmin, info.visible_view.ymin));
    const float2 b = math::transform_point(info.view_to_region, float2(info.visible_view.xmax, info.visible_view.ymax));
    GPU_matrix_push_projection();
    GPU_matrix_push();
    wmOrtho2(std::min(a.x, b.x), std::max(a.x, b.x), std::min(a.y, b.y), std::max(a.y, b.y));
    GPU_matrix_identity_set();
    WM_gizmomap_draw(gzmap, &C, WM_GIZMOMAP_DRAWSTEP_2D);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_framebuffer_bind_no_srgb(info.overlay_fb);
  }

  void draw_content(const bContext &C,
                    const ARegion &region,
                    const canvas::DrawInfo &info,
                    const bool overlay)
  {
    place_ = region_place(region);
    const SpaceNode *snode = CTX_wm_space_node(&C);
    ui::theme::theme_set(SPACE_NODE, RGN_TYPE_WINDOW);
    const float4 back = theme_color(TH_BACK);
    if (overlay) {
      /* The ground as a filled rectangle in the theme's color, over the visible part only (the
       * target is as large as that). */
      const float2 a = math::transform_point(
          info.view_to_region, float2(info.visible_view.xmin, info.visible_view.ymin));
      const float2 b = math::transform_point(
          info.view_to_region, float2(info.visible_view.xmax, info.visible_view.ymax));
      GPU_blend(GPU_BLEND_NONE);
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4f(back.x, back.y, back.z, 1.0f);
      immRectf(pos,
               std::min(a.x, b.x) - 1.0f,
               std::min(a.y, b.y) - 1.0f,
               std::max(a.x, b.x) + 1.0f,
               std::max(a.y, b.y) + 1.0f);
      immUnbindProgram();
    }
    else {
      GPU_clear_color(back.x, back.y, back.z, 1.0f);
    }
    if (snode == nullptr || snode->edittree == nullptr) {
      return;
    }
    const float ppu = pixels_per_unit(info);
    const rctf &vis = info.visible_view;
    /* Add-ons' and tools' PRE_VIEW callbacks where Blender's `node_draw_space` draws them: after
     * the ground, before the grid and the nodes, in the editor's 2D space. (POST_VIEW: after the
     * nodes here on the viewport targets, by the host after the content on the plain target;
     * POST_PIXEL by the host, as `ED_region_do_draw`.) */
    GPU_matrix_push();
    GPU_matrix_set(view_model_matrix(info).ptr());
    ED_region_draw_cb_draw(&C, const_cast<ARegion *>(&region), REGION_DRAW_PRE_VIEW);
    GPU_matrix_pop();
    GPU_blend(GPU_BLEND_NONE);
    if (overlay) {
      /* Blender's order under the nodes: the grid, then the compositor's backdrop (the picture into
       * the color target, the overlay opened over it, so no grid dot shows on the picture), then
       * the render region's frame; everything after lies over the picture. */
      GPU_matrix_push();
      GPU_matrix_set(view_model_matrix(info).ptr());
      GPU_blend(GPU_BLEND_ALPHA);
      this->draw_grid(vis, ppu);
      GPU_matrix_pop();
      this->draw_backdrop(C, *snode, region, info);
      /* (The host's call leaves the overlay bound its own way.) */
      GPU_framebuffer_bind_no_srgb(info.overlay_fb);
      this->draw_render_region(C, *snode, region);
      this->draw_backdrop_gizmos(C, *snode, region, info);
    }
    bNodeTree &ntree = *snode->edittree;
    ntree.ensure_topology_cache();
    node_warnings_update(C, *snode, ntree);
    const Scene *scene = CTX_data_scene(&C);
    node_previews_update(C, *snode, ntree);
    /* The editor's overlay toggles the drawing follows. */
    const bool overlays = snode->overlay.flag & SN_OVERLAY_SHOW_OVERLAYS;
    wire_colors_ = overlays && (snode->overlay.flag & SN_OVERLAY_SHOW_WIRE_COLORS);
    reroute_auto_labels_ = overlays && (snode->overlay.flag & SN_OVERLAY_SHOW_REROUTE_AUTO_LABELS);

    GPU_matrix_push();
    GPU_matrix_set(view_model_matrix(info).ptr());
    GPU_blend(GPU_BLEND_ALPHA);

    last_draw_scale() = float2(ppu, info.point_px);
    if (!overlay) {
      this->draw_grid(vis, ppu);
    }

    /* Zones and frames first (they hold the nodes), the wider under the narrower as Blender
     * orders them; then the zones' contours over all of them; then links, then nodes on top in
     * draw order. */
    {
      const Vector<ZoneOutline> zones = zone_outlines(*snode, ntree);
      struct Ground {
        float width;
        const ZoneOutline *zone;
        const bNode *frame;
      };
      Vector<Ground> grounds;
      for (const ZoneOutline &zone : zones) {
        grounds.append({zone.width, &zone, nullptr});
      }
      for (const bNode *node : ntree.all_nodes()) {
        if (node->is_frame()) {
          grounds.append({BLI_rctf_size_x(&node->runtime->draw_bounds), nullptr, node});
        }
      }
      std::stable_sort(grounds.begin(), grounds.end(), [](const Ground &a, const Ground &b) {
        return a.width > b.width;
      });
      for (const Ground &ground : grounds) {
        if (ground.frame) {
          this->draw_frame(*ground.frame, vis, ppu);
        }
        else {
          this->draw_zone_ground(*ground.zone, back);
        }
      }
      for (const ZoneOutline &zone : zones) {
        Vector<float2> closed = zone.points;
        closed.append(zone.points.first());
        float4 contour = theme_color(zone.invalid ? int(TH_REDALERT) : zone.theme_id);
        contour.w = 1.0f;
        this->draw_polyline(closed, contour, std::max(1.0f, ppu * U.pixelsize), info);
      }
    }
    this->draw_links(ntree, vis, ppu, info);
    for (bNode *node : ntree.all_nodes()) {
      if (!node->is_frame()) {
        this->draw_node(ntree, *node, vis, ppu, info, scene);
      }
    }
    /* Annotations (the Annotations overlay with the editor's annotations shown, as Blender's
     * `node_draw_space`): the strokes are content, drawn by Blender's own annotation drawing in the
     * editor's 2D space, over the nodes. */
    const bool annotations = (snode->overlay.flag & SN_OVERLAY_SHOW_OVERLAYS) &&
                             (snode->flag & SNODE_SHOW_GPENCIL) && snode->treepath.last();
    if (annotations) {
      ED_annotation_draw_view2d(&C, true);
      GPU_blend(GPU_BLEND_ALPHA);
    }
    /* Blender's link drag in progress (`NODE_OT_link`, run from a forwarded touch). */
    if (snode->runtime && snode->runtime->linkdrag) {
      for (const bNodeLink &link : snode->runtime->linkdrag->links) {
        this->draw_dragged_link(*snode, link, ppu, info);
      }
    }
    /* A stroke tool's stroke. */
    if (tool_stroke().size() >= 2) {
      this->draw_stroke(info);
    }
    if (const std::optional<rctf> &box = box_select_rect()) {
      fill_round_rect(*box, 0.0f, theme_color(TH_SELECT, 0.12f));
      outline_round_rect(*box, 0.0f, theme_color(TH_SELECT, 0.8f), 1.5f, info);
    }

    GPU_blend(GPU_BLEND_NONE);
    GPU_matrix_pop();
    if (overlay) {
      /* Add-ons' and tools' POST_VIEW callbacks where Blender's `node_draw_space` draws them: after
       * the nodes, under the overlay's no-sRGB binding, in the editor's 2D space (C3). */
      GPU_matrix_push();
      GPU_matrix_set(view_model_matrix(info).ptr());
      ED_region_draw_cb_draw(&C, const_cast<ARegion *>(&region), REGION_DRAW_POST_VIEW);
      GPU_matrix_pop();
      GPU_blend(GPU_BLEND_NONE);
      info.view_callbacks_drawn = true;
    }
    if (annotations) {
      /* The screen-space strokes, in region pixels. */
      ED_annotation_draw_view2d(&C, false);
      GPU_blend(GPU_BLEND_NONE);
    }
    node_previews_draw_end();
    text_frame_end();
    rows_images_frame_end();
  }

 private:
  /** The region drawn (F2: its place, set at each draw; for the bodies' and pictures' caches). */
  keys::Place place_;
  /** The inputs of the node being drawn whose value row shows (live, or as its picture): the
   * row has the input's name, so the canvas doesn't draw it a second time. */
  Vector<int, 16> shown_inputs_;
  /** The Wire Colors overlay: links in their sockets' colors; else in the theme's wire color. */
  bool wire_colors_ = true;
  /** The Reroute Auto Labels overlay: an unlabelled reroute shows the label upstream of it. */
  bool reroute_auto_labels_ = false;

  /** As Blender's `reroute_node_get_auto_label`: the label of the nearest labelled reroute on the
   * way upstream through reroutes; empty when there is none (or the links run in a circle). */
  static std::string reroute_auto_label(const bNode &src)
  {
    Vector<const bNode *, 16> seen;
    for (const bNode *reroute = &src; reroute != nullptr && !seen.contains(reroute);) {
      if (reroute->label[0] != '\0') {
        return reroute->label;
      }
      seen.append(reroute);
      const Span<const bNodeSocket *> inputs = reroute->input_sockets();
      if (inputs.is_empty() || inputs[0]->directly_linked_links().is_empty()) {
        break;
      }
      const bNode *from = inputs[0]->directly_linked_links().first()->fromnode;
      reroute = (from != nullptr && from->is_reroute()) ? from : nullptr;
    }
    return "";
  }

  /**
   * The node's button areas where their rows are not live: a picture of the same rows (the level
   * of detail between "cards and titles" and "live controls"). From 16 pt per row on screen (below
   * that the text could not be read); at the live zoom too, until the body's view is there.
   */
  void draw_bodies(bNodeTree &ntree, const bNode &node, const float ppu, const canvas::DrawInfo &info)
  {
    shown_inputs_.clear();
    const Span<BodyRect> bodies = layout_last_bodies(ntree);
    if (bodies.is_empty() || !place_.is_set() || info.point_px <= 0.0f) {
      return;
    }
    const float row_pt = float(NODE_DY) * ppu / info.point_px;
    if (row_pt < 16.0f) {
      return;
    }
    /* View space per kit point in a body (one kit row is one of Blender's rows). */
    const float k = float(NODE_DY) / 44.0f;
    for (const BodyRect &rect : bodies) {
      if (rect.node_identifier != node.identifier) {
        continue;
      }
      if (bodies_is_live(place_, rect.node_identifier, rect.layout_index)) {
        if (is_input_layout_index(rect.layout_index)) {
          shown_inputs_.append(input_index_of_layout_index(rect.layout_index));
        }
        continue;
      }
      float2 size_pt;
      gpu::Texture *tex = rows_image(place_,
                                     ntree,
                                     const_cast<bNode &>(node),
                                     rect.layout_index,
                                     rect.width / k,
                                     k * ppu,
                                     size_pt);
      if (tex == nullptr) {
        continue;
      }
      if (is_input_layout_index(rect.layout_index)) {
        shown_inputs_.append(input_index_of_layout_index(rect.layout_index));
      }
      /* As the live rows sit: from the area's top left (plain rows, no margins of their own). */
      const float x0 = rect.x, x1 = x0 + size_pt.x * k;
      const float y1 = rect.y_top, y0 = y1 - size_pt.y * k;
      const float alpha = node.is_muted() ? 0.5f : 1.0f;
      GPU_blend(GPU_BLEND_ALPHA_PREMULT);
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
      immUniformColor4f(alpha, alpha, alpha, alpha);
      immBindTexture("image", tex);
      immBegin(GPU_PRIM_TRI_STRIP, 4);
      /* The bitmap's first row is its top. */
      immAttr2f(uv, 0.0f, 1.0f);
      immVertex3f(pos, x0, y0, 0.0f);
      immAttr2f(uv, 1.0f, 1.0f);
      immVertex3f(pos, x1, y0, 0.0f);
      immAttr2f(uv, 0.0f, 0.0f);
      immVertex3f(pos, x0, y1, 0.0f);
      immAttr2f(uv, 1.0f, 0.0f);
      immVertex3f(pos, x1, y1, 0.0f);
      immEnd();
      immUnbindProgram();
      GPU_blend(GPU_BLEND_ALPHA);
    }
  }

  void draw_dragged_link(const SpaceNode &snode,
                         const bNodeLink &link,
                         const float ppu,
                         const canvas::DrawInfo &info)
  {
    const std::array<float2, 4> cp = space_node::node_link_bezier_points_dragged(snode, link);
    std::array<float2, NODE_LINK_RESOL + 1> points;
    for (const int i : IndexRange(points.size())) {
      const float t = float(i) / float(points.size() - 1), u = 1.0f - t;
      points[i] = u * u * u * cp[0] + 3.0f * u * u * t * cp[1] + 3.0f * u * t * t * cp[2] +
                  t * t * t * cp[3];
    }
    const bNodeSocket *socket = link.fromsock ? link.fromsock : link.tosock;
    const float4 color = socket ? socket_color(*socket) : theme_color(TH_WIRE);
    this->draw_polyline(points, color, std::clamp(0.15f * NODE_DY * ppu, 1.5f, 5.0f), info);
  }

  void draw_stroke(const canvas::DrawInfo &info)
  {
    const float4 color = tool_mode() == ToolMode::CutLinks ? theme_color(TH_REDALERT, 0.9f) :
                                                             theme_color(TH_SELECT, 0.9f);
    if (tool_mode() == ToolMode::Lasso && tool_stroke().size() >= 3) {
      /* The lasso closed back to where it began. */
      Vector<float2> closed(tool_stroke());
      closed.append(closed.first());
      this->draw_polyline(closed, color, std::max(2.0f, 1.5f * info.point_px), info);
      return;
    }
    if (tool_mode() == ToolMode::Circle && !tool_stroke().is_empty()) {
      /* The circle under the finger, its 22 pt radius. */
      const float2 scale = last_draw_scale();
      const float r = scale.x > 0.0f ? 22.0f * scale.y / scale.x : NODE_SOCKSIZE;
      Vector<float2> ring;
      for (int i = 0; i <= 32; i++) {
        const float a = float(i) / 32.0f * 2.0f * float(M_PI);
        ring.append(tool_stroke().last() + r * float2(std::cos(a), std::sin(a)));
      }
      this->draw_polyline(ring, color, std::max(2.0f, 1.5f * info.point_px), info);
      return;
    }
    this->draw_polyline(tool_stroke(), color, std::max(2.0f, 1.5f * info.point_px), info);
  }

  void draw_polyline(const Span<float2> points,
                     const float4 &color,
                     const float width_px,
                     const canvas::DrawInfo &info)
  {
    const uint pos = pos_attr();
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    const float viewport[2] = {float(info.size_px.x), float(info.size_px.y)};
    immUniform2fv("viewportSize", viewport);
    immUniform1f("lineWidth", width_px);
    immUniformColor4fv(color);
    immBegin(GPU_PRIM_LINE_STRIP, int(points.size()));
    for (const float2 &p : points) {
      immVertex3f(pos, p.x, p.y, 0.0f);
    }
    immEnd();
    immUnbindProgram();
  }

  /** A zone's ground: its theme color over the canvas' ground by the color's own strength. */
  void draw_zone_ground(const ZoneOutline &zone, const float4 &back)
  {
    float4 color = theme_color(zone.theme_id);
    if (color.w == 0.0f || zone.points.size() < 3) {
      return;
    }
    const float fac = color.w;
    color = float4(back.x + (color.x - back.x) * fac,
                   back.y + (color.y - back.y) * fac,
                   back.z + (color.z - back.z) * fac,
                   1.0f);
    const uint pos = pos_attr();
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(color);
    immBegin(GPU_PRIM_TRI_FAN, int(zone.points.size()) + 1);
    for (const float2 &p : zone.points) {
      immVertex3f(pos, p.x, p.y, 0.0f);
    }
    immVertex3f(pos, zone.points[0].x, zone.points[0].y, 0.0f);
    immEnd();
    immUnbindProgram();
  }

  void draw_grid(const rctf &vis, const float ppu)
  {
    const float step = NODE_GRID_STEP_SIZE;
    if (step * ppu < 8.0f) {
      return;
    }
    const float4 color = theme_color(TH_GRID, 0.6f);
    const float radius = std::max(1.0f, 1.25f * U.pixelsize) / ppu;
    const uint pos = pos_attr();
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(color);
    const int nx = int((vis.xmax - vis.xmin) / step) + 2;
    const int ny = int((vis.ymax - vis.ymin) / step) + 2;
    if (int64_t(nx) * ny > 40000) {
      immUnbindProgram();
      return;
    }
    immBegin(GPU_PRIM_TRIS, nx * ny * 6);
    const float x0 = std::floor(vis.xmin / step) * step;
    const float y0 = std::floor(vis.ymin / step) * step;
    for (int i = 0; i < nx; i++) {
      for (int j = 0; j < ny; j++) {
        const float x = x0 + i * step, y = y0 + j * step;
        immVertex3f(pos, x - radius, y - radius, 0.0f);
        immVertex3f(pos, x + radius, y - radius, 0.0f);
        immVertex3f(pos, x + radius, y + radius, 0.0f);
        immVertex3f(pos, x - radius, y - radius, 0.0f);
        immVertex3f(pos, x + radius, y + radius, 0.0f);
        immVertex3f(pos, x - radius, y + radius, 0.0f);
      }
    }
    immEnd();
    immUnbindProgram();
  }

  void draw_frame(const bNode &node, const rctf &vis, const float ppu)
  {
    const rctf &r = node.runtime->draw_bounds;
    if (!BLI_rctf_isect(&r, &vis, nullptr)) {
      return;
    }
    float4 color = theme_color(TH_NODE_FRAME);
    if (node.flag & NODE_CUSTOM_COLOR) {
      color = float4(node.color[0], node.color[1], node.color[2], color.w);
    }
    fill_round_rect(r, 0.25f * NODE_DY, color);
    if (node.flag & SELECT) {
      fill_round_rect(r, 0.25f * NODE_DY, theme_color(TH_SELECT, 0.08f));
    }
    const int px = int(0.7f * NODE_DY * ppu);
    if (px >= 9) {
      draw_label(bke::node_label(node.owner_tree(), node),
                 px,
                 false,
                 r.xmin + 0.5f * NODE_DY,
                 r.ymax - 0.6f * NODE_DY,
                 BLI_rctf_size_x(&r) - NODE_DY,
                 theme_color(TH_TEXT, 0.9f),
                 ppu);
    }
  }

  /**
   * The compositor's backdrop (Blender's `draw_nodespace_back_pix`): the Viewer node's image behind
   * the nodes, centered in the region and moved and zoomed by the space's own `xof`, `yof` and
   * `zoom`, shown through the scene's view and display. The picture goes into the color target and
   * the overlay is opened over it (the canvas host's `image_draw_viewport`: under a
   * picture with alpha the editor's background shows, as Blender blends the backdrop over it), so
   * the grid, the links and the nodes drawn into the overlay afterwards lie over the picture.
   * Only for the scene's compositor tree with Backdrop on, and only at the level of the tree path
   * whose viewer is the active one, as Blender.
   */
  void draw_backdrop(const bContext &C,
                     const SpaceNode &snode,
                     const ARegion &region,
                     const canvas::DrawInfo &info)
  {
    if (!node_backdrop_shows(snode) || info.color_fb == nullptr || info.overlay_fb == nullptr) {
      return;
    }
    Main *bmain = CTX_data_main(&C);
    Image *image = BKE_image_ensure_viewer(bmain, IMA_TYPE_COMPOSITE, "Viewer Node");
    if (image == nullptr) {
      return;
    }
    /* The picture's size and its display window's offset, from its buffer. */
    int2 size(0);
    float2 offset(0.0f);
    {
      void *lock = nullptr;
      ImBuf *ibuf = BKE_image_acquire_ibuf(image, nullptr, &lock);
      if (ibuf) {
        size = int2(ibuf->x, ibuf->y);
        if (flag_is_set(ibuf->flags, ImBufFlags::HasDisplayWindow)) {
          offset = float2(ibuf->display_offset);
        }
      }
      BKE_image_release_ibuf(image, ibuf, lock);
    }
    if (size.x <= 0 || size.y <= 0) {
      return;
    }
    /* Blender's placement, in region pixels. */
    const float x = (float(region.winx) - snode.zoom * float(size.x)) / 2.0f + snode.xof +
                    offset.x * snode.zoom;
    const float y = (float(region.winy) - snode.zoom * float(size.y)) / 2.0f + snode.yof +
                    offset.y * snode.zoom;
    float3x3 image_to_target = float3x3::identity();
    image_to_target[0][0] = snode.zoom * float(size.x);
    image_to_target[1][1] = snode.zoom * float(size.y);
    image_to_target[2][0] = x;
    image_to_target[2][1] = y;
    /* The backdrop's channel choice in the Image Editor's flags (what the host's call takes). */
    int channels = 0;
    if (snode.flag & SNODE_USE_ALPHA) {
      channels |= SI_USE_ALPHA;
    }
    if (snode.flag & SNODE_SHOW_ALPHA) {
      channels |= SI_SHOW_ALPHA;
    }
    if (snode.flag & SNODE_SHOW_R) {
      channels |= SI_SHOW_R;
    }
    if (snode.flag & SNODE_SHOW_G) {
      channels |= SI_SHOW_G;
    }
    if (snode.flag & SNODE_SHOW_B) {
      channels |= SI_SHOW_B;
    }
    /* Development (`sharit_nodes_log_`): a line whenever the backdrop's size or place changes
     * ("backdrop 1920x1080 at 210.0,96.5 zoom 1.00"). */
    if (SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
      char line[160];
      snprintf(line, sizeof(line), "backdrop %dx%d at %.1f,%.1f zoom %.2f", size.x, size.y, x, y, snode.zoom);
      static std::string last_line;
      if (last_line != line) {
        last_line = line;
        const std::string path = documents_dir() + "/run/sharit_nodes.log";
        if (FILE *file = BLI_fopen(path.c_str(), "a")) {
          fprintf(file, "%s\n", line);
          fclose(file);
        }
      }
    }
    /* The editor's background under a picture with alpha (the theme's color as the theme has it). */
    const float4 under = theme_color(TH_BACK);
    canvas::image_draw_viewport(
        image, nullptr, image_to_target, channels, info.color_fb, info.overlay_fb, &under);
    /* (The call leaves the overlay bound: the node picture follows.) */
  }

  /**
   * The render region over the backdrop (Blender's `ED_region_render_region_draw`, called from
   * `node_draw_space`): in a compositor editor with Backdrop on and the Render Region overlay
   * showing, everything outside the scene's render frame is darkened by the passepartout's
   * strength and the frame is outlined in the text color. The frame is the scene's render size at
   * the backdrop's zoom, centered where the backdrop is. Region pixels; into the overlay.
   */
  void draw_render_region(const bContext &C, const SpaceNode &snode, const ARegion &region)
  {
    const Scene *scene = CTX_data_scene(&C);
    if (scene == nullptr || !ED_node_is_compositor(&snode) ||
        !(snode.overlay.flag & SN_OVERLAY_SHOW_OVERLAYS) ||
        !(snode.overlay.flag & SN_OVERLAY_SHOW_RENDER_REGION) || !(snode.flag & SNODE_BACKDRAW))
    {
      return;
    }
    int width = 0, height = 0;
    BKE_render_resolution(&scene->r, true, &width, &height);
    /* (Whole pixels for the center, as Blender's call passes them.) */
    const float cx = float(region.winx / 2 + int(snode.xof));
    const float cy = float(region.winy / 2 + int(snode.yof));
    const float x1 = cx - 0.5f * snode.zoom * float(width);
    const float x2 = cx + 0.5f * snode.zoom * float(width);
    const float y1 = cy - 0.5f * snode.zoom * float(height);
    const float y2 = cy + 0.5f * snode.zoom * float(height);
    GPU_blend(GPU_BLEND_ALPHA);
    const uint pos = GPU_vertformat_attr_add(
        immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    const float alpha = snode.overlay.passepartout_alpha;
    if (alpha > 0.0f) {
      const float far = 1.0e5f;
      immUniformColor4f(0.0f, 0.0f, 0.0f, alpha);
      immRectf(pos, -far, y2, far, far);
      immRectf(pos, -far, -far, far, y1);
      immRectf(pos, -far, y1, x1, y2);
      immRectf(pos, x2, y1, far, y2);
    }
    const float4 wire = theme_color(TH_TEXT);
    immUniformColor4f(wire.x, wire.y, wire.z, 1.0f);
    immBegin(GPU_PRIM_LINE_LOOP, 4);
    immVertex2f(pos, x1, y1);
    immVertex2f(pos, x2, y1);
    immVertex2f(pos, x2, y2);
    immVertex2f(pos, x1, y2);
    immEnd();
    immUnbindProgram();
  }

  /**
   * A node's preview (Blender's `node_draw_preview`): the picture the evaluation logged for the
   * node, fitted into `prv` and centered, on Blender's alpha checker, shown through the scene's
   * view and display by Blender's own image-buffer draw (`ED_draw_imbuf`: the picture is content,
   * and its color management is Blender's), a thin dark outline around it.
   */
  /** `scene`: the scene of this draw, whose view and display the preview is shown through. */
  void draw_preview(const ImBuf &preview,
                    const rctf &prv,
                    const canvas::DrawInfo &info,
                    const Scene *scene)
  {
    if (scene == nullptr) {
      return;
    }
    const float xrect = BLI_rctf_size_x(&prv), yrect = BLI_rctf_size_y(&prv);
    const float xscale = xrect / float(preview.x), yscale = yrect / float(preview.y);
    rctf draw_rect = prv;
    float scale;
    if (xscale < yscale) {
      const float offset = 0.5f * (yrect - float(preview.y) * xscale);
      draw_rect.ymin += offset;
      draw_rect.ymax -= offset;
      scale = xscale;
    }
    else {
      const float offset = 0.5f * (xrect - float(preview.x) * yscale);
      draw_rect.xmin += offset;
      draw_rect.xmax -= offset;
      scale = yscale;
    }
    {
      const uint pos = GPU_vertformat_attr_add(
          immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_2D_CHECKER);
      /* (Blender's `UI_ALPHA_CHECKER_DARK` and `_LIGHT`.) */
      immUniform4f("color1", 100.0f / 255.0f, 100.0f / 255.0f, 100.0f / 255.0f, 1.0f);
      immUniform4f("color2", 160.0f / 255.0f, 160.0f / 255.0f, 160.0f / 255.0f, 1.0f);
      immUniform1i("size", 8);
      immRectf(pos, draw_rect.xmin, draw_rect.ymin, draw_rect.xmax, draw_rect.ymax);
      immUnbindProgram();
    }
    GPU_blend(GPU_BLEND_ALPHA);
    ED_draw_imbuf(&preview,
                  draw_rect.xmin,
                  draw_rect.ymin,
                  false,
                  &scene->view_settings,
                  &scene->display_settings,
                  scale,
                  scale);
    GPU_blend(GPU_BLEND_ALPHA);
    rctf outline = draw_rect;
    BLI_rctf_pad(&outline, 1.0f, 1.0f);
    outline_round_rect(outline, BASIS_RAD / 2, float4(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, info);
  }

  /**
   * The lines over a node while the editor's overlays show (Blender's
   * `node_draw_extra_info_panel`): how long it took, its named attributes, what its type says. A
   * ground between the editor's color and a node's with rounded top corners, then per line a
   * symbol and the text, the first line lowest; at a frame's lower left without a ground. Not
   * drawn where the text could not be read. A tap on them shows their tooltips (the gestures).
   */
  void draw_extra_info(const bNode &node,
                       const float ppu,
                       const canvas::DrawInfo &info,
                       const Scene *scene)
  {
    const Span<ExtraInfoRow> all_rows = node_extra_info(node);
    const int px = int(0.55f * NODE_DY * ppu);
    /* (The lines only where they can be read; the preview at any zoom.) */
    const Span<ExtraInfoRow> rows = px >= 9 ? all_rows : Span<ExtraInfoRow>();
    rctf rect;
    const bool has_rows = !rows.is_empty() && node_extra_info_rect(node, rect);
    rctf preview_rect;
    float preview_height = 0.0f;
    const ImBuf *preview = node.is_frame() ? nullptr : node_preview(node);
    const bool has_preview = preview != nullptr &&
                             node_preview_rect(node, preview_rect, preview_height);
    if (!has_rows && !has_preview) {
      return;
    }
    if (!node.is_frame()) {
      /* The ground under the preview and the lines over it. */
      const float padding = 3.0f * UI_SCALE_FAC;
      const rctf &rct = node.runtime->draw_bounds;
      rctf panel;
      panel.xmin = rct.xmin + padding;
      panel.xmax = rct.xmax - padding;
      panel.ymin = rct.ymax;
      panel.ymax = rct.ymax + preview_height +
                   (has_rows ? float(rows.size()) * extra_info_row_height() : 0.0f);
      float4 ground, outline;
      ui::theme::get_color_blend_4f(TH_BACK, TH_NODE, node.is_muted() ? 0.2f : 0.75f, ground);
      ground.w -= 0.35f;
      ui::theme::get_color_blend_shade_4fv(TH_BACK, TH_NODE, 0.4f, -20, outline);
      fill_round_rect(panel, BASIS_RAD, ground, 4 | 8);
      /* The outline's three sides (the fourth is the node's own top). */
      const float2 corners[4] = {float2(panel.xmin, panel.ymin),
                                 float2(panel.xmin, panel.ymax),
                                 float2(panel.xmax, panel.ymax),
                                 float2(panel.xmax, panel.ymin)};
      this->draw_polyline(Span<float2>(corners, 4), outline, std::max(1.0f, U.pixelsize), info);
    }
    if (has_preview) {
      this->draw_preview(*preview, preview_rect, info, scene);
    }
    if (!has_rows) {
      return;
    }
    const float4 text = theme_color(TH_TEXT, node.is_muted() ? 0.5f : 1.0f);
    const float row_h = extra_info_row_height();
    const float icon_left = rect.xmin + 6.0f * UI_SCALE_FAC;
    const float icon_width = 0.64f * U.widget_unit;
    const float text_left = icon_left + icon_width + 6.0f * UI_SCALE_FAC;
    for (const int i : rows.index_range()) {
      const float center_y = rect.ymin + (float(i) + 0.5f) * row_h;
      int2 size;
      if (gpu::Texture *symbol = symbol_texture(rows[i].symbol, px, size)) {
        const float w = float(size.x) / ppu, h = float(size.y) / ppu;
        const float2 center(icon_left + icon_width / 2, center_y);
        GPUVertFormat *format = immVertexFormat();
        const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
        const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
        immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
        immUniformColor4fv(text);
        immBindTexture("image", symbol);
        immBegin(GPU_PRIM_TRI_STRIP, 4);
        immAttr2f(uv, 0.0f, 1.0f);
        immVertex3f(pos, center.x - w / 2, center.y - h / 2, 0.0f);
        immAttr2f(uv, 1.0f, 1.0f);
        immVertex3f(pos, center.x + w / 2, center.y - h / 2, 0.0f);
        immAttr2f(uv, 0.0f, 0.0f);
        immVertex3f(pos, center.x - w / 2, center.y + h / 2, 0.0f);
        immAttr2f(uv, 1.0f, 0.0f);
        immVertex3f(pos, center.x + w / 2, center.y + h / 2, 0.0f);
        immEnd();
        immUnbindProgram();
      }
      draw_label(rows[i].text,
                 px,
                 false,
                 text_left,
                 center_y,
                 std::max(0.0f, rect.xmax - text_left),
                 text,
                 ppu);
    }
  }

  void draw_links(bNodeTree &ntree, const rctf &vis, const float ppu, const canvas::DrawInfo &info)
  {
    const float width_px = std::clamp(0.12f * NODE_DY * ppu, 1.0f, 4.0f * U.pixelsize);
    for (const bNodeLink *link : ntree.all_links()) {
      if (!link->fromsock || !link->tosock || !link->fromsock->is_visible() ||
          !link->tosock->is_visible())
      {
        continue;
      }
      std::array<float2, NODE_LINK_RESOL + 1> points;
      space_node::node_link_bezier_points_evaluated(*link, points);
      rctf bounds;
      BLI_rctf_init_minmax(&bounds);
      for (const float2 &p : points) {
        BLI_rctf_do_minmax_v(&bounds, p);
      }
      if (!BLI_rctf_isect(&bounds, &vis, nullptr)) {
        continue;
      }
      float4 from = wire_colors_ ? socket_color(*link->fromsock) : theme_color(TH_WIRE_INNER);
      float4 to = wire_colors_ ? socket_color(*link->tosock) : theme_color(TH_WIRE_INNER);
      if (!wire_colors_ && (link->flag & NODE_LINK_MUTED)) {
        /* (Without the sockets' colors Blender shows a muted link in red.) */
        from = to = theme_color(TH_REDALERT);
      }
      if (!(link->flag & NODE_LINK_VALID)) {
        from = to = theme_color(TH_REDALERT);
      }
      const float alpha = (link->flag & NODE_LINK_MUTED) ? 0.35f : 1.0f;
      /* A node dragged over this link would be inserted on it (Blender's transform sets the flag). */
      if (link->flag & NODE_LINK_INSERT_TARGET) {
        from = to = theme_color((link->flag & NODE_LINK_INSERT_TARGET_INVALID) ? TH_REDALERT :
                                                                                 TH_ACTIVE);
      }
      /* Links of selected nodes stand out (Blender blends them toward the selected-edge color
       * by that color's own strength). */
      const bool selected = (link->fromnode && (link->fromnode->flag & SELECT)) ||
                            (link->tonode && (link->tonode->flag & SELECT));
      if (selected && (link->flag & NODE_LINK_VALID) && !(link->flag & NODE_LINK_INSERT_TARGET)) {
        const float4 highlight = theme_color(TH_EDGE_SELECT);
        from = float4(math::interpolate(from.xyz(), highlight.xyz(), highlight.w), from.w);
        to = float4(math::interpolate(to.xyz(), highlight.xyz(), highlight.w), to.w);
      }
      /* A field's link (Geometry Nodes) is thinner and dashed: three quarters of every dash
       * length drawn, as Blender's. */
      const bool field = ntree.type == NTREE_GEOMETRY &&
                         nodes::socket_type_supports_fields(link->fromsock->type) &&
                         link->fromsock->may_be_field();
      const float link_width = field ? 0.7f * width_px : width_px;
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint col = GPU_vertformat_attr_add(
          format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_SMOOTH_COLOR);
      const float viewport[2] = {float(info.size_px.x), float(info.size_px.y)};
      immUniform2fv("viewportSize", viewport);
      immUniform1f("lineWidth", link_width);
      auto vertex = [&](const float2 p, const float t) {
        const float4 c = math::interpolate(from, to, t);
        immAttr4f(col, c.x, c.y, c.z, c.w * alpha);
        immVertex3f(pos, p.x, p.y, 0.0f);
      };
      const float dash_length = 10.0f * UI_SCALE_FAC;
      /* (Dashes shorter than three pixels would be a grey line: the link is drawn whole then.) */
      if (!field || dash_length * ppu < 3.0f) {
        immBegin(GPU_PRIM_LINE_STRIP, int(points.size()));
        for (const int i : IndexRange(points.size())) {
          vertex(points[i], float(i) / float(points.size() - 1));
        }
        immEnd();
      }
      else {
        /* The curve's points by length, cut into dashes. */
        std::array<float, NODE_LINK_RESOL + 1> length;
        length[0] = 0.0f;
        for (const int i : IndexRange(1, points.size() - 1)) {
          length[i] = length[i - 1] + math::distance(points[i - 1], points[i]);
        }
        const float total = length[points.size() - 1];
        auto point_at = [&](const float d, int &segment) {
          while (segment < int(points.size()) - 2 && length[segment + 1] < d) {
            segment++;
          }
          const float span = length[segment + 1] - length[segment];
          const float f = span > 0.0f ? (d - length[segment]) / span : 0.0f;
          return math::interpolate(points[segment], points[segment + 1], std::clamp(f, 0.0f, 1.0f));
        };
        const int dashes = std::min(400, int(total / dash_length) + 1);
        const float step = total / float(dashes);
        int segment = 0;
        for (int d = 0; d < dashes && total > 0.0f; d++) {
          const float start = step * float(d), end = start + 0.75f * step;
          /* A dash follows the curve: its ends and the curve's points between them. */
          Vector<std::pair<float2, float>, 8> run;
          run.append({point_at(start, segment), start / total});
          int inner = segment + 1;
          while (inner < int(points.size()) - 1 && length[inner] < end) {
            if (length[inner] > start) {
              run.append({points[inner], length[inner] / total});
            }
            inner++;
          }
          int end_segment = segment;
          run.append({point_at(end, end_segment), end / total});
          immBegin(GPU_PRIM_LINE_STRIP, int(run.size()));
          for (const auto &item : run) {
            vertex(item.first, item.second);
          }
          immEnd();
        }
      }
      immUnbindProgram();
    }
  }

  void draw_node(bNodeTree &ntree,
                 const bNode &node,
                 const rctf &vis,
                 const float ppu,
                 const canvas::DrawInfo &info,
                 const Scene *scene)
  {
    if (node.is_reroute()) {
      const bNodeSocket *socket = node.input_sockets().is_empty() ? nullptr :
                                                                    node.input_sockets()[0];
      const float2 center = socket ? socket->runtime->location :
                                     float2(node.location[0], node.location[1]);
      /* As a socket of what passes through it (Blender draws a reroute as its socket; the wire
       * color is nearly black on this ground and hid it), with a ring while it is selected. */
      if (node.flag & SELECT) {
        fill_circle(center,
                    NODE_SOCKSIZE * 1.7f,
                    theme_color((node.flag & NODE_ACTIVE) ? TH_ACTIVE : TH_SELECT));
      }
      fill_circle(center, NODE_SOCKSIZE * 1.25f, float4(0.0f, 0.0f, 0.0f, 0.6f));
      fill_circle(center,
                  NODE_SOCKSIZE * 0.95f,
                  socket ? socket_color(*socket) : theme_color(TH_WIRE));
      /* Its label above the dot: its own, or, while the Reroute Auto Labels overlay shows, the
       * label of the nearest labelled reroute upstream, dimmed unless this one is selected (as
       * Blender's `reroute_node_draw_label`). */
      std::string label = node.label;
      bool dimmed = false;
      if (label.empty() && reroute_auto_labels_) {
        label = reroute_auto_label(node);
        dimmed = !(node.flag & SELECT);
      }
      if (!label.empty()) {
        const int px = int(0.55f * NODE_DY * ppu);
        if (px >= 9) {
          int2 size;
          if (text_texture(label, px, false, size)) {
            draw_label(label,
                       px,
                       false,
                       center.x - 0.5f * float(size.x) / ppu,
                       center.y + 0.9f * NODE_DY,
                       float(size.x) / ppu + 1.0f,
                       theme_color(TH_TEXT, dimmed ? 0.5f : 1.0f),
                       ppu);
          }
        }
      }
      return;
    }
    const rctf &r = node.runtime->draw_bounds;
    rctf padded = r;
    BLI_rctf_pad(&padded, NODE_SOCKSIZE, NODE_SOCKSIZE);
    padded.ymax += float(node_extra_info(node).size()) * extra_info_row_height();
    {
      rctf preview_rect;
      float preview_height = 0.0f;
      node_preview_rect(node, preview_rect, preview_height);
      padded.ymax += preview_height;
    }
    if (!BLI_rctf_isect(&padded, &vis, nullptr)) {
      return;
    }
    if (StringRef(node.idname) == "NodeComment") {
      this->draw_comment(node, ppu, info);
      return;
    }
    this->draw_extra_info(node, ppu, info, scene);
    const float radius = 0.25f * NODE_DY;
    const bool collapsed = node.flag & NODE_COLLAPSED;
    const float header_h = collapsed ? BLI_rctf_size_y(&r) :
                                       std::min(float(NODE_DY), BLI_rctf_size_y(&r));
    const float alpha = node.is_muted() ? 0.5f : 1.0f;

    /* Shadow, body, header (corners on top only), outline. */
    rctf shadow = r;
    BLI_rctf_translate(&shadow, 0.0f, -0.1f * NODE_DY);
    fill_round_rect(shadow, radius, float4(0.0f, 0.0f, 0.0f, 0.25f * alpha));
    float4 body = theme_color(TH_NODE, alpha);
    if (node.flag & NODE_CUSTOM_COLOR) {
      body = float4(node.color[0], node.color[1], node.color[2], body.w);
    }
    fill_round_rect(r, radius, body);
    rctf header = r;
    header.ymin = r.ymax - header_h;
    fill_round_rect(header,
                    radius,
                    theme_color(node_header_color_id(node), alpha),
                    collapsed ? 0xF : (4 | 8));
    if (node.flag & SELECT) {
      outline_round_rect(r,
                         radius,
                         theme_color((node.flag & NODE_ACTIVE) ? TH_ACTIVE : TH_SELECT),
                         std::max(1.5f, 2.0f * U.pixelsize),
                         info);
    }

    /* The collapse arrow (down while the node is open, right while it is collapsed) and the
     * title after it, where Blender puts them. A tap on the arrow collapses and opens the node
     * (the gestures). Neither when they could not be read. */
    const int title_px = int(0.62f * header_h * ppu);
    if (title_px >= 9) {
      const float4 title_color = theme_color(TH_TEXT_HI, alpha);
      const float2 c(r.xmin + NODE_MARGIN_X / 3.0f + 0.4f * NODE_DY, r.ymax - header_h / 2);
      const float h = 0.2f * NODE_DY;
      if (collapsed) {
        fill_triangle(
            c + float2(-0.6f * h, h), c + float2(-0.6f * h, -h), c + float2(h, 0.0f), title_color);
      }
      else {
        fill_triangle(
            c + float2(-h, 0.6f * h), c + float2(h, 0.6f * h), c + float2(0.0f, -h), title_color);
      }
      /* The symbols at the header's right: what a tap there does (enter the group, make the
       * viewer the active one) and the node's warnings, in the color of their kind; the title
       * ends before them. */
      float title_right = r.xmax - 0.4f * NODE_DY;
      if (!collapsed) {
        float centers[2];
        bool is_warning[2];
        const int count = node_header_symbol_centers(node, centers, is_warning);
        for (int i = 0; i < count; i++) {
          const char *name = nullptr;
          float4 tint = title_color;
          if (is_warning[i]) {
            const NodeWarnings *warnings = node_warnings(node);
            const int kind = warnings ? warnings->kind : 2;
            name = kind == 0 ? "exclamationmark.octagon.fill" :
                               (kind == 1 ? "exclamationmark.triangle.fill" : "info.circle.fill");
            tint = kind == 0 ? float4(1.0f, 0.35f, 0.3f, alpha) :
                               (kind == 1 ? float4(1.0f, 0.8f, 0.2f, alpha) : title_color);
          }
          else if (const HeaderAction *action = node_header_action(node)) {
            name = action->symbol;
          }
          int2 size;
          gpu::Texture *symbol = name ? symbol_texture(name, title_px, size) : nullptr;
          if (symbol == nullptr) {
            continue;
          }
          const float w = float(size.x) / ppu, h = float(size.y) / ppu;
          const float2 center(centers[i], r.ymax - header_h / 2);
          GPUVertFormat *format = immVertexFormat();
          const uint pos = GPU_vertformat_attr_add(
              format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
          const uint uv = GPU_vertformat_attr_add(
              format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
          immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
          immUniformColor4fv(tint);
          immBindTexture("image", symbol);
          immBegin(GPU_PRIM_TRI_STRIP, 4);
          immAttr2f(uv, 0.0f, 1.0f);
          immVertex3f(pos, center.x - w / 2, center.y - h / 2, 0.0f);
          immAttr2f(uv, 1.0f, 1.0f);
          immVertex3f(pos, center.x + w / 2, center.y - h / 2, 0.0f);
          immAttr2f(uv, 0.0f, 0.0f);
          immVertex3f(pos, center.x - w / 2, center.y + h / 2, 0.0f);
          immAttr2f(uv, 1.0f, 0.0f);
          immVertex3f(pos, center.x + w / 2, center.y + h / 2, 0.0f);
          immEnd();
          immUnbindProgram();
          title_right = std::min(title_right, center.x - w / 2 - 0.2f * NODE_DY);
        }
      }
      draw_label(bke::node_label(ntree, node),
                 title_px,
                 true,
                 r.xmin + NODE_MARGIN_X,
                 r.ymax - header_h / 2,
                 std::max(0.0f, title_right - (r.xmin + NODE_MARGIN_X)),
                 title_color,
                 ppu);
    }

    /* Sockets, and their labels when rows are readable. */
    const int label_px = int(0.55f * NODE_DY * ppu);
    const float4 text = theme_color(TH_TEXT, alpha);
    if (!collapsed) {
      this->draw_panels(node, label_px, text, ppu);
    }
    /* A muted node passes its inputs through: Blender's red lines from each input to the output
     * it stands in for (`node_draw_mute_line`), over the dimmed body. */
    if (node.is_muted() && !collapsed) {
      for (const bNodeInternalLink &internal : node.internal_links()) {
        if (internal.in == nullptr || internal.out == nullptr || !internal.in->is_visible() ||
            !internal.out->is_visible())
        {
          continue;
        }
        bNodeLink link{};
        link.fromnode = const_cast<bNode *>(&node);
        link.tonode = const_cast<bNode *>(&node);
        link.fromsock = internal.in;
        link.tosock = internal.out;
        link.flag |= NODE_LINK_VALID;
        std::array<float2, NODE_LINK_RESOL + 1> points;
        space_node::node_link_bezier_points_evaluated(link, points);
        this->draw_polyline(points,
                            theme_color(TH_REDALERT, 0.9f),
                            std::clamp(0.12f * NODE_DY * ppu, 1.0f, 4.0f * U.pixelsize),
                            info);
      }
    }

    /* The button areas and the inputs' value rows first (their pictures where they are not
     * live): the sockets' names are then drawn only for the rows that have none of their own. */
    shown_inputs_.clear();
    if (!collapsed) {
      this->draw_bodies(ntree, node, ppu, info);
    }
    for (const bNodeSocket *socket : node.input_sockets()) {
      const bool row_shown = shown_inputs_.contains(socket->index());
      this->draw_socket(*socket, node, row_shown ? 0 : label_px, text, ppu, false, collapsed);
    }
    for (const bNodeSocket *socket : node.output_sockets()) {
      this->draw_socket(*socket, node, label_px, text, ppu, true, collapsed);
    }
  }

  /**
   * The node's panels (Principled BSDF's Subsurface, Specular, ...), as Blender's
   * `node_draw_panels_background` and `node_draw_panels`: a darker ground under an open panel's
   * content, and each header's arrow (right when closed, down when open), the mark of its toggle
   * input when it has one, and its name. A tap on a header opens and closes it (the gestures).
   */
  void draw_panels(const bNode &node, const int label_px, const float4 &text, const float ppu)
  {
    const nodes::NodeDeclaration *decl = node.declaration();
    if (decl == nullptr || decl->panels.is_empty() ||
        node.runtime->panels.size() != decl->panels.size() ||
        node.num_panel_states != decl->panels.size())
    {
      return;
    }
    const rctf &r = node.runtime->draw_bounds;
    float4 ground = theme_color(TH_PANEL_SUB_BACK);
    ground.w = std::min(1.0f, ground.w * 1.5f);
    for (const int i : decl->panels.index_range()) {
      const bke::bNodePanelRuntime &panel = node.runtime->panels[i];
      if (!panel.content_extent.has_value()) {
        continue;
      }
      rctf content = {r.xmin, r.xmax, panel.content_extent->min_y, panel.content_extent->max_y};
      if (panel.content_extent->fill_node_end) {
        /* The last panel's ground goes to the node's end, with the node's bottom corners. */
        content.ymin = r.ymin;
        fill_round_rect(content, 0.25f * NODE_DY, ground, 1 | 2);
      }
      else {
        fill_round_rect(content, 0.0f, ground);
      }
    }
    for (const int i : decl->panels.index_range()) {
      const bke::bNodePanelRuntime &panel = node.runtime->panels[i];
      if (!panel.header_center_y.has_value()) {
        continue;
      }
      const nodes::PanelDeclaration &panel_decl = *decl->panels[i];
      const bNodePanelState &state = node.panel_states_array[i];
      const float y = *panel.header_center_y;
      /* The arrow, where Blender puts its icon. */
      const float size = 0.8f * NODE_DY;
      float x = r.xmin + NODE_MARGIN_X / 3.0f;
      const float2 c(x + size / 2.0f, y);
      const float h = 0.2f * NODE_DY;
      if (state.is_collapsed()) {
        fill_triangle(c + float2(-0.6f * h, h), c + float2(-0.6f * h, -h), c + float2(h, 0.0f), text);
      }
      else {
        fill_triangle(c + float2(-h, 0.6f * h), c + float2(h, 0.6f * h), c + float2(0.0f, -h), text);
      }
      x += size + NODE_MARGIN_X / 4.0f;
      /* The panel's toggle (a boolean input in its header), while it is not linked: a mark that
       * is filled while it is on. It is set in the node inspector. */
      const bNodeSocket *toggle = panel.input_socket;
      if (toggle && !toggle->is_logically_linked() && toggle->type == SOCK_BOOLEAN &&
          toggle->default_value != nullptr)
      {
        const bool on = static_cast<const bNodeSocketValueBoolean *>(toggle->default_value)->value;
        rctf box;
        const float half = 0.3f * NODE_DY;
        BLI_rctf_init(&box, x, x + 2.0f * half, y - half, y + half);
        fill_round_rect(box, 0.25f * half * 2.0f, float4(text.x, text.y, text.z, 0.35f * text.w));
        if (on) {
          BLI_rctf_pad(&box, -0.3f * half, -0.3f * half);
          fill_round_rect(box, 0.2f * half * 2.0f, theme_color(TH_SELECT, text.w));
        }
        x += float(NODE_DY);
      }
      if (label_px >= 9) {
        const char *context = panel_decl.translation_context.has_value() ?
                                  panel_decl.translation_context->c_str() :
                                  nullptr;
        draw_label(CTX_IFACE_(context, panel_decl.name.ref().c_str()),
                   label_px,
                   false,
                   x,
                   y,
                   r.xmax - x - 0.5f * NODE_DY,
                   text,
                   ppu);
      }
    }
  }

  /**
   * A comment node (Blender's `node_draw_comment`): a rounded box in the frames' color (its own
   * color when it has one) with its text wrapped inside, padded as Blender pads it; an outline
   * while it is selected. The text is drawn as written (Blender reads it as Markdown: later). It
   * is edited in the node inspector.
   */
  void draw_comment(const bNode &node, const float ppu, const canvas::DrawInfo &info)
  {
    const rctf &r = node.runtime->draw_bounds;
    const float radius = 0.2f * NODE_DY;
    rctf shadow = r;
    BLI_rctf_translate(&shadow, 0.0f, -0.1f * NODE_DY);
    fill_round_rect(shadow, radius, float4(0.0f, 0.0f, 0.0f, 0.2f));
    float4 ground = theme_color(TH_NODE_FRAME);
    if (node.flag & NODE_CUSTOM_COLOR) {
      ground = float4(node.color[0], node.color[1], node.color[2], 1.0f);
    }
    ground.w = std::max(ground.w, 0.85f);
    fill_round_rect(r, radius, ground);
    if (node.flag & SELECT) {
      outline_round_rect(r,
                         radius,
                         theme_color((node.flag & NODE_ACTIVE) ? TH_ACTIVE : TH_SELECT),
                         std::max(1.5f, 2.0f * U.pixelsize),
                         info);
    }
    const NodeComment *storage = static_cast<const NodeComment *>(node.storage);
    if (storage == nullptr || storage->text == nullptr || storage->text[0] == '\0') {
      return;
    }
    const int px = int(0.55f * NODE_DY * ppu);
    if (px < 7) {
      return;
    }
    const float pad = 0.4f * NODE_DY;
    const float width = BLI_rctf_size_x(&r) - 2.0f * pad;
    int2 size;
    gpu::Texture *tex = text_block_texture(storage->text, px, int(width * ppu), size);
    if (tex == nullptr) {
      return;
    }
    /* Never past the box (the box's height is Blender's layout of the same text). */
    const float w = float(size.x) / ppu;
    const float h = std::min(float(size.y) / ppu, BLI_rctf_size_y(&r) - pad);
    const float v1 = std::min(1.0f, h * ppu / float(size.y));
    const float x0 = r.xmin + pad, y1 = r.ymax - pad;
    /* Light text on a dark ground and dark on a light one, as Blender picks it. */
    const float luminance = 0.3f * ground.x + 0.59f * ground.y + 0.11f * ground.z;
    const float4 color = luminance > 0.5f ? float4(0.05f, 0.05f, 0.05f, 1.0f) :
                                            theme_color(TH_TEXT_HI);
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
    const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
    immUniformColor4fv(color);
    immBindTexture("image", tex);
    immBegin(GPU_PRIM_TRI_STRIP, 4);
    /* The bitmap's first row is its top; a block cut short shows its top part. */
    immAttr2f(uv, 0.0f, v1);
    immVertex3f(pos, x0, y1 - h, 0.0f);
    immAttr2f(uv, 1.0f, v1);
    immVertex3f(pos, x0 + w, y1 - h, 0.0f);
    immAttr2f(uv, 0.0f, 0.0f);
    immVertex3f(pos, x0, y1, 0.0f);
    immAttr2f(uv, 1.0f, 0.0f);
    immVertex3f(pos, x0 + w, y1, 0.0f);
    immEnd();
    immUnbindProgram();
  }

  /**
   * A socket's mark, by the shape Blender gives it (`display_shape`: a circle for a single value,
   * a diamond for a field, a square for a list or a grid, a bar; each with a dot in the middle
   * for the "can be either" kinds), and a tall pill for an input that takes several links (one
   * link gap per link, as the links are spread).
   */
  void draw_socket_shape(const bNodeSocket &socket,
                         const bNode & /*node*/,
                         const float2 p,
                         const bool output,
                         const bool collapsed)
  {
    float4 dark(0.0f, 0.0f, 0.0f, 0.6f);
    float4 color = socket_color(socket);
    const float outer = NODE_SOCKSIZE * 1.1f, inner = NODE_SOCKSIZE * 0.8f;
    if (StringRef(socket.idname) == "NodeSocketVirtual") {
      /* The empty socket at the end of a zone's or a group's items (a link dropped on it adds
       * an item): faint, as Blender's. */
      dark.w = 0.25f;
      color = float4(color.x, color.y, color.z, 0.35f * color.w);
    }
    if (!output && socket.is_multi_input() && !collapsed) {
      const int links = std::max(1, int(socket.runtime->total_inputs));
      const float half = 0.5f * float(links - 1) * NODE_MULTI_INPUT_LINK_GAP;
      rctf pill;
      BLI_rctf_init(&pill, p.x - outer, p.x + outer, p.y - half - outer, p.y + half + outer);
      fill_round_rect(pill, outer, dark);
      BLI_rctf_pad(&pill, inner - outer, inner - outer);
      fill_round_rect(pill, inner, color);
      return;
    }
    auto diamond = [&](const float r, const float4 &c) {
      fill_triangle(p + float2(-r, 0.0f), p + float2(0.0f, r), p + float2(r, 0.0f), c);
      fill_triangle(p + float2(-r, 0.0f), p + float2(r, 0.0f), p + float2(0.0f, -r), c);
    };
    auto square = [&](const float r, const float4 &c) {
      rctf box;
      BLI_rctf_init_pt_radius(&box, p, r);
      fill_round_rect(box, 0.25f * r, c);
    };
    bool dot = false;
    switch (socket.display_shape) {
      case SOCK_DISPLAY_SHAPE_DIAMOND_DOT:
        dot = true;
        ATTR_FALLTHROUGH;
      case SOCK_DISPLAY_SHAPE_DIAMOND:
        diamond(outer * 1.25f, dark);
        diamond(inner * 1.25f, color);
        break;
      case SOCK_DISPLAY_SHAPE_SQUARE_DOT:
        dot = true;
        ATTR_FALLTHROUGH;
      case SOCK_DISPLAY_SHAPE_SQUARE:
      case SOCK_DISPLAY_SHAPE_VOLUME_GRID:
      case SOCK_DISPLAY_SHAPE_LIST:
        square(outer * 0.95f, dark);
        square(inner * 0.95f, color);
        break;
      case SOCK_DISPLAY_SHAPE_LINE: {
        rctf bar;
        BLI_rctf_init(&bar, p.x - outer, p.x + outer, p.y - 0.45f * outer, p.y + 0.45f * outer);
        fill_round_rect(bar, 0.45f * outer, dark);
        BLI_rctf_pad(&bar, inner - outer, 0.6f * (inner - outer));
        fill_round_rect(bar, 0.3f * outer, color);
        break;
      }
      case SOCK_DISPLAY_SHAPE_CIRCLE_DOT:
        dot = true;
        ATTR_FALLTHROUGH;
      case SOCK_DISPLAY_SHAPE_CIRCLE:
      default:
        fill_circle(p, outer, dark);
        fill_circle(p, inner, color);
        break;
    }
    if (dot) {
      fill_circle(p, inner * 0.35f, float4(0.0f, 0.0f, 0.0f, 0.8f));
    }
  }

  void draw_socket(const bNodeSocket &socket,
                   const bNode &node,
                   const int label_px,
                   const float4 &text,
                   const float ppu,
                   const bool output,
                   const bool collapsed)
  {
    /* (As Blender: not the sockets of a closed panel, which sit at its header for their links.) */
    if (!socket.is_icon_visible()) {
      return;
    }
    const float2 p = socket.runtime->location;
    this->draw_socket_shape(socket, node, p, output, collapsed);
    if (collapsed || (socket.flag & SOCK_PANEL_COLLAPSED) || label_px < 9) {
      return;
    }
    const rctf &r = node.runtime->draw_bounds;
    const float pad = 0.5f * NODE_DY;
    draw_label(space_node::node_socket_get_label(&socket),
               label_px,
               false,
               output ? r.xmax - pad : r.xmin + pad,
               p.y,
               BLI_rctf_size_x(&r) - 2 * pad,
               text,
               ppu,
               output);
  }
};

}  // namespace

std::unique_ptr<canvas::ContentDrawer> make_drawer()
{
  return std::make_unique<NodeDrawer>();
}

}  // namespace blender::ed::sharit::node

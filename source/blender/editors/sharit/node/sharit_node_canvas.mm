/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas (see `ED_sharit_node.hh`). P1 scaffold: the switch and the region
 * entry points. The canvas itself (on SHARiT's generic canvas host, Metal renderer,
 * pan/zoom/select) follows once that host's API is agreed.
 */

#include "ED_sharit_node.hh"

#include <cstdio>
#include <string>

#include "BKE_appdir.hh"
#include "BKE_context.hh"
#include "BKE_node_runtime.hh"
#include "BKE_node.hh"
#include "BKE_image.hh"
#include "BKE_main.hh"
#include "BKE_scene.hh"
#include "BKE_screen.hh"

#include "BLI_fileops.hh"
#include "BLI_time.hh"
#include "BLI_map.hh"
#include "BLI_set.hh"
#include "BLI_listbase.hh"
#include "BLI_path_utils.hh"

#include "MEM_guardedalloc.h"

#include "BLI_math_matrix_types.hh"
#include "BLI_rect.hh"

#include "DNA_image_types.h"
#include "DNA_scene_types.h"
#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view2d_types.h"

#include "BLT_translation.hh"

#include "ED_node.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_undo.hh"

#include "IMB_imbuf_types.hh"

#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../../space_node/node_intern.hh" /* The context path. */
#include "BLI_sharit_dev_switch.hh"
#include "../sharit_door.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn. */
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"


namespace blender::ed::sharit {

static std::unique_ptr<canvas::CanvasClient> make_client(ScrArea &area, ARegion &region);
static void log_native_state(ARegion &region, int kind);

/** Whether a node editor showing `snode` is drawn by the native canvas (see #node_region_native;
 * no side effects). */
static bool native_wanted(const SpaceNode &snode)
{
  return snode.edittree != nullptr && U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
}

bool node_region_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  const SpaceNode *snode = CTX_wm_space_node(C);
  if (snode == nullptr) {
    return false;
  }
  /* Touch only (the shared host takes any region it is given: the style is each editor's to
   * check, as the Image Editor does): on by default there (the rule for Touch:
   * order: Touch shows the native node editors without any development file, as it shows the
   * native Image and Movie Clip editors); Classic Desktop and SHARiT draw Blender's own. When it
   * goes off (the style leaves Touch), the region's canvas host is removed once (`native` false),
   * Blender draws the region again, and the log says so. */
  /* An editor with no tree is Blender's own (its empty canvas, New in its header). A tree that
   * goes (Undo of New, the modifier removed, unlinked) takes the canvas with it below: until 11-30
   * the early return here skipped that, and the tool strip and the path label naming the gone
   * tree stayed over Blender's empty editor. */
  const bool on = native_wanted(*snode);
  /* (F2: by the region's place, not its address.) */
  static Set<keys::Place> hosted;
  const keys::Place place = node::region_place(*region);
  if (on) {
    hosted.add(place);
  }
  else if (hosted.remove(place)) {
    canvas::region_draw(*C, *const_cast<ARegion *>(region), false, make_client);
    node::bodies_clear(*region);
    if (node::inspector_is_open(*region, nullptr)) {
      /* The canvas went (no tree, the style left Touch, the switch): its inspector with it. */
      node::inspector_close();
    }
    log_native_state(*const_cast<ARegion *>(region), 2);
  }
  return on;
}

/** Development (`sharit_nodes_log_`): a line per native draw with the region's block count and
 * Blender's memory in use, to show that the layout-only pass's blocks don't pile up (they are
 * never ended or drawn; the region's `blocklist_free_inactive` frees them within two redraws). */
static void dev_log_draw(const ARegion &region)
{
  if (!SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
    return;
  }
  static int draw_count = 0;
  char dir[FILE_MAX], path[FILE_MAX];
  if (!BKE_appdir_folder_documents(dir)) {
    return;
  }
  BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes.log");
  if (FILE *f = BLI_fopen(path, "a")) {
    fprintf(f,
            "draw %d blocks %d mem %zu\n",
            ++draw_count,
            BLI_listbase_count_at_most(&region.runtime->uiblocks, 1 << 24),
            size_t(MEM_get_memory_in_use()));
    fclose(f);
  }
}

/**
 * The View2D space adapter: the region's `v2d.cur` is the editor's 2D space, as Blender's own
 * `view2d_region_to_view`; pan and zoom write it as `VIEW2D_OT_pan` / `VIEW2D_OT_zoom` do (the
 * view's own locks kept), then validate it (the view's zoom limits and aspect) and tag the region.
 * The node editors' own (the viewport, 2026-11-23: the host has none; a second View2D editor
 * would move this one into the host rather than write another).
 */
class View2DAdapter : public canvas::SpaceAdapter {
 public:
  float3x3 region_to_view(const ARegion &region) const override
  {
    const View2D &v2d = region.v2d;
    const float mask_x = BLI_rcti_size_x(&v2d.mask);
    const float mask_y = BLI_rcti_size_y(&v2d.mask);
    if (mask_x <= 0.0f || mask_y <= 0.0f) {
      return float3x3::identity();
    }
    const float scale_x = BLI_rctf_size_x(&v2d.cur) / mask_x;
    const float scale_y = BLI_rctf_size_y(&v2d.cur) / mask_y;
    float3x3 m = float3x3::identity();
    m[0][0] = scale_x;
    m[1][1] = scale_y;
    m[2][0] = v2d.cur.xmin - v2d.mask.xmin * scale_x;
    m[2][1] = v2d.cur.ymin - v2d.mask.ymin * scale_y;
    return m;
  }

  void pan(bContext & /*C*/, ARegion &region, const float2 delta_px) override
  {
    View2D &v2d = region.v2d;
    const float3x3 r2v = this->region_to_view(region);
    /* Dragging right moves the content right: the view moves left. */
    const float dx = -delta_px.x * r2v[0][0];
    const float dy = -delta_px.y * r2v[1][1];
    if ((v2d.keepofs & V2D_LOCKOFS_X) == 0) {
      v2d.cur.xmin += dx;
      v2d.cur.xmax += dx;
    }
    if ((v2d.keepofs & V2D_LOCKOFS_Y) == 0) {
      v2d.cur.ymin += dy;
      v2d.cur.ymax += dy;
    }
    ui::view2d_curRect_validate(&v2d);
    ED_region_tag_redraw_no_rebuild(&region);
  }

  void zoom(bContext & /*C*/, ARegion &region, const float factor, const float2 about_px) override
  {
    if (!(factor > 0.0f)) {
      return;
    }
    View2D &v2d = region.v2d;
    /* The point under the fingers stays where it is. */
    const float3x3 r2v = this->region_to_view(region);
    const float about_x = r2v[0][0] * about_px.x + r2v[2][0];
    const float about_y = r2v[1][1] * about_px.y + r2v[2][1];
    if ((v2d.keepzoom & V2D_LOCKZOOM_X) == 0) {
      v2d.cur.xmin = about_x - (about_x - v2d.cur.xmin) / factor;
      v2d.cur.xmax = about_x + (v2d.cur.xmax - about_x) / factor;
    }
    if ((v2d.keepzoom & V2D_LOCKZOOM_Y) == 0) {
      v2d.cur.ymin = about_y - (about_y - v2d.cur.ymin) / factor;
      v2d.cur.ymax = about_y + (v2d.cur.ymax - about_y) / factor;
    }
    ui::view2d_curRect_validate(&v2d);
    ED_region_tag_redraw_no_rebuild(&region);
  }
};

/** The node canvas's client for the shared host: the View2D space adapter (pan and zoom write
 * `v2d.cur` through Blender), this editor's gestures and drawer. Owned by the host. */
/** The node canvas' client: VoiceOver lists the nodes and frames in sight (the host's v1.5). */
class NodeCanvasClient : public canvas::CanvasClient {
 public:
  void accessibility_list(const bContext &C,
                          const ARegion &region,
                          std::vector<canvas::AccessibilityItem> &r_items) override
  {
    const SpaceNode *snode = CTX_wm_space_node(&C);
    if (snode == nullptr || snode->edittree == nullptr) {
      return;
    }
    bNodeTree &ntree = *snode->edittree;
    ntree.ensure_topology_cache();
    const View2D &v2d = region.v2d;
    for (const bNode *node : ntree.all_nodes()) {
      const rctf &b = node->runtime->draw_bounds;
      if (!BLI_rctf_isect(&b, &v2d.cur, nullptr)) {
        continue;
      }
      canvas::AccessibilityItem item;
      const std::string label = bke::node_label(ntree, *node);
      if (node->is_frame()) {
        item.label = label.empty() ? "Frame" : "Frame " + label;
      }
      else if (node->is_reroute()) {
        item.label = label.empty() ? "Reroute" : "Reroute " + label;
      }
      else {
        item.label = "Node " + label;
      }
      std::string value;
      auto add = [&](const char *part) {
        value += value.empty() ? part : std::string(", ") + part;
      };
      if (node->flag & NODE_ACTIVE) {
        add("active");
      }
      else if (node->flag & SELECT) {
        add("selected");
      }
      if (node->flag & NODE_COLLAPSED) {
        add("collapsed");
      }
      if (node->is_muted()) {
        add("muted");
      }
      if (const node::NodeWarnings *warnings = node::node_warnings(*node)) {
        add(warnings->kind == 0 ? "has an error" : (warnings->kind == 1 ? "has a warning" : "has a note"));
      }
      item.value = value;
      item.selected = (node->flag & SELECT) != 0;
      item.hint = node->is_frame() ? "" : ((node->flag & NODE_ACTIVE) ? "Double-tap on its rows to open its inspector" : "Double-tap to select");
      /* Its header for a node (a tap there selects; the header's middle is no symbol), the whole for
       * a frame. */
      rctf view = b;
      if (!node->is_frame() && !node->is_reroute() && !(node->flag & NODE_COLLAPSED)) {
        view.ymin = std::max(view.ymin, view.ymax - float(NODE_DY));
      }
      float x0, y0, x1, y1;
      ui::view2d_view_to_region_fl(&v2d, view.xmin, view.ymin, &x0, &y0);
      ui::view2d_view_to_region_fl(&v2d, view.xmax, view.ymax, &x1, &y1);
      item.region_px = {std::min(x0, x1), std::max(x0, x1), std::min(y0, y1), std::max(y0, y1)};
      r_items.push_back(std::move(item));
      /* Its sockets in sight, after it (a finger takes them: a drag from one draws a link):
       * "Geometry, output of Group Input", "linked". Not a collapsed node's (they sit on its
       * rim, too close to tell apart), nor a reroute's own (the reroute is the thing to take). */
      if (node->is_frame() || node->is_reroute() || (node->flag & NODE_COLLAPSED)) {
        continue;
      }
      auto add_sockets = [&](const Span<const bNodeSocket *> sockets, const char *kind) {
        for (const bNodeSocket *socket : sockets) {
          if (!socket->is_icon_visible()) {
            continue;
          }
          const float2 at = socket->runtime->location;
          if (!BLI_rctf_isect_pt(&v2d.cur, at.x, at.y)) {
            continue;
          }
          canvas::AccessibilityItem socket_item;
          const std::string name = socket->label[0] ? socket->label : socket->name;
          socket_item.label = (name.empty() ? std::string("Socket") : name) + ", " + kind + " of " +
                              label;
          socket_item.value = socket->is_directly_linked() ? "linked" : "";
          socket_item.hint = "Drag to another socket to link";
          float sx, sy;
          ui::view2d_view_to_region_fl(&v2d, at.x, at.y, &sx, &sy);
          socket_item.region_px = {sx, sx, sy, sy};
          r_items.push_back(std::move(socket_item));
        }
      };
      add_sockets(node->input_sockets(), "input");
      add_sockets(node->output_sockets(), "output");
    }
  }
};

static std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion &region)
{
  auto client = std::make_unique<NodeCanvasClient>();
  client->accessibility_name = "Node Editor";
  client->adapter = std::make_unique<View2DAdapter>();
  client->gestures = node::make_gestures(region);
  client->drawer = node::make_drawer();
  return client;
}

/** A line in `Documents/run/sharit_nodes.log` whenever a region changes between the native
 * canvas and Blender's drawing, so a fallback is never silent: "native", "aside for a popup" (the
 * host steps aside while one of Blender's popups is open over the canvas, and Blender draws the
 * region under it), or "fallback" (the host refused the region). Only on a change: nothing is
 * written per frame. */
static void log_native_state(ARegion &region, const int kind)
{
  /* `kind`: 0 native, 1 aside for a popup, 2 fallback (the host refused the region, or the node
   * canvas is off for it: not Touch, or the switch). */
  static Map<keys::Place, int> states;
  const keys::Place place = node::region_place(region);
  int &state = states.lookup_or_add(place, -1);
  if (state == kind) {
    return;
  }
  state = kind;
  const std::string where = place.describe();
  char dir[FILE_MAX], path[FILE_MAX];
  if (!BKE_appdir_folder_documents(dir)) {
    return;
  }
  BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes.log");
  if (FILE *f = BLI_fopen(path, "a")) {
    fprintf(f,
            kind == 0 ? "native region (%s)\n" :
            kind == 1 ? "aside region (%s): a Blender popup is open over the canvas, Blender draws\n" :
                        "fallback region (%s): no native canvas here (not Touch, switched off, or "
                        "the host refused it), Blender draws\n",
            where.c_str());
    fclose(f);
  }
  if (kind == 2) {
    fprintf(stderr, "SHARiT nodes: no native canvas for region (%s); Blender draws it\n", where.c_str());
  }
}

/** Blender's layout pass has just run in the hook (`node_layout_only`): the native layout runs over
 * it and leaves its values for Blender's tools and the canvas, and the live rows show on the nodes
 * (both come with the canvas since P5; `sharit_nodes_layout_native_off_` and
 * `sharit_nodes_bodies_off_` turn them off for comparison). `sharit_nodes_layoutcheck_` compares
 * the native layout with Blender's and puts Blender's values back. */
namespace node {

static uint32_t g_last_bodies_tree = 0;
static Vector<BodyRect> g_last_bodies;

Span<BodyRect> layout_last_bodies(const bNodeTree &ntree)
{
  return ntree.id.session_uid == g_last_bodies_tree ? Span<BodyRect>(g_last_bodies) :
                                                      Span<BodyRect>();
}

void layout_last_bodies_set(const bNodeTree *ntree, const Span<BodyRect> bodies)
{
  g_last_bodies_tree = ntree ? ntree->id.session_uid : 0;
  g_last_bodies = Vector<BodyRect>(bodies);
}

}  // namespace node

static void p3_layout(const bContext *C, ARegion *region)
{
  SpaceNode *snode = CTX_wm_space_node(C);
  if (snode == nullptr || snode->edittree == nullptr) {
    return;
  }
  /* The lines over the nodes (timings, named attributes) that Blender's layout pass has just
   * collected: the native layout pads the frames by them and the drawer shows them. */
  node::node_extra_info_update(*snode, *snode->edittree);
  const bool check = SHARIT_DEV_SWITCH("sharit_nodes_layoutcheck_");
  const bool native = node::node_part_on("layout_native");
  if (!native) {
    node::layout_last_bodies_set(nullptr, {});
  }
  if (!check && !native) {
    return;
  }
  node::body_heights_begin(*region);
  if (check) {
    node::layout_check(*C, *region);
  }
  if (native) {
    bNodeTree &ntree = *snode->edittree;
    ntree.ensure_topology_cache();
    node::LayoutReport report;
    /* The inputs' value rows come with the bodies (`sharit_nodes_input_rows_` while they are
     * built): their rows' heights in the layout, their rows on the canvas. */
    node::input_rows_enable(node::node_part_on("bodies") && node::node_part_on("input_rows"));
    node::layout_tree(*snode, ntree, &report);
    node::input_rows_enable(false);
    if (node::node_part_on("bodies")) {
      /* For the drawer: the bodies' pictures where their rows are not live. */
      node::layout_last_bodies_set(&ntree, report.bodies);
      /* Pixels per unit and per point at the last draw: points per unit. */
      const float2 scale = node::last_draw_scale();
      node::bodies_sync(*region, ntree, report.bodies, scale.y > 0.0f ? scale.x / scale.y : 0.0f);
    }
    else {
      node::layout_last_bodies_set(nullptr, {});
      node::bodies_clear(*region);
    }
  }
  else {
    node::bodies_clear(*region);
  }
  node::body_heights_end();
}

/**
 * What Blender writes into the canvas' top left corner, said to the canvas host as its status
 * line instead (a native capsule at the canvas' top, placed clear of the other native views): text
 * a person reads is interface.
 * - The context path (Blender's `draw_tree_path`, the Context Path overlay, on by default): where
 *   the tree comes from, "Scene > Scene Effect > Compositor Nodes", from Blender's own
 *   `context_path_for_space_node`. Not tappable as Desktop's is: the native header's parent button
 *   leaves a group.
 * - The compositor's text info (`ED_region_overlay_info_text_draw`, the Text Info overlay with
 *   Backdrop on): the render's size and the Viewer image's.
 */
static void status_line_set(const bContext &C, ARegion &region)
{
  const SpaceNode *snode = CTX_wm_space_node(&C);
  const Scene *scene = CTX_data_scene(&C);
  Main *bmain = CTX_data_main(&C);
  if (snode == nullptr || snode->edittree == nullptr ||
      !(snode->overlay.flag & SN_OVERLAY_SHOW_OVERLAYS))
  {
    canvas::status_text_set(region, nullptr);
    return;
  }
  std::string text;
  if (snode->overlay.flag & SN_OVERLAY_SHOW_PATH) {
    for (const ui::ContextPathItem &item : ed::space_node::context_path_for_space_node(C)) {
      if (item.name.empty()) {
        continue;
      }
      if (!text.empty()) {
        text += " \u203A ";
      }
      text += item.name;
    }
  }
  if (scene != nullptr && bmain != nullptr && ED_node_is_compositor(snode) &&
      (snode->overlay.flag & SN_OVERLAY_SHOW_TEXT_INFO) && (snode->flag & SNODE_BACKDRAW))
  {
    int render_x = 0, render_y = 0, viewer_x = 0, viewer_y = 0;
    BKE_render_resolution(&scene->r, true, &render_x, &render_y);
    Image *image = BKE_image_ensure_viewer(bmain, IMA_TYPE_COMPOSITE, "Viewer Node");
    void *lock = nullptr;
    ImBuf *ibuf = BKE_image_acquire_ibuf(image, nullptr, &lock);
    if (ibuf != nullptr) {
      viewer_x = ibuf->x;
      viewer_y = ibuf->y;
    }
    BKE_image_release_ibuf(image, ibuf, lock);
    char sizes[200];
    snprintf(sizes,
             sizeof(sizes),
             "%s %d x %d    %s %d x %d",
             IFACE_("Render Size"),
             render_x,
             render_y,
             IFACE_("Image Size"),
             viewer_x,
             viewer_y);
    if (!text.empty()) {
      text += "    ";
    }
    text += sizes;
  }
  canvas::status_text_set(region, text.empty() ? nullptr : text.c_str());
}

/** Development (`sharit_nodes_timing_`): when a native draw started and how long it took. */
static void dev_timing_line(const double start, const double end)
{
  char dir[FILE_MAX], path[FILE_MAX];
  if (!BKE_appdir_folder_documents(dir)) {
    return;
  }
  BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes_timing.txt");
  if (FILE *f = BLI_fopen(path, "a")) {
    fprintf(f, "frame %.6f %.3f\n", start, (end - start) * 1000.0);
    fclose(f);
  }
}

/** The share of the region's height at its top that the canvas's own views take (the tool
 * control, the path label beside it): a framing leaves it free; a node under it is not "in
 * sight". At most two fifths. */
static float top_room_fraction(const ARegion &region)
{
  if (region.winy <= 0) {
    return 0.0f;
  }
  const float px = node::tools_top_room_pt(region) * canvas::px_per_pt(region);
  return std::clamp(px / float(region.winy), 0.0f, 0.4f);
}

/**
 * Frame All with the canvas's own views in mind: Blender's View All (`space_node_view_flag`:
 * every node, the view's shape kept, a quarter's margin on the long side, a tenth of padding),
 * then the view grown at the top by the height the tool control and the path label take, the
 * nodes' bottom where it was, the shape kept. So no node starts under those views (seen 11-29:
 * Shading opened with the control over Principled BSDF's title and the label over Material
 * Output's corner).
 */
static bool view_all_clear(bContext &C, SpaceNode &snode, ARegion &region, const int smooth)
{
  if (snode.edittree == nullptr) {
    return false;
  }
  rctf cur;
  BLI_rctf_init_minmax(&cur);
  int tot = 0;
  for (const bNode *node : snode.edittree->all_nodes()) {
    BLI_rctf_union(&cur, &node->runtime->draw_bounds);
    tot++;
  }
  if (tot == 0) {
    return false;
  }
  const float old_aspect = BLI_rctf_size_x(&region.v2d.cur) / BLI_rctf_size_y(&region.v2d.cur);
  const float width = BLI_rctf_size_x(&cur);
  const float height = BLI_rctf_size_y(&cur);
  if (old_aspect < width / height) {
    const float height_new = width / old_aspect;
    cur.ymin -= height_new / 4.0f;
    cur.ymax += height_new / 4.0f;
  }
  else {
    const float width_new = height * old_aspect;
    cur.xmin -= width_new / 4.0f;
    cur.xmax += width_new / 4.0f;
  }
  BLI_rctf_scale(&cur, 1.1f);
  /* The top room: both sides grown by the same factor (the shape kept), the bottom where it is. */
  const float room = top_room_fraction(region);
  if (room > 0.0f) {
    const float grow = 1.0f / (1.0f - room);
    const float cx = BLI_rctf_cent_x(&cur);
    const float half_w = BLI_rctf_size_x(&cur) * grow * 0.5f;
    cur.xmin = cx - half_w;
    cur.xmax = cx + half_w;
    cur.ymax = cur.ymin + BLI_rctf_size_y(&cur) * grow;
  }
  snode.xof = 0;
  snode.yof = 0;
  ui::view2d_smooth_view(&C, &region, &cur, smooth);
  return true;
}

static wmOperatorStatus view_all_clear_exec(bContext *C, wmOperator *op)
{
  ARegion *region = CTX_wm_region(C);
  SpaceNode *snode = CTX_wm_space_node(C);
  if (region == nullptr || snode == nullptr) {
    return OPERATOR_CANCELLED;
  }
  return view_all_clear(*C, *snode, *region, WM_operator_smooth_viewtx_get(op)) ?
             OPERATOR_FINISHED :
             OPERATOR_CANCELLED;
}

static bool view_all_clear_poll(bContext *C)
{
  const ARegion *region = CTX_wm_region(C);
  return ED_operator_node_active(C) && region != nullptr && region->regiontype == RGN_TYPE_WINDOW;
}

static void SHARIT_OT_node_view_all(wmOperatorType *ot)
{
  ot->name = "Frame All";
  ot->idname = "SHARIT_OT_node_view_all";
  ot->description = "Resize the view so you can see all nodes, clear of the canvas's own controls";
  ot->exec = view_all_clear_exec;
  ot->poll = view_all_clear_poll;
  ot->flag = 0;
}

void node_view_all_register()
{
  WM_operatortype_append(SHARIT_OT_node_view_all);
}

/**
 * A tree that comes up out of sight is framed, once, with the Frame All above. Blender keeps each
 * node editor's view rectangle in the file, and nodes grow with the interface scale: the factory
 * file's views were saved for a desktop's scale, so at SHARiT's (three times a desktop's pixels)
 * a new Geometry Nodes tree came up with Group Input and Group Output both cut off at the
 * canvas's edges (seen 11-28), and a group entered could show nothing at all.
 * - A tree the region shows for the first time: framed when none of its nodes is whole in sight
 *   (in the view under the canvas's own views along its top).
 * - A tree the region has shown before (another object's tree and back, a group left and
 *   entered again: Blender brings back its view, #keep_tree_view): framed only when none of its
 *   nodes is in the view at all. A tree the user zoomed in on comes back as left.
 * Checked when the region starts showing a tree; a tree in sight is left exactly as it is.
 */
static void frame_tree_out_of_sight(const bContext *C, ARegion *region)
{
  const SpaceNode *snode = CTX_wm_space_node(C);
  if (snode == nullptr || snode->edittree == nullptr || region->winx < 64 || region->winy < 64) {
    return;
  }
  /* Per region (its place), the tree it showed last and the trees it has shown, by their keys
   * (F2: a material's own tree by the material and its path). */
  static Map<keys::Place, keys::Data> shown;
  static Map<keys::Place, Set<keys::Data>> seen;
  const keys::Place place = node::region_place(*region);
  if (!place.is_set()) {
    return;
  }
  keys::Data &last = shown.lookup_or_add_default(place);
  const keys::Data tree = node::tree_key(*snode->edittree);
  if (last == tree) {
    return;
  }
  last = tree;
  const bool before = !seen.lookup_or_add_default(place).add(tree);
  rctf sight = region->v2d.cur;
  sight.ymax -= BLI_rctf_size_y(&region->v2d.cur) * top_room_fraction(*region);
  bool any = false;
  for (const bNode *node : snode->edittree->all_nodes()) {
    if (node->is_frame()) {
      continue;
    }
    any = true;
    const rctf &bounds = node->runtime->draw_bounds;
    if (before ? BLI_rctf_isect(&region->v2d.cur, &bounds, nullptr) :
                 BLI_rctf_inside_rctf(&sight, &bounds))
    {
      return;
    }
  }
  if (!any) {
    return;
  }
  /* Through the door, in the region found again by its place (outside Blender's draw). */
  door::run(door::Where::at(place), [](bContext *C2) {
    const ScrArea *area = CTX_wm_area(C2);
    if (area == nullptr || area->spacetype != SPACE_NODE) {
      return;
    }
    if (wmOperatorType *ot = WM_operatortype_find("SHARIT_OT_node_view_all", false)) {
      door::operator_call(C2, ot, false);
    }
  });
}

/**
 * The tree's view kept as Blender keeps it while it draws (`node_draw_space`: the view's centre and
 * width in the tree's path and in the tree, so the tree comes back as it was left when another
 * object's tree was shown, or a group entered and left). The native canvas draws instead of
 * Blender, so it keeps them: without this, a tree came back at the view the file had for it.
 */
static void keep_tree_view(const bContext *C, const ARegion *region)
{
  SpaceNode *snode = CTX_wm_space_node(C);
  bNodeTreePath *path = snode ? snode->treepath.last() : nullptr;
  if (path == nullptr) {
    return;
  }
  float2 center;
  ui::view2d_center_get(&region->v2d, &center.x, &center.y);
  const float size_x = BLI_rctf_size_x(&region->v2d.cur);
  path->view_center[0] = center.x;
  path->view_center[1] = center.y;
  path->view_width = size_x;
  if (snode->edittree) {
    snode->edittree->view_center[0] = center.x;
    snode->edittree->view_center[1] = center.y;
    snode->edittree->view_width = size_x;
  }
}

/** Per region (its place): the node just added from the Add sheet (by name, its tree's key and its
 * identifier), until a draw has given it its bounds. */
static Map<keys::Place, node::NodeKey> &sight_pending()
{
  static Map<keys::Place, node::NodeKey> map;
  return map;
}

/**
 * A node added from the Add sheet brought into sight: the view panned (smoothly, the zoom kept)
 * so the node lies in the canvas under its own views along the top, whole when it fits, else
 * its header at the top. Blender adds a node with its top left corner at the cursor, and the
 * sheet's tap puts the cursor at the view's middle: a tall node ran off the canvas's bottom, its
 * fields out of reach (seen 11-30, Set Position in the Geometry Nodes drawer). The view moves,
 * not the node: no data changes, and Undo is as Blender's. A node's size is known only once it is
 * drawn: done at the next draw that has it.
 */
static void bring_added_into_sight(const bContext *C, ARegion *region)
{
  if (sight_pending().is_empty()) {
    return;
  }
  const keys::Place place = node::region_place(*region);
  const node::NodeKey *pending = sight_pending().lookup_ptr(place);
  if (pending == nullptr) {
    return;
  }
  const SpaceNode *snode = CTX_wm_space_node(C);
  bNodeTree *ntree = snode ? snode->edittree : nullptr;
  const bNode *node = ntree ? pending->in(*ntree) : nullptr;
  if (node == nullptr) {
    sight_pending().remove(place);
    return;
  }
  const rctf bounds = node->runtime->draw_bounds;
  if (!(BLI_rctf_size_x(&bounds) > 0.0f && BLI_rctf_size_y(&bounds) > 0.0f)) {
    return; /* Not drawn yet. */
  }
  sight_pending().remove(place);
  const rctf &cur = region->v2d.cur;
  rctf sight = cur;
  sight.ymax -= BLI_rctf_size_y(&cur) * top_room_fraction(*region);
  const float margin = 0.04f * BLI_rctf_size_y(&sight);
  float dx = 0.0f, dy = 0.0f;
  if (BLI_rctf_size_x(&bounds) > BLI_rctf_size_x(&sight) - 2.0f * margin ||
      bounds.xmin < sight.xmin + margin)
  {
    dx = bounds.xmin - (sight.xmin + margin);
  }
  else if (bounds.xmax > sight.xmax - margin) {
    dx = bounds.xmax - (sight.xmax - margin);
  }
  if (BLI_rctf_size_y(&bounds) > BLI_rctf_size_y(&sight) - 2.0f * margin ||
      bounds.ymax > sight.ymax - margin)
  {
    dy = bounds.ymax - (sight.ymax - margin);
  }
  else if (bounds.ymin < sight.ymin + margin) {
    dy = bounds.ymin - (sight.ymin + margin);
  }
  if (dx == 0.0f && dy == 0.0f) {
    return;
  }
  rctf target = cur;
  BLI_rctf_translate(&target, dx, dy);
  /* Through the door, in the region found again by its place (outside Blender's draw). */
  door::run(door::Where::at(place), [target](bContext *C2) {
    const ScrArea *area = CTX_wm_area(C2);
    ARegion *region_now = CTX_wm_region(C2);
    if (area == nullptr || area->spacetype != SPACE_NODE || region_now == nullptr) {
      return;
    }
    ui::view2d_smooth_view(C2, region_now, &target, U.smooth_viewtx);
  });
}

void node_bring_into_sight(ARegion &region, const bNodeTree &ntree, const bNode &node)
{
  const keys::Place place = node::region_place(region);
  if (place.is_set()) {
    sight_pending().add_overwrite(place, node::NodeKey::of(ntree, node));
  }
  ED_region_tag_redraw(&region);
}

bool node_place_added(bContext &C, bNode &node)
{
  ScrArea *area = CTX_wm_area(&C);
  SpaceNode *snode = CTX_wm_space_node(&C);
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
  if (region == nullptr || snode == nullptr || !native_wanted(*snode)) {
    return false;
  }
  /* Blender's hold pushed the undo step ("Move and Attach", the macro's): without it, one of
   * its own, so Undo takes the node and its links off together. */
  ED_undo_push(&C, IFACE_("Add Node"));
  node_bring_into_sight(*region, *snode->edittree, node);
  return true;
}

bool node_region_draw(const bContext *C, ARegion *region)
{
  const bool timing = SHARIT_DEV_SWITCH("sharit_nodes_timing_");
  const double start = timing ? BLI_time_now_seconds() : 0.0;
  dev_log_draw(*region);
  p3_layout(C, region);
  frame_tree_out_of_sight(C, region);
  bring_added_into_sight(C, region);
  keep_tree_view(C, region);
  /* The shared canvas host: one per region, with the View2D space adapter (pan
   * and zoom write `v2d.cur` through Blender), this editor's gestures and drawer. It defers its
   * UIKit work and draws on the region's redraw requests. */
  const bool native = canvas::region_draw(*C, *region, true, make_client);
  if (native) {
    node::tools_ensure(*region);
    if (SHARIT_DEV_SWITCH("sharit_nodes_selfcheck_")) {
      node::self_check(*const_cast<bContext *>(C), *region);
    }
  }
  if (native) {
    node::inspector_sync(*region);
    status_line_set(*C, *region);
    if (const SpaceNode *snode = CTX_wm_space_node(C)) {
      node::backdrop_controls_sync(*region, node::node_backdrop_shows(*snode));
    }
  }
  log_native_state(*region, native ? 0 : (canvas::dev_canvas_state(*region) == "aside" ? 1 : 2));
  if (timing && native) {
    dev_timing_line(start, BLI_time_now_seconds());
  }
  return native;
}

}  // namespace blender::ed::sharit

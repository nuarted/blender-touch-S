/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: gestures (P1). The canvas host recognizes them and owns pan and
 * zoom (two fingers; one finger on empty canvas); this file claims what touches nodes:
 * - tap: select the node under it (Shift, from the puck or a keyboard, extends or toggles, as
 *   Blender's click select does); tap on empty canvas deselects all;
 * - Pencil drag on empty canvas: Blender's own Box Select (`node.select_box`, the input table);
 * - long press: Blender's node context menu (native through SHARiT's popups);
 * - two-finger double tap: View All.
 * Every change goes through Blender's node API with its notifier and one undo step, so it is what
 * Blender's own select operators do.
 *
 * P2 (editing): in Select mode a touch that starts on a node or a socket goes to Blender's own
 * operators through the host (`forward_to_blender`): click select, drag to move (with snapping,
 * frame attach, insert on a link and auto-offset), drag from a socket to link (swap, multi-input
 * order, drop in empty space for the link-drag search), all exactly as on Desktop, nothing
 * re-implemented; the canvas draws their live state (dragged links, the insert highlight). In a
 * stroke mode a drag anywhere is a stroke, and on release Blender's gesture operator runs with the
 * stroke as its `path` (region pixels): Cut Links, Mute Links, Add Reroute. On Desktop these are
 * right-drag gestures, which have no touch equivalent; here they are tools, as Blender's toolbar
 * keeps its tools.
 */

#include <optional>

#include "BKE_context.hh"
#include "BKE_screen.hh" /* C4. */
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_main_invariants.hh"
#include "BKE_node.hh"
#include "BKE_node_legacy_types.hh"
#include "BKE_node_runtime.hh"
#include "BKE_wm_runtime.hh"

#include "BLT_translation.hh"

#include <algorithm>
#include <array>
#include <cstdio>

#include "BKE_appdir.hh"

#include "BLI_fileops.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_math_vector.hh"
#include "BLI_path_utils.hh"
#include "BLI_set.hh"
#include "BLI_string.hh"

#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_node_c.hh"
#include "ED_screen.hh"
#include "ED_undo.hh"

#include "NOD_node_declaration.hh"

#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"

#include "RNA_access.hh"

#include "UI_view2d.hh"

#include "../sharit_door.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh"
#include "../../space_node/node_intern.hh" /* NODE_SOCKSIZE */
#include "sharit_node_intern.hh"


namespace blender::ed::sharit::node {

Vector<float> &tool_stroke_pressure()
{
  static Vector<float> pressure;
  return pressure;
}

std::optional<rctf> &box_select_rect()
{
  static std::optional<rctf> rect;
  return rect;
}

ToolMode &tool_mode()
{
  static ToolMode mode = ToolMode::Select;
  return mode;
}

Vector<float2> &tool_stroke()
{
  static Vector<float2> stroke;
  return stroke;
}

float2 &last_draw_scale()
{
  static float2 scale(1.0f, 1.0f);
  return scale;
}

/** A visible socket within `radius` (editor 2D space) of `view`, nearest first; of the kinds in
 * `in_out` (inputs, outputs or both). */
static const bNodeSocket *socket_at(const bNodeTree &ntree,
                                    const float2 view,
                                    const float radius,
                                    const int in_out = SOCK_IN | SOCK_OUT)
{
  const bNodeSocket *best = nullptr;
  float best_d = radius;
  for (const bNode *node : ntree.all_nodes()) {
    if (node->is_frame()) {
      continue;
    }
    for (const bNodeSocket *socket : node->input_sockets()) {
      if ((in_out & SOCK_IN) && socket->is_visible()) {
        const float d = math::distance(socket->runtime->location, view);
        if (d <= best_d) {
          best_d = d;
          best = socket;
        }
      }
    }
    for (const bNodeSocket *socket : node->output_sockets()) {
      if ((in_out & SOCK_OUT) && socket->is_visible()) {
        const float d = math::distance(socket->runtime->location, view);
        if (d <= best_d) {
          best_d = d;
          best = socket;
        }
      }
    }
  }
  return best;
}

bNode *node_at(bNodeTree &ntree, const float2 view)
{
  bNode *best = nullptr;
  bool best_is_frame = true;
  for (bNode *node : ntree.all_nodes()) {
    rctf r = node->runtime->draw_bounds;
    if (!node->is_frame()) {
      BLI_rctf_pad(&r, NODE_SOCKSIZE, 0.0f);
    }
    if (!BLI_rctf_isect_pt_v(&r, view)) {
      continue;
    }
    /* Nodes over frames; among the same kind, the one drawn last (highest `ui_order`). */
    const bool is_frame = node->is_frame();
    if (best == nullptr || (best_is_frame && !is_frame) ||
        (best_is_frame == is_frame && node->ui_order > best->ui_order))
    {
      best = node;
      best_is_frame = is_frame;
    }
  }
  return best;
}

/** The panel of `node` whose header is at `view` (within half a row, at least 22 pt: the nearest
 * header wins); -1 for none. */
static int node_panel_header_at(const bNode &node, const float2 view)
{
  const nodes::NodeDeclaration *decl = node.declaration();
  if (decl == nullptr || decl->panels.is_empty() || (node.flag & NODE_COLLAPSED) ||
      node.runtime->panels.size() != decl->panels.size() ||
      node.num_panel_states != decl->panels.size())
  {
    return -1;
  }
  const rctf &r = node.runtime->draw_bounds;
  if (view.x < r.xmin || view.x > r.xmax) {
    return -1;
  }
  const float2 scale = last_draw_scale();
  const float touch = scale.x > 0.0f ? 22.0f * scale.y / scale.x : 0.0f;
  float best_distance = std::max(float(NODE_DYS), touch);
  int best = -1;
  for (const int i : decl->panels.index_range()) {
    const bke::bNodePanelRuntime &panel = node.runtime->panels[i];
    if (!panel.header_center_y.has_value()) {
      continue;
    }
    const float distance = std::abs(view.y - *panel.header_center_y);
    if (distance <= best_distance) {
      best_distance = distance;
      best = i;
    }
  }
  return best;
}

const HeaderAction *node_header_action(const bNode &node)
{
  static const HeaderAction enter_group = {"arrow.down.forward.square", "NODE_OT_group_edit"};
  static const HeaderAction activate_viewer = {"eye", "NODE_OT_activate_viewer"};
  if (node.is_group() && node.id != nullptr) {
    return &enter_group;
  }
  if (node.type_legacy == GEO_NODE_VIEWER) {
    return &activate_viewer;
  }
  return nullptr;
}

int node_header_symbol_centers(const bNode &node, float r_centers[2], bool r_is_warning[2])
{
  const rctf &bounds = node.runtime->draw_bounds;
  float x = bounds.xmax - 0.35f * NODE_DY - 0.5f * NODE_DY;
  int count = 0;
  if (node_header_action(node)) {
    r_centers[count] = x;
    r_is_warning[count] = false;
    count++;
    x -= float(NODE_DY);
  }
  if (node_warnings(node)) {
    r_centers[count] = x;
    r_is_warning[count] = true;
    count++;
  }
  return count;
}

bool node_rows_at(const bNode &node, const float2 view)
{
  if (node.is_frame() || node.is_reroute() || (node.flag & NODE_COLLAPSED)) {
    return false;
  }
  rctf r = node.runtime->draw_bounds;
  /* Below the header (one row). */
  r.ymax -= NODE_DY;
  return BLI_rctf_isect_pt_v(&r, view);
}

/** Edges of a node a drag resizes it by (Blender's `NodeResizeDirection`). */
enum { RESIZE_LEFT = 1, RESIZE_RIGHT = 2, RESIZE_TOP = 4, RESIZE_BOTTOM = 8 };

/**
 * The node whose edge is at `view`, and which edges: a node's left and right edge, a frame's four
 * edges and corners. Blender's own zone is a fifth of a row wide (6 pt here), too thin for a
 * finger: this one reaches 14 pt into the node and 8 pt out of it at the canvas' zoom (never more
 * than a fifth of the node's width inside, so a narrow node can still be moved by its middle). A
 * socket within its own touch radius comes first: the caller asks for it before this.
 */
static bNode *node_edge_at(bNodeTree &ntree, const float2 view, int &r_directions)
{
  const float2 scale = last_draw_scale();
  const float pt = scale.x > 0.0f ? scale.y / scale.x : 0.0f;
  const float inside_max = std::max(float(NODE_RESIZE_MARGIN), 14.0f * pt);
  const float outside = std::max(float(NODE_RESIZE_MARGIN), 8.0f * pt);
  bNode *best = nullptr;
  bool best_is_frame = true;
  int best_directions = 0;
  for (bNode *node : ntree.all_nodes()) {
    if (node->is_reroute() || (node->flag & NODE_COLLAPSED)) {
      continue;
    }
    const rctf &r = node->runtime->draw_bounds;
    rctf padded = r;
    BLI_rctf_pad(&padded, outside, node->is_frame() ? outside : 0.0f);
    if (!BLI_rctf_isect_pt_v(&padded, view)) {
      continue;
    }
    /* Not from a node's header row: the collapse arrow and the header's symbols sit at its ends,
     * and the host hands a tap to this handler only where a touch is not kept for a drag of its own
     * (it asks `forward_to_blender` first and calls `tap` only when that says yes), so an edge zone
     * in the header swallowed their taps (the first run with the resize, 2026-11-24). */
    if (!node->is_frame() && view.y > r.ymax - float(NODE_DY)) {
      continue;
    }
    const float inside_x = std::min(inside_max, 0.2f * BLI_rctf_size_x(&r));
    const float inside_y = std::min(inside_max, 0.2f * BLI_rctf_size_y(&r));
    int directions = 0;
    if (view.x <= r.xmin + inside_x) {
      directions |= RESIZE_LEFT;
    }
    else if (view.x >= r.xmax - inside_x) {
      directions |= RESIZE_RIGHT;
    }
    if (node->is_frame()) {
      if (view.y >= r.ymax - inside_y) {
        directions |= RESIZE_TOP;
      }
      else if (view.y <= r.ymin + inside_y) {
        directions |= RESIZE_BOTTOM;
      }
    }
    if (directions == 0) {
      continue;
    }
    /* As #node_at: nodes over frames, then the one drawn last. */
    const bool is_frame = node->is_frame();
    if (best == nullptr || (best_is_frame && !is_frame) ||
        (best_is_frame == is_frame && node->ui_order > best->ui_order))
    {
      best = node;
      best_is_frame = is_frame;
      best_directions = directions;
    }
  }
  /* A node lying over the point hides the edge of whatever is under it. */
  if (best != nullptr) {
    if (bNode *over = node_at(ntree, view)) {
      if (over != best && !over->is_frame()) {
        return nullptr;
      }
    }
  }
  r_directions = best_directions;
  return best;
}

/**
 * One of Blender's operators is running modally (a move started from a menu; a node just added
 * from a search or a menu, which Blender holds on the pointer until a click places it). While it
 * runs every touch on the canvas is its: a drag moves the pointer and a tap is its click, as the
 * mouse on Desktop (the host hands them over: `forward_to_blender`). Without this a touch on empty
 * canvas panned or deselected, and the held node could only be placed by touching another node.
 */
static bool blender_operator_running()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler_base : win.runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP &&
          reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op != nullptr)
      {
        return true;
      }
    }
  }
  return false;
}

namespace {

void deselect_all(bNodeTree &ntree)
{
  for (bNode *node : ntree.all_nodes()) {
    bke::node_set_selected(*node, false);
  }
}

void finish_selection(bContext &C, const char *undo_name)
{
  WM_event_add_notifier(&C, NC_NODE | NA_SELECTED, nullptr);
  door::undo_push(&C, undo_name);
}

/** Runs a node gesture operator (`NODE_OT_links_cut`, `NODE_OT_links_mute`, `NODE_OT_add_reroute`)
 * with a stroke as its `path` (each point's `loc` in region pixels), as the gesture would. */
static void run_path_operator(bContext &C,
                              const char *idname,
                              const Span<float2> stroke_view,
                              const char *mode = nullptr)
{
  ARegion *region = CTX_wm_region(&C);
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (region == nullptr || ot == nullptr || stroke_view.size() < 2) {
    return;
  }
  /* Every point of the stroke (the door fills the operator's `path`, `sharit_door.hh`). */
  std::vector<door::OpItem> path;
  path.reserve(size_t(stroke_view.size()));
  for (const float2 &p : stroke_view) {
    float2 region_px;
    ui::view2d_view_to_region_fl(&region->v2d, p.x, p.y, &region_px.x, &region_px.y);
    path.push_back({{"loc", {region_px.x, region_px.y}}});
  }
  door::OpSettings settings;
  if (mode != nullptr) {
    settings.emplace_back("mode", std::string("'") + mode + "'");
  }
  door::operator_call(&C, ot, false, settings, {{"path", std::move(path)}});
}

class NodeGestures final : public canvas::GestureHandler {
 public:
  explicit NodeGestures(const ARegion &region) : place_(region_place(region)) {}

  /** The kind of socket (`SOCK_IN`, `SOCK_OUT`) the drop of the finger's gesture now handed to
   * Blender looks for; 0 when the gesture did not begin on a socket. Set in #finger_reach. */
  int drop_wants_ = 0;
  /** A drag that moves the compositor's backdrop, and the finger's last place (region pixels). */
  bool moving_backdrop_ = false;
  float2 backdrop_last_px_ = float2(0.0f);
  /* The last tap (C1, the double tap on a group node): when, where, on which node. */
  double last_tap_time_ = -1.0;
  float2 last_tap_px_ = float2(0.0f);
  /** (F2: the node by name; unset after a double tap.) */
  NodeKey last_tap_node_;
  /** A drag that draws the compositor's viewer border, and where it began (region pixels). */
  bool drawing_border_ = false;
  double stroke_start_time_ = 0.0;
  float2 border_start_px_ = float2(0.0f);

  bool forward_to_blender(const canvas::Touch &start) const override
  {
    if (blender_operator_running()) {
      return true;
    }
    const SpaceNode *snode = this->space();
    if ((backdrop_move_mode() || backdrop_border_mode()) && snode != nullptr &&
        node_backdrop_shows(*snode))
    {
      /* Moving the backdrop or drawing its border: every drag is the canvas' own (#drag_claim). */
      return false;
    }
    if (tool_mode() != ToolMode::Select) {
      return false;
    }
    /* C4: a drag that begins on one of the backdrop's gizmos (or within a touch's reach): Blender's
     * gizmo map takes it, as a mouse press there. */
    if (snode != nullptr && node_backdrop_shows(*snode)) {
      for (const rctf &box : backdrop_gizmo_boxes()) {
        if (BLI_rctf_isect_pt_v(&box, start.region_px)) {
          return true;
        }
      }
    }
    /* The tree is read only here (the host asks before routing the touch). */
    if (snode == nullptr || snode->edittree == nullptr) {
      return false;
    }
    bNodeTree &ntree = *snode->edittree;
    /* A socket within a touch-sized radius (22 pt), or a node: Blender's own operators. */
    const float2 scale = last_draw_scale();
    const float socket_radius = scale.x > 0.0f ? 22.0f * scale.y / scale.x : NODE_SOCKSIZE;
    if (socket_at(ntree, start.view, socket_radius) != nullptr) {
      return true;
    }
    /* A node's edge is resized here (the zone is wider than Blender's own, see #node_edge_at). */
    int directions = 0;
    if (node_edge_at(ntree, start.view, directions) != nullptr) {
      return false;
    }
    return node_at(ntree, start.view) != nullptr;
  }

  /**
   * What is under a touch, for the input table's canvas rows (F4 step 3, piece e). A node, a
   * socket (within a touch's 22 pt) and a gizmo of the backdrop are items: Blender's left drag
   * moves the node (`node.translate_attach`), draws the link (`node.link`), turns the gizmo.
   * Anywhere else is empty: a finger moves the view, the Pencil's drag is Blender's left drag,
   * its Box Select (`node.select_box`). The canvas' own drags keep the older rule: a stroke
   * tool, the backdrop's Move and Viewer Border, a node's edge (#drag_claim).
   */
  canvas::Under under(bContext & /*C*/, const canvas::Touch &t) override
  {
    const SpaceNode *snode = this->space();
    if (snode == nullptr || snode->edittree == nullptr) {
      return canvas::Under::Unconverted;
    }
    if ((backdrop_move_mode() || backdrop_border_mode()) && node_backdrop_shows(*snode)) {
      return canvas::Under::Unconverted;
    }
    if (tool_mode() != ToolMode::Select) {
      return canvas::Under::Unconverted;
    }
    if (node_backdrop_shows(*snode)) {
      for (const rctf &box : backdrop_gizmo_boxes()) {
        if (BLI_rctf_isect_pt_v(&box, t.region_px)) {
          return canvas::Under::Item;
        }
      }
    }
    bNodeTree &ntree = *snode->edittree;
    const float2 scale = last_draw_scale();
    const float socket_radius = scale.x > 0.0f ? 22.0f * scale.y / scale.x : NODE_SOCKSIZE;
    if (socket_at(ntree, t.view, socket_radius) != nullptr) {
      return canvas::Under::Item;
    }
    int directions = 0;
    if (node_edge_at(ntree, t.view, directions) != nullptr) {
      return canvas::Under::Unconverted;
    }
    return node_at(ntree, t.view) != nullptr ? canvas::Under::Item : canvas::Under::Empty;
  }

  /**
   * A finger's reach (the host's v1.3): the socket nearest to the touch within `reach_px`, when
   * Blender's own pick finds no socket at the touch itself; the host then hands the gesture to
   * Blender as if it had started on the socket. Not in a node's header row: there Blender moves
   * and resizes the node and picks no socket either.
   */
  bool finger_reach(bContext &C,
                    const canvas::Touch &t,
                    const float reach_px,
                    float2 &r_region_px) override
  {
    /* (Every finger's gesture that is handed to Blender asks here first: what its drop will look
     * for is remembered for #finger_reach_end, and forgotten when it does not begin on a socket.) */
    drop_wants_ = 0;
    SpaceNode *snode = CTX_wm_space_node(&C);
    ARegion *region = CTX_wm_region(&C);
    if (snode == nullptr || snode->edittree == nullptr || region == nullptr ||
        tool_mode() != ToolMode::Select)
    {
      return false;
    }
    /* C4: on the backdrop's gizmos, the part Blender's own test finds at the touch, else the nearest
     * one within the reach (rings of samples about the touch, nearest first). */
    if (node_backdrop_shows(*snode) && region->runtime->gizmo_map) {
      Vector<wmGizmo *> visible;
      WM_gizmomap_prepare(region->runtime->gizmo_map, &C, WM_GIZMOMAP_DRAWSTEP_2D, &visible);
      auto hit = [&](const float2 p) {
        const int mval[2] = {int(p.x), int(p.y)};
        for (wmGizmo *gz : visible) {
          if (gz->type->test_select && gz->type->test_select(&C, gz, mval) != -1) {
            return true;
          }
        }
        return false;
      };
      if (!visible.is_empty()) {
        if (hit(t.region_px)) {
          r_region_px = t.region_px;
          return true;
        }
        for (int ring = 1; ring <= 4; ring++) {
          const float r = reach_px * float(ring) / 4.0f;
          for (int k = 0; k < 16; k++) {
            const float angle = float(k) * float(M_PI) / 8.0f;
            const float2 p = t.region_px + r * float2(cosf(angle), sinf(angle));
            if (hit(p)) {
              r_region_px = p;
              return true;
            }
          }
        }
      }
    }
    bNodeTree &ntree = *snode->edittree;
    ntree.ensure_topology_cache();
    if (const bNodeSocket *picked = space_node::node_find_indicated_socket(
            *snode, *region, t.view, eNodeSocketInOut(SOCK_IN | SOCK_OUT)))
    {
      /* Blender takes a socket at the touch itself. */
      drop_wants_ = drop_kind_for(*picked);
      return false;
    }
    if (const bNode *node = node_at(ntree, t.view)) {
      if (!node->is_frame() && !node->is_reroute() && !(node->flag & NODE_COLLAPSED) &&
          node->runtime->draw_bounds.ymax - t.view.y < NODE_DY)
      {
        return false;
      }
    }
    /* Pixels per unit at the last draw. */
    const float ppu = last_draw_scale().x;
    if (!(ppu > 0.0f)) {
      return false;
    }
    const bNodeSocket *socket = socket_at(ntree, t.view, reach_px / ppu);
    if (socket == nullptr) {
      return false;
    }
    drop_wants_ = drop_kind_for(*socket);
    ui::view2d_view_to_region_fl(&region->v2d,
                                 socket->runtime->location.x,
                                 socket->runtime->location.y,
                                 &r_region_px.x,
                                 &r_region_px.y);
    return true;
  }

  /**
   * Which kind of socket the free end of a link dragged from `socket` looks for, as Blender's
   * `node_link_init` decides it: from an output, an input; from an input that has a link, an
   * input again (the link is taken off and its end dragged on); from a free input, an output.
   */
  static int drop_kind_for(const bNodeSocket &socket)
  {
    if (socket.is_output()) {
      return SOCK_IN;
    }
    return socket.directly_linked_links().is_empty() ? SOCK_OUT : SOCK_IN;
  }

  /**
   * The host's v1.4: a reach of the node canvas names a socket, so it begins Blender's link drag,
   * a drag that ends on a target. Its shift is not carried: the host eases it out over the first
   * 22 pt of the finger's travel, the link's free end glides onto the finger, and the release is
   * where the finger is (a person starts a little off a socket and ends on the one they look at).
   */
  bool finger_reach_carries(bContext & /*C*/, const canvas::Touch & /*start*/) override
  {
    return false;
  }

  /**
   * A reach for the drop (the host's v1.4): while Blender's link drag runs, the nearest socket of
   * the other kind within `reach_px` of the release, when Blender's own pick finds no such socket
   * at the release itself; the host moves there and releases. Asked before the release is sent,
   * and maybe before Blender has handled the press: answered from the sockets' places and from
   * where the gesture began, not from what the drag has under its cursor. Not in a node's header
   * row (Blender picks no socket there either).
   */
  bool finger_reach_end(bContext &C,
                        const canvas::Touch &t,
                        const float reach_px,
                        float2 &r_region_px) override
  {
    SpaceNode *snode = CTX_wm_space_node(&C);
    ARegion *region = CTX_wm_region(&C);
    if (snode == nullptr || snode->edittree == nullptr || region == nullptr) {
      return false;
    }
    bNodeTree &ntree = *snode->edittree;
    ntree.ensure_topology_cache();
    /* What the drop looks for: from Blender's link drag when it is already running (`in_out` is
     * the links' fixed side: the free end looks for the other kind), else from the socket the
     * gesture began on (Blender may not have handled the press yet when the host asks: a quick
     * drag, and the checks' drags, are let go before Blender's operator has started). Nothing
     * when the gesture did not begin on a socket: it is no link drag. */
    int wants = drop_wants_;
    if (snode->runtime != nullptr && snode->runtime->linkdrag != nullptr) {
      wants = snode->runtime->linkdrag->in_out == SOCK_OUT ? SOCK_IN : SOCK_OUT;
    }
    if (wants == 0) {
      return false;
    }
    const eNodeSocketInOut want = eNodeSocketInOut(wants);
    if (space_node::node_find_indicated_socket(*snode, *region, t.view, want) != nullptr) {
      return false;
    }
    if (const bNode *node = node_at(ntree, t.view)) {
      if (!node->is_frame() && !node->is_reroute() && !(node->flag & NODE_COLLAPSED) &&
          node->runtime->draw_bounds.ymax - t.view.y < NODE_DY)
      {
        return false;
      }
    }
    const float ppu = last_draw_scale().x;
    if (!(ppu > 0.0f)) {
      return false;
    }
    const bNodeSocket *socket = socket_at(ntree, t.view, reach_px / ppu, want);
    if (socket == nullptr) {
      return false;
    }
    ui::view2d_view_to_region_fl(&region->v2d,
                                 socket->runtime->location.x,
                                 socket->runtime->location.y,
                                 &r_region_px.x,
                                 &r_region_px.y);
    return true;
  }

  bool tap(bContext &C, const canvas::Touch &t) override
  {
    if (blender_operator_running()) {
      /* Not ours: the host sends it to Blender as the operator's click. */
      return false;
    }
    SpaceNode *snode = CTX_wm_space_node(&C);
    if (snode == nullptr || snode->edittree == nullptr) {
      return false;
    }
    bNodeTree &ntree = *snode->edittree;
    const bool extend = t.modifiers & canvas::MOD_SHIFT;
    if (backdrop_sample_mode() && node_backdrop_shows(*snode)) {
      /* Sampling the backdrop: the pixel under the finger, whatever lies over it. */
      if (ARegion *region = CTX_wm_region(&C)) {
        const std::string text = backdrop_sample_text(C, *snode, *region, t.region_px);
        if (!text.empty()) {
          message_popover_at(*region, t.view, "Backdrop", text);
        }
      }
      return true;
    }
    bNode *node = node_at(ntree, t.view);
    /* The lines over a node (its execution time, its named attributes): a tap shows them with
     * their tooltips in a popover. Where no node lies under the touch (a frame may). */
    if (!extend && (node == nullptr || node->is_frame())) {
      const bNode *info_node = node_extra_info_at(ntree, t.view);
      ARegion *region = CTX_wm_region(&C);
      if (info_node != nullptr && region != nullptr) {
        message_popover(*region,
                        ntree,
                        *info_node,
                        bke::node_label(ntree, *info_node),
                        node_extra_info_message(C, *snode, *info_node));
        return true;
      }
    }
    /* A second tap on the same node within 0.35 s and 22 points (44 region pixels at the iPad's
     * 2x) of the first: a double tap. */
    const bool double_tap = node != nullptr && last_tap_node_.identifier == node->identifier &&
                            last_tap_node_.is_tree(ntree) && last_tap_time_ >= 0.0 &&
                            t.timestamp - last_tap_time_ <= 0.35 &&
                            math::distance(t.region_px, last_tap_px_) <= 44.0f;
    last_tap_time_ = double_tap ? -1.0 : t.timestamp;
    last_tap_px_ = t.region_px;
    last_tap_node_ = (double_tap || node == nullptr) ? NodeKey() : NodeKey::of(ntree, *node);
    if (node == nullptr) {
      if (!extend) {
        deselect_all(ntree);
        finish_selection(C, "Select");
      }
      return true;
    }
    /* A double tap on a group node enters it: the node alone selected and Blender's Edit Group
     * run (Tab's operator), as the header's enter symbol runs it. */
    if (double_tap && !extend && node->is_group() && node->id != nullptr) {
      deselect_all(ntree);
      bke::node_set_selected(*node, true);
      ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
      if (wmOperatorType *ot = WM_operatortype_find("NODE_OT_group_edit", false)) {
        door::operator_call(&C, ot, false, {{"exit", "False"}});
      }
      if (ARegion *region = CTX_wm_region(&C)) {
        ED_region_tag_redraw(region);
      }
      return true;
    }
    /* Ctrl and Shift held (the puck's or a keyboard's): Blender's link to viewer, as its Ctrl
     * Shift click on a node. */
    if ((t.modifiers & canvas::MOD_CTRL) && (t.modifiers & canvas::MOD_SHIFT) &&
        !node->is_frame() && !node->is_reroute())
    {
      deselect_all(ntree);
      bke::node_set_selected(*node, true);
      ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
      door::operator_call(&C, WM_operatortype_find("NODE_OT_link_viewer", false), false);
      if (ARegion *region = CTX_wm_region(&C)) {
        ED_region_tag_redraw(region);
      }
      return true;
    }
    /* The collapse arrow at the header's left: as Blender's button there, the node alone is
     * selected and collapsed or opened by Blender's own operator (which makes the undo step).
     * Its touch area is 44 pt wide at least, inside the header. */
    if (!extend && !node->is_frame() && !node->is_reroute()) {
      const rctf &bounds = node->runtime->draw_bounds;
      const float header_h = (node->flag & NODE_COLLAPSED) ? BLI_rctf_size_y(&bounds) :
                                                             float(NODE_DY);
      const float2 scale = last_draw_scale();
      const float touch = scale.x > 0.0f ? 44.0f * scale.y / scale.x : 0.0f;
      const float arrow_width = std::min(std::max(float(NODE_MARGIN_X), touch),
                                         0.4f * BLI_rctf_size_x(&bounds));
      if (t.view.y >= bounds.ymax - header_h && t.view.x >= bounds.xmin &&
          t.view.x <= bounds.xmin + arrow_width)
      {
        deselect_all(ntree);
        bke::node_set_selected(*node, true);
        ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
        door::operator_call(&C, WM_operatortype_find("NODE_OT_hide_toggle", false), false);
        if (ARegion *region = CTX_wm_region(&C)) {
          ED_region_tag_redraw(region);
        }
        return true;
      }
    }
    /* The symbols at the header's right: the node's action (enter the group, make the viewer the
     * active one: the node alone is selected and Blender's own operator run, as its header buttons
     * do) and its warnings (their messages in a popover: a finger has no tooltip). The nearest
     * symbol within 22 pt, or half a row, takes the tap. */
    if (!extend && !(node->flag & NODE_COLLAPSED)) {
      float centers[2];
      bool is_warning[2];
      const int count = node_header_symbol_centers(*node, centers, is_warning);
      const rctf &bounds = node->runtime->draw_bounds;
      const float2 scale = last_draw_scale();
      const float touch = scale.x > 0.0f ? 22.0f * scale.y / scale.x : 0.0f;
      float best_distance = std::max(0.6f * float(NODE_DY), touch);
      int best = -1;
      if (t.view.y >= bounds.ymax - NODE_DY && t.view.x <= bounds.xmax + best_distance) {
        for (int i = 0; i < count; i++) {
          const float distance = std::abs(t.view.x - centers[i]);
          if (distance <= best_distance) {
            best_distance = distance;
            best = i;
          }
        }
      }
      if (best >= 0 && is_warning[best]) {
        if (const NodeWarnings *warnings = node_warnings(*node)) {
          if (ARegion *region = CTX_wm_region(&C)) {
            const char *title = warnings->kind == 0 ? "Error" :
                                (warnings->kind == 1 ? "Warning" : "Note");
            message_popover(*region, ntree, *node, IFACE_(title), warnings->text);
          }
        }
        return true;
      }
      if (best >= 0) {
        if (const HeaderAction *action = node_header_action(*node)) {
          deselect_all(ntree);
          bke::node_set_selected(*node, true);
          ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
          if (wmOperatorType *ot = WM_operatortype_find(action->operator_idname, false)) {
            /* (`exit` only where the operator has it: the door skips a name it has not.) */
            door::operator_call(&C, ot, false, {{"exit", "False"}});
          }
          if (ARegion *region = CTX_wm_region(&C)) {
            ED_region_tag_redraw(region);
          }
          return true;
        }
      }
    }
    /* A panel's header: opened or closed, as a click on it in Blender (no selection change, no
     * undo step: Blender's own button has none). Half a row around it is the header's alone, so
     * the rows next to it keep their own taps. */
    if (!extend) {
      const int panel_index = node_panel_header_at(*node, t.view);
      if (panel_index >= 0 &&
          std::abs(t.view.y - *node->runtime->panels[panel_index].header_center_y) <= NODE_DYS)
      {
        node->panel_states_array[panel_index].flag ^= NODE_PANEL_COLLAPSED;
        BKE_main_ensure_invariants(*CTX_data_main(&C), ntree.id);
        if (ARegion *region = CTX_wm_region(&C)) {
          ED_region_tag_redraw(region);
        }
        return true;
      }
    }
    if (!extend) {
      /* A tap on the rows of the node that is already the active one opens its inspector (the
       * first tap selects, the next one edits); a tap on its header only selects, as before. A
       * frame, a reroute and a collapsed node have no rows: the next tap anywhere on the active
       * one opens it (its label and its other settings are edited there). */
      ARegion *region = CTX_wm_region(&C);
      const bool no_rows = node->is_frame() || node->is_reroute() || (node->flag & NODE_COLLAPSED);
      if (region && node_part_on("inspector") &&
          (node->flag & SELECT) && (node->flag & NODE_ACTIVE) &&
          (no_rows || node_rows_at(*node, t.view)))
      {
        inspector_open(*region, ntree, *node);
        return true;
      }
    }
    /* Anywhere else on a node: Blender's own click there (the host hands the tap over with its
     * Shift and Ctrl: `node.select` selects it alone, Shift toggles it), so Blender selects as it
     * does, one undo step, and a second tap is its double click (`node.group_enter_exit` on a
     * group). F1 step 2's first part (conflict 11: the canvas no longer writes the selection).
     * With another tool than Select the table says nothing here (`under`): the canvas selects, as
     * before. */
    if (tool_mode() == ToolMode::Select) {
      return false;
    }
    if (extend && (node->flag & SELECT) && (node->flag & NODE_ACTIVE)) {
      bke::node_set_selected(*node, false);
      finish_selection(C, "Select");
      return true;
    }
    if (!extend) {
      deselect_all(ntree);
    }
    bke::node_set_selected(*node, true);
    ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
    finish_selection(C, "Select");
    return true;
  }

  bool drag_claim(bContext &C, const canvas::Touch &start) override
  {
    SpaceNode *snode = CTX_wm_space_node(&C);
    if (snode == nullptr || snode->edittree == nullptr) {
      return false;
    }
    if (blender_operator_running()) {
      return false;
    }

    moving_backdrop_ = false;
    drawing_border_ = false;
    if (backdrop_border_mode() && node_backdrop_shows(*snode)) {
      /* The Viewer Border button is on: the drag draws the box. */
      drawing_border_ = true;
      box_start_ = start.view;
      border_start_px_ = start.region_px;
      return true;
    }
    if (backdrop_move_mode() && node_backdrop_shows(*snode)) {
      /* The Move button is on: the drag moves the backdrop (as Blender's
       * `NODE_OT_backimage_move`: its offset by the finger's travel in region pixels). */
      moving_backdrop_ = true;
      backdrop_last_px_ = start.region_px;
      return true;
    }
    if (tool_mode() != ToolMode::Select) {
      /* A stroke tool: any one-finger or Pencil drag is a stroke. */
      /* (A drag that begins while the last one of the same stroke was held without being let go
       * goes on with it: the development drag's held parts make one lasso. A finger lets go
       * before it touches again.) */
      if (!stroking_) {
        tool_stroke().clear();
        tool_stroke_pressure().clear();
      }
      stroking_ = true;
      tool_stroke().append(start.view);
      tool_stroke_pressure().append(start.pressure > 0.0f ? start.pressure : 1.0f);
      stroke_start_time_ = start.timestamp;
      return true;
    }
    /* Select mode: a drag from a node's edge resizes it. */
    stroking_ = false;
    resize_node_ = 0;
    {
      bNodeTree &ntree = *snode->edittree;
      const float2 scale = last_draw_scale();
      const float socket_radius = scale.x > 0.0f ? 22.0f * scale.y / scale.x : NODE_SOCKSIZE;
      int directions = 0;
      bNode *edge_node = socket_at(ntree, start.view, socket_radius) == nullptr ?
                             node_edge_at(ntree, start.view, directions) :
                             nullptr;
      if (edge_node != nullptr) {
        resize_node_ = edge_node->identifier;
        resize_tree_ = ntree.id.session_uid;
        resize_directions_ = directions;
        resize_start_ = start.view;
        resize_old_width_ = edge_node->width;
        resize_old_height_ = edge_node->height;
        resize_old_location_ = float2(edge_node->location[0], edge_node->location[1]);
        return true;
      }
    }
    /* Nothing else is the canvas' own: nodes, sockets and empty canvas are the input table's
     * (#under; the Pencil's box from empty canvas is Blender's `node.select_box`). */
    return false;
  }

  void drag(bContext &C, const canvas::DragPhase phase, const canvas::Touch &t) override
  {
    ARegion *region = CTX_wm_region(&C);
    if (drawing_border_) {
      std::optional<rctf> &box = box_select_rect();
      rctf r;
      BLI_rctf_init(&r,
                    std::min(box_start_.x, t.view.x),
                    std::max(box_start_.x, t.view.x),
                    std::min(box_start_.y, t.view.y),
                    std::max(box_start_.y, t.view.y));
      box = r;
      if (phase == canvas::DragPhase::Ended) {
        wmOperatorType *ot = WM_operatortype_find("NODE_OT_viewer_border", false);
        if (ot != nullptr) {
          auto px = [](const float v) { return std::to_string(int(v)); };
          door::operator_call(&C,
                              ot,
                              false,
                              {{"xmin", px(std::min(border_start_px_.x, t.region_px.x))},
                               {"xmax", px(std::max(border_start_px_.x, t.region_px.x))},
                               {"ymin", px(std::min(border_start_px_.y, t.region_px.y))},
                               {"ymax", px(std::max(border_start_px_.y, t.region_px.y))},
                               {"wait_for_input", "False"}});
        }
      }
      if (ELEM(phase, canvas::DragPhase::Ended, canvas::DragPhase::Cancelled)) {
        box.reset();
        drawing_border_ = false;
      }
      if (region) {
        ED_region_tag_redraw(region);
      }
      return;
    }
    if (moving_backdrop_) {
      if (SpaceNode *snode = CTX_wm_space_node(&C)) {
        if (phase == canvas::DragPhase::Moved || phase == canvas::DragPhase::Ended) {
          snode->xof += t.region_px.x - backdrop_last_px_.x;
          snode->yof += t.region_px.y - backdrop_last_px_.y;
          backdrop_last_px_ = t.region_px;
        }
      }
      if (ELEM(phase, canvas::DragPhase::Ended, canvas::DragPhase::Cancelled)) {
        moving_backdrop_ = false;
      }
      if (region) {
        ED_region_tag_redraw(region);
      }
      return;
    }
    if (resize_node_ != 0) {
      this->resize_drag(C, phase, t);
      if (region) {
        ED_region_tag_redraw(region);
      }
      return;
    }
    if (stroking_) {
      Vector<float2> &stroke = tool_stroke();
      if (phase == canvas::DragPhase::Moved || phase == canvas::DragPhase::Ended) {
        if (stroke.is_empty() || math::distance(stroke.last(), t.view) > 0.0f) {
          stroke.append(t.view);
          tool_stroke_pressure().append(t.pressure > 0.0f ? t.pressure : 1.0f);
        }
        if (tool_mode() == ToolMode::Circle && region != nullptr) {
          /* Blender's circle select under the finger, a touch's radius, as its brush adds. */
          wmOperatorType *ot = WM_operatortype_find("NODE_OT_select_circle", false);
          if (ot != nullptr) {
            float2 px;
            ui::view2d_view_to_region_fl(&region->v2d, t.view.x, t.view.y, &px.x, &px.y);
            const float2 scale = last_draw_scale();
            door::operator_call(
                &C,
                ot,
                false,
                {{"x", std::to_string(int(px.x))},
                 {"y", std::to_string(int(px.y))},
                 {"radius", std::to_string(int(22.0f * std::max(1.0f, scale.y)))},
                 {"mode", (t.modifiers & canvas::MOD_CTRL) ? "'SUB'" : "'ADD'"}});
          }
        }
      }
      if (phase == canvas::DragPhase::Ended && tool_mode() == ToolMode::Annotate && region) {
        /* Blender's annotate operator with the stroke recorded, as its own playback runs it. */
        wmOperatorType *ot = WM_operatortype_find("GPENCIL_OT_annotate", false);
        if (ot != nullptr && stroke.size() >= 2) {
          /* Every point of the stroke, each with its pressure and time; the first one starts it
           * (the door fills the operator's `stroke`, `sharit_door.hh`). */
          const Span<float> pressure = tool_stroke_pressure();
          std::vector<door::OpItem> items;
          items.reserve(size_t(stroke.size()));
          for (const int64_t i : stroke.index_range()) {
            float2 px;
            ui::view2d_view_to_region_fl(&region->v2d, stroke[i].x, stroke[i].y, &px.x, &px.y);
            items.push_back({{"mouse", {px.x, px.y}},
                             {"pressure", {i < pressure.size() ? pressure[i] : 1.0f}},
                             {"time", {float(i) * 0.01f}},
                             {"is_start", {i == 0 ? 1.0f : 0.0f}}});
          }
          door::operator_call(&C, ot, false, {{"mode", "'DRAW'"}}, {{"stroke", std::move(items)}});
        }
      }
      else if (phase == canvas::DragPhase::Ended && tool_mode() == ToolMode::Lasso) {
        Vector<float2> path;
        const int64_t step = std::max<int64_t>(1, stroke.size() / 255 + 1);
        for (int64_t i = 0; i < stroke.size(); i += step) {
          path.append(stroke[i]);
        }
        run_path_operator(C, "NODE_OT_select_lasso", path, (t.modifiers & canvas::MOD_SHIFT) ? "ADD" : "SET");
      }
      else if (phase == canvas::DragPhase::Ended && tool_mode() != ToolMode::Circle &&
               tool_mode() != ToolMode::Annotate)
      {
        const char *idname = tool_mode() == ToolMode::CutLinks  ? "NODE_OT_links_cut" :
                             tool_mode() == ToolMode::MuteLinks ? "NODE_OT_links_mute" :
                                                                  "NODE_OT_add_reroute";
        /* The operators keep 256 points at most. */
        Vector<float2> path;
        const int64_t step = std::max<int64_t>(1, stroke.size() / 255 + 1);
        for (int64_t i = 0; i < stroke.size(); i += step) {
          path.append(stroke[i]);
        }
        if (path.last() != stroke.last()) {
          path.append(stroke.last());
        }
        run_path_operator(C, idname, path);
      }
      if (ELEM(phase, canvas::DragPhase::Ended, canvas::DragPhase::Cancelled)) {
        stroke.clear();
        stroking_ = false;
      }
      if (region) {
        ED_region_tag_redraw(region);
      }
      return;
    }
  }

  const char *menu_name(const canvas::Touch & /*t*/) const override
  {
    return "NODE_MT_context_menu";
  }

  bool long_press(bContext &C, const canvas::Touch &t) override
  {
    /* A finger held on a socket (within a touch's reach) shows Blender's tooltip of it in the
     * glass popover (a finger has no hover); anywhere else the context menu opens. */
    SpaceNode *snode = CTX_wm_space_node(&C);
    ARegion *region = CTX_wm_region(&C);
    if (snode != nullptr && snode->edittree != nullptr && region != nullptr) {
      bNodeTree &ntree = *snode->edittree;
      ntree.ensure_topology_cache();
      const float2 scale = last_draw_scale();
      const float radius = scale.x > 0.0f ? 22.0f * scale.y / scale.x : NODE_SOCKSIZE;
      if (const bNodeSocket *socket = socket_at(ntree, t.view, radius)) {
        const std::string text = space_node::node_socket_tooltip_text(C, ntree, *socket);
        if (!text.empty()) {
          message_popover(*region, ntree, socket->owner_node(), socket->name, text);
          return true;
        }
      }
    }
    /* On empty canvas: the Add sheet (C2), as the header's Add; on a node the host opens
     * `menu_name()` (Blender's context menu). */
    if (snode != nullptr && snode->edittree != nullptr && node_at(*snode->edittree, t.view) == nullptr) {
      node_add_sheet_open(C);
      return true;
    }
    /* On a node the menu is about that node, as a long press is on iOS: a node not selected is
     * selected first, alone (as a tap selects it); a node already selected keeps the selection
     * and becomes the active one (the menu then acts on all the selected nodes, as Finder's
     * does). Blender's right click leaves the selection as it is, a pointer's way; until 11-30 so
     * did the long press: with another node selected, Delete removed THAT node, and with none,
     * the menu had no Delete or Mute at all. */
    if (snode != nullptr && snode->edittree != nullptr) {
      bNodeTree &ntree = *snode->edittree;
      bNode *node = node_at(ntree, t.view);
      if (node != nullptr && !((node->flag & SELECT) && (node->flag & NODE_ACTIVE))) {
        if (!(node->flag & SELECT)) {
          deselect_all(ntree);
          bke::node_set_selected(*node, true);
        }
        ED_node_set_active(CTX_data_main(&C), snode, &ntree, node, nullptr);
        finish_selection(C, "Select");
      }
    }
    return false;
  }

  const char *view_all_operator() const override
  {
    /* Blender's View All, leaving the canvas's own views along its top free (C. "Frame All"). */
    return "SHARIT_OT_node_view_all";
  }

 private:
  /**
   * A node resized by its edge, as Blender's `node_resize_modal`: the width between the node
   * type's limits (the left edge moves the node so its right edge stays), a frame's height too.
   * A cancelled drag puts everything back; a finished one is one undo step.
   */
  void resize_drag(bContext &C, const canvas::DragPhase phase, const canvas::Touch &t)
  {
    SpaceNode *snode = CTX_wm_space_node(&C);
    bNodeTree *ntree = snode ? snode->edittree : nullptr;
    bNode *node = (ntree && ntree->id.session_uid == resize_tree_) ?
                      ntree->node_by_id(resize_node_) :
                      nullptr;
    if (node == nullptr) {
      resize_node_ = 0;
      return;
    }
    if (phase == canvas::DragPhase::Cancelled) {
      node->width = resize_old_width_;
      node->height = resize_old_height_;
      node->location[0] = resize_old_location_.x;
      node->location[1] = resize_old_location_.y;
      resize_node_ = 0;
      return;
    }
    const float dx = (t.view.x - resize_start_.x) / UI_SCALE_FAC;
    const float dy = (t.view.y - resize_start_.y) / UI_SCALE_FAC;
    const float width_min = node->typeinfo->minwidth, width_max = node->typeinfo->maxwidth;
    if (resize_directions_ & RESIZE_RIGHT) {
      node->width = std::clamp(resize_old_width_ + dx, width_min, std::max(width_min, width_max));
    }
    if (resize_directions_ & RESIZE_LEFT) {
      node->width = std::clamp(resize_old_width_ - dx, width_min, std::max(width_min, width_max));
      node->location[0] = resize_old_location_.x + resize_old_width_ - node->width;
    }
    if (node->is_frame()) {
      const float height_min = UI_SCALE_FAC * node->typeinfo->minheight;
      const float height_max = std::max(height_min, UI_SCALE_FAC * node->typeinfo->maxheight);
      if (resize_directions_ & RESIZE_TOP) {
        node->height = std::clamp(resize_old_height_ + dy, height_min, height_max);
        node->location[1] = resize_old_location_.y - resize_old_height_ + node->height;
      }
      if (resize_directions_ & RESIZE_BOTTOM) {
        node->height = std::clamp(resize_old_height_ - dy, height_min, height_max);
      }
    }
    if (phase == canvas::DragPhase::Ended) {
      resize_node_ = 0;
      ED_node_post_apply_transform(&C, ntree);
      WM_event_add_notifier(&C, NC_NODE | NA_EDITED, nullptr);
      door::undo_push(&C, "Resize Node");
    }
  }

  int32_t resize_node_ = 0;
  uint32_t resize_tree_ = 0;
  int resize_directions_ = 0;
  float2 resize_start_{0.0f, 0.0f};
  float resize_old_width_ = 0.0f, resize_old_height_ = 0.0f;
  float2 resize_old_location_{0.0f, 0.0f};

  float2 box_start_{0.0f, 0.0f};
  bool stroking_ = false;
  /** This editor's main region by its place (F2, 12-04; one client per area, the host removes the
   * client when the area's type changes). `forward_to_blender` has no context: the space is found
   * from the place each time (#space). */
  keys::Place place_;

  /** The node editor's space now; null when its region is gone or holds another editor. */
  const SpaceNode *space() const
  {
    const std::optional<keys::PlaceFound> found = place_found(place_);
    if (!found || found->area->spacetype != SPACE_NODE) {
      return nullptr;
    }
    return reinterpret_cast<const SpaceNode *>(found->area->spacedata.first());
  }
};

}  // namespace

/* -------------------------------------------------------------------- */
/** \name Self-check (development)
 * \{ */

static void check_line(const bool ok, const char *what)
{
  char dir[FILE_MAX], path[FILE_MAX];
  if (!BKE_appdir_folder_documents(dir)) {
    return;
  }
  BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes.log");
  if (FILE *f = BLI_fopen(path, "a")) {
    fprintf(f, "%s  selfcheck %s\n", ok ? "PASS" : "FAIL", what);
    fclose(f);
  }
}

/** A stroke across `link`'s middle, perpendicular to it, `half` units to each side. */
static Vector<float2> stroke_across(const bNodeLink &link, const float half)
{
  std::array<float2, NODE_LINK_RESOL + 1> points;
  space_node::node_link_bezier_points_evaluated(link, points);
  const int mid = int(points.size()) / 2;
  const float2 a = points[mid - 1], b = points[mid + 1];
  float2 dir = math::normalize(b - a);
  const float2 normal(-dir.y, dir.x);
  const float2 c = points[mid];
  return {c - half * normal, c - 0.3f * half * normal, c + 0.3f * half * normal, c + half * normal};
}

static void stroke_tools_check(bContext &C);

void self_check(bContext &C, ARegion &region)
{
  static Set<keys::Place> done;
  if (!done.add(region_place(region))) {
    return;
  }
  SpaceNode *snode = CTX_wm_space_node(&C);
  if (snode == nullptr || snode->edittree == nullptr) {
    check_line(false, "no node tree in the region");
    return;
  }
  bNodeTree &ntree = *snode->edittree;
  /* 1. The stroke's conversion: view -> region pixels (as `run_path_operator` writes `loc`) ->
   * view (as the operators read it), within half a pixel. */
  {
    const rctf &cur = region.v2d.cur;
    bool ok = true;
    for (const float2 p : {float2(cur.xmin, cur.ymin),
                           float2(BLI_rctf_cent_x(&cur), BLI_rctf_cent_y(&cur)),
                           float2(cur.xmax, cur.ymax)})
    {
      float2 px, back;
      ui::view2d_view_to_region_fl(&region.v2d, p.x, p.y, &px.x, &px.y);
      ui::view2d_region_to_view(&region.v2d, px.x, px.y, &back.x, &back.y);
      const float units_per_px = BLI_rctf_size_x(&cur) / std::max(1, int(region.winx));
      ok &= math::distance(p, back) <= 0.5f * units_per_px;
    }
    check_line(ok, "stroke conversion view -> region -> view within half a pixel");
  }
  /* 2. Routing in Select mode: node header and socket go to Blender; empty canvas doesn't; any
   * stroke mode never forwards. */
  {
    NodeGestures gestures(region);
    const ToolMode saved = tool_mode();
    tool_mode() = ToolMode::Select;
    bool node_ok = true, socket_ok = true;
    int nodes_checked = 0, sockets_checked = 0;
    rctf all;
    BLI_rctf_init_minmax(&all);
    for (bNode *node : ntree.all_nodes()) {
      const rctf &r = node->runtime->draw_bounds;
      BLI_rctf_do_minmax_v(&all, float2(r.xmin, r.ymin));
      BLI_rctf_do_minmax_v(&all, float2(r.xmax, r.ymax));
      if (node->is_frame()) {
        continue;
      }
      canvas::Touch t{};
      t.view = float2(BLI_rctf_cent_x(&r), r.ymax - 0.5f * NODE_DY);
      node_ok &= gestures.forward_to_blender(t);
      nodes_checked++;
      for (const bNodeSocket *socket : node->input_sockets()) {
        if (socket->is_visible()) {
          t.view = socket->runtime->location;
          socket_ok &= gestures.forward_to_blender(t);
          sockets_checked++;
        }
      }
    }
    canvas::Touch empty{};
    empty.view = float2(all.xmax + 50.0f * NODE_DY, all.ymax + 50.0f * NODE_DY);
    const bool empty_ok = !gestures.forward_to_blender(empty);
    /* A finger's reach (the host's v1.3): a touch 18 pt out from an output socket, on empty canvas
     * and where Blender's own pick finds no socket, reaches a socket within the reach; a touch on
     * a node's header reaches none. */
    bool reach_ok = true, header_reach_ok = true;
    int reach_checked = 0;
    {
      /* Pixels per unit and per point at the last draw. */
      const float2 scale = last_draw_scale();
      const float pt = scale.x > 0.0f ? scale.y / scale.x : 0.0f;
      const float reach_px = 22.0f * scale.y;
      for (bNode *node : ntree.all_nodes()) {
        if (node->is_frame() || node->is_reroute() || (node->flag & NODE_COLLAPSED) || pt <= 0.0f) {
          continue;
        }
        const rctf &r = node->runtime->draw_bounds;
        canvas::Touch t{};
        float2 at(0.0f);
        t.view = float2(BLI_rctf_cent_x(&r), r.ymax - 0.5f * NODE_DY);
        header_reach_ok &= !gestures.finger_reach(C, t, reach_px, at);
        for (const bNodeSocket *socket : node->output_sockets()) {
          if (!socket->is_visible()) {
            continue;
          }
          t.view = socket->runtime->location + float2(18.0f * pt, 0.0f);
          if (node_at(ntree, t.view) != nullptr ||
              space_node::node_find_indicated_socket(
                  *snode, region, t.view, eNodeSocketInOut(SOCK_IN | SOCK_OUT)) != nullptr)
          {
            /* Another node lies there, or Blender reaches the socket by itself at this zoom. */
            continue;
          }
          float2 touch_px;
          ui::view2d_view_to_region_fl(&region.v2d, t.view.x, t.view.y, &touch_px.x, &touch_px.y);
          reach_ok &= gestures.finger_reach(C, t, reach_px, at) &&
                      math::distance(at, touch_px) <= reach_px;
          reach_checked++;
        }
      }
    }
    tool_mode() = ToolMode::CutLinks;
    canvas::Touch on_node{};
    bool stroke_ok = true;
    for (bNode *node : ntree.all_nodes()) {
      on_node.view = float2(BLI_rctf_cent_x(&node->runtime->draw_bounds),
                            BLI_rctf_cent_y(&node->runtime->draw_bounds));
      stroke_ok &= !gestures.forward_to_blender(on_node);
    }
    tool_mode() = saved;
    char what[160];
    SNPRINTF(what, "routing: %d node headers forward", nodes_checked);
    check_line(node_ok && nodes_checked > 0, what);
    SNPRINTF(what, "routing: %d input sockets forward", sockets_checked);
    check_line(socket_ok && sockets_checked > 0, what);
    check_line(empty_ok, "routing: empty canvas does not forward (pans)");
    SNPRINTF(what,
             "routing: a finger 18 pt beside an output socket reaches a socket (%d places where "
             "Blender's own pick does not)",
             reach_checked);
    check_line(reach_ok, what);
    check_line(header_reach_ok, "routing: a finger on a node's header reaches no socket");
    check_line(stroke_ok, "routing: a stroke mode never forwards");
  }
  /* For the device test's scripted drags (the canvas host's `canvas_drag`): every visible socket's
   * place in the editor's 2D space, "socket <node name> <in|out> <index> <x> <y>". Python can't read
   * these runtime positions. */
  {
    char dir[FILE_MAX], path[FILE_MAX];
    if (BKE_appdir_folder_documents(dir)) {
      BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes_sockets.txt");
      if (FILE *f = BLI_fopen(path, "w")) {
        for (const bNode *node : ntree.all_nodes()) {
          for (const bNodeSocket *socket : node->input_sockets()) {
            if (socket->is_visible()) {
              fprintf(f, "socket %s in %d %.3f %.3f\n", node->name, socket->index(),
                      socket->runtime->location.x, socket->runtime->location.y);
            }
          }
          for (const bNodeSocket *socket : node->output_sockets()) {
            if (socket->is_visible()) {
              fprintf(f, "socket %s out %d %.3f %.3f\n", node->name, socket->index(),
                      socket->runtime->location.x, socket->runtime->location.y);
            }
          }
          const rctf &r = node->runtime->draw_bounds;
          fprintf(f, "node %s %.3f %.3f %.3f %.3f\n", node->name, r.xmin, r.ymin, r.xmax, r.ymax);
        }
        fclose(f);
      }
    }
  }
  /* 3. The stroke tools' effect, on the test tree only: operators run in Blender's main loop
   * (never inside the draw), with this region's window, area and region as the context. */
  if (!STREQ(ntree.id.name + 2, "SharitCheck")) {
    check_line(true, "stroke tools: skipped (not the SharitCheck tree)");
    return;
  }
  /* Through the door, in this region (found again when it runs; gone, the check is dropped). */
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  if (!find_region(&region, &win, &area)) {
    check_line(false, "stroke tools: the region went away before the check ran");
    return;
  }
  door::run(door::Where::region_of(win, area, &region),
            [](bContext *C) { stroke_tools_check(*C); });
}

static void stroke_tools_check(bContext &C)
{
  SpaceNode *snode = CTX_wm_space_node(&C);
  if (snode == nullptr || snode->edittree == nullptr) {
    check_line(false, "stroke tools: no node tree");
    return;
  }
  bNodeTree &ntree = *snode->edittree;
  ntree.ensure_topology_cache();
  auto first_visible_link = [&]() -> bNodeLink * {
    for (bNodeLink *link : ntree.all_links()) {
      if (link->fromsock->is_visible() && link->tosock->is_visible() &&
          !(link->flag & NODE_LINK_MUTED))
      {
        return link;
      }
    }
    return nullptr;
  };
  const float half = 1.0f * NODE_DY;
  /* Mute first (the link stays), then reroute (adds a node on it), then cut. */
  if (bNodeLink *link = first_visible_link()) {
    const bNodeSocket *to = link->tosock;
    run_path_operator(C, "NODE_OT_links_mute", stroke_across(*link, half));
    ntree.ensure_topology_cache();
    bool muted = false;
    for (const bNodeLink *l : ntree.all_links()) {
      muted |= l->tosock == to && (l->flag & NODE_LINK_MUTED);
    }
    check_line(muted, "Mute Links stroke mutes the crossed link");
    /* Unmute again (the same stroke toggles), for the next steps. */
    for (bNodeLink *l : ntree.all_links()) {
      if (l->tosock == to) {
        run_path_operator(C, "NODE_OT_links_mute", stroke_across(*l, half));
        break;
      }
    }
    ntree.ensure_topology_cache();
  }
  else {
    check_line(false, "the test tree has a visible link");
  }
  if (bNodeLink *link = first_visible_link()) {
    const int reroutes_before = int(std::count_if(ntree.all_nodes().begin(),
                                                  ntree.all_nodes().end(),
                                                  [](const bNode *n) { return n->is_reroute(); }));
    run_path_operator(C, "NODE_OT_add_reroute", stroke_across(*link, half));
    ntree.ensure_topology_cache();
    const int reroutes_after = int(std::count_if(ntree.all_nodes().begin(),
                                                 ntree.all_nodes().end(),
                                                 [](const bNode *n) { return n->is_reroute(); }));
    check_line(reroutes_after == reroutes_before + 1, "Add Reroute stroke adds one reroute");
  }
  if (bNodeLink *link = first_visible_link()) {
    const int links_before = int(ntree.all_links().size());
    run_path_operator(C, "NODE_OT_links_cut", stroke_across(*link, half));
    ntree.ensure_topology_cache();
    const int links_after = int(ntree.all_links().size());
    char what[160];
    SNPRINTF(what, "Cut Links stroke removes exactly one link (%d -> %d)", links_before, links_after);
    check_line(links_after == links_before - 1, what);
  }
}

/** \} */

std::unique_ptr<canvas::GestureHandler> make_gestures(const ARegion &region)
{
  return std::make_unique<NodeGestures>(region);
}

}  // namespace blender::ed::sharit::node

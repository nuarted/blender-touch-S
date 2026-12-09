/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the native node layout (see `sharit_node_layout.hh`).
 *
 * It follows Blender's `node_update_nodetree` (space_node/node_draw.cc) step by step, with the same
 * integer cursor and the same margins, so that where a row has the same height the result is the
 * same to the pixel: `node_update_basis` (declaration order with panels, or outputs / buttons /
 * inputs), `node_update_collapsed`, `reroute_node_prepare_for_draw` and
 * `calc_node_frame_dimensions`. The one difference: a row's height comes from its kind
 * (`socket_row_height`, `BodyHeightFn`) and not from laying out its buttons.
 *
 * When Blender changes those functions, the layout check (`layout_check`, and the parity run over
 * every node type) shows it: keep this file in step with them.
 */

#include "sharit_node_layout.hh"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>

#include "BLI_array.hh"
#include "BLI_fileops.hh"
#include "BLI_map.hh"
#include "BLI_math_base_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_path_utils.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"
#include "BLI_string_ref.hh"
#include "BLI_vector.hh"

#include "BKE_appdir.hh"
#include "BKE_context.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"

#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "NOD_geometry_nodes_gizmos.hh"
#include "NOD_node_declaration.hh"
#include "NOD_socket_declarations.hh"

#include "RNA_types.hh"

#include "ED_node.hh"

#include "UI_interface.hh"

#include "../../space_node/node_intern.hh" /* NODE_DY, NODE_DYS, NODE_ITEM_SPACING_Y, NODE_WIDTH. */
#include "sharit_node_intern.hh" /* The lines over a node (the frames make room for them). */

namespace blender::ed::sharit::node {

using namespace blender::ed::space_node;

/* `node_draw.cc`'s own (not in a header). */
#define SHARIT_NODE_ZONE_PADDING UI_UNIT_X

static BodyHeightFn &body_height_fn()
{
  static BodyHeightFn fn;
  return fn;
}

void layout_body_height_fn_set(BodyHeightFn fn)
{
  body_height_fn() = std::move(fn);
}

static InputHeightFn &input_height_fn()
{
  static InputHeightFn fn;
  return fn;
}

void layout_input_height_fn_set(InputHeightFn fn)
{
  input_height_fn() = std::move(fn);
}

int layout_item_index(const bNode &node, const nodes::LayoutDeclaration &layout_decl)
{
  if (layout_decl.is_default || node.declaration() == nullptr) {
    return -1;
  }
  int index = 0;
  for (const nodes::ItemDeclarationPtr &item : node.declaration()->all_items) {
    if (item.get() == &layout_decl) {
      return index;
    }
    if (const auto *other = dynamic_cast<const nodes::LayoutDeclaration *>(item.get())) {
      index += !other->is_default;
    }
  }
  return -1;
}

/* -------------------------------------------------------------------- */
/** \name Row heights
 * \{ */

/** A node's buttons, or one layout item of its declaration. */
static int body_height(const bNode &node,
                       const nodes::LayoutDeclaration *layout_decl,
                       const int top_y,
                       LayoutReport &report)
{
  if (body_height_fn()) {
    const float width = NODE_WIDTH(node) - NODE_DY;
    if (const std::optional<float> height = body_height_fn()(node, layout_decl, width)) {
      const int rows_height = int(std::ceil(*height));
      if (rows_height > 0) {
        /* As Blender places its buttons: half a row in from the node's left edge. */
        const float2 loc = math::round(node_to_view(node.location));
        report.bodies.append({node.identifier,
                              layout_decl ? layout_item_index(node, *layout_decl) : -1,
                              loc.x + NODE_DYS,
                              float(top_y),
                              width,
                              float(rows_height)});
      }
      return rows_height;
    }
  }
  report.unknown_bodies++;
  return NODE_DY;
}

/**
 * Rows a node type lays out itself (`SocketDeclaration::custom_draw_fn`), each read from its
 * function in Blender's node files:
 * - the "extend" socket at the end of an item list (an Add button): one row;
 * - the input nodes, whose output row is the value's editor: one row (Value, Integer, Boolean,
 *   Menu, Material, Object, Collection, Image, Font), three fields (Vector, Integer Vector,
 *   Rotation), the color picker over the color's swatch (RGB / Color), the text box (String).
 * None for a custom row that is Blender's standard one with something beside it.
 */
static std::optional<int> custom_socket_row_height(const bNode &node, const bNodeSocket &sock)
{
  const int unit = NODE_DY;
  if (sock.typeinfo->type == SOCK_CUSTOM) {
    /* `draw_extend_socket_fn`. */
    return unit;
  }
  if (sock.in_out != SOCK_OUT) {
    return std::nullopt;
  }
  const StringRef idname = node.idname;
  if (ELEM(idname, "FunctionNodeInputVector", "FunctionNodeInputIntVector", "FunctionNodeInputRotation"))
  {
    return 3 * unit;
  }
  if (ELEM(idname, "FunctionNodeInputColor", "ShaderNodeRGB", "CompositorNodeRGB")) {
    /* `template_color_picker` (an aligned column): the wheel with its value bar beside it, or a
     * square with a bar under it after a separator; then the swatch, in a column with spacing. */
    const int wheel = 5 * U.widget_unit;
    const bool square = ELEM(
        U.color_picker_type, USER_CP_SQUARE_SV, USER_CP_SQUARE_HS, USER_CP_SQUARE_HV);
    const int picker = square ? wheel + int(6.0f * UI_SCALE_FAC) + int(18 * UI_SCALE_FAC) : wheel;
    return picker + ui::style_get_dpi()->buttonspacey + unit;
  }
  if (idname == "FunctionNodeInputString") {
    if (const NodeInputString *storage = static_cast<const NodeInputString *>(node.storage)) {
      return ui::textbox_but_height(storage->textbox_state);
    }
    return unit;
  }
  if (ELEM(idname,
           "ShaderNodeValue",
           "FunctionNodeInputInt",
           "FunctionNodeInputBool",
           "FunctionNodeInputMenu",
           "GeometryNodeInputMaterial",
           "GeometryNodeInputObject",
           "GeometryNodeInputCollection",
           "GeometryNodeInputImage",
           "GeometryNodeInputFont"))
  {
    return unit;
  }
  return std::nullopt;
}

/**
 * The height of what Blender's `std_node_socket_draw` (drawnode.cc) lays out for a socket row:
 * one row, except a vector, integer vector or rotation input that shows its value (a label row
 * over one field per component) and a direction (the 3 x 3 unit ball).
 */
static int socket_row_height(const bNodeTree &ntree,
                             const bNode &node,
                             const bNodeSocket &sock,
                             const char *panel_label,
                             LayoutReport & /*report*/)
{
  const int unit = NODE_DY;
  const nodes::SocketDeclaration *socket_decl = sock.runtime->declaration;
  if (socket_decl && socket_decl->custom_draw_fn) {
    if (const std::optional<int> height = custom_socket_row_height(node, sock)) {
      return *height;
    }
    /* A viewer's or an Index Switch's input: Blender's standard row with a value from the log or
     * the item's name beside it, the standard row's height. */
  }
  const StringRef label = node_socket_get_label(&sock, panel_label);
  const bool optional_label = (socket_decl && socket_decl->optional_label) || label.is_empty();
  const bool has_gizmo = ntree.runtime->gizmo_propagation ?
                             ntree.runtime->gizmo_propagation->gizmo_endpoint_sockets.contains(
                                 &sock) :
                             false;
  if (has_gizmo) {
    if (sock.in_out == SOCK_OUT && node.is_group_input()) {
      return unit;
    }
    if (sock.in_out == SOCK_IN && sock.index() == 0 && nodes::gizmos::is_builtin_gizmo_node(node))
    {
      return unit;
    }
  }
  if ((sock.in_out == SOCK_OUT) || (sock.flag & SOCK_HIDE_VALUE) || sock.is_logically_linked()) {
    return unit;
  }
  if (ntree.type == NTREE_GEOMETRY &&
      ELEM(sock.display_shape, SOCK_DISPLAY_SHAPE_LIST, SOCK_DISPLAY_SHAPE_VOLUME_GRID))
  {
    return unit;
  }
  /* A column of a label row (empty without a label or a gizmo pin, but still an item of the
   * column) and the value's fields, one under the other. */
  const int column_space = ui::style_get_dpi()->buttonspacey;
  const auto label_and_fields = [&](const int fields) {
    const bool label_row = !optional_label || has_gizmo;
    return (label_row ? unit : 0) + column_space + fields * unit;
  };
  switch (sock.typeinfo->type) {
    case SOCK_VECTOR: {
      if (socket_decl && socket_decl->compact) {
        return unit;
      }
      if (sock.typeinfo->subtype == PROP_DIRECTION) {
        return 3 * unit;
      }
      const int dimensions = sock.default_value_typed<bNodeSocketValueVector>()->dimensions;
      return label_and_fields(std::clamp(dimensions, 2, 4));
    }
    case SOCK_INT_VECTOR: {
      if (socket_decl && socket_decl->compact) {
        return unit;
      }
      const int dimensions = sock.default_value_typed<bNodeSocketValueIntVector>()->dimensions;
      return label_and_fields(std::clamp(dimensions, 2, 3));
    }
    case SOCK_ROTATION:
      return label_and_fields(3);
    default:
      return unit;
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The flat item list (as `make_flat_node_items`)
 * \{ */

enum class ItemType : int8_t {
  Socket = 0,
  Separator,
  Layout,
  PanelHeader,
  PanelContentBegin,
  PanelContentEnd,
};

struct FlatItem {
  ItemType type;
  /** A socket row's sockets; a panel header's optional input: their indices among the node's
   * inputs and outputs, -1 for none (F2: indices, not pointers, though the items live for one
   * pass). */
  int input = -1;
  int output = -1;
  /** A socket row's parent panel; a panel item's own panel. */
  const nodes::PanelDeclaration *panel_decl = nullptr;
  const nodes::LayoutDeclaration *layout_decl = nullptr;
};

static bool is_node_panels_supported(const bNode &node)
{
  return node.declaration() && node.declaration()->use_custom_socket_order;
}

static void potentially_visible_panels_recursive(const bNode &node,
                                                 const nodes::PanelDeclaration &panel_decl,
                                                 MutableSpan<bool> r_result)
{
  bool potentially_visible = false;
  for (const nodes::ItemDeclaration *item_decl : panel_decl.items) {
    if (const auto *socket_decl = dynamic_cast<const nodes::SocketDeclaration *>(item_decl)) {
      potentially_visible |= node.socket_by_decl(*socket_decl).is_visible();
    }
    else if (const auto *sub_panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl))
    {
      potentially_visible_panels_recursive(node, *sub_panel_decl, r_result);
      potentially_visible |= r_result[sub_panel_decl->index];
    }
  }
  r_result[panel_decl.index] = potentially_visible;
}

static void visible_panels_recursive(const bNode &node,
                                     const nodes::PanelDeclaration &panel_decl,
                                     const Span<bool> potentially_visible,
                                     MutableSpan<bool> r_result)
{
  if (!potentially_visible[panel_decl.index]) {
    return;
  }
  r_result[panel_decl.index] = true;
  if (node.panel_states_array[panel_decl.index].is_collapsed()) {
    return;
  }
  for (const nodes::ItemDeclaration *item_decl : panel_decl.items) {
    if (const auto *sub_panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
      visible_panels_recursive(node, *sub_panel_decl, potentially_visible, r_result);
    }
  }
}

/** A panel shows when its parents show and are open and it holds a visible socket. */
static void determine_visible_panels(const bNode &node, MutableSpan<bool> r_visible)
{
  Array<bool> potentially_visible(r_visible.size(), false);
  for (const nodes::ItemDeclaration *item_decl : node.declaration()->root_items) {
    if (const auto *panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
      potentially_visible_panels_recursive(node, *panel_decl, potentially_visible);
    }
  }
  for (const nodes::ItemDeclaration *item_decl : node.declaration()->root_items) {
    if (const auto *panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
      visible_panels_recursive(node, *panel_decl, potentially_visible, r_visible);
    }
  }
}

static void add_socket_item(bNode &node,
                            const nodes::SocketDeclaration &socket_decl,
                            const nodes::PanelDeclaration *panel_decl,
                            const nodes::SocketDeclaration *prev_socket_decl,
                            Vector<FlatItem> &r_items)
{
  bNodeSocket &socket = node.socket_by_decl(socket_decl);
  if (!socket.is_visible()) {
    return;
  }
  if (socket_decl.align_with_previous_socket) {
    if (!prev_socket_decl || !node.socket_by_decl(*prev_socket_decl).is_visible()) {
      r_items.append({ItemType::Socket});
    }
  }
  else {
    r_items.append({ItemType::Socket});
  }
  FlatItem &item = r_items.last();
  if (socket_decl.in_out == SOCK_IN) {
    item.input = socket.index();
  }
  else {
    item.output = socket.index();
  }
  item.panel_decl = panel_decl;
}

static void add_panel_items(bNode &node,
                            const nodes::PanelDeclaration &panel_decl,
                            Span<bool> panel_visibility,
                            Vector<FlatItem> &r_items);

/** One item of the root or of a panel; returns the socket declaration it was, if any. */
static const nodes::SocketDeclaration *add_item(bNode &node,
                                                const nodes::ItemDeclaration *item_decl,
                                                const nodes::PanelDeclaration *parent_panel,
                                                const nodes::SocketDeclaration *prev_socket_decl,
                                                const Span<bool> panel_visibility,
                                                Vector<FlatItem> &r_items)
{
  if (const auto *socket_decl = dynamic_cast<const nodes::SocketDeclaration *>(item_decl)) {
    add_socket_item(node, *socket_decl, parent_panel, prev_socket_decl, r_items);
    return socket_decl;
  }
  if (const auto *panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
    add_panel_items(node, *panel_decl, panel_visibility, r_items);
  }
  else if (dynamic_cast<const nodes::SeparatorDeclaration *>(item_decl)) {
    r_items.append({ItemType::Separator});
  }
  else if (const auto *layout_decl = dynamic_cast<const nodes::LayoutDeclaration *>(item_decl)) {
    if (node.flag & NODE_OPTIONS) {
      FlatItem item{ItemType::Layout};
      item.layout_decl = layout_decl;
      r_items.append(item);
    }
  }
  return nullptr;
}

static void add_panel_items(bNode &node,
                            const nodes::PanelDeclaration &panel_decl,
                            const Span<bool> panel_visibility,
                            Vector<FlatItem> &r_items)
{
  if (!panel_visibility[panel_decl.index]) {
    return;
  }
  FlatItem header{ItemType::PanelHeader};
  header.panel_decl = &panel_decl;
  const nodes::SocketDeclaration *panel_input_decl = panel_decl.panel_input_decl();
  if (panel_input_decl) {
    header.input = node.socket_by_decl(*panel_input_decl).index();
  }
  r_items.append(header);
  if (node.panel_states_array[panel_decl.index].is_collapsed()) {
    return;
  }
  FlatItem begin{ItemType::PanelContentBegin};
  begin.panel_decl = &panel_decl;
  r_items.append(begin);
  const nodes::SocketDeclaration *prev_socket_decl = nullptr;
  for (const nodes::ItemDeclaration *item_decl : panel_decl.items) {
    if (item_decl == panel_input_decl) {
      continue;
    }
    prev_socket_decl = add_item(
        node, item_decl, &panel_decl, prev_socket_decl, panel_visibility, r_items);
  }
  FlatItem end{ItemType::PanelContentEnd};
  end.panel_decl = &panel_decl;
  r_items.append(end);
}

static Vector<FlatItem> make_flat_items(bNode &node)
{
  Array<bool> panel_visibility(node.num_panel_states, false);
  determine_visible_panels(node, panel_visibility);
  Vector<FlatItem> items;
  const nodes::SocketDeclaration *prev_socket_decl = nullptr;
  for (const nodes::ItemDeclaration *item_decl : node.declaration()->root_items) {
    prev_socket_decl = add_item(node, item_decl, nullptr, prev_socket_decl, panel_visibility, items);
  }
  return items;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Margins (Blender's tables, in tenths of a widget unit: `NODE_ITEM_SPACING_Y`)
 * \{ */

/** `get_margin_from_top`, by the first item's type. */
static float margin_from_top(const ItemType first)
{
  switch (first) {
    case ItemType::Socket:
      return 2 * NODE_ITEM_SPACING_Y;
    case ItemType::Separator:
      return NODE_ITEM_SPACING_Y / 2;
    case ItemType::Layout:
      return 3 * NODE_ITEM_SPACING_Y;
    case ItemType::PanelHeader:
      return 4 * NODE_ITEM_SPACING_Y;
    case ItemType::PanelContentBegin:
    case ItemType::PanelContentEnd:
      break;
  }
  return 0;
}

/** `get_margin_to_bottom`, by the last item's type. */
static float margin_to_bottom(const ItemType last)
{
  switch (last) {
    case ItemType::Socket:
      return 2 * NODE_ITEM_SPACING_Y;
    case ItemType::Separator:
      return NODE_ITEM_SPACING_Y;
    case ItemType::Layout:
      return 5 * NODE_ITEM_SPACING_Y;
    case ItemType::PanelHeader:
      return 4 * NODE_ITEM_SPACING_Y;
    case ItemType::PanelContentBegin:
      break;
    case ItemType::PanelContentEnd:
      return 1 * NODE_ITEM_SPACING_Y;
  }
  return 0;
}

/** `get_margin_between_elements`: rows by the previous item's type, columns by the next one's
 * (Socket, Separator, Layout, PanelHeader, PanelContentBegin, PanelContentEnd). */
static float margin_between(const ItemType prev, const ItemType next)
{
  static const int8_t table[6][6] = {
      /* Socket */ {1, 0, 2, 3, 0, 2},
      /* Separator */ {2, 1, 1, 1, 0, 1},
      /* Layout */ {2, 0, 1, 3, 0, 2},
      /* PanelHeader */ {4, 3, 3, 5, 3, 3},
      /* PanelContentBegin */ {2, 1, 2, 3, 0, 1},
      /* PanelContentEnd */ {1, 1, 1, 3, 0, 0},
  };
  return table[int(prev)][int(next)] * NODE_ITEM_SPACING_Y;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name One node (as `node_update_basis` and what it calls)
 * \{ */

/** As `node_update_basis_socket`: the row's sockets get their places, the cursor moves down by
 * the row's height (at least one unit). */
static bool layout_socket_row(const bNodeTree &ntree,
                              const bNode &node,
                              const char *panel_label,
                              bNodeSocket *input_socket,
                              bNodeSocket *output_socket,
                              const int &locx,
                              int &locy,
                              LayoutReport &report)
{
  if ((!input_socket || !input_socket->is_visible()) &&
      (!output_socket || !output_socket->is_visible()))
  {
    return false;
  }
  const int topy = locy;
  /* Half the extra height of a multi-input socket above the row, half below. */
  const bool is_multi_input = (input_socket ? (input_socket->flag & SOCK_MULTI_INPUT) != 0 : false);
  const float multi_input_socket_offset = is_multi_input ?
                                              std::max(input_socket->runtime->total_inputs - 2,
                                                       0) *
                                                  NODE_MULTI_INPUT_LINK_GAP :
                                              0.0f;
  locy -= multi_input_socket_offset * 0.5f;

  /* Blender lays out the input's row when there is one, else the output's. */
  int row_height = socket_row_height(
      ntree, node, input_socket ? *input_socket : *output_socket, panel_label, report);
  /* An input that shows its value: the native row's height once it is measured, and the row
   * among the node's button areas (the canvas shows the row there, live or as its picture). */
  if (input_socket && input_height_fn()) {
    const float width = NODE_WIDTH(node) - NODE_DY;
    if (const std::optional<float> height = input_height_fn()(node, *input_socket, width)) {
      const int rows_height = int(std::ceil(*height));
      if (rows_height > 0) {
        row_height = std::max(rows_height, int(NODE_DY));
        report.bodies.append({node.identifier,
                              input_layout_index(input_socket->index()),
                              float(locx) + NODE_DYS,
                              float(locy),
                              width,
                              float(rows_height)});
      }
    }
  }

  if (input_socket) {
    input_socket->runtime->location = float2(round(locx), round(locy - NODE_DYS));
  }
  if (output_socket) {
    output_socket->runtime->location = float2(round(locx + NODE_WIDTH(node)),
                                              round(locy - NODE_DYS));
  }
  int buty = locy - row_height;
  buty = min_ii(buty, topy - NODE_DY);
  locy = buty - multi_input_socket_offset * 0.5;
  return true;
}

static void mark_sockets_collapsed_recursive(bNode &node,
                                             const int node_left_x,
                                             const nodes::PanelDeclaration &visible_panel_decl,
                                             const nodes::PanelDeclaration &panel_decl)
{
  const bke::bNodePanelRuntime &visible_panel_runtime =
      node.runtime->panels[visible_panel_decl.index];
  if (!visible_panel_runtime.header_center_y.has_value()) {
    return;
  }
  for (const nodes::ItemDeclaration *item_decl : panel_decl.items) {
    if (const auto *socket_decl = dynamic_cast<const nodes::SocketDeclaration *>(item_decl)) {
      bNodeSocket &socket = node.socket_by_decl(*socket_decl);
      const int socket_x = socket.in_out == SOCK_IN ? node_left_x : node_left_x + NODE_WIDTH(node);
      socket.runtime->location = math::round(
          float2(socket_x, *visible_panel_runtime.header_center_y));
      socket.flag |= SOCK_PANEL_COLLAPSED;
    }
    else if (const auto *sub_panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl))
    {
      mark_sockets_collapsed_recursive(node, node_left_x, visible_panel_decl, *sub_panel_decl);
    }
  }
}

static void update_collapsed_sockets_recursive(bNode &node,
                                               const int node_left_x,
                                               const nodes::PanelDeclaration &panel_decl)
{
  if (node.panel_states_array[panel_decl.index].is_collapsed()) {
    mark_sockets_collapsed_recursive(node, node_left_x, panel_decl, panel_decl);
    return;
  }
  for (const nodes::ItemDeclaration *item_decl : panel_decl.items) {
    if (const auto *sub_panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
      update_collapsed_sockets_recursive(node, node_left_x, *sub_panel_decl);
    }
  }
}

/** As `node_update_basis_from_declaration`. */
static void layout_from_declaration(const bNodeTree &ntree,
                                    bNode &node,
                                    const int locx,
                                    int &locy,
                                    LayoutReport &report)
{
  for (bke::bNodePanelRuntime &panel_runtime : node.runtime->panels) {
    panel_runtime.header_center_y.reset();
    panel_runtime.content_extent.reset();
    panel_runtime.input_socket = nullptr;
  }
  for (bNodeSocket *socket : node.input_sockets()) {
    socket->flag &= ~SOCK_PANEL_COLLAPSED;
  }
  for (bNodeSocket *socket : node.output_sockets()) {
    socket->flag &= ~SOCK_PANEL_COLLAPSED;
  }

  const Vector<FlatItem> items = make_flat_items(node);
  if (items.is_empty()) {
    /* `get_margin_empty`. */
    const float margin = NODE_DYS;
    locy -= margin;
    return;
  }

  for (const int item_i : items.index_range()) {
    const FlatItem &item = items[item_i];
    const float margin = item_i == 0 ? margin_from_top(item.type) :
                                       margin_between(items[item_i - 1].type, item.type);
    locy -= margin;

    switch (item.type) {
      case ItemType::Socket: {
        const char *parent_label = item.panel_decl ? item.panel_decl->name.c_str() : "";
        layout_socket_row(ntree,
                          node,
                          parent_label,
                          item.input >= 0 ? &node.input_socket(item.input) : nullptr,
                          item.output >= 0 ? &node.output_socket(item.output) : nullptr,
                          locx,
                          locy,
                          report);
        break;
      }
      case ItemType::Layout:
        locy = locy - body_height(node, item.layout_decl, locy, report);
        break;
      case ItemType::Separator:
        /* A line in the margin: no height of its own. */
        break;
      case ItemType::PanelHeader: {
        bke::bNodePanelRuntime &panel_runtime = node.runtime->panels[item.panel_decl->index];
        const float panel_header_height = NODE_DYS;
        locy -= panel_header_height / 2;
        panel_runtime.header_center_y = locy;
        locy -= panel_header_height / 2;
        if (item.input >= 0) {
          bNodeSocket &input = node.input_socket(item.input);
          panel_runtime.input_socket = &input;
          input.runtime->location = float2(locx, *panel_runtime.header_center_y);
        }
        break;
      }
      case ItemType::PanelContentBegin: {
        bke::bNodePanelRuntime &panel_runtime = node.runtime->panels[item.panel_decl->index];
        panel_runtime.content_extent.emplace();
        panel_runtime.content_extent->max_y = locy;
        break;
      }
      case ItemType::PanelContentEnd: {
        bke::bNodePanelRuntime &panel_runtime = node.runtime->panels[item.panel_decl->index];
        panel_runtime.content_extent->min_y = locy;
        break;
      }
    }
  }

  const float bottom_margin = margin_to_bottom(items.last().type);
  locy -= bottom_margin;

  /* `update_collapsed_sockets`. */
  for (const nodes::ItemDeclaration *item_decl : node.declaration()->root_items) {
    if (const auto *panel_decl = dynamic_cast<const nodes::PanelDeclaration *>(item_decl)) {
      update_collapsed_sockets_recursive(node, locx, *panel_decl);
    }
  }

  /* `tag_final_panel`: the innermost panel that runs to the node's end fills the rest of it. */
  const FlatItem *final_panel = nullptr;
  for (int item_i = items.size() - 1; item_i >= 0; item_i--) {
    if (items[item_i].type != ItemType::PanelContentEnd) {
      break;
    }
    final_panel = &items[item_i];
  }
  if (final_panel) {
    node.runtime->panels[final_panel->panel_decl->index].content_extent->fill_node_end = true;
  }
}

/** As `node_update_basis_from_socket_lists`: outputs, the buttons, inputs. */
static void layout_from_socket_lists(const bNodeTree &ntree,
                                     bNode &node,
                                     const int locx,
                                     int &locy,
                                     LayoutReport &report)
{
  locy -= NODE_ITEM_SPACING_Y * 2;

  bool add_output_space = false;
  for (bNodeSocket *socket : node.output_sockets()) {
    socket->flag &= ~SOCK_PANEL_COLLAPSED;
    if (socket->is_visible() && add_output_space) {
      locy -= NODE_ITEM_SPACING_Y;
    }
    if (layout_socket_row(ntree, node, nullptr, nullptr, socket, locx, locy, report)) {
      add_output_space = true;
    }
  }

  /* `node_update_basis_buttons`. */
  const bool add_button_space = node.typeinfo->draw_buttons && (node.flag & NODE_OPTIONS);
  if (add_button_space) {
    locy -= NODE_DYS / 4;
    const int buty = locy - body_height(node, nullptr, locy, report);
    locy = buty - NODE_DYS / 4;
  }

  bool add_input_space = false;
  const bool add_before_first_input = add_output_space && !add_button_space;
  for (bNodeSocket *socket : node.input_sockets()) {
    socket->flag &= ~SOCK_PANEL_COLLAPSED;
    if (socket->is_visible() && (add_input_space || add_before_first_input)) {
      locy -= NODE_ITEM_SPACING_Y;
    }
    if (layout_socket_row(ntree, node, nullptr, socket, nullptr, locx, locy, report)) {
      add_input_space = true;
    }
  }

  if (add_output_space || add_input_space || add_button_space) {
    locy -= NODE_ITEM_SPACING_Y * 2;
  }
}

/** As `node_update_basis`. */
static void layout_basis(const bNodeTree &ntree, bNode &node, LayoutReport &report)
{
  /* The origin is rounded: text is pixel-aligned. */
  const float2 loc = math::round(node_to_view(node.location));
  int dy = loc.y;
  /* Header. */
  dy -= NODE_DY;

  if (is_node_panels_supported(node)) {
    layout_from_declaration(ntree, node, loc.x, dy, report);
  }
  else {
    layout_from_socket_lists(ntree, node, loc.x, dy, report);
  }

  node.runtime->draw_bounds.xmin = loc.x;
  node.runtime->draw_bounds.xmax = loc.x + NODE_WIDTH(node);
  node.runtime->draw_bounds.ymax = loc.y;
  node.runtime->draw_bounds.ymin = min_ff(dy, loc.y - 2 * NODE_DY);
}

/** As `node_update_collapsed`. */
static void layout_collapsed(bNode &node)
{
  int totin = 0, totout = 0;
  const float2 loc = math::round(node_to_view(node.location));
  for (const bNodeSocket *socket : node.input_sockets()) {
    if (socket->is_visible()) {
      totin++;
    }
  }
  for (const bNodeSocket *socket : node.output_sockets()) {
    if (socket->is_visible()) {
      totout++;
    }
  }

  const float dy = NODE_DY * 0.5f;
  const float height = dy * std::max({totin, totout, 2}) + BASIS_RAD * 2.0f;
  /* Keeps the title where it is on an open node. */
  const float offset = NODE_DY * -0.5f;

  node.runtime->draw_bounds.xmin = loc.x;
  node.runtime->draw_bounds.xmax = loc.x + NODE_WIDTH(node);
  node.runtime->draw_bounds.ymax = loc.y + height * 0.5f + offset;
  node.runtime->draw_bounds.ymin = loc.y - height * 0.5f + offset;

  {
    const float x = node.runtime->draw_bounds.xmax;
    float y = loc.y + dy * float(totout - 1) * 0.5f + offset;
    for (bNodeSocket *socket : node.output_sockets()) {
      if (socket->is_visible()) {
        socket->runtime->location = {x, y};
        y -= dy;
      }
    }
  }
  {
    const float x = node.runtime->draw_bounds.xmin;
    float y = loc.y + dy * float(totin - 1) * 0.5f + offset;
    for (bNodeSocket *socket : node.input_sockets()) {
      if (socket->is_visible()) {
        socket->runtime->location = {x, y};
        y -= dy;
      }
    }
  }
}

/** As `reroute_node_prepare_for_draw`. */
static void layout_reroute(bNode &node)
{
  const float2 loc = node_to_view(node.location);
  node.input_socket(0).runtime->location = loc;
  node.output_socket(0).runtime->location = loc;

  const float radius = NODE_SOCKSIZE;
  node.width = radius * 2;
  node.runtime->draw_bounds.xmin = loc.x - radius;
  node.runtime->draw_bounds.xmax = loc.x + radius;
  node.runtime->draw_bounds.ymax = loc.y + radius;
  node.runtime->draw_bounds.ymin = loc.y - radius;
}

/** A comment node's height is its text's (markdown, wrapped to the node's width): not native yet.
 * Its bounds stay as they are; one that never had any gets a title's height. */
static void layout_comment(bNode &node)
{
  if (!BLI_rctf_is_empty(&node.runtime->draw_bounds)) {
    return;
  }
  const float2 loc = node_to_view(node.location);
  node.runtime->draw_bounds.xmin = loc.x;
  node.runtime->draw_bounds.xmax = loc.x + NODE_WIDTH(node);
  node.runtime->draw_bounds.ymin = loc.y - NODE_DY;
  node.runtime->draw_bounds.ymax = loc.y;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Frames (as `calc_node_frame_dimensions`)
 * \{ */

struct FrameMargins {
  float margin = 0;
  float margin_top = 0;
};

/** As `frame_node_layout`: the sides and bottom are one and a half units; the top makes room for
 * the label. */
static FrameMargins frame_margins(const bNode &frame_node)
{
  const NodeFrame *frame_data = static_cast<const NodeFrame *>(frame_node.storage);
  FrameMargins margins;
  margins.margin = 1.5f * U.widget_unit;
  if (frame_node.label[0] != '\0') {
    const float label_height = frame_data->label_size * UI_SCALE_FAC;
    const float room_for_label = 1.5f * label_height + 0.2f * margins.margin;
    margins.margin_top = std::max(margins.margin, room_for_label);
  }
  else {
    margins.margin_top = margins.margin;
  }
  return margins;
}

static rctf frame_dimensions(bNode &node)
{
  if (!node.is_frame()) {
    rctf node_bounds = node.runtime->draw_bounds;
    /* A zone's input and output nodes are padded, and a node with lines over it (its execution
     * time, its named attributes: none while the editor's overlays are off) by their height. */
    float zone_padding = 0;
    if (bke::zone_type_by_node_type(node.type_legacy) != nullptr) {
      zone_padding = SHARIT_NODE_ZONE_PADDING;
    }
    const float extra_row_padding = float(node_extra_info(node).size()) * extra_info_row_height();
    node_bounds.ymax += std::max(zone_padding, extra_row_padding);
    node_bounds.ymin -= zone_padding;
    return node_bounds;
  }

  NodeFrame *data = static_cast<NodeFrame *>(node.storage);
  const FrameMargins margins = frame_margins(node);

  rctf rect;
  node_to_updated_rect(node, rect);

  /* A frame is resized by hand only when it doesn't shrink to its children or has none. */
  data->flag |= NODE_FRAME_RESIZEABLE;
  bool bbinit = (data->flag & NODE_FRAME_SHRINK);
  for (bNode *child : node.direct_children_in_frame()) {
    rctf noderect = frame_dimensions(*child);
    noderect.xmin -= margins.margin;
    noderect.xmax += margins.margin;
    noderect.ymin -= margins.margin;
    noderect.ymax += margins.margin_top;
    if (bbinit) {
      bbinit = false;
      rect = noderect;
      data->flag &= ~NODE_FRAME_RESIZEABLE;
    }
    else {
      BLI_rctf_union(&rect, &noderect);
    }
  }

  const float2 min = node_from_view({rect.xmin, rect.ymin});
  const float2 max = node_from_view({rect.xmax, rect.ymax});
  node.location[0] = min.x;
  node.location[1] = max.y;
  node.width = max.x - min.x;
  node.height = max.y - min.y;

  node.runtime->draw_bounds = rect;
  return rect;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The tree
 * \{ */

/** As `count_multi_input_socket_links`. */
static void count_multi_input_links(bNodeTree &ntree, SpaceNode &snode)
{
  for (bNode *node : ntree.all_nodes()) {
    for (bNodeSocket *socket : node->input_sockets()) {
      if (socket->is_multi_input()) {
        socket->runtime->total_inputs = socket->directly_linked_links().size();
      }
    }
  }
  /* The links being dragged count too. */
  if (snode.runtime->linkdrag) {
    for (const bNodeLink &link : snode.runtime->linkdrag->links) {
      if (link.tosock && (link.tosock->flag & SOCK_MULTI_INPUT)) {
        link.tosock->runtime->total_inputs++;
      }
    }
  }
}

void layout_tree(SpaceNode &snode, bNodeTree &ntree, LayoutReport *r_report)
{
  LayoutReport report;
  count_multi_input_links(ntree, snode);

  for (bNode *node : ntree.all_nodes()) {
    if (node->is_frame()) {
      /* After the others: a frame's size comes from its children's. */
      continue;
    }
    report.nodes++;
    if (node->is_reroute()) {
      layout_reroute(*node);
    }
    else if (node->is_type("NodeComment"_ustr)) {
      report.comments++;
      layout_comment(*node);
    }
    else if (node->flag & NODE_COLLAPSED) {
      layout_collapsed(*node);
    }
    else {
      layout_basis(ntree, *node, report);
    }
  }
  for (bNode *frame : ntree.root_frames()) {
    frame_dimensions(*frame);
  }
  for (const bNode *node : ntree.all_nodes()) {
    report.nodes += node->is_frame();
  }
  if (r_report) {
    *r_report = report;
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The check against Blender's layout pass
 * \{ */

namespace {

/** Everything a layout pass writes for one node. */
struct NodeSnapshot {
  rctf draw_bounds;
  float2 location;
  float width, height;
  int frame_flag = 0;
  Vector<float2> socket_locations;
  Vector<bool> socket_collapsed;
  Vector<std::optional<float>> panel_header_center_y;
  Vector<std::optional<bke::bNodePanelExtent>> panel_content_extent;
  /** Each panel's input socket: its index among the node's inputs, -1 for none. */
  Vector<int> panel_input_socket;
};

template<typename Fn> void foreach_socket(bNode &node, Fn &&fn)
{
  for (bNodeSocket *socket : node.input_sockets()) {
    fn(*socket);
  }
  for (bNodeSocket *socket : node.output_sockets()) {
    fn(*socket);
  }
}

NodeSnapshot snapshot_take(bNode &node)
{
  NodeSnapshot snap;
  snap.draw_bounds = node.runtime->draw_bounds;
  snap.location = float2(node.location);
  snap.width = node.width;
  snap.height = node.height;
  if (node.is_frame()) {
    snap.frame_flag = static_cast<const NodeFrame *>(node.storage)->flag;
  }
  foreach_socket(node, [&](bNodeSocket &socket) {
    snap.socket_locations.append(socket.runtime->location);
    snap.socket_collapsed.append((socket.flag & SOCK_PANEL_COLLAPSED) != 0);
  });
  for (const bke::bNodePanelRuntime &panel : node.runtime->panels) {
    snap.panel_header_center_y.append(panel.header_center_y);
    snap.panel_content_extent.append(panel.content_extent);
    snap.panel_input_socket.append(panel.input_socket ? panel.input_socket->index() : -1);
  }
  return snap;
}

void snapshot_restore(bNode &node, const NodeSnapshot &snap)
{
  node.runtime->draw_bounds = snap.draw_bounds;
  node.location[0] = snap.location.x;
  node.location[1] = snap.location.y;
  node.width = snap.width;
  node.height = snap.height;
  if (node.is_frame()) {
    static_cast<NodeFrame *>(node.storage)->flag = snap.frame_flag;
  }
  int socket_i = 0;
  foreach_socket(node, [&](bNodeSocket &socket) {
    socket.runtime->location = snap.socket_locations[socket_i];
    SET_FLAG_FROM_TEST(socket.flag, snap.socket_collapsed[socket_i], SOCK_PANEL_COLLAPSED);
    socket_i++;
  });
  for (const int panel_i : node.runtime->panels.index_range()) {
    bke::bNodePanelRuntime &panel = node.runtime->panels[panel_i];
    panel.header_center_y = snap.panel_header_center_y[panel_i];
    panel.content_extent = snap.panel_content_extent[panel_i];
    panel.input_socket = snap.panel_input_socket[panel_i] >= 0 ?
                             &node.input_socket(snap.panel_input_socket[panel_i]) :
                             nullptr;
  }
}

/** How far the node's native layout (in the node now) is from the snapshot (Blender's), in
 * pixels: its bounds, and separately its visible sockets and panels. A panel or collapsed state
 * that differs counts as far. */
void snapshot_compare(bNode &node, const NodeSnapshot &blender, float &r_bounds, float &r_inside)
{
  const float far = 1.0e6f;
  const rctf &a = node.runtime->draw_bounds;
  const rctf &b = blender.draw_bounds;
  r_bounds = std::max({std::abs(a.xmin - b.xmin),
                       std::abs(a.xmax - b.xmax),
                       std::abs(a.ymin - b.ymin),
                       std::abs(a.ymax - b.ymax)});
  r_inside = 0.0f;
  int socket_i = 0;
  foreach_socket(node, [&](bNodeSocket &socket) {
    const int i = socket_i++;
    if (!socket.is_visible()) {
      return;
    }
    if (((socket.flag & SOCK_PANEL_COLLAPSED) != 0) != blender.socket_collapsed[i]) {
      r_inside = far;
      return;
    }
    const float2 delta = socket.runtime->location - blender.socket_locations[i];
    r_inside = std::max({r_inside, std::abs(delta.x), std::abs(delta.y)});
  });
  for (const int panel_i : node.runtime->panels.index_range()) {
    const bke::bNodePanelRuntime &panel = node.runtime->panels[panel_i];
    const std::optional<float> &header = blender.panel_header_center_y[panel_i];
    const std::optional<bke::bNodePanelExtent> &extent = blender.panel_content_extent[panel_i];
    if (panel.header_center_y.has_value() != header.has_value() ||
        panel.content_extent.has_value() != extent.has_value() ||
        (panel.input_socket ? panel.input_socket->index() : -1) !=
            blender.panel_input_socket[panel_i])
    {
      r_inside = far;
      continue;
    }
    if (header) {
      r_inside = std::max(r_inside, std::abs(*panel.header_center_y - *header));
    }
    if (extent) {
      r_inside = std::max({r_inside,
                           std::abs(panel.content_extent->min_y - extent->min_y),
                           std::abs(panel.content_extent->max_y - extent->max_y)});
      if (panel.content_extent->fill_node_end != extent->fill_node_end) {
        r_inside = far;
      }
    }
  }
}

struct TypeResult {
  int nodes = 0;
  int exact = 0;
  int within_row = 0;
  float max_bounds = 0.0f;
  float max_inside = 0.0f;
};

}  // namespace

int layout_check(const bContext &C, ARegion & /*region*/)
{
  SpaceNode *snode = CTX_wm_space_node(&C);
  if (snode == nullptr || snode->edittree == nullptr) {
    return 0;
  }
  bNodeTree &ntree = *snode->edittree;
  ntree.ensure_topology_cache();
  const Span<bNode *> nodes = ntree.all_nodes();

  /* Blender's result (its pass ran just before), the native one over it, the comparison, and
   * Blender's again. */
  Array<NodeSnapshot> blender(nodes.size());
  for (const int i : nodes.index_range()) {
    blender[i] = snapshot_take(*nodes[i]);
  }
  LayoutReport report;
  layout_tree(*snode, ntree, &report);

  const float row = NODE_DY;
  /* Half a pixel: Blender rounds its places. */
  const float exact = 0.5f;
  Map<std::string, TypeResult> by_type;
  int total_exact = 0, total_within = 0, total_beyond = 0;
  for (const int i : nodes.index_range()) {
    bNode &node = *nodes[i];
    float bounds = 0.0f, inside = 0.0f;
    snapshot_compare(node, blender[i], bounds, inside);
    const float worst = std::max(bounds, inside);
    TypeResult &result = by_type.lookup_or_add_default(std::string(node.idname));
    result.nodes++;
    result.max_bounds = std::max(result.max_bounds, bounds);
    result.max_inside = std::max(result.max_inside, inside);
    if (worst <= exact) {
      result.exact++;
      total_exact++;
    }
    else if (worst <= row) {
      result.within_row++;
      total_within++;
    }
    else {
      total_beyond++;
    }
  }
  for (const int i : nodes.index_range()) {
    snapshot_restore(*nodes[i], blender[i]);
  }

  /* One line per node type that isn't exact, sorted by name, then the total. */
  Vector<std::string> names;
  for (const auto &item : by_type.items()) {
    if (item.value.exact != item.value.nodes) {
      names.append(item.key);
    }
  }
  std::sort(names.begin(), names.end());
  std::string text;
  char line[512];
  for (const std::string &name : names) {
    const TypeResult &result = by_type.lookup(name);
    const auto rows = [&](const float px) { return px > 1.0e5f ? 999.0f : px / row; };
    SNPRINTF(line,
             "%s: %d nodes, %d exact, %d within one row, %d beyond; bounds off by up to %.2f "
             "rows, sockets and panels by up to %.2f rows\n",
             name.c_str(),
             result.nodes,
             result.exact,
             result.within_row,
             result.nodes - result.exact - result.within_row,
             rows(result.max_bounds),
             rows(result.max_inside));
    text += line;
  }
  SNPRINTF(line,
           "TOTAL: %d nodes, %d exact, %d within one row, %d beyond; not native yet: %d button "
           "areas, %d comment nodes\n",
           int(nodes.size()),
           total_exact,
           total_within,
           total_beyond,
           report.unknown_bodies,
           report.comments);
  text += line;

  static std::string last_text;
  if (text != last_text) {
    last_text = text;
    char dir[FILE_MAX], path[FILE_MAX];
    if (BKE_appdir_folder_documents(dir)) {
      BLI_path_join(path, sizeof(path), dir, "run", "sharit_nodes_layout.txt");
      if (FILE *f = BLI_fopen(path, "w")) {
        fputs(text.c_str(), f);
        fclose(f);
      }
    }
  }
  return total_beyond;
}

/** \} */

}  // namespace blender::ed::sharit::node

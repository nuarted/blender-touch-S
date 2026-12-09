/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the heights of the node bodies' button areas, from the panel
 * engine's rows (`panel_rows_height`, SHARiT's panel engine) for the native layout
 * (`sharit_node_layout.cc`).
 *
 * The scale: in a node body one standard row of the kit (44 pt) is one of Blender's rows
 * (`NODE_DY`), so a file laid out on Desktop keeps its arrangement. The rows are laid out at one
 * point per point for the node's width in those points, and their height comes back to Blender's
 * view space by the same factor; the live rows (the body host) are scaled the same way.
 *
 * The engine measures on the main thread outside Blender's draw (the first node of each kind
 * builds views), and the layout runs inside the draw. So the layout reads remembered heights, and
 * a pass on the next run-loop turn measures what the draw asked for: bodies with no height yet, and
 * the ones in view again (a property may have changed what a body shows), at most four times a
 * second. A change tags the region to draw again.
 */

#include <optional>
#include <string>

#include <cstdio>

#include "BLI_map.hh"
#include "BLI_rect.hh"
#include "BLI_time.hh"
#include "BLI_vector.hh"
#include "BLI_hash.hh"
#include "BLI_set.hh"
#include "BLI_string_ref.hh"

#include "BKE_node.hh"
#include "BKE_node_legacy_types.hh"
#include "BKE_node_runtime.hh"

#include "DNA_ID.h"
#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_screen.hh"

#include "NOD_node_declaration.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "BLT_translation.hh"

#include "UI_interface.hh"

#include "../../space_node/node_intern.hh" /* NODE_DY. */
#include "../sharit_internal.hh"
#include "../sharit_panel_desc.hh"
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"

namespace blender::ed::sharit::node {

/** The kit's standard row, in points. */
constexpr float kit_row_pt = 44.0f;

/** Blender's view space (pixels at the interface scale) per kit point in a node body. */
static float view_per_point()
{
  return float(NODE_DY) / kit_row_pt;
}

namespace {

struct BodyKey {
  uint32_t tree_uid;
  int32_t node_identifier;
  int layout_index;

  uint64_t hash() const
  {
    return get_default_hash(tree_uid, node_identifier, layout_index);
  }
  friend bool operator==(const BodyKey &a, const BodyKey &b)
  {
    return a.tree_uid == b.tree_uid && a.node_identifier == b.node_identifier &&
           a.layout_index == b.layout_index;
  }
};

struct BodyAsk {
  BodyKey key;
  std::string set_name;
  float width_pt;
  /** The values the rows show (#values_stamp) when it was asked. */
  uint64_t stamp = 0;
};

struct BodyHeights {
  /** Heights in kit points, as measured. */
  Map<BodyKey, float> heights_pt;
  /** What the layout pass in progress asked for and has no height for / has in view. */
  Vector<BodyAsk> missing;
  Vector<BodyAsk> in_view;
  /** The region being laid out (its place, F2: set around the layout pass), and its visible view
   * rect. */
  keys::Place place;
  bool in_pass = false;
  rctf visible = {};
  bool pass_pending = false;
  double last_pass_time = 0.0;
  /** The values each body showed when it was last measured: a body in view is measured again only
   * when they changed (a `when` may hide or show rows). Measuring every body in view four times a
   * second made the canvas wait 170 ms four times a second on a 200-node tree (P5's measurement,
   * 2026-11-25: the native layout off, the waits were gone). */
  Map<BodyKey, uint64_t> stamps;
  /** Asks left over by a pass that ran out of its time. */
  Vector<BodyAsk> leftover;
};

/** A cheap stamp of the values a body's rows can show: the struct's own properties (not what every
 * node has: its name, place, size, selection), and one level into the structs it points to that
 * are not data-blocks. */
uint64_t values_stamp(PointerRNA &ptr, const int depth)
{
  uint64_t stamp = get_default_hash(uint64_t(uintptr_t(ptr.type)));
  if (ptr.data == nullptr || ptr.type == nullptr) {
    return stamp;
  }
  const bool is_node = RNA_struct_is_a(ptr.type, RNA_Node);
  RNA_STRUCT_BEGIN (&ptr, prop) {
    if (is_node && RNA_struct_type_find_property(RNA_Node, RNA_property_identifier(prop))) {
      continue;
    }
    uint64_t value = 0;
    const int length = RNA_property_array_check(prop) ? RNA_property_array_length(&ptr, prop) : 0;
    switch (RNA_property_type(prop)) {
      case PROP_BOOLEAN:
        value = length > 0 ? uint64_t(RNA_property_boolean_get_index(&ptr, prop, 0)) :
                             uint64_t(RNA_property_boolean_get(&ptr, prop));
        break;
      case PROP_INT:
        value = length > 0 ? uint64_t(RNA_property_int_get_index(&ptr, prop, 0)) :
                             uint64_t(RNA_property_int_get(&ptr, prop));
        break;
      case PROP_ENUM:
        value = uint64_t(RNA_property_enum_get(&ptr, prop));
        break;
      case PROP_POINTER: {
        PointerRNA sub = RNA_property_pointer_get(&ptr, prop);
        if (sub.data == nullptr || sub.type == nullptr) {
          value = 0;
        }
        else if (RNA_struct_is_ID(sub.type)) {
          value = get_default_hash(sub.data);
        }
        else if (depth > 0) {
          value = values_stamp(sub, depth - 1);
        }
        break;
      }
      default:
        /* (Floats and strings don't hide or show rows: their values are left out.) */
        break;
    }
    stamp = get_default_hash(stamp, value);
  }
  RNA_STRUCT_END;
  return stamp;
}

BodyHeights &state()
{
  static BodyHeights s;
  return s;
}

}  // namespace

void json_string(std::string &out, const StringRef text)
{
  out += '"';
  for (const char c : text) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      default:
        if (uchar(c) >= 0x20) {
          out += c;
        }
        break;
    }
  }
  out += '"';
}

bool input_shows_value(const bNode &node, const bNodeSocket &socket)
{
  if (!socket.is_available() || socket.is_directly_linked() || (socket.flag & SOCK_HIDE_VALUE)) {
    return false;
  }
  if (socket.typeinfo == nullptr || socket.typeinfo->draw == nullptr) {
    return false;
  }
  if (ELEM(socket.type, SOCK_GEOMETRY, SOCK_MATRIX, SOCK_SHADER, SOCK_BUNDLE, SOCK_CLOSURE)) {
    return false;
  }
  if (node.is_reroute() || StringRef(socket.idname) == "NodeSocketVirtual") {
    return false;
  }
  return true;
}

std::string input_row_json(const bNode &node, bNodeSocket &socket)
{
  if (!input_shows_value(node, socket)) {
    return "";
  }
  bNodeTree &ntree = const_cast<bNodeTree &>(node.owner_tree());
  PointerRNA socket_ptr = RNA_pointer_create_discrete(&ntree.id, RNA_NodeSocket, &socket);
  PropertyRNA *prop = RNA_struct_find_property(&socket_ptr, "default_value");
  if (prop == nullptr) {
    return "";
  }
  std::string row = "{";
  json_string(row, RNA_property_type(prop) == PROP_POINTER ? "id_picker" : "prop");
  row += ':';
  json_string(row, "inputs[" + std::to_string(socket.index()) + "].default_value");
  row += ",\"text\":";
  json_string(row,
              CTX_IFACE_(bke::node_socket_translation_context(socket),
                         bke::node_socket_label(socket).c_str()));
  row += '}';
  return row;
}

std::string input_set_name(const bNode &node, bNodeSocket &socket)
{
  const std::string row = input_row_json(node, socket);
  if (row.empty()) {
    return "";
  }
  std::string json = "{\"root\":\"node\",\"plain\":true,\"sections\":[{\"id\":";
  json_string(json, std::string(node.idname) + "_input");
  json += ",\"hide_header\":true,\"title\":\"\",\"data\":\"node\",\"rows\":[" + row + "]}]}";
  char hex[32];
  snprintf(hex, sizeof(hex), "%016llx", (unsigned long long)(get_default_hash(StringRef(json))));
  const std::string name = std::string("node_input_") + hex;
  static Set<std::string> registered, refused;
  if (registered.contains(name)) {
    return name;
  }
  if (refused.contains(name)) {
    return "";
  }
  if (!panel_set_parse(name, json)) {
    refused.add(name);
    fprintf(stderr, "SHARiT node bodies: an input row of %s doesn't parse\n", node.idname);
    return "";
  }
  panel_set_register(name, json);
  registered.add(name);
  return name;
}

static bool g_input_rows = false;

void input_rows_enable(const bool enable)
{
  g_input_rows = enable;
}

std::string body_card_set_name(const bNode &node, const int layout_index)
{
  return body_set_name(node, layout_index) + "_card";
}

/** The sets written at run time and registered (a custom node's rows, plain and carded). */
static Set<std::string> &runtime_sets()
{
  static Set<std::string> sets;
  return sets;
}

/**
 * A node type an add-on defines in Python draws its buttons with its own `draw_buttons`, which no
 * description covers. Its rows are written here from its RNA: one property row for each property
 * the class itself defines (not the ones every node has), in the order it defines them, hidden
 * ones left out, a data-block picker for a pointer to a data-block (decided
 * 2026-11-24: Touch stays free of Blender-drawn interface; an add-on's hand-made layout, its
 * operators and labels come out plainer than on Desktop). Registered under a name made from its
 * text, plain for the node and carded (`_card`) for the inspector; empty when the class defines
 * nothing to show.
 */
static std::string custom_set_name(const bNode &node)
{
  if (node.typeinfo == nullptr || node.typeinfo->rna_ext.data == nullptr) {
    /* Not a type registered from Python. */
    return "";
  }
  bNodeTree &ntree = const_cast<bNodeTree &>(node.owner_tree());
  PointerRNA node_ptr = RNA_pointer_create_discrete(&ntree.id, RNA_Node, const_cast<bNode *>(&node));
  std::string rows;
  RNA_STRUCT_BEGIN (&node_ptr, prop) {
    const char *identifier = RNA_property_identifier(prop);
    if (RNA_struct_type_find_property(RNA_Node, identifier) != nullptr) {
      continue;
    }
    if (RNA_property_flag(prop) & PROP_HIDDEN) {
      continue;
    }
    const PropertyType type = RNA_property_type(prop);
    const char *key = "prop";
    if (type == PROP_COLLECTION) {
      continue;
    }
    if (type == PROP_POINTER) {
      StructRNA *target = RNA_property_pointer_type(&node_ptr, prop);
      if (target == nullptr || !RNA_struct_is_ID(target)) {
        continue;
      }
      key = "id_picker";
    }
    if (!rows.empty()) {
      rows += ',';
    }
    rows += '{';
    json_string(rows, key);
    rows += ':';
    json_string(rows, identifier);
    rows += '}';
  }
  RNA_STRUCT_END;
  if (rows.empty()) {
    return "";
  }
  const std::string sections = std::string("\"sections\":[{\"id\":\"") + "CustomNode_draw_buttons" +
                               "\",\"hide_header\":true,\"title\":\"\",\"data\":\"node\",\"rows\":[" +
                               rows + "]}]}";
  const std::string plain = "{\"root\":\"node\",\"plain\":true," + sections;
  const std::string card = "{\"root\":\"node\"," + sections;
  char hex[32];
  snprintf(hex, sizeof(hex), "%016llx", (unsigned long long)(get_default_hash(StringRef(plain))));
  const std::string name = std::string("node_custom_") + hex;
  static Set<std::string> refused;
  if (runtime_sets().contains(name)) {
    return name;
  }
  if (refused.contains(name)) {
    return "";
  }
  if (!panel_set_parse(name, plain) || !panel_set_parse(name + "_card", card)) {
    refused.add(name);
    fprintf(stderr, "SHARiT node bodies: the rows of custom node %s don't parse\n", node.idname);
    return "";
  }
  panel_set_register(name, plain);
  panel_set_register(name + "_card", card);
  runtime_sets().add(name);
  runtime_sets().add(name + "_card");
  return name;
}

bool body_set_described(const StringRef set_name)
{
  const char *json = nullptr;
  if (body_description(set_name, &json)) {
    return json != nullptr;
  }
  return runtime_sets().contains(std::string(set_name));
}

std::string body_set_name(const bNode &node, const int layout_index)
{
  if (is_input_layout_index(layout_index)) {
    const int index = input_index_of_layout_index(layout_index);
    const Span<bNodeSocket *> inputs = const_cast<bNode &>(node).input_sockets();
    return inputs.index_range().contains(index) ? input_set_name(node, *inputs[index]) : "";
  }
  std::string name = std::string("node_") + node.idname;
  if (layout_index >= 0) {
    name += "_layout_" + std::to_string(layout_index);
  }
  else {
    /* A node type without a description: an add-on's, described from its own properties. */
    const char *json = nullptr;
    if (!body_description(name, &json)) {
      const std::string custom = custom_set_name(node);
      if (!custom.empty()) {
        return custom;
      }
    }
  }
  return name;
}

PointerRNA body_root_pointer(bNodeTree &ntree, bNode &node, const int layout_index)
{
  if (is_input_layout_index(layout_index)) {
    /* An input's row reads the socket from the node (`inputs[i].default_value`). */
    return RNA_pointer_create_discrete(&ntree.id, RNA_Node, &node);
  }
  /* A Texture tree's procedural texture nodes (Blend, Clouds, Wood, ...) keep their settings in a
   * texture of their own (`node->storage`) that RNA does not reach from the node: Blender's
   * `node_texture_buts_proc` makes this same pointer for its buttons (owned by the tree, so the
   * texture's update callbacks tag the tree). */
  if (ntree.type == NTREE_TEXTURE && node.storage != nullptr &&
      node.type_legacy >= TEX_NODE_PROC && node.type_legacy < TEX_NODE_PROC_MAX)
  {
    return RNA_pointer_create_discrete(&ntree.id, RNA_Texture, node.storage);
  }
  return RNA_pointer_create_discrete(&ntree.id, RNA_Node, &node);
}

/** The layout's question (`BodyHeightFn`), inside Blender's draw: the remembered height, in view
 * space. Nothing for a node type without a description; zero for one whose description shows
 * nothing here. */
static std::optional<float> body_height(const bNode &node,
                                        const nodes::LayoutDeclaration *layout_decl,
                                        const float width)
{
  BodyHeights &s = state();
  const int layout_index = layout_decl ? layout_item_index(node, *layout_decl) : -1;
  BodyAsk ask;
  ask.set_name = body_set_name(node, layout_index);
  if (!runtime_sets().contains(ask.set_name)) {
    const char *json = nullptr;
    if (!body_description(ask.set_name, &json)) {
      return std::nullopt;
    }
    if (json == nullptr) {
      return 0.0f;
    }
  }
  const bNodeTree &ntree = node.owner_tree();
  ask.key = {ntree.id.session_uid, node.identifier, layout_index};
  /* `width` is Blender's content width (the node's less half a row each side); the body sets are
   * plain rows (no margins of their own), so that is the rows' width. */
  ask.width_pt = width / view_per_point();
  const float *height_pt = s.heights_pt.lookup_ptr(ask.key);
  if (height_pt == nullptr) {
    PointerRNA root = body_root_pointer(const_cast<bNodeTree &>(ntree), const_cast<bNode &>(node), layout_index);
    ask.stamp = values_stamp(root, 1);
    s.missing.append(std::move(ask));
    return std::nullopt;
  }
  if (s.in_pass && BLI_rctf_isect(&s.visible, &node.runtime->draw_bounds, nullptr)) {
    PointerRNA root = body_root_pointer(const_cast<bNodeTree &>(ntree), const_cast<bNode &>(node), layout_index);
    ask.stamp = values_stamp(root, 1);
    if (s.stamps.lookup_default(ask.key, 0) != ask.stamp) {
      s.in_view.append(std::move(ask));
    }
  }
  return *height_pt * view_per_point();
}

/** The layout's question for an input's value row (`InputHeightFn`), as #body_height. */
static std::optional<float> input_height(const bNode &node,
                                         const bNodeSocket &socket,
                                         const float width)
{
  if (!g_input_rows || socket.in_out != SOCK_IN || !input_shows_value(node, socket)) {
    return std::nullopt;
  }
  BodyHeights &s = state();
  const bNodeTree &ntree = node.owner_tree();
  const BodyKey key = {ntree.id.session_uid, node.identifier, input_layout_index(socket.index())};
  const float *height_pt = s.heights_pt.lookup_ptr(key);
  const bool in_view = s.in_pass &&
                       BLI_rctf_isect(&s.visible, &node.runtime->draw_bounds, nullptr);
  /* The row's set is named (its description written and hashed) only when it has to be measured:
   * once, and again from time to time while its node is in view. Every draw asks for every input
   * of the tree. */
  uint64_t stamp = 0;
  if (height_pt == nullptr || in_view) {
    PointerRNA socket_ptr = RNA_pointer_create_discrete(
        const_cast<ID *>(&ntree.id), RNA_NodeSocket, const_cast<bNodeSocket *>(&socket));
    stamp = get_default_hash(values_stamp(socket_ptr, 1), uint64_t(socket.is_directly_linked()));
  }
  if (height_pt == nullptr || (in_view && s.stamps.lookup_default(key, 0) != stamp)) {
    BodyAsk ask;
    ask.stamp = stamp;
    ask.set_name = input_set_name(node, const_cast<bNodeSocket &>(socket));
    if (ask.set_name.empty()) {
      return std::nullopt;
    }
    ask.key = key;
    ask.width_pt = width / view_per_point();
    (height_pt == nullptr ? s.missing : s.in_view).append(std::move(ask));
  }
  if (height_pt == nullptr) {
    return std::nullopt;
  }
  return *height_pt * view_per_point();
}

void body_heights_register()
{
  layout_body_height_fn_set(body_height);
  layout_input_height_fn_set(input_height);
}

void body_heights_begin(const ARegion &region)
{
  BodyHeights &s = state();
  s.place = region_place(region);
  s.in_pass = s.place.is_set();
  /* The view rect at the interface scale, as the nodes' `draw_bounds` are. */
  s.visible = region.v2d.cur;
  s.missing.clear();
  s.in_view.clear();
}

/** Measures what the last layout pass asked for; on the next run-loop turn, never in the draw. */
static void measure_pass(const keys::Place &place, Vector<BodyAsk> asks)
{
  BodyHeights &s = state();
  s.pass_pending = false;
  s.last_pass_time = BLI_time_now_seconds();
  const std::optional<keys::PlaceFound> now = place_found(place);
  if (!now || now->area->spacetype != SPACE_NODE) {
    return;
  }
  wmWindow *win = now->win;
  ScrArea *area = now->area;
  ARegion *region = now->region;
  SpaceNode *snode = reinterpret_cast<SpaceNode *>(area->spacedata.first());
  bNodeTree *ntree = snode ? snode->edittree : nullptr;
  if (ntree == nullptr) {
    return;
  }
  bool changed = false;
  const double start = BLI_time_now_seconds();
  for (int64_t i = 0; i < asks.size(); i++) {
    const BodyAsk &ask = asks[i];
    if (BLI_time_now_seconds() - start > 0.004) {
      /* The rest on the next turn: a display frame is never missed for measuring. */
      s.leftover.extend(asks.as_span().drop_front(i));
      s.pass_pending = true;
      next_turn([place](bContext * /*C*/) {
        Vector<BodyAsk> rest = std::move(state().leftover);
        state().leftover.clear();
        measure_pass(place, std::move(rest));
      });
      break;
    }
    if (ask.key.tree_uid != ntree->id.session_uid) {
      continue;
    }
    bNode *node = ntree->node_by_id(ask.key.node_identifier);
    if (node == nullptr) {
      continue;
    }
    PointerRNA node_ptr = body_root_pointer(*ntree, *node, ask.key.layout_index);
    const float height_pt = panel_rows_height(
        ask.set_name.c_str(), node_ptr, win, area, region, ask.width_pt);
    if (!(height_pt >= 0.0f)) {
      continue;
    }
    /* (Zero is a height: a plain set whose rows are all hidden for this node, by their `when`,
     * shows nothing, as Blender's buttons then lay out nothing. Before the sets were plain their
     * margins hid that; with zero taken as "not measured" such a node kept one row of unknown
     * height for good: the two button areas "not native yet" of the parity run of 20:43. A zero
     * from a moment without a context is measured again while the node is in view.) */
    if (height_pt > 0.0f) {
      s.stamps.add_overwrite(ask.key, ask.stamp);
    }
    else {
      /* (A zero may come from a moment without a context: measured again while in view.) */
      s.stamps.remove(ask.key);
    }
    float &stored = s.heights_pt.lookup_or_add(ask.key, -1.0f);
    if (stored != height_pt) {
      stored = height_pt;
      changed = true;
    }
  }
  if (changed) {
    ED_region_tag_redraw(region);
  }
}

void body_heights_end()
{
  BodyHeights &s = state();
  const keys::Place place = s.place;
  const bool in_pass = s.in_pass;
  s.in_pass = false;
  if (!in_pass || s.pass_pending) {
    return;
  }
  /* A body without a height is measured at once; the ones in view again at most four times a
   * second (only draws ask: a still canvas measures nothing). */
  const bool again = !s.in_view.is_empty() && BLI_time_now_seconds() - s.last_pass_time >= 0.25;
  if (s.missing.is_empty() && !again) {
    return;
  }
  Vector<BodyAsk> asks = std::move(s.missing);
  if (again) {
    asks.extend(s.in_view);
  }
  s.missing.clear();
  s.in_view.clear();
  s.pass_pending = true;
  next_turn([place, asks = std::move(asks)](bContext * /*C*/) { measure_pass(place, asks); });
}

void body_heights_forget()
{
  state().heights_pt.clear();
  state().stamps.clear();
}

}  // namespace blender::ed::sharit::node

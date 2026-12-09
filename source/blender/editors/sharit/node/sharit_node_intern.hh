/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, internal parts (see `ED_sharit_node.hh`):
 * - the drawer (`sharit_node_draw.cc`): grid, frames, zones, links, nodes, sockets and titles
 *   through Blender's GPU module into the canvas host's layer, at the positions Blender's layout
 *   pass wrote (`draw_bounds`, socket locations);
 * - the gestures (`sharit_node_gestures.cc`): tap select, what is under a touch, the context menu,
 *   View All; pan and zoom belong to the canvas host;
 * - text (`sharit_node_text.mm`): labels rendered by Core Text in the system font (SF) into GPU
 *   textures, cached per string and pixel size.
 */

#pragma once

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "BLI_hash.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_rect.hh"
#include "BLI_vector.hh"

#include "../sharit_keys.hh"

namespace blender {
/** A region's place as a key of Blender's maps and sets (`sharit_keys.hh` has no hash). */
template<> struct DefaultHash<ed::sharit::keys::Place> {
  uint64_t operator()(const ed::sharit::keys::Place &p) const
  {
    uint64_t h = uint64_t(uint32_t(p.winid)) * 0x9E3779B97F4A7C15ull;
    h ^= uint64_t(p.screen_uid) + 0x9E3779B97F4A7C15ull + (h << 6) + (h >> 2);
    h ^= uint64_t(uint16_t(p.spacetype)) + (uint64_t(uint32_t(p.area_index)) << 16) + (h << 6) +
         (h >> 2);
    h ^= uint64_t(uint16_t(p.regiontype)) + (uint64_t(uint32_t(p.region_index)) << 16) +
         (h << 6) + (h >> 2);
    return h;
  }
};
/** A data key as a key of Blender's maps and sets. */
template<> struct DefaultHash<ed::sharit::keys::Data> {
  uint64_t operator()(const ed::sharit::keys::Data &d) const
  {
    uint64_t h = uint64_t(d.session_uid) * 0x9E3779B97F4A7C15ull;
    h ^= uint64_t(uint8_t(d.root)) + (uint64_t(uint16_t(d.id_code)) << 8) +
         (uint64_t(uint32_t(d.index)) << 24) + (d.is_property ? 1ull << 60 : 0) + (h << 6) +
         (h >> 2);
    h ^= DefaultHash<std::string>{}(d.path) + (h << 6) + (h >> 2);
    return h;
  }
};
}  // namespace blender

namespace blender {
struct ARegion;
struct ScrArea;
struct bContext;
struct bNode;
struct bNodeTree;
struct SpaceNode;
struct wmWindow;
namespace gpu {
class Texture;
}
}  // namespace blender

namespace blender::ed::sharit::canvas {
class ContentDrawer;
class GestureHandler;
}  // namespace blender::ed::sharit::canvas

namespace blender {
struct ImBuf;
}

namespace blender::ed::sharit::node {

std::unique_ptr<canvas::ContentDrawer> make_drawer();
/** The gestures of the node editor whose main region is `region` (kept by its place). */
std::unique_ptr<canvas::GestureHandler> make_gestures(const ARegion &region);

/** The Viewer Border's box while it is dragged (editor 2D space), drawn by the drawer. */
std::optional<rctf> &box_select_rect();

/** The canvas's tool mode (P2): Select (touches on nodes and sockets go to Blender's own select,
 * move and link operators), or a stroke tool that runs Blender's gesture operator with the stroke
 * as its path: Cut Links (`NODE_OT_links_cut`), Mute Links (`NODE_OT_links_mute`), Add Reroute
 * (`NODE_OT_add_reroute`). Chosen with the glass segmented control (`sharit_node_tools.mm`). */
enum class ToolMode { Select = 0, CutLinks, MuteLinks, AddReroute, Lasso, Circle, Annotate };
/** The pressure of each point of the stroke being drawn (the Pencil's; 1 for a finger). */
Vector<float> &tool_stroke_pressure();
ToolMode &tool_mode();

/** The stroke being drawn with a stroke tool (editor 2D space), drawn by the drawer. */
Vector<float2> &tool_stroke();

/** The view's scale at the last draw (pixels per unit and pixels per point), for touch-sized hit
 * areas in the gestures. */
float2 &last_draw_scale();

/** Development (`sharit_nodes_selfcheck_`): checks of P2's own parts, once per region, a PASS or
 * FAIL line each in `Documents/run/sharit_nodes.log`: the stroke's view-to-region conversion,
 * the routing decisions (node, socket, empty canvas, stroke mode), and on a test tree only (named
 * "SharitCheck") the stroke tools' effect: a cut stroke across one link removes exactly that link,
 * a mute stroke mutes it, a reroute stroke adds a reroute on it. */
void self_check(bContext &C, ARegion &region);

/** The window and area holding `region`, if it still belongs to an open window's screen (a region
 * may be freed between Blender's draw and the next run-loop turn). */
bool find_region(const ARegion *region, wmWindow **r_win, ScrArea **r_area);

/**
 * F2 (12-04): what the node canvas keeps of a region from one draw to the next is keyed by the
 * region's place by name (`keys::Place`: its window, screen, editor and region by number), never
 * by its address (Blender frees regions and may give a freed one's memory to the next).
 */
/** `region`'s place now; an unset place when it is in no open window. */
keys::Place region_place(const ARegion &region);
/** The region a place names now (main thread, outside Blender's draw or inside one; the pointer is
 * used at once, never kept); null when it is gone. */
ARegion *place_region(const keys::Place &place);
/** The window, editor and region a place names now (all three set); nothing when it is gone. */
std::optional<keys::PlaceFound> place_found(const keys::Place &place);
/** Whether a place is still there (its window open, showing that screen, the editor and region in
 * it). */
bool place_alive(const keys::Place &place);
/** Drops a map's or a set's entries whose places are gone, so nothing piles up across file loads
 * and closed editors. */
/**
 * A node by name (F2, 12-04): its tree by key (`keys::Data`: a node group by its data-block; a
 * material's, a world's or a scene's own tree, which is in no list of Blender's data, by its owner
 * and the path to it, `node_tree`), and the node by its identifier in the tree (kept through a
 * rename, undo and redo, unlike its name).
 */
struct NodeKey {
  keys::Data tree;
  int32_t identifier = 0;

  static NodeKey of(const bNodeTree &ntree, const bNode &node);
  bool is_set() const
  {
    return tree.is_set();
  }
  /** Whether `ntree` is the keyed tree now. */
  bool is_tree(const bNodeTree &ntree) const;
  /** The node in `ntree` when `ntree` is the keyed tree; null otherwise or when it is gone. */
  bNode *in(bNodeTree &ntree) const;
};
/** A tree's key; unset when Blender can make none. */
keys::Data tree_key(const bNodeTree &ntree);

template<typename Container> void drop_gone_places(Container &container)
{
  if constexpr (requires { container.items(); }) {
    container.remove_if([](const auto &item) { return !place_alive(item.key); });
  }
  else {
    container.remove_if([](const keys::Place &place) { return !place_alive(place); });
  }
}
/**
 * A part of the native node editors that comes with the canvas (on wherever the canvas
 * is): "layout_native" (Blender's layout done natively), "bodies" (the
 * live rows on the nodes), "input_rows" (the inputs' value rows), "inspector" (the popover). All
 * are on (their development switches off are gone with F6, 12-05).
 */
bool node_part_on(const char *part);

/** Places the tool-mode control over the region's canvas (once per region, on the next run-loop
 * turn: no UIKit work during Blender's draw). */
void tools_ensure(ARegion &region);
/** Development: the tool control's mode set as a tap on its segment does. */
void tools_set_mode(const ARegion &region, int mode);
/** The height along the canvas's top that the canvas's own views take (the tool control, and
 * the path label in its row), points from the top with a gap under them: what a framing of the
 * tree leaves free. Before the control is placed, the height it will have. */
float tools_top_room_pt(const ARegion &region);
/* `sharit_node_backdrop_controls.mm`: the compositor's backdrop moved and zoomed by touch. */
/** While on, a one-finger drag on the canvas moves the backdrop (the Move button). */
bool &backdrop_move_mode();
/** Whether the compositor's backdrop is to show in `snode` (Blender's conditions). */
bool node_backdrop_shows(const SpaceNode &snode);
/** C4: where the backdrop's gizmos drawn last lie (region pixels, a box each: a cage's frame, else
 * a touch-sized square about the gizmo), for routing a touch before the context is at hand. */
Vector<rctf> &backdrop_gizmo_boxes();
/** From the region's draw: the backdrop's buttons shown while the backdrop shows. */
void backdrop_controls_sync(const ARegion &region, bool backdrop_shows);
/** Development: "backdrop controls: shown, move off" and the buttons' lines; a press of the
 * button with that accessibility label. */
std::string backdrop_controls_dev_text(const ARegion &region);
void backdrop_controls_dev_press(const ARegion &region, const char *which);

/** The node under a point in the editor's 2D space (the topmost, in Blender's draw order), with a
 * margin for the sockets on its sides; nullptr over empty canvas. */
bNode *node_at(bNodeTree &ntree, float2 view);

/* `sharit_node_zones.cc`: the outlines of Geometry Nodes' zones. */
struct ZoneOutline {
  /** Closed, corners rounded, in the editor's 2D space. */
  Vector<float2> points;
  /** The zone type's theme color; drawn red while `invalid`. */
  int theme_id = 0;
  bool invalid = false;
  /** Its bounding width: smaller zones and frames are drawn over larger ones. */
  float width = 0.0f;
};
/** The outlines of the tree's zones (its last valid ones while they are broken), each around its
 * nodes, its child zones and most of its input and output nodes, as Blender draws them. */
Vector<ZoneOutline> zone_outlines(const SpaceNode &snode, const bNodeTree &ntree);

/* `sharit_node_inspector.mm`: the node inspector, a glass popover beside a node with what
 * Blender's sidebar shows for it (its buttons, its unlinked inputs' values, its declaration's
 * layout items) as the panel engine's rows at full size: a node is edited there whatever the
 * canvas' zoom. One at a time. */
/** Opens it for `node` on the next run-loop turn (nothing when the node has nothing to edit). */
void inspector_open(const ARegion &region, const bNodeTree &ntree, const bNode &node);
/** From the region's draw: values from Blender again while it is open (at most four times a
 * second), closed when its node is gone; and the development requests
 * (`sharit_nodes_inspector_check_`). */
void inspector_sync(const ARegion &region);
void inspector_close();
/** Open in `region`, for `node` (any node when null). */
bool inspector_is_open(const ARegion &region, const bNode *node);
/** A point of a node's body where its rows are (below its header; not a frame, a reroute or a
 * collapsed node): where a tap on the active node opens the inspector. */
bool node_rows_at(const bNode &node, float2 view);

/** A label texture: `text` in the system font (semibold when `bold`) at `px` pixels, white with
 * premultiplied alpha, to be tinted. Null for empty text. Cached; `text_frame_end()` drops entries
 * unused for a while. */
gpu::Texture *text_texture(const std::string &text, int px, bool bold, int2 &r_size);
/** `text` wrapped to `width_px` at `px` pixels (its own line breaks kept), white, cached with the
 * labels: a comment node's text. */
gpu::Texture *text_block_texture(const std::string &text, int px, int width_px, int2 &r_size);
/** `text` read as Markdown and drawn by the system's text drawing at `px` pixels a plain line,
 * wrapped to `width_px`, white with premultiplied alpha, the first row the top; at most
 * `max_height_px` high. False when the system can't read the text as Markdown
 * (`sharit_node_markdown.mm`). */
bool markdown_render(const std::string &text,
                     int px,
                     int width_px,
                     int max_height_px,
                     std::vector<uint8_t> &r_pixels,
                     int2 &r_size);
/** A system symbol (SF Symbols, by its name) at `px` pixels, white, cached with the labels. Null
 * when the system has no symbol of that name. */
gpu::Texture *symbol_texture(const std::string &name, int px, int2 &r_size);
void text_frame_end();

/** The symbol at a node header's right that a tap acts on, and what the tap does: entering a
 * group node's tree (SHARiT's own: Desktop enters with Tab or a double click, which a finger has
 * not), a Geometry Nodes viewer made the active one. Null for a node without one. */
struct HeaderAction {
  const char *symbol;
  const char *operator_idname;
};
const HeaderAction *node_header_action(const bNode &node);

/* `sharit_node_warnings.cc`: what the evaluation logged at a node. */
struct NodeWarnings {
  /** The most severe kind among them: 0 an error, 1 a warning, 2 a note (`nodes::NodeWarningType`). */
  int kind = 0;
  /** The messages, one per line. */
  std::string text;
};
/** From the canvas' draw: reads the tree's evaluation log (Geometry Nodes, the compositor). */
void node_warnings_update(const bContext &C, const SpaceNode &snode, const bNodeTree &ntree);
/** The node's warnings as last read; null when it has none. */
const NodeWarnings *node_warnings(const bNode &node);

/* `sharit_node_extra_info.cc`: the lines Blender shows over a node while overlays show (its
 * execution time, its named attributes, what its type says about itself). */
struct ExtraInfoRow {
  std::string text;
  /** A system symbol for Blender's icon. */
  const char *symbol;
};
/** Blender's `EXTRA_INFO_ROW_HEIGHT`, in the editor's 2D space. */
float extra_info_row_height();
/** Once per redraw, after Blender's layout pass (the hook collects the rows there): the tree's
 * rows; none while the editor's overlays are off. */
void node_extra_info_update(const SpaceNode &snode, const bNodeTree &ntree);
/** The node's rows as last read, the lowest first (Blender stacks them upward). */
Span<ExtraInfoRow> node_extra_info(const bNode &node);
/** Where the node's rows are drawn (over a node, at a frame's lower left); false without rows. */
bool node_extra_info_rect(const bNode &node, rctf &r_rect);
/** The node whose rows are at `view`, their area 44 pt high at least for a finger. */
const bNode *node_extra_info_at(const bNodeTree &ntree, float2 view);
/** A node's preview (the Previews overlay): from the canvas' draw, the pictures the evaluation
 * logged for the nodes whose preview is switched on (Geometry Nodes, the compositor). */
void node_previews_update(const bContext &C, const SpaceNode &snode, const bNodeTree &ntree);
/** The node's preview, Blender's own buffer: only between #node_previews_update and
 * #node_previews_draw_end of one draw; null without one. */
const ImBuf *node_preview(const bNode &node);
void node_previews_draw_end();
/** Where the preview is drawn over the node and the height it takes there, by its size at the
 * last draw; false without one. */
bool node_preview_rect(const bNode &node, rctf &r_rect, float &r_height);

/** The rows with their tooltips as one text, the top one first; the tooltips are made now (by
 * Blender's own functions), for a tap. */
std::string node_extra_info_message(const bContext &C, const SpaceNode &snode, const bNode &node);

/** Where the symbols at a node header's right are, from the right: the action's (when the node
 * has one), then the warnings' (when it has any). Each center's x in the editor's 2D space; the
 * number of symbols. They are one row apart. */
int node_header_symbol_centers(const bNode &node, float r_centers[2], bool r_is_warning[2]);

/** A glass popover at a place of the canvas (editor 2D space) with a title and a text (the
 * backdrop's sample). On the next run-loop turn; it replaces the inspector when that is open. */
void message_popover_at(const ARegion &region,
                        float2 view_point,
                        const std::string &title,
                        const std::string &text);
/** While on, a tap on the compositor's backdrop shows the pixel there (the Sample button). */
bool &backdrop_sample_mode();
/** While on, a drag draws the compositor's viewer border (the Viewer Border button). */
bool &backdrop_border_mode();
/** The backdrop's pixel at `region_px`, as Blender's sample prints it; empty off the picture. */
std::string backdrop_sample_text(const bContext &C, const SpaceNode &snode, const ARegion &region, float2 region_px);

/** A glass popover beside a node with a title and a text (a node's warnings). On the next
 * run-loop turn; it replaces the inspector when that is open. */
void message_popover(const ARegion &region,
                     const bNodeTree &ntree,
                     const bNode &node,
                     const std::string &title,
                     const std::string &text);

/* C2, the Add sheet (`sharit_node_add_sheet.mm`): its operator `SHARIT_OT_node_add_sheet` registered with the
 * node descriptions; the sheet opened for the node editor in `C`'s area and region (its main region). */
}  // namespace blender::ed::sharit::node
namespace blender::ed::sharit {
void node_add_sheet_register();
void node_add_sheet_open(bContext &C);
/** The node just added (from the Add sheet) brought into sight at the region's next draw: the
 * view panned so it lies under the canvas's own views, whole when it fits
 * (`sharit_node_canvas.mm`). */
void node_bring_into_sight(ARegion &region, const bNodeTree &ntree, const bNode &node);
}  // namespace blender::ed::sharit
namespace blender::ed::sharit::node {
}  // namespace blender::ed::sharit::node

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the native node layout. It writes what Blender's layout pass
 * (`node_update_nodetree`) writes, each node's `draw_bounds`, socket locations, panel extents and
 * frame sizes, so Blender's operators, transform and hit-testing keep working, but from the node's
 * declaration and a height per row kind: no `ui::Layout` runs and no block or button is made.
 *
 * Until every row kind has its native height, `layout_check` compares it with Blender's pass on the
 * same tree and puts Blender's values back, so nothing changes for the user while it is built.
 */

#pragma once

#include <functional>
#include <optional>
#include <string>

#include "BLI_math_vector_types.hh"
#include "BLI_span.hh"
#include "BLI_string_ref.hh"
#include "BLI_vector.hh"

namespace blender::ed::sharit::keys {
struct Place;
}

namespace blender {
struct ARegion;
struct PointerRNA;
namespace gpu {
class Texture;
}
struct bContext;
struct bNode;
struct bNodeSocket;
struct bNodeTree;
struct SpaceNode;
namespace nodes {
class LayoutDeclaration;
}
}  // namespace blender

namespace blender::ed::sharit::node {

/* `sharit_node_bodies.mm`: the live rows on the nodes. */
struct BodyRect;
/** After a layout pass, inside Blender's draw: the button areas it placed and how many points one
 * unit of the editor's 2D space is on screen now. Views are made, moved, refreshed and removed on
 * the next run-loop turn; rows are live only where one of Blender's rows is at least 44 pt. */
void bodies_sync(const ARegion &region,
                 const bNodeTree &ntree,
                 Span<BodyRect> bodies,
                 float points_per_view_unit);
/** The canvas went off for the region (the host removed its views). */
void bodies_clear(const ARegion &region);
/** A body's rows are live in the canvas now (its view is there); the region by its place. */
bool bodies_is_live(const keys::Place &place, int32_t node_identifier, int layout_index);

/* `sharit_node_canvas.mm`: the button areas the last native layout pass placed (empty without
 * one), for the drawer: by the tree they belong to. */
Span<BodyRect> layout_last_bodies(const bNodeTree &ntree);
void layout_last_bodies_set(const bNodeTree *ntree, Span<BodyRect> bodies);

/* `sharit_node_rows_image.mm`: the node bodies at medium zoom, as pictures of their rows. */
/**
 * From the canvas' draw: the picture of a body's rows (the panel engine's rows of the body's set
 * at `width_pt`, rendered for `pixels_per_kit_point` on screen), and its size in kit points.
 * Null while it is not there yet: it is rendered on a following run-loop turn and the region is
 * tagged. A picture whose node's values changed is rendered again (the old one shows meanwhile).
 */
gpu::Texture *rows_image(const keys::Place &place,
                         bNodeTree &ntree,
                         bNode &node,
                         int layout_index,
                         float width_pt,
                         float pixels_per_kit_point,
                         float2 &r_size_pt);
/** At the end of a draw: what it asked for is rendered on the next turn; the cache's limit. */
void rows_images_frame_end();
/** From a draw: every picture dropped. */
void rows_images_forget();

/**
 * The height, in view space (pixels at the interface scale, as `NODE_DY`), of a node's buttons:
 * its `draw_buttons` rows (`layout_decl` null, or the declaration's default layout) or another
 * layout item of its declaration. None when the node type has no native rows yet. Set once by the
 * node-body host (the panel engine's row heights of the node's description).
 */
using BodyHeightFn = std::function<std::optional<float>(
    const bNode &node, const nodes::LayoutDeclaration *layout_decl, float width)>;
void layout_body_height_fn_set(BodyHeightFn fn);

/**
 * The height, in view space, of an input's value row (its label and the field for its value) when
 * the node bodies show them natively; none while it is not measured, or when the input shows no
 * value: the layout then gives the row the height Blender's row has. Set once by the node-body
 * host, as #BodyHeightFn.
 */
using InputHeightFn = std::function<std::optional<float>(
    const bNode &node, const bNodeSocket &socket, float width)>;
void layout_input_height_fn_set(InputHeightFn fn);

/** An input's value row among a node's button areas (`BodyRect::layout_index`, the bodies' keys):
 * -2 and below, by the input's index among the node's inputs. (-1 is the node's own buttons, 0
 * and up its declaration's layout items.) */
inline int input_layout_index(const int input_index)
{
  return -2 - input_index;
}
inline bool is_input_layout_index(const int layout_index)
{
  return layout_index <= -2;
}
inline int input_index_of_layout_index(const int layout_index)
{
  return -2 - layout_index;
}

/**
 * Which of the node's own layout items `layout_decl` is: -1 for the default one (the node's
 * `draw_buttons`), else its place among the declaration's other layout items, in declaration order
 * (panels included). The node's description has a section `<IdName>_layout_<n>` for each, as it has
 * `<IdName>_draw_buttons` for the default one.
 */
int layout_item_index(const bNode &node, const nodes::LayoutDeclaration &layout_decl);

/* `sharit_node_body_descriptions.cc` (generated): the node bodies' descriptions. */
/** The description of a panel set of a node's (`node_<IdName>`, `node_<IdName>_ex`,
 * `node_<IdName>_layout_<n>`): false when there is none; `r_json` null when the set is known and
 * shows nothing. */
bool body_description(StringRef set_name, const char **r_json);
/** Registers them with the panel engine (each parsed first); returns how many. */
int body_descriptions_register();

/* `sharit_node_body.cc`: the button areas' heights from the panel engine's rows. */
/** The panel set a node's buttons are described by: `node_<IdName>`, or `node_<IdName>_layout_<n>`
 * for a layout item of its declaration (`layout_index` from #layout_item_index, -1 for none). */
std::string body_set_name(const bNode &node, int layout_index);
/** The set has rows to show: one of the generated descriptions that is not empty, or one written
 * at run time (a custom node's). */
bool body_set_described(StringRef set_name);
/** The carded copy of a body's set, for where its rows sit on glass and not on the node (the
 * node inspector): the same rows without the set's `plain` key. */
std::string body_card_set_name(const bNode &node, int layout_index);

/* The inputs' value rows (`sharit_node_body.cc`). */
/** As Blender's `draw_node_input`: the inputs whose value a node shows while they are not linked. */
bool input_shows_value(const bNode &node, const bNodeSocket &socket);
/** Appends `text` to `out` as a JSON string. */
void json_string(std::string &out, StringRef text);
/** The row of an input's value in the panel engine's format (`inputs[i].default_value` with the
 * input's label; a data-block picker for a pointer), or empty when RNA reaches no value. */
std::string input_row_json(const bNode &node, bNodeSocket &socket);
/** The set of one input's value row alone (plain rows, for the row on the node), registered on its
 * first use under a name made from its text; empty when the input shows no value. */
std::string input_set_name(const bNode &node, bNodeSocket &socket);
/** While true the layout asks for the inputs' native value rows (the canvas with its bodies
 * on); else every socket row has Blender's height. */
void input_rows_enable(bool enable);
/** What a node's panel sets are given as their root `node`: the node, or for a Texture tree's
 * procedural texture nodes the texture they keep their settings in (as Blender's own buttons). */
PointerRNA body_root_pointer(bNodeTree &ntree, bNode &node, int layout_index = -1);
/** Once, at startup: the layout asks this file for the button areas' heights. */
void body_heights_register();
/** Around a layout pass of `region` (inside Blender's draw): what it asks for is measured on the
 * next run-loop turn, and the region is tagged when a height changed. */
void body_heights_begin(const ARegion &region);
void body_heights_end();
/** After a file load: every remembered height is dropped. */
void body_heights_forget();

/** Where a node's buttons go (the area the live rows fill), in view space as `draw_bounds`. */
struct BodyRect {
  int32_t node_identifier;
  /** -1: the node's own buttons; else the n-th layout item of its declaration. */
  int layout_index;
  /** Top left, width and height. */
  float x, y_top, width, height;
};

/** What a layout pass placed and what it could not size natively (one row's height for each). */
struct LayoutReport {
  /** Nodes laid out. */
  int nodes = 0;
  /** The button areas with a native height, in the order laid out. */
  Vector<BodyRect> bodies;
  /** Button areas without a native height (`BodyHeightFn` gave none). */
  int unknown_bodies = 0;
  /** Comment nodes: their text's height is not native yet (their bounds are left as they are). */
  int comments = 0;
};

/**
 * Lays out every node of the tree natively (see the file's comment). The tree's topology cache
 * must be current. Blender's multi-input link counts are written too
 * (`count_multi_input_socket_links`).
 */
void layout_tree(SpaceNode &snode, bNodeTree &ntree, LayoutReport *r_report = nullptr);

/**
 * Development (`sharit_nodes_layoutcheck_`): right after Blender's layout pass for this region
 * (`node_layout_only`), lays the same tree out natively, compares every node with Blender's result
 * and puts Blender's values back. A line per node type that differs, and a total, go to
 * `Documents/run/sharit_nodes_layout.txt` (rewritten whenever the result changes). Returns the
 * number of nodes that differ by more than one row.
 */
int layout_check(const bContext &C, ARegion &region);

}  // namespace blender::ed::sharit::node

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node editors (Classic Touch, style 1; brushes session): the Shader, Geometry
 * Nodes, Compositor and Texture node editors' main region drawn by SHARiT's own canvas (Metal
 * for nodes, sockets, links, frames and zones; the kit's controls where the user edits) over
 * Blender's node trees. Blender keeps all the logic: trees, links and their validation,
 * evaluation, operators, undo and notifiers. Proposal and parity plan:
 * `reports/node_editor_native_proposal.md`.
 *
 * Switch while it is built: `Documents/sharit_nodes_<n>` holding "on" (newest wins). Classic
 * (style 0) is never affected.
 *
 * iOS only; every hook into Blender's files is under `WITH_APPLE_CROSSPLATFORM`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
struct bNode;
}  // namespace blender

namespace blender::ed::sharit {

/**
 * Whether SHARiT's native canvas shows this node editor main region. Asked first in the region's
 * draw; when true, the node editor computes its layout (`node_layout_only`) and calls
 * #node_region_draw instead of drawing.
 */
bool node_region_native(const bContext *C, const ARegion *region);

/**
 * Shows the region's edit tree natively, after Blender's layout pass has written each node's
 * `draw_bounds` and socket locations (read here, so the canvas and Blender's operators agree).
 * False when the shared canvas host doesn't take the region (then Blender draws it).
 */
bool node_region_draw(const bContext *C, ARegion *region);

/**
 * Registers the Node Editor's header and header popover descriptions with SHARiT's panel system
 * (`panel_set_register`), once, when the node editor's space type is registered at startup.
 */
void node_descriptions_register();

/**
 * A node that Blender's link-drag search just added (a link dropped on empty canvas, then a pick
 * in the search) in a node editor the native canvas shows: it stays where it was made (its
 * linked socket at the drop) and the view brings it into sight, with an undo step of its own.
 * Blender instead holds new nodes on the pointer until a click places them
 * (`NODE_OT_translate_attach_remove_on_cancel`), a mouse's way: on a touch screen the pointer is
 * unseen and the canvas hands every touch to the running hold, so the next pan moved the node
 * and a tap threw it to the finger (seen 11-30). True when done (the caller then starts no
 * hold); false where Blender's own way stands (Classic Desktop, Blender's own drawing).
 */
bool node_place_added(bContext &C, bNode &node);

}  // namespace blender::ed::sharit

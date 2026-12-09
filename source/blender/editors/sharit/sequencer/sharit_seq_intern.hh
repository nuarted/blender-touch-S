/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline: what its files share.
 */

#pragma once

#include <memory>

#include "BLI_math_vector_types.hh"

namespace blender {
struct ARegion;
struct ScrArea;
struct bContext;
struct Scene;
struct View2D;
}  // namespace blender

namespace blender::ed::sharit::canvas {
struct CanvasClient;
}

namespace blender::ed::sharit {

/** A strip, or one of its handles, under `view` (frames by channels) as Blender's own click
 * picks it (`pick_strip_and_handle`); false in the ruler's band or on empty space. */
bool seq_strip_at(const Scene &scene, const View2D &v2d, float2 view);

/**
 * A finger's reach for a strip's handle: when Blender's pick finds nothing at `region_px` (empty
 * space beside a strip's end), the nearest handle of a strip in the same channel whose end lies
 * within `reach_px`, at the middle of Blender's own clickable handle zone (so Blender picks that
 * handle, and a drag trims). False when there is none, or Blender picks something there already.
 */
bool seq_handle_reach(const Scene &scene,
                      const ARegion &region,
                      float2 region_px,
                      float reach_px,
                      float2 &r_region_px);

/** A tap at `region_px` as Blender's click there (`SEQUENCER_OT_select`): selects the strip or
 * handle under it, on empty space deselects all; with Shift (#canvas::MOD_SHIFT) it toggles, with
 * Ctrl it selects the strips at the same time, with Alt it ignores connections, as Blender's
 * keymap. */
void seq_select_at(bContext &C, float2 region_px, int modifiers);

/** True while one of Blender's modal operators runs (a transform started from a key or a menu):
 * the touches then go to it. */
bool seq_blender_operator_running();

/** The timeline's tools from Blender's toolbar, in the tool control's order. */
enum class SeqTool { Select, Blade, Slip };
/** The workspace's tool as last noted (`seq_tool_note`). */
SeqTool seq_tool();
/** Notes the workspace's active tool for the gestures (the host asks `forward_to_blender` without
 * a context) and keeps the tool control showing it. */
void seq_tool_note(const bContext &C, const ARegion &region);
/** Sets the workspace's tool (a Blender tool id) in `region`'s context, on the next turn. */
void seq_tool_set(const ARegion &region, const char *idname);
/** The tool control over the timeline's canvas, made once per region. */
void seq_tools_ensure(ARegion &region);

/** The channels column's canvas client (`sharit_seq_channels.mm`). */
std::unique_ptr<canvas::CanvasClient> make_channels_client(ScrArea &area, ARegion &region);
/** The preview region's canvas client (`sharit_seq_preview.cc`). */
std::unique_ptr<canvas::CanvasClient> make_preview_client(ScrArea &area, ARegion &region);

}  // namespace blender::ed::sharit

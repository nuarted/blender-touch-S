/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The native Movie Clip editor for Touch (style 1): `editors/sharit/sharit_clip_editor.mm`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/**
 * Called from `clip_main_region_draw` once the view is set. True when the native canvas drew the
 * region (the callback returns without Blender's drawing); false when Blender draws as always
 * (not Touch, the development switch `sharit_clip_native_off_` on, another view, or one of Blender's
 * popups over the canvas).
 */
bool clip_editor_region_draw(const bContext *C, ARegion *region);

/**
 * Called first in `clip_preview_region_draw` (the Graph and Dopesheet views). True when the native
 * canvas drew the region; false when Blender draws as always.
 */
bool clip_editor_preview_region_draw(const bContext *C, ARegion *region);

/**
 * Called first in `clip_channels_region_draw` (the Dopesheet's channel list). True when the native
 * list shows over the region; false when Blender draws as always.
 */
bool clip_editor_channels_region_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

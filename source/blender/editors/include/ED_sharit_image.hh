/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Image Editor for Touch (style 1): `editors/sharit/sharit_image_editor.mm`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/**
 * Called first thing after the Image Editor's main region sets up its View2D in its draw. True:
 * the native canvas drew the region (Touch with the native Image Editor on); Blender's drawing is
 * skipped. False: Blender draws as always (any other style, a mode or display the native editor
 * doesn't cover yet, or the development switch `sharit_image_native_off_` "on").
 */
bool image_editor_region_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

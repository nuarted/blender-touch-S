/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Text Editor (A5): the text region's text view, behind the development switch
 * `sharit_text_`. Called from the Text Editor's region draw in `space_text.cc`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native text view draws `region` (Touch, the text region with a Text, the switch).
 * When it stops doing so, its canvas host is removed once and Blender draws the region again. */
bool text_region_native(const bContext *C, const ARegion *region);
/** The canvas host draws the region; false when it refuses it (Blender draws it then). */
bool text_region_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

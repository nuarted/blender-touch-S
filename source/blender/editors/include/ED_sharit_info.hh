/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Info editor (A7): the report list, behind the development switch `sharit_info_`.
 * Called from the Info editor's region draw in `space_info.cc`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native report list draws `region` (Touch, the Info region, the switch). When it
 * stops doing so, its canvas host is removed once and Blender draws the region again. */
bool info_region_native(const bContext *C, const ARegion *region);
/** The canvas host draws the region; false when it refuses it (Blender draws it then). */
bool info_region_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

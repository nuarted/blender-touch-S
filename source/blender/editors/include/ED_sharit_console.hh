/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Python Console (A6): the console region, behind the development switch `sharit_console_`.
 * Called from the Python Console's region draw in `space_console.cc`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native console draws `region` (Touch, the console region, the switch). When it
 * stops doing so, its canvas host is removed once and Blender draws the region again. */
bool console_region_native(const bContext *C, const ARegion *region);
/** The canvas host draws the region; false when it refuses it (Blender draws it then). */
bool console_region_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

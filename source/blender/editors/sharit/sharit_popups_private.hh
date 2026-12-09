/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * What Classic Touch's native popups (`sharit_popups.mm`) share with their development self-test
 * (`sharit_popups_check.mm`, bench-only), in the namespace `blender::ed::sharit::popups_private`.
 * Private to those two files; nothing else includes it.
 *
 * The records of the popups shown natively (`NativePopup`, kept in `g_native`) hold Blender's
 * pointers and stay in `sharit_popups.mm`: the self-test asks for what it needs of them through
 * the functions here, one value at a time, and keeps none of it past the step that asked.
 */

#pragma once

#import <Foundation/Foundation.h>

#include <cstddef>
#include <functional>
#include <string>

#include "UI_interface.hh"

namespace blender {
struct ARegion;
struct ScrArea;
struct bContext;
struct wmWindow;
}  // namespace blender

namespace blender::ed::sharit::popups_private {

/* -------------------------------------------------------------------- */
/** \name Helpers of `sharit_popups.mm` the self-test calls
 * \{ */

/** Runs `fn` in the main 3D view's context, as its header's buttons would. */
void in_main_view(bContext *C, const std::function<void(wmWindow *, ScrArea *, ARegion *)> &fn);
/** Each window's popups through Blender's own path, in that window's context; SHARiT's records
 * go with them. */
void close_all_blender_popups(bContext *C);
/** Self-test only: the guard off, to show the test's pointer move does reach the close. */
extern bool g_hold_off;

/** \} */

/* -------------------------------------------------------------------- */
/** \name The popups shown natively, read and acted on one value at a time
 *
 * `i`: a popup's number among those shown natively, 0 to `popups_native_count()` - 1 (not
 * checked, as an index into the list was not).
 * \{ */

/** Whether Classic Touch's native popups are on (the file's own switch). */
bool switch_on();
/** Popup `i`'s (hidden) region, and its window. */
ARegion *native_region(size_t i);
wmWindow *native_win(size_t i);
/** Popup `i`'s handle's `menuretval` (0: still open for Blender). */
int native_menuretval(size_t i);
/** Where popup `i` opened, in window pixels. */
void native_opened_at(size_t i, int r_xy[2]);
/** Whether a native submenu is open (a popup with a parent; the last of them), and its region. */
bool native_submenu(ARegion **r_region);
/** How many of the kit's menus are up. */
NSUInteger menus_count();
/** Picks item `index` of the native popup on `region`, as a tap on it does. */
void native_pick(ARegion *region, size_t index);
/** Cancels the native popup on `region`, as a tap outside it does. */
void native_cancel(ARegion *region);
/** Whether a menu's button is an item (one that runs something when picked). */
bool native_is_item(const ui::Button &but);

/** The region of the pie shown (null: none). */
ARegion *pie_region();
/** The region of the popover shown (null: none), whether its rows are a described set's, and
 * its panel. */
ARegion *popover_region();
bool popover_described();
const std::string &popover_panel();

/** \} */

}  // namespace blender::ed::sharit::popups_private

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * -=S=- Touch on Android: Blender's half of the native controls (`sharit/android`).
 */

#pragma once

#include <string>

namespace blender {
struct ARegion;
struct bContext;
struct wmEvent;
namespace ui {
struct Block;
struct PopupBlockHandle;
}  // namespace ui
}

namespace blender::ed::sharit::android {

/** Once per main loop turn: runs the commands the Java controls sent and tells them what to
 * show (the running tool's bar). */
void tick(bContext *C);

/** Whether the running tool's bar is offered (`sharit_running_tool.cc` asks). */
bool touch_bar_enabled();

/** The Outliner's main region drawn natively (`sharit_android_outliner.cc`): true when Blender
 * draws nothing there but its background. */
bool outliner_region_draw(const bContext *C, ARegion *region);

/** `o\t...` commands from the Java Outliner; false for others. */
bool outliner_command(bContext *C, const std::string &command);

/** `popup_block_create`, once the block is built: true when the menu shows natively
 * (`sharit_android_popups.cc`); Blender's popup stays open, its region hidden. */
bool popup_block_native(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block);
/** `popup_handler`, first: true when a native menu's popup is to ignore `event` (a pointer's). */
bool popup_event_held(ui::PopupBlockHandle *menu, const wmEvent *event);
/** Each tick: tells Java of the native menus Blender closed. */
void popups_tick(bContext *C);
/** `m\t...` commands from the Java menus; false for others. */
bool popups_command(bContext *C, const std::string &command);
/** `editors` and `editors_pick <id>` from the right column's Editors list. */
bool editors_command(bContext *C, const std::string &command);

}  // namespace blender::ed::sharit::android

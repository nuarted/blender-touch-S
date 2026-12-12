/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * -=S=- Touch on Android: Blender's half of the native controls (`sharit/android`).
 */

#pragma once

#include <cstddef>
#include <string>

namespace blender {
struct ARegion;
struct bContext;
struct wmEvent;
namespace ui {
struct Block;
struct Button;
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

/** A number field's text edit begins (`textedit_begin`): true when the native number pad
 * (`sharit_android_numpad.cc`) takes it instead of the platform keyboard. */
bool number_pad_begin(
    bContext *C, ARegion *region, ui::Button *but, char *edit_string, size_t maxncpy);
/** The text edit of `but` ended (`textedit_end`): the pad closes if it is still open. */
void number_pad_end(const ui::Button *but);
/** `numpad\t<1|0>[\t<text>]` from the Java pad; false for others. */
bool numpad_command(bContext *C, const std::string &command);

/** `WM_OT_splash`: true when the native welcome sheet stands in for Blender's splash
 * (`sharit_android_welcome.cc`). */
bool splash_native(bContext *C);
/** `welcome\t...` from the Java welcome sheet; false for others. */
bool welcome_command(bContext *C, const std::string &command);

/** Each tick: the main 3D view's asset shelf for the native shelf (`sharit_android_shelf.cc`). */
void shelf_tick(bContext *C);
/** `shelf\t...` from the Java shelf; false for others. */
/** `sharit_android_drag.cc`: the drag feedback goes once Blender has no drag. */
void drag_tick(bContext *C);
/** `sharit_android_view_text.cc`: no readouts left over another editor. */
void view_text_tick();
/** The pane bars (`sharit_android_editors.cc`): the drawer's and a full screen editor's. */
void pane_bar_tick(bContext *C);
/** The drawer's pane bar shows the described header of an editor of `spacetype` (0: none):
 * false when that editor has none (`sharit_android_panels.cc`). */
bool drawer_header_set(short spacetype);
/** The native frame strips (`sharit_android_strip.cc`): described each tick; Java's touches. */
void strip_tick(bContext *C);
bool strip_command(bContext *C, const std::string &command);
/** The animation editors' channels as a native list (`sharit_android_channels.cc`). */
void channels_tick(bContext *C);
bool channels_command(bContext *C, const std::string &command);
/** The node editors' tool control and the backdrop's buttons (`sharit_android_nodes.cc`). */
void nodes_tick(bContext *C);
bool nodes_command(bContext *C, const std::string &command);
/** Gamepad navigation of the largest 3D Viewport (`sharit_android_gamepad.cc`). */
void gamepad_tick(bContext *C);
bool gamepad_command(bContext *C, const std::string &command);
/** The axis puck while a transform runs (`sharit_android_axis.cc`, -=S=- beta 1.04). */
void axis_tick(bContext *C);
bool axis_command(bContext *C, const std::string &command);
/** The brush pie (`sharit_android_brushpie.cc`, -=S=- beta 1.04). */
void brushpie_tick(bContext *C);
/** The dock's Outliner or Properties editor made when the screen has none. */
void dock_editor_ensure(bContext *C, int spacetype);
/** The drawer's Timeline made when the screen has no editor for the drawer. */
void drawer_ensure(bContext *C);
bool brushpie_command(bContext *C, const std::string &command);
/** `sharit_android_files.cc`: the native file sheet's answers. */
bool files_command(bContext *C, const std::string &command);
bool shelf_command(bContext *C, const std::string &command);

}  // namespace blender::ed::sharit::android

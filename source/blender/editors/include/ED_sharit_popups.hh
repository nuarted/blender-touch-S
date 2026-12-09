/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * Classic Touch's native popups: every popup Blender
 * builds goes through `popup_block_create`; there SHARiT may present it with the kit's controls
 * instead. Blender's popup stays open and sound underneath (its handler, its context, its return
 * path); only its region is hidden, and the item picked runs through Blender's own button code.
 *
 * Gated: interface style 1 (Classic Touch) with its frame on; the development switch
 * `touch_popups_off_` turns it off. The main window only.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
struct wmEvent;
}  // namespace blender

namespace blender::ui {
struct Block;
struct PopupBlockHandle;
}  // namespace blender::ui

namespace blender::ed::sharit {

/** `popup_block_create`, once the block is built. Returns true when SHARiT presents it. */
bool popup_block_native(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block);

/** `popup_handler`, first: true when SHARiT holds `event` back from a popup it shows natively.
 * Pointer events (a trackpad's or the Pencil's hover, a wheel, a click) are the native menu's,
 * not the hidden region's: they would highlight or open its unseen items, or close it as the
 * pointer leaves its rectangle (#BLOCK_MOVEMOUSE_QUIT). A press that still reaches Blender
 * closes the menu (cancel), as a click outside a menu does. Keys and timers go through. */
bool popup_event_held(bContext *C, ui::PopupBlockHandle *menu, const wmEvent *event);

/** `searchbox_create_generic`: how many results a search box holds when SHARiT shows them in a
 * native list (which scrolls them itself); 0 when Blender draws the box (every other interface,
 * a search SHARiT doesn't show natively): Blender's own ten. */
int search_native_item_count(const bContext *C);

/** Classic Touch, the last input a finger: the pointer move that leaves a highlighted button
 * also enters the button under it (`region_handler`), since a finger's tap is one move and a
 * press. False in the other interfaces and for a mouse, trackpad or Pencil. */
bool finger_move_enters_button();

/** `foreach_semi_modal_but_as_active`: true when a popup's field that Blender keeps in text
 * entry from the moment the popup opens (a search field forced "semi-modal active") waits for
 * a tap. Only in Classic Touch with
 * its frame on, with no hardware keyboard connected, and only for a popup that holds the field
 * beside other content (the brush popup, a data-block picker): a popup that is there to be typed
 * in (a search, a rename) starts in text entry as in Blender. */
bool popup_skips_text_entry_on_open(const bContext *C, const ARegion *region, const ui::Block *block);

}  // namespace blender::ed::sharit

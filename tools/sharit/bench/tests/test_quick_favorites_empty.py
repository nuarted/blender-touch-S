# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Decision 40 (Touch looks native throughout): the Quick Menu with no Quick Favorites yet is the
native glass menu, not Blender's drawn popup. Blender's menu then holds text only
(`screen_user_menu.cc`: "No menu items found", "Right click on buttons to add them to this
menu"), which Touch's menu took for nothing to show and left to Blender (`sharit_popups.mm`,
`supported`); now its lines are dimmed rows that do nothing when tapped. Quick Favorites' own
lines say "Right click on buttons", which Touch has no way to do (its hold menus have no Add to
Quick Favorites): the row says the state only, "No Quick Favorites Yet" (the master, 12-06; HIG).

Opened as a person does on the bench: the controller's left button (the same path as the puck's
Quick Menu key, `touch_quick_menu_open`). The factory startup's preferences have no Quick
Favorites."""

import time

EMPTY = "No Quick Favorites Yet"


def _rows(b):
    return [v for v in b.find(cls="SKOverlayRowCell") if v.visible[2] > 0]


def test_the_empty_quick_menu_is_the_native_menu(b):
    try:
        b.gamepad()
        assert not [v for v in b.views() if v.cls in b.POPUP_CLASSES], "a popup is open already"
        # A tap: let go well before the puck's hold time (0.35 s opens the mode's pie).
        b.gamepad(buttons=("left",), hold=0.12)
        row = b.wait_for(text=EMPTY, cls="SKOverlayRowCell", timeout=6.0)
        assert [v for v in b.views() if v.cls in b.POPUP_CLASSES], "not in the native menu"
        texts = [v.text for v in _rows(b)]
        # (One row, the state: Blender's heading and its "Right click" lines are not shown.)
        assert texts == [EMPTY], texts

        # A line does nothing: the menu stays.
        b.tap(row, settle=0.5)
        assert b.find(text=EMPTY, cls="SKOverlayRowCell"), "a tap on a line closed the menu"

        # A tap outside closes it, and Blender's popup goes with it.
        # (Above the menu when it sits low, below it otherwise: on the 3D view, clear of the bars.)
        x, y, w, h = b.one(cls="SKMenuPopover").frame
        b.tap((x + w / 2.0, y - 120.0 if y > 400.0 else y + h + 120.0), settle=0.6)
        b.wait_gone(text=EMPTY, cls="SKOverlayRowCell", timeout=4.0)
        b.wait_until(lambda: not [x for x in b.blender_ui() if not x.get("area")],
                     timeout=4.0, what="Blender's popup closed too")
    finally:
        b.gamepad_off()

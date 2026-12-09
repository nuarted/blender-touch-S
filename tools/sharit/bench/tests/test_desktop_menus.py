# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Classic Desktop's window bar has Touch's Menus button beside the S (the user, 12-06: "bring
the hamburger menu that we have that has that information in it over to the desktop mode"):
the S menu holds only the app's own items since 12-06, so File, Edit, Render, Window and Help
are reached from it (`space_topbar.py`: `TOPBAR_MT_editor_menus`, `TOPBAR_MT_sharit_menus`).

By touch, at the buttons Blender lays out (`blender_ui`, a menu button's `menu`), and read from
Blender: the menus it lists and the File menu's own operators."""

import time


def _buttons(b):
    return [(block, but) for block in b.blender_ui() for but in block.get("buttons", [])]


def _menu_button(b, menu):
    found = [but for block, but in _buttons(b)
             if but.get("menu") == menu and but.get("shown", 1)]
    return found[0] if found else None


def _centre(but):
    x, y, w, h = but["f"]
    return (x + w / 2.0, y + h / 2.0)


def test_desktop_shows_the_menus_button_and_its_file_menu_opens(b):
    b.reset("CLASSIC")
    try:
        b.wait_until(lambda: _menu_button(b, "TOPBAR_MT_sharit_menus"), timeout=8.0,
                     what="Desktop's Menus button")
        s = _menu_button(b, "TOPBAR_MT_blender")
        menus = _menu_button(b, "TOPBAR_MT_sharit_menus")
        assert s is not None, "the S button"
        # Beside the S, to its right, in the same row.
        assert menus["f"][0] > s["f"][0] and abs(_centre(menus)[1] - _centre(s)[1]) < 4.0, \
            (s["f"], menus["f"])

        b.tap(_centre(menus), settle=0.6)
        b.wait_until(lambda: _menu_button(b, "TOPBAR_MT_file"), timeout=6.0,
                     what="the Menus list")
        listed = [but.get("menu") for _, but in _buttons(b) if but.get("menu")]
        for menu in ("TOPBAR_MT_file", "TOPBAR_MT_edit", "TOPBAR_MT_render",
                     "TOPBAR_MT_window", "TOPBAR_MT_help"):
            assert menu in listed, (menu, listed)

        b.tap(_centre(_menu_button(b, "TOPBAR_MT_file")), settle=0.6)

        def file_open():
            ops = {but.get("op") for _, but in _buttons(b)}
            return "wm.open_mainfile" in ops and "wm.save_mainfile" in ops
        b.wait_until(file_open, timeout=6.0, what="the File menu (Open, Save)")
    finally:
        b.reset("TOUCH")

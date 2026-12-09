# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A native menu row's context menu by the Pencil's squeeze (the user, 12-07: "in Blender it
would be a right click and you could add it to your quick menu ... if you have something in
the menu hovering with your pencil ... squeeze the pencil and then have an option to add it to
your quick menu ... or just have the options you would if you were to right click in regular
Blender").

From Blender's sources: a menu item's right click runs `popup_context_menu_for_button`
(`interface_context_menu.cc`), whose menu holds "Add to Quick Favorites" (or "Remove from Quick
Favorites" when the item is one), then shortcut and manual items; Quick Favorites is
`SCREEN_MT_user_menu` (`screen_user_menu.cc`), the Quick Menu of the puck and of the
controller's left button. Quad Sphere is `mesh.primitive_quad_sphere_add` in Add > Mesh
(`space_view3d.py`, `VIEW3D_MT_mesh_add`).

By touch and the bench's hover (`b.hover`, the list's own hover handler: the bench cannot make
UIKit's hover event), read from Blender (the objects) and from the native menus."""

import time

ROW = "SKOverlayRowCell"
OBJECTS = "result = sorted(o.name for o in bpy.data.objects)"


def _rows(b):
    return [v.text for v in b.find(cls=ROW) if v.visible[2] > 0]


def _open_mesh_menu(b):
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Add", cls=ROW))
    b.tap(b.wait_for(text="Mesh", cls=ROW))
    return b.wait_for(text="Quad Sphere", cls=ROW, timeout=6.0)


def _close_menus(b):
    for _ in range(3):
        if not [v for v in b.views() if v.cls in b.POPUP_CLASSES]:
            return
        b.tap(b.view3d_point(0.3, 0.85), settle=0.6)


def _squeeze_on(b, row):
    b.hover(row.center)
    time.sleep(0.4)
    b.pencil_squeeze(row.center, phases=(0, 2))


def _quick_menu(b):
    """The Quick Menu as the controller's left button opens it."""
    b.gamepad()
    # A tap: let go well before the puck's hold time (0.35 s, which opens the mode's pie
    # instead; the bench's own press and release can stretch a 0.25 s press past it).
    b.gamepad(buttons=("left",), hold=0.12)
    b.wait_until(lambda: [v for v in b.views() if v.cls in b.POPUP_CLASSES], timeout=5.0,
                 what="the Quick Menu open")
    time.sleep(0.4)
    return _rows(b)


def _remove_if_there(b):
    """Quad Sphere taken out of Quick Favorites again (the test's own clean-up, by the same
    route: its context menu's Remove)."""
    try:
        if "Quad Sphere" in _quick_menu(b):
            _squeeze_on(b, b.one(text="Quad Sphere", cls=ROW))
            b.tap(b.wait_for(text="Remove from Quick Favorites", cls=ROW, timeout=5.0), settle=0.6)
    finally:
        _close_menus(b)
        b.gamepad_off()


def test_the_squeeze_on_a_hovered_row_adds_it_to_quick_favorites_and_removes_it(b):
    b.reset()
    try:
        assert "Quad Sphere" not in _quick_menu(b), "Quad Sphere is a Quick Favorite already"
        _close_menus(b)
        b.gamepad_off()

        # The squeeze on Quad Sphere, lit by the hover: Blender's context menu, native.
        _squeeze_on(b, _open_mesh_menu(b))
        add = b.wait_for(text="Add to Quick Favorites", cls=ROW, timeout=5.0)
        shown = _rows(b)
        assert not [v for v in b.find(cls="UIButton", text="Done")], "a Blender window opened"
        b.tap(add, settle=0.8)
        _close_menus(b)

        # The Quick Menu lists it, and "No Quick Favorites Yet" is gone; picked, it adds one.
        listed = _quick_menu(b)
        assert "Quad Sphere" in listed and "No Quick Favorites Yet" not in listed, listed
        before = b.py(OBJECTS)
        b.tap(b.one(text="Quad Sphere", cls=ROW), settle=0.8)
        b.wait_until(lambda: len(b.py(OBJECTS)) == len(before) + 1, timeout=5.0,
                     what="a quad sphere added from the Quick Menu")
        b.gamepad_off()

        # Remove from Quick Favorites, from the Quick Menu's own row.
        _quick_menu(b)
        _squeeze_on(b, b.one(text="Quad Sphere", cls=ROW))
        b.tap(b.wait_for(text="Remove from Quick Favorites", cls=ROW, timeout=5.0), settle=0.8)
        _close_menus(b)
        assert "Quad Sphere" not in _quick_menu(b), "still a Quick Favorite"
        print("context menu rows:", shown)
    finally:
        _close_menus(b)
        b.gamepad_off()
        _remove_if_there(b)


def test_a_finger_resting_on_a_row_opens_its_context_menu_and_picks_nothing(b):
    """Without a Pencil (the master, 12-07, iPadOS's own context-menu timing): a finger resting
    still on a row for 0.6 s opens the same context menu, and its release picks nothing; a tap
    still picks (the menus' other tests)."""
    b.reset()
    try:
        row = _open_mesh_menu(b)
        before = b.py(OBJECTS)
        x, y = row.center
        b.touch([(0, 1, "b", x, y)] + [(t, 1, "m", x, y) for t in range(100, 1000, 100)] +
                [(1000, 1, "e", x, y)])
        b.wait_for(text="Add to Quick Favorites", cls=ROW, timeout=5.0)
        time.sleep(0.5)
        assert b.py(OBJECTS) == before, "the release picked Quad Sphere"
    finally:
        _close_menus(b)

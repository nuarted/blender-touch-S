"""A submenu Blender builds by a function, not from a menu type (Touch).

The old popups self-test (`sharit_popups_check.mm`, "submenu, cancelled" / "submenu, picked")
asks for the Select menu's "Select All by Type" submenu by calling the popup's pick function
itself, and since the menus open their submenus beside the row (12-02) reports that it does not
open. Here the same submenu is opened as a person opens it, and one of its rows is picked.

Blender's behaviour (`space_view3d.py`, `VIEW3D_MT_select_object`:
`layout.operator_menu_enum("object.select_by_type", "type", text="Select All by Type")`): the
row opens a submenu of the operator's `type` items; picking Mesh runs
`object.select_by_type(type='MESH')`, which selects every mesh object (and, with `extend` off,
nothing else)."""

import time

ROW = "SKOverlayRowCell"
SELECTED = "result = sorted(o.name for o in bpy.context.view_layer.objects if o.select_get())"


def _menu(b):
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Select", cls=ROW))
    return b.wait_for(text="Select All by Type", cls=ROW, timeout=5.0)


def test_select_all_by_type_opens_beside_and_picks(b):
    b.reset()
    b.py("import bpy\nbpy.ops.object.select_all(action='DESELECT')\nbpy.ops.ed.undo_push(message='nothing selected')")
    assert b.py(SELECTED) == []
    b.tap(_menu(b))
    b.tap(b.wait_for(text="Mesh", cls=ROW, timeout=5.0))
    b.wait_until(lambda: b.py(SELECTED) == ["Cube"], what="every mesh selected (the cube)")
    b.wait_until(lambda: not b.find(cls=ROW), what="the menus closed")


def test_a_tap_outside_closes_it_and_nothing_runs(b):
    b.reset()
    b.py("import bpy\nbpy.ops.object.select_all(action='DESELECT')\nbpy.ops.ed.undo_push(message='nothing selected')")
    b.tap(_menu(b))
    b.wait_for(text="Mesh", cls=ROW, timeout=5.0)
    time.sleep(0.4)
    b.tap(b.view3d_point(0.5, 0.85))
    b.wait_until(lambda: not b.find(cls=ROW), what="the menus closed")
    assert b.py(SELECTED) == []

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The native 3D sidebar's Item tab: the Transform panel's own buttons, run through Blender
(interface, 12-09; the user: the sidebar "all redone in liquid glass").

Blender's Transform panel (`view3d_buttons.cc`) draws Dimensions in Object Mode and the edit
modes' Median as its own number buttons on C memory, not settings: the block's handle function
(`do_view3d_region_buttons`) applies them. The layout reader reads each as a row that runs the
button as a click does (`layout_reader_button_apply`, Blender's `button_execute_value`): the value
limited as Blender limits a typed one, the button's functions and the handle function after it,
and the click's undo step. Every value here is read back from Blender's data, never from the
row."""

import time

N_OPEN = "result = [a.spaces.active.show_region_ui for a in bpy.context.window.screen.areas " \
         "if a.type == 'VIEW_3D']"
OBJECT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
          "bpy.ops.object.mode_set(mode='OBJECT')\nresult = bpy.context.mode")
EDIT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
        "bpy.ops.object.mode_set(mode='EDIT')\nresult = bpy.context.mode")
CUBE = "bpy.data.objects['Cube']"
# The cube's bounding box width on X in its own space (the dimension at scale 1).
BOX_X = ("_b = [v[0] for v in %s.bound_box]\nresult = max(_b) - min(_b)\n" % CUBE)
VERTS_X = ("import bmesh\n_bm = bmesh.from_edit_mesh(bpy.context.edit_object.data)\n"
           "result = [[v.co.x, v.select] for v in _bm.verts]\n")
# The vertices on the cube's +X side selected, the others not.
SELECT_PLUS_X = ("import bmesh\n_ob = bpy.context.edit_object\n"
                 "_bm = bmesh.from_edit_mesh(_ob.data)\n"
                 "for _v in _bm.verts:\n    _v.select_set(_v.co.x > 0.0)\n"
                 "_bm.select_flush_mode()\nbmesh.update_edit_mesh(_ob.data)\n"
                 "bpy.ops.ed.undo_push(message='select +X')\nresult = 1\n")


def _open_sidebar(b):
    """N, as on a keyboard: Blender's own switch; the native panel follows it."""
    if not any(b.py(N_OPEN)):
        b.key("n")
    return b.wait_for(timeout=6.0, ident="view3d-sidebar")


def _item_tab(b):
    strip = b.one(ident="view3d-sidebar.tabs")
    b.tap(b.one(text="Item", cls="SKTabButton", inside=strip), settle=0.6)


def _blender_fields(b, label):
    """The panel's own number buttons called `label`, top to bottom (scrolled out of sight
    too)."""
    side = b.one(ident="view3d-sidebar")
    out = [v for v in b.find(cls="SKNumberField", inside=side, shown=False)
           if (v.get("id") or "").startswith("blender_button:VIEW3D_PT_transform:")
           and (v.get("l") == label or v.get("t") == label)]
    return sorted(out, key=lambda v: v.frame[1])


def _reach(b, field):
    """`field` scrolled into reach in the sidebar's panels, as a finger scrolls to it."""
    panels = b.one(ident="view3d-sidebar.panels")
    return b.scroll_to(b.first(cls="SKScrollView", inside=panels), ident=field.get("id"))


def _close(a, b_, tol=1e-4):
    return abs(a - b_) <= tol


def test_dimensions_x_typed_scales_the_object_and_one_undo_takes_it_back(b):
    b.reset()
    assert b.py(OBJECT) == "OBJECT"
    _open_sidebar(b)
    _item_tab(b)
    box_x = b.py(BOX_X)
    scale0 = b.value("%s.scale[:]" % CUBE)
    # (A step of its own before: one undo after the edit must land exactly here.)
    b.py("%s.location.z = 0.25\nbpy.ops.ed.undo_push(message='marker')\nresult = 1" % CUBE)
    fields = _blender_fields(b, "X")
    assert fields, "no native Dimensions X (Blender's own button) in the Item tab"
    b.type_number(_reach(b, fields[-1]), "3")
    b.wait_until(lambda: _close(b.value("%s.dimensions[0]" % CUBE), 3.0), timeout=5.0,
                 what="the cube 3 m wide on X")
    # As Blender's own field: the scale, from the bounding box, Y and Z as they were.
    scale = b.value("%s.scale[:]" % CUBE)
    assert _close(scale[0], 3.0 / box_x), "scale X %.5f, Blender's field gives %.5f" % (
        scale[0], 3.0 / box_x)
    assert _close(scale[1], scale0[1]) and _close(scale[2], scale0[2]), scale
    # One undo step, and one only: back to the marker's state.
    b.key("z", cmd=True)
    b.wait_until(lambda: _close(b.value("%s.scale[0]" % CUBE), scale0[0]), timeout=5.0,
                 what="one undo putting scale X back")
    assert _close(b.value("%s.location.z" % CUBE), 0.25), \
        "one undo went past the edit's own step (the marker's location is gone)"


def test_dimensions_under_the_minimum_is_limited_as_blender_limits_it(b):
    b.reset()
    assert b.py(OBJECT) == "OBJECT"
    _open_sidebar(b)
    _item_tab(b)
    fields = _blender_fields(b, "Y")
    assert fields, "no native Dimensions Y in the Item tab"
    # Blender's Dimensions buttons take 0 at least (`v3d_object_dimension_buts`: 0 to FLT_MAX);
    # a typed -2 is 0 there.
    b.type_number(_reach(b, fields[-1]), "-2")
    b.wait_until(lambda: _close(b.value("%s.dimensions[1]" % CUBE), 0.0), timeout=5.0,
                 what="Dimensions Y limited to Blender's minimum, 0")
    assert b.value("%s.scale[1]" % CUBE) >= 0.0


def test_median_x_typed_moves_the_selected_vertices_by_the_difference(b):
    b.reset()
    assert b.py(EDIT) == "EDIT_MESH"
    b.py(SELECT_PLUS_X)
    before = b.py(VERTS_X)
    selected = [x for x, s in before if s]
    assert selected, "nothing selected"
    median = sum(selected) / len(selected)
    _open_sidebar(b)
    _item_tab(b)
    fields = _blender_fields(b, "X")
    assert fields, "no native Median X (Blender's own button) in the Item tab"
    b.type_number(_reach(b, fields[0]), "1.5")
    shift = 1.5 - median
    b.wait_until(lambda: _close(b.py(VERTS_X)[0][0], before[0][0] + (shift if before[0][1] else 0.0)),
                 timeout=5.0, what="the selected vertices moved")
    after = b.py(VERTS_X)
    for (x0, s), (x1, _) in zip(before, after):
        assert _close(x1, x0 + shift if s else x0), (x0, x1, s, shift)
    b.key("z", cmd=True)
    b.wait_until(lambda: [round(x, 5) for x, _ in b.py(VERTS_X)] ==
                 [round(x, 5) for x, _ in before], timeout=5.0,
                 what="one undo putting the vertices back")
    b.py(OBJECT)


def test_the_rows_show_what_blenders_buttons_show(b):
    """A length in the scene's units, at the button's precision: Blender's own text."""
    b.reset()
    assert b.py(OBJECT) == "OBJECT"
    _open_sidebar(b)
    _item_tab(b)
    fields = _blender_fields(b, "X")
    assert fields
    shown = _reach(b, fields[-1]).get("v") or ""  # (Its text: the accessibility value.)
    blender = b.py("import bpy.utils.units as _u\n_s = bpy.context.scene.unit_settings\n"
                   "result = _u.to_string(_s.system, 'LENGTH', %s.dimensions[0] * _s.scale_length,"
                   " precision=4, split_unit=_s.use_separate)\n" % CUBE)
    assert shown.replace(" ", "") == str(blender).replace(" ", ""), (shown, blender)

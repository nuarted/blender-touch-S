# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Adjust Last Operation after a Move, by touch: each kind of control in it (a switch, a number
field, a pull-down) changes the Move's setting and Blender repeats the Move with
it, as its own redo panel does (`ED_undo_operator_repeat`).

From Blender's sources: the manual's `interface/undo_redo.rst` ("Adjust Last Operation": tweak
the last operator's parameters after running it); the Move tool's entry in
`space_toolsystem_toolbar.py` (`_defs_transform.translate`: `transform.translate`, gizmo
`VIEW3D_GGT_xform_gizmo`, keymap "3D View Tool: Move"); that keymap in `blender_default.py`
(`km_3d_view_tool_move`: `transform.translate` on a click-drag in the 3D view, release_confirm).
The Move is a Pencil drag starting on the selected vertex, where the tool's gizmo sits.

Seen 11-30 on the iPad: any change in the panel crashed (the repeat ran from SHARiT's queue with
no area and no region in the context)."""

import time

import test_edit_tools as t

LAST = "_o = bpy.context.window_manager.operators[-1]\n"
WHERE = "_o = bpy.context.object\n_o.update_from_editmode()\nresult = [list(v.co) for v in _o.data.vertices]"


def _near(a, b, eps=1e-4):
    return all(abs(x - y) < eps for x, y in zip(a, b))


def _moved(b, setup=None):
    """Edit Mode on the cube; vertex 4 moved by a Pencil drag with the Move tool; the panel open.
    Returns the vertices before the Move."""
    t._edit(b)
    if setup:
        b.py(setup)
    t._choose(b, "builtin.move")
    before = b.py(WHERE)
    start = t._vertex_point(b, 4)
    b.pencil_tap(start)
    b.wait_until(lambda: b.py(t.SELECTED) == [4], what="vertex 4 selected")
    time.sleep(0.4)
    b.pencil_path([start, (start[0] + 60, start[1] - 40), (start[0] + 120, start[1] - 80)], ms=700)
    b.wait_until(lambda: b.py(WHERE)[4] != before[4], what="vertex 4 moved")
    b.wait_until(lambda: b.py(LAST + "result = _o.bl_idname") == "TRANSFORM_OT_translate",
                 what="the Move as the last operation")
    b.tap(b.one(text="Adjust Last Operation", cls="SKButton"))
    b.wait_for(text="Move X", cls="SKNumberField")
    return before


def _alive_and_last(b):
    assert b.py(LAST + "result = _o.bl_idname") == "TRANSFORM_OT_translate", \
        "the Move is no longer the last operation"


def test_a_number_field_repeats_the_move_with_its_value(b):
    before = _moved(b)
    b.type_number(b.one(text="Move X", cls="SKNumberField"), "1")
    b.wait_until(lambda: abs(b.py(LAST + "result = _o.properties.value[0]") - 1.0) < 1e-4,
                 what="Move X 1 (it is %r)" % b.py(LAST + "result = list(_o.properties.value)"))
    value = b.py(LAST + "result = list(_o.properties.value)")
    want = [before[4][i] + value[i] for i in range(3)]
    b.wait_until(lambda: _near(b.py(WHERE)[4], want),
                 what="vertex 4 at its place before the Move plus %r (it is %r)" % (value, b.py(WHERE)[4]))
    _alive_and_last(b)



def test_a_switch_repeats_the_move_with_it(b):
    """Proportional Editing on (Blender: the Move's use_proportional_edit). The scene's
    Proportional Size is 5 before the Move (`transform.cc` saves it into the Move's settings): with
    the switch on the neighbours follow vertex 4, so the Move was repeated with it."""
    before = _moved(b, setup="bpy.context.scene.tool_settings.proportional_size = 5.0")
    assert abs(b.py(LAST + "result = _o.properties.proportional_size") - 5.0) < 1e-4
    b.tap(b.one(text="Proportional Editing", cls="SKSwitch"))
    b.wait_until(lambda: b.py(LAST + "result = _o.properties.use_proportional_edit") is True,
                 what="Proportional Editing on")
    _alive_and_last(b)
    b.wait_until(lambda: [i for i, (p, q) in enumerate(zip(b.py(WHERE), before)) if i != 4 and not _near(p, q)],
                 what="other vertices following vertex 4 with Proportional Editing on")
    _alive_and_last(b)


def test_the_panel_shows_the_settings_blenders_redo_panel_shows(b):
    """Blender's redo panel draws an operator's settings through the operator's `poll_property`
    (`interface_template_operator_property.cc`, `layout_operator_buts_poll_property`). The Move's
    (`transform_ops.cc`, `transform_poll_property`) hides every `constraint*` setting of a
    transform that has an Orientation (`orient_type`): no Constraint Axis toggles after a Move.
    SHARiT's panel listed them, showing X, Y and Z."""
    _moved(b)
    panel = b.one(ident="SHARIT_PT_last_operator")
    for axis in ("X", "Y", "Z"):
        assert not b.find(text=axis, cls="SKToggleButton", inside=panel), \
            "the Move's panel shows Constraint Axis %s (Blender's hides it)" % axis
    assert not b.find(contains="Constraint", inside=panel), "the Move's panel shows Constraint Axis"
    # The settings it does show stay (Move X, Orientation, Proportional Editing).
    assert b.find(text="Move X", cls="SKNumberField", inside=panel)
    assert b.find(text="Orientation", cls="SKPullDownButton", inside=panel)
    assert b.find(text="Proportional Editing", cls="SKSwitch", inside=panel)


def test_a_pull_down_repeats_the_move_with_its_choice(b):
    before = _moved(b)
    moved = b.py(WHERE)[4]
    b.system_menu(b.one(text="Orientation", cls="SKPullDownButton"), pick="Local")
    b.wait_until(lambda: b.py(LAST + "result = _o.properties.orient_type") == 'LOCAL',
                 what="Orientation Local")
    _alive_and_last(b)
    # (The cube is not rotated: Local is Global for it, the vertex stays where the Move put it.)
    assert _near(b.py(WHERE)[4], moved), "vertex 4 left its place (%r, was %r)" % (b.py(WHERE)[4], moved)
    assert not _near(moved, before[4])

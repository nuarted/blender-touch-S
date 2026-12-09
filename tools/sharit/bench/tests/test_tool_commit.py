# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Decision 41 (the user, 12-06): "L3 and Squeeze should both be able to commit any modeling
tool ... commit the tool and exit and go back to selection mode ... I need a commit button for
the tools so I can exit them and model freely."

In Touch, outside Sculpt Mode, the Pencil's squeeze and the controller's stick click (L3):
- a running tool operation is confirmed as Blender's Enter does (Enter is the confirm of the
  Transform, Bevel and Knife modal keymaps, `blender_default.py`; the inset and loop cut modals
  take it too); the knife's squeeze while a line is drawn only ends the line;
- then, and when a tool is merely active, the selection tool last used is active (Select Box at
  first);
- with a selection tool active and nothing running, the pie opens as before;
- Sculpt Mode: unchanged (the squeeze opens its pie).

Read from Blender: the active tool (`WorkSpace.tools`), the window's modal operators, the edit
mesh's edges, the last operator registered (a confirmed operator is, a cancelled one is not)."""

import time

import test_knife_squeeze as knife
import test_pie as pie

MODAL = "result = [o.bl_idname for o in bpy.context.window.modal_operators]"
EDGES = knife.EDGES
LAST_OP = ("ops = bpy.context.window_manager.operators\n"
           "result = ops[-1].bl_idname if len(ops) else ''")


def _tool(b, mode="EDIT_MESH"):
    return b.py("result = bpy.context.workspace.tools.from_space_view3d_mode(%r).idname" % mode)


def _edit_mode_with(b, tool):
    b.reset()
    b.py("bpy.ops.object.mode_set(mode='EDIT')\nbpy.ops.ed.undo_push(message='Toggle Edit Mode')\n"
         "bpy.ops.wm.tool_set_by_id(name=%r, space_type='VIEW_3D')\nresult = 1" % tool)
    b.wait_until(lambda: _tool(b) == tool, timeout=4.0, what="%s the active tool" % tool)
    time.sleep(0.4)


def _commit(b, by, where):
    if by == "squeeze":
        b.pencil_squeeze(where, phases=(0, 2))
    else:
        b.gamepad(buttons=("stick",))


def _knife_case(b, by):
    edges = knife._setup(b)
    try:
        if by == "l3":
            b.gamepad()
        knife._line_across(b)
        if by == "squeeze":
            # The first squeeze only ends the line being drawn.
            b.pencil_squeeze(b.view3d_point(0.62, 0.5), phases=(0, 2))
            time.sleep(0.4)
            assert knife._knife(b), "the first squeeze left the knife"
        _commit(b, by, b.view3d_point(0.62, 0.5))
        b.wait_until(lambda: not knife._knife(b), timeout=4.0, what="the knife committed")
        assert b.py(EDGES) > edges, "no cut made"
        b.wait_until(lambda: _tool(b) == "builtin.select_box", timeout=4.0,
                     what="Select Box active after the knife (%r)" % _tool(b))
        b.tap(b.one(text="Undo", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: b.py(EDGES) == edges, timeout=4.0, what="one Undo removing the cut")
    finally:
        b.gamepad_off()


def _idle_tool_case(b, by):
    _edit_mode_with(b, "builtin.extrude_region")
    edges = b.py(EDGES)
    try:
        if by == "l3":
            b.gamepad()
        _commit(b, by, b.view3d_point(0.7, 0.3))
        b.wait_until(lambda: _tool(b) == "builtin.select_box", timeout=4.0,
                     what="Select Box active after Extrude Region (%r)" % _tool(b))
        assert b.py(EDGES) == edges, "the mesh changed"
        assert pie._pie(b) is None, "the pie opened"
    finally:
        b.gamepad_off()


TRANSLATE = """
w = bpy.context.window
a = next(a for a in w.screen.areas if a.type == 'VIEW_3D')
r = next(r for r in a.regions if r.type == 'WINDOW')
with bpy.context.temp_override(window=w, area=a, region=r):
    bpy.ops.transform.translate('INVOKE_DEFAULT')
result = 1
"""


def _running_transform_case(b, by):
    _edit_mode_with(b, "builtin.move")
    b.py("bpy.ops.ed.undo_push(message='Before')\nresult = 1")
    try:
        if by == "l3":
            b.gamepad()
        b.py(TRANSLATE)
        b.wait_until(lambda: "TRANSFORM_OT_translate" in b.py(MODAL), timeout=4.0,
                     what="the move running")
        _commit(b, by, b.view3d_point(0.7, 0.3))
        b.wait_until(lambda: "TRANSFORM_OT_translate" not in b.py(MODAL), timeout=4.0,
                     what="the move ended")
        # Confirmed (a cancelled operator is not registered).
        assert b.py(LAST_OP) == "TRANSFORM_OT_translate", b.py(LAST_OP)
        b.wait_until(lambda: _tool(b) == "builtin.select_box", timeout=4.0,
                     what="Select Box active after the move (%r)" % _tool(b))
    finally:
        b.gamepad_off()


def test_a_knife_squeeze_squeeze_cuts_and_gives_select_box(b):
    _knife_case(b, "squeeze")


def test_a_knife_l3_cuts_and_gives_select_box(b):
    _knife_case(b, "l3")


def test_an_idle_extrude_tool_squeeze_gives_select_box(b):
    _idle_tool_case(b, "squeeze")


def test_an_idle_extrude_tool_l3_gives_select_box(b):
    _idle_tool_case(b, "l3")


def test_a_running_move_squeeze_confirms_it(b):
    _running_transform_case(b, "squeeze")


def test_a_running_move_l3_confirms_it(b):
    _running_transform_case(b, "l3")


def test_with_select_box_active_the_squeeze_opens_the_pie(b):
    _edit_mode_with(b, "builtin.select_box")
    where = b.view3d_point(0.7, 0.3)
    pie._open_by_squeeze(b, where)
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)
    assert _tool(b) == "builtin.select_box"


def test_sculpt_mode_squeeze_is_unchanged(b):
    where = pie._scene(b, "TOUCH")
    pie._open_by_squeeze(b, where)
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)

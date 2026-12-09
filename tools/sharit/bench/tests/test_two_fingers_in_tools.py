# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Two fingers while a tool runs modally (the input table's rows `tool_transform_*` and
`tool_navigate_*`, `wm_ios_input_table.cc`; the master's decisions of 12-04 on F4 conflict 7).

- A transform in a 3D view (G, S, R): two fingers navigate the view (rule R4 of
  `notes/editors-input-table-1130.md`), never the transform's value. Blender navigates during a
  transform only with Alt held when the keyconfig's "Transform Navigation with Alt" is on, the
  default (`scripts/presets/keyconfig/Blender.py` 245; the transform's modal map then has
  PASSTHROUGH_NAVIGATE, `km_transform_modal_map` in `blender_default.py`, and
  `transform_generics.cc` starts `ED_view3d_navigation_init` with it). Without Alt that map reads
  TRACKPADPAN as the proportional size (6305). So the table sends the two-finger pan and the pinch
  with Alt on each of their events only (`GHOST_TEventTrackpadData::holdAlt`): Blender's own
  navigation moves the view; nothing stays held after (the bar's axis keys, plain keys of the map:
  AXIS_X on X with no modifier, are still taken).
- That navigation (`ED_view3d_navigation_do`, `view3d_navigate.cc`) takes the gesture as the 3D
  View's own operators do outside a tool (`viewrotate_invoke`, `viewzoom_invoke`): a two-finger
  drag pans (`view3d_touch_navigate`), a pinch zooms by its spread (`view3d_touch_zoom`). One
  finger is not navigation during a transform: it drives the tool.
- Fly and Walk (`view3d.fly`, `view3d.walk`): two fingers send nothing (the fly map confirms on
  any TRACKPADPAN, `km_view3d_fly_modal`); the bar ends them.
"""

import time

import test_running_tools as rt

VIEW = ("_a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'),"
        " key=lambda a: a.width * a.height)\n"
        "_r = _a.spaces.active.region_3d\n"
        "result = [[round(v, 4) for v in _r.view_location], round(_r.view_distance, 4),"
        " [round(v, 4) for v in _r.view_rotation]]")
PROP_SIZE = ("result = [o.properties.proportional_size for o in bpy.context.window.modal_operators"
             " if o.bl_idname.startswith('TRANSFORM_OT_')]")
# (A transform writes its properties back when it ends, `saveTransform`: read them from the last
# operator, after Confirm.)
LAST_AXIS = ("_o = bpy.context.window_manager.operators[-1]\n"
             "result = [_o.bl_idname, list(_o.properties.constraint_axis)]")
CENTRE = ("import bmesh\n"
          "_bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
          "result = [round(sum(v.co[i] for v in _bm.verts) / len(_bm.verts), 4)"
          " for i in range(3)]\n"
          "del _bm")
UNDO_STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"
ALT_NAVIGATION = "bpy.context.window_manager.keyconfigs.active.preferences.use_alt_navigation"

TRANSFORMS = (("Move", "TRANSFORM_OT_translate", "Move"),
              ("Scale", "TRANSFORM_OT_resize", "Resize"),
              ("Rotate", "TRANSFORM_OT_rotate", "Rotate"))


def _transform(b, row, op):
    """Edit Mode, the whole cube selected, proportional editing on; the header's menu, Mesh,
    Transform, `row`, as a person taps them."""
    b.py("bpy.context.scene.tool_settings.use_proportional_edit = True\n"
         "bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_all(action='SELECT')\n"
         "bpy.ops.ed.undo_push(message='picked')")
    b.wait_for(ident="builtin.extrude_region")
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Mesh", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Transform", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text=row, cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(rt.MODAL) == [op], what="%s running" % row)
    b.wait_for(ident="tool.confirm")


def _two_finger_drag(b):
    centre = b.view3d_point(0.5, 0.5)
    b.two_finger_drag((centre[0] - 100.0, centre[1] + 150.0), (centre[0] + 60.0, centre[1] + 150.0))
    time.sleep(0.6)


def _pinch(b):
    b.pinch(b.view3d_point(0.5, 0.5), 80.0, 220.0)
    time.sleep(0.6)


def _navigates_and_keeps_the_tool(b, row, op, gesture, what):
    """`gesture` during the transform: the view pans (`what` 0: its place moves, its rotation
    stays) or zooms (1: its distance changes, its rotation stays); the transform runs on, its
    proportional size stays."""
    size, view = b.py(PROP_SIZE), b.py(VIEW)
    gesture(b)
    after = b.py(VIEW)
    assert b.py(rt.MODAL) == [op], "%s: two fingers ended it" % row
    assert b.py(PROP_SIZE) == size, "%s: two fingers changed the proportional size %r to %r" % (
        row, size, b.py(PROP_SIZE))
    assert after[what] != view[what], "%s: two fingers did not %s the view (%r to %r)" % (
        row, "pan" if what == 0 else "zoom", view, after)
    assert after[2] == view[2], "%s: two fingers turned the view (%r to %r)" % (row, view, after)


def test_row_tool_transform_two_finger_drag(b):
    """During Move, Scale and Rotate from the menu: a two-finger drag pans the view as it does
    outside a tool (its place moves, its rotation stays), the transform runs on with its
    proportional size, the bar's X Axis (a plain X: no Alt left held) still constrains it, and
    Confirm makes its one undo step ("Move", "Resize", "Rotate")."""
    for row, op, step in TRANSFORMS:
        b.reset()
        _transform(b, row, op)
        before = b.py(UNDO_STEPS)
        _navigates_and_keeps_the_tool(b, row, op, _two_finger_drag, 0)
        b.tap(rt.key(b, "X Axis"))
        time.sleep(0.4)
        b.tap(b.one(ident="tool.confirm"))
        rt._ended(b)
        assert b.py(LAST_AXIS) == [op, [True, False, False]], "%s: X Axis not taken (%r)" % (
            row, b.py(LAST_AXIS))
        # (Blender's own "MemFile Internal (pre)" before it, a step undo skips, `undo_system.cc`
        # 585, comes with or without the gesture: not a person's step.)
        steps = [n for n in b.py(UNDO_STEPS)[len(before):] if n != "MemFile Internal (pre)"]
        assert steps == [step], (row, b.py(UNDO_STEPS)[-3:])


def test_row_tool_transform_pinch(b):
    """During Move, Scale and Rotate from the menu: a pinch zooms the view (its distance
    changes, its rotation stays), the transform runs on with its proportional size; Cancel ends
    it with no step."""
    for row, op, _ in TRANSFORMS:
        b.reset()
        _transform(b, row, op)
        before = b.py(UNDO_STEPS)
        _navigates_and_keeps_the_tool(b, row, op, _pinch, 1)
        b.tap(b.one(ident="tool.cancel"))
        rt._ended(b)
        assert b.py(UNDO_STEPS) == before, b.py(UNDO_STEPS)[-3:]


def test_with_transform_navigation_without_alt_two_fingers_still_navigate(b):
    """The keyconfig's "Transform Navigation with Alt" off (Blender then navigates during a
    transform without Alt, and reads Alt+TRACKPADPAN as the proportional size): the two-finger
    drag goes as it is, and still pans the view during Move."""
    b.py(ALT_NAVIGATION + " = False")
    try:
        _transform(b, "Move", "TRANSFORM_OT_translate")
        _navigates_and_keeps_the_tool(b, "Move", "TRANSFORM_OT_translate", _two_finger_drag, 0)
        b.tap(b.one(ident="tool.cancel"))
        rt._ended(b)
    finally:
        b.py(ALT_NAVIGATION + " = True")


def test_one_finger_during_a_transform_drives_the_tool_not_the_view(b):
    """During Move from the menu, one finger's drag in the view moves the selection (the mesh's
    centre moves) and the view stays: one finger is not navigation in a tool."""
    _transform(b, "Move", "TRANSFORM_OT_translate")
    centre_before, view = b.py(CENTRE), b.py(VIEW)
    centre = b.view3d_point(0.5, 0.5)
    b.drag((centre[0] + 40.0, centre[1] + 40.0), (centre[0] + 160.0, centre[1] + 100.0))
    time.sleep(0.6)
    assert b.py(rt.MODAL) == ["TRANSFORM_OT_translate"], "one finger ended Move"
    assert b.py(CENTRE) != centre_before, "one finger did not move the selection (%r)" % (
        centre_before,)
    assert b.py(VIEW) == view, "one finger moved the view"
    b.tap(b.one(ident="tool.cancel"))
    rt._ended(b)


def _navigation_from_the_menu(b, row):
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="View", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Navigation", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text=row, cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(rt.MODAL), what="%s running" % row)
    b.wait_for(ident="tool.bar")


def _two_fingers_do_nothing_in_fly_and_walk(b, gesture):
    for row, op in (("Fly Navigation", "VIEW3D_OT_fly"), ("Walk Navigation", "VIEW3D_OT_walk")):
        _navigation_from_the_menu(b, row)
        view = b.py(VIEW)
        gesture(b)
        assert b.py(rt.MODAL) == [op], "%s: two fingers ended it" % row
        assert b.py(VIEW) == view, "%s: two fingers moved the view" % row
        b.tap(b.one(ident="tool.cancel"))
        rt._ended(b)


def test_row_tool_navigate_two_finger_drag(b):
    """A two-finger drag during Fly and during Walk: the tool runs on, the view stays."""
    _two_fingers_do_nothing_in_fly_and_walk(b, _two_finger_drag)


def test_row_tool_navigate_pinch(b):
    """A pinch during Fly and during Walk: the tool runs on, the view stays."""
    _two_fingers_do_nothing_in_fly_and_walk(b, _pinch)

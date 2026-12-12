# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The two ways to work, phase 2 (-=S=- decision 44): working with fingers, in Object and Edit Mode
one finger's drag is Blender's left drag, as a mouse's: the active tool's drag (box select, lasso,
the Move tool's move), or a handle's, which a finger takes from 22 points away (T2,
`WM_ios_gizmo_finger_reach_px` in Blender's 3D gizmo pick); a hold is the context menu alone.

What a drag should run is read at test time from Blender's own tool and keymap data: the active
tool's keymap (`space_toolsystem_toolbar.py`, `ToolSelectPanelHelper`) and its item for a left
drag (`blender_default.py` `km_3d_view_tool_*`, 7605-7685); a handle's drag is the gizmo's. The
manual: `scene_layout/object/selecting.rst`, `editors/3dview/toolbar/move.rst`. The table's rows
are in `test_input_table.py`."""

import time

import test_input_table as table
import test_work_with as ww

# The active tool in the largest 3D view: its idname and the operator its keymap names for a plain
# left drag (CLICK_DRAG, or PRESS/CLICK_DRAG with "any" for the tweak tools).
TOOL_DRAG = r'''
import bpy
from bl_ui import space_toolsystem_common as tsc
_w = bpy.context.window
_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
with bpy.context.temp_override(window=_w, area=_a, region=_r, space_data=_a.spaces.active):
    _tool = bpy.context.workspace.tools.from_space_view3d_mode(bpy.context.mode).idname
    _name = tsc.keymap_from_id(bpy.context, 'VIEW_3D', _tool)
    _kc = bpy.context.window_manager.keyconfigs
    _ops = []
    for _keymaps in (_kc.user.keymaps, _kc.active.keymaps):
        for _km in _keymaps:
            if not (isinstance(_name, str) and _name and _km.name.startswith(_name)):
                continue
            for _i in _km.keymap_items:
                if (_i.active and _i.type == 'LEFTMOUSE' and _i.value in ('CLICK_DRAG', 'PRESS')
                        and not _i.shift and not _i.ctrl and not _i.alt and not _i.oskey):
                    _ops.append(_i.idname)
        if _ops:
            break
result = [_tool, _name, _ops]
'''

SELECTED = "import bpy\nresult = sorted(o.name for o in bpy.context.selected_objects)\n"
LOCATION = "import bpy\nresult = list(bpy.data.objects['Cube'].location)\n"


def _tool(b, idname):
    b.py("import bpy\nbpy.ops.wm.tool_set_by_id(name=%r, space_type='VIEW_3D')\nresult = None"
         % idname)
    time.sleep(0.4)


def _tool_drag(b):
    tool, keymap, ops = b.py(TOOL_DRAG)
    assert ops, "the tool %s's keymap %r names no left drag" % (tool, keymap)
    return tool, ops


def _box_around_the_cube(b):
    """Corners of a box around the cube on screen, started on empty space."""
    corners = [b.world_point((x, y, z)) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)]
    xs, ys = [c[0] for c in corners], [c[1] for c in corners]
    return (min(xs) - 40.0, min(ys) - 40.0), (max(xs) + 40.0, max(ys) + 40.0)


def test_working_with_fingers_a_drag_runs_the_select_tools_drag_in_object_mode(b):
    """The Select Box tool: a drag around the cube from empty space runs its keymap's drag operator
    and selects the cube; the view does not turn."""
    b.work_with("FINGERS")
    _tool(b, "builtin.select_box")
    tool, ops = _tool_drag(b)
    b.py("import bpy\nbpy.ops.object.select_all(action='DESELECT')\nresult = None")
    rotation = table._rotation(b)
    p0, p1 = _box_around_the_cube(b)
    b.py(ww.SAMPLE)
    b.path([p0, (p1[0], p0[1]), p1], ms=600, settle=0.6)
    seen = b.py(ww.STOP)
    assert any(ww._c_name(o) in seen for o in ops), "%s's drag (%r) did not run; running: %r" % (
        tool, ops, seen)
    assert "Cube" in b.py(SELECTED), b.py(SELECTED)
    assert table._rotation(b) == rotation, "the view turned"


def test_working_with_fingers_a_drag_box_selects_in_edit_mode(b):
    b.work_with("FINGERS")
    # (X-ray on: Blender's box select takes the vertices it sees, and the cube hides one.)
    b.py("import bpy\nbpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_all(action='DESELECT')\n"
         "for _a in bpy.context.window.screen.areas:\n"
         "    if _a.type == 'VIEW_3D':\n"
         "        _a.spaces.active.shading.show_xray = True\nresult = None")
    time.sleep(0.5)
    _tool(b, "builtin.select_box")
    tool, ops = _tool_drag(b)
    p0, p1 = _box_around_the_cube(b)
    b.py(ww.SAMPLE)
    b.path([p0, (p1[0], p0[1]), p1], ms=600, settle=0.6)
    seen = b.py(ww.STOP)
    assert any(ww._c_name(o) in seen for o in ops), "%s's drag (%r) did not run; running: %r" % (
        tool, ops, seen)
    count = b.py("import bpy\n_o = bpy.context.object\n_o.update_from_editmode()\n"
                 "result = sum(v.select for v in _o.data.vertices)\n")
    assert count == 8, "%d of the cube's 8 vertices selected" % count


def test_working_with_fingers_the_move_tools_drag_moves_the_object(b):
    """The Move tool: a drag from the selected cube runs its keymap's drag (`transform.translate`,
    on `tool_maybe_tweak_event`) and moves it (from empty space the tool box-selects, Blender's
    fallback: `editors/3dview/toolbar/move.rst`)."""
    b.work_with("FINGERS")
    _tool(b, "builtin.move")
    tool, ops = _tool_drag(b)
    before = b.py(LOCATION)
    p = b.world_point((0.0, 0.0, 0.0))
    b.py(ww.SAMPLE)
    b.path([p, (p[0] + 120.0, p[1])], ms=500, settle=0.6)
    seen = b.py(ww.STOP)
    assert any(ww._c_name(o) in seen for o in ops), "%s's drag (%r) did not run; running: %r" % (
        tool, ops, seen)
    assert b.py(LOCATION) != before, "the cube did not move"
    # The finger lifted on the Move gizmo's middle: no Blender tooltip opens over it (12-10).
    time.sleep(1.2)
    assert not [r for r in b.blender_drawn() if r.get("popup")], b.blender_drawn()


# How far along a screen direction from a point Blender's pick takes a handle: the furthest hit,
# in screen points, scanning every point (in Blender, one call).
REACH = r'''
import _sharit_frame
_ox, _oy, _dx, _dy, _scale = %r
_last = None
for _step in range(4, 400):
    if _sharit_frame.gizmo_at(int(_ox + _dx * _step * _scale), int(_oy - _dy * _step * _scale)):
        _last = _step
result = _last
'''


def _axis(b):
    """The cube's origin on screen and the X axis's screen direction (unit, points)."""
    o = b.world_point((0.0, 0.0, 0.0))
    x = b.world_point((1.0, 0.0, 0.0))
    d = (x[0] - o[0], x[1] - o[1])
    length = (d[0] ** 2 + d[1] ** 2) ** 0.5
    return o, (d[0] / length, d[1] / length)


def _reach(b, o, d):
    ox, oy = table._px(b, o)
    return b.py(REACH % ((ox, oy, d[0], d[1], b.scale),))


def test_working_with_fingers_a_handle_is_taken_from_a_fingers_reach(b):
    """The object's move gizmo shown with the Select Box tool. Along the X arrow, a finger's pick
    takes the handle further out than Blender's own pick (up to 22 points from it, so by more than
    a few points and by less than 22); a drag from between the two moves the cube along X only
    (the arrow's drag, not the box select's)."""
    _tool(b, "builtin.select_box")
    b.py("import bpy\nfor _a in bpy.context.window.screen.areas:\n"
         "    if _a.type == 'VIEW_3D':\n"
         "        _a.spaces.active.show_gizmo_object_translate = True\nresult = None")
    time.sleep(0.6)
    o, d = _axis(b)
    own = _reach(b, o, d)
    assert own is not None, "no handle along the X axis"
    b.work_with("FINGERS")
    b.tap(table._free_point(b))  # (The last pointer a finger's; the tap deselects.)
    b.py("import bpy\nbpy.ops.object.select_all(action='DESELECT')\n"
         "bpy.data.objects['Cube'].select_set(True)\n"
         "bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\nresult = None")
    time.sleep(0.4)
    reach = b.py("import _sharit_frame\nresult = _sharit_frame.gizmo_finger_reach()")
    assert abs(reach - 22.0 * b.scale) <= 1.0, "a finger's reach is %r pixels, not 22 points" % reach
    finger = _reach(b, o, d)
    assert finger is not None and finger - own > 4, \
        "a finger's pick reaches %r points along the arrow, Blender's own %r" % (finger, own)
    assert finger - own < 22, "a finger's pick reaches %r, Blender's own %r" % (finger, own)
    start_at = (own + finger) / 2.0
    start = (o[0] + d[0] * start_at, o[1] + d[1] * start_at)
    before = b.py(LOCATION)
    b.drag(start, (start[0] + d[0] * 80.0, start[1] + d[1] * 80.0))
    after = b.py(LOCATION)
    assert abs(after[0] - before[0]) > 0.05, "the arrow's drag did not move the cube (%r)" % after
    assert abs(after[1] - before[1]) < 1e-4 and abs(after[2] - before[2]) < 1e-4, \
        "the cube moved off the X axis: %r, was %r" % (after, before)


def test_working_with_fingers_a_hold_in_object_mode_is_the_context_menu_alone(b):
    b.work_with("FINGERS")
    table._record(b)
    b.long_press(table._free_point(b), ms=900)
    kinds = table._kinds(table._events(b, settle=0.8))
    assert "RIGHTMOUSE/PRESS" in kinds, kinds
    assert not [k for k in kinds if k.startswith("LEFTMOUSE")], kinds
    assert [v for v in b.views() if v.cls in b.POPUP_CLASSES], "no context menu opened"


def test_in_pencil_mode_a_finger_orbits_in_object_mode(b):
    b.work_with("PENCIL")
    table._drag_orbits(b)

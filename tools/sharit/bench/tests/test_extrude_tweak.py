# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Extrude tool with Tweak as its drag (the user, 12-07: "if I'm in extrude tool and in tweak
mode, I could basically just click on a face and just move and it's extruding it. And then I click
on another face and move it in a direction and extrude it. And I don't have to select it first ...
If I have a regular translate tool, then I want that to work like it's working now").

From Blender's sources: blender_default.py, `km_3d_view_tool_edit_mesh_extrude_region` (the tool's
own key-map: its drag, `mesh.extrude_context_move`, with the translate's `release_confirm`) and
`_template_items_tool_select(..., fallback=True)` (Tweak as a gizmo tool's drag: select on the
press, `transform.translate` on the drag); `wm_event_get_keymap_from_toolsystem_ex`
(wm_event_system.cc) puts the drag's key-map first while the tool's gizmo shows and is not under
the pointer, so Tweak's translate took the drag from Extrude's. -=S=- keeps the Extrude tools' own
key-map first with Tweak (only), so the press selects the face under the pointer and the drag
extrudes it, one operator, one undo step. The person sets Tweak as the drag in Touch by the tool
column's select group (hold its button, pick Tweak: `test_edit_tools.py`, the drag of the gizmo
tools); here by Blender's own `wm.tool_set_by_id(as_fallback=True)`.

Each drag is the Pencil's (in Touch fingers move the view, the Pencil works the tools)."""

import time

import test_edit_tools as et

COUNTS = ("_o = bpy.context.object\n_o.update_from_editmode()\n"
          "result = [len(_o.data.vertices), len(_o.data.polygons)]")

# One of the cube's own six faces (an extrusion keeps their indices: its new faces come after), the
# one facing `normal` most: its middle on screen (window points come from `b.region_point`) and
# in space.
FACE = ("from bpy_extras.view3d_utils import location_3d_to_region_2d\n"
        "_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
        "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
        "_o = bpy.context.object\n_o.update_from_editmode()\n"
        "_f = max(list(_o.data.polygons)[:6], key=lambda f: f.normal.dot(%r))\n"
        "_c = _o.matrix_world @ _f.center\n"
        "_p = location_3d_to_region_2d(_r, _r.data, _c)\n"
        "result = [_r.x + _p.x, _r.y + _p.y, list(_c), _f.index]\n")

SELECTED_FACES = ("_o = bpy.context.object\n_o.update_from_editmode()\n"
                  "result = sorted(f.index for f in _o.data.polygons if f.select)")

SELECTED_CENTRE = ("from mathutils import Vector\n_o = bpy.context.object\n_o.update_from_editmode()\n"
                   "_s = [f for f in _o.data.polygons if f.select]\n"
                   "result = list(sum((_o.matrix_world @ f.center for f in _s), Vector()) / len(_s))"
                   " if _s else None")


def _drag_as(b, fallback):
    """The drag of the active gizmo tool in Edit Mode: Tweak (`builtin.select`) or Select Box
    (after the tool is chosen: a select tool has no drag of its own)."""
    b.py("_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
         "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
         "with bpy.context.temp_override(area=_a, region=_r):\n"
         "    bpy.ops.wm.tool_set_by_id(name=%r, as_fallback=True, space_type='VIEW_3D')\n"
         "result = 1" % fallback)
    b.wait_until(lambda: b.py(et.TOOL)[1] == fallback, what="the drag is %s" % fallback)


def _close(b):
    """The view close to the cube (it fills most of the view), so a face's middle lies well off
    the Extrude gizmo of another face: its view dial (`invoke_view`, a filled circle at the
    selection's middle) takes a drag anywhere inside it and extrudes the selection (Blender's own),
    and at the bench's own distance the cube is small enough that it covers the next face too."""
    b.py("_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
         "_r3 = _a.spaces.active.region_3d\n"
         "from mathutils import Vector\n_r3.view_location = Vector((0, 0, 0))\n"
         "_r3.view_distance = 5.0\n_a.tag_redraw()\nresult = 1")
    time.sleep(0.6)


def _face(b, normal):
    x, y, centre, index = b.py(FACE % (normal,))
    return b.region_point(x, y), centre, index


def _pencil_drag(b, start, dx, dy):
    b.pencil_path([start, (start[0] + dx * 0.5, start[1] + dy * 0.5), (start[0] + dx, start[1] + dy)],
                  ms=700)
    time.sleep(0.8)


def test_with_tweak_a_drag_on_a_face_extrudes_it_and_one_undo_takes_it_back(b):
    """Extrude Region with Tweak: a drag from the right face's middle extrudes that face (four
    vertices and four faces more) and moves it with the drag; one Undo, the cube again. Then a
    drag on the top face, with the first face's extrusion still there and selected (its gizmo
    showing), extrudes the top face: not the selection, and no translate."""
    et._edit(b, "FACE")
    _close(b)
    et._choose(b, "builtin.extrude_region")
    _drag_as(b, "builtin.select")
    assert b.py(COUNTS) == [8, 6], b.py(COUNTS)
    start, centre, index = _face(b, (1.0, 0.0, 0.0))
    _pencil_drag(b, start, 70, -10)
    b.wait_until(lambda: b.py(COUNTS) == [12, 10], what="the right face extruded (%r)" % b.py(COUNTS))
    moved = b.py(SELECTED_CENTRE)
    assert moved and moved[0] > centre[0] + 0.05, ("the new face did not move out", centre, moved)
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(COUNTS) == [8, 6], what="one Undo: the cube (%r)" % b.py(COUNTS))

    # Again on the right face, then the top face while the first is selected (gizmo shown).
    start, centre, index = _face(b, (1.0, 0.0, 0.0))
    _pencil_drag(b, start, 70, -10)
    b.wait_until(lambda: b.py(COUNTS) == [12, 10], what="the right face extruded again")
    top, top_centre, top_index = _face(b, (0.0, 0.0, 1.0))
    _pencil_drag(b, top, 0, -70)
    b.wait_until(lambda: b.py(COUNTS) == [16, 14],
                 what="the top face extruded too (%r)" % b.py(COUNTS))
    up = b.py(SELECTED_CENTRE)
    assert up and up[2] > top_centre[2] + 0.05, ("the top's new face did not move up", top_centre, up)


def test_with_select_box_the_same_drag_box_selects(b):
    """The drag set to Select Box: the same press-drag on a face selects by a box, extrudes
    nothing (Blender's Extrude tool as it is)."""
    et._edit(b, "FACE")
    _close(b)
    et._choose(b, "builtin.extrude_region")
    _drag_as(b, "builtin.select_box")
    # The top face selected (its gizmo shows there), the drag from the right face's middle, off
    # the gizmo: a box, no extrusion.
    top, top_centre, top_index = _face(b, (0.0, 0.0, 1.0))
    b.py("_o = bpy.context.object\nbpy.ops.mesh.select_all(action='DESELECT')\n"
         "_o.update_from_editmode()\nbpy.ops.object.mode_set(mode='OBJECT')\n"
         "_o.data.polygons[%d].select = True\nbpy.ops.object.mode_set(mode='EDIT')" % top_index)
    b.wait_until(lambda: b.py(SELECTED_FACES) == [top_index], what="the top face selected")
    time.sleep(0.5)
    start, centre, index = _face(b, (1.0, 0.0, 0.0))
    _pencil_drag(b, start, 70, -10)
    time.sleep(0.5)
    assert b.py(COUNTS) == [8, 6], "Select Box's drag extruded: %r" % b.py(COUNTS)
    assert b.py(SELECTED_FACES) != [top_index], "the drag did not box-select (%r)" % b.py(SELECTED_FACES)


def test_the_move_tool_with_tweak_moves_as_before(b):
    """Move with Tweak: a drag on a face takes hold of it and moves it (Tweak's translate), no
    extrusion."""
    et._edit(b, "FACE")
    _close(b)
    et._choose(b, "builtin.move")
    _drag_as(b, "builtin.select")
    # A face selected first, so the Move gizmo shows (the case the order change is about).
    top, top_centre, top_index = _face(b, (0.0, 0.0, 1.0))
    b.pencil_tap(top)
    b.wait_until(lambda: b.py(SELECTED_FACES) == [top_index], what="the top face selected")
    start, centre, index = _face(b, (1.0, 0.0, 0.0))
    _pencil_drag(b, start, 70, -10)
    b.wait_until(lambda: b.py(SELECTED_FACES) == [index], what="the right face taken")
    assert b.py(COUNTS) == [8, 6], "Move extruded: %r" % b.py(COUNTS)
    now = b.py(SELECTED_CENTRE)
    assert abs(now[0] - centre[0]) + abs(now[1] - centre[1]) + abs(now[2] - centre[2]) > 0.05, (
        "the face did not move", centre, now)

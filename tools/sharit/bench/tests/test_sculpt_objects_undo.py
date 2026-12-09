# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Objects panel's one-tap changes in Sculpt Mode and Undo (the master's rule, 12-03): each is
one undo step of its own through sculpt's `undo_push_scene_change` (`ED_sharit_sculpt.hh`: the
state before is kept first, so one Undo works in Sculpt Mode too). So: the cube sculpted, a stroke
on it, then the change by touch, then one Undo (the SHARiT style's two-finger tap,
`TOUCH_TWO_FINGER_TAP`, `ed.undo`): the change is undone and the stroke stays.

Duplicate and combine are sculpt's own whole actions (tested with them,
`test_sculpt_objects_actions.py`); a rename needs typed text, which the bench cannot type.
"""

import time

import sculpt_steps as s
import test_sculpt_objects_panel as p

HIDDEN = p.HIDDEN
COLLECTIONS = "result = sorted(c.name for c in bpy.data.collections)"
IN_PARTS = "result = sorted(c.name for c in bpy.data.objects['Cube'].users_collection)"


def _stroked(b, fresh=False):
    """Parts holding Ball, the cube a ball sculpted in Sculpt Mode, the Objects panel open, then a
    stroke on the cube. Returns what the stroke moved."""
    if fresh:
        b.quit()
        b.launch()
        b.reset(s.SHARIT)
    s.object_start(b)
    b.py(p.SCENE)
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    button = b.wait_for(ident="sculpt.rail.objects")
    if button.get("v") != "1":
        b.tap(button)
    b.wait_for(cls="SHSculptObjectsPanel", shown=False)
    s.snap(b)
    s.stroke(b)
    moved = s.diff(b)["moved"]
    assert moved > 0, "the stroke moved nothing"
    return moved


def _undone(b, check, moved, what):
    s.undo(b, s.SHARIT)
    b.wait_until(check, what="one Undo taking back %s" % what)
    assert b.py("result = bpy.context.mode") == "SCULPT", "Undo left Sculpt Mode"
    assert s.diff(b)["moved"] == moved, "the stroke did not stay after the Undo of %s" % what


def test_the_eye_in_sculpt_mode_is_one_undo_step(b):
    moved = _stroked(b)
    b.tap(p._eye(b, "Ball"))
    b.wait_until(lambda: b.py(HIDDEN) == ["Ball"], what="Ball hidden")
    _undone(b, lambda: b.py(HIDDEN) == [], moved, "the eye")


test_the_eye_in_sculpt_mode_is_one_undo_step.style = s.SHARIT


def test_a_folders_eye_in_sculpt_mode_is_one_undo_step(b):
    moved = _stroked(b)
    b.tap(b.wait_for(ident="sculpt.objects.folder_eye.Parts"))
    b.wait_until(lambda: b.py(HIDDEN) == ["Ball"], what="Ball hidden by its folder")
    _undone(b, lambda: b.py(HIDDEN) == [], moved, "the folder's eye")


test_a_folders_eye_in_sculpt_mode_is_one_undo_step.style = s.SHARIT


def test_new_folder_in_sculpt_mode_is_one_undo_step(b):
    moved = _stroked(b)
    before = b.py(COLLECTIONS)
    b.tap(b.wait_for(ident="sculpt.objects.new_folder"))
    b.wait_until(lambda: len(b.py(COLLECTIONS)) == len(before) + 1, what="a new folder")
    # (Its name stays as made: the field is left by a tap beside the panel.)
    b.tap(b.view3d_point(0.2, 0.85))
    time.sleep(0.5)
    _undone(b, lambda: b.py(COLLECTIONS) == before, moved, "New Folder")


test_new_folder_in_sculpt_mode_is_one_undo_step.style = s.SHARIT


def test_a_move_into_a_folder_in_sculpt_mode_is_one_undo_step(b):
    moved = _stroked(b, fresh=True)
    p._carry(b, "Cube", p._middle(p._folder(b, "Parts")), shows="into Parts")
    b.wait_until(lambda: b.py(IN_PARTS) == ["Parts"], what="the cube in Parts")
    _undone(b, lambda: b.py(IN_PARTS) == ["Collection"], moved, "the move into Parts")


test_a_move_into_a_folder_in_sculpt_mode_is_one_undo_step.style = s.SHARIT


def test_a_move_between_rows_in_sculpt_mode_is_one_undo_step(b):
    moved = _stroked(b, fresh=True)
    x, y, w, h = p._row(b, "Ball").frame
    p._carry(b, "Cube", (x + w * 0.5, y + 2.0), shows="line Ball")
    b.wait_until(lambda: b.py(IN_PARTS) == ["Parts"], what="the cube moved into Parts")
    _undone(b, lambda: b.py(IN_PARTS) == ["Collection"], moved, "the move")


test_a_move_between_rows_in_sculpt_mode_is_one_undo_step.style = s.SHARIT

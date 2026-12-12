# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A finger's drag on the navigation gizmo's ball orbits and on its hand button pans, in both modes
(-=S=- editors, 12-09; the master's ruling). WAITS FOR sculpt-1209-2d-view-lock.patch: until it,
`view3d.rotate` and `view3d.move` invoked by the gizmo's click return at once on the iPad
(`view3d_navigate_view_rotate.cc`, `view3d_navigate_view_move.cc`: sculpt's reading). The taps and
the zoom button's drag: `test_gizmo_finger.py`."""

import time

import test_gizmo_finger as gizmo

LOCATION = gizmo.RV3D + "result = list(_r.view_location)"


def _drags(b):
    h = gizmo._handles(b)
    (cx, cy), r = h["VIEW3D_OT_rotate"]
    before = gizmo._state(b)["rotation"]
    # From inside the ball, off its axes' middle: left of the centre by half its radius.
    start = (cx - r * 0.5, cy + r * 0.3)
    b.drag(start, (start[0] - 80.0, start[1] + 30.0), ms=500)
    time.sleep(0.5)
    assert gizmo._state(b)["rotation"] != before, "the ball's drag did not orbit"
    location = b.py(LOCATION)
    move = gizmo._beside(gizmo._handles(b)["VIEW3D_OT_move"])
    b.drag(move, (move[0] - 80.0, move[1] + 40.0), ms=500)
    time.sleep(0.5)
    assert b.py(LOCATION) != location, "the hand button's drag did not pan"
    # The view's move puts the cursor back over the hand button: no Blender tooltip opens there
    # (12-10: Blender's own cursor warp, with no touch flags, had let it through).
    time.sleep(1.2)
    assert not [r for r in b.blender_drawn() if r.get("popup")], b.blender_drawn()


def test_a_fingers_drag_on_the_ball_orbits_and_on_the_hand_pans_in_both_modes(b):
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        _drags(b)

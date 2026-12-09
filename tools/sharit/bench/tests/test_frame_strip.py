# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The native frame strip (`SHFrameStripView`, the time ruler under an animation editor's
canvas) by touch in each editor that has its ruler form: a tap sets the frame under the finger.
(The Timeline's own taps and scrubs are in `test_timeline.py`.)

Seen 11-30 (the master): every tap or drag on the strip set frame 0. The strip ran each editor's
change-frame operator with an int "frame", and `ANIM_OT_change_frame`'s is a float (subframes):
Blender's float read ignored it. The Timeline, Dope Sheet, Graph Editor and NLA all use that
operator; the Clip and Image editors' own take an int and were not hit."""

import time

import workspace_steps as steps

FRAME = "result = bpy.context.scene.frame_current"

# The drawer's editor (Layout's Timeline) turned into another animation editor.
TURN = """
_a = [a for a in bpy.context.screen.areas if a.ui_type == 'TIMELINE'][0]
_a.ui_type = %r
"""


def _drawer_as(b, ui_type):
    steps.switch_workspace(b, "Layout")
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(ident="drawer.bar")
    b.py(TURN % ui_type)
    time.sleep(1.2)
    return b.wait_for(cls="SHFrameStripView")


def _tap_sets_frames(b, ui_type):
    """Taps at a quarter and three quarters along the strip: two different frames, the right one
    the later, neither 0 (the view starts near the scene's start, frame 1)."""
    _drawer_as(b, ui_type)
    x, y, w, h = b.one(cls="SHFrameStripView").visible
    b.py("bpy.context.scene.frame_set(1)")
    b.tap((x + 0.75 * w, y + h / 2.0))
    b.wait_until(lambda: b.py(FRAME) > 1, what="%s: a frame three quarters along (%r)" % (
        ui_type, b.py(FRAME)))
    right = b.py(FRAME)
    b.tap((x + 0.25 * w, y + h / 2.0))
    b.wait_until(lambda: b.py(FRAME) != right, what="%s: a frame a quarter along (%r)" % (
        ui_type, b.py(FRAME)))
    left = b.py(FRAME)
    assert 0 < left < right, (ui_type, left, right)


def test_a_tap_on_the_dope_sheets_strip_sets_that_frame(b):
    _tap_sets_frames(b, "DOPESHEET")


def test_a_tap_on_the_graph_editors_strip_sets_that_frame(b):
    _tap_sets_frames(b, "FCURVES")


def test_a_tap_on_the_nla_editors_strip_sets_that_frame(b):
    _tap_sets_frames(b, "NLA_EDITOR")

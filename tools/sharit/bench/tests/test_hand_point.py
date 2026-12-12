# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""What opens at the hand opens at the finger, working with fingers (-=S=- decision 44).

The pie (the controller's stick click) and the quick meters open where the Apple Pencil last was,
within 30 s, else in the middle of the screen. Working with fingers there may be no Pencil at
all: they open where a finger last touched the view, when that is later than the Pencil's point.
Working with the Pencil nothing changes: a finger's touch does not move them."""

import math
import time

import sculpt_steps as s
import test_pie as pie


def _centre(b):
    """The pie's middle: its centre button (the palette's name, `test_pie._centre`)."""
    v = pie._centre(b)
    return (v.frame[0] + v.frame[2] / 2.0, v.frame[1] + v.frame[3] / 2.0)


def _pie_after_a_finger_at(b, work_with, where):
    s.ball(b)
    s.sculpt_mode(b)
    b.work_with(work_with)
    # A finger touches the view beside the ball (a tap: in Fingers a dab on nothing).
    b.tap(where, settle=0.4)
    b.gamepad()
    b.gamepad(buttons=("stick",))
    return b.wait_for(cls=pie.PIE)


def _close(b):
    for _ in range(3):
        b.gamepad(buttons=("b",))
    b.gamepad_off()


def test_working_with_fingers_the_pie_opens_where_the_finger_last_was(b):
    where = b.view3d_point(0.3, 0.45)
    try:
        _pie_after_a_finger_at(b, "FINGERS", where)
        c = _centre(b)
        assert math.hypot(c[0] - where[0], c[1] - where[1]) < 12.0, \
            "the pie opened at %r, the finger was at %r" % (c, where)
    finally:
        _close(b)
        b.work_with(b.WORK_WITH)


def test_working_with_the_pencil_a_fingers_touch_does_not_move_the_pie(b):
    where = b.view3d_point(0.3, 0.45)
    try:
        _pie_after_a_finger_at(b, "PENCIL", where)
        c = _centre(b)
        assert math.hypot(c[0] - where[0], c[1] - where[1]) > 60.0, \
            "working with the Pencil the pie opened at the finger's touch %r" % (where,)
    finally:
        _close(b)
        b.work_with(b.WORK_WITH)

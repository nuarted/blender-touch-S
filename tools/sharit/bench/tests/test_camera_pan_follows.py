# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""In a 2D file the page stays under the finger (the master, 12-09: "in a drawing app the page
must stay under the finger, and that is the first thing a 2D user does").

In a new "2D Animation" file (its view through the camera, its rotation the navigation gizmo's
alone, decision 45): a one-finger drag (working with the Pencil) and a two-finger drag (working
either way) move the camera's frame exactly as far as the fingers went, and a pinch zooms about
the fingers' midpoint, the point of the page there staying there. Measured as a person would
check it: the frame's corner on the screen against the fingers' travel, within 1 point."""

import time

import test_view_lock as vl

TOL = 1.0


def _region_origin(b):
    """The view's top left in screen points, and its height in points."""
    x, y, w, h = b.view3d()["region"]
    left, top = b.region_point(x, y + h)
    (_, _, _, _), (vw, vh) = vl._frame(b)
    return left, top, vh


def _to_view(b, p):
    """A screen point (y down) as the view's (x right, y up from its bottom), points."""
    left, top, vh = _region_origin(b)
    return (p[0] - left, vh - (p[1] - top))


def _setup(b, work_with):
    b.reset()
    vl._new(b, "2D_Animation")
    b.work_with(work_with)
    v = vl._view(b)
    assert v["lock"] and v["perspective"] == "CAMERA", v


def _moved(b, what, before, after, by):
    dx, dy = after[0] - before[0], after[1] - before[1]
    # (The view's y goes up, the screen's down.)
    assert abs(dx - by[0]) <= TOL and abs(dy + by[1]) <= TOL, \
        "%s: the frame went (%.1f, %.1f) points for the fingers' (%.1f, %.1f)" % (
            what, dx, -dy, by[0], by[1])


def _one_finger(b, work_with):
    _setup(b, work_with)
    for by, ms in (((120.0, 60.0), 400), ((-40.0, 90.0), 900), ((200.0, -30.0), 250)):
        before = vl._frame(b)[0]
        start = vl._middle(b)
        b.drag(start, (start[0] + by[0], start[1] + by[1]), ms=ms)
        time.sleep(0.3)
        _moved(b, "one finger, %d ms" % ms, before, vl._frame(b)[0], by)


def _two_fingers(b, work_with):
    _setup(b, work_with)
    for by, ms in (((-100.0, 50.0), 400), ((60.0, 120.0), 900)):
        before = vl._frame(b)[0]
        vl._two_fingers(b, vl._middle(b), by, ms=ms)
        _moved(b, "two fingers, %d ms" % ms, before, vl._frame(b)[0], by)


def _pinch(b, work_with):
    _setup(b, work_with)
    for off, spread in (((150.0, -80.0), (120.0, 240.0)), ((-200.0, 60.0), (260.0, 140.0))):
        mid = vl._middle(b, *off)
        m = _to_view(b, mid)
        (x, y, w, h), _ = vl._frame(b)
        rel = ((m[0] - x) / w, (m[1] - y) / h)
        b.pinch(mid, spread[0], spread[1])
        time.sleep(0.4)
        (x2, y2, w2, h2), _ = vl._frame(b)
        # The frame grows as the fingers' spread does (the spread before UIKit knew the pinch
        # counts too), within 5 %.
        assert abs((w2 / w) / (spread[1] / spread[0]) - 1.0) < 0.05, \
            "the pinch from %d to %d zoomed %.2f times" % (spread[0], spread[1], w2 / w)
        now = (x2 + rel[0] * w2, y2 + rel[1] * h2)
        assert abs(now[0] - m[0]) <= TOL and abs(now[1] - m[1]) <= TOL, \
            "the page under the pinch's middle went (%.1f, %.1f) points (pinch %d to %d)" % (
                now[0] - m[0], m[1] - now[1], spread[0], spread[1])


def _rebase(b, work_with):
    """A finger lands and creeps 8 points (under UIKit's ~10, so no one-finger drag begins), a
    second lands beside it and both move 60: the frame goes 60, counted from the second finger's
    landing (editors' check of the re-base, 12-10; without it, 64: half the first finger's 8)."""
    _setup(b, work_with)
    before = vl._frame(b)[0]
    p = vl._middle(b, -40.0, 0.0)
    samples = [(0, 1, "b", p[0], p[1])]
    for i in range(1, 21):
        samples.append((i * 20, 1, "m", p[0], p[1] + 0.4 * i))
    p1 = (p[0], p[1] + 8.0)
    q = (p1[0] + 80.0, p1[1])
    samples.append((440, 2, "b", q[0], q[1]))
    for i in range(1, 26):
        ms = 440 + i * 16
        samples.append((ms, 1, "m", p1[0], p1[1] + 60.0 * i / 25.0))
        samples.append((ms, 2, "m", q[0], q[1] + 60.0 * i / 25.0))
    for ms in range(856, 960, 16):
        samples.append((ms, 1, "m", p1[0], p1[1] + 60.0))
        samples.append((ms, 2, "m", q[0], q[1] + 60.0))
    samples.append((960, 1, "e", p1[0], p1[1] + 60.0))
    samples.append((960, 2, "e", q[0], q[1] + 60.0))
    samples.sort(key=lambda s: s[0])
    b.touch(samples)
    time.sleep(0.6)
    _moved(b, "a finger creeping 8 points, then two moving 60 (%s)" % work_with, before,
           vl._frame(b)[0], (0.0, 60.0))


def test_working_with_the_pencil_a_second_finger_counts_from_its_own_landing(b):
    try:
        _rebase(b, "PENCIL")
    finally:
        vl._general(b)


def test_working_with_fingers_a_second_finger_counts_from_its_own_landing(b):
    try:
        _rebase(b, "FINGERS")
    finally:
        vl._general(b)


def test_working_with_the_pencil_one_finger_moves_the_page_with_it(b):
    try:
        _one_finger(b, "PENCIL")
    finally:
        vl._general(b)


def test_working_with_the_pencil_two_fingers_move_the_page_with_them(b):
    try:
        _two_fingers(b, "PENCIL")
    finally:
        vl._general(b)


def test_working_with_fingers_two_fingers_move_the_page_with_them(b):
    try:
        _two_fingers(b, "FINGERS")
    finally:
        vl._general(b)


def test_working_with_the_pencil_a_pinch_zooms_about_the_fingers(b):
    try:
        _pinch(b, "PENCIL")
    finally:
        vl._general(b)


def test_working_with_fingers_a_pinch_zooms_about_the_fingers(b):
    try:
        _pinch(b, "FINGERS")
    finally:
        vl._general(b)

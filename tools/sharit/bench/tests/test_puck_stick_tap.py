# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A tap on the puck's on-screen stick is the controller's stick click (the user, 12-09: "i want
the puck if you tap the analog stick it should bring up the pie menus like when use a gamepad").

The kit tells a tap from a push (`SKPuckControls.m`: down and up within 0.3 s, moved no more than
8 pt); the tap is the left stick's button in the state every reader of the controller reads
(`GHOST_SystemIOS.mm`, #GHOST_iosTouchPadClick), so it does what the click does where the click
is handled (`pollGamepad`, `GHOST_NativeUIIOS.mm`): the mode's pie, a pick in an open pie, a
running tool committed (decision 41). Each test does by a finger on the stick what a test of the
controller does with the bench's made-up one (`test_pie.py`, `test_tool_commit.py`) and judges by
the same outcome. What a brush does is the manual's (`sculpt_paint/sculpting/brushes/brushes.rst`,
quoted in `test_sculpt.py`): Draw "pushing vertices ... outwards", Smooth evens the surface."""

import math
import time

import bench
import sculpt_steps as s
import test_pie as pie
import test_puck_stick as ps
import test_tool_commit as tc


def _stick(b):
    """The puck shown with its stick: the stick's middle and how far its thumb travels."""
    c = ps._shown(b)
    return ps._mid(c["stick"]), c["travel"][0] if isinstance(c["travel"], list) else c["travel"]


def _push(b, middle, travel, x, y, ms=500):
    """The thumb pushed from the middle to (x, y) of its travel (up and right positive), held
    there for `ms`, and let go."""
    ps._hold(b, [(middle, (middle[0] + x * travel, middle[1] - y * travel))], ms)
    time.sleep(0.3)


def _closed(b, where):
    if pie._pie(b) is not None:
        b.pencil_squeeze(where, phases=(0, 2))
        b.wait_gone(cls=pie.PIE)


def test_a_tap_on_the_stick_opens_sculpt_modes_pie_and_turns_nothing(b):
    """In Sculpt Mode a tap on the stick opens the pie the controller's stick click opens (Draw
    and Smooth among its entries). A tap off the stick's middle does the same, and the view has
    not turned: a tap is not a push."""
    where = pie._scene(b, "TOUCH")
    try:
        middle, travel = _stick(b)
        before = b.py(ps.VIEW)
        b.tap(middle)
        b.wait_for(cls=pie.PIE)
        names = pie._names(b)
        assert "Draw" in names and "Smooth" in names, names
        _closed(b, where)
        b.tap((middle[0] + travel * 0.8, middle[1]))
        b.wait_for(cls=pie.PIE)
        _closed(b, where)
        after = b.py(ps.VIEW)
        assert pie._turned(before, after) < 1e-4, (
            "the taps turned the view: %r, %r" % (before["rotation"], after["rotation"]))
    finally:
        _closed(b, where)
        ps._done(b)


def test_a_push_on_the_stick_opens_no_pie(b):
    """A push stays a push: the thumb dragged to the side, and a finger that goes down off the
    middle and rests there, both turn the view and open no pie."""
    where = pie._scene(b, "TOUCH")
    try:
        middle, travel = _stick(b)
        before = b.py(ps.VIEW)
        _push(b, middle, travel, 0.8, 0.0, ms=600)
        dragged = b.py(ps.VIEW)
        assert pie._pie(b) is None, "a drag of the thumb opened the pie"
        assert pie._turned(before, dragged) > 0.005, (
            "the drag did not turn the view: %r" % (dragged["rotation"],))
        off = (middle[0] - travel * 0.8, middle[1])
        b.touch([(0, 1, "b", off[0], off[1]), (900, 1, "e", off[0], off[1])])
        time.sleep(0.3)
        rested = b.py(ps.VIEW)
        assert pie._pie(b) is None, "a finger resting on the stick opened the pie"
        assert pie._turned(dragged, rested) > 0.005, (
            "the resting finger did not turn the view: %r" % (rested["rotation"],))
    finally:
        _closed(b, where)
        ps._done(b)


def test_a_tap_on_the_stick_opens_edit_modes_pie(b):
    """In Edit Mode (Select Box active, nothing running) the tap opens the modeling pie on the
    select mode's palette, as the controller's click: Merge at Center with vertices."""
    where = pie._edit_mode(b, "VERT")
    try:
        middle, _ = _stick(b)
        b.tap(middle)
        b.wait_for(cls=pie.PIE)
        names = pie._names(b)
        assert "Merge at Center" in names and "Draw" not in names, names
    finally:
        _closed(b, where)
        ps._done(b)


def test_with_a_move_running_the_tap_confirms_it(b):
    """Decision 41, as the controller's L3 (`test_tool_commit.py`): a move that is running is
    confirmed by the tap, Select Box comes back, and no pie opens."""
    tc._edit_mode_with(b, "builtin.move")
    b.py("bpy.ops.ed.undo_push(message='Before')\nresult = 1")
    try:
        middle, _ = _stick(b)
        b.py(tc.TRANSLATE)
        b.wait_until(lambda: "TRANSFORM_OT_translate" in b.py(tc.MODAL), timeout=4.0,
                     what="the move running")
        b.tap(middle)
        b.wait_until(lambda: "TRANSFORM_OT_translate" not in b.py(tc.MODAL), timeout=4.0,
                     what="the move ended by the tap")
        assert b.py(tc.LAST_OP) == "TRANSFORM_OT_translate", b.py(tc.LAST_OP)
        b.wait_until(lambda: tc._tool(b) == "builtin.select_box", timeout=4.0,
                     what="Select Box active after the move (%r)" % tc._tool(b))
        assert pie._pie(b) is None, "the pie opened"
    finally:
        ps._done(b)


def test_a_pick_by_the_stick_is_the_brush_the_next_stroke_sculpts_with(b):
    """With the pie up the on-screen stick points in it and its tap picks, as the controller's
    stick and click: Draw raises a bump; the stick's tap opens the pie, a push towards Smooth
    points at it (it stays pointed at when the thumb is let go), a tap picks it, and the same
    stroke over the bump lowers it."""
    where = pie._scene(b, "TOUCH")
    try:
        middle, travel = _stick(b)
        s.snap(b)
        s.stroke(b)
        raised = s.diff(b)
        assert raised["moved"] > 0 and raised["out"] > 0.0, raised
        b.tap(middle)
        b.wait_for(cls=pie.PIE)
        centre = pie._centre(b).center
        smooth = pie._entry(b, "Smooth").center
        dx, dy = smooth[0] - centre[0], smooth[1] - centre[1]
        length = math.hypot(dx, dy)
        assert length > 20.0, "Smooth is at the pie's centre: %r, %r" % (smooth, centre)
        _push(b, middle, travel, 0.9 * dx / length, -0.9 * dy / length, ms=350)
        assert pie._pie(b) is not None, "the push closed the pie"
        assert b.py(pie.BRUSH) == "Draw", "the push alone picked %r" % b.py(pie.BRUSH)
        b.tap(middle)
        b.wait_gone(cls=pie.PIE)
        b.wait_until(lambda: b.py(pie.BRUSH) == "Smooth",
                     what="Smooth picked by the stick (the brush is %r)" % b.py(pie.BRUSH))
        s.snap(b, "bump")
        s.stroke(b)
        smoothed = s.diff(b, "bump")
        assert smoothed["moved"] > 0, smoothed
        assert smoothed["out"] < 0.0, "Smooth did not lower the bump: %r" % (smoothed,)
    finally:
        _closed(b, where)
        ps._done(b)


ACTION = bench.Bench._OBJC + r"""
def _find(view, cls):
    if _msg(view, b'isKindOfClass:', cls, restype=ctypes.c_bool, argtypes=(ctypes.c_void_p,)):
        return view
    subs = _msg(view, b'subviews')
    for i in range(_msg(subs, b'count', restype=ctypes.c_ulong)):
        found = _find(_msg(subs, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,)), cls)
        if found:
            return found
    return None
def _text(s):
    return ctypes.string_at(_msg(s, b'UTF8String')).decode() if s else ''
_cls = _objc.objc_getClass(b'SKPuckStick')
_stick = None
_windows = _msg(_scene, b'windows')
for _i in range(_msg(_windows, b'count', restype=ctypes.c_ulong)):
    _stick = _stick or _find(_msg(_windows, b'objectAtIndex:', _i, argtypes=(ctypes.c_ulong,)), _cls)
result = None
if _stick:
    _actions = _msg(_stick, b'accessibilityCustomActions')
    result = []
    for _i in range(_msg(_actions, b'count', restype=ctypes.c_ulong) if _actions else 0):
        _a = _msg(_actions, b'objectAtIndex:', _i, argtypes=(ctypes.c_ulong,))
        _name = _text(_msg(_a, b'name'))
        result.append(_name)
        if _name == %r:
            # As VoiceOver performs it: the action's selector on its target.
            _sel = _msg(_a, b'selector')
            _f = ctypes.cast(_objc.objc_msgSend, ctypes.CFUNCTYPE(
                ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p))
            result.append(bool(_f(_msg(_a, b'target'), _sel, _a)))
"""


def test_voiceover_opens_the_pie_by_the_sticks_action(b):
    """VoiceOver's user cannot tap a control that takes touches directly: the stick ("Left
    stick") has the action "Open Pie", which does what the tap does."""
    where = pie._scene(b, "TOUCH")
    try:
        _stick(b)
        assert b.py(ACTION % "") == ["Open Pie"], "the stick's actions: %r" % (b.py(ACTION % ""),)
        assert b.py(ACTION % "Open Pie") == ["Open Pie", True]
        b.wait_for(cls=pie.PIE)
    finally:
        _closed(b, where)
        ps._done(b)

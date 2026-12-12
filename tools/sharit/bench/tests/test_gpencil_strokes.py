# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Grease Pencil's Draw Mode with the Apple Pencil: a stroke holds the points the Pencil touched,
and nothing else.

Testers, 12-08: "sometimes it makes marks that aren't being made by the pencil that shoot off the
screen". A drawing tool must never draw a line nobody drew.

The 2D Animation template (Blender's own, `bl_app_templates_system/2D_Animation`: a Grease Pencil
object in Draw Mode over a white canvas, seen through the camera). Each test draws with the Pencil
(and whatever else a hand does meanwhile: a palm landing, a cancelled touch, fingers navigating,
a squeeze, a lift at the screen's edge) and reads the strokes back from the drawing
(`GreasePencilDrawing.strokes`, their points' positions) as places in the window: every point of
every new stroke must lie in the box of what the Pencil touched, with a little room for the
brush's smoothing."""

import time

TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\n"
FACTORY = "bpy.ops.wm.read_homefile(app_template='')\n"

AREA = ("_w = bpy.context.window\n"
        "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
        "_rv = _a.spaces.active.region_3d\n")

# Every stroke of the active object's drawings at the current frame: [points, x0, y0, x1, y1] in
# window pixels (y up), a point behind the view counted as infinitely far.
STROKES = AREA + r'''
from bpy_extras.view3d_utils import location_3d_to_region_2d as _to2d
_o = bpy.context.object
_out = []
for _layer in _o.data.layers:
    _frame = _layer.current_frame()
    if _frame is None:
        continue
    for _st in _frame.drawing.strokes:
        _xs, _ys = [], []
        for _p in _st.points:
            _co = _to2d(_r, _rv, _o.matrix_world @ _p.position)
            if _co is None:
                _xs += [-1e9, 1e9]
                _ys += [-1e9, 1e9]
            else:
                _xs.append(_co.x + _r.x)
                _ys.append(_co.y + _r.y)
        if _xs:
            _out.append([len(_st.points), min(_xs), min(_ys), max(_xs), max(_ys)])
result = _out
'''

STATE = ("result = [bpy.context.mode, bpy.context.object.type if bpy.context.object else None,\n"
         "          bpy.context.preferences.view.interface_style]\n")

VIEW = AREA + ("result = [_rv.view_perspective, list(_rv.view_rotation), _rv.view_distance,\n"
               "          list(_rv.view_location), _rv.view_camera_zoom, list(_rv.view_camera_offset)]\n")

MARGIN = 40.0  # Window pixels around the touched path's box.


def _open(b):
    """The 2D Animation template in Draw Mode, nothing drawn yet."""
    b.py(TEMPLATE, window=False, timeout=60.0)
    b.wait_until(lambda: b.py(STATE)[:2] == ["PAINT_GREASE_PENCIL", "GREASEPENCIL"], timeout=20.0,
                 what="the 2D Animation template in Draw Mode (it is %r)" % (b.py(STATE),))
    time.sleep(1.5)
    b.views()
    assert b.py(STROKES) == [], "the template's drawing isn't empty: %r" % (b.py(STROKES),)


def _close(b):
    """Blender's general template again (the template chosen is kept for the next new file)."""
    b.py(FACTORY, window=False, timeout=60.0)
    time.sleep(1.0)


def _px(b, point):
    """A screen point as window pixels (y up from the bottom), as `STROKES` gives places."""
    sx, sy, sw, sh = b.screen
    return ((point[0] - sx) * b.scale, (sy + sh - point[1]) * b.scale)


def _box(b, points):
    pixels = [_px(b, p) for p in points]
    xs, ys = [p[0] for p in pixels], [p[1] for p in pixels]
    return (min(xs) - MARGIN, min(ys) - MARGIN, max(xs) + MARGIN, max(ys) + MARGIN)


def _line(p0, p1, ms0, ms1, finger, pressure=None, begin=True, end=True, step=16):
    """A touch script's samples for one finger (or the Pencil, with a pressure) along a line."""
    def sample(ms, phase, x, y):
        return (ms, finger, phase, x, y) if pressure is None else (ms, finger, phase, x, y, pressure)
    out = [sample(ms0, "b", p0[0], p0[1])] if begin else []
    steps = max(2, (ms1 - ms0) // step)
    for i in range(1, steps + 1):
        t = i / steps
        out.append(sample(int(ms0 + (ms1 - ms0) * t), "m",
                          p0[0] + (p1[0] - p0[0]) * t, p0[1] + (p1[1] - p0[1]) * t))
    if end:
        out.append(sample(ms1 + 60, "e", p1[0], p1[1]))
    return out


def _strays(b, before, boxes):
    """The new strokes with a point outside every box of what the Pencil touched."""
    strokes = b.py(STROKES)[len(before):]
    out = []
    for n, x0, y0, x1, y1 in strokes:
        if not any(x0 >= bx0 and y0 >= by0 and x1 <= bx1 and y1 <= by1 for bx0, by0, bx1, by1 in boxes):
            out.append([n, round(x0), round(y0), round(x1), round(y1)])
    return strokes, out


def _check(b, before, paths, what, at_least=1):
    time.sleep(0.6)
    boxes = [_box(b, path) for path in paths]
    strokes, strays = _strays(b, before, boxes)
    assert not strays, "%s: marks the Pencil didn't make: %r (the touched boxes %r; all new strokes %r)" % (
        what, strays, [[round(v) for v in box] for box in boxes], [[round(v) for v in s] for s in strokes])
    assert len(strokes) >= at_least, "%s: %d strokes drawn, %d expected at least" % (what, len(strokes), at_least)
    return strokes


def _run(b, body):
    _open(b)
    try:
        body(b)
        assert b.py(STATE)[0] == "PAINT_GREASE_PENCIL", b.py(STATE)
    finally:
        _close(b)


# ---------------------------------------------------------------------------- the plain stroke

def test_a_pencil_stroke_holds_the_touched_points_only(b):
    def body(b):
        for k, (a, c) in enumerate((((0.35, 0.35), (0.6, 0.4)), ((0.4, 0.6), (0.62, 0.52)),
                                    ((0.55, 0.3), (0.45, 0.65)))):
            before = b.py(STROKES)
            p0, p1 = b.view3d_point(*a), b.view3d_point(*c)
            b.pencil_path([p0, p1], ms=500, pressure=0.7)
            strokes = _check(b, before, [[p0, p1]], "stroke %d" % (k + 1))
            # (A straight stroke is kept in a few points: the brush simplifies it.)
            assert len(strokes) == 1 and strokes[0][0] >= 2, strokes
            # The stroke is as long as the path, not a dot at its start.
            x0, y0, x1, y1 = strokes[0][1:]
            want = max(abs(_px(b, p1)[0] - _px(b, p0)[0]), abs(_px(b, p1)[1] - _px(b, p0)[1]))
            assert max(x1 - x0, y1 - y0) > 0.7 * want, (strokes, want)
    _run(b, body)


def test_quick_strokes_one_after_another_stay_apart(b):
    """Hatching: short strokes with a short lift between. No stroke takes a point of another's
    place (a line from one stroke's end to the next one's start)."""
    def body(b):
        before = b.py(STROKES)
        paths = []
        samples = []
        for k in range(6):
            p0 = b.view3d_point(0.35 + 0.05 * k, 0.35)
            p1 = b.view3d_point(0.37 + 0.05 * k, 0.6)
            paths.append([p0, p1])
            samples += _line(p0, p1, k * 260, k * 260 + 140, 1, pressure=0.7)
        b.touch(samples)
        strokes = _check(b, before, paths, "six quick strokes", at_least=6)
        assert len(strokes) == 6, strokes
    _run(b, body)


def _dab(point, ms, finger=1, pressure=0.6, jitter=3.0):
    """The Pencil down, a few points of jitter (too little for a drag) and up: a tap or a dot."""
    x, y = point
    return [(ms, finger, "b", x, y, pressure), (ms + 30, finger, "m", x + jitter, y + 1.0, pressure),
            (ms + 60, finger, "m", x + 1.0, y + jitter, pressure), (ms + 110, finger, "e", x + 1.0, y + jitter, 0.0)]


def test_a_pencil_tap_elsewhere_then_a_stroke_draws_no_line_between(b):
    """The Pencil taps (a dot on the canvas, or a tap on a control), then draws somewhere else:
    the stroke has nothing of the tap's place. (The Pencil's in-between samples of a touch that
    never became a drag were kept and given to the next stroke: a line to where it last tapped.)"""
    def body(b):
        for what, place in (("the canvas's corner", b.view3d_point(0.8, 0.8)),
                            ("a native control", b.one(text="Redo", cls="SKButton").center),
                            ("the screen's edge", (b.screen[0] + b.screen[2] - 2.0, b.screen[1] + b.screen[3] * 0.5))):
            before = b.py(STROKES)
            b.touch(_dab(place, 0))
            time.sleep(0.5)
            p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.55, 0.45)
            b.pencil_path([p0, p1], ms=500, pressure=0.7)
            dot = [(place[0] - 6, place[1] - 6), (place[0] + 6, place[1] + 6)]
            _check(b, before, [[p0, p1], dot], "a stroke after a tap on %s" % what)
    _run(b, body)


# ---------------------------------------------------------------------------- a hand meanwhile

def test_a_palm_landing_during_a_stroke_adds_nothing(b):
    """A finger (the palm's edge) lands beside the stroke and lifts while the Pencil draws."""
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        palm = b.view3d_point(0.7, 0.75)
        samples = _line(p0, p1, 0, 900, 1, pressure=0.7)
        samples += [(300, 2, "b", palm[0], palm[1]), (450, 2, "m", palm[0] + 3, palm[1] + 2),
                    (600, 2, "e", palm[0] + 3, palm[1] + 2)]
        b.touch(sorted(samples, key=lambda s: s[0]))
        _check(b, before, [[p0, p1]], "a palm during the stroke")
    _run(b, body)


def test_a_palm_resting_before_and_after_a_stroke_adds_nothing(b):
    """The palm is down first, the Pencil draws, the Pencil lifts, then the palm."""
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        palm = b.view3d_point(0.7, 0.75)
        samples = [(0, 2, "b", palm[0], palm[1])]
        samples += _line(p0, p1, 200, 900, 1, pressure=0.7)
        samples += [(1200, 2, "m", palm[0] + 4, palm[1] - 3), (1300, 2, "e", palm[0] + 4, palm[1] - 3)]
        view = b.py(VIEW)
        import test_input_table as table
        table._record(b)
        table._clear(b)
        b.touch(sorted(samples, key=lambda s: s[0]))
        kinds = table._kinds(table._events(b))
        assert not [k for k in kinds if k.startswith("RIGHTMOUSE")], (
            "the resting palm opened the context menu: %r" % (kinds,))
        strokes = _check(b, before, [[p0, p1]], "a palm resting around the stroke")
        assert len(strokes) == 1, "the Pencil's stroke with a palm resting: %r" % (strokes,)
        assert b.py(VIEW) == view, "the resting palm moved the view"
    _run(b, body)


def test_a_cancelled_pencil_touch_leaves_no_far_mark(b):
    """The system cancels the Pencil's touch mid-stroke (a system gesture, an alert): what was
    drawn until then may stay or go, but no point lies away from the path."""
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        mid = ((p0[0] + p1[0]) / 2.0, (p0[1] + p1[1]) / 2.0)
        samples = _line(p0, mid, 0, 400, 1, pressure=0.7, end=False)
        samples.append((460, 1, "c", mid[0], mid[1], 0.0))
        b.touch(samples)
        _check(b, before, [[p0, p1]], "a cancelled stroke", at_least=0)
        # The next stroke is its own.
        before = b.py(STROKES)
        q0, q1 = b.view3d_point(0.4, 0.6), b.view3d_point(0.6, 0.62)
        b.pencil_path([q0, q1], ms=400, pressure=0.7)
        _check(b, before, [[q0, q1]], "the stroke after a cancelled one")
    _run(b, body)


def test_two_fingers_navigating_right_after_a_stroke_add_nothing(b):
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        a0, a1 = b.view3d_point(0.4, 0.6), b.view3d_point(0.5, 0.7)
        c0, c1 = b.view3d_point(0.5, 0.6), b.view3d_point(0.6, 0.7)
        samples = _line(p0, p1, 0, 500, 1, pressure=0.7)
        samples += _line(a0, a1, 600, 1000, 2) + _line(c0, c1, 600, 1000, 3)
        b.touch(sorted(samples, key=lambda s: s[0]))
        time.sleep(0.5)
        strokes = b.py(STROKES)[len(before):]
        assert len(strokes) == 1, "strokes after one Pencil stroke and a two finger drag: %r" % (strokes,)
    _run(b, body)


def test_two_fingers_landing_during_a_stroke_leave_no_far_mark(b):
    """Two fingers land and drag while the Pencil is still drawing (the other hand starts to
    move the canvas a moment early)."""
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        a0, a1 = b.view3d_point(0.4, 0.65), b.view3d_point(0.45, 0.75)
        c0, c1 = b.view3d_point(0.5, 0.65), b.view3d_point(0.55, 0.75)
        samples = _line(p0, p1, 0, 900, 1, pressure=0.7)
        samples += _line(a0, a1, 350, 700, 2) + _line(c0, c1, 350, 700, 3)
        b.touch(sorted(samples, key=lambda s: s[0]))
        # (The view may have moved under the stroke: judged with room for the fingers' drag.)
        _check(b, before, [[p0, p1, a0, a1, c0, c1]], "two fingers during the stroke", at_least=0)
    _run(b, body)


def _popup(b):
    """A menu or popup is up (Touch shows Blender's menus and popups as native ones)."""
    return bool([v for v in b.views() if v.cls in b.POPUP_CLASSES or "Popover" in v.cls])


def _hold(b, p0, p1=None, held=900):
    """A finger held still for `held` ms, then (with `p1`) dragged there, and lifted."""
    samples = [(0, 2, "b", p0[0], p0[1]), (held, 2, "m", p0[0], p0[1])]
    end = held
    if p1 is not None:
        samples = samples[:1] + _line(p0, p1, held, held + 500, 2, begin=False, end=False)
        end = held + 500
    last = p1 or p0
    samples.append((end + 80, 2, "e", last[0], last[1]))
    b.touch(samples)
    time.sleep(0.6)


def test_in_pencil_mode_a_fingers_hold_is_a_resting_hand_from_the_start(b):
    """Pencil mode is the person's choice (-=S=- decision 44, the user 12-09: no detection): in a
    fresh run of the app, before any Apple Pencil has touched, a finger held on the canvas is a
    resting hand: it presses nothing and draws nothing, and lifted without moving it opens the
    context menu. (Until 12-09 the hold painted until a Pencil was used. In Touch mode a finger
    draws with a drag at once, and its hold is the menu: `test_work_with.py`.)"""
    # A fresh run of the app: no Pencil seen.
    b.quit()
    b.launch()
    b.reset()
    b.work_with("PENCIL")
    def body(b):
        before = b.py(STROKES)
        h0, h1 = b.view3d_point(0.35, 0.6), b.view3d_point(0.6, 0.62)
        _hold(b, h0, h1)
        assert b.py(STROKES) == before, "a finger's hold then drag drew, no Pencil used yet: %r" % (
            b.py(STROKES)[len(before):],)
        # (The hold opened Blender's context panel, which Blender draws itself: a tap beside it
        # closes it, as a person does.)
        b.tap(b.view3d_point(0.92, 0.9))
        time.sleep(0.8)
        assert b.py(STROKES) == before, b.py(STROKES)[len(before):]
        # Held and lifted without moving: Blender's right click there (its keymap's context menu
        # of the mode, `wm.call_panel` VIEW3D_PT_greasepencil_draw_context_menu, which Blender
        # draws itself), no left press, and still no mark.
        import test_input_table as table
        table._record(b)
        table._clear(b)
        _hold(b, b.view3d_point(0.5, 0.5))
        kinds = table._kinds(table._events(b))
        assert "RIGHTMOUSE/PRESS" in kinds, "a finger's hold sent no right click: %r" % (kinds,)
        assert not [k for k in kinds if k.startswith("LEFTMOUSE")], "a finger's hold pressed: %r" % (kinds,)
        assert b.py(STROKES) == before, b.py(STROKES)[len(before):]
        b.tap(b.view3d_point(0.92, 0.9))
        time.sleep(0.5)
    _run(b, body)


# ---------------------------------------------------------------------------- where it lifts

def test_a_stroke_lifting_at_the_screens_edge_ends_there(b):
    def body(b):
        sx, sy, sw, sh = b.screen
        for what, edge in (("right", (sx + sw - 1.0, sy + sh * 0.5)), ("bottom", (sx + sw * 0.5, sy + sh - 1.0)),
                           ("left", (sx + 1.0, sy + sh * 0.6))):
            before = b.py(STROKES)
            p0 = b.view3d_point(0.5, 0.5)
            b.pencil_path([p0, edge], ms=500, pressure=0.7)
            _check(b, before, [[p0, edge]], "a stroke to the %s edge" % what)
            # And the next one, begun in the middle, has nothing of the edge.
            before = b.py(STROKES)
            q0, q1 = b.view3d_point(0.4, 0.45), b.view3d_point(0.5, 0.4)
            b.pencil_path([q0, q1], ms=300, pressure=0.7)
            _check(b, before, [[q0, q1]], "the stroke after the one to the %s edge" % what)
    _run(b, body)


def test_a_stroke_ending_over_a_native_control_ends_there(b):
    """The Pencil drags from the canvas onto a native control (Undo) and lifts on it."""
    def body(b):
        before = b.py(STROKES)
        p0 = b.view3d_point(0.5, 0.5)
        control = b.one(text="Undo", cls="SKButton").center
        b.pencil_path([p0, control], ms=600, pressure=0.7)
        _check(b, before, [[p0, control]], "a stroke ending over Undo")
        before = b.py(STROKES)
        q0, q1 = b.view3d_point(0.45, 0.4), b.view3d_point(0.6, 0.42)
        b.pencil_path([q0, q1], ms=300, pressure=0.7)
        _check(b, before, [[q0, q1]], "the stroke after the one ending over Undo")
    _run(b, body)


# ---------------------------------------------------------------------------- the Pencil's own

def test_a_squeeze_and_a_double_tap_between_strokes_add_nothing(b):
    def body(b):
        before = b.py(STROKES)
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        b.pencil_path([p0, p1], ms=400, pressure=0.7)
        b.pencil_squeeze(b.view3d_point(0.5, 0.5))
        time.sleep(0.5)
        # Whatever the squeeze opened is closed as a person closes it: a tap beside it.
        if [v for v in b.views() if v.cls in b.POPUP_CLASSES or "Pie" in v.cls]:
            b.tap(b.view3d_point(0.9, 0.9))
            time.sleep(0.5)
        b.pencil_double_tap()
        time.sleep(0.5)
        q0, q1 = b.view3d_point(0.4, 0.6), b.view3d_point(0.6, 0.62)
        b.pencil_path([q0, q1], ms=400, pressure=0.7)
        strokes = _check(b, before, [[p0, p1], [q0, q1]], "strokes around a squeeze and a double tap", at_least=1)
        assert len(strokes) <= 2, strokes
    _run(b, body)


def test_a_stroke_right_after_a_tool_switch_is_its_own(b):
    """Erase picked and Draw picked again by script (the tool system's own operator), then a
    stroke at once."""
    def body(b):
        before = b.py(STROKES)
        b.py(AREA + "with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                    "    bpy.ops.wm.tool_set_by_id(name='builtin_brush.Erase')\n"
                    "    bpy.ops.wm.tool_set_by_id(name='builtin.brush')\n")
        p0, p1 = b.view3d_point(0.35, 0.4), b.view3d_point(0.6, 0.45)
        b.pencil_path([p0, p1], ms=400, pressure=0.7, settle=0.1)
        _check(b, before, [[p0, p1]], "the stroke after a tool switch", at_least=0)
    _run(b, body)

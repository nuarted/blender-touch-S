# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Grease Pencil's pie, Draw Mode (the user, 12-09: "also make a pie menu for grease pencil so when
you use it there is a pie menu in like 2d animation or other layouts that use grease pencil").

It is the sculpt pie's view and rules with Draw Mode's own content: the brushes Blender ships for
the mode (`assets/brushes/essentials_brushes-gp_draw.blend`) and the mode's toolbar
(`space_toolsystem_toolbar.py`), in four palettes: Draw, Fill, Shapes, Edit
(`GHOST_NativeUIIOS.mm` #pie_gpencil_draw_default_config). It opens by the same doors (the
Pencil's squeeze, the controller's stick click, a tap on the on-screen stick); a pick is what the
next stroke draws with; the Pencil's double tap brings the entry before it back; L1 holds the
Size meter and L1 with L2 the Strength meter, L2 alone nothing. Every test of the Pencil and the
controller runs in both styles (`..._touch`, `..._sharit`): it is one pie.

The tests are in Blender's 2D Animation template, as `test_gpencil_strokes.py`'s, and judge by
the drawing (its strokes, their points' radius and opacity). What a brush or tool does is the
manual's:
- `grease_pencil/modes/draw/brushes/index.rst`: "The different draw brushes (pencil, Ink,
  marker, etc.) are settings variations of the same *Draw Brush*", so a picked brush shows in the
  stroke as its own settings: Marker Bold is wider than Pencil (Blender's own sizes, read here).
- `grease_pencil/modes/draw/tools/erase.rst`, the eraser's Mode: "Stroke: Delete an entire
  stroke."
- `grease_pencil/modes/draw/tools.rst`: Box, "Draw rectangular shapes"; `tools/box.rst`: "Click
  (LMB or the Pen tip) and drag the start point. Release on the desired end point. ... Then
  confirm (Return/MMB) or cancel (Esc/RMB)." There is no Return on the glass: the squeeze and
  the stick click confirm the shape, as they confirm a modeling tool's operation (decision 41).
"""

import time

import sculpt_steps as s
import test_gpencil_strokes as g
import test_pie as pie
import test_puck_stick as ps

# The paint settings of the Grease Pencil mode the app is in, and their brush.
PAINT = ("_ts = bpy.context.tool_settings\n"
         "_p = {'PAINT_GREASE_PENCIL': _ts.gpencil_paint,\n"
         "      'SCULPT_GREASE_PENCIL': _ts.gpencil_sculpt_paint,\n"
         "      'WEIGHT_GREASE_PENCIL': _ts.gpencil_weight_paint,\n"
         "      'VERTEX_GREASE_PENCIL': _ts.gpencil_vertex_paint}.get(bpy.context.mode)\n"
         "_b = _p.brush if _p else None\n")
BRUSH = PAINT + "result = _b.name if _b else None\n"
VALUES = PAINT + ("result = {'size': _b.size, 'unprojected': _b.unprojected_size,\n"
                  "          'strength': _b.strength, 'weight': _b.weight}\n")
TOOL = g.AREA + ("with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                 "    result = bpy.context.workspace.tools.from_space_view3d_mode(\n"
                 "        bpy.context.mode).idname\n")

# Every stroke of the drawing at the current frame: its points, the largest radius and the
# largest opacity among them.
DRAWN = r'''
_o = bpy.context.object
_out = []
for _layer in _o.data.layers:
    _frame = _layer.current_frame()
    if _frame is None:
        continue
    for _st in _frame.drawing.strokes:
        _pts = list(_st.points)
        if _pts:
            _out.append({'points': len(_pts), 'radius': max(p.radius for p in _pts),
                         'opacity': max(p.opacity for p in _pts)})
result = _out
'''

DRAW_SLOTS = ("Pencil", "Pen", "Ink Pen", "Marker Bold", "Airbrush", "Eraser Soft")


def _both(fn):
    """One test in each interface style: `test_<name>_touch` and `test_<name>_sharit`."""
    for style, tag in s.STYLES:
        def test(b, _style=style):
            fn(b, _style)
        test.style = style
        test.__doc__ = fn.__doc__
        test.__name__ = "test_%s_%s" % (fn.__name__.lstrip("_"), tag)
        globals()[test.__name__] = test
    return fn


def _run(b, body):
    """The 2D Animation template in Draw Mode with its pie as it ships; `body(b, where)` with
    the point the Pencil hovers at. Whatever a test leaves open is closed after it."""
    g._open(b)
    where = b.view3d_point(0.5, 0.5)
    try:
        pie._reset_pie(b, where)
        assert b.py(g.STROKES) == [], "opening and closing the pie drew something"
        body(b, where)
        assert b.py(g.STATE)[0] == "PAINT_GREASE_PENCIL", b.py(g.STATE)
    finally:
        b.gamepad_off()
        try:
            if pie._pie(b) is not None:
                b.pencil_squeeze(where, phases=(0, 2))
                time.sleep(0.4)
        finally:
            g._close(b)


def _behind(b, under, name):
    """Where the open pie's slot `under` shows its other entry `name`: a finger held on the slot
    fans the slot's other entries out on the arc outside it (they are not there before, so the
    place is read from the app's frame recorder while the finger is down). The finger then
    slides back to the pie's centre and lifts there, which picks nothing: the pie stays open."""
    slot = pie._entry(b, under).center
    centre = pie._centre(b).center
    b.record_start([pie.ELEMENT], ms=1200)
    # (Held under the half second that makes it a hold: a hold opens the slot's editing menu.)
    b.touch([(0, 1, "b", slot[0], slot[1]), (300, 1, "m", slot[0], slot[1]),
             (360, 1, "m", (slot[0] + centre[0]) / 2.0, (slot[1] + centre[1]) / 2.0),
             (420, 1, "m", centre[0], centre[1]), (470, 1, "e", centre[0], centre[1])])
    assert pie._pie(b) is not None, "the finger lifted on the pie's centre closed the pie"
    for _ms, views in b.record_result():
        for v in views:
            if v.get("label") == name:
                x, y, w, h = v["f"]
                return (x + w / 2.0, y + h / 2.0)
    raise AssertionError("a finger held on the %s slot showed no %r behind it" % (under, name))


def _pick(b, where, name, under=None):
    """Picks `name` in the pie as a finger does. `under`: the slot's own entry `name` is behind
    (a finger down on the slot shows the slot's other entries on the arc outside it; it slides
    onto one and lifts there)."""
    pie._open_by_squeeze(b, where)
    to = None if under is None else _behind(b, under, name)
    if under is None:
        b.tap(pie._entry(b, name))
    else:
        slot = pie._entry(b, under).center
        samples = [(0, 1, "b", slot[0], slot[1]), (120, 1, "m", slot[0], slot[1])]
        for i in range(1, 11):
            t = i / 10.0
            samples.append((120 + int(200 * t), 1, "m",
                            slot[0] + (to[0] - slot[0]) * t, slot[1] + (to[1] - slot[1]) * t))
        samples.append((400, 1, "m", to[0], to[1]))
        samples.append((450, 1, "e", to[0], to[1]))
        b.touch(samples)
    b.wait_gone(cls=pie.PIE)
    b.wait_until(lambda: b.py(BRUSH) == name, what="%s to be the active brush" % name)


def _line(b, fy, pressure=1.0):
    """A Pencil line across the middle of the view at height `fy`; returns its two ends."""
    p0, p1 = b.view3d_point(0.35, fy), b.view3d_point(0.65, fy)
    b.pencil_path([p0, p1], ms=450, pressure=pressure)
    time.sleep(0.5)
    return p0, p1


def _across(b, fy):
    """The Pencil drawn down across the line `_line(b, fy)` made, through its middle."""
    b.pencil_path([b.view3d_point(0.5, fy - 0.12), b.view3d_point(0.5, fy + 0.12)], ms=450,
                  pressure=1.0)
    time.sleep(0.5)


# ------------------------------------------------------------------------------- the doors

@_both
def _a_squeeze_opens_draw_modes_pie_where_the_pencil_hovers(b, style):
    """In the 2D Animation template (Draw Mode) the Pencil's squeeze opens Draw Mode's pie around
    the point the Pencil hovers at: the Draw palette, a slot each for Pencil, Pen, Ink Pen,
    Marker Bold, Airbrush and the erasers; none of Sculpt Mode's brushes. A second squeeze
    closes it. Nothing is drawn by either."""
    def body(b, where):
        pie._open_by_squeeze(b, where)
        entries = pie._elements(b)
        names = [n for n, _ in entries]
        assert sorted(names) == sorted(DRAW_SLOTS), names
        xs = [v.center[0] for _, v in entries]
        ys = [v.center[1] for _, v in entries]
        assert min(xs) < where[0] < max(xs) and min(ys) < where[1] < max(ys), (
            "the pie is not around the Pencil's point %r: x %r..%r, y %r..%r" %
            (where, min(xs), max(xs), min(ys), max(ys)))
        b.pencil_squeeze(where, phases=(0, 2))
        b.wait_gone(cls=pie.PIE)
        assert b.py(g.STROKES) == [], b.py(g.STROKES)
    _run(b, body)


@_both
def _the_controllers_stick_click_opens_draw_modes_pie_and_a_picks_in_it(b, style):
    """A game controller's stick click opens the same pie; the stick moves the focus to an entry
    and A picks it: the active brush is the one focused and the pie has closed. B closes a pie
    without a pick."""
    def body(b, where):
        before = b.py(BRUSH)
        b.gamepad()
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=pie.PIE)
        assert sorted(pie._names(b)) == sorted(DRAW_SLOTS), pie._names(b)
        for _ in range(4):
            if pie._pie(b) is None:
                break
            b.gamepad(buttons=("b",))
        b.wait_gone(cls=pie.PIE)
        assert b.py(BRUSH) == before, (before, b.py(BRUSH))
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=pie.PIE)
        b.gamepad(stick=(1.0, 0.0))      # the focus to an entry on the right
        b.gamepad(buttons=("a",))
        b.wait_gone(cls=pie.PIE)
        b.wait_until(lambda: b.py(BRUSH) in DRAW_SLOTS and b.py(BRUSH) != before,
                     what="the controller's pick to change the brush (it is %r)" % (b.py(BRUSH),))
    _run(b, body)


def test_a_tap_on_the_on_screen_stick_opens_draw_modes_pie(b):
    """A tap on the puck's stick is the stick click here too: Draw Mode's pie opens, and nothing
    is drawn."""
    def body(b, where):
        c = ps._shown(b)
        b.tap(ps._mid(c["stick"]))
        b.wait_for(cls=pie.PIE)
        assert sorted(pie._names(b)) == sorted(DRAW_SLOTS), pie._names(b)
        assert b.py(g.STROKES) == [], b.py(g.STROKES)
    try:
        _run(b, body)
    finally:
        ps._done(b)


# ------------------------------------------------------------------ a pick is the next stroke

@_both
def _a_brush_picked_in_the_pie_draws_the_next_stroke(b, style):
    """A tap on an entry makes it the active brush, and the next Pencil stroke is that brush's
    ("settings variations of the same Draw Brush"): a line with Pencil, then one with Marker
    Bold picked in the pie. Each is one stroke where the Pencil went, and the marker's is the
    wider by about what Blender's own sizes of the two brushes say."""
    def body(b, where):
        _pick(b, where, "Pencil")
        pencil = b.py(VALUES)
        a = _line(b, 0.4)
        g._check(b, [], [a], "the Pencil stroke")
        first = b.py(DRAWN)
        assert len(first) == 1, first
        _pick(b, where, "Marker Bold")
        marker = b.py(VALUES)
        assert marker["unprojected"] > pencil["unprojected"] * 1.5, (pencil, marker)
        c = _line(b, 0.62)
        both = b.py(DRAWN)
        assert len(both) == 2, both
        assert both[1]["radius"] > both[0]["radius"] * 1.5, (
            "Marker Bold's stroke is not the wider: %r (the brushes: Pencil %r, Marker Bold %r)" %
            (both, pencil, marker))
        assert len(b.py(g.STROKES)) == 2 and c
    _run(b, body)


@_both
def _the_stroke_eraser_picked_in_the_pie_deletes_the_stroke_it_crosses(b, style):
    """The erasers are one slot of the Draw palette; a finger down on it shows the other two and
    lifts on Eraser Stroke. The tool is then Blender's Erase tool, and the Pencil drawn across a
    line removes the whole line ("Stroke: Delete an entire stroke"), not a piece of it; a line it
    does not cross stays."""
    def body(b, where):
        _pick(b, where, "Pencil")
        _line(b, 0.4)
        _line(b, 0.75)
        assert len(b.py(DRAWN)) == 2, b.py(DRAWN)
        _pick(b, where, "Eraser Stroke", under="Eraser Soft")
        assert b.py(TOOL) == "builtin_brush.Erase", b.py(TOOL)
        _across(b, 0.4)
        left = b.py(DRAWN)
        assert len(left) == 1, "the eraser left %r" % (left,)
    _run(b, body)


@_both
def _a_double_tap_goes_between_the_pen_and_the_eraser(b, style):
    """The Pencil's double tap brings the entry picked before the current one back, and again
    the one before that: Pen, then Eraser Stroke picked in the pie; a double tap and the Pencil
    draws a line again, another and the Pencil across that line deletes it."""
    def body(b, where):
        _pick(b, where, "Pen")
        _pick(b, where, "Eraser Stroke", under="Eraser Soft")
        assert b.pencil_double_tap(), "the pie system did not take the double tap"
        b.wait_until(lambda: b.py(BRUSH) == "Pen", what="the double tap to bring Pen back")
        _line(b, 0.4)
        assert len(b.py(DRAWN)) == 1, b.py(DRAWN)
        assert b.pencil_double_tap()
        b.wait_until(lambda: b.py(BRUSH) == "Eraser Stroke",
                     what="the second double tap to bring Eraser Stroke back")
        _across(b, 0.4)
        assert b.py(DRAWN) == [], b.py(DRAWN)
    _run(b, body)


# ------------------------------------------------------------------------------- the meters

def _meter(b, hold, key, grows, push):
    """Holds `hold` on the controller, pushes the stick for a while, lets go; returns the
    brush's values before and after."""
    before = b.py(VALUES)
    b.gamepad()
    b.gamepad(release=False, **hold)
    b.wait_for(text=key, cls="UILabel")
    b.gamepad(stick=(1.0 if grows else -1.0, 0.0), hold=push, release=False, **hold)
    b.gamepad()                      # let go: the meter closes
    b.wait_gone(text=key, cls="UILabel")
    b.gamepad_off()
    time.sleep(0.4)
    return before, b.py(VALUES)


@_both
def _the_size_meter_makes_the_next_stroke_wider(b, style):
    """Holding L1 shows the Size meter and the stick to the right makes the brush larger, as
    Blender's own radial control does there (the brush's size in pixels, the size it draws at
    following by the same ratio): the same Pencil line is then a wider stroke."""
    def body(b, where):
        _pick(b, where, "Pencil")
        _line(b, 0.4)
        before, after = _meter(b, {"buttons": ("l1",)}, "Size", True, 0.15)
        assert after["size"] > before["size"], (before, after)
        ratio = after["size"] / before["size"]
        assert abs(after["unprojected"] / before["unprojected"] - ratio) < 0.02 * ratio, (
            "the size the brush draws at did not follow its pixels: %r, %r" % (before, after))
        _line(b, 0.62)
        drawn = b.py(DRAWN)
        assert len(drawn) == 2, drawn
        assert drawn[1]["radius"] > drawn[0]["radius"] * min(ratio, 1.5) * 0.8, (drawn, before, after)
    _run(b, body)


@_both
def _the_strength_meter_makes_the_next_stroke_fainter(b, style):
    """Holding L1 and L2 shows the Strength meter and the stick to the left lowers the strength:
    the same Pencil line is then a fainter stroke."""
    def body(b, where):
        _pick(b, where, "Pencil")
        _line(b, 0.4)
        # A short push: a full push crosses the whole range in a bit over a second, and a
        # strength of nothing draws nothing to see.
        before, after = _meter(b, {"buttons": ("l1",), "l2": 1.0}, "Strength", False, 0.25)
        assert 0.0 < after["strength"] < before["strength"], (before, after)
        _line(b, 0.62)
        drawn = b.py(DRAWN)
        assert len(drawn) == 2, drawn
        assert 0.0 < drawn[1]["opacity"] < drawn[0]["opacity"], (drawn, before, after)
    _run(b, body)


@_both
def _l2_alone_shows_no_meter(b, style):
    """Draw Mode has two meters: L2 alone, Sculpt Mode's Falloff, shows none here and changes
    nothing of the brush. (The stick then turns the view, as with nothing held. The Pencil
    brush is sized in the scene, `unprojected`; its size in pixels follows the view, Blender's
    own, so that one is not compared.)"""
    def body(b, where):
        _pick(b, where, "Pencil")
        before = b.py(VALUES)
        before.pop("size")
        b.gamepad()
        b.gamepad(l2=1.0, release=False)
        time.sleep(0.6)
        shown = [t for t in pie.METER_TITLES if b.find(text=t, cls="UILabel")]
        b.gamepad(stick=(1.0, 0.0), hold=0.3, l2=1.0, release=False)
        b.gamepad()
        b.gamepad_off()
        assert shown == [], "L2 alone shows a meter: %r" % (shown,)
        after = b.py(VALUES)
        after.pop("size")
        assert after == before, (before, after)
    _run(b, body)


# --------------------------------------------------------------------------- the palettes

@_both
def _the_shoulder_buttons_step_through_draw_modes_four_palettes(b, style):
    """With the pie open L1 shows the next palette: after Draw, Fill (Fill, Tint, the
    Eyedropper), Shapes (the toolbar's primitives: Line, Box, Circle, Arc in front) and Edit
    (Trim, Interpolate, the selects), then Draw again; L2 the one before."""
    def body(b, where):
        b.gamepad()
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=pie.PIE)
        palettes = (DRAW_SLOTS, ("Fill", "Tint", "Eyedropper"), ("Line", "Box", "Circle", "Arc"),
                    ("Trim", "Interpolate", "Tweak"), DRAW_SLOTS)
        every = set(n for names in palettes for n in names)
        seen = []
        for i in range(len(palettes)):
            if i:
                b.gamepad(buttons=("l1",))
                time.sleep(0.5)
            # (A palette with fewer entries than slots shows its empty slots too: only the
            # entries count.)
            seen.append(sorted(n for n in pie._names(b) if n in every))
        assert seen == [sorted(names) for names in palettes], seen
        b.gamepad(l2=1.0)
        b.wait_until(lambda: "Trim" in pie._names(b), what="the Edit palette by L2")
        b.gamepad(buttons=("l1",))
        b.wait_until(lambda: "Pencil" in pie._names(b), what="the Draw palette again")
    _run(b, body)


@_both
def _a_box_picked_in_the_pie_is_drawn_and_the_squeeze_confirms_it(b, style):
    """Box picked in the Shapes palette is Blender's Box tool ("Draw rectangular shapes"): the
    Pencil dragged from one corner to the other gives a box that stays open to changes ("Then
    confirm (Return/MMB)"). The squeeze confirms it (no pie opens over it); the drawing then
    has one stroke, as wide and as tall as the drag. With nothing left to confirm the next
    squeeze opens the pie, on the palette it was left on."""
    def body(b, where):
        b.gamepad()
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=pie.PIE)
        for _ in range(2):
            b.gamepad(buttons=("l1",))
            time.sleep(0.5)
        b.gamepad_off()
        b.tap(pie._entry(b, "Box"))
        b.wait_gone(cls=pie.PIE)
        b.wait_until(lambda: b.py(TOOL) == "builtin.box", what="the Box tool (it is %r)" % (b.py(TOOL),))
        p0, p1 = b.view3d_point(0.38, 0.35), b.view3d_point(0.62, 0.6)
        b.pencil_path([p0, p1], ms=500, pressure=1.0)
        time.sleep(0.5)
        b.pencil_squeeze(where, phases=(0, 2))
        time.sleep(0.8)
        assert pie._pie(b) is None, "the squeeze opened the pie over a box not yet confirmed"
        strokes = g._check(b, [], [[p0, p1]], "the box")
        assert len(strokes) == 1, strokes
        n, x0, y0, x1, y1 = strokes[0]
        wide, tall = abs(p1[0] - p0[0]) * b.scale, abs(p1[1] - p0[1]) * b.scale
        assert x1 - x0 > wide * 0.8 and y1 - y0 > tall * 0.8, (
            "the stroke is not the box dragged: %r, the drag %.0f by %.0f" % (strokes[0], wide, tall))
        assert b.py(TOOL) == "builtin.box", b.py(TOOL)
        pie._open_by_squeeze(b, where)
        assert "Box" in pie._names(b), pie._names(b)
    _run(b, body)

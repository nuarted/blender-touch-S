# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The brush Color's wheel and value bar in the Properties' Tool tab, worked by finger and by
Pencil (the user, 12-09, with a picture of the dock's Tool tab: "you can't really control it very
well with your touch or with the pencil. It's very erratic. It scrolls the whole bar. It needs to
feel really nice to change these colors").

A touch that begins on the wheel's disc or on the value bar is the control's from touch-down
(`SKTouchClaiming`, `SKScrollView`'s pan does not begin for it): the panel does not scroll, every
move reaches Blender while dragging, and the colour where the finger lifts stays. A drag that
begins elsewhere in the section (a label) still scrolls the panel.

Read from Blender, not from pictures: a timer in Blender records the brush's colour at every
change during the drag (the bench answers one request at a time, so it cannot ask while the
finger moves). The candidates are every paint mode's brush colour and the unified colours; the
one that changed is the picker's. "The colour at the lift point" is what a tap there picks."""

import colorsys
import math
import time

import test_gp_color_section as gc

RECORD = r"""
import bpy
def _cands():
    ts = bpy.context.tool_settings
    out = []
    for name in ('gpencil_paint', 'gpencil_vertex_paint', 'image_paint', 'vertex_paint',
                 'sculpt'):
        ps = getattr(ts, name, None)
        br = getattr(ps, 'brush', None) if ps is not None else None
        out.append(tuple(round(c, 4) for c in br.color) if br is not None else None)
        ups = getattr(ps, 'unified_paint_settings', None) if ps is not None else None
        out.append(tuple(round(c, 4) for c in ups.color) if ups is not None else None)
    ups = getattr(ts, 'unified_paint_settings', None)
    out.append(tuple(round(c, 4) for c in ups.color) if ups is not None else None)
    return out
_st = {'on': True, 'seen': [_cands()]}
bpy.app.driver_namespace['_sk_color_rec'] = _st
def _tick():
    if not _st['on']:
        return None
    c = _cands()
    if c != _st['seen'][-1]:
        _st['seen'].append(c)
    return 0.005
bpy.app.timers.register(_tick, first_interval=0.005)
result = 1
"""

STOP = r"""
import bpy
_st = bpy.app.driver_namespace['_sk_color_rec']
_st['on'] = False
result = _st['seen']
"""

NOW = r"""
import bpy
_st = bpy.app.driver_namespace['_sk_color_rec']
result = _st['seen'][-1]
"""

# A saturated start, so hue and saturation are defined and the value bar has room both ways.
START = r"""
import bpy
ts = bpy.context.tool_settings
for name in ('gpencil_paint', 'gpencil_vertex_paint', 'image_paint', 'vertex_paint', 'sculpt'):
    ps = getattr(ts, name, None)
    br = getattr(ps, 'brush', None) if ps is not None else None
    if br is not None:
        br.color = (0.8, 0.25, 0.2)
    ups = getattr(ps, 'unified_paint_settings', None) if ps is not None else None
    if ups is not None:
        ups.color = (0.8, 0.25, 0.2)
ups = getattr(ts, 'unified_paint_settings', None)
if ups is not None:
    ups.color = (0.8, 0.25, 0.2)
result = 1
"""


def _series(seen):
    """The colours of the one candidate that changed, in order."""
    slots = len(seen[0])
    changed = [i for i in range(slots)
               if seen[0][i] is not None and len({tuple(c[i]) for c in seen if c[i]}) > 1]
    assert changed, "the brush's colour never changed in Blender (%d samples)" % len(seen)
    best = max(changed, key=lambda i: len({tuple(c[i]) for c in seen if c[i]}))
    out = []
    for c in seen:
        col = tuple(c[best])
        if not out or out[-1] != col:
            out.append(col)
    return best, out


def _scroller(b):
    host = gc._host(b)
    scrolls = [v for v in b.find(cls="SKScrollView", inside=host, shown=False)
               if v.get("scroll") is not None]
    assert scrolls, "no scroll view in the panel"
    return max(scrolls, key=lambda v: v.frame[2] * v.frame[3])


def _offset(b, scroller):
    now = [v.get("scroll") for v in b.views() if v["a"] == scroller["a"]]
    return now[0][:2] if now and now[0] else None


def _ready(b, setup):
    b.reset()
    setup(b)
    b.py(START)
    gc._tool_tab(b)
    picker = gc._picker(b)
    b.wait_still(gc._host(b))
    wheel = b.one(cls="SKColorWheel", inside=picker)
    strip = b.one(cls="SKColorStrip", inside=picker)
    assert wheel.shown_fully and strip.shown_fully, "the picker is not in sight: %r %r" % (
        wheel, strip)
    return wheel, strip


def _disc(wheel):
    x, y, w, h = wheel.frame
    r = min(w, h) / 2.0 - 1.0
    return (x + w / 2.0, y + h / 2.0), r


def _at(c, r, angle, k):
    a = math.radians(angle)
    return (c[0] + math.cos(a) * r * k, c[1] - math.sin(a) * r * k)


def _drag(b, points, pencil, ms=900):
    scroller = _scroller(b)
    before = _offset(b, scroller)
    b.py(RECORD)
    time.sleep(0.2)
    if pencil:
        b.pencil_path(points, ms=ms, settle=0.6)
    else:
        b.path(points, ms=ms, settle=0.6)
    seen = b.py(STOP)
    after = _offset(b, scroller)
    return seen, before, after


def _wheel_drag(b, setup, pencil):
    wheel, _strip = _ready(b, setup)
    c, r = _disc(wheel)
    # (A stroke across the disc: around through many hues, in and out in saturation.)
    points = [_at(c, r, 200, 0.3), _at(c, r, 260, 0.6), _at(c, r, 330, 0.8), _at(c, r, 30, 0.5),
              _at(c, r, 90, 0.75), _at(c, r, 140, 0.45)]
    seen, before, after = _drag(b, points, pencil)
    assert before == after, "the panel scrolled under the wheel's drag: %r -> %r" % (before, after)
    slot, colours = _series(seen)
    assert len(colours) >= 8, "only %d colours reached Blender during the drag: %r" % (
        len(colours), colours)
    hues = {round(colorsys.rgb_to_hsv(*col)[0], 2) for col in colours}
    assert len(hues) >= 6, "the hue barely moved along the drag: %r" % sorted(hues)
    last = colours[-1]
    # (Nothing put back once the finger has lifted.)
    time.sleep(0.6)
    b.py(RECORD)
    time.sleep(0.1)
    rest = b.py(NOW)[slot]
    assert _near(rest, last), "the colour changed after the lift: %r -> %r" % (last, rest)
    b.py(STOP)
    # (The colour at the lift point: what a tap there picks.)
    b.py(RECORD)
    b.tap(points[-1], settle=0.5)
    tapped = b.py(STOP)[-1][slot]
    assert _near(tapped, last, 0.03), (
        "the drag ended on %r, a tap where it lifted picks %r" % (last, tapped))


def _near(a, c, tol=0.01):
    return all(abs(x - y) <= tol for x, y in zip(a, c))


def _value_drag(b, setup, pencil):
    _wheel, strip = _ready(b, setup)
    x, y, w, h = strip.frame
    cx = x + w / 2.0
    # (Bottom to top: dark to bright.)
    points = [(cx, y + h * 0.92), (cx, y + h * 0.5), (cx, y + h * 0.1)]
    seen, before, after = _drag(b, points, pencil)
    assert before == after, "the panel scrolled under the value bar's drag: %r -> %r" % (
        before, after)
    _slot, colours = _series(seen)
    # (From touch-down on: the first is the colour before the finger came, the next the one
    # under it as it touched down, at the bar's dark end.)
    colours = colours[1:]
    assert len(colours) >= 8, "only %d colours reached Blender during the drag: %r" % (
        len(colours), colours)
    hsv = [colorsys.rgb_to_hsv(*col) for col in colours]
    lit = [v for v in hsv if v[2] > 0.05]
    hues = [v[0] for v in lit]
    sats = [v[1] for v in lit]
    assert max(hues) - min(hues) < 0.02 and max(sats) - min(sats) < 0.03, (
        "the value bar changed hue or saturation: %r" % hsv)
    values = [v[2] for v in hsv]
    ups = sum(1 for i in range(1, len(values)) if values[i] > values[i - 1] + 1e-4)
    downs = sum(1 for i in range(1, len(values)) if values[i] < values[i - 1] - 1e-4)
    assert min(ups, downs) == 0 and max(ups, downs) >= 6, (
        "the value did not follow the drag one way: %r" % [round(v, 3) for v in values])


def _gp_draw(b):
    b.py(gc.TEMPLATE, timeout=60.0)
    b.py(gc.VERTEX)


def _gp_vertex(b):
    b.py(gc.TEMPLATE, timeout=60.0)
    assert b.py(gc.MODE % "VERTEX_GREASE_PENCIL") == "VERTEX_GREASE_PENCIL"


def _texture(b):
    assert b.py(gc.MODE % "TEXTURE_PAINT") == "PAINT_TEXTURE"


def _vertex(b):
    assert b.py(gc.MODE % "VERTEX_PAINT") == "PAINT_VERTEX"


def _sculpt_paint(b):
    assert b.py(gc.SCULPT_PAINT, timeout=30.0) == ["SCULPT", "Paint Hard"]


def test_a_finger_drag_on_the_wheel_sets_colours_live_and_keeps_the_panel_still(b):
    _wheel_drag(b, _gp_draw, pencil=False)


def test_the_pencil_drags_the_wheel_the_same(b):
    _wheel_drag(b, _gp_draw, pencil=True)


def test_a_finger_drag_on_the_value_bar_changes_only_the_value(b):
    _value_drag(b, _gp_draw, pencil=False)


def test_the_pencil_drags_the_value_bar_the_same(b):
    _value_drag(b, _gp_draw, pencil=True)


def test_the_wheel_drags_in_every_paint_mode(b):
    """Grease Pencil's Vertex Paint, Texture Paint, the mesh's Vertex Paint, Sculpt Mode's paint
    brush: the same wheel."""
    faults = []
    for name, setup in (("gp vertex paint", _gp_vertex), ("texture paint", _texture),
                        ("vertex paint", _vertex), ("sculpt paint", _sculpt_paint)):
        try:
            _wheel_drag(b, setup, pencil=False)
        except AssertionError as e:
            faults.append("%s: %s" % (name, e))
    assert not faults, "; ".join(faults)


def test_a_drag_from_a_label_still_scrolls_the_panel(b):
    wheel, _strip = _ready(b, _gp_draw)
    host = gc._host(b)
    scroller = _scroller(b)
    labels = [v for v in b.find(cls="UILabel*", inside=host)
              if v.text and v.shown_fully and abs(v.frame[1] - wheel.frame[1]) < 400 and
              not (v.frame[0] >= wheel.frame[0] - 2 and
                   v.frame[0] + v.frame[2] <= wheel.frame[0] + wheel.frame[2] + 2 and
                   v.frame[1] >= wheel.frame[1] - 2 and
                   v.frame[1] + v.frame[3] <= wheel.frame[1] + wheel.frame[3] + 2)]
    assert labels, "no label in sight beside the wheel"
    label = min(labels, key=lambda v: abs(v.frame[1] + v.frame[3] / 2.0 - host.visible[1] -
                                          host.visible[3] / 2.0))
    lx, ly, lw, lh = label.frame
    start = (lx + min(lw, 40.0) / 2.0, ly + lh / 2.0)
    before = _offset(b, scroller)
    # (Down when the panel can go back up, else up.)
    dy = 140.0 if before and before[1] > 150 else -140.0
    b.drag(start, (start[0], start[1] + dy), ms=350, end_hold_ms=250, settle=0.3)
    b.wait_still(host)
    after = _offset(b, scroller)
    assert before != after, "a drag from the label %r did not scroll the panel (%r)" % (
        label.text, before)

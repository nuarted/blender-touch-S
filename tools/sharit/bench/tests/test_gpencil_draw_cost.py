# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""What a Grease Pencil stroke costs as the drawing under it grows (12-09, the base for the
growing stroke's own draw): the same Pencil stroke on an empty canvas, over 500 strokes
(50,000 points) and over 3,000 strokes (300,000 points) of the same frame, each time the redraw
(`step->handed over`) and the whole way to the screen, with the brush's own settings that decide
how the stroke follows the tip written beside them.

The numbers go to `notes/pencil-latency-1208.txt`. The test fails only when nothing was measured:
what is fast enough is decided on the iPad's numbers."""

import time

import test_gpencil_strokes as g
import test_pencil_latency as lat

# Wavy lines across the canvas on the active layer's drawing, `count` strokes of `points` points.
FILL = r'''
import math
_o = bpy.context.object
_d = _o.data.layers.active.current_frame().drawing
_count, _n = %d, %d
_first = len(_d.strokes)
_d.add_strokes([_n] * _count)
_pos = _d.attributes["position"]
_flat = [0.0] * (len(_pos.data) * 3)
_pos.data.foreach_get("vector", _flat)
_at = (len(_pos.data) - _count * _n) * 3
for _s in range(_count):
    _z = -1.6 + 3.2 * (_s + 0.5) / _count
    for _i in range(_n):
        _t = _i / (_n - 1)
        _flat[_at] = -2.6 + 5.2 * _t
        _flat[_at + 1] = 0.0
        _flat[_at + 2] = _z + 0.03 * math.sin(_t * 40.0 + _s)
        _at += 3
_pos.data.foreach_set("vector", _flat)
for _name, _value in (("radius", 0.004), ("opacity", 1.0)):
    _a = _d.attributes.get(_name)
    if _a is not None:
        _v = [0.0] * len(_a.data)
        _a.data.foreach_get("value", _v)
        _v[len(_v) - _count * _n:] = [_value] * (_count * _n)
        _a.data.foreach_set("value", _v)
_o.data.update_tag()
for _a in bpy.context.screen.areas:
    _a.tag_redraw()
result = [len(_d.strokes), len(_pos.data)]
'''

BRUSH = r'''
_b = bpy.context.tool_settings.gpencil_paint.brush
_g = _b.gpencil_settings
_out = {"brush": _b.name}
for _owner, _names in ((_b, ("use_smooth_stroke", "smooth_stroke_factor", "smooth_stroke_radius",
                             "spacing", "size", "unprojected_size")),
                       (_g, ("active_smooth_factor", "input_samples", "pen_smooth_factor",
                             "pen_smooth_steps", "pen_subdivision_steps", "simplify_pixel_threshold",
                             "use_settings_stabilizer", "use_settings_postprocess",
                             "use_stroke_random_radius", "caps_type"))):
    for _name in _names:
        if hasattr(_owner, _name):
            _v = getattr(_owner, _name)
            _out[_name] = round(_v, 4) if isinstance(_v, float) else _v
result = _out
'''


def test_a_strokes_cost_as_the_drawing_grows_is_measured(b):
    g._open(b)
    try:
        brush = b.py(BRUSH)
        path = [b.view3d_point(0.3, 0.35), b.view3d_point(0.65, 0.4), b.view3d_point(0.35, 0.6),
                b.view3d_point(0.65, 0.65)]
        results = [("empty canvas", lat._measure(b, path))]
        for count in (500, 2500):
            have = b.py(FILL % (count, 100), timeout=60.0)
            time.sleep(2.0)
            results.append(("%d strokes, %d points under it" % tuple(have), lat._measure(b, path)))
    finally:
        g._close(b)
    lat._note("Grease Pencil brush", repr(brush))
    for what, text in results:
        lat._note("Grease Pencil draw cost, " + what, text)
    for what, text in results:
        assert lat._p50(text, "step->handed over") is not None, "nothing measured (%s): %r" % (what, text)


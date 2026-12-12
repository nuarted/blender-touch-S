# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
What a finger's stroke DOES, working with fingers (-=S=- decision 44: Preferences > Input > Work
with: Fingers; the rows are editors', `test_work_with.py` shows that a stroke runs at all). Here
the stroke is judged by its effect, mode by mode, in both touch interface styles.

A finger has no pressure. Blender gives its events the default tablet data, pressure 1
(`wm_event_system.cc` #wm_event_tablet_data_default), and each mode looks that up in the brush's
pressure curve where the brush has the pressure switch on, else uses 1: Sculpt `mesh/sculpt.cc`
(#brush_strength), Vertex and Weight Paint `mesh/paint_vertex.cc`, Texture Paint
`mesh/paint_image_ops_paint.cc`, Grease Pencil `grease_pencil_utils.cc` (#radius_from_input_sample,
#opacity_from_input_sample). So a finger's stroke is the brush's own Strength and Size in full, as
a mouse's on a desktop. Each test below shows it against the Pencil: the same stroke by a finger
equals the Pencil pressed fully and is more than the Pencil held lightly.

What a brush does is the manual's (`sculpt_paint/sculpting/brushes/brushes.rst`, as in
`test_sculpt.py`): Draw "pushing vertices inwards and outwards from the surface direction", "Add
raises geometry towards the brush, Subtract lowers geometry away from the brush"
(`brush/brush_settings.rst`); Draw Sharp is "on Subtract by default" (`draw_sharp.rst`).
"""

import time

import sculpt_steps as s
import test_gpencil_strokes as gps


def _both(fn):
    """The test in the Touch interface: `test_<name>_touch`. (Work with is the Touch interface's
    (`rna_userdef.cc`, "What one finger does in the Touch interface"): in the -=S=- style one
    finger does not stroke, 6 of the draft's first run, 12-10.)"""
    for style, tag in [(st, tg) for st, tg in s.STYLES if tg == "touch"]:
        def test(b, _style=style):
            fn(b, _style)
        test.style = style
        test.__doc__ = fn.__doc__
        test.__name__ = "test_%s_%s" % (fn.__name__.lstrip("_"), tag)
        globals()[test.__name__] = test
    return fn


VIEW_TURN = ("import bpy\n"
             "_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0]\n"
             "result = [round(v, 5) for v in _a.spaces.active.region_3d.view_rotation]\n")

# The brush's pressure switches, set for the test: with Strength following the pressure, a light
# Pencil goes less deep, and a finger (pressure 1) goes as deep as the Pencil pressed fully.
PRESSURE_STRENGTH = ("import bpy\n_p = bpy.context.tool_settings.%s\n"
                     "_p.brush.use_pressure_strength = True\n"
                     "result = _p.brush.name\n")


def _finger_stroke(b, start, end, ms=600, rest=0.6):
    """One finger from `start` to `end` (places on the ball's front, `sculpt_steps.at`)."""
    p0, p1 = s.at(b, *start), s.at(b, *end)
    mid = ((p0[0] + p1[0]) / 2.0, (p0[1] + p1[1]) / 2.0)
    b.path([p0, mid, p1], ms=ms)
    time.sleep(rest)


def _fingers(b):
    """Working with fingers, in Sculpt Mode on the ball, the view as it stands."""
    s.ball(b)
    s.sculpt_mode(b)
    b.work_with("FINGERS")
    return b.py(VIEW_TURN)


# ---------------------------------------------------------------------- Sculpt Mode

@_both
def _a_fingers_stroke_moves_the_mesh_under_it_the_brushs_way(b, style):
    """Draw raises the surface under the finger, Draw Sharp (on Subtract) lowers it; nothing far
    from the stroke moves, and the view stays."""
    view = _fingers(b)
    for i, (name, way) in enumerate((("Draw", 1.0), ("Draw Sharp", -1.0))):
        s.brush(b, name)
        s.snap(b)
        z = 0.35 - 0.7 * i
        _finger_stroke(b, (-0.3, z), (0.3, z))
        d = s.diff(b)
        assert d["moved"] > 20, "a finger's stroke with %s moved nothing: %r" % (name, d)
        assert d["out"] * way > 0.0, "%s went the wrong way: %r" % (name, d)
        # Under the stroke: the change's middle is at the stroke's height on the ball's front
        # (the view looks along +Y: the front has Y below 0), and it is not wider than the stroke
        # and a brush on each side.
        c = d["center"]
        assert abs(c[2] - z) < 0.25 and c[1] < 0.0, "%s changed the mesh around %r, the " \
            "stroke was at height %.2f on the front" % (name, c, z)
        assert d["radius"] < 0.9, "%s reached %.2f from the stroke's middle" % (name, d["radius"])
    assert b.py(VIEW_TURN) == view, "the view turned"


@_both
def _a_fingers_stroke_is_the_brushs_full_strength(b, style):
    """No pressure is pressure 1: the same stroke goes as deep by a finger as by the Pencil
    pressed fully, and deeper than by the Pencil held lightly."""
    _fingers(b)
    s.brush(b, "Draw")
    b.py(PRESSURE_STRENGTH % "sculpt")
    depth = {}
    for who, z in (("finger", 0.4), ("pencil full", 0.0), ("pencil light", -0.4)):
        s.snap(b)
        if who == "finger":
            _finger_stroke(b, (-0.3, z), (0.3, z))
        else:
            s.stroke(b, (-0.3, z), (0.3, z), pressure=1.0 if who == "pencil full" else 0.25)
        d = s.diff(b)
        assert d["moved"] > 20, "the %s's stroke moved nothing: %r" % (who, d)
        depth[who] = d["max"]
    assert 0.75 < depth["finger"] / depth["pencil full"] < 1.35, depth
    assert depth["finger"] > depth["pencil light"] * 1.5, depth


@_both
def _a_fingers_tap_is_one_dab(b, style):
    """A tap leaves one dab under the finger: as wide and as deep as the Pencil's tap pressed
    fully, no wider than the brush."""
    view = _fingers(b)
    s.brush(b, "Draw")
    b.py(PRESSURE_STRENGTH % "sculpt")
    s.snap(b)
    b.tap(s.at(b, -0.4, 0.0), settle=0.6)
    finger = s.diff(b)
    assert finger["moved"] > 3, "a finger's tap moved nothing: %r" % (finger,)
    assert finger["center"][0] < -0.15 and finger["x_pos"] == 0, \
        "the dab is not under the finger: %r" % (finger,)
    s.snap(b)
    s.dab(b, (0.4, 0.0), pressure=1.0)
    pencil = s.diff(b)
    assert pencil["moved"] > 3, "the Pencil's tap moved nothing: %r" % (pencil,)
    assert 0.6 < finger["radius"] / pencil["radius"] < 1.6, (finger["radius"], pencil["radius"])
    assert 0.6 < finger["max"] / pencil["max"] < 1.6, (finger["max"], pencil["max"])
    assert b.py(VIEW_TURN) == view, "the view turned"


@_both
def _a_fingers_stroke_with_symmetry_is_mirrored(b, style):
    _fingers(b)
    s.brush(b, "Draw")
    s.run(b, "_ob().data.use_mirror_x = True\n")
    try:
        s.snap(b)
        _finger_stroke(b, (0.35, -0.2), (0.6, 0.2))
        d = s.diff(b)
        assert d["x_pos"] > 20 and d["x_neg"] > 20, (d["x_pos"], d["x_neg"])
        assert abs(d["x_pos"] - d["x_neg"]) <= 0.1 * d["x_pos"], (d["x_pos"], d["x_neg"])
    finally:
        s.run(b, "_ob().data.use_mirror_x = False\n")


# ---------------------------------------------------------------------- the paint modes

MODE = "import bpy\nbpy.ops.object.mode_set(mode=%r)\nresult = bpy.context.mode\n"

# What is read of a paint mode's stroke: each vertex's value (a colour's three channels, or a
# weight), as rows. `_values()` is defined by the mode.
READ = r'''
import bpy
import numpy as np
_st = bpy.app.driver_namespace.setdefault("sharit_finger_test", {})
_me = bpy.context.object.data
%s
def _where():
    a = np.empty(len(_me.vertices) * 3, dtype=np.float32)
    _me.vertices.foreach_get('co', a)
    return a.reshape(-1, 3)
'''
SNAP = READ + "_st['before'] = _values()\nresult = len(_st['before'])\n"
DIFF = READ + r'''
_v = _values()
_d = np.abs(_v - _st['before']).max(axis=1)
_ch = _d > 0.02
result = {'changed': int(_ch.sum()), 'peak': float(_d.max()) if len(_d) else 0.0}
if _ch.any():
    _co = _where()[_ch]
    _top = _v[_d >= 0.9 * _d.max()].mean(axis=0)
    result.update({'z': [float(_co[:, 2].min()), float(_co[:, 2].max())],
                   'front': int((_co[:, 1] < 0.0).sum()), 'back': int((_co[:, 1] > 0.2).sum()),
                   'top': [float(x) for x in _top]})
_st['before'] = _v
'''

VERTEX_VALUES = r'''
def _values():
    _c = _me.color_attributes['sharit_finger']
    a = np.empty(len(_c.data) * 4, dtype=np.float32)
    _c.data.foreach_get('color', a)
    return a.reshape(-1, 4)[:, :3].astype(np.float64)
'''
WEIGHT_VALUES = r'''
def _values():
    out = np.zeros((len(_me.vertices), 1))
    for v in _me.vertices:
        for g in v.groups:
            out[v.index, 0] = max(out[v.index, 0], g.weight)
    return out
'''

# Vertex Paint: every vertex mid-grey (a colour per vertex of the test's own: the ball's own
# attribute, if any, may be per corner or in bytes: "internal error setting the array", 12-10),
# the brush pure red at full Strength, following pressure, not accumulating (a stroke gives a
# vertex at most its strongest dab, `paint_weight.cc`/`paint_vertex.cc`: else a light stroke's
# dabs add up to full).
VERTEX_START = r'''
import bpy
_me = bpy.context.object.data
_c = _me.color_attributes.get('sharit_finger')
if _c is None:
    _c = _me.color_attributes.new('sharit_finger', 'FLOAT_COLOR', 'POINT')
_me.color_attributes.active_color = _c
for _d in _me.color_attributes.active_color.data:
    _d.color = (0.5, 0.5, 0.5, 1.0)
_me.update()
_p = bpy.context.tool_settings.vertex_paint
_u = _p.unified_paint_settings
for _c in (_p.brush, _u):
    _c.color = (1.0, 0.0, 0.0)
    _c.strength = 1.0
_p.brush.use_pressure_strength = True
_p.brush.use_accumulate = False
result = [_p.brush.name, _p.brush.blend]
'''
# Weight Paint: the brush's weight 1 at full Strength, following pressure, not accumulating (the
# draft's light Pencil reached weight 1 too, 12-10).
WEIGHT_START = r'''
import bpy
_p = bpy.context.tool_settings.weight_paint
_u = _p.unified_paint_settings
for _c in (_p.brush, _u):
    _c.weight = 1.0
    _c.strength = 1.0
_p.brush.use_pressure_strength = True
_p.brush.use_accumulate = False
result = [_p.brush.name, _p.brush.blend]
'''


def _painted(b, mode, context, values, start):
    """The ball in `mode`, working with fingers: a finger's stroke, the Pencil's pressed fully and
    the Pencil's held lightly, each at its own height. What each changed."""
    s.ball(b)
    got = b.py(MODE % mode)
    assert got == context, "the mode is %r, not %r" % (got, context)
    time.sleep(0.5)
    b.views()
    b.work_with("FINGERS")
    b.py(start)
    view = b.py(VIEW_TURN)
    b.py(SNAP % values)
    out = {}
    for who, z in (("finger", 0.4), ("pencil full", 0.0), ("pencil light", -0.4)):
        if who == "finger":
            _finger_stroke(b, (-0.3, z), (0.3, z))
        else:
            s.stroke(b, (-0.3, z), (0.3, z), pressure=1.0 if who == "pencil full" else 0.25)
        d = b.py(DIFF % values)
        assert d["changed"] > 10, "the %s's stroke painted nothing in %s: %r" % (who, context, d)
        # Under the stroke: on the ball's front, around the stroke's height.
        assert d["z"][0] > z - 0.45 and d["z"][1] < z + 0.45 and d["back"] == 0, \
            "the %s's stroke at height %.1f painted %r" % (who, z, d)
        out[who] = d
    assert b.py(VIEW_TURN) == view, "the view turned"
    return out


def _full_strength(painted, light_is_less=True):
    """A finger's paint is the Pencil's pressed fully, and (`light_is_less`) more than the
    Pencil's held lightly."""
    peak = {who: d["peak"] for who, d in painted.items()}
    assert 0.8 < peak["finger"] / peak["pencil full"] < 1.25, peak
    if light_is_less:
        assert peak["finger"] > peak["pencil light"] * 1.3, peak


@_both
def _a_fingers_stroke_paints_the_brushs_colour_in_full_on_the_vertices(b, style):
    """Vertex Paint: under the finger the vertices take the brush's colour, all of it at full
    Strength (mid-grey to pure red: red up by a half, green and blue down to nothing)."""
    painted = _painted(b, "VERTEX_PAINT", "PAINT_VERTEX", VERTEX_VALUES, VERTEX_START)
    top = painted["finger"]["top"]
    assert top[0] > 0.9 and top[1] < 0.1 and top[2] < 0.1, \
        "the most painted vertices are %r, the brush is pure red at full strength" % (top,)
    # Not "the light Pencil paints less at its strongest": Vertex Paint caps a stroke by the
    # brush's Strength alone, pressure only weighs each dab, so a light stroke's dabs reach the
    # cap too (`paint_vertex.cc` #vpaint_blend, its `brush_alpha_value`; 12-10: 0.47 of 0.5).
    _full_strength(painted, light_is_less=False)


@_both
def _a_fingers_stroke_paints_the_brushs_weight_in_full(b, style):
    """Weight Paint: under the finger the vertices take the brush's Weight, all of it at full
    Strength (the stroke adds the group, as with a mouse)."""
    painted = _painted(b, "WEIGHT_PAINT", "PAINT_WEIGHT", WEIGHT_VALUES, WEIGHT_START)
    top = painted["finger"]["top"]
    assert top[0] > 0.9, "the most painted vertices weigh %r, the brush's weight is 1" % (top,)
    _full_strength(painted)


# Texture Paint: a UV sphere (the ball has no UV map) with a mid-grey image to paint on, the
# brush pure red at full Strength, following pressure.
TEXTURE_START = r'''
import bpy
bpy.ops.object.mode_set(mode='OBJECT')
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete()
bpy.ops.mesh.primitive_uv_sphere_add(segments=64, ring_count=32, radius=1.5)
bpy.ops.object.mode_set(mode='TEXTURE_PAINT')
bpy.ops.paint.add_texture_paint_slot(type='BASE_COLOR', slot_type='IMAGE', name='sharit_finger',
                                     color=(0.5, 0.5, 0.5, 1.0), width=256, height=256)
_p = bpy.context.tool_settings.image_paint
_u = _p.unified_paint_settings
for _c in (_p.brush, _u):
    _c.color = (1.0, 0.0, 0.0)
    _c.strength = 1.0
_p.brush.use_pressure_strength = True
result = [bpy.context.mode, _p.brush.name, _p.brush.blend]
'''
PIXELS = r'''
import bpy
import numpy as np
_st = bpy.app.driver_namespace.setdefault("sharit_finger_test", {})
_i = [i for i in bpy.data.images if i.name.startswith('sharit_finger')][-1]
_a = np.empty(_i.size[0] * _i.size[1] * 4, dtype=np.float32)
_i.pixels.foreach_get(_a)
_a = _a.reshape(-1, 4)[:, :3].astype(np.float64)
_b = _st.get('pixels')
_st['pixels'] = _a
result = None
if _b is not None and len(_b) == len(_a):
    _d = np.abs(_a - _b).max(axis=1)
    _ch = _d > 0.02
    result = {'changed': int(_ch.sum()), 'peak': float(_d.max()),
              'top': [float(x) for x in _a[_d >= 0.9 * _d.max()].mean(axis=0)] if _ch.any() else []}
'''


@_both
def _a_fingers_stroke_paints_the_brushs_colour_in_full_on_the_texture(b, style):
    """Texture Paint: under the finger the image takes the brush's colour, all of it at full
    Strength."""
    got = b.py(TEXTURE_START, timeout=60.0)
    assert got[0] == "PAINT_TEXTURE", got
    time.sleep(0.8)
    b.views()
    b.work_with("FINGERS")
    view = b.py(VIEW_TURN)
    b.py("import bpy\nbpy.app.driver_namespace.setdefault('sharit_finger_test', {})"
         ".pop('pixels', None)\n")
    b.py(PIXELS)
    painted = {}
    for who, z in (("finger", 0.5), ("pencil full", 0.0), ("pencil light", -0.5)):
        points = [b.world_point((x, 0.0, z)) for x in (-0.5, 0.0, 0.5)]
        if who == "finger":
            b.path(points, ms=600)
        else:
            b.pencil_path(points, ms=600, pressure=1.0 if who == "pencil full" else 0.25)
        time.sleep(0.8)
        d = b.py(PIXELS)
        assert d and d["changed"] > 20, "the %s's stroke painted nothing: %r" % (who, d)
        painted[who] = d
    top = painted["finger"]["top"]
    assert top[0] > 0.9 and top[1] < 0.1 and top[2] < 0.1, \
        "the most painted pixels are %r, the brush is pure red at full strength" % (top,)
    _full_strength(painted)
    assert b.py(VIEW_TURN) == view, "the view turned"


# ---------------------------------------------------------------------- Grease Pencil, Draw Mode

# Each stroke's points: how many, and the spread of their radius and opacity.
POINTS = gps.AREA + r'''
_out = []
for _layer in bpy.context.object.data.layers:
    _frame = _layer.current_frame()
    if _frame is None:
        continue
    for _st in _frame.drawing.strokes:
        _rad = [_p.radius for _p in _st.points]
        _op = [_p.opacity for _p in _st.points]
        _out.append({'points': len(_rad), 'radius': [min(_rad), max(_rad)],
                     'opacity': [min(_op), max(_op)]})
result = _out
'''
GP_BRUSH = ("import bpy\n_b = bpy.context.tool_settings.gpencil_paint.brush\n"
            "_b.use_pressure_size = True\n_b.use_pressure_strength = True\n"
            "result = [_b.name, _b.size, _b.strength]\n")


def _line(b, y):
    return [b.view3d_point(0.35, y), b.view3d_point(0.5, y - 0.03), b.view3d_point(0.65, y)]


@_both
def _a_fingers_stroke_draws_an_even_line_of_the_brushs_size(b, style):
    """Draw Mode: a finger's drag adds one stroke along the touched path, every point with the
    same radius and opacity (no pressure: the brush's own Size and Strength), as wide as the
    Pencil's pressed fully and wider than the Pencil's held lightly."""
    gps._open(b)
    try:
        b.work_with("FINGERS")
        b.py(GP_BRUSH)
        before = b.py(gps.STROKES)
        finger = _line(b, 0.35)
        b.path(finger, ms=600, settle=0.6)
        gps._check(b, before, [finger], "a finger's stroke")
        strokes = b.py(POINTS)
        assert len(strokes) == len(before) + 1, "strokes %r, before %r" % (strokes, before)
        f = strokes[-1]
        assert f["points"] >= 3, f
        assert f["radius"][1] - f["radius"][0] <= 0.02 * f["radius"][1], \
            "a finger's line is not even: its radius goes %r" % (f["radius"],)
        assert f["opacity"][1] - f["opacity"][0] <= 0.02, \
            "a finger's line is not even: its opacity goes %r" % (f["opacity"],)
        b.pencil_path(_line(b, 0.5), ms=600, pressure=1.0, settle=0.6)
        b.pencil_path(_line(b, 0.65), ms=600, pressure=0.25, settle=0.6)
        strokes = b.py(POINTS)
        assert len(strokes) == len(before) + 3, strokes
        full, light = strokes[-2], strokes[-1]
        assert 0.8 < f["radius"][1] / full["radius"][1] < 1.25, (f, full)
        assert f["radius"][1] > light["radius"][1] * 1.3, (f, light)
    finally:
        gps._close(b)

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Grease Pencil's Draw Mode: while the Pencil's stroke grows, only that stroke's buffers are
built for each sample; the buffers of everything else are built once and kept (12-09,
`draw/intern/sharit_grease_pencil_stroke.hh`; before, the whole drawing was built again for every
sample and a stroke over a full drawing fell seconds behind the Pencil,
`notes/gp-stroke-cost-1209.md`).

Nothing a person sees may differ. Each test draws over a drawing that is already there and stops
with the Pencil still down: the picture of the screen with the kept buffers must be the picture
without them (the whole object built anew, as Blender does), for the same stroke at the same
moment, and the drawing's points the same; then the Pencil lifts and the same holds for the
finished drawing. The cases are the ones the stroke's place in the order or its look depend on:
strokes under it and over it in its layer ("Draw on Back"), layers under and over its own, a
layer mask, a blend mode, a fill, an onion skin, multiframe editing, a second Grease Pencil
object; and what may arrive while the Pencil is down or right after: a frame change, a save,
Undo.

And the point of it: during a stroke the whole object's buffers are not built at all, the kept
ones once, the stroke's own for its samples. The tools that change other strokes (the erasers,
Tint, the sculpt brushes) never have kept buffers."""

import os
import threading
import time

import sculpt_steps as s
import test_gpencil_draw_cost as cost
import test_gpencil_strokes as g

SPLIT = "import _sharit_frame\nresult = list(_sharit_frame.gpencil_stroke_split(%s))\n"
REDRAW = g.AREA + "_a.tag_redraw()\n"

# Strokes on a drawing: `_strokes(drawing, rows)`, each row a list of (x, z) on the canvas, with
# one radius and opacity for all.
HELPERS = r'''
def _strokes(_d, _rows, _radius, _opacity):
    _first = sum(len(_s.points) for _s in _d.strokes)
    _d.add_strokes([len(_r) for _r in _rows])
    _pos = _d.attributes["position"]
    _flat = [0.0] * (len(_pos.data) * 3)
    _pos.data.foreach_get("vector", _flat)
    _at = _first * 3
    for _r in _rows:
        for _x, _z in _r:
            _flat[_at:_at + 3] = [_x, 0.0, _z]
            _at += 3
    _pos.data.foreach_set("vector", _flat)
    _n = len(_pos.data) - _first
    for _name, _value in (("radius", _radius), ("opacity", _opacity)):
        _a = _d.attributes.get(_name) or _d.attributes.new(_name, 'FLOAT', 'POINT')
        _v = [0.0] * len(_a.data)
        _a.data.foreach_get("value", _v)
        _v[_first:] = [_value] * _n
        _a.data.foreach_set("value", _v)

def _columns(_count, _n, _x0, _x1, _z0, _z1):
    return [[(_x0 + (_x1 - _x0) * (_s + 0.5) / _count, _z0 + (_z1 - _z0) * _i / (_n - 1.0))
             for _i in range(_n)] for _s in range(_count)]

def _rows(_count, _n, _x0, _x1, _z0, _z1):
    return [[(_x0 + (_x1 - _x0) * _i / (_n - 1.0), _z0 + (_z1 - _z0) * (_s + 0.5) / _count)
             for _i in range(_n)] for _s in range(_count)]

_o = bpy.context.object
_gp = _o.data
_scene = bpy.context.scene
'''

# Thick, half-clear strokes crossing where the Pencil will draw, so that what lies over what
# shows in every pixel they share.
UNDER = HELPERS + r'''
_strokes(_gp.layers.active.current_frame().drawing, _columns(12, 40, -1.6, 1.6, -1.1, 1.1), 0.035, 0.6)
_gp.update_tag()
result = len(_gp.layers.active.current_frame().drawing.strokes)
'''

# A layer under the active one and a layer over it, each with strokes of its own across the same
# place: the stroke is drawn on the middle one.
LAYERS = HELPERS + r'''
_active = _gp.layers.active
_top = _gp.layers.new("Above", set_active=False)
_strokes(_top.frames.new(_scene.frame_current).drawing, _rows(6, 30, -1.6, 1.6, -0.9, 0.9), 0.03, 0.5)
_low = _gp.layers.new("Below", set_active=False)
_strokes(_low.frames.new(_scene.frame_current).drawing, _rows(5, 30, -1.6, 1.6, -0.7, 0.7), 0.06, 0.9)
_gp.layers.move_bottom(_low)
_gp.layers.move_top(_top)
_gp.layers.active = _active
_gp.update_tag()
result = [l.name for l in _gp.layers]
'''

# The active layer masked by another layer's strokes (pale, so that what shows inside them can be
# told from them): the growing stroke shows only inside them.
MASK = HELPERS + r'''
_active = _gp.layers.active
_m = _gp.layers.new("Mask", set_active=False)
_strokes(_m.frames.new(_scene.frame_current).drawing, _rows(3, 30, -1.6, 0.2, -0.8, 0.8), 0.22, 0.3)
_gp.layers.active = _active
_active.use_masks = True
_active.mask_layers.add(_m)
_gp.update_tag()
result = [_active.use_masks, len(_active.mask_layers)]
'''

BLEND = HELPERS + r'''
_gp.layers.active.blend_mode = 'MULTIPLY'
_gp.layers.active.opacity = 0.8
_gp.update_tag()
result = _gp.layers.active.blend_mode
'''

# A key two frames on with strokes of its own, the scene back on the first.
SECOND_KEY = HELPERS + r'''
_layer = _gp.layers.active
_strokes(_layer.frames.new(_scene.frame_current + 2).drawing, _rows(4, 20, -1.2, 1.2, -0.6, 0.6), 0.03, 0.8)
_gp.update_tag()
result = len(_layer.frames)
'''

ONION = SECOND_KEY + r'''
_layer.use_onion_skinning = True
_gp.ghost_after_range = 3
for _area in bpy.context.screen.areas:
    if _area.type == 'VIEW_3D':
        _area.spaces.active.overlay.show_overlays = True
        _area.spaces.active.overlay.use_gpencil_onion_skin = True
'''

MULTIFRAME = SECOND_KEY + r'''
for _f in _layer.frames:
    _f.select = True
_scene.tool_settings.use_grease_pencil_multi_frame_editing = True
result = _scene.tool_settings.use_grease_pencil_multi_frame_editing
'''

# A second Grease Pencil object, in front of the first one's strokes.
SECOND_OBJECT = HELPERS + r'''
_gp2 = bpy.data.grease_pencils.new("Second")
_o2 = bpy.data.objects.new("Second", _gp2)
_o.users_collection[0].objects.link(_o2)
_l2 = _gp2.layers.new("Lines")
_strokes(_l2.frames.new(_scene.frame_current).drawing, _rows(5, 30, -1.4, 1.4, -1.0, 1.0), 0.05, 0.7)
for _m in _gp.materials:
    _gp2.materials.append(_m)
_o2.location = (0.0, -0.2, 0.0)
_gp2.update_tag()
result = [ob.name for ob in _scene.objects if ob.type == 'GREASEPENCIL']
'''

ON_BACK = "bpy.context.tool_settings.use_gpencil_draw_onback = %s\n"

# The brush draws a fill, with its line ('BOTH') or alone ('FILL'), and the materials show fills.
FILL_BRUSH = r"""
_b = bpy.context.tool_settings.gpencil_paint.brush
_b.gpencil_settings.stroke_type = %r
for _m in bpy.context.object.data.materials:
    if _m is not None and _m.grease_pencil is not None:
        _m.grease_pencil.show_fill = True
        _m.grease_pencil.fill_color = (0.1, 0.5, 0.9, 0.6)
result = _b.gpencil_settings.stroke_type
"""

# The fill of the newest stroke of the active layer's drawing (0: none).
FILL_ID = r"""
_d = bpy.context.object.data.layers.active.current_frame().drawing
_a = _d.attributes.get("fill_id")
result = 0 if _a is None else _a.data[len(_a.data) - 1].value
"""

FRAME = "bpy.context.scene.frame_set(bpy.context.scene.frame_current + (%d))\nresult = bpy.context.scene.frame_current\n"


def _frames(b, n=3):
    for _ in range(n):
        b.py(REDRAW)
        time.sleep(0.25)


def _differ(b, p, q, tol=3):
    """How many pixels of the canvas's middle differ between two pictures of the screen."""
    w, h, rows_p, bpp, bpc = p
    assert (w, h, bpp, bpc) == (q[0], q[1], q[3], q[4]), "the pictures' sizes differ"
    rows_q = q[2]
    x0, x1 = int(w * 0.12), int(w * 0.88)
    n = 0
    for y in range(int(h * 0.14), int(h * 0.9)):
        a, c = rows_p[y][x0 * bpp:x1 * bpp], rows_q[y][x0 * bpp:x1 * bpp]
        if a == c:
            continue
        for x in range(0, len(a), bpp):
            if any(abs(a[x + k * bpc] - c[x + k * bpc]) > tol for k in range(3)):
                n += 1
    return n


def _same_picture(b, tag, what):
    """The screen with the kept buffers, without them, and with them again: the same picture,
    and the same points in the drawing. Returns the first picture."""
    pictures, points = [], []
    for i, on in enumerate((True, False, True)):
        b.py(SPLIT % on)
        _frames(b)
        pictures.append(b.picture("%s_%d_%s" % (tag, i, "kept" if on else "whole")))
        points.append(b.py(g.STROKES))
    kept, whole, again = pictures
    noise = _differ(b, kept, again)
    diff = _differ(b, kept, whole)
    assert diff <= noise, (
        "%s: the screen with the kept buffers differs from the whole build's in %d pixels (two "
        "pictures of the same differ in %d): %s" % (what, diff, noise, b.last_picture))
    assert points[0] == points[1] == points[2], "%s: the drawing's points changed" % what
    return kept


def _stroke_held(b, body, hold_ms):
    """Draws across the canvas and holds the Pencil down; `body` runs while it is down; then it
    lifts. The stroke crosses itself, so its own overlap is in the picture too."""
    pts = [b.view3d_point(0.3, 0.3), b.view3d_point(0.7, 0.4), b.view3d_point(0.35, 0.6),
           b.view3d_point(0.7, 0.7), b.view3d_point(0.5, 0.35)]
    samples = [(0, 1, "b", pts[0][0], pts[0][1], 0.8)]
    ms = 0
    for p0, p1 in zip(pts, pts[1:]):
        samples += g._line(p0, p1, ms, ms + 240, 1, pressure=0.8, begin=False, end=False)
        ms += 240
    samples.append((ms + hold_ms, 1, "e", pts[-1][0], pts[-1][1], 0.0))
    failed = []

    def play():
        try:
            b.touch(samples, timeout=hold_ms / 1000.0 + 40.0)
        except Exception as e:  # (Shown by the test's own thread.)
            failed.append(e)

    thread = threading.Thread(target=play)
    started = time.time()
    thread.start()
    try:
        time.sleep(ms / 1000.0 + 0.8)
        body()
        assert time.time() - started < (ms + hold_ms) / 1000.0 - 0.3, (
            "the Pencil lifted before the pictures were taken (%.1f s)" % (time.time() - started))
    finally:
        thread.join()
    assert not failed, failed
    time.sleep(0.6)


def _case(b, tag, what, setup=None, down=None, lifted=None, hold_ms=18000):
    """`setup(b)` before the stroke; `down(b)` with the Pencil still down, after the pictures;
    `lifted(b, before, empty)` after the lift and its pictures."""
    g._open(b)
    try:
        b.py(SPLIT % True)
        b.py(UNDER)
        if setup:
            setup(b)
        # (What the scripts drew is an undo step of its own, as if a person had drawn it.)
        b.py("bpy.ops.ed.undo_push(message='Drawn by the test')\n")
        _frames(b)
        before = b.py(g.STROKES)
        empty = b.picture(tag + "_before")
        seen = {}

        def body():
            seen["down"] = _same_picture(b, tag + "_down", what + ", the Pencil still down")
            if down:
                down(b)

        _stroke_held(b, body, hold_ms)
        after = b.py(g.STROKES)
        assert len(after) >= len(before) + 1, "%s: no stroke was drawn" % what
        # (The stroke is in the picture taken while it grew.)
        drawn = _differ(b, seen["down"], empty)
        assert drawn > 200, (
            "%s: the growing stroke is not in the picture taken with the Pencil down (%d pixels "
            "differ from the picture before it)" % (what, drawn))
        _same_picture(b, tag + "_lifted", what + ", the Pencil lifted")
        if lifted:
            lifted(b, before, empty)
    finally:
        b.py(SPLIT % True)
        b.py(ON_BACK % False)
        g._close(b)


def test_a_growing_stroke_over_other_strokes_looks_as_the_whole_build_does(b):
    _case(b, "split_over", "a stroke over other strokes")


def test_a_growing_stroke_drawn_on_back_looks_as_the_whole_build_does(b):
    _case(b, "split_back", "a stroke drawn on back", lambda b: b.py(ON_BACK % True))


def test_a_growing_stroke_on_a_middle_layer_looks_as_the_whole_build_does(b):
    def setup(b):
        assert b.py(LAYERS)[0] == "Below", "the layers' order"
    _case(b, "split_layers", "a stroke on the middle one of three layers", setup)


def test_a_growing_stroke_on_a_masked_layer_looks_as_the_whole_build_does(b):
    def setup(b):
        assert b.py(MASK) == [True, 1]
    _case(b, "split_mask", "a stroke on a masked layer", setup)


def test_a_growing_stroke_on_a_multiply_layer_looks_as_the_whole_build_does(b):
    def setup(b):
        b.py(LAYERS)
        assert b.py(BLEND) == "MULTIPLY"
    _case(b, "split_blend", "a stroke on a layer that multiplies", setup)


def _fill_case(b, tag, what, stroke_type):
    def setup(b):
        assert b.py(FILL_BRUSH % stroke_type) == stroke_type

    def lifted(b, before, empty):
        assert b.py(FILL_ID) != 0, "%s: the stroke drawn has no fill" % what
    _case(b, tag, what, setup, lifted=lifted)


def test_a_growing_stroke_with_a_fill_looks_as_the_whole_build_does(b):
    _fill_case(b, "split_fill", "a stroke with a line and a fill", "BOTH")


def test_a_growing_fill_without_a_line_looks_as_the_whole_build_does(b):
    _fill_case(b, "split_fill_only", "a fill without a line", "FILL")


def test_a_growing_stroke_beside_an_onion_skin_looks_as_the_whole_build_does(b):
    _case(b, "split_onion", "a stroke with an onion skin in sight", lambda b: b.py(ONION))


def test_a_growing_stroke_in_multiframe_editing_looks_as_the_whole_build_does(b):
    def setup(b):
        assert b.py(MULTIFRAME) is True
    _case(b, "split_multiframe", "a stroke in multiframe editing", setup)


def test_a_growing_stroke_beside_a_second_object_looks_as_the_whole_build_does(b):
    def setup(b):
        assert len(b.py(SECOND_OBJECT)) == 2
    _case(b, "split_object", "a stroke with a second Grease Pencil object in sight", setup)


def test_a_frame_change_and_a_save_while_the_pencil_is_down_show_what_blender_shows(b):
    """The frame moves to another key while the Pencil is down (a script, a controller, playback):
    the screen is the other key's drawing, the same with the kept buffers and without; back on
    the stroke's frame the growing stroke shows again. Then the file is saved as a copy with the
    Pencil still down: the screen stays the same. (Blender's own autosave waits for the stroke to
    end, `wm_autosave_timer`.)"""
    tag, what = "split_frame", "a frame change with the Pencil down"
    path = os.path.join(b.docs, "sharit_bench_gp_split_copy.blend")

    def down(b):
        b.py(FRAME % 2)
        _same_picture(b, tag + "_other_key", what + ", on the other key")
        b.py(FRAME % -2)
        _same_picture(b, tag + "_back", what + ", back on the stroke's frame")
        b.py("bpy.ops.wm.save_as_mainfile(filepath=%r, copy=True)\n" % path, timeout=30.0)
        _same_picture(b, tag + "_saved", "a save with the Pencil down")

    try:
        _case(b, tag, what, lambda b: b.py(SECOND_KEY), down=down, hold_ms=50000)
    finally:
        if os.path.exists(path):
            os.remove(path)


def test_undo_right_after_a_stroke_gives_the_drawing_before_it(b):
    def lifted(b, before, empty):
        # Undo as a person does it: Touch's Undo button, the -=S=- style's two fingers tapped.
        s.undo(b, b.py(g.STATE)[2])
        b.wait_until(lambda: b.py(g.STROKES) == before, timeout=5.0,
                     what="Undo taking the stroke back")
        undone = _same_picture(b, "split_undo_undone", "after Undo")
        # (But for the brush's ring, which is where the Pencil last was: a few hundred pixels,
        # where the stroke was tens of thousands.)
        left = _differ(b, undone, empty)
        assert left <= 1500, (
            "after Undo the screen is not the drawing before the stroke (%d pixels differ): %s" % (
                left, b.last_picture))
    _case(b, "split_undo", "a stroke that is undone", lifted=lifted)


def test_a_growing_stroke_builds_its_own_buffers_and_not_the_drawings(b):
    """Over a drawing of 500 strokes: from the Pencil's touch to its lift the whole object's
    buffers are never built, the kept ones once, the stroke's own again and again; the lift
    builds the whole once."""
    g._open(b)
    try:
        b.py(SPLIT % True)
        b.py(cost.FILL % (500, 100), timeout=60.0)
        _frames(b)
        start = b.py(SPLIT % "None")
        b.pencil_path([b.view3d_point(0.3, 0.35), b.view3d_point(0.65, 0.4),
                       b.view3d_point(0.35, 0.6), b.view3d_point(0.65, 0.65)], ms=2000,
                      pressure=0.7)
        time.sleep(0.5)
        _frames(b)
        end = b.py(SPLIT % "None")
        whole, kept, stroke = [e - s for s, e in zip(start, end)]
        assert kept == 1, "the kept buffers were built %d times in one stroke (whole %d, stroke %d)" % (
            kept, whole, stroke)
        assert stroke >= 20, "the stroke's own buffers were built only %d times" % stroke
        assert whole <= 2, ("the whole object's buffers were built %d times around one stroke "
                            "(once after the lift is expected)" % whole)
    finally:
        g._close(b)


BRUSHES = r'''
import os
_p = os.path.join(bpy.utils.system_resource('DATAFILES', path='assets'), 'brushes', %r)
with bpy.data.libraries.load(_p, assets_only=True) as (_from, _to):
    _names = list(_from.brushes)
result = sorted(_names)
'''
BRUSH = ("bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',\n"
         "    relative_asset_identifier=%r)\n"
         "result = bpy.context.mode\n")


def test_the_tools_that_change_other_strokes_never_have_kept_buffers(b):
    """The erasers and Tint in Draw Mode and the brushes of Grease Pencil's Sculpt Mode write to
    strokes that are already there: every sample of theirs builds the whole object's buffers, as
    Blender does (the kept ones would show the strokes as they were)."""
    g._open(b)
    try:
        b.py(SPLIT % True)
        b.py(UNDER)
        _frames(b)
        path = [b.view3d_point(0.3, 0.45), b.view3d_point(0.7, 0.5), b.view3d_point(0.3, 0.55)]

        def stroke(what):
            start = b.py(SPLIT % "None")
            b.pencil_path(path, ms=900, pressure=0.8)
            time.sleep(0.5)
            end = b.py(SPLIT % "None")
            whole, kept, own = [e - s for s, e in zip(start, end)]
            assert kept == 0 and own == 0, "%s had kept buffers (kept %d, the stroke's own %d)" % (
                what, kept, own)
            assert whole >= 1, "%s: the whole object's buffers were never built" % what

        draw = b.py(BRUSHES % "essentials_brushes-gp_draw.blend")
        chosen = [n for n in draw if "Eraser" in n or n == "Tint"]
        assert len(chosen) >= 2 and "Tint" in chosen, draw
        for name in chosen:
            b.py(UNDER)  # (An eraser before it took what was under the path.)
            b.py(BRUSH % ("brushes/essentials_brushes-gp_draw.blend/Brush/" + name))
            time.sleep(0.3)
            stroke("the brush %r" % name)

        b.py("bpy.ops.object.mode_set(mode='SCULPT_GREASE_PENCIL')\n")
        b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT_GREASE_PENCIL",
                     what="Grease Pencil's Sculpt Mode")
        sculpt = b.py(BRUSHES % "essentials_brushes-gp_sculpt.blend")
        for name in [n for n in sculpt if n in ("Smooth", "Push", "Thickness")]:
            b.py(BRUSH % ("brushes/essentials_brushes-gp_sculpt.blend/Brush/" + name))
            time.sleep(0.3)
            stroke("the sculpt brush %r" % name)
        b.py("bpy.ops.object.mode_set(mode='PAINT_GREASE_PENCIL')\n")
    finally:
        g._close(b)

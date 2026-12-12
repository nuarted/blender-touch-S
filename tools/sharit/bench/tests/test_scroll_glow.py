# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The tool column's scroll cue (interface, 12-09, the user: no scroll bar, "a faint highlight
... kind of orange ... a little blurry" behind where the finger scrolls): no indicator shows
while a finger drags the column; the glow (`tools.scroll.glow`, `SHToolScrollGlow` in
`sharit_touch_layout.mm`) shows during the drag, lights the rims near the finger in the theme's
colour (the lit row's yellow, over a light canvas too: the user, 12-09, the 2D view as modeling) and is gone
after; the tools' touch areas are what they were. Pictures during a drag in Sculpt Mode, on the dark
viewport and inside the 2D template over its white canvas.

The finger drags and then rests on the column before it lifts. The picture is taken while it
rests (Blender's loop serves pictures while a touch script plays), and the app's frame recorder
samples every frame of the drag for the glow and the indicator. Nothing depends on how long the
column coasts after a lift (12-09: a flick's coast was too short on a loaded Mac)."""

import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sculpt_steps as s  # noqa: E402
import test_light_canvas as lc  # noqa: E402

GLOW = "tools.scroll.glow"


def _column(b):
    return b.one(cls="SHToolScrollView")


def _tools(b, column):
    return {v["id"]: (tuple(v.frame), tuple(v.get("hs") or ()))
            for v in b.find(cls="SKButton", inside=column) if v.get("id", "").startswith("builtin")}


def _rgb(b, pic, x, y):
    sc = b.picture_scale(pic, b.screen[2])
    return b.picture_rgb(pic, int((x - b.screen[0]) * sc), int((y - b.screen[1]) * sc))[:3]


def _rim(b, pic, column, y):
    """The warmest colour (red over blue) just past the column's right edge, 2 to 12 pt out,
    along 240 pt of the column around `y` (outside the rims, where the glow spills)."""
    x0 = column.frame[0] + column.frame[2]
    best = None
    for dy in range(-120, 121, 6):
        for dx in range(2, 13, 2):
            c = _rgb(b, pic, x0 + dx, y + dy)
            if best is None or c[0] - c[2] > best[0] - best[2]:
                best = c
    return best


def _drag_and_look(b, name, warm):
    column = _column(b)
    sx, sy, sw, sh = column.frame
    assert column.get("scroll") and column["scroll"][3] > sh + 1, (
        "the column does not scroll here: %r" % (column.get("scroll"),))
    before = _tools(b, column)
    x = sx + sw / 2
    p0, p1 = (x, sy + sh * 0.8), (x, sy + sh * 0.3)
    at = p1[1]  # (where the finger rests: the light is there)
    quiet = b.picture("scroll_glow_%s_still" % name)
    rim_still = _rim(b, quiet, column, at)
    # (The finger drags, then rests on the column 3.4 s before it lifts. The touch script and
    # the view list share the app's request loop, so the views come after the lift; the picture
    # is served from Blender's loop and comes while the finger rests, and the frame recorder
    # samples every frame of the drag: neither depends on how long the column coasts.)
    b.record_start([GLOW, "_UIScrollViewScrollIndicator"], ms=4200)
    done = []
    finger = threading.Thread(target=lambda: done.append(
        b.drag(p0, p1, ms=500, end_hold_ms=3400, settle=0.0)))
    finger.start()
    time.sleep(1.0)
    pic = b.picture("scroll_glow_%s_drag" % name)
    finger.join(timeout=15.0)
    assert done, "the drag did not finish"
    frames = b.record_result()
    rim_drag = _rim(b, pic, _column(b), at)
    lit = [ms for ms, views in frames if any(v.get("id") == GLOW for v in views)]
    bars = [(ms, v["c"]) for ms, views in frames for v in views
            if "ScrollIndicator" in v["c"] and v["f"][2] > 0 and v["f"][3] > 0]
    assert not bars, "an indicator shows during the drag: %r" % (bars[:5],)
    assert lit and min(lit) < 1000, "no glow shows during the drag (frames: %r)" % (
        [(ms, [v.get("id") or v["c"] for v in views]) for ms, views in frames][:12],)
    assert warm(rim_still, rim_drag), "the rims near the finger are not lit in the theme's colour: " \
        "still %r, dragging %r" % (rim_still, rim_drag)
    b.wait_until(lambda: not b.find(ident=GLOW), timeout=4.0, what="the glow gone after the drag")
    after = _tools(b, _column(b))
    moved = {k: (before[k], after.get(k)) for k in before
             if k in after and (before[k][1] != after[k][1] or
                                abs(before[k][0][2] - after[k][0][2]) > 0.5 or
                                abs(before[k][0][3] - after[k][0][3]) > 0.5)}
    assert not moved, "touch areas changed: %r" % moved


def _warmer_yellow(a, c):
    """Lit by the lit row's yellow (255 176 43): redder and greener, not bluer."""
    return (c[0] - a[0]) > 8 and (c[0] - c[2]) - (a[0] - a[2]) > 10


def _warmer_over_white(a, c):
    """Over the light canvas, lit by the yellow: warmer than before (red over blue up), whatever
    the backdrop beside the column (white, or grey where a region lies behind it)."""
    return (c[0] - c[2]) - (a[0] - a[2]) > 8


def test_the_columns_drag_shows_a_glow_and_no_bar_in_sculpt_mode(b):
    b.reset()
    s.ball(b)
    s.sculpt_mode(b)
    time.sleep(1.0)
    _drag_and_look(b, "sculpt", _warmer_yellow)


def test_the_columns_drag_shows_the_glow_over_the_light_canvas(b):
    """In the 2D Animation template (Grease Pencil's white canvas), the glow as in modeling. Its
    own modes' columns overflow the bench's screen by little or nothing (a flick ends before a
    picture comes): Sculpt Mode's long column, on a ball, over the same white canvas."""
    b.reset()
    b.py(lc.TEMPLATE, timeout=60.0)
    time.sleep(2.0)
    # (A plain sphere: the sculpt steps' ball is made from the default file's cube.)
    assert b.py("if bpy.context.object and bpy.context.object.mode != 'OBJECT':\n"
                "    bpy.ops.object.mode_set(mode='OBJECT')\n"
                "bpy.ops.mesh.primitive_uv_sphere_add()\n"
                "bpy.ops.object.mode_set(mode='SCULPT')\n"
                "result = bpy.context.object.mode") == "SCULPT"
    time.sleep(1.5)
    b.wait_until(lambda: any(lc._state(b).values()), timeout=8.0, what="the light canvas on")
    _drag_and_look(b, "light_canvas_sculpt", _warmer_over_white)

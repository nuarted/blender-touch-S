"""The brush cursor of Touch's Sculpt Mode is the SHARiT style's (decision 33, step 4): its red
ring. Blender's own cursor (the Classic style, unchanged; Touch's before that step) is a blue ring.
And what the window's draw puts over the view after it (`wm_draw_window_onscreen`: the cursors,
a gesture's outline) is on the screen whichever path drew the frame: SHARiT's frame draws the
cursors itself, and a gesture hands it back to Blender's path while it shows.

Judged in the app's own picture of its window (`Bench.picture`: what a person sees), never in
Blender's `screen.screenshot`, which draws the window again through Blender's path and so can't
see SHARiT's frame (12-04: the frame lost the ring in Touch while a test reading that screenshot
passed). The rings are counted along 16 rays from where the stroke ended."""

import math
import threading
import time

import sculpt_steps as s

AREA = ("_w = bpy.context.window\n"
        "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n")


def _is_red(rgb):
    r, g, b_ = rgb
    return r > 115 and r - g > 25 and r - b_ > 25


def _is_blue(rgb):
    r, g, b_ = rgb
    return b_ > 115 and b_ - r > 51


def _width_pt(b):
    return b.py(b._OBJC + "result = _sizes()")[2]


def _path(b):
    """What drew the last frame on the screen (the app's own, not one a script asked for)."""
    f = b.py("import _sharit_frame\nresult = _sharit_frame.finish()")
    return f.get("path"), f.get("fallback")


def _rings(b, style):
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    end = s.at(b, 0.0, 0.0)
    s.stroke(b, (-0.3, 0.0), (0.0, 0.0), rest=0.0)
    time.sleep(1.0)
    path = _path(b)
    picture = b.picture("cursor_" + style.lower())
    w, h = picture[0], picture[1]
    scale = b.picture_scale(picture, _width_pt(b))
    cx, cy = end[0] * scale, end[1] * scale
    counts = {"red": [], "blue": []}
    for i in range(16):
        a = 2.0 * math.pi * i / 16.0
        runs = {"red": 0, "blue": 0}
        was = {"red": False, "blue": False}
        for d in range(2, int(300 * scale)):
            x, y = int(cx + d * math.cos(a)), int(cy + d * math.sin(a))
            if not (0 <= x < w and 0 <= y < h):
                break
            rgb = b.picture_rgb(picture, x, y)
            for name, test in (("red", _is_red), ("blue", _is_blue)):
                is_ = test(rgb)
                if is_ and not was[name]:
                    runs[name] += 1
                was[name] = is_
        for name in counts:
            counts[name].append(runs[name])
    # Each colour's most common count over the rays (a ray may cross a lit edge of the surface).
    return {k: max(set(v), key=v.count) for k, v in counts.items()}, counts, path


def _sharits_ring(b, style):
    rings, counts, path = _rings(b, style)
    # (Red is crossed once or twice: the ring, and the gradient's red centre when the cursor is
    # drawn as active on the surface.)
    assert rings["red"] >= 1 and rings["blue"] == 0, "rings crossed along 16 rays: %r (%s)" % (
        counts, path)
    # The picture is SHARiT's frame's: the ring is drawn by it, not by Blender's path.
    assert path == ("sharit", ""), path


def test_touch_sculpt_modes_cursor_is_the_sharit_styles_red_ring(b):
    """Touch, Sculpt Mode: after a stroke the cursor at its end is red (the SHARiT style's ring),
    nothing of Blender's blue cursor, on the screen SHARiT's frame drew."""
    _sharits_ring(b, s.TOUCH)


test_touch_sculpt_modes_cursor_is_the_sharit_styles_red_ring.style = s.TOUCH


def test_sharit_styles_cursor_is_on_its_frame_too(b):
    """The SHARiT style: the same red ring, on the screen SHARiT's frame drew."""
    _sharits_ring(b, s.SHARIT)


test_sharit_styles_cursor_is_on_its_frame_too.style = s.SHARIT


def test_classic_keeps_blenders_blue_cursor(b):
    """The Classic style is Blender's: the same stroke leaves Blender's blue ring, no red one
    (what Touch showed before step 4)."""
    rings, counts, path = _rings(b, "CLASSIC")
    # (Blue is crossed more than once: Blender's cursor has its centre dot and ring.)
    assert rings["red"] == 0 and rings["blue"] >= 1, "rings crossed along 16 rays: %r" % (counts,)


test_classic_keeps_blenders_blue_cursor.style = "CLASSIC"


# ---------------------------------------------------------------------- a gesture's outline

def _box_mask_shows(b, style):
    """The Box Mask tool: the Pencil drags a box beside the ball and stays down. While it is down
    the box's outline is on the screen (Blender's path draws it: SHARiT's frame hands the view
    back for a gesture); lifted, the frame draws again and the box is gone."""
    s.ball(b)
    s.sculpt_mode(b)
    b.py(AREA + "with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                "    bpy.ops.wm.tool_set_by_id(name='builtin.box_mask')\n")
    assert b.py("result = bpy.context.workspace.tools.from_space_view3d_mode('SCULPT').idname") == \
        "builtin.box_mask"
    time.sleep(0.5)
    p0, p1 = b.view3d_point(0.12, 0.25), b.view3d_point(0.32, 0.45)
    before = b.picture("box_mask_before_" + style.lower())
    hold_ms = 3000
    samples = [(0, 1, "b", p0[0], p0[1], 0.6)]
    for i in range(1, 11):
        t = i / 10.0
        samples.append((40 * i, 1, "m", p0[0] + (p1[0] - p0[0]) * t, p0[1] + (p1[1] - p0[1]) * t, 0.6))
    for ms in range(500, 400 + hold_ms, 100):
        samples.append((ms, 1, "m", p1[0], p1[1], 0.6))
    samples.append((400 + hold_ms, 1, "e", p1[0], p1[1], 0.6))
    failed = []
    toucher = threading.Thread(target=lambda: _touch(b, samples, failed))
    toucher.start()
    time.sleep(1.6)  # (The box drawn, the Pencil still down.)
    during_path = _path(b)
    during = b.picture("box_mask_during_" + style.lower())
    toucher.join()
    assert not failed, failed
    time.sleep(1.0)
    after_path = _path(b)
    after = b.picture("box_mask_after_" + style.lower())

    scale = b.picture_scale(during, _width_pt(b))
    x0, x1 = int(min(p0[0], p1[0]) * scale), int(max(p0[0], p1[0]) * scale)
    y_top = int(min(p0[1], p1[1]) * scale)

    def edge_drawn(picture):
        # The columns along the box's top edge where the picture differs from before (within a
        # few rows of the edge: the outline's width and dashes).
        drawn = 0
        columns = range(x0 + 12, x1 - 12, 4)
        for x in columns:
            for y in range(y_top - 4, y_top + 5):
                p, q = b.picture_rgb(picture, x, y), b.picture_rgb(before, x, y)
                if max(abs(p[i] - q[i]) for i in range(3)) > 40:
                    drawn += 1
                    break
        return drawn / float(len(columns))

    return during_path, edge_drawn(during), after_path, edge_drawn(after)


def _touch(b, samples, failed):
    try:
        b.touch(samples)
    except Exception as e:  # (Reported by the test's own thread.)
        failed.append(repr(e))


def _gesture_shows(b, style):
    during_path, during, after_path, after = _box_mask_shows(b, style)
    assert during >= 0.5, "the box's outline is on %d%% of its top edge (%s)" % (
        during * 100, during_path)
    assert during_path == ("blender", "gesture"), during_path
    assert after < 0.1 and after_path == ("sharit", ""), (after, after_path)


def test_touch_a_box_masks_outline_shows_while_the_pencil_is_down(b):
    _gesture_shows(b, s.TOUCH)


def test_sharit_style_a_box_masks_outline_shows_while_the_pencil_is_down(b):
    _gesture_shows(b, s.SHARIT)


test_touch_a_box_masks_outline_shows_while_the_pencil_is_down.style = s.TOUCH
test_sharit_style_a_box_masks_outline_shows_while_the_pencil_is_down.style = s.SHARIT

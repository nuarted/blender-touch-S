"""SHARiT's frame in Touch (sculpt's step 5b, with the master's choice (b) of 12-03): with the
dock and the drawer closed, Touch's 3D view is drawn by SHARiT's frame, and the view's info text
(its name, the selection, the grid unit, the statistics) is not Blender's to draw there: Touch's
native readouts show it, read from Blender's own text calls (`view3d_draw_region_info`, run
alone by the frame: `ED_view3d_region_info_native`). Anything else the frame can't draw (the
dock or the drawer open, a Blender popup) hands the frame back to Blender's path, as before.

Judged by what drew the frame (`_sharit_frame.finish()`) and by what the readouts say. "Blender's
own text" is the readouts' lines while Blender's path draws the same view (the frame refused by
the viewport's render border, which changes no text): there the lines come from Blender's own
drawing of the region, as they did before this step."""

import time

import sculpt_steps as s

AREA = ("_w = bpy.context.window\n"
        "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
        "_sp = _a.spaces.active\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n")


def _lines(b):
    """The readouts' lines (a statistics row: its label and its value), or None when none show."""
    found = b.find(cls="SHViewTextReadout", shown=False)
    if not found:
        return None
    return [v.get("t") for v in b.find(cls="UILabel", inside=found[0], shown=False)]


def _settled(b, path):
    """A frame drawn and the readouts given a moment to follow (they update on the main queue):
    the frame's path and the lines, read twice the same."""
    last = None
    for _ in range(12):
        frame = s.frame(b)
        time.sleep(0.25)
        now = (frame.get("path"), frame.get("fallback"), _lines(b))
        if now == last and (path is None or now[0] == path):
            return now
        last = now
    return last


def _natural(b, path):
    """As `_settled`, but the frame is the app's own next one after only the view is tagged (as a
    stroke or a turn of the view tags it). `_settled`'s redraw_timer tags every region, the dock's
    too, and a dock region tagged for a redraw is laid out by Blender's path for one frame ("a
    floating editor to lay out")."""
    last = None
    for _ in range(12):
        b.py(AREA + "_a.tag_redraw()\n")
        time.sleep(0.3)
        frame = b.py("import _sharit_frame\nresult = _sharit_frame.finish()\n")
        now = (frame.get("path"), frame.get("fallback"), _lines(b))
        if now == last and (path is None or now[0] == path):
            return now
        last = now
    return last


def _blender_path(b, on):
    b.py(AREA + "_sp.use_render_border = %r\n" % on)


def _both_ways(b):
    """(lines with SHARiT's frame drawing, lines with Blender's path drawing) of the view as it is."""
    _blender_path(b, False)
    frame = _settled(b, None)
    _blender_path(b, True)
    blender = _settled(b, None)
    _blender_path(b, False)
    return frame, blender


def _scene(b, level=4):
    s.ball(b, level=level)
    b.py("bpy.ops.ed.undo_push(message='ball')")


# ---------------------------------------------------------------------- the frame in Touch

def test_touchs_sculpt_mode_is_drawn_by_sharits_frame(b):
    """Dock and drawer closed (Touch as it comes): every frame of Sculpt Mode, still and
    orbiting, is SHARiT's, with the sculpt renderer; the readouts show the view's name."""
    _scene(b)
    s.sculpt_mode(b)
    # (Text Info is off in Touch's default startup since 12-07: on here, as a person turns it on.)
    b.py(AREA + "_sp.overlay.show_text = True\n")
    path, fallback, lines = _settled(b, "sharit")
    assert path == "sharit", (path, fallback)
    assert lines and lines[0] == "User Perspective", lines
    times = s.frame_times(b)
    for kind in ("still", "orbit"):
        assert times[kind]["paths"] == {"sharit": times[kind]["frames"]}, times[kind]
        assert times[kind]["engine_frames"] == times[kind]["frames"], times[kind]


def test_the_readouts_say_what_blenders_own_text_says_in_each_mode(b):
    """In each mode the cube can be in, and with the frame number changed, the statistics on and
    a front orthographic view (the grid unit's line): the readouts' lines while SHARiT's frame
    draws are the lines Blender's own drawing writes for the same view."""
    _scene(b)
    faults = []
    paths = {}
    for mode in ("OBJECT", "EDIT", "SCULPT", "VERTEX_PAINT", "WEIGHT_PAINT", "TEXTURE_PAINT"):
        b.py("bpy.ops.object.mode_set(mode=%r)\n" % mode)
        for variant, code, undo in (
                ("as it comes", "", ""),
                ("frame 7", "bpy.context.scene.frame_set(7)\n", "bpy.context.scene.frame_set(1)\n"),
                ("statistics", AREA + "_sp.overlay.show_stats = True\n",
                 AREA + "_sp.overlay.show_stats = False\n"),
                ("front orthographic", AREA + "with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                 "    bpy.ops.view3d.view_axis(type='FRONT')\n"
                 "_a.spaces.active.region_3d.view_perspective = 'ORTHO'\n",
                 AREA + "_a.spaces.active.region_3d.view_perspective = 'PERSP'\n")):
            if code:
                b.py(code)
            frame, blender = _both_ways(b)
            paths["%s, %s" % (mode, variant)] = frame[0]
            if blender[0] == "sharit":
                faults.append("%s, %s: the render border didn't give Blender's path" % (mode, variant))
            if frame[2] != blender[2]:
                faults.append("%s, %s: the frame's readouts say %r, Blender's text %r" % (
                    mode, variant, frame[2], blender[2]))
            if undo:
                b.py(undo)
    assert not faults, faults
    assert paths["SCULPT, as it comes"] == "sharit", paths
    print("paths", paths)


def test_text_info_off_shows_no_text_either_way(b):
    """Overlays > Text Info off (`show_text`): no readout, and SHARiT's frame still draws."""
    _scene(b)
    s.sculpt_mode(b)
    b.py(AREA + "_sp.overlay.show_text = False\n")
    path, fallback, lines = _settled(b, "sharit")
    assert path == "sharit" and lines is None, (path, fallback, lines)
    b.py(AREA + "_sp.overlay.show_text = True\n")
    path, fallback, lines = _settled(b, "sharit")
    assert lines and lines[0] == "User Perspective", lines


def test_the_dock_open_keeps_the_frame_and_the_text_stays(b):
    """Step 5c: the dock open (Properties, then the Outliner with it): its editors float over the
    view and every region they show is native, so SHARiT's frame keeps drawing the view under
    them; the readouts say the same. The view and the dock in the app's picture are the same as
    Blender's path draws them."""
    _scene(b)
    s.sculpt_mode(b)
    before = _settled(b, "sharit")
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")
    path, fallback, lines = _natural(b, "sharit")
    assert path == "sharit", (path, fallback)
    assert lines == before[2], (before[2], lines)
    # A stroke with the dock open: after it the frame is the frame's again.
    s.brush(b, "Draw")
    s.stroke(b, (-0.3, 0.0), (0.0, 0.1))
    path, fallback, lines = _natural(b, "sharit")
    assert path == "sharit", ("after a stroke", path, fallback)
    outliner =b.find(text="Outliner", cls="SKToggleButton")
    if outliner:
        b.tap(outliner[0])
        b.wait_until(lambda: b.py(
            "result = any(a.type == 'OUTLINER' and a.width > 1 for a in bpy.context.window.screen.areas)"),
            what="the Outliner in the dock")
        path, fallback, lines = _natural(b, "sharit")
        assert path == "sharit", ("with the Outliner", path, fallback)
    # (The glass settles over what is under it for a moment after a change: pictures taken
    # before then differ by time, not by path.)
    time.sleep(2.0)
    frame_picture = b.picture("touch_frame_dock_frame")
    _blender_path(b, True)
    blender = _settled(b, None)
    assert blender[0] != "sharit", blender
    time.sleep(2.0)
    blender_picture = b.picture("touch_frame_dock_blender")
    _blender_path(b, False)
    differ = _differing(frame_picture, blender_picture, b)
    # (The render border's own dashed box differs: 0.1% measured.)
    assert differ < 0.01, "%.1f%% of the picture differs from Blender's path" % (differ * 100)
    if outliner:
        b.tap(outliner[0])
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_gone(text="Transform", cls="SKSectionHeader")
    path, fallback, lines = _settled(b, "sharit")
    assert path == "sharit" and lines == before[2], (path, fallback, lines)


def _differing(p, q, b):
    """The share of sample points (every 8th pixel) where two pictures differ clearly."""
    w, h = min(p[0], q[0]), min(p[1], q[1])
    differ = total = 0
    for y in range(0, h, 8):
        for x in range(0, w, 8):
            a, c = b.picture_rgb(p, x, y), b.picture_rgb(q, x, y)
            total += 1
            if max(abs(a[i] - c[i]) for i in range(3)) > 24:
                differ += 1
    return differ / float(total)


def test_the_drawer_open_hands_the_view_back(b):
    """The drawer open: its editor takes the window's bottom from the view, which SHARiT's frame
    can't draw at its own size yet: Blender's path draws; closed again, the frame."""
    _scene(b)
    s.sculpt_mode(b)
    _settled(b, "sharit")
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(ident="drawer.bar")
    path, fallback, lines = _settled(b, None)
    assert path != "sharit" and fallback == "the view isn't the whole window", (path, fallback)
    b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_gone(ident="drawer.bar")
    path, fallback, lines = _settled(b, "sharit")
    assert path == "sharit", (path, fallback)


def test_classic_desktop_keeps_blenders_path(b):
    """Classic Desktop is unchanged: Blender's path, as before."""
    _scene(b)
    s.sculpt_mode(b)
    frame = s.frame(b)
    assert frame.get("path") != "sharit" and frame.get("fallback") == "Classic interface", frame


for _name, _fn in list(globals().items()):
    if _name.startswith("test_"):
        _fn.style = s.TOUCH
test_classic_desktop_keeps_blenders_path.style = "CLASSIC"

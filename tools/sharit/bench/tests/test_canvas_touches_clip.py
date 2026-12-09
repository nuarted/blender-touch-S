"""The Movie Clip editor's canvases under a finger and the Pencil (F4 step 3, piece d): the Clip
view in its Tracking and Mask modes, the Graph view, the Dopesheet view.

Blender's rule, from its default keymap (`blender_default.py`) and its operators:

- Clip view, Tracking mode (keymap "Clip Editor", `km_clip_editor` 3617): a left press is
  `clip.select` (3661), which picks the track under it (`tracking_select.cc` `select_exec`:
  `ed_tracking_pick_closest`); the drag after it is `clip.slide_marker` (3677),
  `clip.slide_plane_marker` (3687) or `transform.translate` (3699), which move what was picked.
  Beside every track the press deselects and the drag moves nothing.
- Clip view, Mask mode (keymap "Mask Editing", `km_mask_editing` 1115): a left press on a point
  is `mask.slide_point` (1160), which slides it.
- Graph view (keymap "Clip Graph Editor", `km_clip_graph_editor` 3738): a left press is
  `clip.graph_select` (3747). It ends without passing the press on (`clip_graph_ops.cc`
  `mouse_select`), so the window manager makes no drag event of it (`wm_event_system.cc`
  `wm_handlers_do`) and the keymap's `transform.translate` on the drag (3770) is not reached: no
  left drag takes hold of anything there.
- Dopesheet view (keymap "Clip Dopesheet Editor", 3787): a left press selects a channel; no drag.

So on the canvas: a finger on a track or a mask point moves it (row `canvas_finger_drag_item`); a
finger anywhere else, and everywhere in the Graph and Dopesheet views, moves the view (row
`canvas_finger_drag_empty`); the Pencil's drag is Blender's left drag everywhere.
"""

import time

import test_input_table as rows

# A square frame saved to Blender's temporary folder and loaded as the clip (one image is a clip
# of one frame), with one track of ten markers. The track's first marker is disabled: Blender
# gives a track's first enabled marker a speed of 0 / 0 when no marker lies before it
# (`clip_utils.cc`, `clip_graph_tracking_values_iterate_track_speed_values`), which empties its
# Graph view's View All and knot pick. The speeds change along y only, so View All frames them.
CLIP = ("import os\n"
        "p = os.path.join(bpy.app.tempdir, 'sharit_bench_clip.png')\n"
        "img = bpy.data.images.new('bench_clip_frame', 512, 512)\n"
        "img.filepath_raw = p\n"
        "img.file_format = 'PNG'\n"
        "img.save()\n"
        "clip = bpy.data.movieclips.load(p)\n"
        "t = clip.tracking.tracks.new(name='T', frame=1)\n"
        "for f in range(1, 11):\n"
        "    t.markers.insert_frame(f, co=(0.5 + 0.002 * f, 0.3 + 0.01 * f * (f % 3)))\n"
        "t.markers[0].mute = True\n"
        "t.select = False\n"
        "clip.tracking.tracks.active = t\n"
        "bpy.context.scene.frame_end = 12\n"
        "bpy.context.scene.frame_set(5)\n"
        "bpy.ops.ed.undo_push(message='clip')")
AREA = ("a = max([a for a in bpy.context.screen.areas if a.ui_type in %s],"
        " key=lambda a: a.width * a.height)\n")
CLIP_AREA = AREA % "('CLIP_EDITOR',)"
MAIN = CLIP_AREA + "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
TIME = CLIP_AREA + "r = [r for r in a.regions if r.type == 'PREVIEW'][0]\n"
TRACK = "t = bpy.data.movieclips[0].tracking.tracks[0]\n"
MARKERS = TRACK + "result = [[m.frame, round(m.co[0], 4), round(m.co[1], 4)] for m in t.markers]"
MARKER = TRACK + ("m = t.markers.find_frame(bpy.context.scene.frame_current)\n"
                  "result = [round(m.co[0], 4), round(m.co[1], 4)]")
SELECTED = TRACK + "result = bool(t.select)"
DESELECT = TRACK + "t.select = False\nbpy.ops.ed.undo_push(message='no track selected')"
# The Clip view: where the frame's corners lie in the region (`ED_clip_point_stable_pos` reads the
# same two places of the region's view).
FRAME = MAIN + ("result = [list(r.view2d.view_to_region(0.0, 0.0, clip=False)),"
                " list(r.view2d.view_to_region(1.0, 1.0, clip=False)), r.x, r.y]")
TIME_VIEW = TIME + ("result = [round(v, 3) for v in"
                    " r.view2d.region_to_view(0.0, 0.0) + r.view2d.region_to_view(r.width, r.height)]")

MASK = ("mask = bpy.data.masks.get('bench_clip_mask') or bpy.data.masks.new('bench_clip_mask')\n"
        "if not mask.layers:\n"
        "    layer = mask.layers.new()\n"
        "    spline = layer.splines.new()\n"
        "    spline.points.add(2)\n"
        "    for point, co in zip(spline.points, ((0.3, 0.3), (0.7, 0.3), (0.5, 0.7))):\n"
        "        point.co = co\n"
        "        point.handle_left = (co[0] - 0.05, co[1])\n"
        "        point.handle_right = (co[0] + 0.05, co[1])\n")
MASK_POINTS = MASK + ("result = [[round(p.co.x, 4), round(p.co.y, 4)]"
                      " for p in mask.layers[0].splines[0].points]")


def _clip_editor(b, view="CLIP", mode="TRACKING"):
    """The clip in the Animation workspace's largest time editor turned into a Movie Clip editor,
    all of it in view."""
    b.py(CLIP)
    rows._workspace(b, "Animation")
    b.py((AREA % "('DOPESHEET', 'TIMELINE')") +
         "a.ui_type = 'CLIP_EDITOR'\n"
         "s = a.spaces.active\n"
         "s.clip = bpy.data.movieclips[0]\n"
         "s.mode = %r\n"
         "s.view = %r" % (mode, view))
    time.sleep(1.0)
    b.views()
    if view == "CLIP":
        b.py(MAIN + "with bpy.context.temp_override(area=a, region=r):\n    bpy.ops.clip.view_all()")
        time.sleep(0.6)


def _frame_point(b, u, v):
    """The screen point of a place of the frame (0..1 across and up)."""
    low, high, x, y = b.py(FRAME)
    return b.region_point(x + low[0] + (high[0] - low[0]) * u, y + low[1] + (high[1] - low[1]) * v)


def _time_point(b, frame, value):
    p = b.py(TIME + "p = r.view2d.view_to_region(%f, %f, clip=False)\n"
             "result = [r.x + p[0], r.y + p[1]]" % (frame, value))
    return b.region_point(p[0], p[1])


def _same(a, c, by=1.0):
    return max(abs(x - y) for x, y in zip(sum(a[:2], []), sum(c[:2], []))) <= by


def test_fingers_and_pencil_in_the_clip_canvas(b):
    """Tracking mode: a finger on a track's marker moves it and the view stays; a finger beside
    the tracks moves the view and neither moves nor selects a track; the Pencil on the marker
    moves it and beside the tracks it is Blender's press, which moves nothing."""
    _clip_editor(b)
    rows._region_center(b, "CLIP_EDITOR", native=True)
    at, frame = b.py(MARKER), b.py(FRAME)
    p = _frame_point(b, at[0], at[1])
    b.drag(p, (p[0] + 60.0, p[1]))
    time.sleep(0.6)
    moved = b.py(MARKER)
    assert moved[0] > at[0] + 0.02, "the finger's drag on a marker moved nothing: %s" % moved
    assert _same(b.py(FRAME), frame), "the finger's drag on a marker moved the view"

    b.py(DESELECT)
    p = _frame_point(b, 0.15, 0.85)
    b.drag(p, (p[0] + 60.0, p[1] - 30.0))
    time.sleep(0.6)
    panned = b.py(FRAME)
    assert not _same(panned, frame, 20.0), "the finger's drag beside the tracks did not move the view"
    assert b.py(MARKER) == moved, "the finger's drag beside the tracks moved a marker"
    assert not b.py(SELECTED), "the finger's drag beside the tracks selected a track"

    p = _frame_point(b, 0.15, 0.85)
    b.pencil_path([p, (p[0] + 30.0, p[1] - 15.0), (p[0] + 60.0, p[1] - 30.0)])
    time.sleep(0.6)
    assert _same(b.py(FRAME), panned), "the Pencil's drag beside the tracks moved the view"
    assert b.py(MARKER) == moved, "the Pencil's drag beside the tracks moved a marker"

    p = _frame_point(b, moved[0], moved[1])
    b.pencil_path([p, (p[0], p[1] - 20.0), (p[0], p[1] - 40.0)])
    b.wait_until(lambda: b.py(MARKER)[1] > moved[1] + 0.02,
                 what="the Pencil's drag on a marker moving it")
    assert _same(b.py(FRAME), panned), "the Pencil's drag on a marker moved the view"


def test_fingers_in_the_clip_mask_canvas(b):
    """Mask mode: a finger on a mask point slides it (`mask.slide_point`) and the view stays; a
    finger on empty content moves the view."""
    _clip_editor(b)
    b.py(MASK + CLIP_AREA + "a.spaces.active.mode = 'MASK'\na.spaces.active.mask = mask")
    time.sleep(0.8)
    points, frame = b.py(MASK_POINTS), b.py(FRAME)
    p = _frame_point(b, 0.5, 0.7)
    b.drag(p, (p[0] + 60.0, p[1] + 20.0))
    time.sleep(0.6)
    slid = b.py(MASK_POINTS)
    assert slid[2] != points[2], "the finger's drag on a mask point did not slide it"
    assert _same(b.py(FRAME), frame), "the finger's drag on a mask point moved the view"
    p = _frame_point(b, 0.08, 0.92)
    b.drag(p, (p[0] + 60.0, p[1] - 20.0))
    time.sleep(0.6)
    assert b.py(MASK_POINTS) == slid, "the finger's drag on empty content moved a mask point"
    assert not _same(b.py(FRAME), frame, 20.0), (
        "the finger's drag on empty content did not move the view")


def _moved(a, c, by):
    return max(abs(x - y) for x, y in zip(a, c)) > by


def test_fingers_and_pencil_in_the_clip_graph_canvas(b):
    """Graph view: no left drag of Blender's takes hold of a knot (the module's text), so a
    finger's drag from a knot moves the view like one from anywhere else, and the Pencil's drag
    from a knot is Blender's press alone: the knot and the view stay."""
    _clip_editor(b, view="GRAPH")
    b.py(TRACK + "t.select = True")
    b.py(TIME + "with bpy.context.temp_override(area=a, region=r):\n    bpy.ops.clip.graph_view_all()")
    time.sleep(0.8)
    markers = b.py(MARKERS)
    # The knot of the y speed at frame 5: the marker's step from frame 4, in pixels a frame.
    speed = (markers[4][2] - markers[3][2]) * 512.0
    view = b.py(TIME_VIEW)
    assert view[1] < speed < view[3] and view[0] < 5.0 < view[2], (view, speed)

    knot = _time_point(b, 5.0, speed)
    b.pencil_path([knot, (knot[0] + 10.0, knot[1] + 15.0), (knot[0] + 20.0, knot[1] + 30.0)])
    time.sleep(0.6)
    assert b.py(MARKERS) == markers, "the Pencil's drag from a knot moved it"
    assert not _moved(b.py(TIME_VIEW), view, 0.05), "the Pencil's drag from a knot moved the view"

    b.drag(knot, (knot[0] - 70.0, knot[1] + 30.0))
    time.sleep(0.6)
    assert _moved(b.py(TIME_VIEW), view, 0.2), "the finger's drag from a knot did not move the view"
    assert b.py(MARKERS) == markers, "the finger's drag from a knot moved it"


def test_finger_in_the_clip_dopesheet_canvas(b):
    """Dopesheet view: a finger's drag moves the view along time."""
    _clip_editor(b, view="DOPESHEET")
    view = b.py(TIME_VIEW)
    r = b.py(TIME + "result = [r.x, r.y, r.width, r.height]")
    p = b.region_point(r[0] + r[2] * 0.5, r[1] + r[3] * 0.6)
    b.drag(p, (p[0] - 70.0, p[1]))
    time.sleep(0.6)
    assert _moved(b.py(TIME_VIEW)[::2], view[::2], 1.0), "the finger's drag did not move the view"

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""2D views: the rotation is the navigation gizmo's alone (decision 45; the user, 12-09: "In
modes like storyboarding or 2D animation ... lock the rotation of the camera so that touch or pen
cannot rotate the camera around by default ... so you only zoom in and pan ... if you turn on the
navigation gizmo ... rotate the view that way, only that way"; and, in place of a Home button:
"the navigation gizmo already has what I'm asking for ... it's the camera icon ... We'll just use
the camera button").

What Blender has, from its sources (nothing from memory):
- The two templates (`bl_app_templates_system/2D_Animation`, `Storyboarding`) open THROUGH THE
  CAMERA (`region_3d.view_perspective` 'CAMERA'), a camera facing the front plane the stroke
  object lies on. In camera view Blender's own pan moves the camera's frame in the view
  (`view_camera_offset`, #ED_view3d_camera_view_pan) and its zoom the frame's size
  (`view_camera_zoom`, #ED_view3d_camera_view_zoom_scale): the view stays the camera's.
- The navigation gizmo (`view3d_gizmo_navigate.cc`): the ball (a drag orbits, `view3d.rotate`; a
  tap on an axis goes to that view, `view3d.view_axis`) and under it a column of four buttons:
  zoom, pan, camera (`view3d.view_camera`: into the camera's view, or out of it to the view
  before; it does not undo a pan or a zoom of the frame, that is `view3d.view_center_camera`),
  and the fourth: perspective / orthographic, or through the camera the camera's lock.

The lock is `region_3d.lock_rotation_gizmo_only`. With it the camera button is the way back: it
always ends through the camera with the frame centred and fitted. The gizmo's parts are found as
a person finds them, by sight (the picture with the gizmo shown against the picture without it),
and pressed with the Pencil (a finger's way to the gizmo is the input table's, editors')."""

import os
import time

import test_puck_stick as puck

AREA = ("import bpy\n"
        "_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
        "         key=lambda a: a.width * a.height)\n"
        "_sp = _a.spaces.active\n"
        "_v = _sp.region_3d\n")
VIEW = AREA + ("result = {'rotation': list(_v.view_rotation), 'location': list(_v.view_location),\n"
               "          'distance': _v.view_distance, 'perspective': _v.view_perspective,\n"
               "          'zoom': _v.view_camera_zoom, 'offset': list(_v.view_camera_offset),\n"
               "          'lock': _v.lock_rotation_gizmo_only,\n"
               "          'workspace': bpy.context.window.workspace.name}\n")
TEMPLATE = "import bpy\nbpy.ops.wm.read_homefile(app_template=%r)\nresult = 1\n"
# Every 3D view of every workspace: (workspace, screen, perspective, lock).
ALL_VIEWS = ("import bpy\nresult = []\n"
             "for _ws in bpy.data.workspaces:\n"
             "    for _sc in _ws.screens:\n"
             "        for _ar in _sc.areas:\n"
             "            if _ar.type == 'VIEW_3D':\n"
             "                _r = _ar.spaces.active.region_3d\n"
             "                result.append([_ws.name, _sc.name, _r.view_perspective,\n"
             "                               _r.lock_rotation_gizmo_only])\n")
GIZMO = AREA + ("_sp.show_gizmo = True\n_sp.show_gizmo_navigate = %r\n"
                "_p = bpy.context.preferences.view\n"
                "_was = [_p.show_navigate_ui, _p.mini_axis_type]\n"
                "_p.show_navigate_ui = True\n_p.mini_axis_type = 'GIZMO'\n"
                "_a.tag_redraw()\nresult = _was\n")
# Where the scene's origin shows, in the view's own pixels (the stroke object is there).
ORIGIN = AREA + ("from bpy_extras.view3d_utils import location_3d_to_region_2d as _to2d\n"
                 "from mathutils import Vector\n"
                 "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
                 "_p = _to2d(_r, _v, Vector((0.0, 0.0, 0.0)))\n"
                 "result = [_p.x, _p.y] if _p else None\n")
STROKES = ("import bpy\n_o = bpy.context.object\nresult = 0\n"
           "for _l in _o.data.layers:\n"
           "    _f = _l.current_frame()\n"
           "    result += len(_f.drawing.strokes) if _f else 0\n")

# The two 2D templates: the template, and its workspaces whose 3D view is a drawing view.
TEMPLATES = (("2D_Animation", ("2D Animation", "2D Full Canvas")),
             ("Storyboarding", ("Storyboarding",)))


def _new(b, template):
    b.py(TEMPLATE % template, window=False, timeout=60.0)
    time.sleep(1.5)
    b.views(refresh=True)


def _general(b):
    """Blender's general template again (the template chosen is kept for the next new file)."""
    b.py(TEMPLATE % "", window=False, timeout=60.0)
    time.sleep(1.0)


def _view(b):
    return b.py(VIEW)


def _turned(a, c):
    """How far the view's rotation moved between two views (0: the same; quaternions)."""
    dot = abs(sum(x * y for x, y in zip(a["rotation"], c["rotation"])))
    return 1.0 - min(1.0, dot)


def _same(a, c, what):
    """The same view: kind, rotation, centre, distance, and through the camera its frame."""
    assert a["perspective"] == c["perspective"], "%s: %s, was %s" % (
        what, c["perspective"], a["perspective"])
    if a["perspective"] == "CAMERA":
        assert abs(a["zoom"] - c["zoom"]) < 0.01, "%s: camera zoom %.3f, was %.3f" % (
            what, c["zoom"], a["zoom"])
        assert max(abs(x - y) for x, y in zip(a["offset"], c["offset"])) < 0.0005, \
            "%s: the camera's place in the view %r, was %r" % (what, c["offset"], a["offset"])
        return
    assert _turned(a, c) < 1e-5, "%s: rotation %r, was %r" % (what, c["rotation"], a["rotation"])
    assert max(abs(x - y) for x, y in zip(a["location"], c["location"])) < 0.002, \
        "%s: centre %r, was %r" % (what, c["location"], a["location"])
    assert abs(a["distance"] - c["distance"]) < 0.002 * max(1.0, a["distance"]), \
        "%s: distance %.4f, was %.4f" % (what, c["distance"], a["distance"])


def _middle(b, dx=0.0, dy=0.0):
    """A point of the view away from the native controls round its edges."""
    p = b.view3d_point(0.5, 0.55)
    return (p[0] + dx, p[1] + dy)


def _two_fingers(b, start, by, ms=400):
    """Two fingers 80 points apart, down together and moved together by `by`."""
    samples = []
    for n, off in ((1, -40.0), (2, 40.0)):
        samples.append((0, n, "b", start[0] + off, start[1]))
        for i in range(1, 21):
            t = i / 20.0
            samples.append((int(ms * t), n, "m", start[0] + off + by[0] * t, start[1] + by[1] * t))
        samples.append((ms + 120, n, "e", start[0] + off + by[0], start[1] + by[1]))
    samples.sort(key=lambda s: s[0])
    b.touch(samples)
    time.sleep(0.4)


def _lum(rgb):
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]


def _gizmo(b):
    """The navigation gizmo's parts by sight, top to bottom, each (x, y, width, height) in screen
    points: what the picture with the gizmo shown has that the picture without it has not, in
    the right-hand strip of the view, split where a row of the strip has nothing. The first is
    the ball; the others are the column of buttons under it. The gizmo is left shown."""
    b.py(GIZMO % False)
    time.sleep(0.6)
    off = b.picture("view_lock_gizmo_off")
    b.py(GIZMO % True)
    time.sleep(0.6)
    on = b.picture("view_lock_gizmo_on")
    s = b.picture_scale(on, b.screen[2])
    x, y, w, h = b.view3d()["region"]
    left, top = b.region_point(x, y + h)
    right, bottom = b.region_point(x + w, y)
    # The gizmo is at the view's top right: the strip its ball and column fit in.
    x0 = int((max(left, right - 220.0) - b.screen[0]) * s)
    x1 = int((right - b.screen[0]) * s)
    y0, y1 = int((top - b.screen[1]) * s), int((bottom - b.screen[1]) * s)
    rows = []
    for py in range(y0, y1, 2):
        cols = [px for px in range(x0, x1, 2)
                if abs(_lum(b.picture_rgb(on, px, py)) - _lum(b.picture_rgb(off, px, py))) > 24]
        rows.append((py, cols))
    parts, cur = [], None
    gap = 0
    for py, cols in rows:
        if cols:
            if cur is None:
                cur = [py, py, min(cols), max(cols)]
            cur[1] = py
            cur[2], cur[3] = min(cur[2], min(cols)), max(cur[3], max(cols))
            gap = 0
        elif cur is not None:
            gap += 2
            if gap >= max(2, int(1.0 * s)):
                parts.append(cur)
                cur = None
    if cur is not None:
        parts.append(cur)
    out = []
    for py0, py1, px0, px1 in parts:
        if (py1 - py0) < 8 * s or (px1 - px0) < 8 * s:
            continue  # (A speck: not a part of the gizmo.)
        out.append((px0 / s + b.screen[0], py0 / s + b.screen[1], (px1 - px0) / s,
                    (py1 - py0) / s))
    assert len(out) >= 2, "the navigation gizmo was not found by sight: %r" % (out,)
    # The column: the bottom part and those straight above it (its buttons apart, or one piece
    # when the column has its own backing, as in the 2D templates). The ball: all the rest, as
    # one box (on a light canvas its axis ends show as separate pieces).
    col_x = out[-1][0] + out[-1][2] / 2.0
    column = [p for p in out if abs(p[0] + p[2] / 2.0 - col_x) < 12.0 and p[3] < 4.0 * 60.0
              and p[1] > out[0][1] + 20.0]
    ball = [p for p in out if p not in column]
    assert ball and column, "the navigation gizmo was not found by sight: %r" % (out,)
    x0 = min(p[0] for p in ball); y0 = min(p[1] for p in ball)
    x1 = max(p[0] + p[2] for p in ball); y1 = max(p[1] + p[3] for p in ball)
    return [(x0, y0, x1 - x0, y1 - y0)] + column


def _centre(part):
    return (part[0] + part[2] / 2.0, part[1] + part[3] / 2.0)


def _buttons(parts):
    """The middles of the column's four buttons (zoom, pan, camera, and the fourth), top to
    bottom: the column under the ball, in four equal steps (so it does not matter whether the
    picture shows the buttons apart or touching)."""
    top = parts[1][1]
    bottom = parts[-1][1] + parts[-1][3]
    x = sum(_centre(p)[0] for p in parts[1:]) / float(len(parts) - 1)
    step = (bottom - top) / 4.0
    assert 20.0 <= step <= 80.0, "the gizmo's column is not four buttons: %r" % (parts,)
    return [(x, top + step * (i + 0.5)) for i in range(4)]


def _camera_button(b, parts):
    """The Pencil's tap on the gizmo's camera button, and the view's short move after."""
    b.pencil_tap(_buttons(parts)[2])
    time.sleep(1.0)


def _ball_drag(b, parts):
    """The Pencil's drag on the gizmo's ball, from near its middle towards its lower right."""
    c = _centre(parts[0])
    r = min(parts[0][2], parts[0][3]) / 2.0
    b.pencil_path([(c[0] - r * 0.3, c[1]), (c[0] + r * 0.3, c[1] + r * 0.25),
                   (c[0] + r * 0.9, c[1] + r * 0.5)], ms=500)
    time.sleep(0.5)


# The camera's frame in the view, in the view's own pixels from its bottom left: [x0, y0, x1, y1],
# then the view's width and height.
FRAME = AREA + ("from bpy_extras.view3d_utils import location_3d_to_region_2d as _to2d\n"
                "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
                "_c = _sp.camera or bpy.context.scene.camera\n"
                "_pts = [_to2d(_r, _v, _c.matrix_world @ p)\n"
                "        for p in _c.data.view_frame(scene=bpy.context.scene)]\n"
                "result = [min(p.x for p in _pts), min(p.y for p in _pts),\n"
                "          max(p.x for p in _pts), max(p.y for p in _pts), _r.width, _r.height]\n")


def _frame(b):
    """The camera's frame in screen points within the view: (left, bottom, width, height), and
    the view's (width, height)."""
    x0, y0, x1, y1, w, h = b.py(FRAME)
    s = float(b.scale)
    return (x0 / s, y0 / s, (x1 - x0) / s, (y1 - y0) / s), (w / s, h / s)


def _fitted(b, what):
    """The frame is centred in the view and fitted to it: its middle is the view's, and it
    reaches the view's edge (but for the little room Blender leaves) one way and is inside it
    the other."""
    (x, y, w, h), (vw, vh) = _frame(b)
    assert abs(x + w / 2.0 - vw / 2.0) < 2.0 and abs(y + h / 2.0 - vh / 2.0) < 2.0, \
        "%s: the frame's middle (%.0f, %.0f) is not the view's (%.0f, %.0f)" % (
            what, x + w / 2.0, y + h / 2.0, vw / 2.0, vh / 2.0)
    assert w <= vw + 0.5 and h <= vh + 0.5 and (vw - w < 8.0 or vh - h < 8.0), \
        "%s: the frame %.0f x %.0f does not fit the view %.0f x %.0f" % (what, w, h, vw, vh)


# ---------------------------------------------------------------------------- where the lock is

def test_a_new_2d_file_opens_through_the_camera_with_its_rotation_the_gizmos_alone(b):
    """A new file from 2D Animation: the drawing views of "2D Animation" and "2D Full Canvas" are
    through the camera and locked; from Storyboarding: "Storyboarding"'s. No other view of those
    files, and no view of a general file, is locked."""
    try:
        for template, workspaces in TEMPLATES:
            b.reset()
            _new(b, template)
            views = b.py(ALL_VIEWS)
            locked = sorted({v[0] for v in views if v[3]})
            assert locked == sorted(workspaces), "%s: locked %r, expected %r (%r)" % (
                template, locked, workspaces, views)
            for ws, screen, persp, lock in views:
                if lock:
                    assert persp == "CAMERA", "%s: %s opens in %s" % (template, ws, persp)
        b.reset()
        _general(b)
        views = b.py(ALL_VIEWS)
        assert views and not any(v[3] for v in views), "a general file has locked views: %r" % (views,)
    finally:
        _general(b)


# ---------------------------------------------------------------------------- fingers and Pencil

def test_in_a_2d_file_a_fingers_drag_pans_and_never_turns_the_view(b):
    """Working with Apple Pencil a finger's drag over the view is the view's (it orbits a general
    file's view). In a 2D file it pans: the view is still the camera's, its rotation as it was,
    and what was under the finger went with it (the scene's origin moved on the screen by the
    drag, the same way)."""
    try:
        for template, _ in TEMPLATES:
            b.reset()
            _new(b, template)
            b.work_with("PENCIL")
            before, origin = _view(b), b.py(ORIGIN)
            assert before["lock"] and before["perspective"] == "CAMERA", before
            start = _middle(b)
            b.drag(start, (start[0] + 120.0, start[1] + 60.0), ms=400)
            after, moved = _view(b), b.py(ORIGIN)
            assert after["perspective"] == "CAMERA", "%s: the drag left the camera view" % template
            assert _turned(before, after) < 1e-6, "%s: the drag turned the view" % template
            dx, dy = (moved[0] - origin[0]) / b.scale, (moved[1] - origin[1]) / b.scale
            # (Window pixels go up, screen points down.) The frame moves as Blender's own pan
            # through the camera moves it (`ED_view3d_camera_view_pan`, a mouse's pan there too):
            # with the finger, most of the way (12-09 on the bench: (99, 44) for (120, 60)).
            assert 0.6 * 120.0 < dx <= 120.0 + 12.0 and 0.6 * 60.0 < -dy <= 60.0 + 12.0, \
                "%s: the drawing went (%.0f, %.0f) points for a drag of (120, 60)" % (
                    template, dx, -dy)
            assert abs(after["zoom"] - before["zoom"]) < 0.01, "%s: the pan zoomed" % template
    finally:
        _general(b)


def test_in_a_2d_file_two_fingers_pan_and_pinch_and_stay_in_the_camera(b):
    """Two fingers' drag pans and their pinch zooms, both in the camera view (they left it for
    the user view behind the camera before): the frame's place follows the drag, the frame grows
    as the fingers spread, the rotation is as it was."""
    try:
        for template, _ in TEMPLATES:
            b.reset()
            _new(b, template)
            before, origin = _view(b), b.py(ORIGIN)
            _two_fingers(b, _middle(b), (-100.0, 50.0))
            panned, moved = _view(b), b.py(ORIGIN)
            assert panned["perspective"] == "CAMERA", "%s: the pan left the camera view" % template
            dx, dy = (moved[0] - origin[0]) / b.scale, (moved[1] - origin[1]) / b.scale
            assert abs(dx + 100.0) < 12.0 and abs(-dy - 50.0) < 12.0, \
                "%s: the drawing went (%.0f, %.0f) points for a pan of (-100, 50)" % (
                    template, dx, -dy)
            b.pinch(_middle(b), 120.0, 260.0)
            zoomed = _view(b)
            assert zoomed["perspective"] == "CAMERA", "%s: the pinch left the camera view" % template
            assert zoomed["zoom"] > panned["zoom"] + 1.0, "%s: spreading did not zoom in (%r, %r)" % (
                template, panned["zoom"], zoomed["zoom"])
            assert _turned(before, zoomed) < 1e-6, "%s: the view turned" % template
    finally:
        _general(b)


def test_in_a_2d_file_the_pencil_draws_as_ever(b):
    """The Pencil's stroke over the view is a stroke of the drawing, and the view stays put."""
    try:
        b.reset()
        _new(b, "2D_Animation")
        before, strokes = _view(b), b.py(STROKES)
        p = _middle(b)
        b.pencil_path([(p[0] - 80.0, p[1]), (p[0], p[1] - 30.0), (p[0] + 80.0, p[1])], ms=500)
        time.sleep(0.4)
        assert b.py(STROKES) == strokes + 1, "the Pencil's stroke was not drawn"
        _same(before, _view(b), "after the Pencil's stroke")
    finally:
        _general(b)


# ---------------------------------------------------------------------------- the sticks

def test_in_a_2d_file_a_controllers_stick_pans_and_never_turns_the_view(b):
    """The controller's left stick orbits a general file's view; in a 2D file it pans: still the
    camera's view, the rotation as it was, the view moved the way the stick was pushed (pushed
    right, what is drawn goes left)."""
    try:
        b.reset()
        _new(b, "2D_Animation")
        b.py("import bpy\nbpy.context.preferences.inputs.gamepad_navigation.use_gamepad = True\n",
             window=False)
        before, origin = _view(b), b.py(ORIGIN)
        b.gamepad(stick=(1.0, 0.0), hold=0.5)
        after, moved = _view(b), b.py(ORIGIN)
        assert after["perspective"] == "CAMERA", "the stick left the camera view"
        assert _turned(before, after) < 1e-6, "the stick turned the view"
        assert moved[0] < origin[0] - 20.0 * b.scale and abs(moved[1] - origin[1]) < 6.0 * b.scale, \
            "the stick pushed right: the drawing went from %r to %r" % (origin, moved)
    finally:
        b.gamepad_off()
        _general(b)


def test_in_a_2d_file_the_pucks_stick_pans_and_never_turns_the_view(b):
    """The puck's on-screen stick is the controller's stick (one state): pushed right in a 2D
    file it pans as the controller's does, and the view stays the camera's, unturned."""
    try:
        b.reset()
        _new(b, "2D_Animation")
        b.py("import bpy\nbpy.context.preferences.inputs.gamepad_navigation.use_gamepad = True\n",
             window=False)
        before, origin = _view(b), b.py(ORIGIN)
        c = puck._shown(b)
        mid = puck._mid(c["stick"])
        puck._hold(b, [(mid, (mid[0] + c["stick"][2] * 0.4, mid[1]))], 500)
        time.sleep(0.4)
        after, moved = _view(b), b.py(ORIGIN)
        assert after["perspective"] == "CAMERA", "the puck's stick left the camera view"
        assert _turned(before, after) < 1e-6, "the puck's stick turned the view"
        assert moved[0] < origin[0] - 20.0 * b.scale, \
            "the puck's stick pushed right: the drawing went from %r to %r" % (origin, moved)
    finally:
        puck._done(b)
        _general(b)


def test_in_a_general_file_the_stick_and_a_finger_turn_the_view_as_ever(b):
    """Nothing changed where the lock is off: the controller's stick and (working with Apple
    Pencil) a finger's drag orbit a general file's view."""
    try:
        b.reset()
        b.py("import bpy\nbpy.context.preferences.inputs.gamepad_navigation.use_gamepad = True\n",
             window=False)
        before = _view(b)
        assert not before["lock"], before
        b.gamepad(stick=(1.0, 0.0), hold=0.4)
        after = _view(b)
        assert _turned(before, after) > 1e-3, "the stick did not turn a general file's view"
        b.gamepad_off()
        b.work_with("PENCIL")
        start = _middle(b)
        b.drag(start, (start[0] + 120.0, start[1] + 40.0), ms=400)
        assert _turned(after, _view(b)) > 1e-3, "a finger's drag did not turn a general file's view"
    finally:
        b.gamepad_off()


# ---------------------------------------------------------------------------- the gizmo

def test_in_a_2d_file_the_gizmos_ball_turns_the_view_and_an_axis_tap_goes_to_that_view(b):
    """With the navigation gizmo shown a drag on its ball orbits (the one way to), and the view
    is then a user view; a tap on the ball's end of an axis goes to that axis's view. A finger's
    drag over the view still pans. With the gizmo off nothing turns the view: the same drag over
    where the ball was is the view's, and pans."""
    try:
        b.reset()
        _new(b, "2D_Animation")
        b.work_with("PENCIL")
        before = _view(b)
        parts = _gizmo(b)
        c = _centre(parts[0])
        r = min(parts[0][2], parts[0][3]) / 2.0
        _ball_drag(b, parts)
        turned = _view(b)
        assert _turned(before, turned) > 1e-3, "a drag on the gizmo's ball did not turn the view"
        assert turned["lock"], "the drag on the ball took the lock off"
        # Back through the camera, then the ball's X axis (the camera faces the front, so it is
        # the ball's right-hand end): the view from the right, Blender's (0.5, 0.5, 0.5, 0.5).
        _camera_button(b, parts)
        b.pencil_tap((c[0] + r * 0.82, c[1]))
        time.sleep(1.0)
        right = _view(b)
        assert _turned({"rotation": [0.5, 0.5, 0.5, 0.5]}, right) < 1e-4, \
            "a tap on the ball's X axis did not go to the right view: %r" % (right["rotation"],)
        # A finger over the view still pans.
        start = _middle(b)
        b.drag(start, (start[0] + 100.0, start[1]), ms=400)
        assert _turned(right, _view(b)) < 1e-6, "a finger's drag turned the view"
        # The gizmo off: the drag where the ball was is the view's, and pans.
        b.py(GIZMO % False)
        time.sleep(0.5)
        held = _view(b)
        b.drag((c[0] - r * 0.3, c[1]), (c[0] - r * 0.3 - 80.0, c[1] + 60.0), ms=500)
        assert _turned(held, _view(b)) < 1e-6, "with the gizmo off a drag turned the view"
    finally:
        b.py(GIZMO % False)
        _general(b)


# ---------------------------------------------------------------------------- the camera button

WORKSPACE = ("import bpy\nbpy.context.window.workspace = bpy.data.workspaces[%r]\nresult = 1\n")
FRAMES_NOTE = "view_lock_frames.txt"


def test_in_a_2d_file_the_camera_button_is_the_way_back(b):
    """Under the lock the gizmo's camera button is shown (Blender's own rotation lock hides it)
    and is the way back. From a view turned with the ball, panned and zoomed, a tap on it ends
    through the camera with the frame centred and fitted; from a frame only panned and zoomed
    (still the camera's view) the same; and a tap when nothing was moved stays there (it never
    leaves the camera's view: the ball does that). The lock is as it was. In "2D Animation", "2D
    Full Canvas" and "Storyboarding"; the frame's rectangle as each opens and after the button is
    written to the run folder (`view_lock_frames.txt`) for the hand-off."""
    lines = []
    try:
        for template, workspaces in TEMPLATES:
            for workspace in workspaces:
                b.reset()
                _new(b, template)
                if _view(b)["workspace"] != workspace:
                    b.py(WORKSPACE % workspace)
                    time.sleep(1.5)
                    b.views(refresh=True)
                opened = _view(b)
                assert opened["workspace"] == workspace and opened["lock"], opened
                assert opened["perspective"] == "CAMERA", "%s opens in %s" % (
                    workspace, opened["perspective"])
                frame_opened, view_size = _frame(b)
                parts = _gizmo(b)
                assert len(_buttons(parts)) == 4
                # Turned, panned, zoomed.
                _ball_drag(b, parts)
                _two_fingers(b, _middle(b), (90.0, -40.0))
                b.pinch(_middle(b), 120.0, 220.0)
                away = _view(b)
                assert away["perspective"] != "CAMERA" and _turned(opened, away) > 1e-3, \
                    "%s: the ball did not turn the view (%r)" % (workspace, away)
                _camera_button(b, parts)
                back = _view(b)
                assert back["perspective"] == "CAMERA", "%s: the camera button left the view in %s" % (
                    workspace, back["perspective"])
                assert back["lock"], "%s: the camera button took the lock off" % workspace
                _fitted(b, "%s: the camera button after a turn" % workspace)
                frame_button, _ = _frame(b)
                # Only panned and zoomed: still the camera's view; the button brings the frame back.
                _two_fingers(b, _middle(b), (-70.0, 50.0))
                b.pinch(_middle(b), 220.0, 120.0)
                moved = _view(b)
                assert moved["perspective"] == "CAMERA"
                assert abs(moved["zoom"] - back["zoom"]) > 0.5 or max(
                    abs(x - y) for x, y in zip(moved["offset"], back["offset"])) > 0.001, moved
                _camera_button(b, parts)
                assert _view(b)["perspective"] == "CAMERA", \
                    "%s: the camera button left the camera's view" % workspace
                _fitted(b, "%s: the camera button after a pan and a zoom" % workspace)
                # Nothing moved: it stays.
                _camera_button(b, parts)
                assert _view(b)["perspective"] == "CAMERA", \
                    "%s: a second tap on the camera button left the camera's view" % workspace
                _fitted(b, "%s: the camera button again" % workspace)
                lines.append("%s / %s: view %.0f x %.0f pt; frame as it opens x %.0f y %.0f %.0f x %.0f;"
                             " after the camera button x %.0f y %.0f %.0f x %.0f" % (
                                 (template, workspace) + view_size + frame_opened + frame_button))
                b.py(GIZMO % False)
    finally:
        with open(os.path.join(b.docs, "run", FRAMES_NOTE), "w") as f:
            f.write("\n".join(lines) + "\n")
        b.py(GIZMO % False)
        _general(b)


def test_in_a_general_file_the_camera_button_is_blenders_toggle(b):
    """Without the lock the button is as Blender has it (`view3d.view_camera`): into the camera's
    view, and out of it to the view before; and it does not undo a move of the frame (the frame's
    place set while through the camera is the same after going out and in again)."""
    b.reset()
    try:
        # (The bench's start file has no camera, and with none Blender's button does nothing: one
        # is added as a person would have one, behind and above, looking at the middle.)
        b.py("import bpy, mathutils\n"
             "s = bpy.context.scene\n"
             "if s.camera is None:\n"
             "    c = bpy.data.objects.new('Camera', bpy.data.cameras.new('Camera'))\n"
             "    s.collection.objects.link(c)\n"
             "    c.location = (7.0, -7.0, 5.0)\n"
             "    c.rotation_euler = (mathutils.Vector((0, 0, 0)) - c.location).to_track_quat('-Z', 'Y').to_euler()\n"
             "    s.camera = c\n"
             "result = 1\n")
        time.sleep(0.5)
        opened = _view(b)
        assert not opened["lock"] and opened["perspective"] != "CAMERA", opened
        parts = _gizmo(b)
        _camera_button(b, parts)
        inside = _view(b)
        assert inside["perspective"] == "CAMERA", "the camera button did not go into the camera"
        b.py(AREA + "_v.view_camera_offset = (0.15, -0.1)\n_a.tag_redraw()\nresult = 1\n")
        _camera_button(b, parts)
        out = _view(b)
        assert out["perspective"] == opened["perspective"] and _turned(opened, out) < 1e-5, \
            "the camera button did not go back to the view before: %r" % (out,)
        _camera_button(b, parts)
        again = _view(b)
        assert again["perspective"] == "CAMERA"
        assert abs(again["offset"][0] - 0.15) < 0.001 and abs(again["offset"][1] + 0.1) < 0.001, \
            "Blender's toggle moved the frame: %r" % (again["offset"],)
    finally:
        b.py(GIZMO % False)


def test_a_2d_file_saved_and_opened_again_is_still_locked(b):
    """The lock is the view's own and saved with it: the file saved, another opened, the file
    opened again: still locked, and a finger's drag still pans."""
    path = os.path.join(b.docs, "run", "view_lock_saved.blend")
    try:
        b.reset()
        _new(b, "2D_Animation")
        b.py("import bpy\nbpy.ops.wm.save_as_mainfile(filepath=%r)\nresult = 1\n" % path,
             window=False, timeout=60.0)
        _general(b)
        b.py("import bpy\nbpy.ops.wm.open_mainfile(filepath=%r)\nresult = 1\n" % path,
             window=False, timeout=60.0)
        time.sleep(1.5)
        b.views(refresh=True)
        b.work_with("PENCIL")
        again = _view(b)
        assert again["lock"], "the saved file opened without its lock"
        start = _middle(b)
        b.drag(start, (start[0] + 100.0, start[1] + 40.0), ms=400)
        after = _view(b)
        assert after["perspective"] == "CAMERA" and _turned(again, after) < 1e-6, \
            "in the reopened file a finger's drag turned the view or left the camera: %r" % (after,)
    finally:
        try:
            os.remove(path)
        except OSError:
            pass
        _general(b)


def test_the_view_menus_switch_takes_the_lock_off_and_puts_it_on(b):
    """The lock is a switch of the view ("Rotate with Gizmo Only": the View menu, the sidebar's
    View tab), so a 2D file can be unlocked and any other locked: a general file's view with it
    on pans under a finger's drag; a 2D file's view with it off orbits again."""
    try:
        b.reset()
        b.work_with("PENCIL")
        b.py(AREA + "_v.lock_rotation_gizmo_only = True\nresult = 1\n")
        before = _view(b)
        start = _middle(b)
        b.drag(start, (start[0] + 120.0, start[1] + 40.0), ms=400)
        after = _view(b)
        assert _turned(before, after) < 1e-6, "a general file's locked view turned"
        assert max(abs(x - y) for x, y in zip(before["location"], after["location"])) > 0.01, \
            "a general file's locked view did not pan: %r" % (after["location"],)
        _new(b, "2D_Animation")
        b.work_with("PENCIL")
        b.py(AREA + "_v.lock_rotation_gizmo_only = False\nresult = 1\n")
        before = _view(b)
        start = _middle(b)
        b.drag(start, (start[0] + 120.0, start[1] + 40.0), ms=400)
        assert _turned(before, _view(b)) > 1e-3, "a 2D file's unlocked view did not orbit"
    finally:
        _general(b)

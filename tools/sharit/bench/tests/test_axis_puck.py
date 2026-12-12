# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The axis puck (-=S=- editors, 12-10, the user): while a Move / Rotate / Scale / Transform runs,
the on-screen stick over the puck turns into a second puck, up Z, right Y, down X, left Frame (the
selection framed with room round it, the transform going on); the transform done, the stick again.

What the keys do is Blender's own, read from its sources, not remembered:
- `blender_default.py`, "Transform Modal Map": AXIS_X / AXIS_Y / AXIS_Z on X / Y / Z press.
- `transform.cc` #transform_event_modal_constraint: an axis key locks the transform to that axis
  (the header's orientation first; the same key again the next orientation, then off).
- The manual, `scene_layout/object/editing/transform/control/axis_locking.rst` and
  `editors/3dview/controls/snapping.rst`: a locked move moves only along the axis, a locked rotate
  turns only around it, a locked scale scales only along it.
- Frame (the user, 12-10): the selection's box on screen centred, filling the user's share
  (`FILL`, `k_frame_fill` in `wm_ios_native_ui.cc`) of the view's shorter side; a selection smaller than a quarter of its object framed as that
  quarter (`ED_view3d_ios_frame_selected_padded`).

The transforms are the tools' drags (`builtin.move`, `builtin.rotate`, `builtin.scale`: their
keymaps' drag is `transform.translate` / `rotate` / `resize`, `test_work_with_objects.py`) and the
Move gizmo's arrow. The puck's frames and what is lit come from the app's development request
(`test_puck_stick._controls`)."""

import math
import threading
import time

import test_input_table as table
import test_puck_stick as ps
import test_work_with as ww
import test_work_with_objects as wwo

CUBE = "import bpy\n_o = bpy.data.objects['Cube']\n"
STATE = CUBE + ("result = {'location': list(_o.location), 'rotation': list(_o.rotation_euler),\n"
                "          'scale': list(_o.scale), 'mode': _o.mode}\n")
RESET = CUBE + ("import bpy\nif bpy.context.mode != 'OBJECT':\n"
                "    bpy.ops.object.mode_set(mode='OBJECT')\n"
                "_o.location = (0, 0, 0)\n_o.rotation_euler = (0, 0, 0)\n_o.scale = (1, 1, 1)\n"
                "bpy.ops.object.select_all(action='DESELECT')\n_o.select_set(True)\n"
                "bpy.context.view_layer.objects.active = _o\n"
                "_t = bpy.context.scene.tool_settings\n_t.use_snap = False\n"
                "_t.snap_elements = {'INCREMENT'}\n"
                "_t.transform_pivot_point = 'MEDIAN_POINT'\n"
                "bpy.context.scene.transform_orientation_slots[0].type = 'GLOBAL'\n"
                "result = None\n")
MESH_MEAN = CUBE + ("import bmesh\n_bm = bmesh.from_edit_mesh(_o.data)\n"
                    "_vs = [v.co for v in _bm.verts if v.select]\n"
                    "result = [sum(v[i] for v in _vs) / len(_vs) for i in range(3)]\n")
RUNNING = ("import bpy\nresult = [h for h in bpy.context.window.modal_operators "
           "if h.bl_idname.startswith('TRANSFORM_OT_')]\nresult = [o.bl_idname for o in result]\n")


def _quadrants(c):
    """Where a finger presses each of the axis puck's keys, in screen points: the puck takes the
    stick's place and the bottom puck's shape (`SKPuck`: centre 0.39 of the radius, the keys from
    3 points outside it to 3 points inside the rim), the middle of each key's band."""
    x, y, w, h = c["stick"]
    cx, cy = x + w / 2.0, y + h / 2.0
    r = min(w, h) / 2.0
    r_in = round(r * 0.39) + 3.0
    r_key = r - 3.0
    rm = (r_in + r_key) / 2.0
    return {"Z": (cx, cy - rm), "Y": (cx + rm, cy), "X": (cx, cy + rm), "Frame": (cx - rm, cy)}


VIEW_SET = ("import bpy\n_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D']\n"
            "_a = max(_a, key=lambda a: a.width * a.height)\n_v = _a.spaces.active.region_3d\n"
            "_v.view_location = %r\n_v.view_rotation = %r\n_v.view_distance = %r\n"
            "_a.tag_redraw()\nresult = None")
_FIRST_VIEW = []


def _setup(b, how, tool):
    """The cube reset, the view as the module first found it (a Frame zooms and moves it), the
    puck shown and expanded, `tool` taken."""
    v = b.view3d()
    if not _FIRST_VIEW:
        _FIRST_VIEW.append(v)
    f = _FIRST_VIEW[0]
    b.py(VIEW_SET % (tuple(f["location"]), tuple(f["rotation"]), f["distance"]))
    b.py(RESET)
    b.work_with(how)
    wwo._tool(b, tool)
    c = ps._shown(b)
    assert not c.get("axis"), ("the axis puck shows with no transform running", c)
    return c


def _drive(b, how, start, path, presses, end_ms=1500):
    """One finger (working with fingers) or the Pencil (working with the Pencil) lands on `start`
    and goes along `path` (offsets in points, reached evenly by `end_ms`), lifting there; `presses`
    are another finger's: (down ms, up ms, point)."""
    pencil = how == "PENCIL"

    def sample(ms, phase, x, y):
        return (ms, 1, phase, x, y) + ((0.6,) if pencil else ())

    samples = [sample(0, "b", start[0], start[1])]
    steps = max(1, (end_ms - 100) // 16)
    for i in range(1, steps + 1):
        t = i / float(steps)
        # Along the path's legs in turn.
        legs = len(path)
        leg = min(int(t * legs), legs - 1)
        f = t * legs - leg
        p0 = (0.0, 0.0) if leg == 0 else path[leg - 1]
        p1 = path[leg]
        dx = p0[0] + (p1[0] - p0[0]) * f
        dy = p0[1] + (p1[1] - p0[1]) * f
        samples.append(sample(16 * i, "m", start[0] + dx, start[1] + dy))
    last = samples[-1]
    samples.append(sample(last[0] + 50, "e", last[3], last[4]))
    for n, (down, up, at) in enumerate(presses, start=2):
        samples.append((down, n, "b", at[0], at[1]))
        samples.append((up, n, "e", at[0], at[1]))
    samples.sort(key=lambda s: (s[0], s[1]))
    b.touch(samples)
    time.sleep(0.5)


def _near(a, b, eps=1e-4):
    return abs(a - b) <= eps


def _view_same(v0, v1):
    return (all(_near(a, b, 1e-5) for a, b in zip(v0["rotation"], v1["rotation"])) and
            all(_near(a, b, 1e-4) for a, b in zip(v0["location"], v1["location"])) and
            _near(v0["distance"], v1["distance"], 1e-4))


def _move_z(b, how):
    """Move tool: a drag from the cube; Z pressed by another finger on the way: the cube ends
    moved along Z alone, and the second finger turned no view."""
    c = _setup(b, how, "builtin.move")
    q = _quadrants(c)
    view = b.view3d()
    start = b.world_point((0.0, 0.0, 0.0))
    _drive(b, how, start, [(60.0, -20.0), (120.0, -90.0)], [(600, 680, q["Z"])])
    s = b.py(STATE)
    assert _near(s["location"][0], 0.0) and _near(s["location"][1], 0.0), \
        "Z didn't lock the move to Z: %r" % (s["location"],)
    assert abs(s["location"][2]) > 0.05, "the move along Z didn't move: %r" % (s["location"],)
    assert _view_same(view, b.view3d()), "the second finger turned the view"
    c = ps._controls(b)
    assert not c.get("axis"), ("the axis puck stayed after the move", c)


def test_working_with_fingers_z_on_the_axis_puck_locks_a_move_to_z(b):
    try:
        _move_z(b, "FINGERS")
    finally:
        ps._done(b)


def test_working_with_the_pencil_z_on_the_axis_puck_locks_a_move_to_z(b):
    try:
        _move_z(b, "PENCIL")
    finally:
        ps._done(b)


def test_x_on_the_axis_puck_locks_a_rotate_round_x(b):
    """Rotate tool (working with fingers): a drag on its gizmo's outer ring (the view ring, a
    rotate round the view's axis); X on the way turns the cube round X alone. (The tool's drag on
    the cube itself is its box select, `space_toolsystem_toolbar.py`; inside the rings is the
    trackball, which takes no axis.)"""
    try:
        c = _setup(b, "FINGERS", "builtin.rotate")
        q = _quadrants(c)
        b.tap(table._free_point(b))  # (The last pointer a finger's: the gizmo pick reads it.)
        b.py(RESET)
        time.sleep(0.4)
        o = b.world_point((0.0, 0.0, 0.0))
        d = (-0.6, -0.8)  # (Up and left on screen, clear of the axes' rings' ends.)
        ring = wwo._reach(b, o, d)
        assert ring is not None, "no rotate gizmo ring up and left of the cube"
        start = (o[0] + d[0] * (ring - 2.0), o[1] + d[1] * (ring - 2.0))
        b.py(ww.SAMPLE)
        # Round the ring (a turn round the view's axis), then on.
        _drive(b, "FINGERS", start, [(-60.0, 50.0), (-120.0, 140.0)], [(900, 980, q["X"])])
        seen = b.py(ww.STOP)
        r = b.py(STATE)["rotation"]
        assert abs(r[0]) > 0.05, "the rotate round X didn't turn: %r (ran %r)" % (r, seen)
        assert _near(r[1], 0.0) and _near(r[2], 0.0), \
            "X didn't lock the rotate: %r (ran %r)" % (r, seen)
    finally:
        ps._done(b)


def _gizmo_ring(b, what):
    """Where a finger takes the Rotate or Scale tool's gizmo by its outer view ring (up and left of
    the cube, clear of the axes' handles), and that direction. (The tool's own drag on the cube is
    its box select, `space_toolsystem_toolbar.py`; inside the Rotate rings is the trackball.)"""
    b.tap(table._free_point(b))  # (The last pointer a finger's: the gizmo pick reads it.)
    b.py(RESET)
    time.sleep(0.4)
    o = b.world_point((0.0, 0.0, 0.0))
    d = (-0.6, -0.8)
    ring = wwo._reach(b, o, d)
    assert ring is not None, "no %s gizmo ring up and left of the cube" % what
    return (o[0] + d[0] * (ring - 2.0), o[1] + d[1] * (ring - 2.0)), d


def test_y_on_the_axis_puck_locks_a_scale_along_y(b):
    """Scale tool (working with fingers): a drag outward from its gizmo's outer view ring (a
    uniform scale); Y on the way scales the cube along Y alone."""
    try:
        c = _setup(b, "FINGERS", "builtin.scale")
        q = _quadrants(c)
        start, d = _gizmo_ring(b, "scale")
        _drive(b, "FINGERS", start, [(d[0] * 30.0, d[1] * 30.0), (d[0] * 70.0, d[1] * 70.0)],
               [(900, 980, q["Y"])])
        s = b.py(STATE)["scale"]
        assert abs(s[1] - 1.0) > 0.05, "the scale along Y didn't scale: %r" % (s,)
        assert _near(s[0], 1.0) and _near(s[2], 1.0), "Y didn't lock the scale: %r" % (s,)
    finally:
        ps._done(b)


def test_in_edit_mode_z_on_the_axis_puck_locks_a_move_to_z(b):
    """Edit Mode, every vertex selected, Move tool: Z on the way moves them along Z alone."""
    try:
        c = _setup(b, "FINGERS", "builtin.move")
        b.py("import bpy\nbpy.ops.object.mode_set(mode='EDIT')\n"
             "bpy.ops.mesh.select_all(action='SELECT')\nresult = None")
        wwo._tool(b, "builtin.move")
        q = _quadrants(c)
        before = b.py(MESH_MEAN)
        start = b.world_point((0.0, 0.0, 0.0))
        _drive(b, "FINGERS", start, [(60.0, -20.0), (120.0, -90.0)], [(600, 680, q["Z"])])
        after = b.py(MESH_MEAN)
        assert _near(after[0], before[0]) and _near(after[1], before[1]), \
            "Z didn't lock the move to Z in Edit Mode: %r from %r" % (after, before)
        assert abs(after[2] - before[2]) > 0.05, "the vertices didn't move: %r" % (after,)
    finally:
        b.py("import bpy\nif bpy.context.mode != 'OBJECT':\n"
             "    bpy.ops.object.mode_set(mode='OBJECT')\nresult = None")
        ps._done(b)


def test_holding_the_move_gizmos_arrow_turns_the_stick_into_the_axis_puck_and_back(b):
    """Select Box tool with the object's move gizmo: a finger held on the X arrow runs a move
    locked to X; meanwhile the stick shows as the axis puck with X lit (and Z, Y, X, Frame where a
    finger presses them); the finger lifted, the stick again."""
    try:
        _setup(b, "FINGERS", "builtin.select_box")
        b.py("import bpy\nfor _a in bpy.context.window.screen.areas:\n"
             "    if _a.type == 'VIEW_3D':\n"
             "        _a.spaces.active.show_gizmo_object_translate = True\nresult = None")
        time.sleep(0.6)
        b.tap(table._free_point(b))  # (The last pointer a finger's.)
        b.py(RESET)
        time.sleep(0.4)
        o, d = wwo._axis(b)
        own = wwo._reach(b, o, d)
        assert own is not None, "no handle along the X axis"
        start = (o[0] + d[0] * (own - 2.0), o[1] + d[1] * (own - 2.0))
        seen = {}

        def hold():
            samples = [(0, 1, "b", start[0], start[1])]
            for i in range(1, 160):
                f = min(1.0, i / 40.0)
                samples.append((16 * i, 1, "m", start[0] + d[0] * 60.0 * f,
                                start[1] + d[1] * 60.0 * f))
            samples.append((16 * 160, 1, "e", samples[-1][3], samples[-1][4]))
            b.touch(samples)

        t = threading.Thread(target=hold)
        t.start()
        try:
            end = time.time() + 2.2
            while time.time() < end and not seen.get("axis"):
                time.sleep(0.15)
                c = ps._controls(b)
                if c.get("axis"):
                    seen = c
        finally:
            t.join()
        assert seen.get("axis"), "the stick didn't turn into the axis puck while the arrow was held"
        assert seen["lit"] & {"X", "Y", "Z"} == {"X"}, ("X isn't lit alone", seen["lit"])
        assert "stick" not in seen["lit"], seen["lit"]
        for k in ("X", "Y", "Z", "Frame"):
            assert k in seen, ("no %s key on the axis puck" % k, seen)
        q = _quadrants(seen)
        for k in ("X", "Y", "Z"):
            mx, my = ps._mid(seen[k])
            assert math.hypot(mx - q[k][0], my - q[k][1]) < 3.0, (k, seen[k], q[k])
        # (Frame's name sits under its symbol, in the left key.)
        mx, my = ps._mid(seen["Frame"])
        assert abs(mx - q["Frame"][0]) < 6.0 and abs(my - q["Frame"][1]) < 20.0, \
            (seen["Frame"], q["Frame"])
        time.sleep(0.5)
        c = ps._controls(b)
        assert not c.get("axis"), ("the axis puck stayed after the lift", c)
        assert not b.py(RUNNING), "the move is still running"
        loc = b.py(STATE)["location"]
        assert abs(loc[0]) > 0.05 and _near(loc[1], 0.0) and _near(loc[2], 0.0), loc
    finally:
        b.py("import bpy\nfor _a in bpy.context.window.screen.areas:\n"
             "    if _a.type == 'VIEW_3D':\n"
             "        _a.spaces.active.show_gizmo_object_translate = False\nresult = None")
        ps._done(b)


# ---------------------------------------------------------------------------------------------
# Frame (the user, 12-10)

BOX = ("import bpy\nfrom bpy_extras import view3d_utils\nfrom mathutils import Vector\n"
       "_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D']\n"
       "_a = max(_a, key=lambda a: a.width * a.height)\n"
       "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
       "_v = _a.spaces.active.region_3d\n"
       "_lo, _hi = Vector(%r), Vector(%r)\n"
       "_ps = [view3d_utils.location_3d_to_region_2d(_r, _v, Vector(("
       "_hi.x if i & 1 else _lo.x, _hi.y if i & 2 else _lo.y, _hi.z if i & 4 else _lo.z)))"
       " for i in range(8)]\n"
       "_xs = [p.x for p in _ps]\n_ys = [p.y for p in _ps]\n"
       "result = {'extent': max(max(_xs) - min(_xs), max(_ys) - min(_ys)),\n"
       "          'mid': [(max(_xs) + min(_xs)) / 2 - _r.width / 2,"
       " (max(_ys) + min(_ys)) / 2 - _r.height / 2],\n"
       "          'short': min(_r.width, _r.height)}\n")
QUARTER = CUBE + ("from mathutils import Vector\n"
                  "_e = _o.evaluated_get(bpy.context.evaluated_depsgraph_get())\n"
                  "_w = [_o.matrix_world @ Vector(c) for c in _e.bound_box]\n"
                  "result = max(max(p[i] for p in _w) - min(p[i] for p in _w) for i in range(3))"
                  " / 4.0\n")
CUBE_BOX = CUBE + ("from mathutils import Vector\n_w = [_o.matrix_world @ Vector(c) for c in _o.bound_box]\n"
                   "result = [[min(p[i] for p in _w) for i in range(3)],"
                   " [max(p[i] for p in _w) for i in range(3)]]\n")


# The user's Frame fill (`k_frame_fill`, `wm_ios_native_ui.cc`): the share of the view's shorter
# side the selection's box fills on screen.
FILL = 0.58


def _path(keys):
    """A finger's points every 16 ms along `keys` ((ms, x, y), straight between them)."""
    out = []
    for (t0, x0, y0), (t1, x1, y1) in zip(keys, keys[1:]):
        t = t0
        while t < t1:
            f = (t - t0) / float(t1 - t0)
            out.append((t, x0 + (x1 - x0) * f, y0 + (y1 - y0) * f))
            t += 16
    out.append(keys[-1])
    return out


def _frame_run(b, keys, frame_at, probes):
    """Finger 1 goes along `keys` ((ms, x, y), down at the first, up at the last); finger 2
    presses Frame at `frame_at` ms. `probes` ((ms, name, fn)) run while it goes, each at its time
    (from the touch's start); returns {name: what fn gave}."""
    q = _quadrants(ps._controls(b))
    pts = _path(keys)
    samples = [(pts[0][0], 1, "b", pts[0][1], pts[0][2])]
    samples += [(t, 1, "m", x, y) for (t, x, y) in pts[1:-1]]
    samples.append((pts[-1][0], 1, "e", pts[-1][1], pts[-1][2]))
    samples.append((frame_at, 2, "b", q["Frame"][0], q["Frame"][1]))
    samples.append((frame_at + 80, 2, "e", q["Frame"][0], q["Frame"][1]))
    samples.sort(key=lambda s: (s[0], s[1]))
    out = {}
    t = threading.Thread(target=lambda: b.touch(samples))
    began = time.time()
    t.start()
    try:
        for ms, name, fn in probes:
            time.sleep(max(0.0, ms / 1000.0 - (time.time() - began)))
            out[name] = fn()
            out[name + "_ms"] = int((time.time() - began) * 1000)
    finally:
        t.join()
    time.sleep(0.5)
    return out


def _check_fill(m, fill, what):
    got = m["extent"] / m["short"]
    assert abs(got - fill) <= 0.05, "%s: the box fills %.3f of the view's shorter side, not %.2f" % (
        what, got, fill)
    off = math.hypot(*m["mid"]) / m["short"]
    assert off <= 0.05, "%s: the box's middle is %.3f of the shorter side off centre %r" % (
        what, off, m["mid"])


def _cube_box(b):
    lo, hi = b.py(CUBE_BOX)
    return b.py(BOX % (tuple(lo), tuple(hi)))


# The finger's times (ms): the drag by 900; Frame at 1100 (the view frames for the Preferences'
# smooth view time); "before" read at 1000, "after" from 1600 (the view there, the finger still;
# each read takes 0.1 to 0.2 s, so they are done before it moves); the finger then moves on (3000
# to 3500) and "moved" is read from 3800; the lift at 4600.
FRAME_AT = 1100
SMOOTH = "import bpy\nresult = bpy.context.preferences.view.smooth_view"


def _keys(start, drag, drift, on, smooth_ms=200):
    """The finger: from `start` by `drag` (by 900 ms); `drift` more while the view frames (from
    just after Frame to half the smooth view's time on: inside it, the main loop's turns
    allowing); still; then `on` more (3000 to 3500); still; up at 4600."""
    x0, y0 = start
    x1, y1 = x0 + drag[0], y0 + drag[1]
    x2, y2 = x1 + drift[0], y1 + drift[1]
    x3, y3 = x2 + on[0], y2 + on[1]
    d0 = FRAME_AT + 40
    d1 = d0 + max(48, smooth_ms // 2)
    return [(0, x0, y0), (900, x1, y1), (d0, x1, y1), (d1, x2, y2), (3000, x2, y2),
            (3500, x3, y3), (4600, x3, y3)], (x2, y2), (x3, y3)


def _smooth_ms(b, drift):
    """The smooth view's time; a drift needs one long enough to drift inside."""
    ms = b.py(SMOOTH)
    if drift != (0.0, 0.0) and ms < 150:
        b.py("import bpy\nbpy.context.preferences.view.smooth_view = 300\nresult = None")
        return 300, ms
    return ms, ms


def _frame_mid_move(b, fill=FILL, drift=(0.0, 0.0), on=(40.0, 0.0)):
    """Move tool: Frame pressed mid-drag. While the view frames and after, the cube stays exactly
    where it was (`drift`: the finger wandering meanwhile); framed with `fill`; the finger moving
    on, the cube follows it from there with no jump; the lift confirms."""
    _setup(b, "FINGERS", "builtin.move")
    view = b.view3d()
    smooth, was = _smooth_ms(b, drift)
    keys, held, moved = _keys(b.world_point((0.0, 0.0, 0.0)), (60.0, -30.0), drift, on, smooth)
    try:
        out = _frame_run(b, keys, FRAME_AT, [
        (1000, "before", lambda: b.py(STATE)),
        (1600, "after", lambda: b.py(STATE)),
        (1600, "at", lambda: b.world_point(tuple(b.py(STATE)["location"]))),
        (1600, "box", lambda: _cube_box(b)),
        (1600, "running", lambda: b.py(RUNNING)),
        (1600, "dist_before_move", lambda: b.view3d()["distance"]),
        (3800, "moved", lambda: b.py(STATE)),
        (3800, "moved_at", lambda: b.world_point(tuple(b.py(STATE)["location"]))),
        (3800, "dist_after_move", lambda: b.view3d()["distance"]),
        ])
    finally:
        b.py("import bpy\nbpy.context.preferences.view.smooth_view = %d\nresult = None" % was)
    late = [k for k in ("after", "at", "box", "running", "dist_before_move")
            if out[k + "_ms"] > 2950]
    assert not late, "the reads after Frame ran into the finger's move (%r)" % (
        {k: out[k + "_ms"] for k in late},)
    assert out["running"], "the move didn't go on after Frame"
    assert out["before"]["location"] == out["after"]["location"], \
        "Frame moved the cube: %r -> %r (finger drifting by %r)" % (
            out["before"]["location"], out["after"]["location"], drift)
    _check_fill(out["box"], fill, "Frame during a move at %.2f" % fill)
    after = b.view3d()
    assert not _near(after["distance"], view["distance"], 1e-3), "Frame didn't zoom"
    assert all(_near(a, b_, 1e-5) for a, b_ in zip(after["rotation"], view["rotation"])), \
        "Frame turned the view"
    # On from the finger's new point: the cube's middle on screen goes as the finger did.
    dx = out["moved_at"][0] - out["at"][0]
    dy = out["moved_at"][1] - out["at"][1]
    assert math.hypot(dx - on[0], dy - on[1]) < 3.0, \
        "after Frame the cube went (%.1f, %.1f) pt for the finger's %r (distance %r / %r)" % (
            dx, dy, on, out["dist_before_move"], out["dist_after_move"])
    # The lift confirms what the finger left.
    assert not b.py(RUNNING), "the move still runs after the lift"
    assert b.py(STATE)["location"] == out["moved"]["location"], "the lift changed the move"
    assert not ps._controls(b).get("axis"), "the axis puck stayed after the move"
    return out


def test_frame_on_the_axis_puck_holds_a_move_and_frames_with_room(b):
    """Frame mid-move, the finger still: the cube stays exactly where it was, framed filling the
    user's share (±5 %) of the view's shorter side, the view not turned; the finger moving on 40 pt,
    the cube's middle goes 40 pt (±3) from there; the lift confirms."""
    try:
        _frame_mid_move(b)
    finally:
        ps._done(b)


def test_frame_on_the_axis_puck_holds_a_move_while_the_finger_drifts(b):
    """Frame mid-move with the finger wandering 30 pt while the view frames: the cube doesn't
    move; the finger's point after the frame is the new start (no jump when it moves on)."""
    try:
        _frame_mid_move(b, drift=(25.0, -18.0), on=(-30.0, 25.0))
    finally:
        ps._done(b)


def _held_and_on(out, key, what):
    """`key` of STATE: exactly the same before and after the frame; changed after the finger
    moved on, but a little (no jump)."""
    a, z, m = out["before"][key], out["after"][key], out["moved"][key]
    assert a == z, "Frame changed the %s's %s: %r -> %r" % (what, key, a, z)
    step = max(abs(x - y) for x, y in zip(m, z))
    assert step > 1e-3, "the %s didn't go on after Frame: %r" % (what, m)
    return step


def test_frame_on_the_axis_puck_holds_a_rotate(b):
    """Rotate tool (its gizmo's outer ring, as the rotate test): Frame mid-rotate with the finger
    drifting: the rotation exactly as it was; the finger moving 20 pt on turns it on from there
    (less than 0.6 rad: no jump); the lift confirms."""
    was = None
    try:
        _setup(b, "FINGERS", "builtin.rotate")
        start, _ = _gizmo_ring(b, "rotate")
        smooth, was = _smooth_ms(b, (12.0, 8.0))
        keys, _, _ = _keys(start, (-60.0, 50.0), (12.0, 8.0), (-20.0, 0.0), smooth)
        out = _frame_run(b, keys, FRAME_AT, [
            (1000, "before", lambda: b.py(STATE)), (1600, "after", lambda: b.py(STATE)),
            (1600, "running", lambda: b.py(RUNNING)), (3800, "moved", lambda: b.py(STATE))])
        assert out["running"], "the rotate didn't go on after Frame"
        assert any(abs(x) > 0.05 for x in out["before"]["rotation"]), \
            "the rotate hadn't turned before Frame: %r" % (out["before"],)
        step = _held_and_on(out, "rotation", "rotate")
        assert step < 0.6, "the rotate jumped %.3f rad after Frame" % step
        assert not b.py(RUNNING), "the rotate still runs after the lift"
        assert b.py(STATE)["rotation"] == out["moved"]["rotation"], "the lift changed the rotate"
    finally:
        if was is not None:
            b.py("import bpy\nbpy.context.preferences.view.smooth_view = %d\nresult = None" % was)
        ps._done(b)


def test_frame_on_the_axis_puck_holds_a_scale(b):
    """Scale tool (its gizmo's outer ring, as the scale test): Frame mid-scale with the finger
    drifting: the scale exactly as it was; the finger moving 15 pt on scales it on from there
    (less than 0.5: no jump); the lift confirms."""
    was = None
    try:
        _setup(b, "FINGERS", "builtin.scale")
        start, d = _gizmo_ring(b, "scale")
        smooth, was = _smooth_ms(b, (10.0, -6.0))
        keys, _, _ = _keys(start, (d[0] * 60.0, d[1] * 60.0), (10.0, -6.0),
                           (d[0] * 12.0, d[1] * 12.0), smooth)
        out = _frame_run(b, keys, FRAME_AT, [
            (1000, "before", lambda: b.py(STATE)), (1600, "after", lambda: b.py(STATE)),
            (1600, "running", lambda: b.py(RUNNING)), (3800, "moved", lambda: b.py(STATE))])
        assert out["running"], "the scale didn't go on after Frame"
        assert abs(out["before"]["scale"][0] - 1.0) > 0.05, \
            "the scale hadn't scaled before Frame: %r" % (out["before"],)
        step = _held_and_on(out, "scale", "scale")
        assert step < 0.5, "the scale jumped %.3f after Frame" % step
        assert not b.py(RUNNING), "the scale still runs after the lift"
        assert b.py(STATE)["scale"] == out["moved"]["scale"], "the lift changed the scale"
    finally:
        if was is not None:
            b.py("import bpy\nbpy.context.preferences.view.smooth_view = %d\nresult = None" % was)
        ps._done(b)


def test_frame_on_the_axis_puck_frames_one_vertex_at_a_quarter_of_its_object(b):
    """Edit Mode, one vertex selected, a move of it: Frame centres it and fills the user's share
    with a box a quarter of the cube's largest size (as it is then) round it; the vertex held
    there."""
    try:
        _setup(b, "FINGERS", "builtin.move")
        b.py("import bpy, bmesh\nbpy.ops.object.mode_set(mode='EDIT')\n"
             "bpy.ops.mesh.select_all(action='DESELECT')\n"
             "_o = bpy.data.objects['Cube']\n_bm = bmesh.from_edit_mesh(_o.data)\n"
             "_bm.verts.ensure_lookup_table()\n"
             "_v = max(_bm.verts, key=lambda v: (v.co.x, -v.co.y, v.co.z))\n_v.select = True\n"
             "_bm.select_flush(True)\nbmesh.update_edit_mesh(_o.data)\nresult = None")
        wwo._tool(b, "builtin.move")
        v0 = b.py(MESH_MEAN)

        def box():
            # (A quarter of the cube's largest size as it is now: the vertex was dragged out
            # before Frame, so its box is bigger than the 2 m it began with.)
            v = b.py(MESH_MEAN)
            h = b.py(QUARTER) / 2.0
            return b.py(BOX % (tuple(x - h for x in v), tuple(x + h for x in v)))

        keys, _, _ = _keys(b.world_point(tuple(v0)), (40.0, -20.0), (0.0, 0.0), (20.0, 0.0))
        out = _frame_run(b, keys, FRAME_AT, [
            (1000, "before", lambda: b.py(MESH_MEAN)), (1600, "after", lambda: b.py(MESH_MEAN)),
            (1600, "box", box), (1600, "running", lambda: b.py(RUNNING))])
        assert out["running"], "the move wasn't running after Frame"
        assert out["before"] == out["after"], "Frame moved the vertex: %r -> %r" % (
            out["before"], out["after"])
        _check_fill(out["box"], FILL, "Frame of one vertex")
        assert not b.py(RUNNING), "the move still runs after the lift"
        assert math.dist(v0, b.py(MESH_MEAN)) > 0.01, "the vertex didn't move"
    finally:
        b.py("import bpy\nif bpy.context.mode != 'OBJECT':\n"
             "    bpy.ops.object.mode_set(mode='OBJECT')\nresult = None")
        ps._done(b)

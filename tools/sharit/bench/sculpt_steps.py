# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
What the sculpt tests share (`tests/test_sculpt*.py`): the scene a test sculpts on, the Pencil's
strokes, and how a stroke's effect on the mesh is read back.

A stroke is the Pencil's real touches. Python sets the scene up (the mesh, the view, which brush)
and reads the mesh afterwards; it never makes the stroke.

The mesh is Blender's cube subdivided and applied, a ball of radius about 1.2 at the origin, seen
from the front (the view looks along +Y: screen right is +X, screen up is +Z), so a stroke's place
on the screen is a place on the ball and "outwards" is away from the origin.
"""

import json
import os
import time

TOUCH = "TOUCH"
SHARIT = "NATIVE_IOS"
STYLES = ((TOUCH, "touch"), (SHARIT, "sharit"))

ESSENTIALS = "brushes/essentials_brushes-mesh_sculpt.blend/Brush/"

# Run inside the app before a test's own lines: the mesh as numbers.
PRE = r'''
import numpy as np
_st = bpy.app.driver_namespace.setdefault("sharit_sculpt_test", {})

def _ob():
    return bpy.context.view_layer.objects.active

def _multires(ob):
    return next((m for m in ob.modifiers if m.type == 'MULTIRES'), None)

def _co(me):
    a = np.empty(len(me.vertices) * 3, dtype=np.float32)
    me.vertices.foreach_get('co', a)
    return a.reshape(-1, 3).astype(np.float64)

def _read():
    """Every vertex of the sculpted surface. A Multires object's surface is its grids, which
    Blender writes back to the modifier on leaving Sculpt Mode: read there, at the level being
    sculpted (the viewport's level can be another one: the SHARiT style's Divide leaves it; it
    is put back after the read)."""
    ob = _ob()
    mod = _multires(ob)
    if mod is None:
        return _co(ob.data)
    back = ob.mode
    if back != 'OBJECT':
        bpy.ops.object.mode_set(mode='OBJECT')
    shown = mod.levels
    if shown != mod.sculpt_levels:
        mod.levels = mod.sculpt_levels
    me = ob.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
    out = _co(me)
    if mod.levels != shown:
        mod.levels = shown
    if back != 'OBJECT':
        bpy.ops.object.mode_set(mode=back)
    return out

def _mask():
    me = _ob().data
    layer = me.attributes.get('.sculpt_mask')
    if layer is None:
        return np.zeros(len(me.vertices))
    a = np.empty(len(me.vertices), dtype=np.float32)
    layer.data.foreach_get('value', a)
    return a.astype(np.float64)

def _snap(name):
    _st[name] = _read()
    _st[name + '_mask'] = _mask() if _multires(_ob()) is None else None

def _diff(name):
    """What changed since `_snap(name)`."""
    p0 = _st[name]
    p1 = _read()
    out = {'verts': int(len(p1)), 'verts_before': int(len(p0)), 'moved': 0, 'max': 0.0,
           'sum': 0.0, 'out': 0.0, 'masked': 0, 'mask_sum': 0.0}
    m0 = _st.get(name + '_mask')
    if m0 is not None:
        m1 = _mask()
        if len(m1) == len(m0):
            out['masked'] = int((np.abs(m1 - m0) > 1e-4).sum())
            out['mask_sum'] = float((m1 - m0).sum())
    if len(p0) != len(p1):
        return out
    d = p1 - p0
    n = np.linalg.norm(d, axis=1)
    moved = n > 1e-5
    out['moved'] = int(moved.sum())
    if not moved.any():
        return out
    r = p0 / np.maximum(np.linalg.norm(p0, axis=1, keepdims=True), 1e-9)
    w = n[moved]
    c = (p0[moved] * w[:, None]).sum(0) / w.sum()
    strong = n > 0.2 * n.max()
    dist = np.linalg.norm(p0[strong] - c, axis=1)
    out.update({
        'max': float(n.max()),
        'sum': float(n.sum()),
        # Along the direction away from the origin: more than 0 is outwards.
        'out': float((d * r).sum()),
        'mean': [float(v) for v in d[moved].mean(0)],
        'center': [float(v) for v in c],
        # How far from its middle the change reaches (the part over a fifth of its peak).
        'radius': float(dist.max()),
        'x_pos': int((moved & (p0[:, 0] > 0.15)).sum()),
        'x_neg': int((moved & (p0[:, 0] < -0.15)).sum()),
        # How uneven the surface is where it changed (the spread of the distance from the
        # origin), before and after.
        'rough_before': float(np.linalg.norm(p0[moved], axis=1).std()),
        'rough_after': float(np.linalg.norm(p1[moved], axis=1).std()),
    })
    return out
'''


def run(b, code, timeout=60.0):
    return b.py(PRE + code, timeout=timeout)


def snap(b, name="before"):
    run(b, "_snap(%r)\n" % name)


def diff(b, name="before"):
    return run(b, "result = _diff(%r)\n" % name)


# ---------------------------------------------------------------------- the scene

# What a person does leaves an undo step; what a script does leaves none. A set-up without them
# gives an undo history no person can have (undoing the first stroke then went back past a mode
# change that was never recorded, and the app crashed: reported 11-30), so each set-up step
# records one.
UNDO_STEP = "bpy.ops.ed.undo_push(message=%r)\n"

FRONT_VIEW = (
    "_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
    "         key=lambda a: a.width * a.height)\n"
    "_v = _a.spaces.active.region_3d\n"
    "_v.view_perspective = 'PERSP'\n"
    "_v.view_rotation = (0.7071068, 0.7071068, 0.0, 0.0)\n"
    "_v.view_location = (0.0, 0.0, 0.0)\n"
    "_v.view_distance = %r\n")


SETTLED = "result = bool(bpy.context.scene.get('_bench_start_settled'))\n"


def object_start(b):
    """Object Mode for a set-up that wants it. The -=S=- style opens every file in the Sculpting
    workspace and its Sculpt Mode, a moment after the load (the user, 12-06): a set-up waits for
    that first (an Object Mode set before it would be undone by it), then leaves Sculpt Mode, with
    an undo step as a person's mode change has. Once a test's file has settled (the scene is
    marked), a later call doesn't wait again."""
    if not b.py(SETTLED):
        if b.py("result = bpy.context.preferences.view.interface_style == 'NATIVE_IOS' and "
                "'Sculpting' in bpy.data.workspaces"):
            b.wait_until(lambda: b.py("result = [bpy.context.window.workspace.name, "
                                      "bpy.context.mode]") == ["Sculpting", "SCULPT"],
                         timeout=10.0, what="the -=S=- start in Sculpting and Sculpt Mode")
        b.py("bpy.context.scene['_bench_start_settled'] = True\n")
    b.py("if bpy.context.object and bpy.context.object.mode != 'OBJECT':\n"
         "    bpy.ops.object.mode_set(mode='OBJECT')\n"
         "    " + UNDO_STEP % "Object Mode")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "OBJECT", what="Object Mode")


def ball(b, level=6, distance=7.0, noise=0.0):
    """The cube as a ball of 6 * 4^level faces (level 6: 24,576), seen from the front. `noise`:
    each vertex moved in or out by up to that much (a surface with something to smooth)."""
    object_start(b)
    run(b,
        "_o = _ob()\n"
        "_m = _o.modifiers.new('s', 'SUBSURF')\n"
        "_m.levels = %d\n"
        "bpy.ops.object.modifier_apply(modifier=_m.name)\n"
        "if %r > 0.0:\n"
        "    _p = _co(_o.data)\n"
        "    _rng = np.random.default_rng(7)\n"
        "    _p *= 1.0 + (_rng.random(len(_p)) * 2.0 - 1.0)[:, None] * %r\n"
        "    _o.data.vertices.foreach_set('co', _p.astype(np.float32).ravel())\n"
        "    _o.data.update()\n"
        % (level, noise, noise) + FRONT_VIEW % distance + UNDO_STEP % "the ball")


def multires_ball(b, levels=4, distance=7.0):
    """The cube with a Multires modifier subdivided `levels` times, seen from the front."""
    object_start(b)
    run(b,
        "_o = _ob()\n"
        "_m = _o.modifiers.new('Multires', 'MULTIRES')\n"
        "for _ in range(%d):\n"
        "    bpy.ops.object.multires_subdivide(modifier=_m.name, mode='CATMULL_CLARK')\n"
        % levels + FRONT_VIEW % distance + UNDO_STEP % "the Multires ball")


LEVELS = ("_m = _multires(_ob())\n"
          "result = [_m.total_levels, _m.levels, _m.sculpt_levels] if _m else None\n")


def levels(b):
    """[total, viewport, sculpt] of the active object's Multires modifier (None: it has none)."""
    return run(b, LEVELS)


def sculpted_faces(b):
    """How many faces Sculpt Mode is working on, as Blender's statistics show it ("Faces:" of
    `info_stats.cc`; for a Multires object the faces of the level being sculpted, 6 * 4^level
    for the cube)."""
    text = b.py("result = bpy.context.scene.statistics(bpy.context.view_layer)")
    for part in text.split("|"):
        part = part.strip()
        if part.startswith("Faces:"):
            return int(part[6:].split("/")[0].replace(",", "").replace(".", "").replace("\u202f", ""))
    raise AssertionError("no face count in the statistics %r" % text)


def sculpt_mode(b):
    """Into Sculpt Mode (set up, not under test: `test_core` enters it by touch)."""
    b.py("if bpy.context.mode != 'SCULPT':\n"
         "    bpy.ops.object.mode_set(mode='SCULPT')\n"
         "    " + UNDO_STEP % "Sculpt Mode")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    time.sleep(0.4)


def brush(b, name):
    """Makes the essentials brush `name` the active one, with Blender's own operator (the one both
    interfaces' brush pickers run; picking by touch is the brush picker's test)."""
    b.py("bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',\n"
         "    relative_asset_identifier=%r)\n" % (ESSENTIALS + name))
    got = b.py("_b = bpy.context.tool_settings.sculpt.brush\nresult = _b.name if _b else None")
    assert got == name, "the brush is %r, not %r" % (got, name)


def brush_names(b):
    """Every essentials sculpt brush Blender's asset library lists (it may still be loading just
    after a launch: wait for a list that has stopped growing)."""
    code = ("import os\n"
            "_p = os.path.join(bpy.utils.system_resource('DATAFILES', path='assets'), 'brushes',\n"
            "                  'essentials_brushes-mesh_sculpt.blend')\n"
            "with bpy.data.libraries.load(_p, assets_only=True) as (_from, _to):\n"
            "    _names = list(_from.brushes)\n"
            "result = sorted(_names)\n")
    return b.py(code)


# ---------------------------------------------------------------------- strokes

def at(b, x, z):
    """The place on the screen where the ball's front shows the point (x, z)."""
    return b.world_point((x, 0.0, z))


def stroke(b, start=(-0.35, 0.0), end=(0.35, 0.0), ms=600, pressure=0.6, rest=0.6):
    """The Pencil from `start` to `end` (places on the ball's front, see `at`)."""
    p0, p1 = at(b, *start), at(b, *end)
    mid = ((p0[0] + p1[0]) / 2.0, (p0[1] + p1[1]) / 2.0)
    b.pencil_path([p0, mid, p1], ms=ms, pressure=pressure)
    time.sleep(rest)


def dab(b, where=(0.0, 0.0), pressure=0.6, rest=0.6):
    """The Pencil set down and lifted in one place."""
    b.pencil_tap(at(b, *where), pressure=pressure)
    time.sleep(rest)


# ---------------------------------------------------------------------- the two interfaces

def native_command(b, command, timeout=5.0):
    """The SHARiT style only: one command as its native controls send it (the development route,
    `Documents/native_command_request`, `wm_ios_native_ui.cc`). NOT A TOUCH: for the controls of
    that style no touch of the bench can work (its Size, Strength and Falloff meters open on a
    Pencil squeeze or a game controller's shoulder buttons). It runs the control's own handler, and
    the test then judges by the stroke."""
    path = os.path.join(b.docs, "native_command_request")
    b._write(path, json.dumps(command))
    end = time.time() + timeout
    while os.path.exists(path):
        if time.time() > end:
            raise AssertionError("the SHARiT style did not take the command %r" % (command,))
        time.sleep(0.05)
    time.sleep(0.3)


def undo(b, style):
    """Undo as a person does it: Touch's Undo button; the SHARiT style's two-finger tap."""
    if style == TOUCH:
        b.tap(b.one(text="Undo", cls="SKButton"))
    else:
        _finger_tap(b, 2)
    time.sleep(0.5)


def redo(b, style):
    """Redo: Touch's Redo button; the SHARiT style's three-finger tap."""
    if style == TOUCH:
        b.tap(b.one(text="Redo", cls="SKButton"))
    else:
        _finger_tap(b, 3)
    time.sleep(0.5)


UNDO_STEPS = r'''
import ctypes, os, re, tempfile
_path = os.path.join(tempfile.gettempdir(), "sharit_undo_steps.txt")
_libc = ctypes.CDLL(None)
_libc.fflush(None)
_keep = os.dup(1)
_file = os.open(_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC)
os.dup2(_file, 1)
try:
    bpy.context.window_manager.print_undo_steps()
    _libc.fflush(None)
finally:
    os.dup2(_keep, 1)
    os.close(_keep)
    os.close(_file)
with open(_path) as _f:
    _lines = _f.read().splitlines()
result = []
for _l in _lines:
    _m = re.match(r"\[(.)..(.)\]\s+\d+ .*name='(.*)'$", _l)
    if _m:
        if _m.group(2) != "S":
            result.append(_m.group(3))
        if _m.group(1) == "*":
            break
'''


def undo_steps(b):
    """The names of Blender's undo steps up to the active one, oldest first (what Blender's own
    `WindowManager.print_undo_steps()` prints; steps undone, after the active one, left out, and
    the steps Undo steps over (Blender's `skip`), which a person never stops on)."""
    return b.py(UNDO_STEPS)


def _finger_tap(b, fingers):
    # Beside the ball, on the empty view.
    x, y = b.view3d_point(0.5, 0.82)
    samples = []
    for f in range(fingers):
        samples.append((0, f + 1, "b", x + (f - (fingers - 1) / 2.0) * 60.0, y))
    for f in range(fingers):
        samples.append((70, f + 1, "e", x + (f - (fingers - 1) / 2.0) * 60.0, y))
    b.touch(samples)


# ---------------------------------------------------------------------- which path drew

FRAME = ("import _sharit_frame\n"
         "bpy.ops.wm.redraw_timer(type='DRAW_WIN_SWAP', iterations=1)\n"
         "_sharit_frame.finish()\n"
         "bpy.ops.wm.redraw_timer(type='DRAW_WIN_SWAP', iterations=1)\n"
         "result = _sharit_frame.finish()\n")


def frame(b):
    """One redraw of the window, and what drew it: `path` ("sharit": SHARiT's own frame, else
    Blender's), `fallback` (why not), `engine_frames` (1: the sculpt renderer drew the view,
    0: Workbench), `gpu_ms`, `msaa`, `kept`, `partial`."""
    return b.py(FRAME)


# ---------------------------------------------------------------------- a moved view

# The view turned by a script, a frame drawn after each turn (the Sculpt Bench's orbit: no
# navigation operator runs, so `RV3D_NAVIGATING` is never set), then back and three frames still.
ORBIT = r'''
import math
from mathutils import Euler
_w = bpy.context.window
_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
_v = _a.spaces.active.region_3d
_ov = dict(window=_w, area=_a, region=_r)
_rot0 = _v.view_rotation.copy()
for _i in range(%d):
    _v.view_rotation = Euler((0.0, 0.0, math.radians(10.0 * (_i + 1)))).to_quaternion() @ _rot0
    with bpy.context.temp_override(**_ov):
        bpy.ops.wm.redraw_timer(type='DRAW', iterations=1)
_v.view_rotation = _rot0
for _i in range(3):
    with bpy.context.temp_override(**_ov):
        bpy.ops.wm.redraw_timer(type='DRAW', iterations=1)
'''


def moved_view(b, turns=6):
    """The view turned `turns` times by a script and put back, with the two development logs on
    (`view_motion_log_`, `dense_lod_log_`). Returns `moved`: how many frames were drawn as moved
    (`sharit_view_motion.cc`), and `drawn`: for the first frame drawn with the levels of detail,
    the nodes and triangles at full detail and at each coarser level (`draw_pbvh.cc`:
    {"full": [nodes, tris], "L1": ..., "L2": ..., "L3": ...}), or None if no frame was."""
    import re
    logs = [os.path.join(b.docs, n) for n in ("view_motion.log", "dense_lod.log")]
    switches = [os.path.join(b.docs, n) for n in ("view_motion_log_1", "dense_lod_log_1")]
    try:
        for p in switches:
            with open(p, "w") as f:
                f.write("on")
        # The switches are read again within two seconds (`mtl_ios_shader_stats.mm`).
        time.sleep(2.5)
        b.py("bpy.ops.wm.redraw_timer(type='DRAW_WIN_SWAP', iterations=2)")
        for p in logs:
            b._remove(p)
        b.py(ORBIT % turns, timeout=60.0)
        time.sleep(0.3)
        text = []
        for p in logs:
            text.append(open(p).read().splitlines() if os.path.exists(p) else [])
    finally:
        for p in switches + logs:
            b._remove(p)
        time.sleep(2.5)
    drawn = None
    if text[1]:
        m = re.search(r"full (\d+)/(\d+)\s+L1 (\d+)/(\d+)\s+L2 (\d+)/(\d+)\s+L3 (\d+)/(\d+)", text[1][0])
        n = [int(x) for x in m.groups()]
        drawn = {"full": n[0:2], "L1": n[2:4], "L2": n[4:6], "L3": n[6:8]}
    return {"moved": sum(1 for line in text[0] if " moved " in line), "drawn": drawn}


# ---------------------------------------------------------------------- timing

# As the Sculpt Bench times a frame (`sharit_sculpt_bench.py` 1.3.0, `_draw_frames`): the 3D
# view's region drawn once and the GPU waited for, in the frame hook's bench mode (no wait for
# the display). The orbit is the Bench's too: 36 frames, 10 degrees a frame.
FRAMES = r'''
import _sharit_frame, time, math
from mathutils import Euler
_w = bpy.context.window
_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
_v = _a.spaces.active.region_3d
_ov = dict(window=_w, area=_a, region=_r)

def _frames(n, move):
    ms, gpu, paths, engine = [], [], {}, 0
    rot0 = _v.view_rotation.copy()
    for i in range(n):
        if move:
            _v.view_rotation = Euler((0.0, 0.0, math.radians(10.0 * (i + 1)))).to_quaternion() @ rot0
        t = time.perf_counter()
        with bpy.context.temp_override(**_ov):
            bpy.ops.wm.redraw_timer(type='DRAW', iterations=1)
        f = _sharit_frame.finish()
        ms.append((time.perf_counter() - t) * 1000.0)
        gpu.append(f['gpu_ms'])
        engine += f['engine_frames']
        key = f['path'] + (' (' + f['fallback'] + ')' if f['fallback'] else '')
        paths[key] = paths.get(key, 0) + 1
    _v.view_rotation = rot0
    ms.sort()
    gpu.sort()
    return {'ms': round(ms[len(ms) // 2], 3), 'gpu_ms': round(gpu[len(gpu) // 2], 3),
            'paths': paths, 'engine_frames': engine, 'frames': n}

_sharit_frame.bench(True)
try:
    _frames(4, False)
    result = {'still': _frames(24, False), 'orbit': _frames(36, True)}
finally:
    _sharit_frame.bench(False)
'''


def frame_times(b):
    """Median ms a frame (the CPU's time with the GPU finished, and the GPU's own) of the 3D
    view drawn still and orbiting, and which path drew the frames."""
    return b.py(FRAMES, timeout=180.0)


def stroke_times(b, start=(-0.5, 0.0), end=(0.5, 0.0), ms=1500):
    """One Pencil stroke under the stage timer (`BKE_sculpt_timing.hh`: `bpy.app.debug_value`
    7311 starts it, 7312 writes `Documents/sculpt_timing.log`): the log's text."""
    log = os.path.join(b.docs, "sculpt_timing.log")
    b._remove(log)
    b.py("bpy.app.debug_value = 7311")
    stroke(b, start, end, ms=ms, pressure=1.0)
    b.py("bpy.app.debug_value = 7312")
    end_time = time.time() + 10.0
    while not os.path.exists(log):
        if time.time() > end_time:
            b.py("bpy.app.debug_value = 0")
            raise AssertionError("the stage timer wrote no sculpt_timing.log")
        time.sleep(0.1)
    time.sleep(0.2)
    with open(log) as f:
        text = f.read()
    b.py("bpy.app.debug_value = 0")
    return text.strip()

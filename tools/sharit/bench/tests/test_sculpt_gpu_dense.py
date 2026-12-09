"""The dense-mesh brushes and filters on the GPU (`dense.patch`, 11-23; first built 12-05).

Each case runs twice on a copy of the same dense mesh, from the same start: once with everything
on the CPU (Blender's own code: the dev switch `gpu_sculpt_off_`) and once with the GPU allowed.
What the case changes (the positions, the mask or the face sets) must agree (within 1e-4, or within
twice what Blender's own two CPU runs differ by: its threaded filters aren't the same twice), and
the GPU run must
have done the work on the GPU (`sculpt_timing.log`: its dabs or filter steps), so a case that
silently stays on the CPU fails. As the iPad's checker (`tools/check_body.py`) does it, here on
the Mac bench.

The mesh: an icosphere of 655,362 vertices (subdivisions 9: Blender counts the icosahedron as 1),
the protocol's `dense:9`; the brush's radius 1.2 on its radius 1.2. The GPU takes a dab or a filter only
past its size gates (`GPU_MIN_VERTS*`, 10,000 to 400,000 vertices), so a smaller mesh stays on the
CPU, as it should.
Blender's own behaviour of each tool is the CPU run's: the GPU must give the same."""

import os
import time


TOL = 1e-4

_SETUP = r'''
import bpy, math, numpy as np, os, builtins
from mathutils import Vector, Euler
from bpy_extras import view3d_utils
ctx = bpy.context
_w = ctx.window
_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)
ov = dict(window=_w, area=_a, region=[r for r in _a.regions if r.type == 'WINDOW'][0])
rv3d = _a.spaces.active.region_3d

def dense_mesh():
    if bpy.data.objects.get("GpuDense") is None:
        with ctx.temp_override(**ov):
            if ctx.object is not None and ctx.object.mode != 'OBJECT':
                bpy.ops.object.mode_set(mode='OBJECT')
            for o in list(ctx.scene.objects):
                o.hide_set(True)
            bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=9, radius=1.2)
        ctx.view_layer.objects.active.name = "GpuDense"
    o = bpy.data.objects["GpuDense"]
    o.data.use_mirror_x = o.data.use_mirror_y = o.data.use_mirror_z = False
    return o

def copy_of(obj):
    c = obj.copy(); c.data = obj.data.copy(); ctx.scene.collection.objects.link(c)
    for o in ctx.view_layer.objects:
        o.select_set(False)
    obj.hide_set(True)
    c.hide_set(False); c.select_set(True); ctx.view_layer.objects.active = c
    return c

def mode(m):
    with ctx.temp_override(**ov):
        if ctx.object.mode != m:
            bpy.ops.object.mode_set(mode=m)

def paths(obj, n=2, dabs=8, spread=0.5):
    base = Euler((math.radians(65), 0, math.radians(30))).to_quaternion()
    rv3d.view_perspective = 'PERSP'; rv3d.view_location = (0, 0, 0); rv3d.view_distance = 5.0
    rv3d.view_rotation = base
    with ctx.temp_override(**ov):
        bpy.ops.wm.redraw_timer(type='DRAW_WIN_SWAP', iterations=1)
    deps = ctx.evaluated_depsgraph_get()
    eye, u, v = (base @ Vector(x) for x in ((0, 0, 1), (1, 0, 0), (0, 1, 0)))
    out = []
    for s in range(n):
        row = -0.25 + 0.5 * s / max(n - 1, 1); elems = []
        for k in range(dabs):
            d = (eye + u * (-spread + 2 * spread * k / (dabs - 1)) + v * row).normalized()
            hit, loc, _n, _i = obj.ray_cast(d * 4.0, -d, depsgraph=deps)
            if not hit:
                continue
            m = view3d_utils.location_3d_to_region_2d(ov["region"], rv3d, loc)
            elems.append({"name": "", "location": tuple(loc), "mouse": (m.x, m.y),
                          "mouse_event": (m.x, m.y), "pressure": 1.0, "size": 40.0, "x_tilt": 0.0,
                          "y_tilt": 0.0, "time": k * 0.01, "is_start": k == 0})
        out.append(elems)
    return out

def brush(name, radius=1.2):
    with ctx.temp_override(**ov):
        bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',
            relative_asset_identifier="brushes/essentials_brushes-mesh_sculpt.blend/Brush/%s" % name)
    return sized(ctx.scene.tool_settings.sculpt.brush, radius)

def sized(b, radius):
    ups = ctx.scene.tool_settings.sculpt.unified_paint_settings
    for tgt in (b, ups):
        for attr, val in (("use_locked_size", 'SCENE'), ("unprojected_size", radius * 2),
                          ("unprojected_radius", radius)):
            if hasattr(tgt, attr):
                try:
                    setattr(tgt, attr, val)
                except Exception:
                    pass
    return b

def vdm_brush(radius=1.2):
    """A local copy of Draw with a vector displacement texture (`use_color_as_displacement`): a
    float image whose colour is the offset, as Blender's VDM brushes are made."""
    base = brush("Draw", radius)
    local = bpy.data.brushes.get("ChkVDM")
    if local is None:
        local = base.copy(); local.name = "ChkVDM"; local.asset_mark()
        img = bpy.data.images.new("ChkVDMImg", 128, 128, float_buffer=True)
        y, x = np.mgrid[0:128, 0:128]
        r = np.hypot(x - 64, y - 64) / 64.0
        dome = np.clip(1.0 - r, 0.0, 1.0).astype(np.float32)
        px = np.stack([0.3 * dome * (x - 64) / 64.0, 0.3 * dome * (y - 64) / 64.0, 0.6 * dome,
                       np.ones_like(dome)], axis=-1).astype(np.float32)
        img.pixels.foreach_set(px.ravel())
        tex = bpy.data.textures.new("ChkVDMTex", 'IMAGE'); tex.image = img
        tex.extension = 'CLIP'
        local.texture = tex
        local.texture_slot.map_mode = 'AREA_PLANE'
        local.use_color_as_displacement = True
    with ctx.temp_override(**ov):
        bpy.ops.brush.asset_activate(asset_library_type='LOCAL', relative_asset_identifier="Brush/ChkVDM")
    return sized(ctx.scene.tool_settings.sculpt.brush, radius)

def smooth_mask_brush(radius=1.2):
    """The Mask brush with its tool set to Smooth: what Shift does with the Mask brush
    (`smooth_brush_toggle_on`: `mask_tool = BRUSH_MASK_SMOOTH`). A local copy: the essentials
    brush is linked."""
    base = brush("Mask", radius)
    local = bpy.data.brushes.get("ChkSmoothMask")
    if local is None:
        local = base.copy(); local.name = "ChkSmoothMask"; local.asset_mark()
        local.mask_tool = 'SMOOTH'
    with ctx.temp_override(**ov):
        bpy.ops.brush.asset_activate(asset_library_type='LOCAL',
                                     relative_asset_identifier="Brush/ChkSmoothMask")
    return sized(ctx.scene.tool_settings.sculpt.brush, radius)

def stroke(ps, stroke_mode='NORMAL'):
    with ctx.temp_override(**ov):
        for elems in ps:
            bpy.ops.sculpt.brush_stroke('EXEC_DEFAULT', True, stroke=elems, mode=stroke_mode)

def mesh_filter(kind, strength, iterations=1):
    with ctx.temp_override(**ov):
        bpy.ops.sculpt.mesh_filter('EXEC_DEFAULT', True, type=kind, strength=strength,
                                   iteration_count=iterations)

def face_sets_init(how='NORMALS'):
    with ctx.temp_override(**ov):
        bpy.ops.sculpt.face_sets_init('EXEC_DEFAULT', True, mode=how)

def state(obj):
    """(positions, mask, face sets) of `obj`'s mesh, as arrays."""
    me = obj.evaluated_get(ctx.evaluated_depsgraph_get()).data
    co = np.empty(len(me.vertices) * 3, dtype=np.float32); me.vertices.foreach_get("co", co)
    mask = np.zeros(len(me.vertices), dtype=np.float32)
    if ".sculpt_mask" in me.attributes:
        me.attributes[".sculpt_mask"].data.foreach_get("value", mask)
    fs = np.zeros(len(me.polygons), dtype=np.int32)
    if ".sculpt_face_set" in me.attributes:
        me.attributes[".sculpt_face_set"].data.foreach_get("value", fs)
    return co.reshape(-1, 3), mask, fs

def run(case):
    """The case on a copy of the dense mesh in Sculpt Mode; the copy's state, then it goes."""
    base = dense_mesh()
    start = state(base)
    c = copy_of(base); mode('SCULPT')
    ps = paths(c)
    CASES[case](ps)
    mode('OBJECT')
    out = state(c)
    me = c.data; bpy.data.objects.remove(c); bpy.data.meshes.remove(me)
    return start, out

CASES = {
    "pose": lambda ps: (brush("Pose"), stroke(ps[:1])),
    # (Enhance Details and the VDM brush take the GPU from 200,000 vertices a dab, GPU_MIN_VERTS_LIGHT:
    # a radius of 2.0 here.)
    "enhance details brush": lambda ps: (brush("Smooth", 2.0), stroke(ps, 'INVERT')),
    "smooth mask brush": lambda ps: (brush("Mask"), stroke(ps[:1]), smooth_mask_brush(), stroke(ps)),
    "draw face sets": lambda ps: (brush("Face Set Paint"), stroke(ps)),
    "vector displacement": lambda ps: (vdm_brush(2.0), stroke(ps)),
    "filter sharpen": lambda ps: (brush("Draw"), stroke(ps[:1]), mesh_filter('SHARPEN', 0.5)),
    "filter surface smooth": lambda ps: (brush("Draw"), stroke(ps[:1]), mesh_filter('SURFACE_SMOOTH', 0.5)),
    "filter enhance details": lambda ps: (brush("Draw"), stroke(ps[:1]), mesh_filter('ENHANCE_DETAILS', 0.5)),
    "filter relax": lambda ps: (brush("Draw"), stroke(ps[:1]), mesh_filter('RELAX', 0.5)),
    "filter relax face sets": lambda ps: (brush("Draw"), stroke(ps[:1]), face_sets_init(),
                                          mesh_filter('RELAX_FACE_SETS', 0.5)),
}
'''


def _switch(b, name, on):
    """A dev switch set as the app reads them (`<name><number>`, the largest number wins)."""
    path = os.path.join(b.docs, "%s%d" % (name, int(time.time() * 1000)))
    with open(path, "w") as f:
        f.write("on" if on else "off")


def _switches_read():
    # (The app reads switch files on a directory watch and a 2 s timer.)
    time.sleep(2.5)


def _compare(b, case):
    """CPU run, then GPU run: what differs, what moved, and the GPU's counters."""
    _switch(b, "gpu_sculpt_off_", True)
    _switches_read()
    b.py(_SETUP + "bpy.app.debug_value = 7311\n"
         "builtins._dense_cpu = run(%r)\nresult = 1" % case, timeout=120.0)
    # Blender's own run again: its threaded code isn't always the same twice (Sharpen's filter, the
    # Relax filters), which bounds what the GPU can be held to.
    b.py(_SETUP + "builtins._dense_cpu2 = run(%r)\nresult = 1" % case, timeout=120.0)
    _switch(b, "gpu_sculpt_off_", False)
    _switches_read()
    # (Timing: 7312 writes the totals so far to the log on the app's next turn and counts again;
    # once before the GPU run, once after it, and the line read a turn later.)
    b.py("bpy.app.debug_value = 7312\nresult = 1")
    time.sleep(0.5)
    b.py(_SETUP + "builtins._dense_gpu = run(%r)\nbpy.app.debug_value = 7312\nresult = 1" % case,
         timeout=120.0)
    time.sleep(0.5)
    return b.py(_SETUP + r'''
start, gpu = builtins._dense_gpu
_, cpu = builtins._dense_cpu
_, cpu2 = builtins._dense_cpu2
log = os.path.join(os.path.expanduser("~/Documents"), "sculpt_timing.log")
try:
    line = open(log).read().strip().splitlines()[-1]
except Exception:
    line = ""
counts = {}
for tok in line.split():
    k, _, v = tok.partition("=")
    if k in ("gpu_dabs", "gpu_filters", "gpu_queued") and v.isdigit():
        counts[k] = int(v)
def moved(a, b0):
    return int((np.abs(a - b0).reshape(len(a), -1).max(axis=1) > 1e-6).sum())
result = dict(
    pos=float(np.abs(cpu[0] - gpu[0]).max()), mask=float(np.abs(cpu[1] - gpu[1]).max()),
    pos_cpu=float(np.abs(cpu[0] - cpu2[0]).max()), mask_cpu=float(np.abs(cpu[1] - cpu2[1]).max()),
    fs_cpu=int((cpu[2] != cpu2[2]).sum()),
    fs=int((cpu[2] != gpu[2]).sum()),
    moved_cpu=moved(cpu[0], start[0]), moved_gpu=moved(gpu[0], start[0]),
    masked_cpu=moved(cpu[1], start[1]), masked_gpu=moved(gpu[1], start[1]),
    sets_cpu=int((cpu[2] != start[2]).sum()), sets_gpu=int((gpu[2] != start[2]).sum()),
    line=line[-300:], **counts)
bpy.app.debug_value = 0
''')


def _check(b, case, what, counter):
    r = _compare(b, case)
    print(case, r)
    if what == "positions":
        assert r["moved_cpu"] > 0 and r["moved_gpu"] > 0, ("nothing moved", r)
        assert r["pos"] <= max(TOL, 2.0 * r["pos_cpu"]), (
            "the GPU's positions differ from Blender's by %.2e (Blender's own two runs by %.2e)"
            % (r["pos"], r["pos_cpu"]), r)
    elif what == "spread":
        # (Blender's own two runs aren't the same: the positions are judged step by step from the
        # same inputs instead, `*_from_the_same_positions`.)
        assert r["moved_cpu"] > 0 and r["moved_gpu"] > 0, ("nothing moved", r)
        assert abs(r["moved_cpu"] - r["moved_gpu"]) <= 0.01 * r["moved_cpu"], (
            "the GPU moved %d vertices, Blender %d" % (r["moved_gpu"], r["moved_cpu"]), r)
    elif what == "mask":
        assert r["masked_cpu"] > 0 and r["masked_gpu"] > 0, ("no mask changed", r)
        assert r["mask"] <= max(TOL, 2.0 * r["mask_cpu"]), (
            "the GPU's mask differs from Blender's by %.2e (Blender's own two runs by %.2e)"
            % (r["mask"], r["mask_cpu"]), r)
    elif what == "face sets":
        assert r["sets_cpu"] > 0 and r["sets_gpu"] > 0, ("no face set changed", r)
        assert r["fs"] == 0, ("%d faces' face sets differ from Blender's" % r["fs"], r)
    assert r.get(counter, 0) > 0, ("the GPU did none of it (%s 0): the case stayed on the CPU"
                                   % counter, r)


def test_pose_brush(b):
    _check(b, "pose", "spread", "gpu_dabs")


def test_enhance_details_brush(b):
    """The Smooth brush inverted (Ctrl): Enhance Details."""
    _check(b, "enhance details brush", "positions", "gpu_dabs")


def test_smooth_mask_brush(b):
    """The Mask brush with Shift: Smooth Mask, after a mask stroke."""
    _check(b, "smooth mask brush", "mask", "gpu_dabs")


def test_draw_face_sets_brush(b):
    _check(b, "draw face sets", "face sets", "gpu_dabs")


def test_vector_displacement_brush(b):
    _check(b, "vector displacement", "positions", "gpu_dabs")


def test_mesh_filter_sharpen(b):
    _check(b, "filter sharpen", "spread", "gpu_filters")


def test_mesh_filter_surface_smooth(b):
    _check(b, "filter surface smooth", "positions", "gpu_filters")


def test_mesh_filter_enhance_details(b):
    _check(b, "filter enhance details", "positions", "gpu_filters")


def test_mesh_filter_relax(b):
    _check(b, "filter relax", "positions", "gpu_filters")


def test_mesh_filter_relax_face_sets(b):
    _check(b, "filter relax face sets", "positions", "gpu_filters")


def _verified(b, case, kind):
    """The case with the GPU allowed and the dense path's own check on (`sculpt_verify_`): each
    step the GPU made is made again by Blender's CPU code from the same positions, and the two
    compared (`<kind> gpu vs cpu (mesh): N of M vertices differ, max X` in `sculpt_verify.log`).
    Same inputs, so Blender's run-to-run spread (Pose's origin, Sharpen's threads) doesn't enter.
    Returns the lines' (differ, max)."""
    log = os.path.join(b.docs, "sculpt_verify.log")
    b._remove(log)
    _switch(b, "gpu_sculpt_off_", False)
    _switch(b, "sculpt_verify_", True)
    _switches_read()
    try:
        b.py(_SETUP + "run(%r)\nresult = 1" % case, timeout=180.0)
    finally:
        _switch(b, "sculpt_verify_", False)
        _switches_read()
    lines = []
    if os.path.exists(log):
        with open(log, errors="replace") as f:
            lines = [l for l in f if "%s gpu vs cpu (mesh)" % kind in l]
    out = []
    for l in lines:
        words = l.split()
        out.append((int(words[words.index("differ,") - 4]), float(words[-1])))
    print(case, "verified", out)
    return out


def test_pose_brush_each_dab_as_blenders_from_the_same_positions(b):
    """Pose: Blender's own CPU Pose isn't the same twice (its origin is a threaded sum: 2.7e-2
    apart, measured 12-05), so each GPU dab is held to Blender's dab from the same positions."""
    checked = _verified(b, "pose", "pose")
    assert checked, "no Pose dab was checked: the GPU took none"
    worst = max(m for _, m in checked)
    assert worst <= TOL, "a Pose dab differs from Blender's by %.2e: %r" % (worst, checked)


def test_mesh_filter_sharpen_as_blenders_from_the_same_positions(b):
    checked = _verified(b, "filter sharpen", "sharpen")
    assert checked, "no Sharpen step was checked: the GPU took none"
    worst = max(m for _, m in checked)
    assert worst <= TOL, "a Sharpen step differs from Blender's by %.2e: %r" % (worst, checked)

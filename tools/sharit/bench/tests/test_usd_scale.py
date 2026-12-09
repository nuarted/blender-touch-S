# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""USD at production scale (SHARiT_USD_PLAN.md, phase U6, step 1): import time and memory.

Each scene is made in the app with Pixar's own API (`pxr`, by schema: UsdGeom PointInstancer,
instanceable references, UsdShade materials, payloads), saved as .usdc, and checked on the Mac
with Pixar's `usdchecker` before it is used. Then, in a freshly launched app (so the process's
memory peak is this import's), it is imported with the importer's default options, and the test
reads:

- the import's wall time (`time.perf_counter` around `bpy.ops.wm.usd_import`);
- the process's memory as iPadOS counts it (Mach `task_info(TASK_VM_INFO)`: `phys_footprint`,
  what the system's memory limit judges, and `ledger_phys_footprint_peak`, its highest point),
  before and after;
- what came in (objects, meshes, materials), so a faster import that brings in less is seen.

The numbers are written to `results/usd_scale.json` beside the evidence. A scene with a recorded
number in `usd_scale_baseline.json` (this folder) fails when its import is more than 25% slower
(or 0.25 s, whichever is more: these imports take well under a second on the Mac, where a fixed
share is noise) or its memory grows more than 25% further (or 32 MB), and when what it brings in
changes (decision 39: faster by default; data lost is never quietly accepted).

On the Mac bench the process peak is the app's own launch peak (about 1.9 GB, the same for every
scene), so it is recorded but not judged; the iPad timing script (`usd_scale_ipad.py`) reads it
there, where the app starts much smaller.
"""

import json
import os
import subprocess
import sys
import time

import bench

USDCHECKER = "/usr/bin/usdchecker"
APP_DIR = "~/Documents/usd_bench/scale"
BASELINE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "usd_scale_baseline.json")
RESULTS = os.path.join(bench.RESULTS_DIR, "usd_scale.json")
# How much slower or bigger than the recorded number a scene may be.
MARGIN = 1.25
SECONDS_FLOOR = 0.25
MB_FLOOR = 32.0

# Mach's TASK_VM_INFO, as <mach/task_info.h> lays it out (through `ledger_phys_footprint_peak`).
MEMORY = r'''
import ctypes
_u64 = ctypes.c_uint64
class _VM(ctypes.Structure):
    _fields_ = [("virtual_size", _u64), ("region_count", ctypes.c_int32),
                ("page_size", ctypes.c_int32), ("resident_size", _u64),
                ("resident_size_peak", _u64), ("device", _u64), ("device_peak", _u64),
                ("internal", _u64), ("internal_peak", _u64), ("external", _u64),
                ("external_peak", _u64), ("reusable", _u64), ("reusable_peak", _u64),
                ("purgeable_volatile_pmap", _u64), ("purgeable_volatile_resident", _u64),
                ("purgeable_volatile_virtual", _u64), ("compressed", _u64),
                ("compressed_peak", _u64), ("compressed_lifetime", _u64),
                ("phys_footprint", _u64), ("min_address", _u64), ("max_address", _u64),
                ("ledger_phys_footprint_peak", ctypes.c_int64),
                # (The later revisions' fields: the kernel fills the peak only when the buffer
                # holds its whole revision.)
                ("_rest", ctypes.c_int64 * 64)]
def _memory():
    libc = ctypes.CDLL(None)
    task = ctypes.c_uint.in_dll(libc, "mach_task_self_")
    info = _VM()
    count = ctypes.c_uint(ctypes.sizeof(_VM) // 4)
    kr = libc.task_info(task, 22, ctypes.byref(info), ctypes.byref(count))
    if kr != 0:
        raise RuntimeError("task_info: " + str(kr))
    return {"footprint": info.phys_footprint, "peak": info.ledger_phys_footprint_peak}
'''

# The scenes, written with Pixar's API in the app. Each leaves its file at `path`.
SCENES = {
    # 10,000 instances of one cube through a UsdGeomPointInstancer.
    "point_instances_10k": r'''
from pxr import Usd, UsdGeom, Sdf, Vt, Gf
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
inst = UsdGeom.PointInstancer.Define(stage, "/World/Instancer")
UsdGeom.Cube.Define(stage, "/World/Instancer/Prototypes/Box").GetSizeAttr().Set(0.5)
inst.CreatePrototypesRel().SetTargets([Sdf.Path("/World/Instancer/Prototypes/Box")])
n = 100
inst.CreatePositionsAttr(Vt.Vec3fArray([Gf.Vec3f(i % n, i // n, 0) for i in range(n * n)]))
inst.CreateProtoIndicesAttr(Vt.IntArray([0] * (n * n)))
stage.GetRootLayer().Save()
''',
    # 10,000 Xforms, each an instanceable reference to one mesh (scene-graph instancing).
    "scene_instances_10k": r'''
from pxr import Usd, UsdGeom, Sdf, Gf
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
proto = UsdGeom.Xform.Define(stage, "/Prototypes/Box")
mesh = UsdGeom.Mesh.Define(stage, "/Prototypes/Box/Mesh")
mesh.CreatePointsAttr([(-0.25, -0.25, -0.25), (0.25, -0.25, -0.25), (0.25, 0.25, -0.25),
                       (-0.25, 0.25, -0.25), (-0.25, -0.25, 0.25), (0.25, -0.25, 0.25),
                       (0.25, 0.25, 0.25), (-0.25, 0.25, 0.25)])
mesh.CreateFaceVertexCountsAttr([4] * 6)
mesh.CreateFaceVertexIndicesAttr([0, 3, 2, 1, 4, 5, 6, 7, 0, 1, 5, 4, 1, 2, 6, 5, 2, 3, 7, 6,
                                  3, 0, 4, 7])
stage.GetPrimAtPath("/Prototypes").SetSpecifier(Sdf.SpecifierClass)
n = 100
for i in range(n * n):
    x = UsdGeom.Xform.Define(stage, "/World/Box_%05d" % i)
    x.AddTranslateOp().Set(Gf.Vec3d(i % n, i // n, 0))
    p = x.GetPrim()
    p.GetReferences().AddInternalReference("/Prototypes/Box")
    p.SetInstanceable(True)
stage.GetRootLayer().Save()
''',
    # 1,000 small meshes, each with its own UsdPreviewSurface material.
    "materials_1k": r'''
from pxr import Usd, UsdGeom, UsdShade, Sdf, Gf
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
n = 1000
for i in range(n):
    mesh = UsdGeom.Mesh.Define(stage, "/World/Tile_%04d" % i)
    x, y = i % 40, i // 40
    mesh.CreatePointsAttr([(x, y, 0), (x + 0.9, y, 0), (x + 0.9, y + 0.9, 0), (x, y + 0.9, 0)])
    mesh.CreateFaceVertexCountsAttr([4])
    mesh.CreateFaceVertexIndicesAttr([0, 1, 2, 3])
    mat = UsdShade.Material.Define(stage, "/World/Looks/Mat_%04d" % i)
    sh = UsdShade.Shader.Define(stage, "/World/Looks/Mat_%04d/Surface" % i)
    sh.CreateIdAttr("UsdPreviewSurface")
    sh.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).Set(
        Gf.Vec3f((i % 10) / 10.0, (i // 10 % 10) / 10.0, (i // 100) / 10.0))
    sh.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(0.5)
    mat.CreateSurfaceOutput().ConnectToSource(sh.ConnectableAPI(), "surface")
    UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim()).Bind(mat)
stage.GetRootLayer().Save()
''',
    # One mesh of 1000 x 1000 quads: two million triangles.
    "mesh_2m_triangles": r'''
from pxr import Usd, UsdGeom, Vt, Gf
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
mesh = UsdGeom.Mesh.Define(stage, "/World/Grid")
n = 1000
pts = Vt.Vec3fArray((n + 1) * (n + 1))
for j in range(n + 1):
    for i in range(n + 1):
        pts[j * (n + 1) + i] = Gf.Vec3f(i * 0.01, j * 0.01, 0.0)
idx = Vt.IntArray(n * n * 4)
k = 0
for j in range(n):
    for i in range(n):
        a = j * (n + 1) + i
        idx[k] = a; idx[k + 1] = a + 1; idx[k + 2] = a + n + 2; idx[k + 3] = a + n + 1
        k += 4
mesh.CreatePointsAttr(pts)
mesh.CreateFaceVertexCountsAttr(Vt.IntArray(n * n, 4))
mesh.CreateFaceVertexIndicesAttr(idx)
mesh.CreateSubdivisionSchemeAttr("none")
stage.GetRootLayer().Save()
''',
    # 100 payloads, each its own .usdc file holding 10 meshes.
    "payloads_100": r'''
import os
from pxr import Usd, UsdGeom, Sdf
folder = os.path.splitext(path)[0] + "_parts"
os.makedirs(folder, exist_ok=True)
for p in range(100):
    part = os.path.join(folder, "part_%03d.usdc" % p)
    ps = Usd.Stage.CreateNew(part)
    UsdGeom.SetStageUpAxis(ps, UsdGeom.Tokens.z)
    root = UsdGeom.Xform.Define(ps, "/Part")
    ps.SetDefaultPrim(root.GetPrim())
    for m in range(10):
        mesh = UsdGeom.Mesh.Define(ps, "/Part/Mesh_%02d" % m)
        mesh.CreatePointsAttr([(m, 0, 0), (m + 0.9, 0, 0), (m + 0.9, 0.9, 0), (m, 0.9, 0)])
        mesh.CreateFaceVertexCountsAttr([4])
        mesh.CreateFaceVertexIndicesAttr([0, 1, 2, 3])
    ps.GetRootLayer().Save()
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
for p in range(100):
    x = UsdGeom.Xform.Define(stage, "/World/Part_%03d" % p)
    x.AddTranslateOp().Set((0, p, 0))
    x.GetPrim().GetPayloads().AddPayload(
        os.path.join(os.path.basename(folder), "part_%03d.usdc" % p))
stage.GetRootLayer().Save()
''',
}

IMPORT = MEMORY + r'''
import os, time
_before = _memory()
_t = time.perf_counter()
_r = bpy.ops.wm.usd_import(filepath=os.path.expanduser(%r))
_seconds = time.perf_counter() - _t
_after = _memory()
result = {"op": sorted(_r), "seconds": round(_seconds, 3),
          "footprint_before": _before["footprint"], "footprint_after": _after["footprint"],
          "peak_before": _before["peak"], "peak_after": _after["peak"],
          "objects": len(bpy.data.objects), "meshes": len(bpy.data.meshes),
          "materials": len(bpy.data.materials),
          "polygons": sum(len(m.polygons) for m in bpy.data.meshes)}
'''


def _mac_path(b, name):
    folder = os.path.join(b.docs, "usd_bench", "scale")
    os.makedirs(folder, exist_ok=True)
    return os.path.join(folder, name)


def _check(path):
    run = subprocess.run([USDCHECKER, path], capture_output=True, text=True, timeout=600)
    text = (run.stdout + run.stderr).strip()
    assert run.returncode == 0, "usdchecker failed on %s:\n%s" % (os.path.basename(path), text)


def _make(b, scene):
    """The scene's file, made with Pixar's API in the app (once) and checked by usdchecker."""
    name = scene + ".usdc"
    mac = _mac_path(b, name)
    if not os.path.exists(mac):
        b.py("import os\npath = os.path.expanduser(%r)\n" % (APP_DIR + "/" + name) +
             SCENES[scene] + "\nresult = 0", timeout=600)
        assert os.path.exists(mac), "the app wrote no %s" % name
    _check(mac)
    return APP_DIR + "/" + name


def _measure(b, scene):
    """The scene imported into an empty scene of a freshly launched app; its numbers."""
    app = _make(b, scene)
    b.quit()
    b.launch()
    b.py("bpy.ops.wm.read_homefile(use_empty=True)\nresult = 0", window=False)
    got = b.py(IMPORT % app, timeout=900)
    assert got["op"] == ["FINISHED"], got
    got["scene"] = scene
    got["footprint_grew_mb"] = round((got["footprint_after"] - got["footprint_before"]) / 2**20, 1)
    got["peak_mb"] = round(got["peak_after"] / 2**20, 1)
    _record(got)
    return got


def _record(got):
    os.makedirs(os.path.dirname(RESULTS), exist_ok=True)
    data = {}
    if os.path.exists(RESULTS):
        with open(RESULTS) as f:
            data = json.load(f)
    data[got["scene"]] = got
    with open(RESULTS, "w") as f:
        json.dump(data, f, indent=1, sort_keys=True)


def _gate(got):
    """Against the recorded numbers, when there are any for this scene."""
    if not os.path.exists(BASELINE):
        return
    with open(BASELINE) as f:
        base = json.load(f).get(got["scene"])
    if not base:
        return
    for key in ("objects", "meshes", "materials", "polygons"):
        assert got[key] == base[key], "%s: %s is %r, was %r" % (got["scene"], key, got[key],
                                                                base[key])
    allowed = max(base["seconds"] * MARGIN, base["seconds"] + SECONDS_FLOOR)
    assert got["seconds"] <= allowed, \
        "%s: import took %.2f s, recorded %.2f s" % (got["scene"], got["seconds"], base["seconds"])
    grew = base["footprint_grew_mb"]
    allowed = max(grew * MARGIN, grew + MB_FLOOR)
    assert got["footprint_grew_mb"] <= allowed, \
        "%s: memory grew %.0f MB, recorded %.0f MB" % (got["scene"], got["footprint_grew_mb"], grew)


def test_usd_scale_point_instances_10k(b):
    """10,000 point instances of one cube: imported, timed, its memory read."""
    got = _measure(b, "point_instances_10k")
    assert got["objects"] >= 1, got
    _gate(got)


def test_usd_scale_scene_instances_10k(b):
    """10,000 instanceable references to one mesh: imported, timed, its memory read."""
    got = _measure(b, "scene_instances_10k")
    assert got["objects"] >= 10000, got
    _gate(got)


def test_usd_scale_materials_1k(b):
    """1,000 meshes with 1,000 UsdPreviewSurface materials: all of them come in."""
    got = _measure(b, "materials_1k")
    assert got["materials"] == 1000 and got["meshes"] == 1000, got
    _gate(got)


def test_usd_scale_mesh_2m_triangles(b):
    """One mesh of a million quads: all of them come in."""
    got = _measure(b, "mesh_2m_triangles")
    assert got["polygons"] == 1000000, got
    _gate(got)


def test_usd_scale_payloads_100(b):
    """100 payload files of 10 meshes each: all 1,000 meshes come in."""
    got = _measure(b, "payloads_100")
    assert got["meshes"] == 1000, got
    _gate(got)


def test_usd_scale_the_ipad_script_runs(b):
    """The iPad timing script (`usd_scale_ipad_make.py`), run in the app as its script runner runs
    it: every scene imported, its numbers in `Documents/usd_scale_ipad.json`."""
    here = os.path.dirname(os.path.abspath(__file__))
    script = os.path.join(b.docs, "usd_scale_ipad_check.py")
    run = subprocess.run([sys.executable, os.path.join(os.path.dirname(here),
                                                       "usd_scale_ipad_make.py"), script],
                         capture_output=True, text=True, timeout=60)
    assert run.returncode == 0, run.stdout + run.stderr
    out = os.path.join(b.docs, "usd_scale_ipad.json")
    if os.path.exists(out):
        os.remove(out)
    b.quit()
    b.launch()
    with open(script) as f:
        code = f.read()
    b.py(code + "\nresult = 0", timeout=1200, window=False)
    with open(out) as f:
        got = json.load(f)
    scenes = [k for k in got if not k.startswith("_")]
    assert sorted(scenes) == sorted(SCENES), scenes
    for name in scenes:
        assert got[name]["op"] == ["FINISHED"], (name, got[name])
    assert got["materials_1k"]["materials"] == 1000, got["materials_1k"]
    assert got["mesh_2m_triangles"]["polygons"] == 1000000, got["mesh_2m_triangles"]


# ---- U6: the importer's Instances mode (Automatic / Objects / Points) ---------------------

# `count` instances of one box under /World, each turned and scaled its own way; with
# `animated`, the first one's translate is time-sampled (frames 1 and 10).
INSTANCES = r'''
from pxr import Usd, UsdGeom, Sdf, Gf
stage = Usd.Stage.CreateNew(path)
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
UsdGeom.SetStageMetersPerUnit(stage, 1.0)
world = UsdGeom.Xform.Define(stage, "/World")
stage.SetDefaultPrim(world.GetPrim())
UsdGeom.Xform.Define(stage, "/Prototypes/Box")
UsdGeom.Cube.Define(stage, "/Prototypes/Box/Cube").GetSizeAttr().Set(0.5)
stage.GetPrimAtPath("/Prototypes").SetSpecifier(Sdf.SpecifierClass)
for i in range(count):
    x = UsdGeom.Xform.Define(stage, "/World/Box_%05d" % i)
    t = x.AddTranslateOp()
    if animated and i == 0:
        t.Set(Gf.Vec3d(0, 0, 0), 1)
        t.Set(Gf.Vec3d(0, 0, 5), 10)
    else:
        t.Set(Gf.Vec3d(i % 40, i // 40, 0))
    x.AddRotateXYZOp().Set(Gf.Vec3f(0, 0, (i * 7) % 360))
    x.AddScaleOp().Set(Gf.Vec3f(1.0 + (i % 3) * 0.25))
    p = x.GetPrim()
    p.GetReferences().AddInternalReference("/Prototypes/Box")
    p.SetInstanceable(True)
stage.GetRootLayer().Save()
'''

# Each object's world matrix by name (rounded), and the points groups.
SCENE_STATE = r'''
_d = bpy.context.evaluated_depsgraph_get()
result = {"empties": {o.name: [round(v, 3) for r in o.matrix_world for v in r]
                      for o in bpy.data.objects if o.type == 'EMPTY' and o.instance_collection},
          "groups": [[o.name, len(o.data.points)] for o in bpy.data.objects
                     if o.type == 'POINTCLOUD' and "usd_instance_names" in o],
          "objects": len(bpy.data.objects)}
'''


def _instances_file(b, name, count, animated=False):
    mac = _mac_path(b, name)
    if os.path.exists(mac):
        os.remove(mac)
    b.py("import os\npath = os.path.expanduser(%r)\ncount = %d\nanimated = %r\n"
         % (APP_DIR + "/" + name, count, animated) + INSTANCES + "\nresult = 0", timeout=600)
    _check(mac)
    return APP_DIR + "/" + name


def _import_mode(b, app, mode):
    b.py("bpy.ops.wm.read_homefile(use_empty=True)\nresult = 0", window=False)
    got = b.py(MEMORY + "import os\n_m = _memory()['footprint']\n"
               "_r = bpy.ops.wm.usd_import(filepath=os.path.expanduser(%r), instances_mode=%r)\n"
               "_g = _memory()['footprint'] - _m\n" % (app, mode) + SCENE_STATE +
               "result['op'] = sorted(_r)\nresult['grew_mb'] = round(_g / 2**20, 1)",
               timeout=900)
    assert got["op"] == ["FINISHED"], got
    return got


def test_usd_scale_instances_modes_on_10k(b):
    """The 10k instanceable references in each mode: Objects as before (10,000 empties, the
    recorded memory), Points and Automatic one group of 10,000 points and no empties, in a
    tenth of the memory or less."""
    app = _make(b, "scene_instances_10k")
    b.quit()
    b.launch()
    objects = _import_mode(b, app, "OBJECTS")
    assert len(objects["empties"]) == 10000 and objects["groups"] == [], \
        (len(objects["empties"]), objects["groups"])
    for mode in ("POINTS", "AUTOMATIC"):
        b.quit()
        b.launch()
        got = _import_mode(b, app, mode)
        assert got["empties"] == {} and len(got["groups"]) == 1, (mode, got["groups"])
        assert got["groups"][0][1] == 10000, (mode, got["groups"])
        assert got["grew_mb"] <= max(objects["grew_mb"] / 10.0, MB_FLOOR), \
            (mode, got["grew_mb"], objects["grew_mb"])
        _record({"scene": "instances_10k_" + mode.lower(), "grew_mb": got["grew_mb"],
                 "objects": got["objects"], "objects_mode_grew_mb": objects["grew_mb"],
                 "objects_mode_objects": objects["objects"]})


def test_usd_scale_one_animated_instance_keeps_its_group_as_objects(b):
    """1,200 instances, the first animated: Automatic keeps all 1,200 as objects (nothing of
    the group lost); Points makes the other 1,199 points and keeps the animated one an object."""
    app = _instances_file(b, "instances_1200_animated.usda", 1200, animated=True)
    got = _import_mode(b, app, "AUTOMATIC")
    assert len(got["empties"]) == 1200 and got["groups"] == [], \
        (len(got["empties"]), got["groups"])
    got = _import_mode(b, app, "POINTS")
    assert list(got["empties"]) == ["Box_00000"], list(got["empties"])[:5]
    assert [g[1] for g in got["groups"]] == [1199], got["groups"]


def test_usd_scale_make_usd_instances_real_gives_the_objects_back(b):
    """50 turned and scaled instances as points, then Make USD Instances Real: the same 50
    empties, by name and world matrix, as an import as objects."""
    app = _instances_file(b, "instances_50.usda", 50)
    want = _import_mode(b, app, "OBJECTS")["empties"]
    got = _import_mode(b, app, "POINTS")
    assert got["empties"] == {} and [g[1] for g in got["groups"]] == [50], got["groups"]
    b.py("_g = [o for o in bpy.data.objects if o.type == 'POINTCLOUD']\n"
         "for o in bpy.data.objects:\n"
         "    o.select_set(False)\n"
         "_g[0].select_set(True)\n"
         "bpy.context.view_layer.objects.active = _g[0]\n"
         "result = sorted(bpy.ops.wm.usd_instances_make_real())")
    after = b.py(SCENE_STATE)
    assert after["groups"] == [], after["groups"]
    assert sorted(after["empties"]) == sorted(want), (sorted(after["empties"])[:3],
                                                      sorted(want)[:3])
    off = [n for n in want if max(abs(a - c) for a, c in zip(after["empties"][n], want[n])) > 1e-3]
    assert not off, "world matrices differ for %s" % off[:5]


def test_usd_scale_export_of_a_points_group(b):
    """A points group exported: written as one PointInstancer of the prototype with all its
    instances (the round trip's change, decision 39), and usdchecker passes it."""
    app = _instances_file(b, "instances_50.usda", 50)
    _import_mode(b, app, "POINTS")
    out = _mac_path(b, "points_group_export.usda")
    if os.path.exists(out):
        os.remove(out)
    got = b.py("import os\n_r = bpy.ops.wm.usd_export(filepath=os.path.expanduser(%r), "
               "use_instancing=True)\nresult = sorted(_r)" % (APP_DIR + "/points_group_export.usda"))
    assert got == ["FINISHED"], got
    _check(out)
    text = subprocess.run(["/usr/bin/usdcat", out], capture_output=True, text=True,
                          timeout=60).stdout
    import re
    instancers = re.findall(r'def PointInstancer "([^"]+)"', text)
    assert len(instancers) == 1, (instancers, text[:1500])
    positions = re.search(r"point3f\[\] positions = \[([^\]]*)\]", text)
    assert positions and positions.group(1).count("(") == 50, text[:1500]

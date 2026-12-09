# -=S=- Python's compiled modules on the iPad (GitHub issue 2, "Error importing numpy").
# For the app's script runner: copy into Documents/run/ on the iPad of a packaged (TestFlight-style)
# build; the runner runs it with bpy and leaves its log beside it. Each step prints "ok" or the
# error, and all results go to Documents/python_frameworks_ipad.json.
import bpy, json, os, platform, sys, time, traceback

_docs = os.path.expanduser("~/Documents")
_dir = os.path.join(_docs, "python_frameworks")
os.makedirs(_dir, exist_ok=True)
_out = os.path.join(_docs, "python_frameworks_ipad.json")
_results = {"_device": platform.machine(), "_when": time.strftime("%Y-%m-%d %H:%M:%S"),
            "_platform": sys.platform, "_executable": sys.executable}


def _step(name, fn):
    try:
        got = fn()
        _results[name] = ["ok", got]
    except BaseException:
        _results[name] = ["FAILED", traceback.format_exc(limit=6)]
    print(name + ":", _results[name][0], _results[name][1])
    with open(_out, "w") as f:
        json.dump(_results, f, indent=1, sort_keys=True)


def _loaders():
    from importlib import _bootstrap_external as be
    return [l.__name__ for l, _ in be._get_supported_file_loaders()]


def _numpy():
    import numpy
    return [numpy.__version__, int(numpy.arange(10).sum()),
            type(numpy._core._multiarray_umath.__loader__).__name__,
            numpy._core._multiarray_umath.__file__]


def _usd():
    from pxr import Usd, UsdGeom
    s = Usd.Stage.CreateInMemory()
    UsdGeom.Mesh.Define(s, "/M")
    return [Usd.GetVersion(), str(s.GetPrimAtPath("/M").GetTypeName())]


def _oiio():
    import OpenImageIO as oiio
    return [oiio.VERSION_STRING, oiio.__file__]


def _openexr():
    import OpenEXR
    return [getattr(OpenEXR, "__version__", "?"), OpenEXR.__file__]


def _otio():
    import opentimelineio as otio
    t = otio.schema.Timeline(name="t")
    return [otio.__version__, t.name]


def _window():
    # A fresh override for each block: after a file load the old window's context fails the
    # operators' poll on the device, so the scene is cleared by hand instead of reloaded.
    return bpy.context.temp_override(window=bpy.context.window_manager.windows[0])


def _clear():
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o)
    for m in list(bpy.data.meshes):
        bpy.data.meshes.remove(m)


def _roundtrip(ext, export, imp, **kw):
    def run():
        path = os.path.join(_dir, "cube." + ext)
        with _window():
            _clear()
            bpy.ops.mesh.primitive_cube_add(size=2)
            r1 = export(filepath=path, **kw)
        _clear()
        with _window():
            r2 = imp(filepath=path)
        meshes = [o for o in bpy.data.objects if o.type == "MESH"]
        return [sorted(r1), sorted(r2), os.path.getsize(path), len(meshes),
                len(meshes[0].data.vertices) if meshes else 0]
    return run


_step("loaders", _loaders)
_step("numpy", _numpy)
_step("pxr.Usd", _usd)
_step("OpenImageIO", _oiio)
_step("OpenEXR", _openexr)
_step("opentimelineio", _otio)
_step("fbx cube", _roundtrip("fbx", bpy.ops.export_scene.fbx, bpy.ops.import_scene.fbx))
_step("gltf cube", _roundtrip("glb", bpy.ops.export_scene.gltf, bpy.ops.import_scene.gltf,
                              export_format="GLB"))
_clear()
print("done:", _out)

# -=S=- FBX and glTF on the iPad, Draco and meshopt included (the bench's test_fbx_gltf.py and
# test_gltf_compression.py, for a packaged build). For the app's script runner: copy into
# Documents/run/ on the iPad; the runner runs it with bpy and leaves its log beside it. Each step
# prints "ok" or the error; all results go to Documents/gltf_ipad.json.
import bpy, json, os, platform, struct, sys, time, traceback

_docs = os.path.expanduser("~/Documents")
_dir = os.path.join(_docs, "gltf_ipad")
os.makedirs(_dir, exist_ok=True)
_out = os.path.join(_docs, "gltf_ipad.json")
_results = {"_device": platform.machine(), "_when": time.strftime("%Y-%m-%d %H:%M:%S"),
            "_binary": bpy.app.binary_path}


def _step(name, fn):
    try:
        # A fresh window override per step; no step reloads the file (the device fails the
        # operators' poll after a file load inside an override), scenes are cleared by hand.
        with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):
            got = fn()
        _results[name] = ["ok", got]
    except BaseException:
        _results[name] = ["FAILED", traceback.format_exc(limit=6)]
    print(name + ":", _results[name][0], _results[name][1])
    with open(_out, "w") as f:
        json.dump(_results, f, indent=1, sort_keys=True)


def _clear():
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o)
    for m in list(bpy.data.meshes):
        bpy.data.meshes.remove(m)


def _meshes():
    obs = [o for o in bpy.data.objects if o.type == "MESH"]
    return [len(obs), len(obs[0].data.vertices) if obs else 0,
            len(obs[0].data.polygons) if obs else 0,
            [round(v, 3) for v in obs[0].dimensions] if obs else None]


def _libraries():
    import io_scene_gltf2 as g
    from io_scene_gltf2.io.com import library as lib
    return {"draco": g.is_draco_available(), "meshopt": g.is_meshopt_available(),
            "draco_path": str(lib.dll_path("bf_intern_draco_bridge", "Draco")),
            "meshopt_path": str(lib.dll_path("bf_intern_meshopt_bridge", "MeshOptimizer"))}


def _cube_scene():
    _clear()
    bpy.ops.mesh.primitive_plane_add(size=2, location=(5, 0, 0))
    bpy.ops.mesh.primitive_cube_add(size=2)
    bpy.ops.object.select_all(action="DESELECT")
    bpy.data.objects["Cube"].select_set(True)
    bpy.context.view_layer.objects.active = bpy.data.objects["Cube"]


def _fbx():
    _cube_scene()
    path = os.path.join(_dir, "cube.fbx")
    r1 = bpy.ops.export_scene.fbx(filepath=path, use_selection=True)
    _clear()
    r2 = bpy.ops.import_scene.fbx(filepath=path, global_scale=2.0)
    return [sorted(r1), sorted(r2)] + _meshes() + ["want 1, 8, 6, [4, 4, 4]"]


def _gltf(fmt, name):
    def run():
        _cube_scene()
        path = os.path.join(_dir, name)
        r1 = bpy.ops.export_scene.gltf(filepath=path, export_format=fmt, use_selection=True,
                                       export_normals=False, export_texcoords=False)
        _clear()
        r2 = bpy.ops.import_scene.gltf(filepath=path, merge_vertices=True)
        return [sorted(r1), sorted(r2)] + _meshes() + ["want 1, 8, 12, [2, 2, 2]"]
    return run


def _compressed(option, ext_default):
    def run():
        _clear()
        bpy.ops.mesh.primitive_uv_sphere_add(radius=1.0)
        m = bpy.context.view_layer.objects.active.data
        tris = sum(len(p.vertices) - 2 for p in m.polygons)
        path = os.path.join(_dir, option + ".glb")
        r1 = bpy.ops.export_scene.gltf(filepath=path, export_format="GLB", **{option: True})
        with open(path, "rb") as f:
            f.read(12)
            n, _t = struct.unpack("<II", f.read(8))
            js = json.loads(f.read(n))
        ext = ext_default()
        _clear()
        r2 = bpy.ops.import_scene.gltf(filepath=path)
        obs = [o for o in bpy.data.objects if o.type == "MESH"]
        got = obs[0].data if obs else None
        return {"export": sorted(r1), "import": sorted(r2), "extension": ext,
                "used": ext in js.get("extensionsUsed", []),
                "required": ext in js.get("extensionsRequired", []),
                "triangles_kept": got is not None and
                sum(len(p.vertices) - 2 for p in got.polygons) == tris,
                "dimensions": [round(v, 2) for v in obs[0].dimensions] if obs else None,
                "bytes": os.path.getsize(path)}
    return run


def _meshopt_ext():
    return bpy.ops.export_scene.gltf.get_rna_type().properties["export_meshopt_extension"].default


_step("libraries", _libraries)
_step("fbx cube", _fbx)
_step("glb cube", _gltf("GLB", "cube.glb"))
_step("gltf+bin cube", _gltf("GLTF_SEPARATE", "cube.gltf"))
_step("draco sphere", _compressed("export_draco_mesh_compression_enable",
                                  lambda: "KHR_draco_mesh_compression"))
_step("meshopt sphere", _compressed("export_meshopt_compression_enable", _meshopt_ext))
print("done:", _out)

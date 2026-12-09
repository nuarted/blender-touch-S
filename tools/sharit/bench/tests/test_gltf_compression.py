# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""glTF's compressed meshes (Draco and meshopt) both ways.

The glTF add-on compresses and decompresses with two small libraries it loads by name through
ctypes (`io_scene_gltf2/io/com/library.py`, `dll_path`): `libbf_intern_draco_bridge` (over
libdraco) and `libbf_intern_meshopt_bridge` (over libmeshoptimizer). The iPad build did not
install the Draco bridge at all, and the App Store packaging keeps libraries only as frameworks
(`Frameworks/lib<name>.framework/lib<name>`), so -=S=-'s `dll_path` looks there first.

Each test exports a UV sphere with our own exporter, checks in the .glb's JSON that the mesh is
really compressed (the extension is used and required), and imports it back: the same number of
triangles, the same size.
"""

import bench  # noqa: F401  (the bench's fixtures)

_SPHERE = (
    "import bpy, os, json, struct, tempfile\n"
    "for _o in list(bpy.data.objects):\n"
    "    bpy.data.objects.remove(_o)\n"
    "for _m in list(bpy.data.meshes):\n"
    "    bpy.data.meshes.remove(_m)\n"
    "bpy.ops.mesh.primitive_uv_sphere_add(radius=1.0)\n"
    "_m = bpy.context.view_layer.objects.active.data\n"
    "_tris = sum(len(p.vertices) - 2 for p in _m.polygons)\n"
    "_path = os.path.join(tempfile.mkdtemp(prefix='sharit_gltf_'), 'sphere.glb')\n"
)

_BACK = (
    "with open(_path, 'rb') as _f:\n"
    "    _f.read(12); _n, _t = struct.unpack('<II', _f.read(8)); _js = json.loads(_f.read(_n))\n"
    "for _o in list(bpy.data.objects):\n"
    "    bpy.data.objects.remove(_o)\n"
    "for _m in list(bpy.data.meshes):\n"
    "    bpy.data.meshes.remove(_m)\n"
    "_ri = bpy.ops.import_scene.gltf(filepath=_path)\n"
    "_ob = [o for o in bpy.data.objects if o.type == 'MESH']\n"
    "_got = _ob[0].data if _ob else None\n"
    "result = [sorted(_re), sorted(_ri), _ext in _js.get('extensionsUsed', []),\n"
    "          _ext in _js.get('extensionsRequired', []), len(_ob),\n"
    "          _got is not None and sum(len(p.vertices) - 2 for p in _got.polygons) == _tris,\n"
    "          [round(v, 2) for v in _ob[0].dimensions] if _ob else None]\n"
)


def test_gltf_draco_compressed_both_ways(b):
    """Export with Draco mesh compression: the .glb uses and requires KHR_draco_mesh_compression;
    imported back, the sphere has all its triangles and its size."""
    got = b.py(
        _SPHERE +
        "import io_scene_gltf2\n"
        "assert io_scene_gltf2.is_draco_available(), 'Draco library not found'\n"
        "_re = bpy.ops.export_scene.gltf(filepath=_path, export_format='GLB',\n"
        "                                export_draco_mesh_compression_enable=True)\n"
        "_ext = 'KHR_draco_mesh_compression'\n" + _BACK)
    assert got == [["FINISHED"], ["FINISHED"], True, True, 1, True, [2.0, 2.0, 2.0]], got


def test_gltf_meshopt_compressed_both_ways(b):
    """Export with meshopt compression: the .glb uses and requires the meshopt extension;
    imported back, the sphere has all its triangles and its size."""
    got = b.py(
        _SPHERE +
        "import io_scene_gltf2\n"
        "assert io_scene_gltf2.is_meshopt_available(), 'meshopt library not found'\n"
        "_re = bpy.ops.export_scene.gltf(filepath=_path, export_format='GLB',\n"
        "                                export_meshopt_compression_enable=True)\n"
        "_s = bpy.ops.export_scene.gltf.get_rna_type().properties['export_meshopt_extension']\n"
        "_ext = _s.default\n" + _BACK)
    assert got == [["FINISHED"], ["FINISHED"], True, True, 1, True, [2.0, 2.0, 2.0]], got


def test_gltf_compression_library_found_as_a_framework(b):
    """The add-on's lookup takes `Frameworks/lib<name>.framework/lib<name>` beside the app's
    binary when it is there (the App Store build) and nothing when it is not."""
    got = b.py(
        "import os, tempfile\n"
        "from io_scene_gltf2.io.com import library as _l\n"
        "_app = tempfile.mkdtemp(prefix='sharit_app_')\n"
        "_none = _l.framework_path('bf_intern_draco_bridge', _app)\n"
        "_fw = os.path.join(_app, 'Frameworks', 'libbf_intern_draco_bridge.framework')\n"
        "os.makedirs(_fw)\n"
        "open(os.path.join(_fw, 'libbf_intern_draco_bridge'), 'wb').close()\n"
        "_p = _l.framework_path('bf_intern_draco_bridge', _app)\n"
        "result = [_none, str(_p) == os.path.join(_fw, 'libbf_intern_draco_bridge'),\n"
        "          _l.framework_path('bf_intern_meshopt_bridge', _app)]")
    assert got == [None, True, None], got

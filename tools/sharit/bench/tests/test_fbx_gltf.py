# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""FBX and glTF, the bundled add-ons testers reach for first: the cube out and back.

Two objects in the scene, the cube selected and a plane not; each export has "Selection Only"
set by script, so only the cube goes out (an option that holds). Each import sets an option of
its own: FBX's Scale 2 (the cube comes back 4 m wide); glTF is exported without normals and
UVs and imported with Merge Vertices, so the cube's 24 split corners come back as its 8 vertices
(glTF keeps triangles: 12 faces). Both add-ons import numpy, so they also show that
Python's compiled modules load. Files go to a temporary folder in the app's sandbox.
"""

import bench  # noqa: F401  (the bench's fixtures)

_SCENE = (
    "import bpy, os, tempfile\n"
    "for _o in list(bpy.data.objects):\n"
    "    bpy.data.objects.remove(_o)\n"
    "for _m in list(bpy.data.meshes):\n"
    "    bpy.data.meshes.remove(_m)\n"
    "bpy.ops.mesh.primitive_plane_add(size=2, location=(5, 0, 0))\n"
    "bpy.ops.mesh.primitive_cube_add(size=2)\n"
    "bpy.ops.object.select_all(action='DESELECT')\n"
    "bpy.data.objects['Cube'].select_set(True)\n"
    "bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
    "_dir = tempfile.mkdtemp(prefix='sharit_io_')\n"
)

_BACK = (
    "for _o in list(bpy.data.objects):\n"
    "    bpy.data.objects.remove(_o)\n"
    "for _m in list(bpy.data.meshes):\n"
    "    bpy.data.meshes.remove(_m)\n"
    "_ri = {imp}\n"
    "_ob = [o for o in bpy.data.objects if o.type == 'MESH']\n"
    "result = [sorted(_re), sorted(_ri), sorted(os.listdir(_dir)), len(_ob),\n"
    "          len(_ob[0].data.vertices) if _ob else 0, len(_ob[0].data.polygons) if _ob else 0,\n"
    "          [round(v, 3) for v in _ob[0].dimensions] if _ob else None]\n"
)


def test_fbx_cube_out_and_back(b):
    """FBX: only the selected cube exported; imported back at Scale 2: one mesh, 8 vertices,
    6 faces, 4 m wide."""
    got = b.py(
        _SCENE +
        "_path = os.path.join(_dir, 'cube.fbx')\n"
        "_re = bpy.ops.export_scene.fbx(filepath=_path, use_selection=True)\n" +
        _BACK.format(imp="bpy.ops.import_scene.fbx(filepath=_path, global_scale=2.0)"))
    assert got == [["FINISHED"], ["FINISHED"], ["cube.fbx"], 1, 8, 6, [4.0, 4.0, 4.0]], got


def test_gltf_glb_cube_out_and_back(b):
    """glTF binary (.glb): only the selected cube exported, without normals and UVs; imported
    back with Merge Vertices: one mesh, 8 vertices, 12 triangles, 2 m wide."""
    got = b.py(
        _SCENE +
        "_path = os.path.join(_dir, 'cube.glb')\n"
        "_re = bpy.ops.export_scene.gltf(filepath=_path, export_format='GLB', use_selection=True,\n"
        "                                export_normals=False, export_texcoords=False)\n" +
        _BACK.format(imp="bpy.ops.import_scene.gltf(filepath=_path, merge_vertices=True)"))
    assert got == [["FINISHED"], ["FINISHED"], ["cube.glb"], 1, 8, 12, [2.0, 2.0, 2.0]], got


def test_gltf_separate_cube_out_and_back(b):
    """glTF separate (.gltf + .bin): the same, from two files."""
    got = b.py(
        _SCENE +
        "_path = os.path.join(_dir, 'cube.gltf')\n"
        "_re = bpy.ops.export_scene.gltf(filepath=_path, export_format='GLTF_SEPARATE',\n"
        "                                use_selection=True, export_normals=False,\n"
        "                                export_texcoords=False)\n" +
        _BACK.format(imp="bpy.ops.import_scene.gltf(filepath=_path, merge_vertices=True)"))
    assert got == [["FINISHED"], ["FINISHED"], ["cube.bin", "cube.gltf"], 1, 8, 12,
                   [2.0, 2.0, 2.0]], got

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""USD import and export on Pixar's OpenUSD (SHARiT_USD_PLAN.md, phase U1).

Written from Blender's manual page "Universal Scene Description"
(manual/files/import_export/usd.rst: importing, `bpy.ops.wm.usd_import`, export options,
`bpy.ops.wm.usd_export`) and Pixar's UsdGeom schema (a Mesh prim's `points`,
`faceVertexCounts`, `faceVertexIndices`; the stage's `upAxis` and `metersPerUnit`). Every file a
test reads or writes is checked on the Mac with Pixar's own `usdchecker` (Apple's build in
/usr/bin), so neither the input nor -=S=-'s output can be wrong without the test saying so.

There is no Touch control for USD yet (phase U4 adds the File menu's Import and Export with real
touches); until then these tests run the operators from Python, as the thing under test is the
USD library and Blender's importer and exporter on it, not a control.
"""

import os
import subprocess
import time

import bench
import sculpt_steps as steps

USDCHECKER = "/usr/bin/usdchecker"
USDCAT = "/usr/bin/usdcat"

# A unit cube as a UsdGeom Mesh: 8 points, 6 quads, Z up, metres.
CUBE_USDA = """#usda 1.0
(
    defaultPrim = "World"
    metersPerUnit = 1
    upAxis = "Z"
)

def Xform "World"
{
    def Mesh "Cube"
    {
        int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]
        int[] faceVertexIndices = [0, 1, 3, 2, 2, 3, 7, 6, 6, 7, 5, 4, 4, 5, 1, 0, 2, 6, 4, 0, 7, 3, 1, 5]
        point3f[] points = [(-1, -1, -1), (-1, -1, 1), (-1, 1, -1), (-1, 1, 1), (1, -1, -1), (1, -1, 1), (1, 1, -1), (1, 1, 1)]
        float3[] extent = [(-1, -1, -1), (1, 1, 1)]
        uniform token subdivisionScheme = "none"
    }
}
"""

# Inside the app: its Documents folder's `usd_bench`; on the Mac, the same folder in the app's
# container (the bench's `docs`).
APP_DIR = "~/Documents/usd_bench"


def _mac_dir(b):
    path = os.path.join(b.docs, "usd_bench")
    os.makedirs(path, exist_ok=True)
    return path


def _check(path, arkit=False):
    """Pixar's usdchecker on `path`: returns its output; fails the test on any failed check."""
    args = [USDCHECKER] + (["--arkit"] if arkit else []) + [path]
    run = subprocess.run(args, capture_output=True, text=True, timeout=120)
    text = (run.stdout + run.stderr).strip()
    assert run.returncode == 0, "usdchecker failed on %s:\n%s" % (os.path.basename(path), text)
    return text


def _empty_scene(b):
    b.py("for _o in list(bpy.data.objects):\n"
         "    bpy.data.objects.remove(_o)\n"
         "result = len(bpy.data.objects)")


def test_usd_is_built_in(b):
    """WITH_USD is on and Pixar's library answers: the operators exist and the build says so."""
    got = b.py("result = [bpy.app.build_options.usd,\n"
               "          hasattr(bpy.ops.wm, 'usd_import'), hasattr(bpy.ops.wm, 'usd_export')]")
    assert got == [True, True, True], got


def test_usd_cube_imports_and_exports_clean(b):
    """A .usda cube written here (checked by usdchecker first) is imported, exported again, and
    the exported file passes usdchecker and still holds the same mesh."""
    mac = _mac_dir(b)
    src = os.path.join(mac, "cube_in.usda")
    out = os.path.join(mac, "cube_out.usda")
    for path in (src, out):
        if os.path.exists(path):
            os.remove(path)
    with open(src, "w") as f:
        f.write(CUBE_USDA)
    _check(src)

    _empty_scene(b)
    got = b.py(
        "import os\n"
        "_r = bpy.ops.wm.usd_import(filepath=os.path.expanduser(%r))\n"
        "_m = [o for o in bpy.data.objects if o.type == 'MESH']\n"
        "result = {'op': sorted(_r), 'meshes': [o.name for o in _m],\n"
        "          'verts': [len(o.data.vertices) for o in _m],\n"
        "          'faces': [len(o.data.polygons) for o in _m],\n"
        "          'size': [[round(v, 4) for v in o.dimensions] for o in _m]}"
        % (APP_DIR + "/cube_in.usda"))
    assert got["op"] == ["FINISHED"], got
    assert got["meshes"] == ["Cube"], got
    assert got["verts"] == [8] and got["faces"] == [6], got
    assert got["size"] == [[2.0, 2.0, 2.0]], got

    got = b.py(
        "import os\n"
        "_r = bpy.ops.wm.usd_export(filepath=os.path.expanduser(%r), selected_objects_only=False)\n"
        "result = sorted(_r)" % (APP_DIR + "/cube_out.usda"))
    assert got == ["FINISHED"], got
    assert os.path.exists(out), "the export wrote no file"
    _check(out)

    text = subprocess.run([USDCAT, out], capture_output=True, text=True, timeout=60).stdout
    assert 'upAxis = "Z"' in text, text[:600]
    assert "def Mesh" in text, text[:600]
    assert "int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]" in text, text


# ---- U2: one test per kind of data, both ways ----------------------------------------------
#
# Each test builds the data in Blender, exports it, checks the file with usdchecker and usdcat on
# the Mac, reads it with Pixar's own API (`pxr`, the bindings inside the app) by schema, then
# imports it into an empty scene and reads Blender again. Option names are the operators' own
# (manual: "Import Options", "Export Options"); USD names are Pixar's UsdGeom, UsdLux schemas.

# Pixar's API on a file the app wrote: `stage` is open; the code leaves its answer in `result`.
_STAGE = ("from pxr import Usd, UsdGeom, UsdLux, UsdShade, Sdf, Gf\n"
          "import os\n"
          "stage = Usd.Stage.Open(os.path.expanduser(%r))\n")


def _paths(b, name):
    mac = _mac_dir(b)
    out = os.path.join(mac, name)
    if os.path.exists(out):
        os.remove(out)
    return out, APP_DIR + "/" + name


def _export(b, name, **options):
    """Exports the scene with `options` to `name` in the bench folder; checks the file on the Mac
    (usdchecker, plus `--arkit` for .usdz) and returns (mac path, app path, usdcat text)."""
    out, app = _paths(b, name)
    opts = "".join(", %s=%r" % kv for kv in sorted(options.items()))
    got = b.py("import os\n"
               "_r = bpy.ops.wm.usd_export(filepath=os.path.expanduser(%r)%s)\n"
               "result = sorted(_r)" % (app, opts))
    assert got == ["FINISHED"], got
    assert os.path.exists(out), "the export wrote no file"
    _check(out, arkit=name.endswith(".usdz"))
    text = subprocess.run([USDCAT, out], capture_output=True, text=True, timeout=60)
    assert text.returncode == 0, text.stderr
    return out, app, text.stdout


def _read(b, app, code):
    return b.py(_STAGE % app + code)


def _import(b, app, **options):
    _empty_scene(b)
    for kind in ("meshes", "materials", "cameras", "lights", "curves", "pointclouds",
                 "armatures", "actions", "collections"):
        b.py("for _d in list(bpy.data.%s):\n"
             "    if _d.users == 0 or %r == 'collections':\n"
             "        bpy.data.%s.remove(_d)\n"
             "result = 0" % (kind, kind, kind))
    opts = "".join(", %s=%r" % kv for kv in sorted(options.items()))
    got = b.py("import os\n"
               "_r = bpy.ops.wm.usd_import(filepath=os.path.expanduser(%r)%s)\n"
               "result = sorted(_r)" % (app, opts))
    assert got == ["FINISHED"], got


def test_usd_pixars_python_api_is_in_the_app(b):
    """The app carries Pixar's Python bindings (`pxr`) and they open a stage."""
    got = b.py("from pxr import Usd, UsdGeom\n"
               "_s = Usd.Stage.CreateInMemory()\n"
               "UsdGeom.Mesh.Define(_s, '/M')\n"
               "result = [Usd.GetVersion()[0] >= 0, _s.GetPrimAtPath('/M').GetTypeName()]")
    assert got == [True, "Mesh"], got


def test_usd_mesh_uvs_normals_and_colours_both_ways(b):
    """A cube with its UV map, normals and a per-point colour attribute: USD has primvars:st
    (Rename UV Maps is on by default; an indexed primvar, so read flattened), normals (one per
    face, as the cube is flat-shaded), and the colour as a color4f primvar (manual: USD
    Primvar data types); imported back, the UV map, the colour values and the shape return."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_m = bpy.context.object.data\n"
         "_c = _m.color_attributes.new('Tint', 'FLOAT_COLOR', 'POINT')\n"
         "for _i, _v in enumerate(_c.data):\n"
         "    _v.color = (_i / 8, 0.5, 1 - _i / 8, 1.0)\n"
         "result = len(_m.uv_layers)")
    out, app, text = _export(b, "mesh_data.usda")
    got = _read(b, app,
                "_m = [p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)]\n"
                "_api = UsdGeom.PrimvarsAPI(_m[0])\n"
                "_st = _api.GetPrimvar('st'); _tint = _api.GetPrimvar('Tint')\n"
                "_mesh = UsdGeom.Mesh(_m[0])\n"
                "result = {'meshes': len(_m),\n"
                "  'st': [_st.IsDefined(), str(_st.GetTypeName()), _st.GetInterpolation(),\n"
                "         len(_st.ComputeFlattened())],\n"
                "  'normals': [_mesh.GetNormalsInterpolation(),\n"
                "              len(_mesh.GetNormalsAttr().Get() or [])],\n"
                "  'tint': [str(_tint.GetTypeName()), _tint.GetInterpolation(),\n"
                "           [round(x, 4) for x in _tint.Get()[3]]],\n"
                "  'counts': list(_mesh.GetFaceVertexCountsAttr().Get())}")
    assert got["meshes"] == 1, got
    assert got["st"] == [True, "texCoord2f[]", "faceVarying", 24], got
    assert got["normals"] == ["uniform", 6], got     # a flat cube: one normal per face
    assert got["tint"] == ["color4f[]", "vertex", [0.375, 0.5, 0.625, 1.0]], got
    assert got["counts"] == [4] * 6, got
    assert "texCoord2f[] primvars:st" in text, text[:2000]

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_c = _o.data.color_attributes.get('Tint')\n"
               "result = {'uv': [u.name for u in _o.data.uv_layers],\n"
               "  'tint': None if _c is None else [_c.data_type, _c.domain,\n"
               "          [round(x, 4) for x in _c.data[3].color]],\n"
               "  'size': [round(v, 4) for v in _o.dimensions],\n"
               "  'counts': [len(_o.data.vertices), len(_o.data.polygons)]}")
    assert got["uv"] == ["st"], got
    assert got["tint"] == ["FLOAT_COLOR", "POINT", [0.375, 0.5, 0.625, 1.0]], got
    assert got["size"] == [2.0, 2.0, 2.0] and got["counts"] == [8, 6], got


def test_usd_subdivision_and_creases_both_ways(b):
    """A Catmull-Clark Subdivision Surface modifier exports as subdivisionScheme catmullClark on
    the base mesh (Subdivision "Best Match"), an edge crease as creaseIndices/creaseSharpnesses;
    with "Tessellate" the subdivided mesh is written with scheme none. Imported with the
    Subdivision option, the modifier and the crease come back."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_a = _o.data.attributes.new('crease_edge', 'FLOAT', 'EDGE')\n"
         "_a.data[0].value = 1.0\n"
         "_md = _o.modifiers.new('Subdivision', 'SUBSURF'); _md.levels = 2; _md.render_levels = 2\n"
         "result = list(_o.data.edges[0].vertices)")
    edge = b.py("result = list(bpy.context.object.data.edges[0].vertices)")
    out, app, text = _export(b, "subdiv_match.usda", export_subdivision="BEST_MATCH")
    got = _read(b, app,
                "_m = UsdGeom.Mesh([p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0])\n"
                "result = [_m.GetSubdivisionSchemeAttr().Get(), len(_m.GetPointsAttr().Get()),\n"
                "          list(_m.GetCreaseLengthsAttr().Get() or []),\n"
                "          sorted(_m.GetCreaseIndicesAttr().Get() or []),\n"
                "          len(_m.GetCreaseSharpnessesAttr().Get() or [])]")
    assert got[:3] == ["catmullClark", 8, [2]], got
    assert got[3] == sorted(edge) and got[4] == 1, got

    out2, app2, _ = _export(b, "subdiv_tess.usda", export_subdivision="TESSELLATE")
    got = _read(b, app2,
                "_m = UsdGeom.Mesh([p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0])\n"
                "result = [_m.GetSubdivisionSchemeAttr().Get(), len(_m.GetPointsAttr().Get())]")
    assert got[0] == "none" and got[1] > 8, got

    _import(b, app, import_subdivision=True)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_a = _o.data.attributes.get('crease_edge')\n"
               "_e = [i for i, e in enumerate(_o.data.edges) if sorted(e.vertices) == %r]\n"
               "result = {'mods': [m.type for m in _o.modifiers],\n"
               "          'crease': None if _a is None or not _e else round(_a.data[_e[0]].value, 3),\n"
               "          'verts': len(_o.data.vertices)}" % sorted(edge))
    assert got["mods"] == ["SUBSURF"], got
    assert got["crease"] == 1.0 and got["verts"] == 8, got


def test_usd_camera_both_ways(b):
    """A perspective camera: a UsdGeomCamera whose focalLength is in tenths of a scene unit
    (Pixar's UsdGeomCamera; 50 mm at metersPerUnit 1 is 0.5) and whose clippingRange is the
    camera's clip; imported, the lens and clip come back."""
    _empty_scene(b)
    b.py("bpy.ops.object.camera_add(location=(0, -5, 1))\n"
         "_c = bpy.context.object.data\n"
         "_c.lens = 50; _c.clip_start = 0.25; _c.clip_end = 250\n"
         "result = 0")
    out, app, text = _export(b, "camera.usda")
    got = _read(b, app,
                "_c = [UsdGeom.Camera(p) for p in stage.Traverse() if p.IsA(UsdGeom.Camera)]\n"
                "_r = _c[0].GetClippingRangeAttr().Get()\n"
                "result = [len(_c), _c[0].GetProjectionAttr().Get(),\n"
                "          round(_c[0].GetFocalLengthAttr().Get(), 4), [round(_r[0], 4), round(_r[1], 2)]]")
    assert got == [1, "perspective", 0.5, [0.25, 250.0]], got
    assert "def Camera" in text, text[:2000]

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'CAMERA']\n"
               "result = [len(_o), round(_o[0].data.lens, 3), round(_o[0].data.clip_start, 4),\n"
               "          round(_o[0].data.clip_end, 2), [round(v, 4) for v in _o[0].location]]")
    assert got == [1, 50.0, 0.25, 250.0, [0.0, -5.0, 1.0]], got


def test_usd_lights_both_ways(b):
    """Point, spot, sun and area lights export as UsdLux SphereLight, SphereLight with the
    ShapingAPI, DistantLight and RectLight; imported, each comes back as its own kind."""
    _empty_scene(b)
    b.py("for _n, _t in (('Point', 'POINT'), ('Spot', 'SPOT'), ('Sun', 'SUN'), ('Area', 'AREA')):\n"
         "    _l = bpy.data.lights.new(_n, _t)\n"
         "    _o = bpy.data.objects.new(_n, _l)\n"
         "    bpy.context.scene.collection.objects.link(_o)\n"
         "bpy.data.lights['Spot'].spot_size = 0.8\n"
         "result = 0")
    # The factory world would add a DomeLight (World Dome Light is on by default); not this test's.
    out, app, text = _export(b, "lights.usda", convert_world_material=False)
    got = _read(b, app,
                "result = sorted([p.GetName(), str(p.GetTypeName()),\n"
                "                 p.HasAPI(UsdLux.ShapingAPI)]\n"
                "                for p in stage.Traverse() if p.HasAPI(UsdLux.LightAPI))")
    assert got == [["Area", "RectLight", False], ["Point", "SphereLight", False],
                   ["Spot", "SphereLight", True], ["Sun", "DistantLight", False]], got

    _import(b, app)
    got = b.py("result = sorted([o.name, o.data.type] for o in bpy.data.objects if o.type == 'LIGHT')")
    assert got == [["Area", "AREA"], ["Point", "POINT"], ["Spot", "SPOT"], ["Sun", "SUN"]], got


def test_usd_units_and_up_axis_both_ways(b):
    """Units "Centimeters" sets the stage's metersPerUnit to 0.01 and scales the scene to match;
    Convert Orientation with Y up sets upAxis Y. Imported with Apply Unit Conversion Scale, the
    2 m cube is 2 m again and stands Z up."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2, location=(0, 0, 3))\n"
         "bpy.context.object.scale = (1, 1, 2)\n"
         "result = 0")
    out, app, text = _export(b, "units_cm_yup.usda", convert_scene_units="CENTIMETERS",
                             convert_orientation=True, export_global_forward_selection="NEGATIVE_Z",
                             export_global_up_selection="Y")
    got = _read(b, app,
                "_m = [p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0]\n"
                "_box = UsdGeom.BBoxCache(Usd.TimeCode.Default(), ['default']).ComputeWorldBound(_m)\n"
                "_r = _box.ComputeAlignedRange()\n"
                "result = [UsdGeom.GetStageMetersPerUnit(stage), UsdGeom.GetStageUpAxis(stage),\n"
                "          [round(v, 3) for v in _r.GetSize()], [round(v, 3) for v in _r.GetMidpoint()]]")
    assert got[0] == 0.01 and got[1] == "Y", got
    assert got[2] == [200.0, 400.0, 200.0], got     # Blender's Z (4 m) is USD's Y, in cm
    assert got[3] == [0.0, 300.0, 0.0], got
    assert 'upAxis = "Y"' in text and "metersPerUnit = 0.01" in text, text[:600]

    _import(b, app, apply_unit_conversion_scale=True)
    got = b.py("bpy.context.view_layer.update()\n"
               "_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "import mathutils\n"
               "_w = [_o.matrix_world @ mathutils.Vector(c) for c in _o.bound_box]\n"
               "result = [[round(max(p[i] for p in _w) - min(p[i] for p in _w), 3) for i in range(3)],\n"
               "          [round(sum(p[i] for p in _w) / 8, 3) for i in range(3)]]")
    assert got == [[2.0, 2.0, 4.0], [0.0, 0.0, 3.0]], got


# A Principled BSDF material on a cube; with `texture`, an Image Texture node on Base Color reading
# a 16 x 16 PNG the app writes into the bench folder.
_MATERIAL_SCENE = """
import os
bpy.ops.mesh.primitive_cube_add(size=2)
_o = bpy.context.object
_mat = bpy.data.materials.new('Painted')
_mat.use_nodes = True
_nt = _mat.node_tree
_p = next(n for n in _nt.nodes if n.type == 'BSDF_PRINCIPLED')
_p.inputs['Base Color'].default_value = (0.8, 0.2, 0.1, 1.0)
_p.inputs['Roughness'].default_value = 0.3
_p.inputs['Metallic'].default_value = 0.6
if %(texture)r:
    _img = bpy.data.images.new('checker', 16, 16)
    _img.pixels = [v for i in range(256) for v in ((1, 1, 1, 1) if (i // 16 + i %% 16) %% 2 else (0, 0, 1, 1))]
    _img.filepath_raw = os.path.expanduser(%(png)r)
    _img.file_format = 'PNG'
    _img.save()
    _t = _nt.nodes.new('ShaderNodeTexImage'); _t.image = _img
    _nt.links.new(_t.outputs['Color'], _p.inputs['Base Color'])
_o.data.materials.append(_mat)
result = 0
"""

# The UsdPreviewSurface bound to the first mesh: its inputs, and the UsdUVTexture feeding
# diffuseColor (Pixar's UsdPreviewSurface spec: diffuseColor, roughness, metallic; UsdUVTexture's
# `file`).
_READ_SURFACE = """
_m = [p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0]
_mat, _rel = UsdShade.MaterialBindingAPI(_m).ComputeBoundMaterial()
_surf = None
for _p in Usd.PrimRange(_mat.GetPrim()):
    _s = UsdShade.Shader(_p)
    if _s and _s.GetIdAttr().Get() == 'UsdPreviewSurface':
        _surf = _s
def _value(name):
    _i = _surf.GetInput(name)
    if _i.HasConnectedSource():
        _src = _i.GetConnectedSource()[0]
        _sh = UsdShade.Shader(_src.GetPrim())
        _f = _sh.GetInput('file').Get()
        return [_sh.GetIdAttr().Get(), _f.path if _f else None]
    _v = _i.Get()
    return [round(x, 3) for x in _v] if hasattr(_v, '__len__') else round(_v, 3)
result = {'material': _mat.GetPrim().GetName(), 'surface': _surf is not None,
          'diffuseColor': _value('diffuseColor'), 'roughness': _value('roughness'),
          'metallic': _value('metallic')}
"""


def test_usd_preview_surface_material_both_ways(b):
    """A Principled BSDF exports as a UsdPreviewSurface bound to the mesh (manual: "USD Preview
    Surface Network"), with its Base Color, Roughness and Metallic; imported with "Import USD
    Preview", a Principled BSDF with the same values comes back."""
    _empty_scene(b)
    b.py(_MATERIAL_SCENE % {"texture": False, "png": ""})
    out, app, text = _export(b, "material.usda")
    got = _read(b, app, _READ_SURFACE)
    assert got["material"] == "Painted" and got["surface"], got
    assert got["diffuseColor"] == [0.8, 0.2, 0.1], got
    assert got["roughness"] == 0.3 and got["metallic"] == 0.6, got

    _import(b, app, import_usd_preview=True)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_mat = _o.active_material\n"
               "_p = next(n for n in _mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')\n"
               "result = [_mat.name, [round(v, 3) for v in _p.inputs['Base Color'].default_value[:3]],\n"
               "          round(_p.inputs['Roughness'].default_value, 3),\n"
               "          round(_p.inputs['Metallic'].default_value, 3)]")
    assert got == ["Painted", [0.8, 0.2, 0.1], 0.3, 0.6], got


def test_usd_textured_material_packs_into_a_usdz_both_ways(b):
    """An image texture on Base Color, exported to .usdz (manual: the extension makes the zip,
    "containing the USD and its texture file dependencies"): usdchecker --arkit passes, the zip
    holds the PNG, diffuseColor reads a UsdUVTexture with a path inside the package; imported with
    Import Textures "Packed", the image comes back packed into the file."""
    _empty_scene(b)
    png_mac, png_app = _paths(b, "checker.png")
    b.py(_MATERIAL_SCENE % {"texture": True, "png": png_app})
    assert os.path.exists(png_mac), "the app wrote no PNG"
    out, app, text = _export(b, "textured.usdz")
    listing = subprocess.run(["/usr/bin/usdzip", "--list", "-", out], capture_output=True,
                             text=True, timeout=60)
    names = (listing.stdout + listing.stderr).split()
    assert any(n.endswith(".usdc") or n.endswith(".usda") for n in names), names
    assert any(n.endswith("checker.png") for n in names), names

    got = _read(b, app, _READ_SURFACE)
    assert got["diffuseColor"][0] == "UsdUVTexture", got
    assert got["diffuseColor"][1].endswith("checker.png"), got
    assert not os.path.isabs(got["diffuseColor"][1]), got

    _import(b, app, import_textures_mode="IMPORT_PACK", import_usd_preview=True)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_t = [n for n in _o.active_material.node_tree.nodes if n.type == 'TEX_IMAGE']\n"
               "_i = _t[0].image if _t else None\n"
               "result = None if _i is None else [_i.packed_file is not None, list(_i.size),\n"
               "          [round(v, 3) for v in _i.pixels[:4]]]")
    assert got is not None, "no image texture after import"
    assert got[0] is True and got[1] == [16, 16], got


def test_usd_curves_both_ways(b):
    """A Curves object of two poly curves of four points each exports as a UsdGeomBasisCurves of
    type linear with curveVertexCounts [4, 4]; imported, two curves of four points come back."""
    _empty_scene(b)
    b.py("_c = bpy.data.hair_curves.new('Strands')\n"
         "_c.add_curves([4, 4])\n"
         "_c.set_types(type='POLY')\n"
         "for _i, _p in enumerate(_c.points):\n"
         "    _p.position = (_i // 4, 0, _i % 4)\n"
         "_o = bpy.data.objects.new('Strands', _c)\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "result = [len(_c.curves), len(_c.points)]")
    out, app, text = _export(b, "curves.usda")
    got = _read(b, app,
                "_c = [UsdGeom.BasisCurves(p) for p in stage.Traverse() if p.IsA(UsdGeom.BasisCurves)]\n"
                "result = [len(_c), _c[0].GetTypeAttr().Get(),\n"
                "          list(_c[0].GetCurveVertexCountsAttr().Get()),\n"
                "          [list(p) for p in _c[0].GetPointsAttr().Get()][4:6]]")
    assert got[:3] == [1, "linear", [4, 4]], got
    assert got[3] == [[1.0, 0.0, 0.0], [1.0, 0.0, 1.0]], got

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'CURVES']\n"
               "result = [len(_o)] + ([len(_o[0].data.curves), len(_o[0].data.points),\n"
               "          [round(v, 4) for v in _o[0].data.points[5].position]] if _o else [])")
    assert got == [1, 2, 8, [1.0, 0.0, 1.0]], got


def test_usd_points_both_ways(b):
    """A point cloud of five points with a radius each exports as UsdGeomPoints whose widths are
    the diameters (Pixar's UsdGeomPoints: widths); imported, the five points and radii return."""
    _empty_scene(b)
    b.py("_pc = bpy.data.pointclouds.new('Dots')\n"
         "_pc.resize(5)\n"
         "_r = _pc.attributes.get('radius') or _pc.attributes.new('radius', 'FLOAT', 'POINT')\n"
         "for _i in range(5):\n"
         "    _pc.attributes['position'].data[_i].vector = (_i, 0, 0)\n"
         "    _r.data[_i].value = 0.1 * (_i + 1)\n"
         "_o = bpy.data.objects.new('Dots', _pc)\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "result = len(_pc.points)")
    out, app, text = _export(b, "points.usda")
    got = _read(b, app,
                "_p = [UsdGeom.Points(p) for p in stage.Traverse() if p.IsA(UsdGeom.Points)]\n"
                "result = [len(_p), len(_p[0].GetPointsAttr().Get()),\n"
                "          [round(w, 4) for w in _p[0].GetWidthsAttr().Get()]]")
    assert got == [1, 5, [0.2, 0.4, 0.6, 0.8, 1.0]], got

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'POINTCLOUD']\n"
               "_pc = _o[0].data if _o else None\n"
               "result = None if _pc is None else [len(_pc.points),\n"
               "          [round(_pc.attributes['radius'].data[i].value, 4) for i in range(len(_pc.points))],\n"
               "          [round(v, 4) for v in _pc.attributes['position'].data[4].vector]]")
    assert got == [5, [0.1, 0.2, 0.3, 0.4, 0.5], [4.0, 0.0, 0.0]], got


def test_usd_shape_keys_both_ways(b):
    """A cube with a Basis and a shape key "Up" that lifts one corner exports as a UsdSkel
    BlendShape "Up" holding that offset (manual: Shape Keys "Export shape keys as USD blend
    shapes"); imported with Shape Keys on, the key comes back with the same lifted corner."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_o.shape_key_add(name='Basis')\n"
         "_k = _o.shape_key_add(name='Up')\n"
         "_k.data[7].co.z += 1.5\n"
         "_k.value = 0.5\n"
         "result = list(_o.data.vertices[7].co)")
    out, app, text = _export(b, "shape_keys.usda")
    got = _read(b, app,
                "from pxr import UsdSkel\n"
                "_s = [UsdSkel.BlendShape(p) for p in stage.Traverse() if p.IsA(UsdSkel.BlendShape)]\n"
                "_off = [list(v) for v in _s[0].GetOffsetsAttr().Get()] if _s else []\n"
                "_idx = list(_s[0].GetPointIndicesAttr().Get() or []) if _s else []\n"
                "result = [[p.GetPrim().GetName() for p in _s],\n"
                "          [[round(x, 4) for x in v] for v in _off if any(abs(x) > 1e-6 for x in v)],\n"
                "          _idx]")
    assert got[0] == ["Up"], got
    assert got[1] == [[0.0, 0.0, 1.5]], got

    _import(b, app, import_blendshapes=True)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_ks = _o.data.shape_keys\n"
               "_b = [round(v, 4) for v in _ks.key_blocks[0].data[7].co] if _ks else None\n"
               "_u = [round(v, 4) for v in _ks.key_blocks['Up'].data[7].co] if _ks and 'Up' in _ks.key_blocks else None\n"
               "result = [[k.name for k in _ks.key_blocks] if _ks else [], _b, _u]")
    assert got[0][1:] == ["Up"], got
    assert got[2][2] == round(got[1][2] + 1.5, 4), got


def test_usd_armature_with_animation_both_ways(b):
    """An armature of two bones whose second bone turns 90 degrees between frames 1 and 10 exports
    as a UsdSkel Skeleton with two joints and a SkelAnimation with rotations sampled over the
    frames (Animation on); imported with Armatures on, two bones and the keyed turn come back."""
    _empty_scene(b)
    b.py("import math\n"
         "_a = bpy.data.armatures.new('Rig')\n"
         "_o = bpy.data.objects.new('Rig', _a)\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "bpy.context.view_layer.objects.active = _o\n"
         "bpy.ops.object.mode_set(mode='EDIT')\n"
         "_r = _a.edit_bones.new('Root'); _r.head = (0, 0, 0); _r.tail = (0, 0, 1)\n"
         "_t = _a.edit_bones.new('Tip'); _t.head = (0, 0, 1); _t.tail = (0, 0, 2); _t.parent = _r\n"
         "bpy.ops.object.mode_set(mode='OBJECT')\n"
         "_s = bpy.context.scene; _s.frame_start = 1; _s.frame_end = 10\n"
         "_pb = _o.pose.bones['Tip']; _pb.rotation_mode = 'XYZ'\n"
         "_pb.rotation_euler = (0, 0, 0); _pb.keyframe_insert('rotation_euler', frame=1)\n"
         "_pb.rotation_euler = (math.radians(90), 0, 0); _pb.keyframe_insert('rotation_euler', frame=10)\n"
         "_s.frame_set(1)\n"
         "result = len(_a.bones)")
    out, app, text = _export(b, "armature.usda", export_animation=True)
    got = _read(b, app,
                "from pxr import UsdSkel\n"
                "_sk = [UsdSkel.Skeleton(p) for p in stage.Traverse() if p.IsA(UsdSkel.Skeleton)]\n"
                "_an = [UsdSkel.Animation(p) for p in stage.Traverse() if p.IsA(UsdSkel.Animation)]\n"
                "_rot = _an[0].GetRotationsAttr() if _an else None\n"
                "_times = _rot.GetTimeSamples() if _rot else []\n"
                "def _angle(t):\n"
                "    _q = _rot.Get(t)[list(_an[0].GetJointsAttr().Get()).index(\n"
                "        [j for j in _an[0].GetJointsAttr().Get() if j.endswith('Tip')][0])]\n"
                "    return round(Gf.Rotation(Gf.Quatd(_q)).GetAngle(), 2)\n"
                "result = {'joints': [str(j) for j in _sk[0].GetJointsAttr().Get()] if _sk else [],\n"
                "          'anims': len(_an), 'first': _times[0] if _times else None,\n"
                "          'last': _times[-1] if _times else None,\n"
                "          'turn': [_angle(_times[0]), _angle(_times[-1])] if _times else None,\n"
                "          'range': [stage.GetStartTimeCode(), stage.GetEndTimeCode()]}")
    assert got["joints"] == ["Root", "Root/Tip"], got
    assert got["anims"] == 1 and got["first"] == 1.0 and got["last"] == 10.0, got
    assert got["turn"] == [0.0, 90.0], got
    assert got["range"] == [1.0, 10.0], got

    _import(b, app, import_skeletons=True)
    got = b.py("import math\n"
               "_o = [o for o in bpy.data.objects if o.type == 'ARMATURE']\n"
               "_s = bpy.context.scene\n"
               "def _turn(f):\n"
               "    _s.frame_set(f)\n"
               "    _m = _o[0].pose.bones['Tip'].matrix_basis.to_quaternion()\n"
               "    return round(math.degrees(_m.angle), 2)\n"
               "result = None if not _o else [sorted(b.name for b in _o[0].data.bones),\n"
               "          _o[0].animation_data is not None and _o[0].animation_data.action is not None,\n"
               "          _turn(1), _turn(10)]")
    assert got == [["Root", "Tip"], True, 0.0, 90.0], got


def test_usd_armature_with_a_skinned_mesh_is_valid(b):
    """A cube bound to a two-bone armature by an Armature modifier (manual: Armatures "Export
    Armatures and meshes with Armature Modifiers as USD skeletons and skinned meshes") exports to a
    file usdchecker passes: mesh and skeleton under one SkelRoot, the mesh with joint indices and
    weights; imported, the mesh is bound to an armature again."""
    _empty_scene(b)
    b.py("_a = bpy.data.armatures.new('Rig')\n"
         "_r = bpy.data.objects.new('Rig', _a)\n"
         "bpy.context.scene.collection.objects.link(_r)\n"
         "bpy.context.view_layer.objects.active = _r\n"
         "bpy.ops.object.mode_set(mode='EDIT')\n"
         "_b0 = _a.edit_bones.new('Low'); _b0.head = (0, 0, -1); _b0.tail = (0, 0, 0)\n"
         "_b1 = _a.edit_bones.new('High'); _b1.head = (0, 0, 0); _b1.tail = (0, 0, 1); _b1.parent = _b0\n"
         "bpy.ops.object.mode_set(mode='OBJECT')\n"
         "bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_m = bpy.context.object\n"
         "_lo = _m.vertex_groups.new(name='Low'); _hi = _m.vertex_groups.new(name='High')\n"
         "for _v in _m.data.vertices:\n"
         "    (_hi if _v.co.z > 0 else _lo).add([_v.index], 1.0, 'REPLACE')\n"
         "_md = _m.modifiers.new('Armature', 'ARMATURE'); _md.object = _r\n"
         "result = 0")
    out, app, text = _export(b, "skinned.usda")
    got = _read(b, app,
                "from pxr import UsdSkel\n"
                "_m = [p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0]\n"
                "_sk = [p for p in stage.Traverse() if p.IsA(UsdSkel.Skeleton)][0]\n"
                "_bind = UsdSkel.BindingAPI(_m)\n"
                "_r1 = UsdSkel.Root.Find(_m); _r2 = UsdSkel.Root.Find(_sk)\n"
                "result = [bool(_r1) and _r1.GetPath() == _r2.GetPath(),\n"
                "          str(_bind.GetSkeletonRel().GetTargets()[0]) == str(_sk.GetPath()),\n"
                "          len(_bind.GetJointIndicesPrimvar().Get() or []),\n"
                "          len(_bind.GetJointWeightsPrimvar().Get() or [])]")
    assert got[0] and got[1], got
    assert got[2] == got[3] and got[2] >= 8, got

    _import(b, app, import_skeletons=True)
    got = b.py("_m = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_md = [m for m in _m.modifiers if m.type == 'ARMATURE']\n"
               "result = [bool(_md) and _md[0].object is not None and _md[0].object.type == 'ARMATURE',\n"
               "          sorted(g.name for g in _m.vertex_groups)]")
    assert got == [True, ["High", "Low"]], got


def test_usd_collection_instances_both_ways(b):
    """Two collection instances of one collection, exported with Instancing on (manual: "Scene
    instances ... will be written to USD as references to the original"), are USD instances of
    one prototype; imported with Scene Instancing on, they are collection instances again."""
    _empty_scene(b)
    b.py("_c = bpy.data.collections.new('Prop')\n"
         "bpy.context.scene.collection.children.link(_c)\n"
         "_me = bpy.data.meshes.new('PropMesh')\n"
         "_me.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])\n"
         "_o = bpy.data.objects.new('PropTri', _me); _c.objects.link(_o)\n"
         "bpy.context.view_layer.layer_collection.children['Prop'].exclude = True\n"
         "for _i in range(2):\n"
         "    _e = bpy.data.objects.new('Inst%d' % _i, None)\n"
         "    _e.instance_type = 'COLLECTION'; _e.instance_collection = _c\n"
         "    _e.location = (3 * _i, 0, 0)\n"
         "    bpy.context.scene.collection.objects.link(_e)\n"
         "result = 0")
    out, app, text = _export(b, "instances.usda", use_instancing=True)
    got = _read(b, app,
                "_inst = [p for p in stage.Traverse() if p.IsInstance()]\n"
                "result = [len(_inst), len({str(p.GetPrototype().GetPath()) for p in _inst})]")
    assert got == [2, 1], got

    _import(b, app, support_scene_instancing=True)
    got = b.py("_e = [o for o in bpy.data.objects if o.instance_type == 'COLLECTION' and o.instance_collection]\n"
               "result = [len(_e), len({o.instance_collection.name for o in _e}),\n"
               "          sorted(round(o.matrix_world.translation.x, 3) for o in _e)]")
    assert got == [2, 1, [0.0, 3.0]], got


def test_usd_import_into_a_new_collection(b):
    """Import with Create Collection puts every imported object into one new collection (manual:
    "Add all imported objects to a new collection")."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "bpy.ops.object.camera_add(location=(0, -5, 0))\n"
         "result = 0")
    out, app, text = _export(b, "for_collection.usda")
    _import(b, app, create_collection=True)
    got = b.py("_new = [c for c in bpy.data.collections if len(c.all_objects)]\n"
               "result = [len(_new), sorted(o.type for o in _new[0].all_objects) if _new else [],\n"
               "          len(bpy.data.objects)]")
    assert got[0] == 1, got
    assert "MESH" in got[1] and "CAMERA" in got[1] and len(got[1]) == got[2], got


def test_usd_world_colour_as_a_dome_light_both_ways(b):
    """The world's Background colour exports as a UsdLux DomeLight (manual: "World Dome Light:
    Convert the world material to a UsdLuxDomeLight") whose texture file, a solid-colour image the
    exporter writes into `textures` beside the file, exists; imported with the world option on,
    the world gets an Environment Texture back."""
    _empty_scene(b)
    b.py("_w = bpy.context.scene.world or bpy.data.worlds.new('World')\n"
         "bpy.context.scene.world = _w\n"
         "_w.use_nodes = True\n"
         "_bg = next(n for n in _w.node_tree.nodes if n.type == 'BACKGROUND')\n"
         "_bg.inputs['Color'].default_value = (0.2, 0.4, 0.8, 1.0)\n"
         "_bg.inputs['Strength'].default_value = 1.5\n"
         "bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "result = 0")
    out, app, text = _export(b, "dome.usda", convert_world_material=True)
    got = _read(b, app,
                "_d = [UsdLux.DomeLight(p) for p in stage.Traverse() if p.IsA(UsdLux.DomeLight)]\n"
                "_f = _d[0].GetTextureFileAttr().Get() if _d else None\n"
                "result = [len(_d), _f.path if _f else None,\n"
                "          _f.resolvedPath if _f else None,\n"
                "          round(_d[0].GetIntensityAttr().Get(), 3) if _d else None]")
    assert got[0] == 1, got
    assert got[1] and got[1].startswith("./textures/"), got
    tex = os.path.join(os.path.dirname(out), got[1])
    assert os.path.exists(tex), "the dome light's texture %s was not written" % got[1]
    assert got[3] == 1.5, got

    # Into the scene's own world, then into a scene with no world (removed, or a file saved
    # without one): the dome light must not be dropped.
    for world in (True, False):
        b.py("_s = bpy.context.scene\n"
             "if not %r:\n"
             "    _s.world = None\n"
             "elif not _s.world:\n"
             "    _s.world = bpy.data.worlds.new('World')\n"
             "result = 0" % world)
        _import(b, app, create_world_material=True)
        got = b.py("_w = bpy.context.scene.world\n"
                   "_bg = [n for n in _w.node_tree.nodes if n.type == 'BACKGROUND'] if _w else []\n"
                   "result = None if not _w else [\n"
                   "    sorted({n.type for n in _w.node_tree.nodes} & {'TEX_ENVIRONMENT', 'BACKGROUND'}),\n"
                   "    bool(_bg) and _bg[0].inputs['Color'].is_linked,\n"
                   "    round(_bg[0].inputs['Strength'].default_value, 3) if _bg else None]")
        assert got == [["BACKGROUND", "TEX_ENVIRONMENT"], True, 1.5], (world, got)


def test_usd_custom_properties_both_ways(b):
    """An object's custom properties export as USD attributes in the userProperties namespace
    (manual: Custom Properties, Namespace "userProperties"); imported with Custom Properties
    "User", they come back with their values."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_o['note'] = 'hello'; _o['weight'] = 2.5; _o['count'] = 7\n"
         "result = 0")
    out, app, text = _export(b, "custom_props.usda", export_custom_properties=True)
    got = _read(b, app,
                "_vals = {}\n"
                "for _p in stage.Traverse():\n"
                "    for _a in _p.GetAttributes():\n"
                "        _n = _a.GetName()\n"
                "        if _n.startswith('userProperties:') and not _n.startswith('userProperties:blender'):\n"
                "            _vals[_n] = _a.Get()\n"
                "result = {k: (round(v, 4) if isinstance(v, float) else v) for k, v in _vals.items()}")
    assert got == {"userProperties:note": "hello", "userProperties:weight": 2.5,
                   "userProperties:count": 7}, got

    _import(b, app, property_import_mode="USER")
    got = b.py("_o = [o for o in bpy.data.objects if 'note' in o.keys() or 'weight' in o.keys()]\n"
               "result = None if not _o else [_o[0].get('note'), round(_o[0].get('weight', 0), 4),\n"
               "                              _o[0].get('count')]")
    assert got == ["hello", 2.5, 7], got


def test_usd_animated_transform_both_ways(b):
    """A cube keyed from x 0 at frame 1 to x 5 at frame 10, exported with Animation, has
    xformOp:translate time samples from 1 to 10; imported, it moves the same way (manual: a
    Transform Cache constraint for animated transforms)."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_s = bpy.context.scene; _s.frame_start = 1; _s.frame_end = 10\n"
         "_o.location = (0, 0, 0); _o.keyframe_insert('location', frame=1)\n"
         "_o.location = (5, 0, 0); _o.keyframe_insert('location', frame=10)\n"
         "for _fc in _o.animation_data.action.fcurves if hasattr(_o.animation_data.action, 'fcurves') else []:\n"
         "    for _k in _fc.keyframe_points: _k.interpolation = 'LINEAR'\n"
         "_s.frame_set(1)\n"
         "result = 0")
    out, app, text = _export(b, "anim_xform.usda", export_animation=True)
    got = _read(b, app,
                "_m = [p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0]\n"
                "_x = _m\n"
                "while _x and not UsdGeom.Xformable(_x).TransformMightBeTimeVarying():\n"
                "    _x = _x.GetParent()\n"
                "def _at(t):\n"
                "    return round(UsdGeom.Xformable(_m).ComputeLocalToWorldTransform(t).ExtractTranslation()[0], 3)\n"
                "result = [bool(_x), _at(1), _at(10)]")
    assert got == [True, 0.0, 5.0], got

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_s = bpy.context.scene\n"
               "def _x(f):\n"
               "    _s.frame_set(f); bpy.context.view_layer.update()\n"
               "    return round(_o.matrix_world.translation.x, 3)\n"
               "result = [_x(1), _x(10)]")
    assert got == [0.0, 5.0], got


# A file as another application writes it: Y up, centimetres, a 100 cm cube 300 cm above the
# ground (Pixar's UsdGeom: upAxis, metersPerUnit; a Cube prim's `size`).
YUP_USDA = """#usda 1.0
(
    defaultPrim = "World"
    metersPerUnit = 0.01
    upAxis = "Y"
)

def Xform "World"
{
    def Cube "Box"
    {
        double size = 100
        float3[] extent = [(-50, -50, -50), (50, 50, 50)]
        double3 xformOp:translate = (0, 300, 0)
        uniform token[] xformOpOrder = ["xformOp:translate"]
    }
}
"""


def test_usd_a_y_up_centimetre_file_imports_z_up_in_metres(b):
    """A Y-up file in centimetres from another application: imported (manual: "If the imported USD
    is Y up, a rotation will be automatically applied"; Apply Unit Conversion Scale), the 1 m
    cube stands 3 m up Blender's Z."""
    src, app = _paths(b, "yup_cm.usda")
    with open(src, "w") as f:
        f.write(YUP_USDA)
    _check(src)
    _import(b, app, apply_unit_conversion_scale=True)
    got = b.py("bpy.context.view_layer.update()\n"
               "import mathutils\n"
               "_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_w = [_o.matrix_world @ mathutils.Vector(c) for c in _o.bound_box]\n"
               "result = [[round(max(p[i] for p in _w) - min(p[i] for p in _w), 3) for i in range(3)],\n"
               "          [round(sum(p[i] for p in _w) / 8, 3) for i in range(3)]]")
    assert got == [[1.0, 1.0, 1.0], [0.0, 0.0, 3.0]], got


def test_usd_materialx_network_is_exported(b):
    """With MaterialX Network on, the Principled BSDF also exports as a MaterialX graph under the
    same Material: the Material's `mtlx` surface output is connected (Pixar's usdMtlx), and the
    file still passes usdchecker."""
    _empty_scene(b)
    b.py(_MATERIAL_SCENE % {"texture": False, "png": ""})
    out, app, text = _export(b, "materialx.usda", generate_materialx_network=True)
    got = _read(b, app,
                "_mats = [UsdShade.Material(p) for p in stage.Traverse() if p.IsA(UsdShade.Material)]\n"
                "_m = [m for m in _mats if m.GetPrim().GetName() == 'Painted']\n"
                "_out = _m[0].GetSurfaceOutput('mtlx') if _m else None\n"
                "_src = _out.GetConnectedSource() if _out and _out.HasConnectedSource() else None\n"
                "result = [len(_m), bool(_src),\n"
                "          UsdShade.Shader(_src[0].GetPrim()).GetIdAttr().Get() if _src else None]")
    assert got[0] == 1 and got[1], got
    assert got[2] and got[2].startswith("ND_"), got


def test_usd_particle_hair_exports_as_curves(b):
    """A hair particle system, exported with Hair on (manual: "parent hair strands are exported as
    a curve system"), is a UsdGeomBasisCurves with one curve per strand."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_plane_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_ps = _o.modifiers.new('Hair', 'PARTICLE_SYSTEM').particle_system\n"
         "_ps.settings.type = 'HAIR'; _ps.settings.count = 12; _ps.settings.hair_length = 0.5\n"
         "bpy.context.view_layer.update()\n"
         "result = 0")
    out, app, text = _export(b, "hair.usda", export_hair=True)
    got = _read(b, app,
                "_c = [UsdGeom.BasisCurves(p) for p in stage.Traverse() if p.IsA(UsdGeom.BasisCurves)]\n"
                "result = [len(_c), len(_c[0].GetCurveVertexCountsAttr().Get()) if _c else 0]")
    assert got == [1, 12], got


def test_usd_volume_both_ways(b):
    """A Volume object made by a Mesh to Volume modifier from a cube exports as a UsdVolVolume
    whose OpenVDB asset field "density" points at a .vdb the exporter writes (manual: Volumes
    "Exports Volume Objects"; Pixar's UsdVolOpenVDBAsset: fieldName, filePath); imported, a
    Volume object with a density grid comes back."""
    _empty_scene(b)
    assert b.py("result = bpy.app.build_options.openvdb") is True, "OpenVDB is not built in"
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_cube = bpy.context.object; _cube.hide_render = True; _cube.hide_viewport = True\n"
         "_v = bpy.data.volumes.new('Smoke')\n"
         "_o = bpy.data.objects.new('Smoke', _v)\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "_md = _o.modifiers.new('MeshToVolume', 'MESH_TO_VOLUME'); _md.object = _cube\n"
         "result = 0")
    out, app, text = _export(b, "volume.usda", export_meshes=False)
    got = _read(b, app,
                "from pxr import UsdVol\n"
                "_v = [UsdVol.Volume(p) for p in stage.Traverse() if p.IsA(UsdVol.Volume)]\n"
                "_a = [UsdVol.OpenVDBAsset(p) for p in stage.Traverse() if p.IsA(UsdVol.OpenVDBAsset)]\n"
                "_f = _a[0].GetFilePathAttr().Get() if _a else None\n"
                "_t = _a[0].GetFilePathAttr().GetTimeSamples() if _a else []\n"
                "if _f is None and _t:\n"
                "    _f = _a[0].GetFilePathAttr().Get(_t[0])\n"
                "result = [len(_v), [a.GetFieldNameAttr().Get() for a in _a],\n"
                "          _f.path if _f else None, _f.resolvedPath if _f else None]")
    assert got[0] == 1 and got[1] == ["density"], got
    assert got[2] and got[2].endswith(".vdb"), got
    vdb = got[2] if os.path.isabs(got[2]) else os.path.join(os.path.dirname(out), got[2])
    assert os.path.exists(vdb) or (got[3] and os.path.exists(
        os.path.join(b.docs, os.path.relpath(got[3], os.path.expanduser("~/Documents"))))), got

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'VOLUME']\n"
               "if _o:\n"
               "    _o[0].data.grids.load()\n"
               "result = None if not _o else [g.name for g in _o[0].data.grids]")
    assert got == ["density"], got


def test_usd_deforming_mesh_both_ways(b):
    """A cube whose shape-key value is keyed from 0 to 1 deforms over frames 1 to 10; exported
    with Animation (and Shape Keys off, so it is written as moving points), its points have time
    samples; imported, a Mesh Sequence Cache modifier moves it the same way (manual: "Animating
    geometry ... adding a Mesh Sequence Cache modifier")."""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add(size=2)\n"
         "_o = bpy.context.object\n"
         "_o.shape_key_add(name='Basis'); _k = _o.shape_key_add(name='Up')\n"
         "for _d in _k.data:\n"
         "    if _d.co.z > 0: _d.co.z += 2\n"
         "_s = bpy.context.scene; _s.frame_start = 1; _s.frame_end = 10\n"
         "_k.value = 0; _k.keyframe_insert('value', frame=1)\n"
         "_k.value = 1; _k.keyframe_insert('value', frame=10)\n"
         "_s.frame_set(1)\n"
         "result = 0")
    out, app, text = _export(b, "deforming.usda", export_animation=True, export_shapekeys=False)
    got = _read(b, app,
                "_m = UsdGeom.Mesh([p for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)][0])\n"
                "_pts = _m.GetPointsAttr()\n"
                "_t = _pts.GetTimeSamples()\n"
                "def _top(t):\n"
                "    return round(max(p[2] for p in _pts.Get(t)), 3)\n"
                "result = [len(_t), _t[0] if _t else None, _t[-1] if _t else None,\n"
                "          _top(1) if _t else None, _top(10) if _t else None]")
    assert got == [10, 1.0, 10.0, 1.0, 3.0], got

    _import(b, app)
    got = b.py("_o = [o for o in bpy.data.objects if o.type == 'MESH'][0]\n"
               "_s = bpy.context.scene\n"
               "def _top(f):\n"
               "    _s.frame_set(f)\n"
               "    _e = _o.evaluated_get(bpy.context.evaluated_depsgraph_get())\n"
               "    return round(max((_e.matrix_world @ v.co).z for v in _e.data.vertices), 3)\n"
               "result = [[m.type for m in _o.modifiers], _top(1), _top(10)]")
    assert got == [["MESH_SEQUENCE_CACHE"], 1.0, 3.0], got


# ---- U3: files from other apps, and Share as USDZ ------------------------------------------
#
# A document other apps hand -=S=- (the Files app, "Open in", drag and drop) arrives as Launch
# Services hands it: here `open -b <the bench copy's app>` on the Mac, the same scene delegate
# path (`scene:openURLContexts:`) the iPad takes. The files lie outside the app's container, so
# the app reaches them only through the security scope iPadOS lends with the document. Apple's
# HIG ("File management"): a document of another format is imported into the user's work, never
# opens in place of it. Drag and drop from another app can't be made on the bench: the user's
# hand test (a .usdz dragged from Files in Split View).


# Outside the app's container: the app has no access here but what a document lends it.
_OUTSIDE = os.path.join(bench.BENCH_DIR, "results", "_usd_outside")


def _outside(name):
    os.makedirs(_OUTSIDE, exist_ok=True)
    path = os.path.join(_OUTSIDE, name)
    if os.path.exists(path):
        os.remove(path)
    return path


def _hand_over(path):
    """The document handed to the bench copy as another app hands it."""
    run = subprocess.run(["open", "-b", bench.BUNDLE_ID, path], capture_output=True, text=True,
                         timeout=30)
    assert run.returncode == 0, run.stderr


def test_usd_a_file_from_another_app_is_imported_into_the_open_file(b):
    """A .usda cube handed over from outside the app: imported beside what the scene had, the
    open file stays the open file, one undo step ("Import USD") that takes the cube back out."""
    src = _outside("handed_over.usda")
    with open(src, "w") as f:
        f.write(CUBE_USDA)
    _check(src)

    _empty_scene(b)
    before_file = b.py("bpy.ops.mesh.primitive_uv_sphere_add()\n"
                       "bpy.context.object.name = 'Mine'\n"
                       "bpy.ops.ed.undo_push(message='SHT start')\n"
                       "result = bpy.data.filepath")
    before = steps.undo_steps(b)

    _hand_over(src)
    b.wait_until(lambda: "Cube" in b.py("result = [o.name for o in bpy.data.objects]"),
                 timeout=15.0, what="the handed-over cube imported")
    got = b.py("result = [sorted(o.name for o in bpy.data.objects), bpy.data.filepath,\n"
               "          len(bpy.data.objects['Cube'].data.vertices)]")
    assert got == [["Cube", "Mine"], before_file, 8], got
    made = steps.undo_steps(b)[len(before):]
    assert made == ["Import USD"], made

    assert steps.undo_steps(b)[-1] == "Import USD"
    b.py("bpy.ops.ed.undo()\nresult = 0")
    got = b.py("result = sorted(o.name for o in bpy.data.objects)")
    assert got == ["Mine"], got


def test_usd_a_blend_file_from_another_app_opens_in_place(b):
    """A .blend handed over from outside the app opens (a .blend is opened, not imported), from
    its own place: the access the document lends is taken (before U3 it never was, so such a
    file could not be read). (Saving back in place is not this test's: Blender writes `<file>@`
    beside the file first, which a lent file's access doesn't cover; reported to the master.)"""
    src = _outside("handed_over.blend")
    mac_tmp = os.path.join(_mac_dir(b), "handed_over_src.blend")
    if os.path.exists(mac_tmp):
        os.remove(mac_tmp)
    # The file to hand over, written by the app, then put outside its container.
    b.py("import os\n"
         "for _o in list(bpy.data.objects):\n"
         "    bpy.data.objects.remove(_o)\n"
         "bpy.ops.mesh.primitive_cube_add()\n"
         "bpy.context.object.name = 'FromOutside'\n"
         "bpy.ops.wm.save_as_mainfile(filepath=os.path.expanduser(%r), copy=True)\n"
         "result = 0" % (APP_DIR + "/handed_over_src.blend"))
    os.rename(mac_tmp, src)
    # The open file saved, so opening another asks nothing.
    b.py("import os\n"
         "bpy.ops.wm.save_as_mainfile(filepath=os.path.expanduser(%r))\n"
         "result = 0" % (APP_DIR + "/before_handover.blend"))

    _hand_over(src)
    real = os.path.realpath(src)
    b.wait_until(lambda: os.path.realpath(b.py("result = bpy.data.filepath") or "/") == real,
                 timeout=20.0, what="the handed-over .blend open")
    got = b.py("result = [o.name for o in bpy.data.objects]")
    assert got == ["FromOutside"], got



def _hand_over_blend(b, name, objects):
    """A .blend holding `objects` (cubes by name), written by the app, put outside its
    container, and handed over; returns its path once it is the open file."""
    src = _outside(name)
    mac_tmp = os.path.join(_mac_dir(b), "src_" + name)
    if os.path.exists(mac_tmp):
        os.remove(mac_tmp)
    b.py("import os\n"
         "for _o in list(bpy.data.objects):\n"
         "    bpy.data.objects.remove(_o)\n"
         "for _n in %r:\n"
         "    bpy.ops.mesh.primitive_cube_add()\n"
         "    bpy.context.object.name = _n\n"
         "bpy.ops.wm.save_as_mainfile(filepath=os.path.expanduser(%r), copy=True)\n"
         "bpy.ops.wm.save_as_mainfile(filepath=os.path.expanduser(%r))\n"
         "result = 0" % (list(objects), APP_DIR + "/src_" + name, APP_DIR + "/before_" + name))
    os.rename(mac_tmp, src)
    _hand_over(src)
    real = os.path.realpath(src)
    b.wait_until(lambda: os.path.realpath(b.py("result = bpy.data.filepath") or "/") == real,
                 timeout=20.0, what="the handed-over .blend open")
    return src


def test_usd_a_blend_file_from_another_app_saves_back_in_place(b):
    """A .blend lent on its own (its folder is not the app's to write) saved back: Save works,
    the file read back has the change, and nothing is left beside it (no `<file>@`; no `.blend1`,
    which can't be made there: the Info bar says so instead)."""
    src = _hand_over_blend(b, "save_back.blend", ["Kept"])
    got = b.py("bpy.ops.mesh.primitive_uv_sphere_add()\n"
               "bpy.context.object.name = 'Added'\n"
               "result = sorted(bpy.ops.wm.save_mainfile())")
    assert got == ["FINISHED"], got
    got = b.py("bpy.ops.wm.revert_mainfile()\n"
               "result = sorted(o.name for o in bpy.data.objects)")
    assert got == ["Added", "Kept"], got
    beside = sorted(f for f in os.listdir(os.path.dirname(src)) if f.startswith("save_back"))
    assert beside == ["save_back.blend"], beside


def test_usd_a_failed_save_leaves_the_lent_blend_whole(b):
    """The lent .blend made read-only: Save fails, says so, and the file is byte for byte what
    it was (Blender's guarantee: the original is only ever replaced by a whole new file)."""
    import hashlib
    src = _hand_over_blend(b, "read_only.blend", ["Original"])
    with open(src, "rb") as f:
        before = hashlib.sha256(f.read()).hexdigest()
    os.chmod(src, 0o444)
    try:
        got = b.py("bpy.ops.mesh.primitive_uv_sphere_add()\n"
                   "try:\n"
                   "    result = sorted(bpy.ops.wm.save_mainfile())\n"
                   "except RuntimeError as _e:\n"
                   "    result = str(_e)")
        assert got != ["FINISHED"], "Save over a read-only file said it worked"
        with open(src, "rb") as f:
            after = hashlib.sha256(f.read()).hexdigest()
        assert after == before, "the read-only original changed"
        beside = sorted(f for f in os.listdir(os.path.dirname(src)) if f.startswith("read_only"))
        assert beside == ["read_only.blend"], beside
    finally:
        os.chmod(src, 0o644)


# The classes of the view controllers presented over each window's root, asked of UIKit through
# the Objective-C runtime. On the Mac the share sheet is drawn by macOS outside the app's views,
# so the bench can't see it there; UIKit's presented controller says it is up on both.
PRESENTED = r'''
import ctypes
_o = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
_o.objc_getClass.restype = ctypes.c_void_p
_o.sel_registerName.restype = ctypes.c_void_p
_o.object_getClassName.restype = ctypes.c_char_p
_o.object_getClassName.argtypes = [ctypes.c_void_p]
_send = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p))
_send_i = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_ulong))
_count = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(ctypes.c_ulong, ctypes.c_void_p, ctypes.c_void_p))
def _m(obj, name):
    return _send(obj, _o.sel_registerName(name.encode())) if obj else None
_app = _m(_o.objc_getClass(b"UIApplication"), "sharedApplication")
_windows = _m(_app, "windows")
result = []
for _i in range(_count(_windows, _o.sel_registerName(b"count"))):
    _c = _m(_send_i(_windows, _o.sel_registerName(b"objectAtIndex:"), _i), "rootViewController")
    _c = _m(_c, "presentedViewController")
    while _c:
        result.append(_o.object_getClassName(_c).decode())
        _c = _m(_c, "presentedViewController")
'''


# Cleanup only: the presented controllers dismissed through UIKit (the bench's touches reach the
# app, not macOS's share sheet on the Mac).
DISMISS = PRESENTED + r'''
_dismiss = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_bool, ctypes.c_void_p))
for _i in range(_count(_windows, _o.sel_registerName(b"count"))):
    _r = _m(_send_i(_windows, _o.sel_registerName(b"objectAtIndex:"), _i), "rootViewController")
    if _m(_r, "presentedViewController"):
        _dismiss(_r, _o.sel_registerName(b"dismissViewControllerAnimated:completion:"), False, None)
'''


# The share sheet's anchor: the accessibility label of the view its popover points at.
ANCHOR = r'''
result = None
for _i in range(_count(_windows, _o.sel_registerName(b"count"))):
    _c = _m(_m(_send_i(_windows, _o.sel_registerName(b"objectAtIndex:"), _i), "rootViewController"), "presentedViewController")
    if _c and b"Activity" in _o.object_getClassName(_c):
        _v = _m(_m(_c, "popoverPresentationController"), "sourceView")
        _l = _m(_v, "accessibilityLabel")
        _u = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p))
        result = _u(_l, _o.sel_registerName(b"UTF8String")).decode() if _l else _o.object_getClassName(_v).decode()
'''


def _share_sheet(b):
    """The system's share sheet is up: a UIActivityViewController presented in a window."""
    return [c for c in b.py(PRESENTED) if "Activity" in c]


def test_usd_share_as_usdz_hands_a_checked_package_to_the_share_sheet(b):
    """Share as USDZ: a .usdz of the scene that passes usdchecker --arkit (what AR Quick Look
    needs), shown in the system's share sheet. (The package removed when the sheet closes, and
    the sheet's destinations, are the user's hand test: the bench can't touch macOS's sheet. The
    package lies in Blender's session temporary folder, removed at quit in any case.)"""
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add()\nresult = 0")
    got = b.py("result = [sorted(bpy.ops.wm.usd_share()), bpy.app.tempdir]")
    assert got[0] == ["FINISHED"], got
    shared = [os.path.join(got[1], "share", f) for f in os.listdir(os.path.join(got[1], "share"))
              if f.endswith(".usdz")]
    try:
        assert len(shared) == 1, shared
        _check(shared[0], arkit=True)
        b.wait_until(lambda: _share_sheet(b), timeout=10.0, what="the share sheet shown")
    finally:
        b.py(DISMISS)
    b.wait_until(lambda: not _share_sheet(b), timeout=10.0, what="the share sheet closed")


# ---- U4: Import and Export from Touch's File buttons ---------------------------------------
#
# Touch's top row has Import and Export (Blender's own File > Import / Export menus). An importer
# with options gets the Import sheet after the picker: the file's name, then the operator's own
# options as rows, Cancel and Import (Apple's HIG, Sheets). An exporter gets the Save sheet (the
# name, the place, its options). The Export menu starts with Share as USDZ. The system's picker
# runs outside the app (no touch reaches it): the tap that asks for it is a real touch and its
# answer comes through the app's own stand-in (`touch_files_request`), as in the modifier tests.

import test_modifier_reach as picker  # noqa: E402

MENU_ROW = "SKOverlayRowCell"


def _top_button(b, name):
    return b.one(text=name, cls="SKButton", inside=b.one(cls="SHTopRowView"))


def _menu_rows(b, name):
    """Touch's top-row button `name` tapped; the rows of the menu it opened. "Import": the format
    rows of File > Import (Blender's `TOPBAR_MT_file_import`), through Menus > File, since the top
    row's Import picks a file at once and finds its type (-=S=- one Import, 12-09,
    `test_one_import.py`)."""
    if name == "Import":
        b.tap(_top_button(b, "Menus"))
        b.tap(b.wait_for(text="File", cls=MENU_ROW, timeout=3.0))
        b.wait_until(lambda: [r for r in b.find(cls=MENU_ROW) if r.text == "Import"], timeout=3.0,
                     what="File's Import row")
        row = [r for r in b.find(cls=MENU_ROW) if r.text == "Import"][0]
        b.tap(row)
        b.wait_until(lambda: [r for r in b.find(cls=MENU_ROW) if "(.obj)" in r.text], timeout=3.0,
                     what="File > Import's rows")
        b.wait_at_rest(cls=MENU_ROW)
        return sorted([r for r in b.find(cls=MENU_ROW) if r.frame[0] > row.frame[0] + 1.0],
                      key=lambda r: r.frame[1])
    b.tap(_top_button(b, name))
    b.wait_at_rest(cls=MENU_ROW)
    return sorted(b.find(cls=MENU_ROW), key=lambda r: r.frame[1])


def _sheet_button(b, text):
    """The sheet's own bar button (not the top row's button of the same name)."""
    found = [v for v in b.find(text=text) if v["c"] != "SKButton"]
    assert found, "no %r button on the sheet" % text
    return found[0]


def _sheet_cancel(b):
    """The sheet's Cancel: the bar's leading button (UIKit draws it as an icon, no title)."""
    bar = b.find(cls="_UIButtonBarButton")
    assert bar, "the sheet has no bar buttons"
    return min(bar, key=lambda v: v.frame[0])


def _selector_closed(b):
    """Whatever a failed test left open (the picker, a sheet) closed, as Cancel closes it."""
    try:
        if not picker.files(b, "read").startswith("none"):
            picker.files(b, "cancel")
    except Exception:
        pass


def test_usd_import_by_touch_with_an_option_set_in_the_import_sheet(b):
    """Import, then Universal Scene Description: the picker (answered by its stand-in), then the
    Import sheet named "Import USD" with the file's name first; Scale set to 2 there; Import
    tapped: the cube is in the scene twice its size."""
    _selector_closed(b)
    mac = _mac_dir(b)
    src = os.path.join(mac, "touch_in.usda")
    with open(src, "w") as f:
        f.write(CUBE_USDA)
    _check(src)
    _empty_scene(b)

    rows = _menu_rows(b, "Import")
    usd = [r for r in rows if r.text and r.text.startswith("Universal Scene Description")]
    assert usd, [r.text for r in rows]
    b.tap(usd[0])
    picker.wait_selector(b, "open file")
    assert picker.files(b, "pick:usd_bench/touch_in.usda").startswith("picked")

    b.wait_until(lambda: b.find(text="Import USD"), timeout=6.0, what="the Import sheet")
    shown = picker.files(b, "rows")
    assert "touch_in.usda" in shown, shown
    assert picker.files(b, "set:scale=2.0") != "", "the sheet's Scale could not be set"
    b.tap(_sheet_button(b, "Import"))
    b.wait_until(lambda: "Cube" in b.py("result = [o.name for o in bpy.data.objects]"),
                 timeout=8.0, what="the cube imported")
    got = b.py("result = [round(v, 3) for v in bpy.data.objects['Cube'].dimensions]")
    assert got == [4.0, 4.0, 4.0], got


def test_usd_import_sheet_cancel_imports_nothing(b):
    """The Import sheet's Cancel: nothing is imported, the selector is done."""
    _selector_closed(b)
    mac = _mac_dir(b)
    src = os.path.join(mac, "touch_in.usda")
    with open(src, "w") as f:
        f.write(CUBE_USDA)
    _empty_scene(b)
    rows = _menu_rows(b, "Import")
    b.tap([r for r in rows if r.text and r.text.startswith("Universal Scene Description")][0])
    picker.wait_selector(b, "open file")
    assert picker.files(b, "pick:usd_bench/touch_in.usda").startswith("picked")
    b.wait_until(lambda: b.find(text="Import USD"), timeout=6.0, what="the Import sheet")
    b.tap(_sheet_cancel(b))
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=6.0,
                 what="the selector done")
    assert b.py("result = [o.name for o in bpy.data.objects]") == []


def test_usd_export_a_usdz_by_touch_through_the_save_sheet(b):
    """Export, then Universal Scene Description: the Save sheet; the name with .usdz, the place,
    Materials off there; Save tapped: a .usdz that passes usdchecker --arkit, with no material."""
    _selector_closed(b)
    out = os.path.join(_mac_dir(b), "touch_out.usdz")
    if os.path.exists(out):
        os.remove(out)
    _empty_scene(b)
    b.py(_MATERIAL_SCENE % {"texture": False, "png": ""})

    rows = _menu_rows(b, "Export")
    usd = [r for r in rows if r.text and r.text.startswith("Universal Scene Description")]
    assert usd, [r.text for r in rows]
    b.tap(usd[0])
    picker.wait_selector(b, "save")
    assert picker.files(b, "name:touch_out.usdz") == "name set"
    assert picker.files(b, "folder:usd_bench") == "folder set"
    assert picker.files(b, "set:export_materials=False") != ""
    b.tap(_sheet_button(b, "Save"))
    b.wait_until(lambda: os.path.exists(out), timeout=15.0, what="the .usdz written")
    _check(out, arkit=True)
    text = subprocess.run([USDCAT, out], capture_output=True, text=True, timeout=60).stdout
    assert "def Mesh" in text and "def Material" not in text, text[:800]


def test_usd_share_as_usdz_is_the_export_menus_first_item(b):
    """Export's menu starts with Share as USDZ; tapped, the share sheet comes up from the Export
    button (a popover anchored to it)."""
    _selector_closed(b)
    _empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add()\nresult = 0")
    rows = _menu_rows(b, "Export")
    # (The menu's own title row, "Export", comes first.)
    texts = [r.text for r in rows if r.text and r.text != "Export"]
    assert texts and texts[0] == "Share as USDZ…", texts
    b.tap(rows[[r.text for r in rows].index(texts[0])])
    try:
        b.wait_until(lambda: _share_sheet(b), timeout=10.0, what="the share sheet shown")
        registered = b.py(PRESENTED + "_l = _m(_o.objc_getClass(b'SHUSDShareAnchor'), 'label')\n"
                          "_u = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(ctypes.c_char_p, "
                          "ctypes.c_void_p, ctypes.c_void_p))\n"
                          "result = _u(_l, _o.sel_registerName(b'UTF8String')).decode()")
        assert registered == "Export", registered
        # On the iPad the sheet is a popover from it; the Mac shows its own sheet (no popover).
        anchor = b.py(PRESENTED + ANCHOR)
        assert anchor in ("Export", "nil"), anchor
    finally:
        b.py(DISMISS)
    b.wait_until(lambda: not _share_sheet(b), timeout=10.0, what="the share sheet closed")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""File > Import by touch with Blender's own test files, for OBJ, FBX, STL and PLY (the master's
order, 12-09: testers report crashes importing FBX and OBJ; no test of ours went this route for
FBX, STL or PLY, and none ran `wm.fbx_import`, the C++ importer the menu offers: `test_fbx_gltf`
uses the legacy add-on's `import_scene.fbx`). The last test runs Blender's own FBX import test,
`tests/python/io_fbx_import_test.py`, in the app: every FBX file of Blender's, its whole report.

The route, as a person takes it (-=S=- one Import, 12-09): the top row's Import, the file picked
at once (the system picker's stand-in, the file request's `pick:`), the Import sheet of the
importer its ending found (titled with the operator's name, `ot->name` in `io_obj.cc`,
`io_fbx_ops.cc`, `io_stl_ops.cc`, `io_ply_ops.cc`; its Type row showing the format's label,
Blender's own `FileHandler.label_with_extensions` as `TOPBAR_MT_file_import` writes it; the
file's name next), Import tapped. File > Import keeps each format's own row (the first test).

What Blender made is checked against Blender's own expectations for that file: the reference
next to it in `tests/files/io_tests/<format>/reference/<file>.txt`, written by
`tests/python/modules/io_report.py` after `tests/python/io_<format>_import_test.py` imported it
into an empty file (`wm.obj_import`, `wm.fbx_import` with `import_subdivision=True` and
`use_custom_props=True`, `wm.stl_import`, `wm.ply_import`, with the `.json` beside the file if
there is one). Read from it: every object (type, data, parent, location), every mesh (vertices,
faces, corners, edges, its attributes), the materials, the armatures' bones. The scene is
emptied of all data first, as `empty.blend` is, so no name is taken already.

Two files a format: a plain one, and one with materials (OBJ's `materials.obj` and its `.mtl`),
a rig (FBX's `bl43_rig_simple.fbx`: an armature of 22 bones and the cylinder it deforms), or
what the format has instead (STL has neither: three cubes in one file; PLY has neither: a cube
with its points' colours and UVs, beside a plain binary one)."""

import difflib
import json
import os
import re
import shutil
import time

import test_usd as usd

picker = usd.picker

IO_TESTS = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "..",
                                         "tests", "files", "io_tests"))
FOLDER = "io_import"  # (Under the bench's Documents/usd_bench: the app can't open ~/Developer.)

# (handler, operator, the options the reference was made with beyond the operator's defaults,
# set in the sheet as a finger sets them)
FORMATS = {
    "obj": ("IO_FH_obj", "obj_import", {}),
    "fbx": ("IO_FH_fbx", "fbx_import", {"import_subdivision": "True", "use_custom_props": "True"}),
    "stl": ("IO_FH_stl", "stl_import", {}),
    "ply": ("IO_FH_ply", "ply_import", {}),
}

EMPTY = ("for _c in (bpy.data.objects, bpy.data.meshes, bpy.data.materials, bpy.data.cameras,\n"
         "           bpy.data.lights, bpy.data.armatures, bpy.data.actions, bpy.data.images,\n"
         "           bpy.data.curves, bpy.data.textures):\n"
         "    for _d in list(_c):\n"
         "        _c.remove(_d)\n"
         "result = [len(bpy.data.objects), len(bpy.data.meshes), len(bpy.data.materials)]")

# What Blender made, as `io_report.py` reads it.
MADE = (
    "def _f(v):\n"
    "    return round(v + 0.0, 3)\n"
    "result = json.dumps({\n"
    "  'objects': {o.name: [o.type, o.data.name if o.data else None,\n"
    "                       o.parent.name if o.parent else None, [_f(v) for v in o.location]]\n"
    "              for o in bpy.data.objects},\n"
    "  'meshes': {m.name: [len(m.vertices), len(m.polygons), len(m.loops), len(m.edges),\n"
    "                      sorted(a.name for a in m.attributes if not a.is_internal and len(a.data))]\n"
    "             for m in bpy.data.meshes},\n"
    "  'materials': sorted(m.name for m in bpy.data.materials),\n"
    "  'armatures': {a.name: len(a.bones) for a in bpy.data.armatures},\n"
    "})\n")


def _reference(fmt, name):
    """Blender's expectations for `name` (`io_report.py`'s text), as MADE reads Blender."""
    path = os.path.join(IO_TESTS, fmt, "reference", os.path.splitext(name)[0] + ".txt")
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    out = {"objects": {}, "meshes": {}, "materials": [], "armatures": {}}
    section, current = None, None
    for line in lines:
        m = re.match(r"^==== (\w[\w ]*): \d+$", line)
        if m:
            section, current = m.group(1), None
            continue
        if section == "Meshes":
            m = re.match(r"^- Mesh '(.*)' vtx:(\d+) face:(\d+) loop:(\d+) edge:(\d+)$", line)
            if m:
                current = m.group(1)
                out["meshes"][current] = [int(m.group(i)) for i in range(2, 6)] + [[]]
                continue
            m = re.match(r"^  - attr '(.*)' \w+ \w+$", line)
            if m and current is not None:
                out["meshes"][current][4].append(m.group(1))
        elif section == "Objects":
            m = re.match(r"^- Obj '(.*?)' (\w+)(?: data:'(.*?)')?(?: par:'(.*?)')?", line)
            if m:
                current = m.group(1)
                out["objects"][current] = [m.group(2), m.group(3), m.group(4), None]
                continue
            m = re.match(r"^  - pos (\S+), (\S+), (\S+)$", line)
            if m and current is not None and out["objects"][current][3] is None:
                out["objects"][current][3] = [float(m.group(i)) for i in (1, 2, 3)]
        elif section == "Materials":
            m = re.match(r"^- Mat '(.*)'$", line)
            if m:
                out["materials"].append(m.group(1))
        elif section == "Armatures":
            m = re.match(r"^- Armature '(.*)' (\d+) bones", line)
            if m:
                out["armatures"][m.group(1)] = int(m.group(2))
    for mesh in out["meshes"].values():
        mesh[4].sort()
    out["materials"].sort()
    assert out["objects"], "no objects in Blender's reference %s" % path
    return out


def _place(b, fmt, name, also=()):
    """The file (and the files it names: a `.mtl`, its pictures) where the picker's stand-in finds
    it; returns its path for `pick:`."""
    folder = os.path.join(usd._mac_dir(b), FOLDER)
    os.makedirs(folder, exist_ok=True)
    for n in (name,) + tuple(also):
        src = os.path.join(IO_TESTS, fmt, n)
        assert os.path.exists(src), "Blender's test file %s is missing" % src
        shutil.copyfile(src, os.path.join(folder, n))
    return "usd_bench/%s/%s" % (FOLDER, name)


def _compare(made, ref):
    """Every difference between what Blender made and its reference, as lines."""
    faults = []
    if sorted(made["objects"]) != sorted(ref["objects"]):
        faults.append("objects %r, Blender's reference %r" % (sorted(made["objects"]),
                                                             sorted(ref["objects"])))
    for name, want in ref["objects"].items():
        got = made["objects"].get(name)
        if got is None:
            continue
        if got[:3] != want[:3]:
            faults.append("object %r: (type, data, parent) %r, reference %r" % (name, got[:3], want[:3]))
        if want[3] is not None and any(abs(g - w) > 0.002 for g, w in zip(got[3], want[3])):
            faults.append("object %r at %r, reference %r" % (name, got[3], want[3]))
    if sorted(made["meshes"]) != sorted(ref["meshes"]):
        faults.append("meshes %r, reference %r" % (sorted(made["meshes"]), sorted(ref["meshes"])))
    for name, want in ref["meshes"].items():
        got = made["meshes"].get(name)
        if got is not None and got != want:
            faults.append("mesh %r: [vertices, faces, corners, edges, attributes] %r, reference %r"
                          % (name, got, want))
    if made["materials"] != ref["materials"]:
        faults.append("materials %r, reference %r" % (made["materials"], ref["materials"]))
    if made["armatures"] != ref["armatures"]:
        faults.append("armatures (bones) %r, reference %r" % (made["armatures"], ref["armatures"]))
    return faults


def _import_by_touch(b, fmt, name, also=()):
    """The top row's Import > the file > the Import sheet its ending found > Import; returns what
    Blender made. Fails on any step a person would see go wrong."""
    handler, op, options = FORMATS[fmt]
    usd._selector_closed(b)
    path = _place(b, fmt, name, also)
    assert b.py(EMPTY) == [0, 0, 0], "the scene is not empty"
    label = b.py("result = bpy.types.FileHandler.label_with_extensions(%r)" % handler)
    title = b.py("result = bpy.ops.wm.%s.get_rna_type().name" % op)

    b.tap(usd._top_button(b, "Import"))
    selector = picker.wait_selector(b, "open files")
    assert "sharit_ot_import_any" in selector.lower(), "the selector waits for another operator: %s" % selector
    assert picker.files(b, "pick:" + path).startswith("picked")

    b.wait_until(lambda: b.find(text=title), timeout=6.0, what="the %r sheet" % title)
    b.wait_until(lambda: b.find(ident="files.import_type"), timeout=6.0, what="the Type row")
    type_row = b.one(ident="files.import_type")
    assert type_row.get("v") == label or b.find(text=label, inside=type_row), (
        "the Type row shows %r, not %r" % (type_row, label))
    assert op.lower() in picker.files(b, "read").lower(), "the sheet is for another operator"
    shown = picker.files(b, "rows")
    assert name in shown, "the sheet does not name the file: %s" % shown
    for key, value in options.items():
        answer = picker.files(b, "set:%s=%s" % (key, value))
        assert answer == "set", "the sheet's %s: %r" % (key, answer)
    b.tap(usd._sheet_button(b, "Import"))
    b.wait_until(lambda: not b.find(text=title), timeout=30.0, what="the sheet gone, %s read" % name)
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=30.0,
                 what="the selector done")
    time.sleep(0.5)
    return json.loads(b.py("import json\n" + MADE))


def _check(b, fmt, name, also=()):
    made = _import_by_touch(b, fmt, name, also)
    faults = _compare(made, _reference(fmt, name))
    assert not faults, "%s imported by touch, against Blender's reference:\n  %s" % (
        name, "\n  ".join(faults[:10]))


def test_the_import_menu_offers_blenders_importers_by_their_own_labels(b):
    """Each of the four formats has its row in Import, under Blender's label, and FBX's row is
    Blender's C++ importer (the legacy add-on's row says "(Legacy)")."""
    labels = b.py("result = [bpy.types.FileHandler.label_with_extensions(h) for h in %r]"
                  % [f[0] for f in FORMATS.values()])
    rows = [r.text for r in usd._menu_rows(b, "Import")]
    missing = [l for l in labels if rows.count(l) != 1]
    assert not missing, "not once in Import: %r; its rows %r" % (missing, rows)
    for _ in range(4):  # (Menus, File and Import: each tap outside closes one.)
        if not b.find(cls=usd.MENU_ROW):
            break
        b.tap(b.view3d_point(0.9, 0.85), settle=0.6)


def test_obj_plain_by_touch(b):
    _check(b, "obj", "all_quads.obj")


def test_obj_with_materials_by_touch(b):
    _check(b, "obj", "materials.obj", also=("materials.mtl", "texture.png"))


def test_fbx_plain_by_touch(b):
    """Blender's default scene: a cube, a camera, a light."""
    _check(b, "fbx", "bl_cube.fbx")


def test_fbx_with_a_rig_by_touch(b):
    _check(b, "fbx", "bl43_rig_simple.fbx")


def test_stl_plain_by_touch(b):
    _check(b, "stl", "all_quads.stl")


def test_stl_several_cubes_by_touch(b):
    _check(b, "stl", "cubes_positioned.stl")


def test_ply_plain_by_touch(b):
    """A binary PLY: 1623 points, 1000 triangles."""
    _check(b, "ply", "bunny2.ply")


def test_ply_with_uvs_and_colours_by_touch(b):
    """An ASCII cube with its points' colours (`Col`) and UVs."""
    _check(b, "ply", "cube_ascii.ply")


# Blender's own import tests, run in the app (`tests/python/io_<format>_import_test.py`): each file
# opened over `empty.blend`, imported with the test's options and the `.json` beside it, and
# described by `io_report.py`'s `Report.generate_generic_data_desc`, the same text, every line of
# it, as the reference beside the file. (Two calls: the file opened without a window, as a load
# must be; the import with the app's window, which `wm.fbx_import`'s poll, `WM_operator_winactive`,
# asks for.)
IO_REPORT = os.path.normpath(os.path.join(IO_TESTS, "..", "..", "python", "modules", "io_report.py"))

SUITE_OPEN = "bpy.ops.wm.open_mainfile(filepath=%r, load_ui=False)\nresult = len(bpy.data.objects)"

SUITE_RUN = (
    "import pathlib, sys\n"
    "if %(out)r not in sys.path:\n"
    "    sys.path.insert(0, %(out)r)\n"
    "import sk_io_report\n"
    "_rep = sk_io_report.Report(%(title)r, pathlib.Path(%(out)r), pathlib.Path(%(dir)r),\n"
    "                           pathlib.Path(%(dir)r) / 'reference')\n"
    "try:\n"
    "    bpy.ops.wm.%(op)s(filepath=%(path)r, **%(params)r)\n"
    "    result = _rep.generate_generic_data_desc()\n"
    "except RuntimeError as ex:\n"
    "    result = f'Error during import: {ex}'.replace(%(path)r, %(name)r)\n")


def _blenders_import_test(b, fmt, op, title, fixed):
    """Blender's import test for `fmt`, in the app; returns the files whose report differs from
    Blender's reference, each with its first differing lines."""
    src = os.path.join(IO_TESTS, fmt)
    root = os.path.join(usd._mac_dir(b), FOLDER, "suite")
    folder = os.path.join(root, fmt)
    if os.path.exists(folder):
        shutil.rmtree(folder)
    shutil.copytree(src, folder, ignore=shutil.ignore_patterns("reference"))
    # (Two of Blender's FBX files use the pictures of `io_tests/blend_scene/textures`, by a relative
    # path: that folder beside it, as in Blender's tree.)
    pictures = os.path.join(root, "blend_scene", "textures")
    if not os.path.exists(pictures):
        shutil.copytree(os.path.join(IO_TESTS, "blend_scene", "textures"), pictures)
    empty = os.path.join(root, "empty.blend")
    shutil.copyfile(os.path.join(IO_TESTS, "empty.blend"), empty)
    out = os.path.join(b.docs, "run", "io_report_" + fmt)
    os.makedirs(out, exist_ok=True)
    with open(IO_REPORT, encoding="utf-8") as f:
        source = f.read()
    assert source.count("from . import global_report\n") == 1, "io_report.py's imports changed"
    with open(os.path.join(out, "sk_io_report.py"), "w", encoding="utf-8") as f:
        f.write(source.replace("from . import global_report\n", "global_report = None\n"))

    names = sorted(n for n in os.listdir(src) if n.endswith("." + fmt))
    assert names, "no %s files in %s" % (fmt, src)
    faults = []
    for name in names:
        params = {}
        params_path = os.path.join(src, os.path.splitext(name)[0] + ".json")
        if os.path.exists(params_path):
            with open(params_path, encoding="utf-8") as f:
                params = json.load(f)
        params = dict(fixed, **params)
        path = os.path.join(folder, name)
        try:
            assert b.py(SUITE_OPEN % empty, timeout=60.0, window=False) == 0, "empty.blend not empty"
            got = b.py(SUITE_RUN % {"out": out, "title": title, "dir": folder, "op": op,
                                    "path": path, "params": params, "name": name}, timeout=120.0)
        except Exception as ex:
            raise AssertionError("%s: the app failed on it (%d of %d; "
                                 "before it: %d differed): %s" % (name, names.index(name) + 1,
                                                                  len(names), len(faults), ex))
        ref_path = os.path.join(src, "reference", os.path.splitext(name)[0] + ".txt")
        ref = ""
        if os.path.exists(ref_path):
            with open(ref_path, encoding="utf-8") as f:
                ref = f.read().replace("\r\n", "\n")
        if got != ref:
            diff = [l for l in difflib.unified_diff(ref.splitlines(), got.splitlines(), "reference",
                                                    "the app", n=0, lineterm="")
                    if not l.startswith(("---", "+++", "@@"))]
            faults.append("%s: %s" % (name, " | ".join(diff[:4])))
    return names, faults


def test_blenders_fbx_import_test_runs_in_the_app(b):
    """`wm.fbx_import`, the C++ importer File > Import offers, on every FBX file of Blender's
    (`tests/files/io_tests/fbx`), as `io_fbx_import_test.py` runs it: `import_subdivision=True`,
    `use_custom_props=True`, the file's `.json`; its report the reference's, line for line."""
    usd._selector_closed(b)
    names, faults = _blenders_import_test(b, "fbx", "fbx_import", "FBX Import",
                                          {"import_subdivision": True, "use_custom_props": True})
    assert not faults, "%d of %d of Blender's FBX files import differently in the app:\n  %s" % (
        len(faults), len(names), "\n  ".join(faults[:25]))

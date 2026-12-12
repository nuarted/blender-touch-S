# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""One Import (-=S=-, editors, 12-09; the user's "Yes, build it"): the top row's Import shows the
picker at once, for any file; the importer comes from the files' endings through Blender's file
handlers, as Blender's drop finds it (`io_drop_import_file.cc`); its Import sheet has a Type row
on top, every importer of Blender's Import menu (`TOPBAR_MT_file_import`, the add-ons' too), and
a Type changed there imports with the other importer, the files kept. An ending no importer
takes: Type unset, Import off until one is chosen, no alert.

Every handler's endings are read from Blender's sources here (`file_extensions_str` in
`source/blender/editors/io/*.cc`, `bl_file_extensions` in the add-ons), never written down: a
handler added or changed shows here. Each is tried with one of Blender's own test files where
`tests/files` has one, else a file named so (the sheet is checked and cancelled, nothing is read).
`test_import_menu.py` imports Blender's files by this route and checks what they make."""

import glob
import os
import re
import time

import test_core
import test_usd as usd

picker = usd.picker

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", "..", ".."))
FILES = os.path.join(ROOT, "tests", "files")
FOLDER = "one_import"  # (Under the bench's Documents/usd_bench.)
TYPE = "files.import_type"
ANY = "sharit_ot_import_any"

# A unit cube, as `test_sheet_options.py` writes one.
CUBE_OBJ = """v -0.5 -0.5 -0.5
v 0.5 -0.5 -0.5
v 0.5 0.5 -0.5
v -0.5 0.5 -0.5
v -0.5 -0.5 0.5
v 0.5 -0.5 0.5
v 0.5 0.5 0.5
v -0.5 0.5 0.5
f 1 2 3 4
f 5 8 7 6
f 1 5 6 2
f 2 6 7 3
f 3 7 8 4
f 5 1 4 8
"""

# A two-bone BVH, the smallest the format allows.
BVH = """HIERARCHY
ROOT Hips
{
  OFFSET 0.0 0.0 0.0
  CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation
  JOINT Spine
  {
    OFFSET 0.0 1.0 0.0
    CHANNELS 3 Zrotation Xrotation Yrotation
    End Site
    {
      OFFSET 0.0 1.0 0.0
    }
  }
}
MOTION
Frames: 2
Frame Time: 0.041667
0.0 0.0 0.0 0.0 0.0 0.0 0.0 0.0 0.0
0.0 0.0 0.0 0.0 0.0 0.0 10.0 0.0 0.0
"""

EMPTY = ("for _c in (bpy.data.objects, bpy.data.meshes, bpy.data.materials, bpy.data.curves,\n"
         "           bpy.data.armatures, bpy.data.actions, bpy.data.grease_pencils,\n"
         "           bpy.data.images):\n"
         "    for _d in list(_c):\n"
         "        _c.remove(_d)\n"
         "result = len(bpy.data.objects)")
KINDS = "result = sorted(o.type for o in bpy.data.objects)"


def _handlers_from_sources():
    """{handler idname: [its importer ("wm.obj_import"), [endings]]} as Blender's sources declare
    them."""
    out = {}
    for path in glob.glob(os.path.join(ROOT, "source", "blender", "editors", "io", "*.cc")):
        text = open(path, encoding="utf-8").read()
        for block in re.findall(r"FileHandlerType>\(\);(.*?)file_handler_add\(", text, re.S):
            name = re.search(r'idname, "([^"]+)"', block)
            ends = re.search(r'file_extensions_str, "([^"]+)"', block)
            op = re.search(r'import_operator, "(\w+)_OT_(\w+)"', block)
            if name and ends and op:
                out[name.group(1)] = [op.group(1).lower() + "." + op.group(2),
                                      ends.group(1).split(";")]
    for path in glob.glob(os.path.join(ROOT, "scripts", "addons_core", "*", "__init__.py")):
        text = open(path, encoding="utf-8").read()
        for cls in re.findall(r"class (\w+)\(bpy\.types\.FileHandler\):(.*?)\n(?=\S)", text, re.S):
            name = re.search(r'bl_idname = "([^"]+)"', cls[1])
            ends = re.search(r'bl_file_extensions = "([^"]+)"', cls[1])
            op = re.search(r'bl_import_operator = "([^"]+)"', cls[1])
            if name and ends and op:
                out[name.group(1)] = [op.group(1), ends.group(1).split(";")]
    return out


def _test_file(ending):
    """One of Blender's test files with this ending (the smallest), or None."""
    found = [p for p in glob.glob(os.path.join(FILES, "**", "*" + ending), recursive=True)
             if "reference" not in p.split(os.sep)]
    return min(found, key=os.path.getsize) if found else None


def _place(b, name, content=None, source=None):
    """`name` in the bench's folder (Blender's file copied, or `content` written); its path as
    `pick:` takes it."""
    folder = os.path.join(usd._mac_dir(b), FOLDER)
    os.makedirs(folder, exist_ok=True)
    dest = os.path.join(folder, name)
    if source:
        with open(source, "rb") as src, open(dest, "wb") as out:
            out.write(src.read())
    else:
        with open(dest, "w") as out:
            out.write(content or "")
    return "usd_bench/%s/%s" % (FOLDER, name)


def _import_picks(b, *paths):
    """The top row's Import tapped and `paths` picked; the picker asked for any file of
    #SHARIT_OT_import_any."""
    usd._selector_closed(b)
    b.tap(usd._top_button(b, "Import"))
    selector = picker.wait_selector(b, "open files")
    assert selector.lower().startswith("open files for " + ANY), selector
    assert "extensions any" in selector and "public.item" in selector, selector
    assert picker.files(b, "pick:" + ";".join(paths)).startswith("picked")
    b.wait_until(lambda: b.find(ident=TYPE), timeout=8.0, what="the Import sheet's Type row")
    b.wait_at_rest()


def _sheet(b):
    """The settings sheet's state: "settings sheet '<title>', confirm 'Import', file import for
    <operator>; type <operator or none>[, confirm off], rows shown; ..."."""
    return test_core._header_step(b, "settings:read")


def _type_menu(b, pick=None):
    """The Type row's menu (once the sheet has slid in: until then no control is under the
    point), its item `pick` picked."""
    end = time.time() + 8.0
    while True:
        try:
            return b.system_menu(b.one(ident=TYPE), pick=pick)
        except AssertionError as e:
            sliding = "no control with a menu there" in str(e) or "cannot reach" in str(e)
            if not sliding or time.time() > end:
                raise
            time.sleep(0.3)


def _type_items(b):
    return _type_menu(b)


def _type_shown(b):
    """The Type row's shown importer (its value as VoiceOver reads it); None while unset."""
    return b.one(ident=TYPE).get("v") or None


def _choose_type(b, label):
    _type_menu(b, pick=label)
    b.wait_until(lambda: _type_shown(b) == label and "rows shown" in _sheet(b), timeout=8.0,
                 what="the sheet for %r" % label)
    b.wait_at_rest()


def _press_import(b):
    b.tap(usd._sheet_button(b, "Import"))
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=30.0,
                 what="the import done")
    time.sleep(0.5)


def _cancel(b):
    """The sheet's Cancel (the system's icon item, no label to find it by: pressed as it is)."""
    assert test_core._header_step(b, "settings:cancel") == "pressed"
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=10.0,
                 what="the sheet cancelled")


def _menu_labels(b):
    """File > Import's rows (by touch, the menu closed after)."""
    rows = [r.text for r in usd._menu_rows(b, "Import") if r.text]
    for _ in range(4):
        if not b.find(cls=usd.MENU_ROW):
            break
        b.tap(b.view3d_point(0.9, 0.85), settle=0.6)
    assert not b.find(cls=usd.MENU_ROW), "the menus stayed open"
    return rows


def _idname(op):
    """"import_scene.gltf" or "WM_OT_obj_import" as the sheet's state writes it."""
    return op.upper().replace(".", "_OT_", 1) if "." in op else op


def test_the_top_rows_import_shows_the_picker_at_once_for_any_file(b):
    """No menu of formats first: the picker, any file; cancelled, nothing is left waiting."""
    usd._selector_closed(b)
    b.tap(usd._top_button(b, "Import"))
    selector = picker.wait_selector(b, "open files")
    assert selector.lower().startswith("open files for " + ANY), selector
    assert "extensions any" in selector and "picker types public.item" in selector, selector
    assert not b.find(contains="(.obj)", cls=usd.MENU_ROW), "a menu of formats showed"
    assert picker.files(b, "cancel").startswith("cancel")
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=5.0,
                 what="the selector gone")


def test_the_type_menu_offers_every_importer_of_the_import_menu(b):
    """The Type row's menu: File > Import's rows, the same labels in the same order."""
    menu = _menu_labels(b)
    assert len(menu) >= 10, menu
    _import_picks(b, _place(b, "cube.obj", CUBE_OBJ))
    items = [i["title"] for i in _type_items(b)]
    _cancel(b)
    assert items == menu, "Type offers %r; File > Import %r" % (items, menu)


def test_each_handlers_ending_finds_its_importer_and_its_options(b):
    """Every ending of every Import-menu file handler, from the sources: Type shows the handler's
    label, the sheet is its importer's (its name, its own options), Import is on."""
    handlers = _handlers_from_sources()
    assert {"IO_FH_obj", "IO_FH_fbx", "IO_FH_usd", "IO_FH_gltf2"} <= set(handlers), handlers
    info = b.py(
        "import bpy\n"
        "def _op(name):\n"
        "    mod, fn = name.split('.')\n"
        "    return getattr(getattr(bpy.ops, mod), fn)\n"
        "out = {}\n"
        "for name, (opname, _ends) in %r.items():\n"
        "    op = _op(opname)\n"
        "    rna = op.get_rna_type()\n"
        "    out[name] = [opname, bpy.types.FileHandler.label_with_extensions(name),\n"
        "                 rna.name, [p.name for p in rna.properties if p.identifier not in\n"
        "                 ('rna_type', 'filepath', 'directory', 'files', 'filename') and\n"
        "                 not p.identifier.startswith('filter_') and not p.is_hidden]]\n"
        "result = out" % handlers)
    menu = set(_menu_labels(b))
    takers = {}  # (ending: the handlers that take it, of the Import menu's importers)
    for handler, (_op, endings) in sorted(handlers.items()):
        if handler in info and info[handler][1] in menu:
            for ending in endings:
                takers.setdefault(ending, []).append(handler)
    faults = []
    tried = 0
    for ending, those in sorted(takers.items()):
        # (A shared ending, .svg: any of its handlers; which comes first is the next test's.)
        source = _test_file(ending)
        name = "probe" + ending if source is None else "blender_" + os.path.basename(source)
        _import_picks(b, _place(b, name, "", source))
        state = _sheet(b)
        shown = _type_shown(b)
        rows = picker.files(b, "rows")
        tried += 1
        found = [h for h in those if info[h][1] == shown]
        if not found:
            faults.append("%s: Type %r, not one of %r" % (name, shown, [info[h][1] for h in those]))
        else:
            op, label, title, options = info[found[0]]
            if ("for %s; type %s" % (_idname(op), _idname(op))).lower() not in state.lower():
                faults.append("%s: the sheet %r is not %s's" % (name, state, op))
            if "confirm off" in state:
                faults.append("%s: Import is off" % name)
            if not b.find(text=title):
                faults.append("%s: no %r title" % (name, title))
            if name not in rows:
                faults.append("%s: the rows don't name the file: %r" % (name, rows[:200]))
            if options and not any(o in rows for o in options):
                faults.append("%s: none of %s's options in the rows %r" % (name, op, rows[:200]))
        _cancel(b)
    assert tried >= 12, "only %d endings tried" % tried
    assert not faults, "\n  ".join(faults)


def test_a_shared_ending_takes_blenders_first_and_the_other_by_type(b):
    """.svg: both Grease Pencil's SVG importer and the SVG as Curves add-on take it. Blender's
    first handler (Grease Pencil, registered first) comes up; Type changed to SVG as Curves, the
    same file imports as curves."""
    gp = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_grease_pencil_svg')")
    curves = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_svg_as_curves')")
    source = _test_file(".svg")
    assert source, "no .svg among Blender's test files"
    assert b.py(EMPTY) == 0
    _import_picks(b, _place(b, "shared.svg", source=source))
    assert _type_shown(b) == gp, _type_shown(b)
    _choose_type(b, curves)
    assert "type IMPORT_CURVE_OT_svg" in _sheet(b), _sheet(b)
    assert "shared.svg" in picker.files(b, "rows")
    _press_import(b)
    kinds = b.py(KINDS)
    assert kinds and set(kinds) == {"CURVE"}, "made %r, not curves" % kinds


def test_an_ending_no_importer_takes_leaves_type_unset_and_import_off(b):
    """A cube's OBJ text named `cube.txt`: no alert, Type unset, Import off; Wavefront OBJ chosen,
    Import on and the cube comes in."""
    obj = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_obj')")
    assert b.py(EMPTY) == 0
    _import_picks(b, _place(b, "cube.txt", CUBE_OBJ))
    assert test_core._header_step(b, "dialog:read") == "no alert"
    state = _sheet(b)
    assert "type none" in state and "confirm off" in state, state
    assert _type_shown(b) is None
    assert "cube.txt" in picker.files(b, "rows")
    assert picker.files(b, "save").endswith("FAIL"), "Import pressed with no Type"
    _choose_type(b, obj)
    state = _sheet(b)
    assert "type WM_OT_obj_import" in state and "confirm off" not in state, state
    assert "cube.txt" in picker.files(b, "rows")
    _press_import(b)
    assert b.py(KINDS) == ["MESH"]


def test_type_changed_by_hand_imports_with_the_other_importer(b):
    """An OBJ's Type changed to STL and back: each time the sheet is the chosen importer's, the
    file kept; Imported, Blender's OBJ importer read it (a cube: 8 points, 6 faces)."""
    obj = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_obj')")
    stl = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_stl')")
    assert b.py(EMPTY) == 0
    _import_picks(b, _place(b, "by_hand.obj", CUBE_OBJ))
    assert _type_shown(b) == obj
    _choose_type(b, stl)
    assert "type WM_OT_stl_import" in _sheet(b), _sheet(b)
    assert b.find(text=b.py("result = bpy.ops.wm.stl_import.get_rna_type().name"))
    assert "by_hand.obj" in picker.files(b, "rows")
    _choose_type(b, obj)
    assert "type WM_OT_obj_import" in _sheet(b), _sheet(b)
    assert picker.files(b, "set:global_scale=2.0") == "set"
    _press_import(b)
    size = b.py("o = bpy.data.objects[0]\n"
                "result = [len(o.data.vertices), len(o.data.polygons), round(o.dimensions.x, 3)]")
    assert size == [8, 6, 2.0], size


def test_an_importer_with_no_handler_is_reached_by_its_type(b):
    """Motion Capture (.bvh) has no file handler: a .bvh comes up with Type unset; chosen, it
    imports the armature (every importer of the Import menu stays reachable)."""
    bvh = [l for l in _menu_labels(b) if "(.bvh)" in l]
    assert len(bvh) == 1, bvh
    assert b.py(EMPTY) == 0
    _import_picks(b, _place(b, "walk.bvh", BVH))
    assert "type none" in _sheet(b)
    _choose_type(b, bvh[0])
    assert "type IMPORT_ANIM_OT_bvh" in _sheet(b), _sheet(b)
    _press_import(b)
    assert b.py(KINDS) == ["ARMATURE"]


def test_files_of_different_kinds_import_as_blenders_drop_does(b):
    """An OBJ and an STL picked together: Blender's first handler that takes one (OBJ) gets the
    files it takes; the STL is named as left out; the OBJ's cube alone comes in."""
    obj = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_obj')")
    stl_source = _test_file(".stl")
    assert b.py(EMPTY) == 0
    _import_picks(b, _place(b, "mixed.obj", CUBE_OBJ), _place(b, "mixed.stl", source=stl_source))
    assert _type_shown(b) == obj
    rows = picker.files(b, "rows")
    assert "mixed.obj" in rows and "mixed.stl" not in rows, rows
    status = test_core._header_step(b, "status:read")
    assert "mixed.stl" in status, status
    _press_import(b)
    assert b.py("result = [o.name for o in bpy.data.objects]") == ["mixed"]

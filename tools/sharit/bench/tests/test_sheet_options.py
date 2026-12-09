# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An option set in an Import or Save sheet reaches the operator (the master's order, 12-08:
a panel-engine change must not pass without it).

The sheets show the waiting operator's own properties through the panel engine
(`sharit_files.mm`: `import_rows_build`, `save_rows_build`, `panel_rows_view` with the
operator's properties as the rows' node). After a native-panel change on 12-08 kept that node
only by a name, which an operator's properties have none of, every option row lost its target:
a value set in the sheet reached nothing and the operator ran with its defaults.

From Blender's sources: `WM_OT_obj_import` / `WM_OT_obj_export` (`io_obj.cc`): `global_scale`
scales what is read; `export_normals` off writes no `vn` lines. Each test sets the option as a
finger does (the file request's `set:`, which must answer "set"), runs the operator by the
sheet's own button, and reads the result Blender made."""

import os

import test_usd as usd

picker = usd.picker

CUBE_OBJ = """o Cube
v -0.5 -0.5 -0.5
v 0.5 -0.5 -0.5
v 0.5 0.5 -0.5
v -0.5 0.5 -0.5
v -0.5 -0.5 0.5
v 0.5 -0.5 0.5
v 0.5 0.5 0.5
v -0.5 0.5 0.5
f 1 4 3 2
f 5 6 7 8
f 1 2 6 5
f 2 3 7 6
f 3 4 8 7
f 4 1 5 8
"""
OBJ = "Wavefront OBJ (.obj)"


def _pick(b, menu):
    rows = usd._menu_rows(b, menu)
    found = [r for r in rows if r.text == OBJ]
    assert found, [r.text for r in rows]
    b.tap(found[0])


def test_an_option_set_in_the_import_sheet_reaches_the_importer(b):
    """Import, then Wavefront OBJ: a unit cube picked; Scale 2 set in the Import sheet; Import
    tapped: the cube comes in 2 units wide."""
    usd._selector_closed(b)
    with open(os.path.join(usd._mac_dir(b), "sheet_in.obj"), "w") as f:
        f.write(CUBE_OBJ)
    usd._empty_scene(b)
    _pick(b, "Import")
    picker.wait_selector(b, "open file")
    assert picker.files(b, "pick:usd_bench/sheet_in.obj").startswith("picked")
    b.wait_until(lambda: b.find(text="Import Wavefront OBJ"), timeout=6.0, what="the Import sheet")
    answer = picker.files(b, "set:global_scale=2.0")
    assert answer == "set", "the sheet's Scale: %r" % answer
    b.tap(usd._sheet_button(b, "Import"))
    b.wait_until(lambda: b.py("result = len(bpy.data.objects)") == 1, timeout=8.0,
                 what="the cube imported")
    got = b.py("result = [round(v, 3) for v in bpy.data.objects[0].dimensions]")
    assert got == [2.0, 2.0, 2.0], "imported at %r: the sheet's Scale did not reach it" % (got,)


def test_an_option_set_in_the_save_sheet_reaches_the_exporter(b):
    """Export, then Wavefront OBJ: Normals off in the Save sheet; Save tapped: the file has no
    normals (`vn`), which Blender writes by default."""
    usd._selector_closed(b)
    out = os.path.join(usd._mac_dir(b), "sheet_out.obj")
    if os.path.exists(out):
        os.remove(out)
    usd._empty_scene(b)
    b.py("bpy.ops.mesh.primitive_cube_add()\nresult = 0")
    _pick(b, "Export")
    picker.wait_selector(b, "save")
    assert picker.files(b, "name:sheet_out.obj") == "name set"
    assert picker.files(b, "folder:usd_bench") == "folder set"
    answer = picker.files(b, "set:export_normals=False")
    assert answer == "set", "the sheet's Normals: %r" % answer
    b.tap(usd._sheet_button(b, "Save"))
    b.wait_until(lambda: os.path.exists(out) and os.path.getsize(out) > 0, timeout=10.0,
                 what="the .obj written")
    with open(out) as f:
        lines = f.read().splitlines()
    assert any(l.startswith("v ") for l in lines), lines[:20]
    assert not any(l.startswith("vn ") for l in lines), \
        "normals written: the sheet's Normals did not reach the exporter"


def test_an_import_sheet_goes_when_its_operator_is_ended_elsewhere(b):
    """The Import sheet up, a file load (a script's, not the sheet's buttons) ends the waiting
    importer, which Blender frees: the sheet goes by itself, nothing is imported, and the app
    goes on (its rows read that operator's properties)."""
    usd._selector_closed(b)
    with open(os.path.join(usd._mac_dir(b), "sheet_in.obj"), "w") as f:
        f.write(CUBE_OBJ)
    usd._empty_scene(b)
    _pick(b, "Import")
    picker.wait_selector(b, "open file")
    assert picker.files(b, "pick:usd_bench/sheet_in.obj").startswith("picked")
    b.wait_until(lambda: b.find(text="Import Wavefront OBJ"), timeout=6.0, what="the Import sheet")
    b.py("bpy.ops.wm.read_homefile()\nresult = 0")
    b.wait_until(lambda: not b.find(text="Import Wavefront OBJ"), timeout=6.0,
                 what="the Import sheet gone with its operator")
    assert picker.files(b, "read").startswith("none"), picker.files(b, "read")
    assert "sheet_in" not in str(b.py("result = [o.name for o in bpy.data.objects]"))

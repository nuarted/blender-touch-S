# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The system picker takes any file; the operator's endings are checked after the pick (the
user's bug, 12-09: in Google Drive every OBJ was greyed out, so nothing could be imported).

`UIDocumentPickerViewController` dims every file whose type, AS ITS FILE PROVIDER REPORTS IT,
conforms to none of the types it was given. Apple's providers type a file by its name's
extension. Google Drive, Dropbox and OneDrive report their own type (a MIME type), so a picker
given `typeWithFilenameExtension:@"obj"` dimmed every file there. Now the picker is asked for
`public.item` (a folder picker for `public.folder`), and `sharit_files.mm`'s `answer_picked` checks
the file's name, in any case, against the endings the operator's own filter takes (the File
Browser's reading of `filter_glob` and `filter_*`). The system's answer and the bench's `pick:`
both go through it, so these tests hold the real check.

A file no ending fits: an alert names it and the endings, "Choose Another" shows the picker again
for the same operator, and "Cancel" ends the operator as the picker's Cancel does. Several files,
some fitting: those go on, and the others are named in one report.

Only the user's iPad can show Google Drive itself; the bench can't put a file in another
provider."""

import os
import shutil
import time

import test_core as core
import test_import_menu as im
import test_usd as usd

picker = usd.picker

# Each operator that opens a file through the picker, as File > Import, Open, Image > Open and
# Link / Append invoke it; the kind its read starts with. (`import_scene.gltf` is the glTF
# add-on's importer, on in the factory settings.)
OPENERS = (
    ("wm.obj_import", "open"),
    ("wm.fbx_import", "open"),
    ("wm.stl_import", "open"),
    ("wm.ply_import", "open"),
    ("wm.usd_import", "open"),
    ("import_scene.gltf", "open"),
    ("wm.open_mainfile", "open"),
    ("image.open", "open"),
    ("wm.link", "library"),
    ("wm.append", "library"),
)


def _invoke(b, idname):
    b.py("bpy.ops.%s('INVOKE_DEFAULT')\nresult = None" % idname)


def _dialog(b):
    return core._header_step(b, "dialog:read")


def _press(b, title):
    assert core._header_step(b, "dialog:button:" + title) == "pressed", "no %r button" % title


def _folder(b):
    folder = os.path.join(usd._mac_dir(b), "picker_any")
    os.makedirs(folder, exist_ok=True)
    return folder


def _objects(b):
    return b.py("result = sorted(o.name for o in bpy.data.objects)")


def _obj_import_shown(b):
    """File > Import > Wavefront (.obj) by touch, up to the picker's stand-in."""
    label = b.py("result = bpy.types.FileHandler.label_with_extensions('IO_FH_obj')")
    rows = usd._menu_rows(b, "Import")
    found = [r for r in rows if r.text == label]
    assert len(found) == 1, "Import's rows for %r: %r" % (label, [r.text for r in rows])
    b.tap(found[0])
    return picker.wait_selector(b, "open file")


def test_every_picker_that_opens_a_file_asks_for_any_file(b):
    """The read names the types the picker was asked for: `public.item` for each importer, Open,
    Image > Open and Link / Append. The endings each operator takes are still read from its own
    filter (OBJ's `filter_glob`, "*.obj;*.mtl", `io_obj.cc`)."""
    usd._selector_closed(b)
    seen = []
    for idname, kind in OPENERS:
        _invoke(b, idname)
        answer = picker.wait_selector(b, kind)
        seen.append((idname, answer))
        picker.files(b, "cancel")
        b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=6.0,
                     what="%s's selector gone" % idname)
        assert "; picker types public.item;" in answer, "%s: %s" % (idname, answer)
    obj = dict(seen)["wm.obj_import"]
    assert "extensions obj mtl;" in obj, "OBJ's endings are not its filter's: %s" % obj


def test_an_obj_named_in_capitals_imports_as_one_in_small_letters(b):
    """`ALL_QUADS.OBJ` (Blender's `all_quads.obj` copied under that name): the sheet, then Import,
    then what Blender made is Blender's reference for `all_quads.obj`."""
    usd._selector_closed(b)
    folder = _folder(b)
    shutil.copyfile(os.path.join(im.IO_TESTS, "obj", "all_quads.obj"),
                    os.path.join(folder, "ALL_QUADS.OBJ"))
    assert b.py(im.EMPTY) == [0, 0, 0]
    _obj_import_shown(b)
    assert picker.files(b, "pick:usd_bench/picker_any/ALL_QUADS.OBJ").startswith("picked")
    title = b.py("result = bpy.ops.wm.obj_import.get_rna_type().name")
    b.wait_until(lambda: b.find(text=title), timeout=6.0, what="the %r sheet" % title)
    assert _dialog(b) == "no alert", "an alert came up: %s" % _dialog(b)
    b.tap(usd._sheet_button(b, "Import"))
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=30.0,
                 what="the selector done")
    import json
    made = json.loads(b.py("import json\n" + im.MADE))
    faults = im._compare(made, im._reference("obj", "all_quads.obj"))
    assert not faults, "ALL_QUADS.OBJ: %s" % faults


def _wrong_file_asked(b):
    """OBJ's picker answered with a text file: the alert, the operator still waiting."""
    usd._selector_closed(b)
    folder = _folder(b)
    with open(os.path.join(folder, "notes.txt"), "w") as f:
        f.write("not a mesh\n")
    before = _objects(b)
    _obj_import_shown(b)
    assert picker.files(b, "pick:usd_bench/picker_any/notes.txt").startswith("picked")
    b.wait_until(lambda: "notes.txt" in _dialog(b), timeout=6.0,
                 what="the alert about notes.txt (%r)" % _dialog(b))
    asked = _dialog(b)
    assert ".obj or .mtl" in asked and "Choose Another" in asked and "Cancel" in asked, asked
    state = picker.files(b, "read")
    assert state.startswith("open files for WM_OT_obj_import"), \
        "the operator stopped waiting under the alert: %s" % state
    assert _objects(b) == before, "something was imported: %r" % _objects(b)
    return state


def test_a_wrong_file_is_named_and_choose_another_shows_the_picker_again(b):
    state = _wrong_file_asked(b)
    shown = int(state.split("(picker ")[1].split(")")[0])
    _press(b, "Choose Another…")
    b.wait_until(lambda: "(picker %d)" % (shown + 1) in picker.files(b, "read"), timeout=6.0,
                 what="a second picker (%r)" % picker.files(b, "read"))
    again = picker.files(b, "read")
    assert again.startswith("open files for WM_OT_obj_import"), again
    assert "system picker shown" in again, again
    assert "picker_any" in again.split("starts in '")[1], "not in the file's folder: %s" % again
    picker.files(b, "cancel")
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=6.0,
                 what="the selector gone")


def test_a_wrong_file_cancelled_ends_the_import_with_nothing_waiting(b):
    _wrong_file_asked(b)
    _press(b, "Cancel")
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=6.0,
                 what="the selector gone (%r)" % picker.files(b, "read"))
    assert "; 0 native selectors waiting" in picker.files(b, "read"), picker.files(b, "read")
    time.sleep(0.5)
    assert _dialog(b) == "no alert", "an alert is still up: %s" % _dialog(b)


def test_two_picked_one_wrong_the_right_one_imports_and_the_other_is_named(b):
    """OBJ's importer takes several files (its `files`): `all_quads.obj` and `notes.txt` picked
    together. The sheet names the OBJ alone, Import makes its cube, and a report names the text
    file."""
    usd._selector_closed(b)
    folder = _folder(b)
    shutil.copyfile(os.path.join(im.IO_TESTS, "obj", "all_quads.obj"),
                    os.path.join(folder, "all_quads.obj"))
    with open(os.path.join(folder, "notes.txt"), "w") as f:
        f.write("not a mesh\n")
    assert b.py(im.EMPTY) == [0, 0, 0]
    _obj_import_shown(b)
    assert picker.files(b, "pick:usd_bench/picker_any/all_quads.obj;usd_bench/picker_any/notes.txt") \
        .startswith("picked")
    title = b.py("result = bpy.ops.wm.obj_import.get_rna_type().name")
    b.wait_until(lambda: b.find(text=title), timeout=6.0, what="the %r sheet" % title)
    rows = picker.files(b, "rows")
    assert "all_quads.obj" in rows and "notes.txt" not in rows, rows
    b.wait_until(lambda: "notes.txt" in core._header_step(b, "status:read"), timeout=6.0,
                 what="a report naming notes.txt (%r)" % core._header_step(b, "status:read"))
    assert ".obj or .mtl" in core._header_step(b, "status:read")
    b.tap(usd._sheet_button(b, "Import"))
    b.wait_until(lambda: _objects(b) == ["Cube"], timeout=30.0,
                 what="the cube alone imported (%r)" % _objects(b))

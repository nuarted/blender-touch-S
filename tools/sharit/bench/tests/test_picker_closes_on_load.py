# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A file selector's own window goes with its operator (-=S=- editors, 12-09, `sharit_files.mm`,
`files_sheet_watch`). A file opened while the system's picker or a library's contents stand over
the app ("Open in -=S=-" from Files beside it, an add-on loading one) frees the operator they were
for: left up, the picker still took a person's pick and dropped it without a word, and covered
every touch. Now nothing waits, nothing covers the app, and the next Import works.

The load is the one Blender makes for a document opened from outside the app (`wm_window.cc`,
GHOST_kEventOpenMainFile from `GHOST_SystemIOS.mm`'s openURLContexts: `wm.open_mainfile` invoked
with no file selector); the bench cannot hand the app a URL, so it makes the same call."""

import time

import test_modifier_reach as picker

NAME = "usd_bench/closes_on_load.blend"
SAVE = ("import bpy, os\n"
        "_p = os.path.join(os.path.expanduser('~/Documents'), %r)\n"
        "os.makedirs(os.path.dirname(_p), exist_ok=True)\n"
        "bpy.ops.wm.save_as_mainfile(filepath=_p, copy=True)\n"
        "result = _p\n" % NAME)
OPEN = ("import bpy\n"
        "bpy.ops.wm.open_mainfile('INVOKE_DEFAULT', filepath=%r, display_file_selector=False)\n"
        "result = None\n")


def _saved(b):
    """The factory file, saved as a copy under Documents: the file to open."""
    path = b.py(SAVE)
    assert path.endswith(NAME), path
    return path


def _covered(b):
    time.sleep(0.8)
    assert not b.one(ident="tools-toggle").reachable, \
        "the selector's window leaves the Tools button reachable: the test proves nothing"


def _opened_under(b, path):
    b.py(OPEN % path)
    b.wait_until(lambda: b.py("import bpy\nresult = bpy.data.filepath") == path, timeout=10.0,
                 what="the file opened")
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=6.0,
                 what="nothing waiting after the load (%s)" % picker.files(b, "read"))
    time.sleep(0.8)
    tools = b.one(ident="tools-toggle")
    assert tools.reachable, "after the load a touch cannot reach the Tools button: %r" % tools


def _import_works(b):
    """The top row's Import: the picker for any file, and its Cancel."""
    b.tap(b.one(text="Import", cls="SKButton"))
    shown = picker.wait_selector(b, "open files")
    assert shown.startswith("open files for SHARIT_OT_import_any") and \
        "; system picker shown" in shown, shown
    assert picker.files(b, "cancel") == "cancelled"
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=5.0,
                 what="the picker gone")


def test_a_file_opened_under_the_picker_closes_it_and_the_next_import_works(b):
    path = _saved(b)
    b.tap(b.one(text="Import", cls="SKButton"))
    shown = picker.wait_selector(b, "open files")
    assert "; system picker shown" in shown, shown
    _covered(b)
    _opened_under(b, path)
    _import_works(b)


def test_a_file_opened_under_a_librarys_contents_closes_them(b):
    """Link: the picker's answer is a .blend, whose contents then stand in the selector's own
    window."""
    path = _saved(b)
    b.py("import bpy\nbpy.ops.wm.link('INVOKE_DEFAULT')\nresult = None")
    picker.wait_selector(b, "library")
    assert picker.files(b, "pick:" + NAME).startswith("picked")
    b.wait_until(lambda: not picker.files(b, "library").startswith("no library list"),
                 timeout=6.0, what="the library's contents")
    _covered(b)
    _opened_under(b, path)
    _import_works(b)

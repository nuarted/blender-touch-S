# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Decision 40 in four editors the drawer shows (the master, 12-10): Blender's own footer, sidebar
and dataset tree no longer show in Touch, and each is reached natively.

- The Dope Sheet's playback footer: its header's playback groups in every mode (Play plays).
- The Spreadsheet's footer: its rows and columns in the pane's bar; its dataset tree: the header's
  pickers (Domain sets Blender's domain); full screen, Editors > Blender's Toolbar opens the tree.
- The File Browser's Directory Path bar: its header's path group (Parent Folder goes up).
- The Dope Sheet's sidebar in the drawer: full screen, Editors > Blender's Sidebar opens it.

The editor's own document (the table, the console, the text, the file list) is content, as the
node canvas is (`layout_check.CONTENT`), and not counted here."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_drawer_headers as dh  # noqa: E402
import workspace_steps as steps  # noqa: E402
from layout_check import CONTENT, ledger_name  # noqa: E402
from workspace_steps import MENU_ROW  # noqa: E402

DETAIL = dh.BAR + ".detail"


def _drawn(b):
    """Decision 40's ledger now, the editors' documents left out."""
    return sorted(n for n in (ledger_name(r) for r in b.blender_drawn())
                  if not n.startswith(CONTENT))


def _in_drawer(b, workspace, label):
    steps.switch_workspace(b, workspace)
    dh._pick_for_drawer(b, label)


def _bar_button(b, text, cls="SK*"):
    """A control of the drawer bar's header by its label, scrolled to if it lies off."""
    for _ in range(10):
        bar = b.one(ident=dh.BAR)
        found = [v for v in b.find(cls=cls, inside=bar, shown=False)
                 if (v.get("l") or v.get("t")) == text and
                 v.cls in ("SKButton", "SKToggleButton", "SKPullDownButton")]
        assert found, "no %r in the drawer's bar" % text
        v = found[0]
        if v.reachable and v.shown_fully:
            return v
        # The bar's groups scroll sideways: a finger drags them toward it, as a person does.
        lanes = [s for s in b.find(cls="UIScrollView", inside=bar, refresh=False)
                 if b._is_inside(v, s, b.views(refresh=False))]
        assert lanes, "%r lies off the bar with nothing to scroll it" % text
        x, y, w, h = lanes[0].visible
        cy = y + h / 2.0
        if v.frame[0] > x + w / 2.0:
            b.drag((x + w * 0.8, cy), (x + w * 0.3, cy), ms=350, end_hold_ms=250, settle=0.2)
        else:
            b.drag((x + w * 0.2, cy), (x + w * 0.7, cy), ms=350, end_hold_ms=250, settle=0.2)
        b.wait_still(lanes[0])
    raise AssertionError("%r never came into the bar" % text)


def _blenders_own(b, text):
    """Editors > Blender's Own > `text` (the main editor's)."""
    rows = [r for r in steps.editors_list(b).get("Blender's Own", []) if r.text == text]
    assert rows, "the Editors list has no Blender's Own row %r" % text
    b.tap(rows[0])
    b.wait_gone(cls=MENU_ROW)
    time.sleep(0.6)


def _region_shown(b, space, region):
    return b.py("""
area = next(a for a in bpy.context.screen.areas if a.type == %r and a.width > 64)
r = next((r for r in area.regions if r.type == %r), None)
result = bool(r and r.width > 1 and r.height > 1)""" % (space, region))


def test_dope_sheet_in_the_drawer_shows_no_blender_footer_or_sidebar_and_plays(b):
    _in_drawer(b, "Animation", "Dope Sheet")
    drawn = _drawn(b)
    assert not [n for n in drawn if n.startswith("DOPESHEET_EDITOR/")], drawn
    b.tap(_bar_button(b, "Play"))
    try:
        b.wait_until(lambda: b.py("result = bpy.context.screen.is_animation_playing"),
                     what="the animation playing")
    finally:
        b.tap(_bar_button(b, "Pause"))
    b.wait_until(lambda: not b.py("result = bpy.context.screen.is_animation_playing"),
                 what="the animation paused")


def test_dope_sheet_full_screen_opens_blenders_sidebar_from_the_editors_list(b):
    steps.switch_workspace(b, "Animation")
    steps.full_screen(b, "Dope Sheet")
    try:
        _blenders_own(b, "Blender's Sidebar")
        b.wait_until(lambda: _region_shown(b, "DOPESHEET_EDITOR", "UI"),
                     what="the Dope Sheet's sidebar")
        _blenders_own(b, "Blender's Sidebar")
    finally:
        steps.full_screen_back(b)


def test_spreadsheet_in_the_drawer_says_its_rows_and_picks_its_domain(b):
    _in_drawer(b, "Geometry Nodes", "Spreadsheet")
    drawn = _drawn(b)
    assert not [n for n in drawn if n.startswith("SPREADSHEET/")], drawn
    b.wait_until(lambda: (b.one(ident=DETAIL).get("t") or "").startswith("Rows: "),
                 what="the bar's line of rows and columns")
    assert "Columns: " in b.one(ident=DETAIL).get("t"), b.one(ident=DETAIL)
    space = """
area = next(a for a in bpy.context.screen.areas if a.type == 'SPREADSHEET')
result = area.spaces.active.attribute_domain"""
    was = b.py(space)
    want = "FACE" if was != "FACE" else "POINT"
    b.tap(_bar_button(b, "Domain"))
    b.tap(b.wait_at_rest(text={"FACE": "Face", "POINT": "Point"}[want], cls=MENU_ROW))
    b.wait_until(lambda: b.py(space) == want, what="the Spreadsheet's domain is " + want)
    # (Back as it was; the mesh's point domain is listed by Blender as "Vertex".)
    b.py(space.replace("result = area.spaces.active.attribute_domain",
                       "area.spaces.active.attribute_domain = %r\nresult = 0" % was))


def test_spreadsheet_full_screen_opens_its_dataset_tree_from_the_editors_list(b):
    steps.switch_workspace(b, "Geometry Nodes")
    steps.full_screen(b, "Spreadsheet")
    try:
        assert not _region_shown(b, "SPREADSHEET", "TOOLS"), "the tree shows before it is asked for"
        _blenders_own(b, "Blender's Toolbar")
        b.wait_until(lambda: _region_shown(b, "SPREADSHEET", "TOOLS"), what="the dataset tree")
        _blenders_own(b, "Blender's Toolbar")
    finally:
        steps.full_screen_back(b)


def test_file_browser_in_the_drawer_has_its_path_in_the_header(b):
    _in_drawer(b, "Shading", "File Browser")
    drawn = _drawn(b)
    assert not [n for n in drawn if n.startswith("FILE_BROWSER/")], drawn
    folder = """
area = next(a for a in bpy.context.screen.areas if a.type == 'FILE_BROWSER')
result = area.spaces.active.params.directory.decode() if isinstance(
    area.spaces.active.params.directory, bytes) else area.spaces.active.params.directory"""
    was = b.py(folder)
    b.tap(_bar_button(b, "Parent Folder"))
    b.wait_until(lambda: b.py(folder) != was, what="the File Browser one folder up")
    now = b.py(folder)
    assert len(now.rstrip("/")) < len(was.rstrip("/")), (was, now)
    # The header's Folder field says the folder Blender shows now.
    field = lambda: [v for v in b.find(cls="SHHeaderSearchField", inside=b.one(ident=dh.BAR),
                                       shown=False) if v.get("l") == "Folder"]
    b.wait_until(lambda: field() and field()[0].get("t") == now,
                 what="the Folder field saying %r (%r)" % (now, [v.get("t") for v in field()]))
    # (Back as it was. Blender's own Back, `file.previous`, the same operator the header's Back
    # runs, has no history to go back to here, from Python too.)
    b.py(folder.split("result =")[0] + "area.spaces.active.params.directory = %r.encode()\nresult = 0" % was)

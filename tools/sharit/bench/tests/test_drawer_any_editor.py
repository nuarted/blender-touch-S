# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The drawer can show any editor (the user, 12-07: "I want the drawer to kind of work with any of
my options. So if I wanted to do, let's say, a timeline there, I could ... so that the drawer I
can basically assign to whatever I could probably assign to another window in Blender").

The Editors list's "Show in the Drawer" row (under "Any Editor") opens Blender's groups of
editors (General, Animation, Scripting, Data), each its editors: every editor an area can be, as
Blender's own editor-type menu lists and groups them (the area's `ui_type`; not the 3D Viewport:
the drawer holds none; `sharit_touch_layout.mm`, `editor_types`). Picked, the drawer shows that editor: the workspace's own one of that type, else
the drawer's editor becomes it (Blender's change of an area's type), and in a workspace with no
editor for the drawer one is made under the main editor (Blender's split). Undo and Redo keep
above the drawer as before."""

import time

import workspace_steps as steps
from workspace_steps import MENU_ROW, READ_SCREEN

# Blender's own list of the editors an area can be, from the enum as an area gives it now (its
# items are made for the context, so `enum_items` from Python, which has none, is empty): the
# identifiers Blender's own error for a value not among them lists, in its order, and each one's
# name as Blender's interface shows it.
TYPES = ("import ast, re\n"
         "_a = bpy.context.window.screen.areas[0]\n"
         "try:\n"
         "    _a.ui_type = 'SHARIT_NONE'\n"
         "    _ids = []\n"
         "except TypeError as _e:\n"
         "    _ids = ast.literal_eval(re.search(r'not found in (\\(.*\\))', str(_e)).group(1))\n"
         "result = [(_i, bpy.types.UILayout.enum_item_name(_a, 'ui_type', _i)) for _i in _ids]\n")


def _rows(b):
    return [(r.text, tuple(r.frame), r) for r in b.find(cls=MENU_ROW)]


def _open_submenu(b, row):
    """Taps a row that opens a submenu; returns the submenu's rows, top to bottom (the rows that
    were not there before; not its title, a heading row, shorter than a row's 44 pt)."""
    before = {(t, f) for t, f, _ in _rows(b)}
    b.tap(row)
    b.wait_until(lambda: [x for x in _rows(b) if (x[0], x[1]) not in before], timeout=5.0,
                 what="the submenu of %r" % row.text)
    time.sleep(0.5)
    return sorted([x[2] for x in _rows(b) if (x[0], x[1]) not in before and x[1][3] >= 40],
                  key=lambda v: v.frame[1])


def _groups(b):
    """The Editors list open, its "Show in the Drawer" row's submenu: Blender's groups."""
    sections = steps.editors_list(b)
    rows = [r for r in sections.get("Any Editor", []) if r.text == "Show in the Drawer"]
    assert rows, "no Show in the Drawer row: %r" % {h: [r.text for r in rs]
                                                   for h, rs in sections.items()}
    return _open_submenu(b, rows[0])


def _every_editor(b):
    """[(group, name, checked)] in the lists' order, every group opened in turn; all closed."""
    out = []
    for group in _groups(b):
        for r in _open_submenu(b, group):
            out.append((group.text, r.text, "checked" in (r.get("v") or "")))
    steps.close_list(b)
    return out


def _pick(b, name):
    for group in _groups(b):
        rows = [r for r in _open_submenu(b, group) if r.text == name]
        if rows:
            b.tap(rows[0])
            b.wait_gone(cls=MENU_ROW)
            time.sleep(0.8)
            return
    steps.close_list(b)
    raise AssertionError("no editor %r in the drawer's lists" % name)


def _drawer_types(b):
    """The `ui_type`s of the editors on screen that are not a 3D view nor the dock's: the
    drawer's."""
    state = b.py(READ_SCREEN)
    win_w, win_h = state["window"]
    out = []
    for a in state["areas"]:
        x, y, w, h = a["rect"]
        on = x >= 0 and y >= 0 and x + w <= win_w + 1 and y + h <= win_h + 1 and w >= 64 and h >= 64
        if on and a["type"] not in ("VIEW_3D", "OUTLINER", "PROPERTIES", "TOPBAR", "STATUSBAR"):
            out.append(a["ui_type"])
    return out


def test_the_editors_list_offers_every_editor_blender_has(b):
    """In Layout the list's Any Editor rows are Blender's editor types by name, all of them but
    the 3D Viewport, in Blender's order."""
    b.reset()
    steps.switch_workspace(b, "Layout")
    want = [name for ident, name in b.py(TYPES) if ident and ident != "VIEW_3D"]
    assert len(want) >= 20, "Blender's list looks short: %r" % want
    every = _every_editor(b)
    got = [name for _, name, _ in every]
    assert got == want, "the lists %r are not Blender's %r (only ours: %r, only Blender's: %r)" % (
        got, want, [x for x in got if x not in want], [x for x in want if x not in got])
    # Blender's groups (its editor-type menu's headings), several of them.
    assert len({g for g, _, _ in every}) >= 3, every


def test_picking_timeline_graph_and_shader_editor_makes_the_drawer_that_editor(b):
    """In Layout (its drawer: the Timeline), the Graph Editor, then the Shader Editor, then the
    Timeline again: each time the drawer shows that editor, and the list ticks it."""
    b.reset()
    steps.switch_workspace(b, "Layout")
    for name, ui_type in (("Graph Editor", "FCURVES"), ("Shader Editor", "ShaderNodeTree"),
                          ("Timeline", "TIMELINE")):
        _pick(b, name)
        b.wait_until(lambda: ui_type in _drawer_types(b), timeout=5.0,
                     what="the drawer showing the %s (shows %r)" % (name, _drawer_types(b)))
        ticked = [n for _, n, checked in _every_editor(b) if checked]
        assert ticked == [name], "the list ticks %r, not %r" % (ticked, name)


def test_a_workspace_with_no_drawer_gets_one_and_undo_keeps_above_it(b):
    """Sculpting has no editor for the drawer: picking the Timeline makes one (under the main
    editor) and the drawer shows it, with Undo and Redo above the drawer's bar."""
    b.reset()
    steps.switch_workspace(b, "Sculpting")
    assert not _drawer_types(b), "Sculpting has a drawer to begin with: %r" % _drawer_types(b)
    _pick(b, "Timeline")
    b.wait_until(lambda: "TIMELINE" in _drawer_types(b), timeout=5.0,
                 what="a Timeline in the drawer (shows %r)" % _drawer_types(b))
    assert b.py("result = bpy.context.mode") == "SCULPT", "the pick left Sculpt Mode"
    bar = b.wait_for(ident="drawer.bar")
    undo = b.one(text="Redo", cls="SKButton")
    assert undo.frame[1] + undo.frame[3] <= bar.frame[1] + 0.5, (
        "Redo %r is not above the drawer's bar %r" % (undo.frame, bar.frame))

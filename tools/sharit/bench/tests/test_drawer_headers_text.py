# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Text Editor's, the Python Console's and the Info editor's native headers in the drawer's
bar (the master's order, 12-07: every Blender header drawn in the drawer gets Touch's native
header; piece 2).

From Blender's sources: `TEXT_HT_header` and `TEXT_MT_editor_menus` (`space_text.py`: View,
Text, Edit / Select / Format with a Text, Templates; the Text's `template_ID` with New and Open;
Resolve Conflict; Run Script, or Update Shader for an OSL text; line numbers, word wrap, syntax
highlighting), `CONSOLE_HT_header` (`space_console.py`: View, Console) and `INFO_HT_header`
(`space_info.py`: View, Info). Each in the drawer: its header's groups in the bar, Blender's own
header gone, and the controls work on the drawer's editor."""

import test_drawer_headers as headers
import test_drawer_headers_anim as anim
import workspace_steps as steps

ROW = anim.ROW
SPACE = anim.SPACE


def _menus(b):
    b.tap(anim._in_bar(b, text="Menus", cls="SKButton"))
    rows = anim._menu_rows(b)
    steps.close_list(b)
    return rows


def test_the_scripting_workspaces_console_has_its_header_in_the_bar(b):
    """Scripting's drawer, the Python Console: its Menus (View, Console) in the bar, Blender's
    header gone."""
    steps.switch_workspace(b, "Scripting")
    headers._pick_for_drawer(b, "Python Console")
    anim._native(b, "Python Console")
    assert _menus(b) == ["View", "Console"]


def test_the_info_editor_in_the_drawer_has_its_header(b):
    """Layout, the drawer made the Info editor: its Menus (View, Info) in the bar, Blender's
    header gone."""
    anim._layout_with(b, "Info", "INFO")
    anim._native(b, "Info")
    assert _menus(b) == ["View", "Info"]


def test_the_text_editor_in_the_drawer_makes_a_text_and_runs_its_header(b):
    """Layout, the drawer made the Text Editor (no Text yet): Menus has View, Text, Templates;
    New in the bar gives the drawer's editor a new Text, and then Menus also has Edit, Select,
    Format, and Run Script shows; Line Numbers sets the editor's own."""
    anim._layout_with(b, "Text Editor", "TEXT_EDITOR")
    ids = {g.get("id") for g in anim._native(b, "Text Editor")}
    for want in ("header:menus", "header:text", "header:display"):
        assert want in ids, "no %s group in the bar: %r" % (want, sorted(ids))
    has_text = SPACE % "TEXT_EDITOR" + "result = _s.text.name if _s.text else None"
    b.py(SPACE % "TEXT_EDITOR" + "_s.text = None")
    b.wait_until(lambda: b.py(has_text) is None, what="the drawer's Text Editor without a Text")
    assert _menus(b) == ["View", "Text", "Templates"]
    b.tap(b.wait_for(timeout=5.0, text="New Text", cls="SKButton", inside=b.one(ident=headers.BAR)))
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    b.wait_until(lambda: b.py(has_text) is not None, what="the drawer's Text Editor's new Text")
    name = b.py(has_text)
    b.wait_until(lambda: b.find(text=name, cls="SKButton", inside=b.one(ident=headers.BAR)),
                 timeout=5.0, what="the picker showing %s" % name)
    assert _menus(b) == ["View", "Text", "Edit", "Select", "Format", "Templates"]
    assert anim._in_bar(b, text="Run Script", cls="SKButton")
    numbers = SPACE % "TEXT_EDITOR" + "result = _s.show_line_numbers"
    was = b.py(numbers)
    b.tap(anim._in_bar(b, text="Line Numbers", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(numbers) != was, what="the Text Editor's line numbers switched")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The animation editors' native headers in the drawer's bar (the master's order, 12-07: every
Blender header drawn in the drawer gets Touch's native header, as when it is the main editor).

From Blender's sources: `DOPESHEET_HT_header` and `DOPESHEET_HT_editor_buttons`
(`space_dopesheet.py`: the mode, `DOPESHEET_MT_editor_menus`, `template_action` in the Action and
Shape Key modes, Grease Pencil's layer buttons, `dopesheet_filter`, Filters, snapping,
proportional editing, overlays), `GRAPH_HT_header` (`space_graph.py`: menus, Normalize, the
filters, ghost curves, Filters, pivot, snapping (the Drivers' own), proportional editing) and
`NLA_HT_header` (`space_nla.py`: menus, the filters, Filters, snapping). Each in the drawer: its
header's groups in the bar, Blender's own header gone, and the controls work on the drawer's
editor."""

import time

import test_drawer_any_editor as any_editor
import test_drawer_headers as headers
import workspace_steps as steps

BAR = headers.BAR
ROW = "SKOverlayRowCell"

SPACE = ("_a = [a for a in bpy.context.window.screen.areas if a.ui_type == %r][0]\n"
         "_s = _a.spaces.active\n")


def _native(b, label):
    """The drawer's editor has its native header in the bar and Blender's is gone."""
    area = headers._drawer_area(b)
    b.wait_until(lambda: headers._groups(b), timeout=5.0,
                 what="%s in the drawer: native header groups in the bar" % label)
    assert headers._header_height(headers._drawer_area(b)) <= 1, \
        "%s in the drawer: Blender's own header still shows (%d px)" % (
            label, headers._header_height(area))
    return headers._groups(b)


def _in_bar(b, **kw):
    return b.one(inside=b.one(ident=BAR), **kw)


def _mode_button(b):
    """The Dope Sheet's mode button (in its menus group; the bar's own name says the editor's name
    too)."""
    buttons = b.find(cls="SKButton", inside=b.one(ident="header:ds_menus"))
    assert buttons, "no buttons in the Dope Sheet's menus group"
    return min(buttons, key=lambda v: v.frame[0])


def _menu_rows(b):
    """The open list's rows, top to bottom, without its title."""
    b.wait_at_rest(cls="SKMenuPopover")
    rows = sorted(b.find(cls=ROW, refresh=False), key=lambda r: r.frame[1])
    return [r.text for r in rows if r.frame[3] >= 40]


def _layout_with(b, name, ui_type):
    b.reset()
    steps.switch_workspace(b, "Layout")
    any_editor._pick(b, name)
    b.wait_until(lambda: ui_type in any_editor._drawer_types(b), timeout=5.0,
                 what="the drawer showing the %s" % name)
    time.sleep(0.5)


def test_the_animation_workspaces_dope_sheet_has_its_header_in_the_bar(b):
    """Animation's drawer: the Dope Sheet (its Dope Sheet mode): the mode, Menus, the filters,
    snapping, proportional editing and the overlays, natively; Blender's header gone."""
    steps.switch_workspace(b, "Animation")
    headers._pick_for_drawer(b, "Dope Sheet")
    ids = {g.get("id") for g in _native(b, "Dope Sheet")}
    for want in ("header:ds_menus", "header:ds_filters", "header:ds_snapping",
                 "header:ds_proportional", "header:overlays"):
        assert want in ids, "no %s group in the bar: %r" % (want, sorted(ids))
    assert _mode_button(b).text == "Dope Sheet", _mode_button(b)


def test_the_dope_sheets_mode_and_its_menus_in_the_bar(b):
    """The mode button lists Blender's modes and a pick sets the drawer's Dope Sheet to it; in
    Action mode Menus lists Blender's View, Select, Marker, Key (Channel and Action only once an
    Action is there, as Blender's)."""
    steps.switch_workspace(b, "Animation")
    headers._pick_for_drawer(b, "Dope Sheet")
    _native(b, "Dope Sheet")
    b.tap(_mode_button(b))
    rows = _menu_rows(b)
    for want in ("Dope Sheet", "Action Editor", "Shape Key Editor", "Grease Pencil"):
        assert want in rows, "the mode list %r lacks %s" % (rows, want)
    b.tap(b.one(text="Action Editor", cls=ROW))
    b.wait_until(lambda: b.py(SPACE % "DOPESHEET" + "result = _s.ui_mode") == "ACTION",
                 what="the drawer's Dope Sheet in Action mode")
    time.sleep(0.6)
    b.tap(_in_bar(b, text="Menus", cls="SKButton"))
    rows = _menu_rows(b)
    assert rows[:4] == ["View", "Select", "Marker", "Key"], rows


def test_the_action_pickers_new_gives_the_object_an_action(b):
    """Action mode, the cube with no animation: the Action picker's New makes an Action and
    assigns it to the cube (as Blender's template_action's New does), and the picker shows it."""
    steps.switch_workspace(b, "Animation")
    headers._pick_for_drawer(b, "Dope Sheet")
    b.py(SPACE % "DOPESHEET" + "_s.ui_mode = 'ACTION'\n"
         "bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
         "result = bpy.data.objects['Cube'].animation_data")
    _native(b, "Action Editor")
    new = b.wait_for(timeout=5.0, text="New", cls="SKButton", inside=b.one(ident=BAR))
    b.tap(new)
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    action = "_o = bpy.data.objects['Cube']\n" \
             "result = _o.animation_data.action.name if _o.animation_data and _o.animation_data.action else None"
    b.wait_until(lambda: b.py(action) is not None, what="the Cube's new Action")
    name = b.py(action)
    b.wait_until(lambda: b.find(text=name, cls="SKButton", inside=b.one(ident=BAR)),
                 timeout=5.0, what="the picker showing %s" % name)
    # One undo step: undo takes it away again.
    b.py("bpy.ops.ed.undo()")
    b.wait_until(lambda: b.py(action) is None, what="the Action gone with one undo")


def test_the_dope_sheets_snapping_opens_its_native_popover(b):
    """Snapping's chevron opens Blender's Snapping panel as native rows (Snap To, its choices in
    a pull-down, Absolute Time Snap), no Blender popup; a pick sets the scene's snap element."""
    steps.switch_workspace(b, "Animation")
    headers._pick_for_drawer(b, "Dope Sheet")
    _native(b, "Dope Sheet")
    b.tap(_in_bar(b, text="Snapping", cls="SKButton"))
    b.wait_for(text="Snap To", timeout=5.0)
    popups = [v for v in b.views() if v.cls in b.POPUP_CLASSES]
    assert popups, "Snapping opened no native popover"
    drawn = [blk for blk in b.blender_ui() if blk.get("region") == "TEMPORARY" and blk.get("buttons")]
    assert not drawn, "Blender drew a popup with it: %r" % drawn[:1]
    was = b.py("result = bpy.context.scene.tool_settings.snap_anim_element")
    pick = "Second" if was != "SECOND" else "Frame"
    pull = b.one(cls="SKPullDownButton", text="Snap Animation Element", inside=popups[0])
    items = [i["title"] for i in b.system_menu(pull)]
    assert "Frame" in items and "Second" in items, items
    b.system_menu(b.one(cls="SKPullDownButton", text="Snap Animation Element"), pick=pick)
    b.wait_until(lambda: b.py("result = bpy.context.scene.tool_settings.snap_anim_element") ==
                 pick.upper(), what="snapping to %s" % pick)


def test_the_graph_editor_in_the_drawer_has_its_header_and_normalize_works(b):
    """Layout, the drawer made a Graph Editor: its native header; Normalize in the bar sets the
    drawer's Graph Editor's normalization."""
    _layout_with(b, "Graph Editor", "FCURVES")
    ids = {g.get("id") for g in _native(b, "Graph Editor")}
    for want in ("header:menus", "header:normalize", "header:filters", "header:transform"):
        assert want in ids, "no %s group in the bar: %r" % (want, sorted(ids))
    norm = SPACE % "FCURVES" + "result = _s.use_normalization"
    was = b.py(norm)
    b.tap(_in_bar(b, text="Normalize", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(norm) != was, what="the Graph Editor's Normalize switched")


def test_the_drivers_editor_in_the_drawer_has_its_own_snapping(b):
    """Layout, the drawer made the Drivers editor: its native header, with the Drivers' own
    snapping switch (Blender's `use_snap_driver`), not the Graph Editor's."""
    _layout_with(b, "Drivers", "DRIVERS")
    _native(b, "Drivers")
    flag = "result = bpy.context.scene.tool_settings.use_snap_driver"
    was = b.py(flag)
    switch = _in_bar(b, text="Snap", cls="SKToggleButton")
    b.tap(switch)
    b.wait_until(lambda: b.py(flag) != was, what="the Drivers' snapping switched")


def test_the_nla_editor_in_the_drawer_has_its_header_and_its_filter_works(b):
    """Layout, the drawer made the Nonlinear Animation editor: its native header (Menus lists
    Blender's View, Select, Marker, Add, Track, Strip); Only Show Selected sets its filter."""
    _layout_with(b, "Nonlinear Animation", "NLA_EDITOR")
    _native(b, "Nonlinear Animation")
    flag = SPACE % "NLA_EDITOR" + "result = _s.dopesheet.show_only_selected"
    was = b.py(flag)
    b.tap(_in_bar(b, text="Only Show Selected", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(flag) != was, what="the NLA's Only Show Selected switched")
    b.tap(_in_bar(b, text="Menus", cls="SKButton"))
    rows = _menu_rows(b)
    assert rows[:6] == ["View", "Select", "Marker", "Add", "Track", "Strip"], rows

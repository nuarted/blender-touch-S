# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The drawer editor's native header in the drawer's bar (Touch; the user's decision 26, R-g:
"native headers in the drawer where they exist").

An editor with a described native header (the Image and UV editors, the node editors, the
Timeline) has its header's groups in the drawer's bar, between the tabs (or the name) and Fill
Screen, as it has them in the top row when it is the main editor; Blender's own header of that
editor is then gone, and the editor starts right under the bar: one row, not two. An editor
without a described header (the Spreadsheet, the Console, the File Browser...) keeps Blender's
own header under the bar.
"""

import time

import workspace_steps as steps
from workspace_steps import MENU_ROW, READ_SCREEN

BAR, NAME, TABS, FILL = "drawer.bar", "drawer.bar.name", "drawer.bar.tabs", "drawer.bar.fill"

# Workspace -> the Drawer rows whose editor has a described header.
NATIVE = {
    "Layout": ("Timeline",),
    "Animation": ("Dope Sheet",),
    "Rendering": ("Timeline",),
    "UV Editing": ("UV Editor",),
    "Texture Paint": ("Image Editor",),
    "Shading": ("Shader Editor", "Image Editor"),
    "Compositing": ("Image Editor", "Timeline"),
    "Geometry Nodes": ("Geometry Node Editor", "Timeline"),
    "Scripting": ("Python Console",),
}
# ...and rows whose editor has none: Blender's own header stays under the bar.
BLENDERS = {
    "Shading": ("File Browser",),
    "Geometry Nodes": ("Spreadsheet",),
}


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _pick_for_drawer(b, label):
    rows = [r for r in steps.editors_list(b).get("Drawer", []) if r.text == label]
    assert rows, "the Editors list has no Drawer row %r" % label
    b.tap(rows[0])
    b.wait_gone(cls=MENU_ROW)
    time.sleep(0.8)


def _drawer_area(b):
    """The editor under the drawer's bar, as Blender holds it."""
    bar = b.one(ident=BAR)
    state = b.py(READ_SCREEN)
    win_h = state["window"][1]
    for a in state["areas"]:
        x, y, w, h = a["rect"]
        if _on_screen(a, state["window"]) and \
                abs((win_h - (y + h)) / b.scale - (bar.frame[1] + bar.frame[3])) <= 1.0 and \
                abs(x / b.scale - bar.frame[0]) <= 1.0:
            return a
    raise AssertionError("no editor lies under the drawer's bar")


def _header_height(area):
    """Blender's own header region of the editor: its height in pixels (1: hidden)."""
    return max([r["rect"][3] for r in area["regions"] if r["type"] == "HEADER"] or [0])


def _groups(b):
    """The native header groups in the drawer's bar that show."""
    bar = b.one(ident=BAR)
    return [v for v in b.find(cls="SK*", inside=bar, refresh=False)
            if (v.get("id") or "").startswith("header:")]


def _native_test(name, label):
    def test(b):
        steps.switch_workspace(b, name)
        _pick_for_drawer(b, label)
        area = _drawer_area(b)
        groups = _groups(b)
        assert groups, "%s in the drawer: no native header group in the bar" % label
        assert _header_height(area) <= 1, \
            "%s in the drawer: Blender's own header still shows (%d px)" % (label, _header_height(area))
        fill = b.one(ident=FILL)
        assert fill.reachable and fill.shown_fully, fill
        lead = b.find(ident=TABS) or b.find(ident=NAME)
        assert lead and lead[0].shown_fully, "neither the tabs nor the name shows whole"
        # The groups stand between them (they scroll there).
        for g in groups:
            assert g.frame[0] + g.frame[2] > lead[0].frame[0] + lead[0].frame[2] - 0.5 and \
                g.frame[0] < fill.frame[0], "the group %r is outside its place" % (g,)
    test.__name__ = "test_%s_%s_has_its_header_in_the_bar" % (
        name.lower().replace(" ", "_"), label.lower().replace(" ", "_"))
    return test


def _blenders_test(name, label):
    def test(b):
        steps.switch_workspace(b, name)
        _pick_for_drawer(b, label)
        area = _drawer_area(b)
        assert not _groups(b), "%s: native header groups in the bar" % label
        assert _header_height(area) > 1, "%s in the drawer has no header at all" % label
    test.__name__ = "test_%s_%s_keeps_blenders_header" % (
        name.lower().replace(" ", "_"), label.lower().replace(" ", "_"))
    return test


for _name, _labels in NATIVE.items():
    for _label in _labels:
        _test = _native_test(_name, _label)
        globals()[_test.__name__] = _test
for _name, _labels in BLENDERS.items():
    for _label in _labels:
        _test = _blenders_test(_name, _label)
        globals()[_test.__name__] = _test
del _name, _labels, _label, _test


# ---------------------------------------------------------------- the header's controls work

ROW = "SKOverlayRowCell"
TREES = "result = [m.node_group.name if m.node_group else None for m in bpy.context.object.modifiers]"
NODES = "result = [n.bl_idname for n in bpy.context.object.modifiers[0].node_group.nodes]"
OVERLAYS = """
_a = [a for a in bpy.context.window.screen.areas if a.ui_type == 'ShaderNodeTree'][0]
result = bool(_a.spaces.active.overlay.show_overlays)
"""


def _sheet_row(b, text):
    """A row of the Add sheet a finger can reach, once it has been at rest for half a second
    (as `test_geometry_nodes.py` waits: UIKit takes no touches while a list is arriving)."""
    end = time.time() + 8.0
    last, still = None, 0
    while True:
        rows = [v for v in b.find(text=text, cls="UILabel") if v.reachable and
                any(b._is_inside(v, t, b.views(refresh=False))
                    for t in b.find(cls="UITableView", refresh=False))]
        frame = rows[0]["f"] if rows else None
        still = still + 1 if (frame is not None and frame == last) else 0
        if still >= 3:
            return rows[0]
        last = frame
        assert time.time() < end, "no row %r in the Add sheet that a touch reaches" % text
        time.sleep(0.17)


def test_the_drawers_node_header_makes_a_tree_and_adds_a_node(b):
    """Geometry Nodes as it opens (the node editor in the drawer): New in the bar makes the
    modifier's tree, Add in the bar adds a node to it: the header works on the drawer's editor,
    without putting it full screen first."""
    steps.switch_workspace(b, "Geometry Nodes")
    bar = b.one(ident=BAR)
    assert b.py("result = len(bpy.context.object.modifiers)") == 0
    b.tap(b.one(text="New Node Tree", cls="SKButton", inside=bar))
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    b.wait_until(lambda: b.py(TREES) == ["Geometry Nodes"], what="the modifier with its new tree")
    time.sleep(0.8)
    b.tap(b.one(text="Add", cls="SKButton", inside=b.one(ident=BAR)))
    b.tap(_sheet_row(b, "Mesh"))
    b.tap(_sheet_row(b, "Primitives"))
    b.tap(_sheet_row(b, "Cube"))
    b.wait_until(lambda: "GeometryNodeMeshCube" in b.py(NODES), what="the Cube node")
    b.wait_gone(cls="UITableView")


def test_a_switch_in_the_drawers_header_sets_the_drawers_editor(b):
    """Shading: Show Overlays in the bar is the drawer's Shader Editor's own switch (it reads
    and sets that editor, not the 3D view above it)."""
    steps.switch_workspace(b, "Shading")
    _pick_for_drawer(b, "Shader Editor")
    was = b.py(OVERLAYS)
    switch = b.one(text="Show Overlays", cls="SKToggleButton", inside=b.one(ident=BAR))
    assert (switch.get("v") == "1") == was, (switch, was)
    b.tap(switch)
    b.wait_until(lambda: b.py(OVERLAYS) != was, what="the Shader Editor's overlays switched")
    switch = b.one(text="Show Overlays", cls="SKToggleButton", inside=b.one(ident=BAR))
    assert (switch.get("v") == "1") == (not was), switch
    b.tap(switch)
    b.wait_until(lambda: b.py(OVERLAYS) == was, what="the Shader Editor's overlays back")


def test_the_drawers_image_header_opens_its_menus(b):
    """Shading, the Image Editor's tab: Menus in the bar opens the editor's menus in a native
    list that fits the window."""
    steps.switch_workspace(b, "Shading")
    _pick_for_drawer(b, "Image Editor")
    b.tap(b.one(text="Menus", cls="SKButton", inside=b.one(ident=BAR)))
    menu = b.wait_at_rest(cls="SKMenuPopover")
    rows = [r.text for r in b.find(cls=ROW, refresh=False)]
    assert "View" in rows and "Image" in rows, rows
    assert menu.shown_fully, "the menu does not fit the window: %r" % (menu,)
    steps.close_list(b)


def test_fill_screen_takes_the_header_to_the_top_row_and_back(b):
    """Shading: the Shader Editor's header is in the drawer's bar; Fill Screen, and it is in the
    top row as for any main editor (none in the bar under it); back, in the drawer's bar again."""
    steps.switch_workspace(b, "Shading")
    _pick_for_drawer(b, "Shader Editor")
    assert _groups(b)
    b.tap(b.one(ident=FILL))
    time.sleep(0.9)
    assert not b.find(ident=BAR)
    main_bar = b.one(ident="main.bar")
    tree = b.one(ident="header:tree")
    assert tree.reachable and tree.frame[1] + tree.frame[3] <= main_bar.frame[1] + 2.0, (tree, main_bar)
    b.tap(b.one(ident="main.bar.exit"))
    time.sleep(0.9)
    groups = _groups(b)
    assert groups and any(g.get("id") == "header:tree" for g in groups), groups

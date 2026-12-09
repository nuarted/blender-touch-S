# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
What each workspace shows as it opens in Touch (the user's decision 26, "as Blender arranges"):
a workspace with two main editors opens with the second one in sight, in the drawer: on the left
edge where Blender has it beside the 3D view (UV Editing, Texture Paint), along the bottom where
Blender has it below (Shading, Animation, Geometry Nodes; Compositing too, the master's ruling).
The other workspaces open with the main editor alone. The user's own closing of the drawer is
kept for the workspace.
"""

import time

import workspace_steps as steps
from workspace_steps import READ_SCREEN

# The drawer's editor (`ui_type`) where a workspace opens with it showing.
BESIDE = {"UV Editing": "UV", "Texture Paint": "IMAGE_EDITOR"}
BELOW = {"Shading": "ShaderNodeTree", "Animation": "DOPESHEET",
         "Geometry Nodes": "GeometryNodeTree", "Compositing": "IMAGE_EDITOR"}
# (Scripting: the Text Editor alone; its drawer's editor, the Python Console, has an eighth of
# Blender's window.)
ALONE = ("Layout", "Modeling", "Sculpting", "Rendering", "Scripting")


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _open(b, name):
    """The workspace chosen by touch; the editors on screen, by `ui_type`, each with its place
    in points from the window's left and top: (left, top, width, height)."""
    steps.switch_workspace(b, name)
    time.sleep(0.4)
    state = b.py(READ_SCREEN)
    b.views()
    win_h = state["window"][1]
    shown = {}
    for area in state["areas"]:
        if _on_screen(area, state["window"]):
            x, y, w, h = area["rect"]
            shown.setdefault(area["ui_type"], []).append(
                (x / b.scale, (win_h - y - h) / b.scale, w / b.scale, h / b.scale))
    return shown, (state["window"][0] / b.scale, win_h / b.scale)


def _one(shown, ui_type):
    assert len(shown.get(ui_type, [])) == 1, "%s on screen: %r (shown: %s)" % (
        ui_type, shown.get(ui_type), sorted(shown))
    return shown[ui_type][0]


def _tools(b):
    """The 3D view's own native controls: its tool column's buttons, Undo and Redo."""
    views = [v for v in b.find(cls="SKButton") if (v.get("id") or "").startswith("builtin")]
    assert len(views) >= 4, "the tool column shows %d tools" % len(views)
    return views + [b.one(text="Undo", cls="SKButton"), b.one(text="Redo", cls="SKButton")]


def _beside_test(name):
    def test(b):
        shown, (win_w, win_h) = _open(b, name)
        left, top, width, height = _one(shown, BESIDE[name])
        vx, vtop, vw, vh = _one(shown, "VIEW_3D")
        # The second editor on the left at half the width, down to the window's bottom.
        assert left == 0 and abs(width - win_w / 2.0) <= 2.0, (left, width, win_w)
        assert abs(top + height - win_h) <= 1.0, (top, height, win_h)
        # The 3D view is the part right of it (not the whole window with the drawer over it).
        assert abs(vx - width) <= 1.5 and abs(vx + vw - win_w) <= 1.5, (vx, vw, width, win_w)
        # Its own controls stand in its part; the divider is on the shared edge, upright, with
        # Apple's 44 pt to take it by.
        for control in _tools(b):
            assert control.frame[0] >= width, "%r is over the drawer (which ends at %.0f)" % (
                control, width)
            assert control.reachable, "%r cannot be reached" % (control,)
        divider = b.one(text="Drawer divider")
        dx, dy, dw, dh = divider.frame
        assert abs(dx + dw / 2.0 - width) <= 1.5 and dh > 300.0 and dw <= 6.0, divider.frame
    test.__name__ = "test_%s_opens_with_its_second_editor_beside" % name.lower().replace(" ", "_")
    return test


def _below_test(name):
    def test(b):
        shown, (win_w, win_h) = _open(b, name)
        left, top, width, height = _one(shown, BELOW[name])
        # Along the bottom, the whole width, at the drawer's large size (not a strip).
        assert left == 0 and abs(width - win_w) <= 1.5, (left, width, win_w)
        assert abs(top + height - win_h) <= 1.0 and height >= 330.0, (top, height, win_h)
        # The main editor ends where the drawer begins (nothing of it is behind the drawer).
        main = [r for kind, rects in shown.items() if kind != BELOW[name] for r in rects]
        main = max(main, key=lambda r: r[2] * r[3])
        assert main[1] + main[3] <= top + 1.5, "the main editor runs on behind the drawer: %r" % (main,)
    test.__name__ = "test_%s_opens_with_its_second_editor_below" % name.lower().replace(" ", "_")
    return test


def _alone_test(name):
    def test(b):
        shown, (win_w, win_h) = _open(b, name)
        assert len(shown) == 1 and len(list(shown.values())[0]) == 1, shown
        assert b.one(text="Drawer", cls="SKToggleButton").get("v") != "1"
    test.__name__ = "test_%s_opens_with_its_main_editor_alone" % name.lower().replace(" ", "_")
    return test


for _name in BESIDE:
    _test = _beside_test(_name)
    globals()[_test.__name__] = _test
for _name in BELOW:
    _test = _below_test(_name)
    globals()[_test.__name__] = _test
for _name in ALONE:
    _test = _alone_test(_name)
    globals()[_test.__name__] = _test
del _name, _test


def _closing_is_kept(b, name, kind):
    shown, _ = _open(b, name)
    assert kind in shown
    steps.toggle(b, "Drawer")
    shown, _ = _open(b, "Layout")
    assert sorted(shown) == ["VIEW_3D"], shown
    shown, _ = _open(b, name)
    assert kind not in shown, "%s came back open after the user closed its drawer" % name
    # And the button brings it back where it was.
    steps.toggle(b, "Drawer")
    assert _on_screen_kind(b, kind)


def _on_screen_kind(b, kind):
    state = b.py(READ_SCREEN)
    return any(a["ui_type"] == kind and _on_screen(a, state["window"]) for a in state["areas"])


def test_a_side_drawer_closed_by_touch_stays_closed_for_the_workspace(b):
    _closing_is_kept(b, "UV Editing", "UV")


def test_a_bottom_drawer_closed_by_touch_stays_closed_for_the_workspace(b):
    _closing_is_kept(b, "Shading", "ShaderNodeTree")


def test_a_new_file_opens_its_workspaces_as_arranged_again(b):
    """The drawer's state belongs to the file's own workspace: after File > New a workspace of
    the same name opens as Blender arranges it, not as the one before was left."""
    _open(b, "UV Editing")
    steps.toggle(b, "Drawer")
    assert not _on_screen_kind(b, "UV")
    b.reset()
    shown, _ = _open(b, "UV Editing")
    assert "UV" in shown, shown


def test_a_tap_in_the_3d_view_beside_the_drawer_selects(b):
    """The 3D view beside the side drawer takes touches where it shows things: a tap on a corner
    of the cube (found through its own region) selects that vertex."""
    _open(b, "UV Editing")
    count = ("_o = bpy.context.object\n_o.update_from_editmode()\n"
             "result = sum(1 for v in _o.data.vertices if v.select)")
    b.py("bpy.ops.mesh.select_all(action='DESELECT')")
    assert b.py(count) == 0
    b.tap(b.world_point((1.0, -1.0, 1.0)))
    assert b.py(count) == 1


def test_a_tap_in_the_3d_view_above_the_drawer_selects(b):
    _open(b, "Shading")
    selected = "result = sorted(o.name for o in bpy.context.view_layer.objects if o.select_get())"
    b.py("bpy.ops.object.select_all(action='DESELECT')")
    assert b.py(selected) == []
    b.tap(b.world_point((0, 0, 0)))
    assert b.py(selected) == ["Cube"]


def test_the_dock_open_beside_a_side_drawer_leaves_the_3d_view_its_room(b):
    """Side drawer at half and the dock open: the 3D view keeps at least 320 pt between them (the
    drawer narrows for it), its tools stay in it and in reach, and the drawer is back at half
    when the dock closes."""
    shown, (win_w, win_h) = _open(b, "UV Editing")
    steps.toggle(b, "Properties")
    state = b.py(READ_SCREEN)
    by_kind = {a["ui_type"]: a["rect"] for a in state["areas"] if _on_screen(a, state["window"])}
    drawer_right = (by_kind["UV"][0] + by_kind["UV"][2]) / b.scale
    dock_left = b.one(cls="SKTabRail").frame[0]      # (the dock's tab rail stands left of it)
    tools_right = 0.0
    for control in _tools(b):
        x, y, w, h = control.visible
        if w <= 0 or h <= 0:
            continue    # (scrolled out of the column's room)
        assert x >= drawer_right and x + w <= dock_left, "%r is not in the 3D view's part" % control
        assert control.reachable, "%r cannot be reached" % (control,)
        tools_right = max(tools_right, x + w)
    # What is in sight of the 3D view, between its tool column and the dock's rail.
    assert dock_left - tools_right >= 318.0, (drawer_right, tools_right, dock_left)
    steps.toggle(b, "Properties")
    shown, _ = _open_state(b)
    assert abs(shown["UV"][0][2] - win_w / 2.0) <= 2.0, shown["UV"]


def _open_state(b):
    state = b.py(READ_SCREEN)
    win_h = state["window"][1]
    shown = {}
    for area in state["areas"]:
        if _on_screen(area, state["window"]):
            x, y, w, h = area["rect"]
            shown.setdefault(area["ui_type"], []).append(
                (x / b.scale, (win_h - y - h) / b.scale, w / b.scale, h / b.scale))
    return shown, (state["window"][0] / b.scale, win_h / b.scale)


def test_the_side_drawers_divider_resizes_and_hides_it(b):
    shown, (win_w, win_h) = _open(b, "UV Editing")
    divider = b.one(text="Drawer divider")
    x = divider.frame[0] + divider.frame[2] / 2.0
    y = divider.frame[1] + divider.frame[3] * 0.6
    b.drag((x, y), (x - 150.0, y), ms=500)
    shown, _ = _open_state(b)
    assert abs(shown["UV"][0][2] - (win_w / 2.0 - 150.0)) <= 12.0, shown["UV"]
    # The 3D view follows the divider.
    assert abs(shown["VIEW_3D"][0][0] - shown["UV"][0][2]) <= 1.5, shown
    # Dragged to the edge and let go: the drawer hides, and its button brings it back.
    divider = b.one(text="Drawer divider")
    x = divider.frame[0] + divider.frame[2] / 2.0
    b.drag((x, y), (20.0, y), ms=600)
    assert not _on_screen_kind(b, "UV")
    steps.toggle(b, "Drawer")
    assert _on_screen_kind(b, "UV")


def _row(b):
    """The controls of the row under the top row (the mode, the tool's settings, snapping,
    overlays, shading): it stays the window's, full width above both panes, beside a side
    drawer (the master, 11-29: most of it is about the object or the tool, not one pane)."""
    mode = b.one(text="Mode", cls="SKButton")
    top, bottom = mode.frame[1], mode.frame[1] + mode.frame[3]
    row = [v for v in b.find(refresh=False) if v.get("ctl") and v["w"] == mode["w"] and
           top - 4.0 <= v.frame[1] + v.frame[3] / 2.0 <= bottom + 4.0 and v.frame[3] >= 20.0]
    assert len(row) >= 8, "the row under the top row has %d controls" % len(row)
    return row


def _row_is_whole(b, win_w):
    faults = []
    for control in _row(b):
        x, y, w, h = control.frame
        if not control.shown_fully or x < 0.0 or x + w > win_w:
            faults.append("%r is cut" % (control,))
        elif not control.reachable:
            faults.append("%r cannot be reached" % (control,))
    assert not faults, "; ".join(faults)


def _row_test(name):
    def test(b):
        shown, (win_w, win_h) = _open(b, name)
        left, top, width, height = _one(shown, BESIDE[name])
        # The drawer starts under the row (its bar first, then its editor: `test_pane_bar`), and
        # the row is whole at half width...
        mode = b.one(text="Mode", cls="SKButton")
        bar = b.one(ident="drawer.bar")
        assert 0.0 <= bar.frame[1] - (mode.frame[1] + mode.frame[3]) <= 16.0, (bar, mode.frame)
        assert abs(top - (bar.frame[1] + bar.frame[3])) <= 1.0, (top, bar)
        _row_is_whole(b, win_w)
        # ...with its right-hand groups (overlays, shading: the 3D view's alone) over the 3D
        # view's part.
        rightmost = max(_row(b), key=lambda v: v.frame[0])
        assert rightmost.frame[0] >= width, (rightmost, width)
        # And at the drawer's widest (dragged as far as it goes: two thirds of the window).
        divider = b.one(text="Drawer divider")
        x = divider.frame[0] + divider.frame[2] / 2.0
        y = divider.frame[1] + divider.frame[3] * 0.6
        b.drag((x, y), (win_w - 150.0, y), ms=600)
        shown, _ = _open_state(b)
        assert abs(shown[BESIDE[name]][0][2] - win_w * 2.0 / 3.0) <= 3.0, shown[BESIDE[name]]
        _row_is_whole(b, win_w)
        for control in _tools(b):
            if control.visible[2] > 0 and control.visible[3] > 0:
                assert control.frame[0] >= shown[BESIDE[name]][0][2] and control.reachable, control
    test.__name__ = "test_%s_row_is_whole_beside_the_drawer_at_half_and_widest" % (
        name.lower().replace(" ", "_"))
    return test


for _name in BESIDE:
    _test = _row_test(_name)
    globals()[_test.__name__] = _test
del _name, _test

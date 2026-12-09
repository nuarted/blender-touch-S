# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The drawer's bar and its Fill Screen button (Touch; the user's decision 26, R-e: "the drawer up
to two thirds of the screen, plus a button in its header that makes its editor fill the screen
and back", Blender's Ctrl Space).

The drawer's native bar stands along the top of EVERY drawer editor, in a bottom drawer and in a
side drawer: the editor's name leading, the Fill Screen button trailing (44 pt, labelled). Fill
Screen puts the drawer's editor full screen and closes the drawer; the same bar then stands on
the full-screen editor's top, its button reading "Exit Full Screen"; a tap there puts everything
back exactly as it was (main editor, drawer editor, drawer size, open). An editor put full
screen from the Editors list has the same way back.
"""

import time

import workspace_steps as steps
from workspace_steps import MENU_ROW, READ_SCREEN

WORKSPACES = (
    "Layout", "Modeling", "Sculpting", "UV Editing", "Texture Paint", "Shading", "Animation",
    "Rendering", "Compositing", "Geometry Nodes", "Scripting",
)

BAR, NAME, FILL = "drawer.bar", "drawer.bar.name", "drawer.bar.fill"
TABS = "drawer.bar.tabs"
MAIN_BAR, MAIN_NAME, MAIN_EXIT = "main.bar", "main.bar.name", "main.bar.exit"


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _state(b):
    """What the frame shows: every editor's rectangle (None while off screen), and whether the
    drawer's button is lit."""
    state = b.py(READ_SCREEN)
    rects = [tuple(a["rect"]) if _on_screen(a, state["window"]) else None for a in state["areas"]]
    return {"rects": rects, "drawer": b.one(text="Drawer", cls="SKToggleButton").get("v") == "1",
            "kinds": [a["ui_type"] for a in state["areas"]], "window": state["window"]}


def _shown(state):
    """`ui_type` -> share of the window, of the editors on screen."""
    w, h = state["window"]
    return {k: r[2] * r[3] / float(w * h) for k, r in zip(state["kinds"], state["rects"]) if r}


def _open_drawer(b):
    if b.one(text="Drawer", cls="SKToggleButton").get("v") != "1":
        steps.toggle(b, "Drawer")


def _close_drawer(b):
    if b.one(text="Drawer", cls="SKToggleButton").get("v") == "1":
        steps.toggle(b, "Drawer")


def _drawer_rows(b):
    """The Editors list's Drawer rows that name an editor (not the asset shelf), top to bottom;
    the list is closed again."""
    rows = [r.text for r in steps.editors_list(b).get("Drawer", []) if r.text != "Asset Shelf"]
    steps.close_list(b)
    return rows


def _pick_for_drawer(b, label, nth=0):
    """Picks the Drawer row `label` (the `nth` of that name: Scripting has two Outliners)."""
    rows = [r for r in steps.editors_list(b).get("Drawer", []) if r.text == label]
    assert len(rows) > nth, "the Editors list has no Drawer row %r (%d)" % (label, nth)
    b.tap(rows[nth])
    b.wait_gone(cls=MENU_ROW)
    time.sleep(0.6)


def _check_bar(b, label):
    """The drawer's bar reads `label`, lies along the drawer's top over its whole width, and its
    Fill Screen button is in reach and 44 pt."""
    bar = b.one(ident=BAR)
    tabs = b.find(ident=TABS)
    if tabs:
        # (R-d) Several editors for the drawer: tabs in the name's place, this one selected.
        assert tabs[0].get("v") == label.split(" (")[0], \
            "the bar's tabs say %r for %r" % (tabs[0].get("v"), label)
        assert tabs[0].shown_fully, tabs[0]
        assert not b.find(ident=NAME), "the name shows beside the tabs"
    else:
        name = b.one(ident=NAME)
        assert name.text == label.split(" (")[0], "the bar reads %r for %r" % (name.text, label)
        assert name.shown_fully, name
    fill = b.one(ident=FILL)
    assert fill.text == "Fill Screen", fill
    assert fill.reachable and fill.shown_fully, "Fill Screen is not in reach: %r" % (fill,)
    assert fill.frame[2] >= 43.5 and fill.frame[3] >= 43.5, "Fill Screen is under 44 pt: %r" % (fill,)
    return bar


def _bar_test(name):
    def test(b):
        steps.switch_workspace(b, name)
        if not b.one(text="Drawer", cls="SKToggleButton").get("en", 1):
            return  # (No editor for the drawer: Modeling.)
        rows = _drawer_rows(b)
        if not rows:
            return  # (Only the mode's asset shelf goes in the slot: Sculpting.)
        for i, label in enumerate(rows):
            _pick_for_drawer(b, label, rows[:i].count(label))
            _check_bar(b, label)
        _close_drawer(b)
        assert not b.find(ident=BAR), "the bar stays with the drawer closed"
    test.__name__ = "test_%s_drawer_editors_have_the_bar" % name.lower().replace(" ", "_")
    test.__doc__ = "%s: the bar shows for every editor the drawer can show." % name
    return test


for _name in WORKSPACES:
    _test = _bar_test(_name)
    globals()[_test.__name__] = _test
del _name, _test


def test_the_bar_lies_on_the_bottom_drawers_top_edge(b):
    """Shading: the bar is the top strip of the drawer, across the window; the editor starts
    under it."""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    bar = b.one(ident=BAR)
    state = b.py(READ_SCREEN)
    win_w, win_h = state["window"]
    area = next(a for a in state["areas"] if a["ui_type"] == "ShaderNodeTree")
    x, y, w, h = area["rect"]
    top_pt = (win_h - (y + h)) / b.scale
    assert abs(bar.frame[1] + bar.frame[3] - top_pt) <= 1.0, (bar, top_pt)
    assert abs(bar.frame[0] - x / b.scale) <= 1.0 and abs(bar.frame[2] - w / b.scale) <= 1.0, bar


def test_the_bar_lies_on_the_side_drawers_top_edge(b):
    """UV Editing: the same bar along the side pane's top, as wide as the pane."""
    steps.switch_workspace(b, "UV Editing")
    _open_drawer(b)
    bar = b.one(ident=BAR)
    state = b.py(READ_SCREEN)
    win_w, win_h = state["window"]
    area = next(a for a in state["areas"] if a["ui_type"] == "UV")
    x, y, w, h = area["rect"]
    top_pt = (win_h - (y + h)) / b.scale
    assert abs(bar.frame[1] + bar.frame[3] - top_pt) <= 1.0, (bar, top_pt)
    assert abs(bar.frame[0] - x / b.scale) <= 1.0 and abs(bar.frame[2] - w / b.scale) <= 1.0, bar
    assert win_w / b.scale - bar.frame[2] > 300.0, "the bar is as wide as the window: %r" % (bar,)


def _fill_and_back(b, name, kind, label, resize=None):
    steps.switch_workspace(b, name)
    _open_drawer(b)
    if resize:
        opened = _state(b)
        divider = b.one(text="Drawer divider")
        cx, cy = divider.center
        b.drag((cx, cy), (cx + resize[0], cy + resize[1]), ms=500)
        time.sleep(0.5)
        assert _state(b)["rects"] != opened["rects"], "the drag on the divider resized nothing"
    before = _state(b)
    assert kind in _shown(before), before
    b.tap(b.one(ident=FILL))
    time.sleep(0.8)
    full = _state(b)
    shown = _shown(full)
    assert list(shown) == [kind] and shown[kind] >= 0.6, "Fill Screen: %r" % (shown,)
    assert not full["drawer"], "the drawer's button is still lit"
    assert not b.find(ident=BAR)
    # The same bar on the full-screen editor's top: its name, and the way back.
    assert b.one(ident=MAIN_NAME).text == label
    back = b.one(ident=MAIN_EXIT)
    assert back.text == "Exit Full Screen", back
    assert back.reachable and back.frame[2] >= 43.5 and back.frame[3] >= 43.5, back
    b.tap(back)
    time.sleep(0.8)
    after = _state(b)
    assert after == before, "not as before:\n%r\n%r" % (before, after)
    assert not b.find(ident=MAIN_BAR)
    _check_bar(b, label)


def test_fill_screen_and_back_in_a_bottom_drawer(b):
    _fill_and_back(b, "Shading", "ShaderNodeTree", "Shader Editor")


def test_fill_screen_and_back_in_a_bottom_drawer_dragged_to_a_size(b):
    _fill_and_back(b, "Layout", "TIMELINE", "Timeline", resize=(0.0, -90.0))


def test_fill_screen_and_back_in_a_side_drawer(b):
    _fill_and_back(b, "UV Editing", "UV", "UV Editor")


def test_fill_screen_and_back_in_a_side_drawer_dragged_to_a_size(b):
    _fill_and_back(b, "Texture Paint", "IMAGE_EDITOR", "Image Editor", resize=(-120.0, 0.0))


def test_fill_screen_and_back_for_an_editor_picked_for_the_drawer(b):
    """Geometry Nodes: the Spreadsheet picked for the drawer from the Editors list, Fill Screen
    and back: the drawer shows the Spreadsheet again, not the workspace's first editor."""
    steps.switch_workspace(b, "Geometry Nodes")
    _pick_for_drawer(b, "Spreadsheet")
    before = _state(b)
    assert "SPREADSHEET" in _shown(before), before
    b.tap(b.one(ident=FILL))
    time.sleep(0.8)
    shown = _shown(_state(b))
    assert list(shown) == ["SPREADSHEET"], shown
    b.tap(b.one(ident=MAIN_EXIT))
    time.sleep(0.8)
    assert _state(b) == before


def test_full_screen_from_the_editors_list_has_the_way_back(b):
    """Layout: the Timeline put full screen from the Editors list (the drawer closed) has the bar
    with its name and Exit Full Screen; a tap brings the 3D view back, the drawer closed."""
    steps.switch_workspace(b, "Layout")
    _close_drawer(b)
    before = _state(b)
    steps.full_screen(b, "Timeline")
    assert list(_shown(_state(b))) == ["TIMELINE"]
    assert b.one(ident=MAIN_NAME).text == "Timeline"
    back = b.one(ident=MAIN_EXIT)
    assert back.text == "Exit Full Screen" and back.reachable, back
    b.tap(back)
    time.sleep(0.8)
    assert _state(b) == before


def test_a_3d_view_full_screen_from_the_editors_list_has_the_way_back(b):
    """Scripting: the 3D view put full screen from the Editors list has Exit Full Screen in its
    own row of groups; a tap brings the Text Editor back."""
    steps.switch_workspace(b, "Scripting")
    _close_drawer(b)
    before = _state(b)
    steps.full_screen(b, "3D Viewport")
    assert max(_shown(_state(b)).items(), key=lambda kv: kv[1])[0] == "VIEW_3D"
    back = b.one(ident=MAIN_EXIT)
    assert back.text == "Exit Full Screen" and back.reachable, back
    # (One of the row's buttons: 38 pt drawn in the 44 pt group, the touch target 44 pt.)
    assert back.frame[2] >= 37.5 and back.frame[3] >= 37.5, back
    b.tap(back)
    time.sleep(0.8)
    assert _state(b) == before


def test_no_way_back_shows_on_a_workspaces_own_main_editor(b):
    for name in ("Layout", "Rendering", "Scripting"):
        steps.switch_workspace(b, name)
        assert not b.find(ident=MAIN_EXIT), name
        assert not b.find(ident=MAIN_BAR), name


def _tallest(b, name):
    """The workspace's bottom drawer dragged up as far as it goes: its height and the room under
    the native rows (points), and the screen as Blender holds it."""
    steps.switch_workspace(b, name)
    _open_drawer(b)
    divider = b.one(text="Drawer divider")
    cx, cy = divider.center
    b.drag((cx, cy - 4.0), (cx, 150.0), ms=900)
    time.sleep(0.6)
    state = b.py(READ_SCREEN)
    win_h = state["window"][1] / b.scale
    return win_h - b.one(ident=BAR).frame[1], win_h - 116.0, state


def test_the_drawer_reaches_two_thirds_of_the_height(b):
    """A drag on the divider takes the bottom drawer up to two thirds of the room under the
    native rows (it stopped at half), and no further: Compositing, whose main editor is the
    Compositor."""
    drawer_pt, room_pt, _ = _tallest(b, "Compositing")
    assert drawer_pt >= room_pt * 0.65, "the drawer stops at %d pt of %d" % (drawer_pt, room_pt)
    assert drawer_pt <= room_pt * 2.0 / 3.0 + 12.0, "the drawer is %d pt of %d" % (drawer_pt, room_pt)


def test_the_tallest_drawer_leaves_the_3d_view_a_tool_in_reach(b):
    """Above a 3D view the tallest drawer is two thirds of the room less what the view's tool
    column needs: at a full two thirds of an iPad's height the column was a sliver over Undo and
    Redo and no tool could be reached. More than half (the limit before), and at least one whole
    tool in reach; the others by scrolling (`test_frame`). (12-06: the column starts under its
    Tools button, 60.5 pt lower, so the room it needs is that much more: 528 of 917 pt at the
    bench's size, where it was 0.6 of the room and more before the button.)"""
    drawer_pt, room_pt, state = _tallest(b, "Shading")
    assert room_pt * 0.5 < drawer_pt <= room_pt * 2.0 / 3.0 + 12.0, (drawer_pt, room_pt)
    shown = {a["ui_type"]: a["rect"] for a in state["areas"] if _on_screen(a, state["window"])}
    assert "VIEW_3D" in shown and shown["VIEW_3D"][3] / b.scale >= 250.0, shown
    tools = [v for v in b.find(cls="SKButton") if (v.get("id") or "").startswith("builtin")]
    whole = [v for v in tools if v.shown_fully and v.reachable]
    assert whole, "no tool is whole and in reach above the tallest drawer: %r" % (tools[:4],)


def test_undo_and_redo_stand_at_the_top_after_fill_screen_from_a_tall_drawer(b):
    """Fill Screen from the tallest drawer: the tool column's room and its tools change at once.
    Undo and Redo then stand right under the rows at the top, where an editor without tools has
    them. (A rare race: before the fix they stayed low on the left, under nothing, 2 times in
    about 30 by these steps; this test alone seldom meets it.)"""
    for _ in range(2):
        b.reset()
        steps.switch_workspace(b, "Shading")
        _open_drawer(b)
        divider = b.one(text="Drawer divider")
        cx, cy = divider.center
        b.drag((cx, cy), (cx, 150.0), ms=700)
        time.sleep(0.8)
        b.shot("pane_bar_tall")  # (A picture between the two is part of what provoked it.)
        b.tap(b.one(ident=FILL))
        time.sleep(1.2)
        undo = b.one(text="Undo")
        assert undo.frame[1] < 200.0, "Undo is at %d pt from the top" % undo.frame[1]
        b.tap(b.one(ident=MAIN_EXIT))
        time.sleep(0.6)


def test_a_drag_from_the_bar_resizes_the_drawer_and_a_tap_stays_the_buttons(b):
    """The divider's touch zone reaches 21 pt into the bar. A drag across the line that starts on
    the bar (on its name, on Fill Screen) resizes the drawer and presses nothing; a tap on Fill
    Screen is the button's. (Up from the name, then down again from Fill Screen: two drags up
    would meet the tallest drawer a 3D view allows, and the second one would be cut short.)"""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    for ident, by in ((NAME, 80.0), (FILL, -80.0)):
        before = _state(b)
        # (The leading place: the name, or since R-d the tabs of a workspace with several.)
        view = b.one(ident=ident) if ident == FILL else (b.find(ident=NAME) or b.find(ident=TABS))[0]
        x = view.frame[0] + view.frame[2] / 2.0
        y = b.one(ident=BAR).frame[1] + 10.0
        b.drag((x, y), (x, y - by), ms=500)
        time.sleep(0.6)
        after = _state(b)
        assert after["drawer"] and list(_shown(after)) == list(_shown(before)), \
            "a drag from %s pressed something: %r" % (ident, _shown(after))
        kind = "ShaderNodeTree"
        grew = (after["rects"][after["kinds"].index(kind)][3] -
                before["rects"][before["kinds"].index(kind)][3]) / b.scale
        assert 60.0 <= grew * (1.0 if by > 0.0 else -1.0) <= 100.0, \
            "a drag of %d pt from %s made the drawer %d pt taller" % (by, ident, grew)
    b.tap(b.one(ident=FILL))
    time.sleep(0.8)
    assert list(_shown(_state(b))) == ["ShaderNodeTree"]
    b.tap(b.one(ident=MAIN_EXIT))
    time.sleep(0.6)

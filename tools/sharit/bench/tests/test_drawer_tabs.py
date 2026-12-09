# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The drawer's editors as tabs in its bar (Touch; the user's decision 26, R-d: "a segmented
control in the drawer's header naming the workspace's drawer editors, one tap to switch").

A workspace with more than one editor for the drawer (Shading: the Shader Editor, the Image
Editor, the File Browser) names them in the bar's leading place, the one showing selected; a tap
on another shows it in the drawer, which keeps its place and size. Until 11-29 that took two
taps (the Editors list, then the row); the list stays and says the same. A workspace with one
editor for the drawer has its name there, as before.
"""

import time

import workspace_steps as steps
from workspace_steps import MENU_ROW, READ_SCREEN

BAR, NAME, TABS, FILL = "drawer.bar", "drawer.bar.name", "drawer.bar.tabs", "drawer.bar.fill"
SEGMENT = "SKSegmentView"

# The workspaces with more than one editor for the drawer, and their Drawer rows' `ui_type`s by
# name (in no order: the Editors list's order is the screen's own, and the tabs follow it).
SEVERAL = {
    "Shading": {"Shader Editor": "ShaderNodeTree", "Image Editor": "IMAGE_EDITOR",
                "File Browser": "FILES"},
    "Geometry Nodes": {"Geometry Node Editor": "GeometryNodeTree", "Spreadsheet": "SPREADSHEET",
                       "Timeline": "TIMELINE"},
    "Compositing": {"Image Editor": "IMAGE_EDITOR", "Timeline": "TIMELINE"},
    "Scripting": {"Python Console": "CONSOLE", "Info": "INFO", "Outliner": "OUTLINER"},
}
ONE = ("Layout", "UV Editing", "Texture Paint", "Animation", "Rendering")


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _open_drawer(b):
    if b.one(text="Drawer", cls="SKToggleButton").get("v") != "1":
        steps.toggle(b, "Drawer")


def _drawer_rows(b):
    """The Editors list's Drawer rows: (name, checked), top to bottom; the list closed again."""
    rows = [(r.text, "checked" in (r.get("v") or ""))
            for r in steps.editors_list(b).get("Drawer", []) if r.text != "Asset Shelf"]
    steps.close_list(b)
    return rows


def _in_the_drawer(b):
    """The editor in the drawer now (`ui_type`) and its rectangle: the one on screen under the
    bar (the bar lies on its top edge)."""
    bar = b.one(ident=BAR)
    state = b.py(READ_SCREEN)
    win_h = state["window"][1]
    for a in state["areas"]:
        x, y, w, h = a["rect"]
        if _on_screen(a, state["window"]) and abs((win_h - (y + h)) / b.scale - (bar.frame[1] + bar.frame[3])) <= 1.0 \
                and abs(x / b.scale - bar.frame[0]) <= 1.0:
            return a["ui_type"], tuple(a["rect"])
    raise AssertionError("no editor lies under the drawer's bar")


def _segments(b):
    tabs = b.one(ident=TABS)
    return tabs, sorted(b.find(cls=SEGMENT, inside=tabs, refresh=False), key=lambda v: v.frame[0])


def _tabs_test(name):
    def test(b):
        kinds = SEVERAL[name]
        steps.switch_workspace(b, name)
        _open_drawer(b)
        rows = _drawer_rows(b)
        tabs, segments = _segments(b)
        # The tabs are the Editors list's Drawer rows, in its order.
        assert [s.text for s in segments] == [r[0] for r in rows], (segments, rows)
        fill = b.one(ident=FILL)
        bar = b.one(ident=BAR)
        assert tabs.frame[3] >= 43.5, "the tabs are under 44 pt: %r" % (tabs,)
        assert tabs.frame[0] >= bar.frame[0] and tabs.frame[0] + tabs.frame[2] <= fill.frame[0], \
            "the tabs do not fit between the bar's edge and Fill Screen: %r %r" % (tabs, fill)
        for s in segments:
            assert s.reachable and s.shown_fully, "the tab %r is not in reach" % (s,)
        assert not b.find(ident=NAME), "the name shows beside the tabs"
        # One tap on each shows that editor in the drawer, in the same place.
        _, rect = _in_the_drawer(b)
        order = [s.text for s in segments]
        for label in order[1:] + order[:1]:
            _, segments = _segments(b)
            b.tap(next(s for s in segments if s.text == label))
            time.sleep(0.7)
            kind, now = _in_the_drawer(b)
            assert kind == kinds[label], "a tap on %r shows %s in the drawer" % (label, kind)
            # The tabs say which one shows (their value; the selected tab is drawn filled).
            assert b.one(ident=TABS).get("v") == label, b.one(ident=TABS)
            assert (now[0], now[2]) == (rect[0], rect[2]) and now[1] == rect[1], \
                "the drawer moved: %r, was %r" % (now, rect)
            # And the Editors list says the same.
            assert [r[0] for r in _drawer_rows(b) if r[1]] == [label]
    test.__name__ = "test_%s_drawer_editors_are_one_tap_apart" % name.lower().replace(" ", "_")
    return test


for _name in SEVERAL:
    _test = _tabs_test(_name)
    globals()[_test.__name__] = _test
del _name, _test


def test_the_table_is_what_the_editors_list_offers(b):
    """The tables above: the workspaces whose Editors list has more than one Drawer row, and
    those with one."""
    for name in tuple(SEVERAL) + ONE:
        steps.switch_workspace(b, name)
        rows = [r[0] for r in _drawer_rows(b)]
        if name in SEVERAL:
            assert sorted(rows) == sorted(SEVERAL[name]), (name, rows)
        else:
            assert len(rows) == 1, (name, rows)


def test_one_drawer_editor_has_its_name_and_no_tabs(b):
    for name in ONE:
        steps.switch_workspace(b, name)
        _open_drawer(b)
        assert b.one(ident=NAME).text, name
        assert not b.find(ident=TABS), "%s: tabs for one editor" % name


def test_a_pick_from_the_editors_list_moves_the_tabs(b):
    """The Editors list stays: its Drawer row picks the editor, and the bar's tab follows (the
    bar is one more way, not another state)."""
    steps.switch_workspace(b, "Geometry Nodes")
    _open_drawer(b)
    rows = [r for r in steps.editors_list(b).get("Drawer", []) if r.text == "Spreadsheet"]
    b.tap(rows[0])
    b.wait_gone(cls=MENU_ROW)
    time.sleep(0.7)
    assert _in_the_drawer(b)[0] == "SPREADSHEET"
    tabs, segments = _segments(b)
    assert tabs.get("v") == "Spreadsheet", "the tabs did not follow the list: %r" % (tabs,)
    b.tap(next(s for s in segments if s.text == "Geometry Node Editor"))
    time.sleep(0.7)
    assert _in_the_drawer(b)[0] == "GeometryNodeTree"


def test_fill_screen_fills_the_tab_showing_and_back(b):
    """A tab chosen, then Fill Screen: that editor fills the screen; back, the drawer shows it
    again with its tab."""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    _, segments = _segments(b)
    b.tap(next(s for s in segments if s.text == "Image Editor"))
    time.sleep(0.7)
    before = _in_the_drawer(b)
    assert before[0] == "IMAGE_EDITOR"
    b.tap(b.one(ident=FILL))
    time.sleep(0.8)
    assert b.one(ident="main.bar.name").text == "Image Editor"
    b.tap(b.one(ident="main.bar.exit"))
    time.sleep(0.8)
    assert _in_the_drawer(b) == before


def test_the_tabs_fit_a_side_drawer(b):
    """Scripting: the Console's drawer is on the left edge, half the window wide: its three tabs
    and Fill Screen all fit the pane's bar."""
    steps.switch_workspace(b, "Scripting")
    _open_drawer(b)
    bar = b.one(ident=BAR)
    tabs, segments = _segments(b)
    fill = b.one(ident=FILL)
    assert len(segments) == 3
    assert tabs.frame[0] + tabs.frame[2] <= fill.frame[0], (tabs, fill)
    assert fill.frame[0] + fill.frame[2] <= bar.frame[0] + bar.frame[2] + 0.5, (fill, bar)
    for s in segments:
        assert s.reachable and s.frame[2] >= 43.5, s


def test_the_tabs_stay_in_reach_beside_the_timelines_groups(b):
    """Geometry Nodes with the Timeline in the drawer: the Timeline's own groups share the bar
    (they scroll); the tabs and Fill Screen stay whole and in reach."""
    steps.switch_workspace(b, "Geometry Nodes")
    _open_drawer(b)
    _, segments = _segments(b)
    b.tap(next(s for s in segments if s.text == "Timeline"))
    time.sleep(0.8)
    assert _in_the_drawer(b)[0] == "TIMELINE"
    tabs, segments = _segments(b)
    for s in segments:
        assert s.reachable and s.shown_fully, s
    fill = b.one(ident=FILL)
    assert fill.reachable and fill.shown_fully, fill
    assert b.find(text="Play Animation") or b.find(contains="Play"), "the Timeline's groups are gone"


def test_a_drag_from_a_tab_resizes_the_drawer_and_switches_nothing(b):
    """The divider's touch zone reaches into the bar: a drag up that starts on a tab (not the
    one showing) makes the drawer taller and leaves its editor; a tap on that tab then shows
    it."""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    kind, rect = _in_the_drawer(b)
    _, segments = _segments(b)
    other = next(s for s in segments if s.text == "File Browser")
    x = other.center[0]
    y = b.one(ident=BAR).frame[1] + 10.0
    b.drag((x, y), (x, y - 80.0), ms=500)
    time.sleep(0.6)
    now_kind, now = _in_the_drawer(b)
    assert now_kind == kind, "a drag from a tab showed %s" % now_kind
    grew = (now[3] - rect[3]) / b.scale
    assert 60.0 <= grew <= 100.0, "a drag of 80 pt from a tab made the drawer %d pt taller" % grew
    _, segments = _segments(b)
    b.tap(next(s for s in segments if s.text == "File Browser"))
    time.sleep(0.7)
    assert _in_the_drawer(b)[0] == "FILES"


def test_the_tabs_fit_a_side_drawer_dragged_narrow(b):
    """Scripting's side drawer dragged to its narrowest: the tabs show by icon alone (their
    names stay the labels), each 44 pt or more and in reach, with Fill Screen whole beside
    them; a tap still switches; dragged wide again, they have their names' width back."""
    steps.switch_workspace(b, "Scripting")
    _open_drawer(b)
    wide, _ = _segments(b)
    divider = b.one(text="Drawer divider")
    cx, cy = divider.center
    b.drag((cx, cy), (150.0, cy), ms=800)
    time.sleep(0.8)
    bar = b.one(ident=BAR)
    assert bar.frame[2] < 400.0, "the drawer did not get narrow: %r" % (bar,)
    tabs, segments = _segments(b)
    fill = b.one(ident=FILL)
    assert [s.text for s in segments] == ["Info", "Outliner", "Python Console"], segments
    assert tabs.frame[2] < wide.frame[2], "the tabs kept their names' width: %r" % (tabs,)
    assert tabs.frame[0] + tabs.frame[2] <= fill.frame[0], (tabs, fill)
    assert fill.reachable and fill.shown_fully and \
        fill.frame[0] + fill.frame[2] <= bar.frame[0] + bar.frame[2] + 0.5, (fill, bar)
    for s in segments:
        assert s.reachable and s.shown_fully and s.frame[2] >= 43.5, s
    # By icon alone nothing drawn names the editor showing: the tabs' value says it (VoiceOver).
    assert tabs.get("v") == "Python Console", tabs
    b.tap(next(s for s in segments if s.text == "Info"))
    time.sleep(0.7)
    assert _in_the_drawer(b)[0] == "INFO"
    assert b.one(ident=TABS).get("v") == "Info", b.one(ident=TABS)
    divider = b.one(text="Drawer divider")
    cx, cy = divider.center
    b.drag((cx, cy), (cx + 400.0, cy), ms=800)
    time.sleep(0.8)
    again, _ = _segments(b)
    assert abs(again.frame[2] - wide.frame[2]) <= 1.0, (again, wide)

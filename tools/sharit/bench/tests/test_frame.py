# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's frame around the 3D view: the top row, the tool column, the dock's buttons."""

import time

import test_header_hold as hold
import workspace_steps as steps


def _overlap(a, b):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    return min(ax + aw, bx + bw) - max(ax, bx) > 0.5 and min(ay + ah, by + bh) - max(ay, by) > 0.5


def _tools(b, refresh=True):
    """The tool column's buttons (the 3D view's tools, not another editor's own toolbar)."""
    column = b.one(cls="SHToolScrollView", refresh=refresh)
    return [v for v in b.find(cls="SKButton", inside=column, shown=False, refresh=False)
            if (v.get("id") or "").startswith("builtin.")]


def _column(b, tool=None):
    """The tool column's scroll view."""
    return b.one(cls="SHToolScrollView", refresh=False)


def _column_faults(b, where, all_whole=False):
    """The column as it rests now: tools whole, or one partial row at an edge the column is cut
    at (the cue that it scrolls), never over Undo or Redo."""
    undo = b.one(text="Undo", cls="SKButton")
    redo = b.one(text="Redo", cls="SKButton", refresh=False)
    tools = _tools(b, refresh=False)
    assert len(tools) >= 8, "%s: only %d tools" % (where, len(tools))

    column = _column(b, tools[0])
    cx, cy, cw, ch = column.visible
    offset, content = column["scroll"][1], column["scroll"][3]
    faults, partial_top, partial_bottom = [], [], []
    for tool in tools:
        if tool.visible[3] <= 0.5:
            continue
        if _overlap(tool.visible, undo.frame) or _overlap(tool.visible, redo.frame):
            faults.append("%s is under Undo or Redo" % tool.text)
        elif tool.shown_fully:
            if not tool.reachable:
                faults.append("%s cannot be reached" % tool.text)
        elif tool.frame[1] < cy:
            partial_top.append(tool.text)
        else:
            partial_bottom.append(tool.text)
    if len(partial_top) > 1 or len(partial_bottom) > 1:
        faults.append("more than one partial row at an edge: %r, %r" % (partial_top, partial_bottom))
    if partial_top and offset <= 0.5:
        faults.append("%s is cut at the top with nothing hidden above" % partial_top[0])
    if partial_bottom and offset + ch >= content - 0.5:
        faults.append("%s is cut at the bottom with nothing hidden below" % partial_bottom[0])
    # A cut edge fades and says so (the column's accessibility value follows its fade).
    said = (column.get("v") or "").lower()
    hidden_above, hidden_below = offset > 0.5, offset + ch < content - 0.5
    if hidden_above != ("above" in said) or hidden_below != ("below" in said):
        faults.append("tools hidden above: %s, below: %s, but the column says %r (no fade there)" % (
            hidden_above, hidden_below, column.get("v")))
    if all_whole and (partial_top or partial_bottom):
        faults.append("cut though there is room: %r" % (partial_top + partial_bottom))
    # The Undo group keeps its gap from the column's end.
    if undo.frame[1] - (cy + ch) < 6.0:
        faults.append("the column ends %.1f pt above Undo" % (undo.frame[1] - (cy + ch)))
    return ["%s: %s" % (where, f) for f in faults], column


def _every_tool_is_reached_by_scrolling(b, where):
    """A finger drags the column up row by row: each tool is whole and reachable at some rest."""
    tools = _tools(b)
    column = _column(b, tools[0])
    wanted = {t["id"] for t in tools}
    seen = set()
    faults = []
    # From the top: an earlier case may have left the column scrolled.
    for _ in range(20):
        if column["scroll"][1] <= 0.5:
            break
        x, y, w, h = column.visible
        step = min(h * 0.6, 90.0)
        b.drag((x + w / 2.0, y + h * 0.3), (x + w / 2.0, y + h * 0.3 + step), ms=300, end_hold_ms=250)
        b.wait_still(column)
        _tools(b)
        column = _column(b)
    assert column["scroll"][1] <= 0.5, "%s: a finger cannot scroll the column back to its top" % where
    for _ in range(20):
        rest, column = _column_faults(b, where + ", scrolled")
        faults += rest
        seen |= {t["id"] for t in _tools(b, refresh=False) if t.shown_fully and t.reachable}
        offset, content = column["scroll"][1], column["scroll"][3]
        x, y, w, h = column.visible
        if seen >= wanted or offset + h >= content - 0.5:
            break
        step = min(h * 0.6, 90.0)
        b.drag((x + w / 2.0, y + h * 0.7), (x + w / 2.0, y + h * 0.7 - step), ms=300, end_hold_ms=250)
        b.wait_still(column)
    missing = sorted(wanted - seen)
    if missing:
        faults.append("%s: never whole and reachable while scrolling: %s" % (where, ", ".join(missing)))
    return faults


def _drawer(b, want):
    """The drawer opened or closed by its button (a workspace keeps its drawer's state)."""
    button = b.one(text="Drawer", cls="SKToggleButton")
    if (button.get("v") == "1") != want:
        steps.toggle(b, "Drawer")
    if want:
        b.wait_for(text="Drawer divider", shown=False)
    else:
        b.wait_gone(text="Drawer divider", shown=False)


def test_the_tool_column_shows_whole_tools_and_at_most_one_fading_row_at_a_cut_edge(b):
    """The column with the drawer closed, open, and open at its largest. Seen on the bench 11-28:
    its last groups ran on under Undo and Redo in a low window; with the drawer open half a
    button ended on a hard line right above Undo. The rule: at the iPad's size with the drawer
    closed every tool is whole; where the tools don't fit, whole rows and at most one partial row
    at each edge the column is cut at (it fades there: Apple's cue that there is more), nothing
    over Undo or Redo, and a finger's scroll brings every tool whole into reach."""
    _drawer(b, False)
    faults, _ = _column_faults(b, "drawer closed", all_whole=True)
    _drawer(b, True)
    b.wait_for(text="Drawer divider", shown=False)
    faults += _column_faults(b, "drawer open")[0]
    faults += _every_tool_is_reached_by_scrolling(b, "drawer open")
    # The drawer at its largest: its divider dragged up as far as it goes.
    divider = b.one(text="Drawer divider", shown=False)
    x = b.screen[0] + b.screen[2] * 0.5
    y = divider.frame[1] - 4.0  # (Taken from the 3D view's side of the line, and slowly.)
    b.drag((x, y), (x, b.screen[1] + b.screen[3] * 0.2), ms=2500, end_hold_ms=200)
    larger = b.one(text="Drawer divider", shown=False)
    assert larger.frame[1] < divider.frame[1] - 40.0, "the drawer did not grow: its divider at %.0f, was %.0f" % (
        larger.frame[1], divider.frame[1])
    faults += _column_faults(b, "drawer at its largest")[0]
    faults += _every_tool_is_reached_by_scrolling(b, "drawer at its largest")
    assert not faults, "; ".join(faults)


def _as_the_workspace_opens(b, name):
    steps.switch_workspace(b, name)
    faults = _column_faults(b, name)[0]
    faults += _every_tool_is_reached_by_scrolling(b, name)
    assert not faults, "; ".join(faults)


def test_the_tool_column_in_geometry_nodes_as_it_opens(b):
    """The node editor's drawer below at its large size (seen 11-29: two tools and a third cut on
    a hard edge above Undo): the same rule."""
    _as_the_workspace_opens(b, "Geometry Nodes")


def test_the_tool_column_in_uv_editing_as_it_opens(b):
    """The UV editor's drawer on the left, the column right of it, Edit Mode's many tools (seen
    11-29: cut on a hard edge lower down): the same rule."""
    _as_the_workspace_opens(b, "UV Editing")


def _divider_drag(b, from_dy, up, ms=1200, x_part=0.5):
    """A finger down `from_dy` points under the drawer's divider line, dragged `up` points: where
    the line was and where it is."""
    divider = b.one(text="Drawer divider", shown=False)
    x = b.screen[0] + b.screen[2] * x_part
    y = divider.frame[1] + divider.frame[3] / 2.0 + from_dy
    b.drag((x, y), (x, y - up), ms=ms, end_hold_ms=200)
    return divider.frame[1], b.one(text="Drawer divider", shown=False).frame[1]


def test_the_drawers_divider_is_taken_from_either_side_of_its_line(b):
    """Apple's divider takes a finger within 22 pt of its line, either side. Seen on the bench
    11-29: from the line down the drawer's own header took the touch and the drawer never moved,
    so a finger aimed at a 2 pt line resized it about every other time."""
    _drawer(b, True)
    faults = []
    for from_dy, x_part, where in ((-12.0, 0.5, "12 pt above the line"),
                                   (0.0, 0.5, "on the line"),
                                   (12.0, 0.6, "12 pt below it, between the header's groups"),
                                   (12.0, 0.3, "12 pt below it, on a header button")):
        was, now = _divider_drag(b, from_dy, 60.0, x_part=x_part)
        if abs((was - now) - 60.0) > 12.0:  # (A drag is recognised some 10 pt on.)
            faults.append("taken %s and dragged up 60 pt, the line went from %.0f to %.0f" % (
                where, was, now))
        _divider_drag(b, -12.0, now - was)  # (Back where it was, from the side that works.)
    assert not faults, "; ".join(faults)


def test_the_drawers_divider_follows_a_quick_drag(b):
    """A finger that sets off fast is past the divider's zone when the drag is recognised: the
    drag began in the zone, so it is the divider's (seen 11-29: nothing moved)."""
    _drawer(b, True)
    was, now = _divider_drag(b, -12.0, 150.0, ms=160)
    assert abs((was - now) - 150.0) <= 12.0, "the line went from %.0f to %.0f" % (was, now)


def test_a_tap_on_the_drawers_header_near_the_divider_is_the_headers(b):
    """The divider's zone lies over the top of the drawer's header: a tap there presses the
    header's button; only a drag across the line is the divider's."""
    _drawer(b, True)
    divider = b.one(text="Drawer divider", shown=False)
    play = b.one(text="Play", cls="SKButton")
    x = play.frame[0] + play.frame[2] / 2.0
    y = divider.frame[1] + 12.0
    assert play.frame[1] < y < play.frame[1] + play.frame[3], (play.frame, divider.frame)
    playing = "result = bpy.context.screen.is_animation_playing"
    try:
        b.tap((x, y))
        b.wait_until(lambda: b.py(playing), timeout=3.0, what="the animation plays")
    finally:
        if b.py(playing):
            b.py("bpy.ops.screen.animation_cancel(restore_frame=True)\n")
    assert b.one(text="Drawer divider", shown=False).frame[1] == divider.frame[1]


def test_the_dock_buttons_open_and_close_the_properties(b):
    button = b.one(text="Properties", cls="SKToggleButton")
    assert not b.find(text="Transform", cls="SKSectionHeader", refresh=False)
    b.tap(button)
    b.wait_for(text="Transform", cls="SKSectionHeader")
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_gone(text="Transform", cls="SKSectionHeader")


def _view_text(b):
    found = b.find(cls="SHViewTextReadout", shown=False)
    assert len(found) == 1, "the 3D view's text: %d readouts" % len(found)
    return [round(x) for x in found[0].frame[:2]]


SEARCH = ("_w = bpy.context.window\n"
          "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
          "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
          "with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
          "    bpy.ops.wm.search_menu('INVOKE_DEFAULT')\n")


TEXT_ON = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
           "         key=lambda a: a.width * a.height)\n"
           "_a.spaces.active.overlay.show_text = True\n_a.tag_redraw()\nresult = 1\n")


def test_the_3d_views_text_stays_while_a_menu_or_search_is_open(b):
    """Seen 11-29: with the SHARiT menu open the text jumped from beside the tool column to
    right of the window's middle, with Search open further still (the reports row at the bottom
    was counted as part of the tool column).

    Text Info is turned on first: Touch's factory startup has it off since 12-07
    (`test_default_startup.py`)."""
    b.py(TEXT_ON)
    b.wait_until(lambda: len(b.find(cls="SHViewTextReadout", shown=False)) == 1,
                 what="the 3D view's text shown")
    home = _view_text(b)
    faults = []
    for name, shows in (("S", {"text": "About -=S=-"}), ("Search", {"cls": "SHSearchListView"}),
                        ("Overlays", {"text": "Viewport Overlays"})):
        if name == "Search":
            # (Touch's right column has no Search button since 12-07: Menu Search as F3 over the
            # 3D view opens it, as `test_search.py` does.)
            b.py(SEARCH)
        else:
            hold.open_options(b, name)  # (Overlays: a hold on its switch.)
        b.wait_for(**shows)
        time.sleep(1.0)  # (Blender's next draws.)
        if _view_text(b) != home:
            faults.append("with %s open the text is at %r, was at %r" % (name, _view_text(b), home))
        b.tap(b.view3d_point(0.4, 0.85))
        b.wait_until(lambda: not [v for v in b.views() if v.cls in b.POPUP_CLASSES],
                     what="%s closing" % name)
        time.sleep(0.6)
        if _view_text(b) != home:
            faults.append("after %s closed the text is at %r, was at %r" % (name, _view_text(b), home))
    assert not faults, "; ".join(faults)

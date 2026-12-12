# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""With the Undo and Redo arrows hidden, the tool column runs to the bottom of the screen (the
user, 12-09, with a picture: the column faded out 72 % down, the rest of the screen empty under
it: "if the toolbar can be displayed, the whole thing can be displayed from top to bottom, all
the way to the bottom of the very bottom of the app or the screen ... It should just fade at the
bottom of the screen, and then only clip ... when we open the drawer or we enable the undo and
redo buttons").

The master's rules (12-09): arrows hidden and no drawer, the column's room runs to the window's
bottom edge, cut by the edge's fade, and its last tool scrolls clear of the safe area's bottom
where a tap runs it; tools that fit end at the last tool; arrows shown, as before; a drawer, the
gap above its top; the puck's dot rests the standard gap right of the column, the Adjust Last
Operation capsule starts right of it; the switch works live both ways. `sharit_touch_layout.mm`,
`-sk_toolsReachBottom`, `-sk_placeToolsFoot`."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import test_puck_option as po  # noqa: E402
import test_undo_redo_option as ur  # noqa: E402
import workspace_steps as steps  # noqa: E402
from bench import IPAD_POINTS  # noqa: E402

EDIT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
        "bpy.ops.object.mode_set(mode='EDIT')\nresult = bpy.context.mode")
TOOL = ("result = bpy.context.workspace.tools.from_space_view3d_mode(bpy.context.mode)"
        ".idname")
GAP = 10.0  # (the standard gap, `k_gap`)


def _column(b):
    return b.one(cls="SHToolScrollView")


def _window(b):
    return b.one(cls="SHTouchLayoutView")["f"]


def _foot(b):
    """The column's foot on screen: its scroll view's frame bottom."""
    x, y, w, h = _column(b).frame
    return y + h


def _arrows_off(b):
    b.py(ur.OFF)
    b.wait_until(lambda: not ur._arrows(b), timeout=5.0, what="the arrows hidden")
    time.sleep(0.8)


def _arrows_on(b):
    b.py(ur.ON)
    b.wait_until(lambda: len(ur._arrows(b)) == 2, timeout=5.0, what="the arrows shown")
    time.sleep(0.8)


def _tool_buttons(b):
    return [v for v in b.find(cls="SKButton", inside=_column(b), shown=False)
            if v.get("id", "").startswith("builtin")]


def _contrast_at(b, pic, column, y):
    """How far the column's pixels at `y` are from the backdrop just right of it (the glass
    against the viewport): the edge's fade brings them together."""
    sc = b.picture_scale(pic, b.screen[2])
    x, _y, w, _h = column.frame

    def rgb(px, py):
        return b.picture_rgb(pic, int((px - b.screen[0]) * sc), int((py - b.screen[1]) * sc))[:3]
    inside = [rgb(x + w * f, y) for f in (0.15, 0.3, 0.7, 0.85)]
    back = rgb(x + w + 14, y)
    return sum(sum(abs(c[i] - back[i]) for i in range(3)) for c in inside) / len(inside)


def _reaches_bottom(b, what):
    wx, wy, ww, wh = _window(b)
    b.wait_until(lambda: abs(_foot(b) - (wy + wh)) <= 1.0, timeout=5.0,
                 what="%s: the column's foot at the window's bottom (%.1f, window %.1f)" %
                 (what, _foot(b), wy + wh))
    column = _column(b)
    content = column.get("scroll")
    assert content and content[3] > column.frame[3] + 1, (
        "%s: the column does not scroll (%r): pick a mode with more tools" % (what, content))
    # (The edge fades: the glass at the very bottom is nearer the backdrop than 80 pt up.)
    pic = b.picture("full_height_%s" % what.replace(" ", "_"))
    foot = _foot(b)
    low, high = _contrast_at(b, pic, column, foot - 3), _contrast_at(b, pic, column, foot - 80)
    assert low < high * 0.7, "%s: the bottom edge does not fade (%.0f at the edge, %.0f above)" % (
        what, low, high)


def _last_tool_taps(b, what):
    """Scrolled to its end, the last tool stands whole above the safe area's bottom (the
    standard gap above it at least), and a tap on it makes it the tool in use."""
    wx, wy, ww, wh = _window(b)
    for _ in range(6):
        x, y, w, h = _column(b).visible
        b.drag((x + w / 2, y + h * 0.85), (x + w / 2, y + h * 0.15), ms=300, end_hold_ms=200,
               settle=0.6)
    last = max(_tool_buttons(b), key=lambda v: v.frame[1])
    assert last.shown_fully, "%s: the last tool is not whole at the column's end: %r" % (what, last)
    assert last.frame[1] + last.frame[3] <= wy + wh - GAP + 0.5, (
        "%s: the last tool reaches into the bottom edge: %r (window bottom %.1f)" % (
            what, last.frame, wy + wh))
    b.tap(last, settle=0.6)
    b.wait_until(lambda: b.py(TOOL) == last.get("id"), timeout=4.0,
                 what="%s: a tap on the last tool (%s) makes it the tool in use (%r)" % (
                     what, last.get("id"), b.py(TOOL)))


def _nothing_over_the_column(b, what):
    column = _column(b).frame
    others = po._puck(b) + [v for v in b.find(text="Adjust Last Operation") if v.visible[2] > 0]
    crossed = [(v.cls, v.visible) for v in others
               if v.visible[0] < column[0] + column[2] and column[0] < v.visible[0] + v.visible[2]
               and v.visible[1] < column[1] + column[3] and column[1] < v.visible[1] + v.visible[3]]
    assert not crossed, "%s: over the column: %r (column %r)" % (what, crossed, column)


def _restore(b):
    b.py(ur.ON)


def test_arrows_hidden_the_column_runs_to_the_bottom_and_its_last_tool_is_tapped(b):
    b.reset()
    try:
        assert b.py(EDIT) == "EDIT_MESH"
        _arrows_off(b)
        _reaches_bottom(b, "edit mode")
        _nothing_over_the_column(b, "edit mode")
        _last_tool_taps(b, "edit mode")
    finally:
        _restore(b)


def test_portrait_the_same(b):
    b.reset()
    try:
        b.size_window(744, 1032)
        time.sleep(1.5)
        assert b.py(EDIT) == "EDIT_MESH"
        _arrows_off(b)
        _reaches_bottom(b, "edit mode portrait")
        _nothing_over_the_column(b, "edit mode portrait")
        _last_tool_taps(b, "edit mode portrait")
    finally:
        _restore(b)
        # (Back to the copy's standard size, not the size the test began at: a window that was
        # already wrong then would stay wrong for every later test.)
        b.size_window(*IPAD_POINTS)


def test_tools_that_fit_end_at_the_last_tool(b):
    """Object Mode's tools fit the bench's screen: the column ends at its last tool, nothing
    under it is cut and the column does not scroll."""
    b.reset()
    try:
        _arrows_off(b)
        column = _column(b)
        content = column.get("scroll")
        assert content and content[3] <= column.frame[3] + 1.0, (
            "Object Mode's column scrolls here (%r in %r): the bench's screen is too short for "
            "this case" % (content, column.frame))
        last = max(_tool_buttons(b), key=lambda v: v.frame[1])
        assert last.shown_fully, "the last tool is cut: %r" % last
        assert _foot(b) - (last.frame[1] + last.frame[3]) < 24.0, (
            "the column runs on past its last tool: foot %.1f, last tool %r" % (_foot(b), last.frame))
    finally:
        _restore(b)


def test_arrows_shown_the_column_ends_above_undo(b):
    b.reset()
    assert b.py(EDIT) == "EDIT_MESH"
    _arrows_on(b)
    undo = next(v for v in ur._arrows(b) if v.text == "Undo")
    glass_top = undo.frame[1]
    assert _foot(b) <= glass_top - 4.0, "the column reaches Undo: foot %.1f, Undo %r" % (
        _foot(b), undo.frame)


def test_a_drawer_cuts_the_column_above_it_and_closed_it_runs_down_again(b):
    b.reset()
    try:
        assert b.py(EDIT) == "EDIT_MESH"
        _arrows_off(b)
        _reaches_bottom(b, "before the drawer")
        steps.toggle(b, "Drawer")
        bar = b.wait_for(ident="drawer.bar", timeout=8.0)
        time.sleep(1.0)
        top = b.one(ident="drawer.bar").frame[1]
        b.wait_until(lambda: _foot(b) <= top - GAP + 1.0, timeout=5.0,
                     what="the column ends the gap above the drawer (foot %.1f, drawer %.1f)" %
                     (_foot(b), top))
        steps.toggle(b, "Drawer")
        b.wait_until(lambda: not [v for v in b.find(ident="drawer.bar") if v.visible[3] > 0],
                     timeout=8.0, what="the drawer closed")
        time.sleep(1.0)
        _reaches_bottom(b, "after the drawer")
    finally:
        _restore(b)


def test_the_switch_flipped_twice_in_one_session(b):
    b.reset()
    try:
        assert b.py(EDIT) == "EDIT_MESH"
        for turn in (1, 2):
            _arrows_off(b)
            _reaches_bottom(b, "hidden %d" % turn)
            _nothing_over_the_column(b, "hidden %d" % turn)
            _arrows_on(b)
            undo = next(v for v in ur._arrows(b) if v.text == "Undo")
            b.wait_until(lambda: _foot(b) <= undo.frame[1] - 4.0, timeout=5.0,
                         what="shown %d: the column ends above Undo (foot %.1f, Undo %r)" %
                         (turn, _foot(b), undo.frame))
    finally:
        _restore(b)

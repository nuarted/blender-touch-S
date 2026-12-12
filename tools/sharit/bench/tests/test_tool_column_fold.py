# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's tool column folds into one glass button, "Tools", and unfolds out of it (the user,
12-05: "I want this to collapse into one toolbar icon, and you hit that icon ... unfold out like
some of the liquid glass examples"; the master's rules: the button toggles, picking a tool leaves
the column as it is, the state is kept across launches; VoiceOver hears "Tools", "collapsed" or
"expanded", and the folded tools are out of the tree; Undo and Redo and the mode group above stay
where they are).

The column's tools are Blender's toolbar for the mode (`space_toolsystem_toolbar.py`,
`VIEW3D_PT_tools_active`: Object Mode's Select Box, Cursor, Move, Rotate, Scale, Transform,
Annotate, Measure, Add Cube); a tap on one sets the tool (`wm.tool_set_by_id`, as a click on
Blender's toolbar button does). Sources: `sharit_touch_layout.mm` (`sk_setToolsOpen:animated:`,
`SHToolsMerge`, `sk_buildToolsIn:below:`)."""

import time

TOGGLE = "tools-toggle"
OBJECT_TOOL = "result = bpy.context.workspace.tools.from_space_view3d_mode('OBJECT').idname"
# Object Mode's column, top to bottom (each group's button shows its first tool after a reset).
OBJECT_COLUMN = ["builtin.select_box", "builtin.cursor", "builtin.move", "builtin.rotate",
                 "builtin.scale", "builtin.transform", "builtin.annotate", "builtin.measure",
                 "builtin.primitive_cube_add"]
# From the Tools button's top to the first tool's: the button's row (44.5), its glass's insets
# (3 + 3) and the gap between the column's sections (10).
STEP = 44.5 + 3.0 + 3.0 + 10.0


def _toggle(b):
    return b.one(ident=TOGGLE)


def _tools(b):
    """The column's tool buttons on screen, by their tool."""
    return {v["id"]: v for v in b.find(cls="SKButton") if v.get("id") in OBJECT_COLUMN}


def _settled(b, open_):
    """Waits until the column has finished folding or unfolding: the button says so, and the
    tools are all there (and still) or all gone."""
    want = "expanded" if open_ else "collapsed"

    def done():
        if _toggle(b).get("v") != want:
            return False
        tools = _tools(b)
        # (Folded: the scroller hidden too, at the fold's end; the tools' content fades first.)
        return len(tools) == len(OBJECT_COLUMN) if open_ else (
            not tools and not b.find(cls="SHToolScrollView"))
    b.wait_until(done, timeout=5.0, what="the column %s" % want)
    if open_:
        last = None
        end = time.time() + 3.0
        while time.time() < end:
            now = {k: tuple(v["f"]) for k, v in _tools(b).items()}
            if now == last:
                return now
            last = now
            time.sleep(0.15)
        raise AssertionError("the tools kept moving: %r" % last)
    return {}


def _undo(b):
    return tuple(b.one(text="Undo", cls="SKButton")["f"])


def _open(b):
    if _toggle(b).get("v") == "collapsed":
        b.tap(_toggle(b))
        _settled(b, True)


def _close_to(a, c, what):
    assert all(abs(x - y) <= 0.5 for x, y in zip(a, c)), "%s: %r, was %r" % (what, a, c)


def test_folded_the_column_is_one_tools_button_and_no_tool_is_in_the_tree(b):
    """Open (the default), a tap on Tools folds the column: one button, "Tools", "collapsed", and
    none of the mode's tools in the view tree (hidden: VoiceOver skips them, a touch can't reach
    them); Undo and Redo where they were."""
    b.reset()
    open_frames = _settled(b, True)
    toggle = _toggle(b)
    assert toggle.get("l") == "Tools" and toggle.get("v") == "expanded", toggle
    assert toggle.reachable, toggle
    undo = _undo(b)
    try:
        b.tap(toggle)
        _settled(b, False)
        assert len(b.find(ident=TOGGLE)) == 1
        assert not b.find(cls="SHToolScrollView"), "the column's scroller is still shown"
        assert not _tools(b), _tools(b)
        _close_to(_undo(b), undo, "Undo moved when the column folded")
        # (The button where it was: the column's top.)
        _close_to(tuple(_toggle(b)["f"]), tuple(toggle["f"]), "the Tools button moved")
        assert open_frames
    finally:
        _open(b)


SELECTED = "result = sorted(o.name for o in bpy.context.selected_objects)"


def test_folded_a_tap_where_the_column_was_reaches_the_3d_view(b):
    """Folded, the column's room is the 3D view's: a tap on empty space where Move's button was,
    with Select Box (Object Mode's default), deselects everything, as a click on nothing does
    (`view3d.select` with `deselect_all`, `blender_default.py`). Before the tap the factory
    file's Cube is selected."""
    b.reset()
    where = _settled(b, True)["builtin.move"]
    point = (where[0] + where[2] / 2.0, where[1] + where[3] / 2.0)
    assert b.py(SELECTED) == ["Cube"], b.py(SELECTED)
    assert b.py(OBJECT_TOOL) == "builtin.select_box", b.py(OBJECT_TOOL)
    try:
        b.tap(_toggle(b))
        _settled(b, False)
        b.tap(point)
        b.wait_until(lambda: b.py(SELECTED) == [],
                     what="nothing selected after the tap (%r)" % b.py(SELECTED))
        assert _toggle(b).get("v") == "collapsed"
    finally:
        _open(b)


def test_unfolded_every_tool_is_back_at_its_row(b):
    """Folded and opened again: every tool of Object Mode is back, at the same frame as before it
    folded, the first a button's row and the sections' gap under Tools, each right under the
    other in Tools' column (same left edge and width)."""
    b.reset()
    before = _settled(b, True)
    try:
        b.tap(_toggle(b))
        _settled(b, False)
        b.tap(_toggle(b))
        after = _settled(b, True)
        for idname in OBJECT_COLUMN:
            _close_to(after[idname], before[idname], "%s's frame after unfolding" % idname)
        toggle = _toggle(b)
        assert toggle.get("v") == "expanded", toggle
        tx, ty, tw, th = toggle["f"]
        fx, fy, fw, fh = after[OBJECT_COLUMN[0]]
        assert abs((fy - ty) - STEP) <= 0.5, "the first tool is %.1f pt under Tools" % (fy - ty)
        assert abs(fx - tx) <= 0.5 and abs(fw - tw) <= 0.5, (toggle, after[OBJECT_COLUMN[0]])
        rows = [after[i][1] for i in OBJECT_COLUMN]
        assert rows == sorted(rows), rows
        assert b.one(ident="builtin.select_box").reachable
    finally:
        _open(b)


def test_a_tool_picked_from_the_open_column_leaves_it_open(b):
    """Open, a tap on Rotate sets Rotate (Blender's tool for Object Mode) and the column stays
    open, every tool still there."""
    b.reset()
    _settled(b, True)
    rotate = b.one(ident="builtin.rotate")
    assert rotate.reachable, rotate
    b.tap(rotate)
    b.wait_until(lambda: b.py(OBJECT_TOOL) == "builtin.rotate",
                 what="the tool Rotate (it is %s)" % b.py(OBJECT_TOOL))
    time.sleep(0.6)
    assert _toggle(b).get("v") == "expanded", _toggle(b)
    assert len(_tools(b)) == len(OBJECT_COLUMN), sorted(_tools(b))


def test_the_column_starts_folded_at_every_launch(b):
    """Open, then the app quit and opened again: the column is folded (the user, 12-06: "the
    default state of the toolbar to be collapsed ... unless you press that button"); within a
    session it stays as it was left. A tap opens it with every tool."""
    b.reset()
    _settled(b, True)
    try:
        b.quit()
        b.launch()
        b.reset(tools=False)
        _settled(b, False)
        assert not _tools(b)
        b.tap(_toggle(b))
        _settled(b, True)
        assert _toggle(b).get("v") == "expanded"
    finally:
        _open(b)


# The toolbox's colours (the user, 12-06): white while the column is folded, the accent while it
# is open, the blue of the tool in use (`SKTheme.accent`, the system's blue, as the glass shows it:
# about (72, 157, 255) on the bench; the system's own value moves with the appearance and the
# glass, so the family is judged: strong blue, little red, green between).


def _is_accent(c, tolerance=None):
    r, g, b = c
    return b > 200 and b - r > 110 and 80 < g < 200


def _toolbox_colour(b):
    """The most saturated colour among the Tools button's brightest pixels, in the app's own
    picture (the glyph, not the glass behind it)."""
    button = _toggle(b)
    picture = b.picture("tools_toggle_colour")
    scale = b.picture_scale(picture, b.one(cls="SHTouchLayoutView")["f"][2])
    x, y, w, h = button["f"]
    pixels = [b.picture_rgb(picture, px, py)
              for py in range(int(y * scale), int((y + h) * scale), 2)
              for px in range(int(x * scale), int((x + w) * scale), 2)]
    bright = sorted(pixels, key=lambda p: -sum(p))[:max(8, len(pixels) // 20)]
    r = sum(p[0] for p in bright) / len(bright)
    g = sum(p[1] for p in bright) / len(bright)
    bl = sum(p[2] for p in bright) / len(bright)
    return (r, g, bl)


ICON_NAME = r"""
_objc.object_getClassName.restype = ctypes.c_char_p
_objc.object_getClassName.argtypes = [ctypes.c_void_p]
_utf8 = lambda s: ctypes.cast(_msg(s, b'UTF8String'), ctypes.c_char_p).value if s else None
def _find(v):
    if _objc.object_getClassName(v) == b'SHToolsButton':
        return v
    subs = _msg(v, b'subviews')
    for i in range(_msg(subs, b'count', restype=ctypes.c_ulong)):
        found = _find(_msg(subs, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,)))
        if found:
            return found
    return None
_set = _msg(_msg(_app, b'connectedScenes'), b'allObjects')
result = None
for _i in range(_msg(_set, b'count', restype=ctypes.c_ulong)):
    _wins = _msg(_msg(_set, b'objectAtIndex:', _i, argtypes=(ctypes.c_ulong,)), b'windows')
    for _j in range(_msg(_wins, b'count', restype=ctypes.c_ulong)):
        _t = _find(_msg(_wins, b'objectAtIndex:', _j, argtypes=(ctypes.c_ulong,)))
        if _t:
            _n = _msg(_t, b'icon')
            result = _utf8(_n).decode() if _n else None
"""


def test_the_toolbox_is_lit_while_open_and_white_folded(b):
    """The Tools button shows the toolbox (`SHARIT_TOOLBOX`). While the column is open it is lit
    as the tool in use is, the lit menu row's subdued blue glass with the toolbox in the row's
    yellow (-=S=-, 12-09, the user: "anywhere there's blue and white ... I want it to be that
    yellow"; before, 12-06: a white toolbox on the accent glow). Folded: white, no glass.
    VoiceOver hears "Tools", collapsed or expanded."""
    import colorsys
    import test_tool_glow as glow
    b.reset()
    _settled(b, True)
    try:
        assert _toggle(b).text == "Tools", _toggle(b)
        assert b.py(b._OBJC + ICON_NAME) == "SHARIT_TOOLBOX", "the Tools button's icon is not the toolbox"
        time.sleep(0.6)

        def colours(view):
            grid, _, _ = glow._pixels(b, view)
            values = list(grid.values())
            n = max(10, len(values) // 25)
            brightest = glow._mean(sorted(values, key=lambda c: -sum(c))[:n])
            bluest = glow._mean(sorted(values, key=lambda c: -(c[2] - c[0]))[:n])
            return brightest, bluest
        glyph, light = colours(_toggle(b))
        _, tool_light = colours(b.one(ident="builtin.select_box"))
        assert glow._is_yellow(glyph), "open, the toolbox is not the lit row's yellow: %r" % (glyph,)
        assert glow._is_lit_glass(light), "open, no lit glass behind the toolbox: %r" % (light,)
        lh = colorsys.rgb_to_hsv(*(x / 255.0 for x in light))[0]
        th = colorsys.rgb_to_hsv(*(x / 255.0 for x in tool_light))[0]
        assert abs(lh - th) < 0.04, (
            "open, the toolbox's glass %r (hue %.3f) is not the tool's %r (%.3f)" % (
                light, lh, tool_light, th))
        b.tap(_toggle(b))
        _settled(b, False)
        time.sleep(0.6)
        glyph, light = colours(_toggle(b))
        assert min(glyph) > 200, "folded, the toolbox is not white: %r" % (glyph,)
        assert light[2] - light[0] < 40, "folded, the toolbox is still lit: %r" % (light,)
    finally:
        _open(b)


# The modes whose column is longer than its room at the bench's size (it scrolls, its cut edge a
# half row above Undo), entered as Blender's mode menu does (`object.mode_set`).
LONG_COLUMNS = [("Edit Mode", "EDIT", "builtin.extrude_region"),
                ("Sculpt Mode", "SCULPT", None),
                ("Weight Paint", "WEIGHT_PAINT", None)]


def _strip_mean(b, picture, x_pt, y0_pt, y1_pt, scale):
    """The mean brightness of a 1 pt wide strip of the picture from y0 to y1 (points)."""
    x = int(round(x_pt * scale))
    total, n = 0.0, 0
    for y in range(int(y0_pt * scale), int(y1_pt * scale), 2):
        total += sum(b.picture_rgb(picture, x, y)) / 3.0
        n += 1
    return total / max(n, 1)


def test_a_long_column_s_glass_ends_at_its_room_above_undo(b):
    """In each mode with a long column, under Undo and Redo is the 3D view: nothing of the
    column's glass (12-05, on the iPad: in Edit Mode the section from Extrude on ran on behind
    Undo and Redo to the screen's bottom, drawn by the Tools button's glass container past the
    column's clip). Judged in the app's picture (`Bench.picture`: what a person sees): a strip
    down the column's middle from under Redo's glass to near the bottom is as bright as a strip
    of the 3D view beside it, not the glass's dark."""
    for name, mode, wait in LONG_COLUMNS:
        b.reset()
        _settled(b, True)
        b.py("bpy.ops.object.mode_set(mode=%r)" % mode)
        if wait:
            b.wait_for(ident=wait)
        time.sleep(1.0)  # (The glass settles over what is under it for a moment after a change.)
        redo = b.one(text="Redo", cls="SKButton")["f"]
        width = b.one(cls="SHTouchLayoutView")["f"][2]
        picture = b.picture("tool_column_room_%s" % mode.lower())
        scale = b.picture_scale(picture, width)
        top = redo[1] + redo[3] + 3.0 + 12.0  # (Under Redo's glass and its shadow.)
        bottom = picture[1] / scale - 12.0
        assert bottom - top > 40.0, (name, top, bottom)
        mid = redo[0] + redo[2] / 2.0
        column = _strip_mean(b, picture, mid, top, bottom, scale)
        view = _strip_mean(b, picture, mid + 140.0, top, bottom, scale)
        assert abs(column - view) < 10.0, (
            "%s: under Redo the column's strip is %.0f bright, the 3D view beside it %.0f (%s)"
            % (name, column, view, b.last_picture))
    b.py("bpy.ops.object.mode_set(mode='OBJECT')")

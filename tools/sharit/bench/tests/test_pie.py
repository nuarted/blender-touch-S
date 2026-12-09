# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The pie system in Touch and in the SHARiT style (plan decision 33: "bring over the whole SHARiT
pie menu system exactly"; the game controller with it): the Pencil's squeeze opens the pie where
the Pencil hovers, a pick makes that brush the one the next stroke sculpts with, the Pencil's
double tap brings the entry before it back, a game controller opens and walks the pie and holds
the quick meters. Every test runs in both styles (`..._touch`, `..._sharit`): it is one pie.

The squeeze, the double tap and the controller come in where the real ones do: the squeeze and
the double tap at the door the window's Pencil delegate hands them to, the controller as the
state `GHOST_ISystem::getGamepadState` reports (`bench.py`: `pencil_squeeze`, `pencil_double_tap`,
`gamepad`). A test judges by what the pie shows and by what the next stroke does to the mesh.

What a brush does is the manual's (`sculpt_paint/sculpting/brushes/brushes.rst`, quoted in
`test_sculpt.py`); the controller's controls are the code's (`gamepad_tick`,
`wm_ios_native_ui.cc`; `pollGamepad`, `GHOST_NativeUIIOS.mm`).
"""

import time

import sculpt_steps as s

PIE = "GHOSTSculptPieView"
ELEMENT = "GHOSTPieElement"
METER_TITLES = ("Size", "Strength", "Falloff")


def _both(fn):
    """One test in each interface style: `test_<name>_touch` and `test_<name>_sharit`."""
    for style, tag in s.STYLES:
        def test(b, _style=style):
            fn(b, _style)
        test.style = style
        test.__doc__ = fn.__doc__
        test.__name__ = "test_%s_%s" % (fn.__name__.lstrip("_"), tag)
        globals()[test.__name__] = test
    return fn


BRUSH = "result = bpy.context.tool_settings.sculpt.brush.name\n"
BRUSH_VALUES = ("_p = bpy.context.tool_settings.sculpt\n_b = _p.brush\n"
                "_u = _p.unified_paint_settings\n"
                "result = {'size': (_u.size if _b.use_unified_size else _b.size),\n"
                "          'strength': (_u.strength if _b.use_unified_strength else _b.strength),\n"
                "          'hardness': _b.hardness}\n")


def _pie(b):
    """The pie's view, or None."""
    found = b.find(cls=PIE)
    return found[0] if found else None


def _elements(b):
    """The pie's entries that are shown: (name, view); the name is the entry's own label."""
    return [(v.text, v) for v in b.find(cls=ELEMENT)]


def _entry(b, name):
    for n, v in _elements(b):
        if n == name:
            return v
    raise AssertionError("the pie shows no %r: %r" % (name, [n for n, _ in _elements(b)]))


def _open_by_squeeze(b, where):
    """Squeeze and let go with the Pencil hovering at `where`: the pie opens there and stays."""
    taken = b.pencil_squeeze(where, phases=(0, 2))
    assert taken == [True, True], "the pie system did not take the squeeze: %r" % (taken,)
    pie = b.wait_for(cls=PIE)
    return pie


def _scene(b, style):
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    assert _pie(b) is None, "a pie is open before the squeeze"
    return s.at(b, 0.0, 0.0)


@_both
def _a_squeeze_opens_the_pie_where_the_pencil_hovers(b, style):
    """In Sculpt Mode the Pencil's squeeze opens the pie around the point the Pencil hovers at:
    its entries stand around that point, the Sculpt palette's first brush (Draw) among them; a
    second squeeze closes it."""
    where = _scene(b, style)
    _open_by_squeeze(b, where)
    entries = _elements(b)
    names = [n for n, _ in entries]
    assert "Draw" in names and "Smooth" in names, names
    xs = [v.center[0] for _, v in entries]
    ys = [v.center[1] for _, v in entries]
    assert min(xs) < where[0] < max(xs) and min(ys) < where[1] < max(ys), (
        "the pie is not around the Pencil's point %r: x %r..%r, y %r..%r" %
        (where, min(xs), max(xs), min(ys), max(ys)))
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=PIE)


@_both
def _a_pick_in_the_pie_is_the_brush_the_next_stroke_sculpts_with(b, style):
    """A tap on a pie entry makes it the active brush and closes the pie, and the next Pencil
    stroke is that brush's: with Draw the surface under the stroke rises ("pushing vertices
    ... outwards"), after picking Smooth the same stroke over that bump lowers it again."""
    where = _scene(b, style)
    s.snap(b)
    s.stroke(b)
    raised = s.diff(b)
    assert raised["moved"] > 0 and raised["out"] > 0.0, raised
    _open_by_squeeze(b, where)
    b.tap(_entry(b, "Smooth"))
    b.wait_gone(cls=PIE)
    b.wait_until(lambda: b.py(BRUSH) == "Smooth", what="Smooth to be the active brush")
    s.snap(b, "bump")
    s.stroke(b)
    smoothed = s.diff(b, "bump")
    assert smoothed["moved"] > 0, smoothed
    assert smoothed["out"] < 0.0, "Smooth did not lower the bump: %r" % (smoothed,)


def _pick(b, where, name):
    _open_by_squeeze(b, where)
    b.tap(_entry(b, name))
    b.wait_gone(cls=PIE)
    b.wait_until(lambda: b.py(BRUSH) == name, what="%s to be the active brush" % name)


@_both
def _a_double_tap_brings_the_entry_before_back(b, style):
    """The Pencil's double tap goes back to the pie entry picked before the current one, and
    again to the one before that: Smooth, then Clay Strips picked in the pie; a double tap gives
    Smooth, another gives Clay Strips."""
    where = _scene(b, style)
    _pick(b, where, "Smooth")
    _pick(b, where, "Clay Strips")
    assert b.pencil_double_tap(), "the pie system did not take the double tap"
    b.wait_until(lambda: b.py(BRUSH) == "Smooth", what="the double tap to bring Smooth back")
    assert b.pencil_double_tap()
    b.wait_until(lambda: b.py(BRUSH) == "Clay Strips",
                 what="the second double tap to bring Clay Strips back")


@_both
def _with_the_pencil_set_to_ignore_nothing_happens(b, style):
    """iPadOS's Pencil setting at Ignore (made up here): the squeeze opens no pie and the double
    tap changes no brush; the pie system still takes both, so nothing else acts on them."""
    where = _scene(b, style)
    b.pencil_setting("ignore")
    try:
        assert b.pencil_squeeze(where, phases=(0, 2)) == [True, True]
        time.sleep(0.5)
        assert _pie(b) is None, "the pie opened though the Pencil is set to Ignore"
        assert b.pencil_double_tap()
        time.sleep(0.5)
        assert b.py(BRUSH) == "Draw", b.py(BRUSH)
    finally:
        b.pencil_setting("system")


@_both
def _outside_sculpt_and_edit_mode_a_squeeze_opens_no_pie(b, style):
    """In Object Mode there is no pie: a squeeze opens none."""
    s.ball(b)
    assert b.py("result = bpy.context.mode") == "OBJECT"
    b.pencil_squeeze(s.at(b, 0.0, 0.0), phases=(0, 2))
    time.sleep(0.5)
    assert _pie(b) is None


@_both
def _the_controllers_stick_click_opens_the_pie_and_b_closes_it(b, style):
    """A game controller's stick click opens the pie; B steps back out of it until it is
    closed."""
    _scene(b, style)
    try:
        b.gamepad()                      # connected, nothing held
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=PIE)
        for _ in range(4):
            if _pie(b) is None:
                break
            b.gamepad(buttons=("b",))
        b.wait_gone(cls=PIE)
    finally:
        b.gamepad_off()


@_both
def _the_controller_picks_a_brush_in_the_pie(b, style):
    """With the pie open the stick moves the focus to an entry and A picks it: the active brush
    is another one than Draw and the pie has closed."""
    _scene(b, style)
    try:
        b.gamepad()
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=PIE)
        b.gamepad(stick=(1.0, 0.0))      # the focus to the entry on the right
        b.gamepad(buttons=("a",))
        b.wait_gone(cls=PIE)
        b.wait_until(lambda: b.py(BRUSH) != "Draw", what="the controller's pick to change the brush")
        assert b.py(BRUSH) in s.brush_names(b), b.py(BRUSH)
    finally:
        b.gamepad_off()


@_both
def _the_controllers_shoulder_buttons_step_through_the_palettes(b, style):
    """With the pie open L1 shows the next palette (Move after Sculpt: Grab is in it, Draw is
    not) and L2 the one before again."""
    _scene(b, style)
    try:
        b.gamepad()
        b.gamepad(buttons=("stick",))
        b.wait_for(cls=PIE)
        assert "Draw" in [n for n, _ in _elements(b)]
        b.gamepad(buttons=("l1",))
        b.wait_until(lambda: "Grab" in [n for n, _ in _elements(b)], what="the Move palette")
        assert "Draw" not in [n for n, _ in _elements(b)]
        b.gamepad(l2=1.0)
        b.wait_until(lambda: "Draw" in [n for n, _ in _elements(b)], what="the Sculpt palette again")
    finally:
        b.gamepad(buttons=("b",))
        b.gamepad(buttons=("b",))
        b.gamepad(buttons=("b",))
        b.gamepad_off()


def _meter(b, style, hold, key, grows, push=0.8):
    """Holds `hold` on the controller, pushes the stick right for a while, lets go; returns the
    brush's values before and after."""
    before = b.py(BRUSH_VALUES)
    try:
        b.gamepad()
        b.gamepad(release=False, **hold)
        b.wait_for(text=key, cls="UILabel")
        b.gamepad(stick=(1.0 if grows else -1.0, 0.0), hold=push, release=False, **hold)
        b.gamepad()                      # let go: the meter closes
        b.wait_gone(text=key, cls="UILabel")
    finally:
        b.gamepad_off()
    time.sleep(0.4)
    return before, b.py(BRUSH_VALUES)


@_both
def _the_size_meter_makes_the_next_stroke_reach_further(b, style):
    """Holding L1 shows the Size meter under the brush and the stick to the right makes the
    brush larger: the same stroke then moves more of the mesh than before."""
    _scene(b, style)
    s.snap(b)
    s.stroke(b)
    small = s.diff(b)
    s.undo(b, style)
    before, after = _meter(b, style, {"buttons": ("l1",)}, "Size", True)
    assert after["size"] > before["size"], (before, after)
    s.snap(b, "large")
    s.stroke(b)
    large = s.diff(b, "large")
    assert large["moved"] > small["moved"], (small, large)


@_both
def _the_strength_meter_makes_the_next_stroke_weaker(b, style):
    """Holding L1 and L2 shows the Strength meter and the stick to the left lowers the strength:
    the same stroke then raises the surface less than before."""
    _scene(b, style)
    s.snap(b)
    s.stroke(b)
    strong = s.diff(b)
    s.undo(b, style)
    # A short push: a full push crosses the whole range in a bit over a second, and a strength
    # of nothing would move nothing.
    before, after = _meter(b, style, {"buttons": ("l1",), "l2": 1.0}, "Strength", False, push=0.25)
    assert 0.0 < after["strength"] < before["strength"], (before, after)
    s.snap(b, "weak")
    s.stroke(b)
    weak = s.diff(b, "weak")
    assert 0.0 < weak["max"] < strong["max"], (strong, weak)


@_both
def _the_falloff_meter_changes_the_brushs_edge(b, style):
    """Holding L2 shows the Falloff meter ("how soft the brush edge is"); the stick to the left
    makes the edge harder (the brush's hardness goes up)."""
    _scene(b, style)
    before, after = _meter(b, style, {"l2": 1.0}, "Falloff", False)
    assert after["hardness"] > before["hardness"], (before, after)


# ---------------------------------------------------------------------- the pie is the user's

def _names(b):
    return [n for n, _ in _elements(b)]


def _centre(b):
    """The pie's centre: the palette's name; held, it shows the pie's own menu."""
    return b.find(cls="UIButton", inside=_pie(b))[0]


def _reset_pie(b, where):
    """The pie's own "Reset to Defaults" (the menu on its centre), then the pie closed."""
    if _pie(b) is None:
        _open_by_squeeze(b, where)
    b.held_menu(_centre(b), pick="Reset to Defaults")
    b.wait_until(lambda: len(_names(b)) == 6, what="the pie's own six slots back")
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=PIE)


@_both
def _a_pie_changed_by_the_user_is_still_so_after_a_restart(b, style):
    """The pie is the user's: its centre, held, shows the pie's menu; "5 Slots" there leaves
    five entries around the centre, and a restart of the app does not bring the sixth back (the
    pie is kept in the app's settings). "Reset to Defaults" in the same menu does.

    The menu is UIKit's own (`bench.held_menu`: the Mac shows it outside the app's views, so the
    pick runs the item's action). An entry's own sheet (a long press on an entry: "Remove", "Put
    ... Here") is a system alert the Mac bench cannot reach at all: not tested here."""
    where = _scene(b, style)
    _reset_pie(b, where)
    try:
        _open_by_squeeze(b, where)
        assert len(_names(b)) == 6, _names(b)
        b.held_menu(_centre(b), pick=["Slots", "5 Slots"])
        b.wait_until(lambda: len(_names(b)) == 5, what="five slots in the pie")
        b.pencil_squeeze(where, phases=(0, 2))
        b.wait_gone(cls=PIE)
        b.quit()
        b.launch()
        b.reset(style, pie=False)   # the pie as the user left it: what this test is about
        where = _scene(b, style)
        _open_by_squeeze(b, where)
        names = _names(b)
        assert len(names) == 5 and "Draw" in names, names
    finally:
        # The pie as it comes, for the tests after this one (from a fresh file: the test may
        # have stopped anywhere).
        b.reset(style)
        _reset_pie(b, _scene(b, style))


# ---------------------------------------------------------------------- Edit Mode's pie

SELECT_MODE = "result = list(bpy.context.tool_settings.mesh_select_mode)\n"
VERTS = "result = len(bpy.context.active_object.data.vertices)\n"


def _edit_mode(b, select="VERT"):
    """The cube in Edit Mode, everything selected, in the select mode `select` (set up)."""
    b.py("bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_mode(type=%r)\n"
         "bpy.ops.mesh.select_all(action='SELECT')\n" % select)
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "EDIT_MESH", what="Edit Mode")
    time.sleep(0.4)
    return b.world_point((0.0, 0.0, 0.0))


@_both
def _in_edit_mode_the_pie_opens_on_the_select_modes_palette(b, style):
    """In Edit Mode the squeeze opens the modeling pie on the palette of the select mode: with
    vertices its Vertex entries (Merge at Center among them), with faces its Face entries and no
    vertex ones."""
    where = _edit_mode(b, "VERT")
    _open_by_squeeze(b, where)
    names = _names(b)
    assert "Merge at Center" in names and "Draw" not in names, names
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=PIE)
    b.py("bpy.ops.mesh.select_mode(type='FACE')\n")
    time.sleep(0.4)
    _open_by_squeeze(b, where)
    names = _names(b)
    assert names and "Merge at Center" not in names, names
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=PIE)


@_both
def _a_pick_in_edit_modes_pie_does_it_to_the_mesh(b, style):
    """A pick in the modeling pie runs on the selection: "Merge at Center" with every vertex of
    the cube selected leaves one vertex."""
    where = _edit_mode(b, "VERT")
    b.py("bpy.ops.object.mode_set(mode='OBJECT')\n")
    assert b.py(VERTS) == 8
    _edit_mode(b, "VERT")
    _open_by_squeeze(b, where)
    b.tap(_entry(b, "Merge at Center"))
    b.wait_gone(cls=PIE)
    b.py("bpy.ops.object.mode_set(mode='OBJECT')\n")
    b.wait_until(lambda: b.py(VERTS) == 1, what="the cube's vertices merged into one")


# ---------------------------------------------------------------------- the controller outside the pie

VIEW = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
        "         key=lambda a: a.width * a.height)\n"
        "_v = _a.spaces.active.region_3d\n"
        "result = {'rotation': list(_v.view_rotation), 'distance': _v.view_distance}\n")


def _turned(a, b_):
    """How far two view rotations are apart (0 the same, 1 a half turn)."""
    return 1.0 - abs(sum(x * y for x, y in zip(a["rotation"], b_["rotation"])))


@_both
def _the_controllers_stick_orbits_the_view(b, style):
    """With no pie open the left stick orbits the view (Preferences > Navigation > Gamepad,
    on by default): the view has turned after the stick was held to the right, and stays where
    it is once the stick is let go."""
    _scene(b, style)
    before = b.py(VIEW)
    try:
        b.gamepad()
        b.gamepad(stick=(1.0, 0.0), hold=0.8)
        after = b.py(VIEW)
        assert _turned(before, after) > 0.01, (before, after)
        time.sleep(0.5)
        assert _turned(after, b.py(VIEW)) < 1e-4, "the view goes on turning with the stick let go"
    finally:
        b.gamepad_off()


@_both
def _the_d_pad_holds_the_strokes_modifier_keys(b, style):
    """The D-pad holds the keys a stroke is changed with: with D-pad right (Ctrl, "invert"; 12-07,
    the puck's place for it: right, Alt at the bottom, the Quick Menu left) the
    Draw stroke pushes the surface in instead of out; with D-pad up (Shift, "smooth") the stroke
    over a bump lowers it, the brush still being Draw."""
    _scene(b, style)
    try:
        b.gamepad()
        s.snap(b)
        b.gamepad(buttons=("right",), release=False)
        s.stroke(b)
        b.gamepad()
        pushed = s.diff(b)
        assert pushed["moved"] > 0 and pushed["out"] < 0.0, pushed
        s.undo(b, style)
        s.snap(b)
        s.stroke(b)
        assert s.diff(b)["out"] > 0.0
        s.snap(b, "bump")
        b.gamepad(buttons=("up",), release=False)
        s.stroke(b)
        b.gamepad()
        smoothed = s.diff(b, "bump")
        assert smoothed["moved"] > 0 and smoothed["out"] < 0.0, smoothed
        assert b.py(BRUSH) == "Draw", b.py(BRUSH)
    finally:
        b.gamepad_off()


@_both
def _in_edit_mode_the_shoulder_buttons_pick_the_select_mode(b, style):
    """In Edit Mode L1 is vertex select, L1 with L2 edge, L2 face. (D-pad left left Edit Mode for
    Object Mode until 12-06; it opens the Quick Menu now, `test_puck_joycon_layout.py`.)"""
    _edit_mode(b, "FACE")
    try:
        b.gamepad()
        b.gamepad(buttons=("l1",))
        b.wait_until(lambda: b.py(SELECT_MODE) == [True, False, False], what="vertex select")
        b.gamepad(buttons=("l1",), l2=1.0)
        b.wait_until(lambda: b.py(SELECT_MODE) == [False, True, False], what="edge select")
        b.gamepad(l2=1.0)
        b.wait_until(lambda: b.py(SELECT_MODE) == [False, False, True], what="face select")
    finally:
        b.gamepad_off()


@_both
def _the_controllers_select_button_frames_the_mesh(b, style):
    """The Select (-) button frames what is there: from far away the view comes close to the
    ball."""
    s.ball(b, distance=40.0)
    try:
        b.gamepad()
        b.gamepad(buttons=("select",))
        b.wait_until(lambda: b.py(VIEW)["distance"] < 20.0, what="the view to frame the ball")
    finally:
        b.gamepad_off()


def test_a_strength_above_one_typed_in_touch_survives_the_strength_meter(b):
    """What a brush may hold is Blender's (`Brush.strength`: up to 10, a slider sweeps 0 to 1),
    for Touch's field and the pie system's meter alike: a strength of 2 typed in Touch's
    Strength field is still 2 after the controller's Strength meter was shown and let go
    without a change, and the stroke after it is the stronger one."""
    _scene(b, s.TOUCH)
    s.snap(b)
    s.stroke(b)
    usual = s.diff(b)
    s.undo(b, s.TOUCH)
    b.type_number(b.one(text="Strength", cls="SKNumberField"), "2")
    b.wait_until(lambda: abs(b.py(BRUSH_VALUES)["strength"] - 2.0) < 1e-6,
                 what="the typed strength of 2")
    try:
        b.gamepad()
        b.gamepad(buttons=("l1",), l2=1.0, release=False)
        b.wait_for(text="Strength", cls="UILabel")
        b.gamepad()
        b.wait_gone(text="Strength", cls="UILabel")
    finally:
        b.gamepad_off()
    time.sleep(0.4)
    assert abs(b.py(BRUSH_VALUES)["strength"] - 2.0) < 1e-6, b.py(BRUSH_VALUES)
    s.snap(b, "strong")
    s.stroke(b)
    strong = s.diff(b, "strong")
    assert strong["max"] > usual["max"], (usual, strong)


test_a_strength_above_one_typed_in_touch_survives_the_strength_meter.style = s.TOUCH

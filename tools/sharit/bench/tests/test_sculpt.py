# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Sculpting, judged by what a Pencil stroke does to the mesh, in Touch and in the SHARiT style
(plan decision 33: Touch gets all of the SHARiT style's sculpting; every test here runs in both,
`..._touch` and `..._sharit`).

What each brush should do is taken from Blender's manual,
`sculpt_paint/sculpting/brushes/brushes.rst` ("Mesh Sculpt Brush Assets") and the brush type's own
page beside it; the words quoted at each test are the manual's. Nothing here is from memory.

The scene, the strokes and the reading of the mesh are in `sculpt_steps.py`.
"""

import time

import sculpt_steps as s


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


# ---------------------------------------------------------------------- brushes

# "These brushes generally push vertices outwards and inwards" (Add/Subtract Brushes): Draw
# "pushing vertices inwards and outwards from the surface direction", Draw Sharp "same as Draw",
# Clay Strips "building rough volumes", Layer "draw with a fixed height", Inflate/Deflate
# "inflating or shrinking surfaces", Blob "magnifies the mesh as you draw". Which of the two ways
# a brush goes is its own Direction setting (`sculpt_paint/brush/brush_settings.rst`: "Add raises
# geometry towards the brush, Subtract lowers geometry away from the brush"); Draw Sharp is "on
# Subtract by default to carve in creases" (`draw_sharp.rst`). (Clay is left to the test of every
# brush: its "flattening effect" on a ball pulls in about as much as the brush adds.)
ADD_SUBTRACT = ("Draw", "Draw Sharp", "Clay Strips", "Layer", "Inflate/Deflate", "Blob")
OUTWARDS = {"ADD": 1.0, "INFLATE": 1.0, "SUBTRACT": -1.0, "DEFLATE": -1.0}


@_both
def _each_add_or_subtract_brush_moves_the_surface_its_way(b, style):
    s.ball(b)
    s.sculpt_mode(b)
    wrong = []
    for i, name in enumerate(ADD_SUBTRACT):
        s.brush(b, name)
        way = b.py("result = bpy.context.tool_settings.sculpt.brush.direction")
        assert way in OUTWARDS, "%s has the direction %r" % (name, way)
        s.snap(b)
        # (Each brush on its own row of the ball, so none works on what another left.)
        z = 0.6 - 0.24 * i
        s.stroke(b, (-0.3, z), (0.3, z))
        d = s.diff(b)
        if d["moved"] < 20 or d["out"] * OUTWARDS[way] <= 0.0:
            wrong.append((name, way, d["moved"], round(d["out"], 4)))
    assert not wrong, "brushes that did not move the surface their way (name, direction, moved, " \
        "outwards): %r" % wrong


@_both
def _smooth_evens_the_surface_out(b, style):
    """Smooth: "smooths out irregularities in the surface and shrinks volumes by averaging the
    vertices positions"."""
    s.ball(b, noise=0.02)
    s.sculpt_mode(b)
    s.brush(b, "Smooth")
    s.snap(b)
    for _ in range(2):
        s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    d = s.diff(b)
    assert d["moved"] > 20, d
    assert d["rough_after"] < d["rough_before"] * 0.9, \
        "the stroked surface is as uneven as before: %r" % (d,)


@_both
def _grab_moves_the_surface_with_the_pencil(b, style):
    """Grab: "moves vertices along with the mouse"."""
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Grab")
    s.snap(b)
    s.stroke(b, (0.0, 0.0), (0.4, 0.0), ms=700)       # to the right: +X in this view
    d = s.diff(b)
    assert d["moved"] > 20, d
    mean = d["mean"]
    assert mean[0] > 0.01 and abs(mean[0]) > 3.0 * abs(mean[2]), \
        "the grabbed surface did not follow the Pencil to the right: mean move %r" % (mean,)


@_both
def _mask_paints_a_mask_and_moves_nothing(b, style):
    """Mask: "paints a selection on parts of the mesh to be unaffected by other brushes"
    (brushes.rst; `mask.rst`: "the mask values are shown as a gray-scale overlay"). So the brush
    writes the mask and moves nothing, and a Draw stroke over it moves the masked part less."""
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Mask")
    s.snap(b)
    for _ in range(3):
        s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    d = s.diff(b)
    assert d["masked"] > 20 and d["mask_sum"] > 1.0, "no mask was painted: %r" % (d,)
    assert d["moved"] == 0, "the Mask brush moved %d vertices" % d["moved"]
    # The same Draw stroke over the mask and, as a control, below it.
    s.brush(b, "Draw")
    s.snap(b, "masked")
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    over = s.diff(b, "masked")
    s.snap(b, "free")
    s.stroke(b, (-0.3, -0.5), (0.3, -0.5), pressure=1.0)
    free = s.diff(b, "free")
    assert free["sum"] > 0.0 and over["sum"] < free["sum"] * 0.6, \
        "Draw moved the masked surface as much as the free one: %r against %r" % (
            over["sum"], free["sum"])


# Brushes that need more than the plain closed ball to do anything, in the manual's words.
NEEDS = {
    "Density": "Dyntopo ('specifically for use with Dyntopo')",
    "Erase Multires Displacement": "a Multires modifier ('remove displacement information on a "
                                   "Multiresolution modifier')",
    "Smear Multires Displacement": "a Multires modifier ('smear displacement information on a "
                                   "Multiresolution modifier')",
    "Scene Project": "another mesh ('projects vertices of the active object onto other visible "
                     "meshes in the scene')",
}
# The manual's "Painting Brushes" ("used for painting color attributes within sculpt mode"): they
# move no vertex. (Blender's `sculpt_capabilities.has_color` is false for Blur, Sharpen and Smear,
# so the manual's list is used.)
PAINTING = ("Airbrush", "Blend Hard", "Blend Soft", "Blend Square", "Blur", "Paint Blend",
            "Paint Hard", "Paint Hard Pressure", "Paint Soft", "Paint Soft Pressure",
            "Paint Square", "Sharpen", "Smear")
# Checked for the app staying up only, with the reason: Smooth has nothing to even out on the
# smooth ball (its own test gives it an uneven one); the "Simulation Brushes" (type Cloth) move
# what their cloth simulation finds under the stroke, which on a ball other strokes have worked
# on differed from run to run (11-30: Grab Random Cloth and Expand/Contract Cloth moved nothing
# in some runs, in either style).
NOT_ASKED = ("Smooth",)
NOT_ASKED_TYPES = ("CLOTH",)
# By brush type: Boundary ("transform specifically mesh boundaries": the ball has none) and Draw
# Face Sets ("paint new, smooth or extend existing Face Sets": no vertex moves).
NEEDS_TYPES = ("BOUNDARY", "DRAW_FACE_SETS")


@_both
def _every_brush_takes_a_stroke(b, style):
    """Every essentials sculpt brush, one Pencil stroke each. The app stays up (11-30: the Blur
    brush's stroke ended it in the SHARiT style), and the stroke changes the mesh: its vertices,
    or its mask. Not asked to change vertices: PAINTING, NEEDS, NEEDS_TYPES, NOT_ASKED and
    NOT_ASKED_TYPES above, each with its reason."""
    s.ball(b, level=5)
    s.sculpt_mode(b)
    names = s.brush_names(b)
    assert len(names) > 30, "the essentials library lists only %r" % (names,)
    nothing = []
    opened = []
    for i, name in enumerate(names):
        s.brush(b, name)
        kind = b.py("result = bpy.context.tool_settings.sculpt.brush.sculpt_brush_type\n")
        s.snap(b)
        steps = s.undo_steps(b)
        z = 0.5 - 1.0 * ((i % 6) / 5.0)
        x = -0.5 + 0.25 * ((i // 6) % 4)
        try:
            s.stroke(b, (x, z), (x + 0.3, z + 0.05), ms=450, pressure=1.0, rest=0.4)
            d = s.diff(b)
            # (What the stroke used, for a stroke that changed nothing: the brush and the tool.)
            after = b.py("_s = bpy.context.tool_settings.sculpt\n"
                         "_t = bpy.context.workspace.tools.from_space_view3d_mode('SCULPT', create=False)\n"
                         "result = [_s.brush.name, _t.idname if _t else None]\n")
        except Exception as e:
            raise type(e)("with the brush %r: %s" % (name, e))
        # Each brush on the ball as it was (12-07): the strokes' places repeat every 24 brushes,
        # and what an earlier one left there (Mask's mask, Face Set Paint's face sets) kept later
        # strokes from changing anything. One Undo, as a person's, takes the stroke back (only a
        # stroke that recorded a step: an Undo past it would take the brush before it back too).
        if s.undo_steps(b) != steps:
            b.py("bpy.ops.ed.undo()")
            b.wait_until(lambda: s.undo_steps(b) == steps, timeout=5.0,
                         what="the Undo after %r" % name)
        # A stroke must leave no popup open (the master, 12-07): Erase / Smear Multires
        # Displacement's error ("Only supported in multiresolution mode", Blender's
        # `popup_menu_reports` at the pointer) stayed open in Touch as a native menu popover and
        # took the next strokes. Recorded as a fault, then closed with a tap elsewhere (as a
        # person would) so one fault doesn't spoil the brushes after it.
        popups = [v for v in b.views() if v.cls in b.POPUP_CLASSES]
        if popups:
            opened.append((name, sorted({t.text for v in popups for t in b.find(inside=v) if t.text})[:4]))
            b.tap(b.view3d_point(0.92, 0.9))
            b.wait_until(lambda: not [v for v in b.views() if v.cls in b.POPUP_CLASSES],
                         timeout=5.0, what="the report after %r closing" % name)
        if (name in NEEDS or kind in NEEDS_TYPES or name in PAINTING or name in NOT_ASKED or
                kind in NOT_ASKED_TYPES):
            continue
        if d["moved"] == 0 and d["masked"] == 0:
            nothing.append((name, kind, after))
    assert b.py("result = bpy.context.mode") == "SCULPT"
    assert not opened, "strokes that left a popup open: %r" % (opened,)
    assert not nothing, "strokes that changed nothing: %r" % (nothing,)


# ---------------------------------------------------------------------- undo, symmetry

@_both
def _undo_and_redo_go_one_stroke_at_a_time(b, style):
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    s.snap(b, "start")
    s.stroke(b, (-0.3, 0.3), (0.3, 0.3))
    one = s.diff(b, "start")
    s.snap(b, "one")
    s.stroke(b, (-0.3, -0.3), (0.3, -0.3))
    two = s.diff(b, "start")
    assert one["moved"] > 20 and two["moved"] > one["moved"] + 20, (one["moved"], two["moved"])
    s.undo(b, style)
    b.wait_until(lambda: s.diff(b, "one")["moved"] == 0, what="Undo taking the second stroke back")
    assert s.diff(b, "start")["moved"] == one["moved"]
    s.undo(b, style)
    b.wait_until(lambda: s.diff(b, "start")["moved"] == 0, what="Undo taking the first stroke back")
    s.redo(b, style)
    b.wait_until(lambda: s.diff(b, "one")["moved"] == 0 and s.diff(b, "start")["moved"] == one["moved"],
                 what="Redo bringing the first stroke back, and only it")
    s.redo(b, style)
    b.wait_until(lambda: s.diff(b, "start")["moved"] == two["moved"],
                 what="Redo bringing the second stroke back")


@_both
def _undo_after_a_script_entered_sculpt_mode_takes_the_stroke_back(b, style):
    """A script sets the scene up and enters Sculpt Mode without recording undo steps (as an
    add-on or the iPad round script does: a script's operators push none, and Blender's own "enter
    Sculpt Mode" step is skipped inside the script's call). The person's first stroke and Undo then
    go back past a mode change the history never recorded: the app must not crash (reported 11-30),
    and the stroke must be gone, as in Blender (back to the stroke's start, or to the file's step
    before the script)."""
    s.run(b, "_o = _ob()\n_m = _o.modifiers.new('s', 'SUBSURF')\n_m.levels = 6\n"
             "bpy.ops.object.modifier_apply(modifier=_m.name)\n" + s.FRONT_VIEW % 7.0)
    b.py("bpy.ops.object.mode_set(mode='SCULPT')")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    time.sleep(0.4)
    s.brush(b, "Draw")
    steps_before = s.undo_steps(b)
    s.snap(b, "start")
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0))
    one = s.diff(b, "start")
    assert one["moved"] > 20, one
    s.undo(b, style)
    time.sleep(1.0)
    after = b.py("_o = bpy.context.view_layer.objects.active\n"
                 "result = [bpy.context.mode, len(_o.data.vertices) if _o else None]")
    if after[1] == 6 * 4 ** 6 + 2:
        assert s.diff(b, "start")["moved"] == 0, "Undo left the stroke (history %r)" % steps_before
    else:
        assert after[1] == 8, "Undo went somewhere else: %r (history %r)" % (after, steps_before)


@_both
def _undo_past_dynamic_topology_a_script_turned_on(b, style):
    """As above, with dynamic topology turned on by the script after entering Sculpt Mode (it
    records its own step): the person's stroke, then Undo twice, back past dynamic topology and the
    unrecorded mode change to the file's step. The app must not crash, and the cube must come back
    as the file has it (or the ball, as the script left it, without the stroke)."""
    s.run(b, "_o = _ob()\n_m = _o.modifiers.new('s', 'SUBSURF')\n_m.levels = 4\n"
             "bpy.ops.object.modifier_apply(modifier=_m.name)\n" + s.FRONT_VIEW % 7.0)
    b.py("bpy.ops.object.mode_set(mode='SCULPT')")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    b.py("bpy.ops.sculpt.dynamic_topology_toggle()")
    b.wait_until(lambda: b.py("result = bool(bpy.context.object.use_dynamic_topology_sculpting)"),
                 what="dynamic topology on")
    time.sleep(0.4)
    s.brush(b, "Draw")
    steps_before = s.undo_steps(b)
    s.snap(b, "start")
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0))
    # (With dynamic topology the stroke is in the BMesh, not the mesh, until it is written back:
    # the stroke shows as its step.)
    steps = s.undo_steps(b)
    assert len(steps) == len(steps_before) + 1, (steps_before, steps)
    s.undo(b, style)
    time.sleep(1.0)
    s.undo(b, style)
    time.sleep(1.0)
    after = b.py("_o = bpy.context.view_layer.objects.active\n"
                 "result = [bpy.context.mode, len(_o.data.vertices) if _o else None]")
    if after[1] == 6 * 4 ** 4 + 2:
        assert s.diff(b, "start")["moved"] == 0, "Undo left the stroke (history %r)" % steps_before
    else:
        assert after[1] == 8, "Undo went somewhere else: %r (history %r)" % (after, steps_before)


# ---------------------------------------------------------------------- radius and strength

def _set_brush(b, style, key, value):
    """The brush's radius ("size") or strength set as the interface sets it: Touch's Radius and
    Strength fields by touch (the number pad); the SHARiT style's meters through the route its
    native controls use (`sculpt_steps.native_command`: its meters open on a Pencil squeeze, which
    the bench has not)."""
    if style == s.TOUCH:
        field = b.one(text={"size": "Radius", "strength": "Strength"}[key], cls="SKNumberField")
        b.type_number(field, str(value))
    else:
        s.native_command(b, {"cmd": "slider", "key": key, "value": value})


@_both
def _the_radius_sets_how_wide_a_dab_is(b, style):
    """The radius the interface sets is the one the stroke uses: a dab at three times the radius
    reaches about three times as far over the surface."""
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    reach = []
    for i, size in enumerate((30, 90)):
        _set_brush(b, style, "size", size)
        s.snap(b)
        s.dab(b, (-0.45 + 0.9 * i, 0.0), pressure=1.0)
        d = s.diff(b)
        assert d["moved"] > 3, "a dab at radius %d moved nothing: %r" % (size, d)
        reach.append(d["radius"])
    assert 2.0 < reach[1] / reach[0] < 4.5, \
        "radius 30 reached %.3f and radius 90 reached %.3f over the surface" % tuple(reach)


def test_a_drag_on_the_radius_field_after_strokes_sets_the_next_strokes_size_touch(b):
    """Touch, as the user's hand test of 12-01 went: on a Multires cube at level 5, several
    strokes first, then a drag along the Radius field: the field shows a larger radius and the
    next dab reaches further over the surface."""
    s.multires_ball(b, levels=5)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    for y in (0.45, 0.3, -0.45):
        s.stroke(b, (-0.3, y), (0.3, y))
    s.snap(b)
    s.dab(b, (-0.5, 0.0), pressure=1.0)
    small = s.diff(b)
    assert small["moved"] > 3, "the dab before the drag moved nothing: %r" % (small,)
    field = b.one(text="Radius", cls="SKNumberField")
    shown = field.get("v")
    x, y, w, h = field.frame
    b.drag((x + w * 0.3, y + h / 2.0), (x + w * 0.3 + 160, y + h / 2.0), ms=700, end_hold_ms=200)
    assert not b.find(cls="SKNumberPad"), "a drag must not open the number pad"
    b.wait_until(lambda: b.one(text="Radius", cls="SKNumberField").get("v") != shown,
                 what="the Radius field showing another radius than %r" % shown)
    now = b.one(text="Radius", cls="SKNumberField").get("v")
    s.snap(b)
    s.dab(b, (0.5, 0.0), pressure=1.0)
    large = s.diff(b)
    assert large["moved"] > 3, "the dab after the drag moved nothing: %r" % (large,)
    assert large["radius"] > 1.3 * small["radius"], \
        "the field went from %r to %r, the dab reached %.3f before and %.3f after" % (
            shown, now, small["radius"], large["radius"])


test_a_drag_on_the_radius_field_after_strokes_sets_the_next_strokes_size_touch.style = s.TOUCH


@_both
def _the_strength_sets_how_deep_a_stroke_goes(b, style):
    """The strength the interface sets is the one the stroke uses: the same stroke at a fifth of
    the strength moves the surface far less."""
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    depth = []
    for i, strength in enumerate((1.0, 0.2)):
        _set_brush(b, style, "strength", strength)
        s.snap(b)
        z = 0.35 - 0.7 * i
        s.stroke(b, (-0.3, z), (0.3, z), pressure=1.0)
        d = s.diff(b)
        assert d["moved"] > 20, "a stroke at strength %s moved nothing: %r" % (strength, d)
        depth.append(d["max"])
    assert depth[0] > depth[1] * 2.5, \
        "strength 1 went %.4f deep and strength 0.2 went %.4f" % tuple(depth)


@_both
def _a_stroke_without_symmetry_stays_on_its_side(b, style):
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    s.run(b, "_ob().data.use_mirror_x = False\n")
    s.snap(b)
    s.stroke(b, (0.35, -0.2), (0.6, 0.2))
    d = s.diff(b)
    assert d["x_pos"] > 20 and d["x_neg"] == 0, (d["x_pos"], d["x_neg"])


# ---------------------------------------------------------------------- multires

@_both
def _a_multires_object_is_sculpted_at_its_level(b, style):
    """A Pencil stroke on a Multires object moves the surface of the level it is on (Blender's
    statistics show that level's faces, 6 * 4^level for the cube), outwards with Draw."""
    s.multires_ball(b, levels=5)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    assert s.levels(b) == [5, 5, 5]
    assert s.sculpted_faces(b) == 6 * 4 ** 5
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0))
    d = s.diff(b)
    assert d["verts"] == 6 * 4 ** 5 + 2, d
    assert d["moved"] > 20 and d["out"] > 0.0, "the stroke did not raise the surface: %r" % (d,)
    assert b.py("result = bpy.context.mode") == "SCULPT"


# ---------------------------------------------------------------------- which path draws

@_both
def _sculpt_mode_is_drawn_by_the_sculpt_renderer(b, style):
    """Sculpt Mode's frames are drawn by SHARiT's matcap renderer, not Workbench (the frame hook's
    `engine_frames`)."""
    s.ball(b)
    s.sculpt_mode(b)
    f = s.frame(b)
    assert f["engine_frames"] >= 1, "Workbench drew Sculpt Mode's frame: %r" % (f,)


SHADING = ("_v = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0].spaces.active\n"
           "result = [_v.shading.type, _v.shading.light, _v.shading.studio_light]\n")


def _mode(b, name):
    """The mode picked in Touch's Mode list."""
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(b.wait_for(text=name, cls="SKOverlayRowCell"))
    want = {"Sculpt Mode": "SCULPT", "Object Mode": "OBJECT", "Edit Mode": "EDIT_MESH"}[name]
    b.wait_until(lambda: b.py("result = bpy.context.mode") == want, what=name)
    time.sleep(0.4)


def test_touch_sculpt_mode_takes_the_matcap_and_gives_the_lighting_back(b):
    """Touch: picking Sculpt Mode in the Mode list turns the Solid view's lighting to the sculpting
    matcap and SHARiT's renderer draws the view; picking Object Mode brings back the lighting the
    view had, and Workbench draws again (decision 33, the master's choice of 11-30)."""
    s.ball(b)
    before = b.py(SHADING)
    assert before[:2] == ["SOLID", "STUDIO"], before
    assert s.frame(b)["engine_frames"] == 0
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING) == ["SOLID", "MATCAP", "clay_studio.exr"], b.py(SHADING)
    f = s.frame(b)
    assert f["engine_frames"] >= 1, "Workbench drew Sculpt Mode's frame: %r" % (f,)
    _mode(b, "Object Mode")
    assert b.py(SHADING) == before, "the lighting did not come back: %r, it was %r" % (
        b.py(SHADING), before)
    assert s.frame(b)["engine_frames"] == 0


def test_touch_sculpt_mode_keeps_a_lighting_chosen_while_sculpting(b):
    """Touch: Studio lighting chosen while in Sculpt Mode stays (Workbench then draws the view),
    also after the mode is left; the next time Sculpt Mode is entered the matcap is back."""
    s.ball(b)
    _mode(b, "Sculpt Mode")
    # (Set up, not under test: the lighting is chosen with Blender's own property.)
    b.py("_v = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0].spaces.active\n"
         "_v.shading.light = 'STUDIO'\n")
    chosen = b.py(SHADING)
    assert chosen[1] == "STUDIO"
    assert s.frame(b)["engine_frames"] == 0
    _mode(b, "Object Mode")
    assert b.py(SHADING) == chosen, b.py(SHADING)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    assert s.frame(b)["engine_frames"] >= 1


def test_touch_sculpt_mode_keeps_the_users_own_matcap(b):
    """Touch: a view that already shows a matcap keeps that matcap in Sculpt Mode and after it."""
    s.ball(b)
    b.py("_v = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0].spaces.active\n"
         "_v.shading.light = 'MATCAP'\n"
         "_v.shading.studio_light = 'ceramic_dark.exr'\n")
    own = b.py(SHADING)
    assert own == ["SOLID", "MATCAP", "ceramic_dark.exr"], own
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING) == own, b.py(SHADING)
    assert s.frame(b)["engine_frames"] >= 1
    _mode(b, "Object Mode")
    assert b.py(SHADING) == own, b.py(SHADING)


def _undo_until(b, mode, most=8):
    for _ in range(most):
        if b.py("result = bpy.context.mode") == mode:
            return
        s.undo(b, s.TOUCH)
    assert b.py("result = bpy.context.mode") == mode, "undo did not reach %s" % mode


def test_touch_undo_out_of_sculpt_mode_gives_the_lighting_back(b):
    """Touch: Sculpt Mode entered from the Mode list, two strokes, then Undo until the mode
    change itself is undone: the view has the lighting it had before. Redo back into Sculpt Mode:
    the sculpting matcap again, and the sculpt renderer draws (the master, 12-01)."""
    s.ball(b)
    before = b.py(SHADING)
    assert before[:2] == ["SOLID", "STUDIO"], before
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    s.brush(b, "Draw")
    s.stroke(b, (-0.3, 0.2), (0.3, 0.2))
    s.stroke(b, (-0.3, -0.2), (0.3, -0.2))
    _undo_until(b, "OBJECT")
    assert b.py(SHADING) == before, "after undo out of Sculpt Mode the lighting is %r, it was %r" % (
        b.py(SHADING), before)
    assert s.frame(b)["engine_frames"] == 0
    for _ in range(8):
        if b.py("result = bpy.context.mode") == "SCULPT":
            break
        s.redo(b, s.TOUCH)
    assert b.py("result = bpy.context.mode") == "SCULPT", "redo did not reach Sculpt Mode"
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], (
        "after redo into Sculpt Mode the lighting is %r" % (b.py(SHADING),))
    assert s.frame(b)["engine_frames"] >= 1
    _mode(b, "Object Mode")
    assert b.py(SHADING) == before, b.py(SHADING)


def test_touch_sculpt_mode_left_for_edit_mode_gives_the_lighting_back(b):
    """Touch: from Sculpt Mode straight to Edit Mode in the Mode list: the lighting is back."""
    s.ball(b)
    before = b.py(SHADING)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    _mode(b, "Edit Mode")
    assert b.py(SHADING) == before, "in Edit Mode the lighting is %r, it was %r" % (
        b.py(SHADING), before)
    _mode(b, "Object Mode")
    assert b.py(SHADING) == before, b.py(SHADING)


def test_touch_sculpt_mode_set_by_a_script_takes_and_gives_back_too(b):
    """Touch: the mode changed by Blender's operator from Python (an add-on's way), not by the
    Mode list: the same matcap on entering, the same lighting back on leaving."""
    s.ball(b)
    before = b.py(SHADING)
    b.py("bpy.ops.object.mode_set(mode='SCULPT')")
    time.sleep(0.5)
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    b.py("bpy.ops.object.mode_set(mode='OBJECT')")
    time.sleep(0.5)
    assert b.py(SHADING) == before, b.py(SHADING)


def test_touch_a_file_loaded_in_sculpt_mode_starts_clean(b):
    """Touch: a new file loaded while Sculpt Mode shows the matcap: the new file has its own
    lighting, and Sculpt Mode in it takes the matcap and gives that lighting back as ever."""
    s.ball(b)
    factory = b.py(SHADING)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    b.reset(s.TOUCH)
    assert b.py("result = bpy.context.mode") == "OBJECT"
    assert b.py(SHADING) == factory, "the new file's lighting: %r" % (b.py(SHADING),)
    s.ball(b)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == ["MATCAP", "clay_studio.exr"], b.py(SHADING)
    _mode(b, "Object Mode")
    assert b.py(SHADING) == factory, b.py(SHADING)


CLAY = ["MATCAP", "clay_studio.exr"]


def _blend(b, name):
    """A path for a file of the test, in Blender's own temporary folder."""
    return b.py("import os\nresult = os.path.join(bpy.app.tempdir, %r)" % name)


def test_touch_a_file_saved_in_sculpt_mode_is_written_with_the_users_lighting(b):
    """Touch: the matcap is Touch's presentation, not the file's data. A file saved in Sculpt
    Mode (Blender's save operator: the iPad's save sheet is the system's) is written with the
    lighting from before sculpting, read here by opening it in the Desktop style, where nothing
    sets a matcap; the running app goes on showing the matcap after the save and gives the
    lighting back on leaving."""
    s.ball(b)
    before = b.py(SHADING)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == CLAY, b.py(SHADING)
    path = _blend(b, "sculpt_saved_in_sculpt_mode.blend")
    b.py("bpy.ops.wm.save_as_mainfile(filepath=%r)" % path, timeout=60.0)
    time.sleep(0.5)
    assert b.py(SHADING)[1:] == CLAY, "after the save the app shows %r" % (b.py(SHADING),)
    _mode(b, "Object Mode")
    assert b.py(SHADING) == before, b.py(SHADING)
    b.py("bpy.context.preferences.view.interface_style = 'CLASSIC'\n"
         "bpy.ops.wm.open_mainfile(filepath=%r)\n" % path, timeout=60.0, window=False)
    time.sleep(1.0)
    assert b.py("result = bpy.context.mode") == "SCULPT"
    assert b.py(SHADING) == before, "the file was written with %r" % (b.py(SHADING),)


def test_touch_a_file_loaded_without_its_interface_from_sculpt_mode_gets_the_lighting_back(b):
    """Touch: a file opened with Load UI off while Sculpt Mode shows the matcap: the views stay
    (they are the interface, which is kept) and show the lighting from before sculpting; Sculpt
    Mode after it takes the matcap and gives the lighting back as ever."""
    s.ball(b)
    before = b.py(SHADING)
    path = _blend(b, "sculpt_saved_in_object_mode.blend")
    b.py("bpy.ops.wm.save_as_mainfile(filepath=%r)" % path, timeout=60.0)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == CLAY, b.py(SHADING)
    b.py("bpy.ops.wm.open_mainfile(filepath=%r, load_ui=False)\n" % path, timeout=60.0,
         window=False)
    time.sleep(1.0)
    assert b.py("result = bpy.context.mode") == "OBJECT"
    assert b.py(SHADING) == before, "the kept views show %r" % (b.py(SHADING),)
    _mode(b, "Sculpt Mode")
    assert b.py(SHADING)[1:] == CLAY, b.py(SHADING)
    _mode(b, "Object Mode")
    assert b.py(SHADING) == before, b.py(SHADING)


for _fn in (test_touch_sculpt_mode_takes_the_matcap_and_gives_the_lighting_back,
            test_touch_sculpt_mode_keeps_a_lighting_chosen_while_sculpting,
            test_touch_sculpt_mode_keeps_the_users_own_matcap,
            test_touch_undo_out_of_sculpt_mode_gives_the_lighting_back,
            test_touch_sculpt_mode_left_for_edit_mode_gives_the_lighting_back,
            test_touch_sculpt_mode_set_by_a_script_takes_and_gives_back_too,
            test_touch_a_file_loaded_in_sculpt_mode_starts_clean,
            test_touch_a_file_saved_in_sculpt_mode_is_written_with_the_users_lighting,
            test_touch_a_file_loaded_without_its_interface_from_sculpt_mode_gets_the_lighting_back):
    _fn.style = s.TOUCH


@_both
def _sculpt_mode_is_drawn_by_sharits_own_frame(b, style):
    """Sculpt Mode's window is drawn by SHARiT's own frame, one pass into the drawable, not by
    Blender's frame path (the frame hook's `path`)."""
    s.ball(b)
    s.sculpt_mode(b)
    f = s.frame(b)
    assert f["path"] == "sharit", "Blender's frame path drew it (%s)" % f["fallback"]


# ---------------------------------------------------------------------- timing (recorded)

@_both
def _timing_on_a_dense_mesh_is_recorded(b, style):
    """Not a gate yet: on the ball at 1,572,864 faces, the frame times still and orbiting and one
    Pencil stroke under the stage timer, written to
    `~/Developer/sharit_bench/results/sculpt_timing/`. Mac against Mac only. It fails only when
    a stroke on the dense mesh does nothing or no number comes."""
    import json
    import os
    import bench
    s.run(b, "_o = _ob()\n_m = _o.modifiers.new('s', 'SUBSURF')\n_m.levels = 9\n"
             "bpy.ops.object.modifier_apply(modifier=_m.name)\n" + s.FRONT_VIEW % 7.0 +
             s.UNDO_STEP % "the dense ball", timeout=180.0)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    faces = s.sculpted_faces(b)
    assert faces == 6 * 4 ** 9, faces
    record = {"style": style, "faces": faces, "when": time.strftime("%Y-%m-%d %H:%M:%S")}
    record["frames_before_stroke"] = s.frame_times(b)
    s.snap(b)
    record["stroke_timing_log"] = s.stroke_times(b)
    d = s.diff(b)
    record["stroke"] = {k: d[k] for k in ("moved", "max", "out")}
    record["frames_after_stroke"] = s.frame_times(b)
    out = os.path.join(bench.BENCH_DIR, "results", "sculpt_timing")
    os.makedirs(out, exist_ok=True)
    name = "%s_%s.json" % (style.lower(), time.strftime("%m%d_%H%M%S"))
    with open(os.path.join(out, name), "w") as f:
        json.dump(record, f, indent=1)
    fr = record["frames_after_stroke"]
    print("       timing %-10s still %.2f ms (GPU %.2f)  orbit %.2f ms (GPU %.2f)  %s" % (
        style, fr["still"]["ms"], fr["still"]["gpu_ms"], fr["orbit"]["ms"], fr["orbit"]["gpu_ms"],
        fr["orbit"]["paths"]), flush=True)
    assert d["moved"] > 100 and d["out"] > 0.0, "the stroke on the dense mesh: %r" % (d,)
    assert fr["orbit"]["ms"] > 0.0 and record["stroke_timing_log"]


# ---------------------------------------------------------------------- a moved view

DENSE = ("_o = _ob()\n_m = _o.modifiers.new('s', 'SUBSURF')\n_m.levels = 9\n"
         "bpy.ops.object.modifier_apply(modifier=_m.name)\n")


@_both
def _a_view_moved_by_a_script_draws_the_dense_mesh_coarser(b, style):
    """Sculpt Mode, the ball at 1,572,864 faces seen from far: a view turned by a script (the
    Sculpt Bench's orbit, a view animation: nothing sets Blender's navigating flag) is drawn as
    moving, the mesh at coarser levels of detail with far fewer triangles; the frames after the
    view stopped are not counted as moved."""
    s.run(b, DENSE + s.FRONT_VIEW % 40.0 + s.UNDO_STEP % "the dense ball", timeout=180.0)
    s.sculpt_mode(b)
    faces = s.sculpted_faces(b)
    assert faces == 6 * 4 ** 9, faces
    r = s.moved_view(b, turns=6)
    # Six turns and the turn back; the three still frames after are not moved frames.
    assert r["moved"] == 7, "frames drawn as moved: %r" % (r,)
    d = r["drawn"]
    assert d is not None, "no frame was drawn with the levels of detail: %r" % (r,)
    coarse_nodes = d["L1"][0] + d["L2"][0] + d["L3"][0]
    tris = d["full"][1] + d["L1"][1] + d["L2"][1] + d["L3"][1]
    assert coarse_nodes > 0 and tris < faces, "the moved frame drew %r of %d faces" % (d, faces)


def test_a_view_moved_by_a_script_in_object_mode_is_blenders_touch(b):
    """Touch outside Sculpt Mode keeps Blender's behavior: the same dense ball in Object Mode,
    the same turned view: no frame is drawn as moved."""
    s.run(b, DENSE + s.FRONT_VIEW % 40.0 + s.UNDO_STEP % "the dense ball", timeout=180.0)
    r = s.moved_view(b, turns=6)
    assert r["moved"] == 0 and r["drawn"] is None, r


test_a_view_moved_by_a_script_in_object_mode_is_blenders_touch.style = s.TOUCH


# ---------------------------------------------------------------------- symmetry, switched on

def _mirror_x_on(b, style):
    """Symmetry in X switched on as the interface does it: in Touch, the Symmetry button (12-06:
    the row's X / Y / Z toggles are gone, and the button stands at the top of the right column)
    and its popover's Mirror X (Blender's `VIEW3D_PT_sculpt_symmetry_for_topbar`); the SHARiT
    style's Symmetry menu, its X."""
    if style == s.TOUCH:
        pop = "VIEW3D_PT_sculpt_symmetry_for_topbar"
        row = b.find(text="Symmetry", cls="SHSymmetryButton")
        assert len(row) == 1, "%d Symmetry buttons" % len(row)
        b.tap(row[0])
        b.wait_for(ident=pop, cls="SKSection", timeout=5.0)
        time.sleep(0.5)
        xs = sorted((v for v in b.find(text="X", inside=b.one(ident=pop, cls="SKSection"))
                     if v.cls.endswith("Button")), key=lambda v: v.frame[1])
        b.tap(xs[0])
        b.wait_until(lambda: b.py("result = bpy.context.object.data.use_mirror_x"),
                     what="Mirror X on")
        b.tap(b.view3d_point(0.3, 0.85))
        b.wait_gone(ident=pop, cls="SKSection")
    else:
        b.system_menu(b.one(text="Symmetry", cls="UIButton"), pick="X")
    time.sleep(0.4)


@_both
def _a_stroke_with_symmetry_is_mirrored(b, style):
    """`tool_settings/symmetry.rst`, Mirror: "mirror the brush strokes across the selected local
    axes". With X on, a stroke on the right half moves the left half as much."""
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    _mirror_x_on(b, style)
    s.snap(b)
    s.stroke(b, (0.35, -0.2), (0.6, 0.2))
    d = s.diff(b)
    assert d["x_pos"] > 20, d
    assert abs(d["x_neg"] - d["x_pos"]) <= max(4, d["x_pos"] // 10), \
        "the stroke moved %d vertices on its side and %d on the other" % (d["x_pos"], d["x_neg"])


# ---------------------------------------------------------------------- multires, its controls

def _open_multires_card(b):
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Modifiers", cls="SKTabButton"))
    return b.wait_for(ident="SHARIT_PT_modifier@Multires", cls="SKSection")


def _divide_row(b, name):
    """A row of the SHARiT style's Divide panel ("divide", "level", "reconstruct",
    "delete_higher", "delete_lower"), the panel opened by the rail's Divide button first."""
    if not b.find(ident="sculpt.rail.panel.divide"):
        b.tap(b.wait_for(ident="sculpt.rail.divide"))
        b.wait_for(ident="sculpt.rail.panel.divide")
    return b.wait_for(ident="sculpt.divide." + name)


def _level_shown(b):
    """The Divide panel's level as it shows ("n / total"; VoiceOver reads it "n of total", and
    that is what the field says of itself)."""
    v = _divide_row(b, "level")
    return (v.get("v") or v.text or "").replace(" of ", " / ")


def _set_level(b, style, level):
    """The level to sculpt on, set as the interface sets it: the Multires card's Sculpt field in
    Touch (number pad); the Level field of the SHARiT style's Divide panel (number pad)."""
    if style == s.TOUCH:
        card = _open_multires_card(b)
        b.type_number(b.one(text="Sculpt", cls="SKNumberField", inside=card), str(level))
    else:
        b.type_number(_divide_row(b, "level"), str(level))
    time.sleep(0.5)


@_both
def _the_sculpt_level_is_switched_and_sculpted(b, style):
    """A lower level chosen in the interface is the level a stroke then works on: Blender's
    statistics show that level's faces (6 * 4^level for the cube), and the stroke moves the
    surface."""
    s.multires_ball(b, levels=5)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    assert s.sculpted_faces(b) == 6 * 4 ** 5
    _set_level(b, style, 3)
    b.wait_until(lambda: s.sculpted_faces(b) == 6 * 4 ** 3,
                 what="Sculpt Mode on level 3 (it shows %d faces, levels %r)" % (
                     s.sculpted_faces(b), s.levels(b)))
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    d = s.diff(b)
    assert d["moved"] > 5 and d["out"] > 0.0, "the stroke on level 3 did not raise the surface: %r" % (d,)
    assert s.levels(b)[0] == 5, "the top level is gone: %r" % (s.levels(b),)


@_both
def _subdivide_adds_one_level_and_it_is_sculpted(b, style):
    """Subdivide (the Multires card's button in Touch, Divide in the SHARiT style) adds one level,
    Sculpt Mode moves up to it (four times the faces), and a stroke works on the new level."""
    s.multires_ball(b, levels=3)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    assert s.sculpted_faces(b) == 6 * 4 ** 3
    if style == s.TOUCH:
        card = _open_multires_card(b)
        b.tap(b.one(text="Subdivide", cls="SKButton", inside=card))
    else:
        b.tap(_divide_row(b, "divide"))
    b.wait_until(lambda: s.levels(b)[0] == 4, what="a fourth level")
    b.wait_until(lambda: s.sculpted_faces(b) == 6 * 4 ** 4,
                 what="Sculpt Mode on the new level (it shows %d faces, levels %r)" % (
                     s.sculpted_faces(b), s.levels(b)))
    # What the SHARiT style shows is what Blender holds (Touch's card: the test below).
    if style == s.SHARIT:
        total, viewport, sculpt = s.levels(b)
        b.wait_until(lambda: "%d / %d" % (sculpt, total) in _level_shown(b),
                     what="the Divide panel showing %d / %d" % (sculpt, total))
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    d = s.diff(b)
    assert d["moved"] > 5 and d["out"] > 0.0, "the stroke on the new level: %r" % (d,)


def test_the_divide_panel_shows_blenders_level_after_several_divides_sharit(b):
    """Divide pressed three times on a plain mesh: the panel's level is the level Blender holds
    each time, "1 / 1", "2 / 2", "3 / 3" (the user, 11-30: "even with multiple subdivides it only
    says 1"), and Sculpt Mode is on that level."""
    s.ball(b, level=3)
    s.sculpt_mode(b)
    for n in (1, 2, 3):
        b.tap(_divide_row(b, "divide"))
        b.wait_until(lambda: (s.levels(b) or [0])[0] == n, what="level %d" % n)
        b.wait_until(lambda: "%d / %d" % (n, n) in _level_shown(b),
                     what="the panel showing %d / %d (%r)" % (n, n, _level_shown(b)))
        # (The viewport's level is not looked at: Blender's Subdivide in Sculpt Mode leaves it.)
        total, _viewport, sculpt = s.levels(b)
        assert (total, sculpt) == (n, n), s.levels(b)
        assert s.sculpted_faces(b) == 6 * 4 ** (3 + n), s.sculpted_faces(b)


KEYBOARD_LEVEL = "bpy.ops.object.subdivision_set(level=%d, relative=False)\n"


def test_the_divide_panels_level_set_again_after_another_way_sharit(b):
    """Level 4 is set in the panel; the level then goes back to 5 another way (Blender's own
    Ctrl+5 of a hardware keyboard, `object.subdivision_set`: the operator is run, the bench has
    no keyboard); the panel shows 5 again, and level 4 set again is level 4, in Blender and under
    the brush. (The panel reads the level each time; it keeps none of its own.)"""
    s.multires_ball(b, levels=5)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    b.type_number(_divide_row(b, "level"), "4")
    b.wait_until(lambda: s.levels(b)[2] == 4, what="level 4 set in the panel")
    s.run(b, KEYBOARD_LEVEL % 5)
    b.wait_until(lambda: "5 / 5" in _level_shown(b), what="the panel showing 5 / 5")
    assert s.sculpted_faces(b) == 6 * 4 ** 5
    b.type_number(_divide_row(b, "level"), "4")
    b.wait_until(lambda: s.levels(b)[2] == 4,
                 what="level 4 set again (levels %r)" % (s.levels(b),))
    assert s.sculpted_faces(b) == 6 * 4 ** 4, s.sculpted_faces(b)
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    d = s.diff(b)
    assert d["moved"] > 5 and d["out"] > 0.0, "the stroke on level 4: %r" % (d,)


test_the_divide_panel_shows_blenders_level_after_several_divides_sharit.style = s.SHARIT
test_the_divide_panels_level_set_again_after_another_way_sharit.style = s.SHARIT


HAS_MULTIRES = "result = _multires(_ob()) is not None\n"
SCULPT_LEVEL = ("_m = _multires(_ob())\n_m.sculpt_levels = %d\n_m.levels = %d\n" +
                s.UNDO_STEP % "the level")


def _shared_action(b, style, command):
    """One of SHARiT's shared multires actions (`ED_sharit_sculpt.hh`), run as the SHARiT style's
    own controls send it (`sculpt_steps.native_command`: the development route into the controls'
    handler, NOT A TOUCH). Touch's controls for these are the Subdivision popover, which the
    interface worker builds on the same functions; its tests press its buttons."""
    s.native_command(b, {"cmd": command})


def _one_step(b, before, name):
    steps = s.undo_steps(b)
    assert steps == before + [name], \
        "expected one undo step %r after %r, got %r" % (name, before[-2:], steps[len(before) - 2:])


@_both
def _divide_on_a_plain_mesh_is_one_undo_step_and_undo_takes_the_modifier_off(b, style):
    """Divide on a mesh without a Multires modifier adds the modifier and one level as ONE undo
    step, named as Blender names its operator ("Multires Subdivide"); one Undo leaves the mesh
    without the modifier again. In the SHARiT style the Divide button is pressed."""
    s.ball(b, level=3)
    s.sculpt_mode(b)
    assert not s.run(b, HAS_MULTIRES)
    before = s.undo_steps(b)
    if style == s.SHARIT:
        b.tap(_divide_row(b, "divide"))
    else:
        _shared_action(b, style, "multires_divide")
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] == 1, what="one Multires level")
    assert s.sculpted_faces(b) == 6 * 4 ** 4, s.sculpted_faces(b)
    _one_step(b, before, "Multires Subdivide")
    s.undo(b, style)
    b.wait_until(lambda: not s.run(b, HAS_MULTIRES), what="Undo to take the Multires modifier off")
    assert s.undo_steps(b) == before, (before[-2:], s.undo_steps(b)[-3:])


@_both
def _delete_higher_is_one_undo_step(b, style):
    """Delete Higher on level 1 of 3 leaves one level, as one undo step named as Blender names
    its operator ("Delete Higher Levels"); one Undo brings the three levels back."""
    s.multires_ball(b, levels=3)
    s.sculpt_mode(b)
    s.run(b, SCULPT_LEVEL % (1, 1))
    before = s.undo_steps(b)
    _shared_action(b, style, "multires_delete_higher")
    b.wait_until(lambda: s.levels(b)[0] == 1, what="the levels above 1 deleted")
    _one_step(b, before, "Delete Higher Levels")
    s.undo(b, style)
    b.wait_until(lambda: s.levels(b)[0] == 3, what="Undo to bring the three levels back")


@_both
def _delete_lower_is_one_undo_step(b, style):
    """Delete Lower on level 2 of 3 makes level 2 the base (one level is left above it) and
    Sculpt Mode stays, as ONE undo step ("Delete Lower Levels", SHARiT's own action); one Undo
    brings the three levels back."""
    s.multires_ball(b, levels=3)
    s.sculpt_mode(b)
    s.run(b, SCULPT_LEVEL % (2, 2))
    before = s.undo_steps(b)
    _shared_action(b, style, "multires_delete_lower")
    b.wait_until(lambda: s.levels(b)[0] == 1, what="level 2 as the base, one level above it")
    assert b.py("result = bpy.context.mode") == "SCULPT"
    _one_step(b, before, "Delete Lower Levels")
    s.undo(b, style)
    b.wait_until(lambda: s.levels(b)[0] == 3, what="Undo to bring the three levels back")
    assert b.py("result = bpy.context.mode") == "SCULPT"


@_both
def _reconstruct_on_a_dense_mesh_is_one_undo_step(b, style):
    """Reconstruct on a dense mesh without a Multires modifier adds the modifier and rebuilds the
    levels under the mesh as ONE undo step, named as Blender names its operator ("Rebuild Lower
    Subdivisions"); the faces sculpted stay the same; one Undo leaves the plain mesh."""
    s.ball(b, level=3)
    s.sculpt_mode(b)
    faces = s.sculpted_faces(b)
    before = s.undo_steps(b)
    _shared_action(b, style, "multires_reconstruct")
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] >= 1, timeout=20.0,
                 what="levels rebuilt under the mesh")
    assert s.sculpted_faces(b) == faces, (faces, s.sculpted_faces(b))
    _one_step(b, before, "Rebuild Lower Subdivisions")
    s.undo(b, style)
    b.wait_until(lambda: not s.run(b, HAS_MULTIRES), what="Undo to leave the plain mesh")


def _sculpt_mode_by_the_interface(b, style):
    """Sculpt Mode entered as a person enters it: Touch's Mode list. The -=S=- style has only the
    Sculpting workspace (the user, 12-06): every file opens in it and its Sculpt Mode, with nothing
    to pick (`test_sharit_workspace_only.py`), so after a set-up that left it (`s.object_start`)
    Sculpt Mode comes back as a set-up step."""
    if style == s.TOUCH:
        _mode(b, "Sculpt Mode")
    else:
        s.sculpt_mode(b)


MODE = "result = bpy.context.mode\n"


def _first_multires_action_by_the_persons_route(b, style, command, button, step):
    s.ball(b, level=3)
    _sculpt_mode_by_the_interface(b, style)
    faces = s.sculpted_faces(b)
    assert not s.run(b, HAS_MULTIRES)
    before = s.undo_steps(b)
    if style == s.SHARIT:
        b.tap(_divide_row(b, button.lower()))
    else:
        _shared_action(b, style, command)
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] >= 1, timeout=20.0,
                 what="the Multires modifier with a level")
    after = s.sculpted_faces(b)
    _one_step(b, before, step)
    s.undo(b, style)
    b.wait_until(lambda: not s.run(b, HAS_MULTIRES), timeout=6.0,
                 what="ONE Undo to take the Multires modifier off (steps before the action %r, "
                      "after the Undo %r)" % (before[-3:], s.undo_steps(b)[-4:]))
    assert b.py(MODE) == "SCULPT", "the one Undo left Sculpt Mode: %r" % (b.py(MODE),)
    assert s.sculpted_faces(b) == faces, (faces, s.sculpted_faces(b))
    assert s.undo_steps(b) == before, (before[-3:], s.undo_steps(b)[-4:])
    s.redo(b, style)
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] >= 1, timeout=6.0,
                 what="Redo to bring the modifier back")
    assert b.py(MODE) == "SCULPT" and s.sculpted_faces(b) == after, (b.py(MODE), s.sculpted_faces(b))
    assert s.undo_steps(b)[-1] == step, s.undo_steps(b)[-3:]


@_both
def _the_first_divide_after_the_mode_was_entered_by_the_interface_undoes_in_one_step(b, style):
    """The route a person takes (the master, 12-03): a plain mesh, Sculpt Mode entered by the
    interface's own control, Divide (it adds the Multires modifier), then Undo by the interface:
    ONE Undo takes the modifier and its level off and stays in Sculpt Mode; Redo brings them
    back. (Touch's Subdivide button is interface's popover; here the same function is reached by
    the development command.)"""
    _first_multires_action_by_the_persons_route(
        b, style, "multires_divide", "Divide", "Multires Subdivide")


@_both
def _the_first_reconstruct_after_the_mode_was_entered_by_the_interface_undoes_in_one_step(b, style):
    """As the test above, for Reconstruct on a dense plain mesh (it adds the modifier too)."""
    _first_multires_action_by_the_persons_route(
        b, style, "multires_reconstruct", "Reconstruct", "Rebuild Lower Subdivisions")


@_both
def _a_divide_after_a_stroke_undoes_in_one_step_and_the_stroke_stays(b, style):
    """A stroke, then Divide: one Undo takes the new level off and leaves the stroke; the next
    Undo takes the stroke. (The step before the Divide is the stroke's, one of Sculpt Mode's
    own, as on the route above.)"""
    s.multires_ball(b, levels=4)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    stroke = s.diff(b)
    assert stroke["moved"] > 5, stroke
    before = s.undo_steps(b)
    if style == s.SHARIT:
        b.tap(_divide_row(b, "divide"))
    else:
        _shared_action(b, style, "multires_divide")
    b.wait_until(lambda: s.levels(b)[0] == 5, what="a fifth level")
    _one_step(b, before, "Multires Subdivide")
    s.undo(b, style)
    b.wait_until(lambda: s.levels(b)[0] == 4, timeout=6.0, what="ONE Undo to take the level off")
    assert b.py(MODE) == "SCULPT", b.py(MODE)
    d = s.diff(b)
    assert d["moved"] == stroke["moved"], "the stroke after the Undo: %r, before the Divide: %r" % (
        d, stroke)
    assert s.undo_steps(b) == before, (before[-3:], s.undo_steps(b)[-4:])
    s.undo(b, style)
    b.wait_until(lambda: s.diff(b)["moved"] == 0, timeout=6.0, what="the next Undo to take the stroke")
    assert s.levels(b)[0] == 4, s.levels(b)


def test_the_multires_card_shows_the_levels_after_subdivide_touch(b):
    """After the Multires card's own Subdivide, its level fields show what Blender holds."""
    s.multires_ball(b, levels=3)
    s.sculpt_mode(b)
    card = _open_multires_card(b)
    b.tap(b.one(text="Subdivide", cls="SKButton", inside=card))
    b.wait_until(lambda: s.levels(b)[0] == 4, what="a fourth level")
    time.sleep(1.0)
    card = b.one(ident="SHARIT_PT_modifier@Multires", cls="SKSection")
    shown = [b.one(text=name, cls="SKNumberField", inside=card).get("v")
             for name in ("Levels Viewport", "Sculpt")]
    total, viewport, sculpt = s.levels(b)
    assert shown == [str(viewport), str(sculpt)], \
        "the card shows %r, Blender holds viewport %d and sculpt %d" % (shown, viewport, sculpt)


test_the_multires_card_shows_the_levels_after_subdivide_touch.style = s.TOUCH

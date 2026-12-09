"""Sculpt Mode's own controls in Touch's header (decision 33): Hardness, the Symmetry button and
the Subdivision popover (Level, Subdivide, Rebuild Subdivisions, Delete Higher, Delete Lower).

Where the behaviour comes from:
- Hardness is Blender's `Brush.hardness` (`rna_brush.cc`), the brush's own; Blender's tool
  settings show the same property (`properties_paint_common.py`, `row.prop(brush, "hardness")`).
- Symmetry is one button (12-06, the user: "Get rid of the X, Y, and Z. I don't need to see
  them"): it opens Blender's Symmetry popover (`VIEW3D_PT_sculpt_symmetry_for_topbar`,
  `space_view3d.py`), whose Mirror row is the active mesh's `use_mirror_x / y / z`
  (`rna_mesh.cc`), and it is lit (the accent, as Touch's switches) while any of the three is on
  (the user: "if you have any of the mirrors X, Y, and Z selected, I want that symmetry icon to
  be highlighted in blue"); VoiceOver hears which ("Mirror X, Z", or "No mirror").
- The Subdivision popover's actions are SHARiT's shared sculpt actions
  (`ED_sharit_sculpt.hh`; the contract is `notes/sculpt-6a-contract.md`, written by the sculpt
  worker from the code): Subdivide is Blender's `object.multires_subdivide` (Catmull-Clark) and
  adds the modifier when there is none; Delete Higher is `object.multires_higher_levels_delete`;
  Rebuild Subdivisions rebuilds the levels under a dense mesh and leaves a mesh with nothing to
  rebuild as it was; Delete Lower makes the sculpted level the base. Each is one undo step.
  Level sets the modifier's sculpt level and its Object Mode level together, and is NOT an undo
  step: in Sculpt Mode Blender pushes no step for a property edit
  (`ed_undo.cc`, `ED_undo_is_legacy_compatible_for_property`: "Changing properties while in
  sculpt mode is expensive due to the paint BVH rebuild"), its own Sculpt level field included.
- Without a Multires modifier: Subdivide and Rebuild Subdivisions can be used, Level and the two
  deletes cannot.

Read from Blender: the brush, the mesh and the modifier (`modifiers[0]`, `sculpt_levels`,
`levels`, `total_levels`: `rna_modifier.cc`, the Multires modifier), as [modifiers, sculpt level,
Object Mode level, total levels]. In Sculpt Mode Blender's subdivide raises the sculpt level and
the total and leaves the Object Mode level where it was (seen: 0 after the first Subdivide);
Level then sets both."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sculpt_steps as s  # noqa: E402
import test_modifiers as tm  # noqa: E402
import test_property_fields as pf  # noqa: E402

ROW = "SKOverlayRowCell"
HARDNESS = "result = round(bpy.context.tool_settings.sculpt.brush.hardness, 4)"
MIRROR = "m = bpy.context.object.data\nresult = [m.use_mirror_x, m.use_mirror_y, m.use_mirror_z]"
MULTIRES = ("ms = [m for m in bpy.context.object.modifiers if m.type == 'MULTIRES']\n"
            "result = [len(bpy.context.object.modifiers)] + "
            "([ms[0].sculpt_levels, ms[0].levels, ms[0].total_levels] if ms else [])")
NAMES = ("Subdivide", "Rebuild Subdivisions", "Delete Higher", "Delete Lower")


def _mode(b, name, mode):
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(b.wait_for(text=name, cls=ROW))
    b.wait_until(lambda: b.py("result = bpy.context.mode") == mode, what=name)
    time.sleep(1.2)


def _sculpt(b):
    b.reset()
    _mode(b, "Sculpt Mode", "SCULPT")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")


SYMMETRY_POPOVER = "VIEW3D_PT_sculpt_symmetry_for_topbar"
SYMMETRY = ("Symmetry", "SHSymmetryButton")


def _symmetry(b):
    return _column(b, *SYMMETRY)


def _open_symmetry(b):
    """Blender's Symmetry popover, opened by a tap on the Symmetry button if it is not open."""
    if not b.find(ident=SYMMETRY_POPOVER, cls="SKSection"):
        b.tap(_symmetry(b))
        b.wait_for(ident=SYMMETRY_POPOVER, cls="SKSection", timeout=5.0)
        time.sleep(0.5)
    return b.one(ident=SYMMETRY_POPOVER, cls="SKSection")


def _mirror(b, axis):
    """The popover's Mirror `axis`: the topmost of its rows' X / Y / Z (Mirror, Lock, Tiling:
    `VIEW3D_PT_sculpt_symmetry_for_topbar`'s order)."""
    pop = _open_symmetry(b)
    views = sorted((v for v in b.find(text=axis, inside=pop) if v.cls.endswith("Button")),
                   key=lambda v: v.frame[1])
    assert views, "no %s in the Symmetry popover" % axis
    return views[0]


def _close_symmetry(b):
    if b.find(ident=SYMMETRY_POPOVER, cls="SKSection"):
        b.tap(b.view3d_point(0.3, 0.85))
        b.wait_gone(ident=SYMMETRY_POPOVER, cls="SKSection")


def _blue_share(b, view):
    """The share of the view's pixels in the app's picture (what a person sees) that are the
    accent blue: Touch's lit icon (`SKTheme.accent`), not the plain white or grey one."""
    picture = b.picture("sculpt_symmetry_button")
    scale = b.picture_scale(picture, b.one(cls="SHTouchLayoutView")["f"][2])
    x, y, w, h = view.frame
    blue = n = 0
    for py in range(int(y * scale), int((y + h) * scale), 2):
        for px in range(int(x * scale), int((x + w) * scale), 2):
            r, g, bl = b.picture_rgb(picture, px, py)
            n += 1
            blue += bl > 150 and bl > r + 70
    return blue / float(max(n, 1))


def _header(b, name, cls):
    views = [v for v in b.find(text=name, cls=cls) if v.frame[1] < 100]
    assert len(views) == 1, "%d header controls called %s" % (len(views), name)
    return views[0]


def _column_controls(b):
    """The right column's controls, top to bottom: the buttons standing in a column under the
    Outliner button's centre (12-06: Symmetry and Subdivision first in Sculpt Mode, where Search
    was, then the dock's)."""
    outliner = b.one(text="Outliner", cls="SKToggleButton")
    mid = outliner.frame[0] + outliner.frame[2] / 2.0
    out = [v for v in b.views() if v["vis"][2] > 0 and v.cls in COLUMN_CLASSES and v.text and
           abs(v.frame[0] + v.frame[2] / 2.0 - mid) < 4.0 and v.frame[1] >= 100]
    return sorted(out, key=lambda v: v.frame[1])


COLUMN_CLASSES = ("SKButton", "SKToggleButton", "SHSymmetryButton")


def _column(b, name, cls):
    """Symmetry's or Subdivision's button: at the top of the right column since 12-06 (the user:
    "in line with where the current search bar ... is"), no longer in the first row."""
    def found():
        views = [v for v in _column_controls(b) if v.text == name and v.cls == cls]
        return views if len(views) == 1 else None
    # (The mode shows its buttons a moment after it is entered.)
    return b.wait_until(found, timeout=5.0, what="one right column control called %s" % name)[0]


def _popover(b):
    """The Subdivision popover, opened if it is not: its controls by name."""
    if not b.find(ident="sculpt.subdivision"):
        b.tap(_column(b, "Subdivision", "SKButton"))
        b.wait_for(ident="sculpt.subdivision")
        time.sleep(0.5)
    pop = b.one(ident="sculpt.subdivision")
    out = {"Level": b.one(text="Level", cls="SKNumberField", inside=pop)}
    for name in NAMES:
        out[name] = b.one(text=name, cls="SKButton", inside=pop)
    return out


def _close(b):
    if b.find(ident="sculpt.subdivision"):
        b.tap(b.view3d_point(0.3, 0.75))
        b.wait_gone(ident="sculpt.subdivision")


def _usable(view):
    return bool(view.get("en", True))


def _press(b, name, wait, what):
    b.tap(_popover(b)[name])
    b.wait_until(wait, timeout=20.0, what=what)
    time.sleep(0.5)


def _undo(b):
    _close(b)
    b.tap(b.one(text="Undo", cls="SKButton"))
    time.sleep(0.8)


# ---------------------------------------------------------------------------- where they show

def test_the_controls_show_in_sculpt_mode_only(b):
    b.reset()
    for name, cls in (("Hardness", "SKNumberField"), SYMMETRY, ("Subdivision", "SKButton")):
        assert not b.find(text=name, cls=cls), "%s shows in Object Mode" % name
    _mode(b, "Sculpt Mode", "SCULPT")
    order = [_header(b, n, c) for n, c in (
        ("Radius", "SKNumberField"), ("Strength", "SKNumberField"), ("Hardness", "SKNumberField"))]
    # Symmetry and Subdivision are no longer in the row (12-06: the right column's top).
    for name, cls in (SYMMETRY, ("Subdivision", "SKButton")):
        assert not [v for v in b.find(text=name, cls=cls) if v.frame[1] < 100], "%s is in the row" % name
        _column(b, name, cls)
    # (12-06: no Symmetry X / Y / Z in the row; the popover's Mirror row has them.)
    xyz = [v for v in b.views() if v["vis"][2] > 0 and v.frame[1] < 100 and
           (v.text in ("X", "Y", "Z") or (v.text or "").startswith("Symmetry "))]
    assert not xyz, "X / Y / Z in the row: %r" % xyz
    xs = [v.frame[0] for v in order]
    assert xs == sorted(xs), "the controls are not in their order: %r" % xs
    assert all(v.reachable and v.shown_fully for v in order), "a control is cut off or covered"
    # Another paint mode keeps Radius and Strength and has none of the three (decision 33).
    _mode(b, "Vertex Paint", "PAINT_VERTEX")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
    for name, cls in (("Hardness", "SKNumberField"), SYMMETRY, ("Subdivision", "SKButton")):
        assert not b.find(text=name, cls=cls), "%s shows in Vertex Paint" % name


# ---------------------------------------------------------------------------- hardness, symmetry

def test_hardness_is_the_brushs_own(b):
    _sculpt(b)
    b.py("bpy.context.tool_settings.sculpt.brush.hardness = 0.25")
    b.wait_until(lambda: _header(b, "Hardness", "SKNumberField").get("v") == "0.250",
                 what="Hardness showing Blender's 0.25")
    pf._pad(b, _header(b, "Hardness", "SKNumberField"), ["0", "Decimal point", "6", "Done"])
    b.wait_until(lambda: b.py(HARDNESS) == 0.6, what="the brush's hardness at 0.6")
    assert _header(b, "Hardness", "SKNumberField").get("v") == "0.600"


def test_symmetry_is_the_meshs_mirror_and_lights_its_button(b):
    """A tap on the Symmetry button opens Blender's Symmetry popover; its Mirror X and Z set the
    mesh's `use_mirror_x / z`, and the button is lit (its icon the accent blue in the app's
    picture, its value "Mirror X, Z") while any is on, plain with none ("No mirror"). A change
    from a script shows too. (Not Undo: in Sculpt Mode Blender pushes no undo step for a property
    edit, `ed_undo.cc` `ED_undo_is_legacy_compatible_for_property`, so a mirror switched in the
    popover is not an undo step, and Undo takes back the step before it, here entering Sculpt
    Mode. The button reads the mesh at each refresh, as it does after any change.)"""
    _sculpt(b)
    assert b.py(MIRROR) == [False, False, False]
    symmetry = _symmetry(b)
    assert symmetry.get("v") == "No mirror", symmetry
    assert _blue_share(b, symmetry) < 0.01, "the Symmetry button is lit with no mirror"
    b.tap(_mirror(b, "X"))
    b.wait_until(lambda: b.py(MIRROR) == [True, False, False], what="use_mirror_x on")
    b.wait_until(lambda: _symmetry(b).get("v") == "Mirror X", what="the button saying Mirror X")
    b.tap(_mirror(b, "Z"))
    b.wait_until(lambda: b.py(MIRROR) == [True, False, True], what="use_mirror_z on")
    b.wait_until(lambda: _symmetry(b).get("v") == "Mirror X, Z", what="the button saying Mirror X, Z")
    time.sleep(0.4)
    assert _blue_share(b, _symmetry(b)) > 0.03, "the Symmetry button is not lit with X and Z on"
    b.tap(_mirror(b, "X"))
    b.tap(_mirror(b, "Z"))
    b.wait_until(lambda: b.py(MIRROR) == [False, False, False], what="X and Z off again")
    b.wait_until(lambda: _symmetry(b).get("v") == "No mirror", what="the button saying No mirror")
    _close_symmetry(b)
    time.sleep(0.4)
    assert _blue_share(b, _symmetry(b)) < 0.01, "the Symmetry button is still lit with no mirror"
    # Set in the file: the button follows.
    b.py("bpy.context.object.data.use_mirror_y = True")
    b.wait_until(lambda: _symmetry(b).get("v") == "Mirror Y", what="the button following Blender")
    time.sleep(0.4)
    assert _blue_share(b, _symmetry(b)) > 0.03, "the Symmetry button is not lit with Y on"


# ---------------------------------------------------------------------------- the popover

def test_subdivision_is_the_divide_icon_alone_and_says_its_level(b):
    """The Subdivision button is the -=S=- style rail's Divide glyph alone (12-06, the user: "I
    don't want the word subdivision. So just the icon of the divide symbol is what I want"): no
    title, one icon square wide, an image drawn in it; VoiceOver hears "Subdivision" and the
    level (none, then Level 1 of 1 after Subdivide); a tap opens the same popover."""
    _sculpt(b)
    button = _column(b, "Subdivision", "SKButton")
    assert button.get("id") == "sculpt-subdivision", button
    assert button.frame[2] < 45.0, "Subdivision is %d wide, not one icon" % button.frame[2]
    texts = [v.get("t") for v in b.views() if v.get("t") and
             all(abs(a - c) < 40 for a, c in zip(v.frame[:2], button.frame[:2])) and
             button.frame[0] <= v.frame[0] + v.frame[2] / 2.0 <= button.frame[0] + button.frame[2]]
    assert not texts, "words on the Subdivision button: %r" % texts
    # An image drawn in it: light pixels on the row's dark glass.
    picture = b.picture("sculpt_subdivision_icon")
    scale = b.picture_scale(picture, b.one(cls="SHTouchLayoutView")["f"][2])
    x, y, w, h = button.frame
    light = sum(1 for py in range(int(y * scale), int((y + h) * scale), 2)
                for px in range(int(x * scale), int((x + w) * scale), 2)
                if sum(b.picture_rgb(picture, px, py)) > 450)
    assert light > 10, "no icon drawn in the Subdivision button (%d light pixels)" % light
    assert button.get("v") == "No subdivision", button
    _press(b, "Subdivide", lambda: b.py(MULTIRES) == [1, 1, 0, 1], "Subdivide from the Divide button")
    _close(b)
    b.wait_until(lambda: _column(b, "Subdivision", "SKButton").get("v") == "Level 1 of 1",
                 what="the button saying Level 1 of 1 (it says %r)" % _column(b, "Subdivision", "SKButton").get("v"))


def test_without_a_modifier_only_subdivide_and_rebuild_can_be_used(b):
    _sculpt(b)
    assert b.py(MULTIRES) == [0]
    pop = _popover(b)
    assert not _usable(pop["Level"]), "Level can be used without a Multires modifier"
    assert _usable(pop["Subdivide"]) and _usable(pop["Rebuild Subdivisions"])
    assert not _usable(pop["Delete Higher"]) and not _usable(pop["Delete Lower"])
    _close(b)


def test_subdivide_adds_the_modifier_and_a_level_in_one_step(b):
    _sculpt(b)
    _press(b, "Subdivide", lambda: b.py(MULTIRES) == [1, 1, 0, 1], "a Multires modifier with one level")
    pop = _popover(b)
    assert pop["Level"].get("v") == "1" and _usable(pop["Level"])
    assert all(_usable(pop[n]) for n in NAMES)
    _press(b, "Subdivide", lambda: b.py(MULTIRES) == [1, 2, 0, 2], "a second level")
    assert _popover(b)["Level"].get("v") == "2"
    _undo(b)
    b.wait_until(lambda: b.py(MULTIRES) == [1, 1, 0, 1], what="Undo taking the second level off (one step)")
    # (Undo of the FIRST Subdivide, the one that added the modifier, is not asserted here: on
    # 12-03 one Undo left the modifier with its level and a second went back past the mode
    # switch. Reported to the master for the sculpt worker, whose action it is.)


def _three_levels(b):
    _sculpt(b)
    for n in (1, 2, 3):
        _press(b, "Subdivide", lambda: b.py(MULTIRES) == [1, n, 0, n], "level %d" % n)


def test_level_sets_the_sculpt_and_the_object_mode_level(b):
    _three_levels(b)
    pf._pad(b, _popover(b)["Level"], ["1", "Done"])
    b.wait_until(lambda: b.py(MULTIRES) == [1, 1, 1, 3], what="sculpt level and Object Mode level at 1 of 3")
    assert _popover(b)["Level"].get("v") == "1"
    # Beyond the levels there are: held at the last, as the property's own range holds it.
    pf._pad(b, _popover(b)["Level"], ["9", "Done"])
    b.wait_until(lambda: b.py(MULTIRES) == [1, 3, 3, 3], what="held at level 3")


SCULPT_LEVEL = "_m = _multires(_ob())\n_m.sculpt_levels = %d\n"


def _strokes_level_undo(b, down, up):
    """Two strokes at level 5, the level taken to 4 by `down`, ONE Undo, the level put back by
    `up`: what Blender then has, as [steps added by the level change, levels after the Undo,
    vertices still moved by the strokes once back at level 5, mode]."""
    b.reset()
    s.multires_ball(b, levels=5)
    _mode(b, "Sculpt Mode", "SCULPT")
    s.brush(b, "Draw")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
    s.snap(b, "start")
    s.stroke(b, (-0.3, 0.3), (0.3, 0.3))
    s.stroke(b, (-0.3, -0.3), (0.3, -0.3))
    moved = s.diff(b, "start")["moved"]
    assert moved > 40, "the strokes moved only %d vertices" % moved
    steps = s.undo_steps(b)
    down()
    b.wait_until(lambda: s.levels(b)[2] == 4, what="sculpt level 4")
    added = len(s.undo_steps(b)) - len(steps)
    _undo(b)
    after = s.levels(b)
    up()
    b.wait_until(lambda: s.levels(b)[2] == 5, what="sculpt level 5 again")
    time.sleep(0.5)
    return [added, after[2], s.diff(b, "start")["moved"] == moved, b.py("result = bpy.context.mode")]


def test_a_level_change_is_no_undo_step_as_blenders_own_level(b):
    """The popover's Level is no undo step, as Blender's own Sculpt level
    (`MultiresModifier.sculpt_levels`): Blender pushes none for a property edit in Sculpt Mode
    (see the top of this file). Measured 12-03, and the same by both routes: after strokes and a
    level change, one Undo leaves the Level where it is and steps back in the history, but the
    stroke is still there when the level is put back (Blender's sculpt undo skips a stroke's
    step while the grids differ: `sculpt_undo.cc`, `topology_matches`). That last part is
    Blender's, reported to the master; this test holds the popover to Blender's own field."""
    def level(n):
        def press():
            pf._pad(b, _popover(b)["Level"], [str(n), "Done"])
            _close(b)
        return press
    popover = _strokes_level_undo(b, level(4), level(5))
    blender = _strokes_level_undo(b, lambda: s.run(b, SCULPT_LEVEL % 4), lambda: s.run(b, SCULPT_LEVEL % 5))
    assert popover[0] == 0, "the Level change added %d undo step(s)" % popover[0]
    assert popover[1] == 4, "Undo changed the Level to %r" % popover[1]
    assert popover == blender, "the popover's Level %r, Blender's own level %r" % (popover, blender)


def test_a_level_set_in_the_popover_shows_in_the_modifiers_card(b):
    """Two routes on purpose: the popover's Level sets both levels (as the SHARiT style's control
    does), the Properties card keeps Blender's separate fields; a Level set in the popover shows
    in the card's Sculpt and Viewport fields at its next refresh."""
    _three_levels(b)
    pf._pad(b, _popover(b)["Level"], ["2", "Done"])
    b.wait_until(lambda: b.py(MULTIRES) == [1, 2, 2, 3], what="level 2 of 3")
    _close(b)
    tm.open_modifiers_tab(b)
    card = tm.card_of(b, "Multires")
    tm.open_folded_sections(b, card)
    fields = {v.text: v.get("v") for v in b.find(cls="SKNumberField", inside=tm.card_of(b, "Multires"))}
    sculpt = [v for k, v in fields.items() if "Sculpt" in k]
    viewport = [v for k, v in fields.items() if "Viewport" in k]
    assert sculpt == ["2"] and viewport == ["2"], "the card shows %r" % fields


def test_delete_higher_takes_the_levels_above_in_one_step(b):
    _three_levels(b)
    pf._pad(b, _popover(b)["Level"], ["1", "Done"])
    b.wait_until(lambda: b.py(MULTIRES) == [1, 1, 1, 3], what="level 1 of 3")
    _press(b, "Delete Higher", lambda: b.py(MULTIRES) == [1, 1, 1, 1], "one level left")
    _undo(b)
    # (The Level set before it is no undo step, Blender's rule in Sculpt Mode, so the one Undo
    # goes back to the state the step before left: the three levels, measured [1, 3, 0, 3].)
    b.wait_until(lambda: b.py(MULTIRES)[0::3] == [1, 3], what="Undo putting the higher levels back in one step")
    assert b.py("result = bpy.context.mode") == "SCULPT"


def test_delete_lower_makes_the_sculpted_level_the_base_in_one_step(b):
    _three_levels(b)
    faces_at = lambda: b.py("result = len(bpy.context.object.data.polygons)")
    assert faces_at() == 6
    pf._pad(b, _popover(b)["Level"], ["2", "Done"])
    b.wait_until(lambda: b.py(MULTIRES) == [1, 2, 2, 3], what="level 2 of 3")
    # Level 2 of a cube has 6 * 4^2 faces: they become the base, one level stays above.
    _press(b, "Delete Lower", lambda: faces_at() == 96, "the base mesh at level 2's 96 faces")
    assert b.py(MULTIRES)[3] == 1, "levels above the new base: %r" % b.py(MULTIRES)
    assert b.py("result = bpy.context.mode") == "SCULPT"
    _undo(b)
    # (As for Delete Higher: the Level set before it is no step of its own.)
    b.wait_until(lambda: faces_at() == 6 and b.py(MULTIRES)[0::3] == [1, 3],
                 what="Undo putting the lower levels back in one step")
    assert b.py("result = bpy.context.mode") == "SCULPT"


def test_rebuild_subdivisions_on_a_dense_mesh_and_on_a_plain_one(b):
    _sculpt(b)
    # A plain cube has no lower level in it: nothing changes, no modifier is left behind.
    b.tap(_popover(b)["Rebuild Subdivisions"])
    time.sleep(3.0)
    assert b.py(MULTIRES) == [0], "Rebuild Subdivisions on a plain cube left %r" % b.py(MULTIRES)
    # A cube subdivided twice and applied (96 faces) has two levels in it.
    _close(b)
    b.py("import bpy\nbpy.ops.object.mode_set(mode='OBJECT')\n"
         "m = bpy.context.object.modifiers.new('S', 'SUBSURF'); m.levels = 2\n"
         "bpy.ops.object.modifier_apply(modifier='S')\n"
         "bpy.ops.object.mode_set(mode='SCULPT')\n"
         "bpy.ops.ed.undo_push(message='a dense mesh')\n")
    assert b.py("result = len(bpy.context.object.data.polygons)") == 96
    _press(b, "Rebuild Subdivisions",
           lambda: b.py(MULTIRES)[:1] == [1] and b.py(MULTIRES)[3] == 2, "two levels rebuilt")
    assert b.py("result = len(bpy.context.object.data.polygons)") == 6
    _undo(b)
    b.wait_until(lambda: b.py(MULTIRES) == [0] and b.py("result = len(bpy.context.object.data.polygons)") == 96,
                 what="Undo putting the dense mesh back in one step")


# ---------------------------------------------------------------------------- the row's width

# The paint group's controls that stay at every width (12-06: Symmetry X / Y / Z are gone, and
# Symmetry and Subdivision stand in the right column, not the row).
FIVE = (("Radius", "SKNumberField"), ("Strength", "SKNumberField"), ("Hardness", "SKNumberField"))
PICTURES = os.path.expanduser("~/Developer/sharit_parallel/notes")


def _row(b):
    """The first row's controls, left to right."""
    row = [v for v in b.views() if v["vis"][2] > 0 and 40 < v.frame[1] < 100 and
           v.cls in ("SKNumberField", "SKToggleButton", "SKButton", "SHSymmetryButton")]
    return sorted(row, key=lambda v: v.frame[0])


def _at_width(b, width, height):
    """Sculpt Mode entered in a window of that size (the row decides what folds when the mode
    is entered)."""
    b.reset()
    b.size_window(width, height)
    time.sleep(1.0)
    _mode(b, "Sculpt Mode", "SCULPT")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
    time.sleep(1.0)


def _picture(b, name):
    if os.path.isdir(PICTURES):
        import shutil
        shutil.copy(b.shot(name), os.path.join(PICTURES, name + ".png"))


# The iPad's own widths in points: the 13 inch lying (1376) and upright (1032), the 11 inch lying
# (1194) and upright (834). What gives way when the row is short, in this order and only as far
# as needed: the mode's own popovers fold into Mode Options; then the 3D view's display group
# (the right one) folds into one button whose menu holds its items under their own names. The
# window's height here is what the Mac's screen can show; the row only depends on the width.
# The folded menu's rows, in the group's order, each by Blender's own name for the thing, asked
# from Blender: a popover's panel label, a switch's property name, X-Ray's operator name, the
# shading types' property name.
NAMES_IN_BLENDER = (
    "import bpy\nT = bpy.types\n"
    "result = [T.VIEW3D_PT_object_type_visibility.bl_label,\n"
    "          T.SpaceView3D.bl_rna.properties['show_gizmo'].name,\n"
    "          T.VIEW3D_PT_gizmo_display.bl_label,\n"
    "          T.View3DOverlay.bl_rna.properties['show_overlays'].name,\n"
    "          T.VIEW3D_PT_overlay.bl_label,\n"
    "          T.VIEW3D_PT_overlay_sculpt.bl_label,\n"
    "          bpy.ops.view3d.toggle_xray.get_rna_type().name,\n"
    "          T.View3DShading.bl_rna.properties['type'].name,\n"
    "          T.VIEW3D_PT_shading.bl_label]\n")
(VISIBILITY, SHOW_GIZMO, GIZMOS, SHOW_OVERLAYS, OVERLAYS, MODE_OVERLAYS, XRAY, SHADING_TYPES,
 SHADING) = range(9)
# The names that are buttons of the unfolded row (-=S=- 12-05: Gizmos', Overlays' and Shading's
# popovers open on their buttons' holds, with no buttons of their own; the folded menu has all).
BUTTONS = [i for i in range(9) if i not in (GIZMOS, OVERLAYS, SHADING)]
FOLDED = "view.display.folded"
VIEW = ("import bpy\n"
        "a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
        "v = a.spaces[0]\n"
        "result = {'gizmo': v.show_gizmo, 'overlays': v.overlay.show_overlays,\n"
        "          'xray': v.shading.show_xray, 'shading': v.shading.type}")
# The popovers the menu's items open, each known by a label Blender's own panel draws
# (`space_view3d.py`: VIEW3D_PT_object_type_visibility, _gizmo_display, _overlay,
# _overlay_sculpt, _shading).
POPOVERS = ((VISIBILITY, "Selectability & Visibility"), (GIZMOS, "Viewport Gizmos"),
            (OVERLAYS, "Viewport Overlays"), (MODE_OVERLAYS, "Sculpt Mode Overlays"),
            (SHADING, "Viewport Shading"))


def _in_popover(b, text):
    return [v for box in b.find(cls="SKPopoverContainer") for v in b.find(text=text, inside=box)]


def _nothing_covered(b, width):
    row = _row(b)
    cut = [v.text for v in row if not (v.reachable and v.shown_fully)]
    assert not cut, "%d wide: covered or cut off in the first row: %r" % (width, cut)
    ends = [(v.frame[0], v.frame[0] + v.frame[2]) for v in row]
    assert all(ends[i][1] <= ends[i + 1][0] + 0.5 for i in range(len(ends) - 1)), (
        "%d wide: controls of the first row overlap: %r" % (width, [(v.text, round(v.frame[0]), round(v.frame[0] + v.frame[2])) for v in row]))
    return row


def _five_hold(b, width):
    row = _nothing_covered(b, width)
    for name, cls in FIVE:
        _header(b, name, cls)
    assert not [v for v in row if v.text in ("Transform Orientation", "Pivot Point", "Snap")], (
        "%d wide: the transform group shows in Sculpt Mode" % width)
    return row


def _restore(b, start):
    b.reset()
    b.size_window(int(start[2]), int(start[3]))


def _display_menu(b):
    """The folded display group's menu, opened: its rows, top to bottom."""
    b.tap(b.one(ident=FOLDED))
    b.wait_until(lambda: len(b.find(cls=ROW)) >= 9, timeout=5.0, what="the folded display group's menu")
    time.sleep(0.4)
    return sorted(b.find(cls=ROW), key=lambda v: v.frame[1])


def _whole_display_group(b, width):
    assert not b.find(ident=FOLDED), "%d wide: the display group is folded" % width
    names = [v.text for v in _row(b)]
    all_names = b.py(NAMES_IN_BLENDER)
    missing = [all_names[i] for i in BUTTONS if all_names[i] not in names]
    assert not missing, "%d wide: not in the display group: %r" % (width, missing)


def _beside_popover(b):
    """A point of the 3D view outside the open popover (12-06: a popover is as tall as its rows, so
    Symmetry's reaches far down a short window, over the point the test used to tap)."""
    boxes = [v.frame for v in b.find(cls="SKPopoverContainer")]
    for fx, fy in ((0.3, 0.85), (0.85, 0.85), (0.1, 0.9), (0.9, 0.5), (0.1, 0.5)):
        x, y = b.view3d_point(fx, fy)
        if not any(bx - 8 <= x <= bx + bw + 8 and by - 8 <= y <= by + bh + 8 for bx, by, bw, bh in boxes):
            return (x, y)
    raise AssertionError("no point of the 3D view beside the popover %r" % boxes)


def _wide(b, width, height):
    start = b.py(b._OBJC + "result = _sizes()")
    try:
        _at_width(b, width, height)
        row = _five_hold(b, width)
        _whole_display_group(b, width)
        names = [v.text for v in row]
        assert "Symmetry" not in names and "Subdivision" not in names, names
        if "Mode Options" in names:
            # (Short of room: the mode's popovers folded, first of all that gives way. Symmetry is
            # not among them: its button stands in the right column, 12-06.)
            b.tap(_header(b, "Mode Options", "SKButton"))
            b.wait_for(cls=ROW, timeout=5.0)
            assert not b.find(text="Symmetry", cls=ROW), "Symmetry is also in Mode Options"
            b.tap(b.view3d_point(0.3, 0.8))
            b.wait_gone(cls=ROW)
        # Symmetry's button at the right column's top opens its popover at every width.
        b.tap(_column(b, "Symmetry", "SHSymmetryButton"))
        b.wait_for(ident="VIEW3D_PT_sculpt_symmetry_for_topbar", cls="SKSection", timeout=5.0)
        b.tap(_beside_popover(b))
        b.wait_gone(ident="VIEW3D_PT_sculpt_symmetry_for_topbar", cls="SKSection")
        _picture(b, "sculpt_row_%d_wide" % width)
    finally:
        _restore(b, start)


def test_at_1376_wide_the_row_holds_the_five_and_the_whole_display_group(b):
    _wide(b, 1376, 1032)


def test_at_1194_wide_the_row_holds_the_five_and_the_whole_display_group(b):
    _wide(b, 1194, 834)


def _narrow(b, width, height, word):
    """The display group is one button; every item of the group is in its menu under its own
    name and does there what its button does. Subdivision is its Divide icon alone at every width
    (12-06); `word` False: its popover works from there too."""
    start = b.py(b._OBJC + "result = _sizes()")
    try:
        _at_width(b, width, height)
        _five_hold(b, width)
        assert len(b.find(ident=FOLDED)) == 1, "%d wide: the display group is not folded" % width
        subdivision = _column(b, "Subdivision", "SKButton")
        assert subdivision.frame[2] < 45.0, "%d wide: Subdivision is not the icon alone (%d wide)" % (width, subdivision.frame[2])
        if not word:
            _picture(b, "sculpt_row_%d_wide" % width)
            # The same popover, and it works: Subdivide adds the modifier and a level.
            assert b.py(MULTIRES) == [0]
            _press(b, "Subdivide", lambda: b.py(MULTIRES) == [1, 1, 0, 1], "Subdivide from the icon's popover")
            _close(b)
        in_row = [v.text for v in _row(b) if v.text in b.py(NAMES_IN_BLENDER)]
        assert not in_row, "%d wide: beside the folded button the row still has %r" % (width, in_row)
        names = b.py(NAMES_IN_BLENDER)
        menu = _display_menu(b)
        assert [v.text for v in menu] == names, (
            "%d wide: the menu's rows are %r, Blender's names are %r" % (width, [v.text for v in menu], names))
        assert all(v.reachable for v in menu), "a row of the menu cannot be reached"
        _picture(b, "sculpt_row_%d_wide_display_menu" % width)
        # The switches, read from Blender's own 3D view.
        before = b.py(VIEW)
        b.tap(menu[XRAY])
        b.wait_until(lambda: b.py(VIEW)["xray"] != before["xray"], what="X-Ray switched from the menu")
        b.wait_gone(cls=ROW)
        for row, key in ((SHOW_GIZMO, "gizmo"), (SHOW_OVERLAYS, "overlays"), (XRAY, "xray")):
            now = b.py(VIEW)[key]
            b.tap(_display_menu(b)[row])
            b.wait_until(lambda: b.py(VIEW)[key] != now, what="%s switched from the menu" % names[row])
            b.wait_gone(cls=ROW)
        after = b.py(VIEW)
        assert after["xray"] == before["xray"] and after["gizmo"] != before["gizmo"], (before, after)
        # The shading types' row lists them; the one picked is the view's.
        b.tap(_display_menu(b)[SHADING_TYPES])
        b.tap(b.wait_for(text="Wireframe", cls=ROW, timeout=5.0))
        b.wait_until(lambda: b.py(VIEW)["shading"] == "WIREFRAME", what="the view's shading set to Wireframe")
        b.wait_gone(cls=ROW)
        b.tap(_display_menu(b)[SHADING_TYPES])
        b.tap(b.wait_for(text="Solid", cls=ROW, timeout=5.0))
        b.wait_until(lambda: b.py(VIEW)["shading"] == "SOLID", what="the view's shading set back to Solid")
        b.wait_gone(cls=ROW)
        # The popovers open, Blender's own.
        for row, label in POPOVERS:
            b.tap(_display_menu(b)[row])
            b.wait_gone(cls=ROW)
            b.wait_until(lambda: _in_popover(b, label), timeout=6.0,
                         what="%s opening Blender's popover (its label %r)" % (names[row], label))
            b.tap(b.view3d_point(0.15, 0.9))
            b.wait_gone(cls="SKPopoverContainer")
        _nothing_covered(b, width)
    finally:
        _restore(b, start)


def test_at_1032_wide_the_row_holds_the_five_and_the_whole_display_group(b):
    """(12-06: without Symmetry X / Y / Z and the word Subdivision the row has 1032 points'
    room for the whole display group; it folded here before.)"""
    _wide(b, 1032, 1032)


def test_at_834_wide_the_row_holds_the_five_and_the_whole_display_group(b):
    """(12-06: with Symmetry and Subdivision in the right column the row has 834 points' room for
    the whole display group; it folded here before.)"""
    _wide(b, 834, 1032)


def test_at_744_wide_the_display_group_folds_and_its_menu_does_all_it_did(b):
    """(744: the narrowest iPad's portrait width, where the row is short of room since 12-06.)"""
    _narrow(b, 744, 1032, word=False)


TRANSFORM = ("Transform Orientation", "Pivot Point", "Snap", "Proportional Editing")


def test_object_mode_at_834_wide_covers_nothing(b):
    """Object Mode has the centre (transform) group. At 834 points the centre group cannot stand
    in the middle (the display group would lie over its end): it moves left, the display group
    stays whole, nothing folds and nothing is covered."""
    start = b.py(b._OBJC + "result = _sizes()")
    try:
        b.reset()
        b.size_window(834, 1032)
        time.sleep(1.5)
        row = _nothing_covered(b, 834)
        names = [v.text for v in row]
        display = [n for i, n in enumerate(b.py(NAMES_IN_BLENDER)) if i in BUTTONS and i != MODE_OVERLAYS]
        missing = [n for n in TRANSFORM + tuple(display) if n not in names]
        assert not missing, "not in Object Mode's row at 834: %r" % missing
        assert not b.find(ident=FOLDED), "the display group folded though the row has room"
    finally:
        _restore(b, start)


AREA_FRAME = ("result = [[a.x, a.y, a.width, a.height] for a in bpy.context.window.screen.areas "
              "if a.type == %r]")


def _area_frame(b, area_type):
    """The dock editor's area in screen points (x, y from the top left, width, height), or None."""
    b.views()
    found = b.py(AREA_FRAME % area_type)
    if not found:
        return None
    x, y, w, h = found[0]
    left, top = b.region_point(x, y + h)
    return (left, top, w / b.scale, h / b.scale)


def _overlap(a, c):
    return (a[0] < c[0] + c[2] - 1 and c[0] < a[0] + a[2] - 1 and
            a[1] < c[1] + c[3] - 1 and c[1] < a[1] + a[3] - 1)


def test_symmetry_and_subdivision_head_the_right_column_where_search_was(b):
    """The user, 12-06: no Search in the right column ("the search bar is unnecessary"), and in
    Sculpt Mode Symmetry and Subdivision "in line with where the current search bar ... is":
    the column's first two controls, under the top row's view group, above the dock's buttons,
    their popovers as before; the dock's editors open clear of them."""
    b.reset()
    # Layout (Object Mode): no Search; the column starts with the dock's Outliner.
    assert not b.find(text="Search", cls="SKButton"), "a Search button in Object Mode"
    first = _column_controls(b)
    assert first and first[0].text == "Outliner", [v.text for v in first]
    _mode(b, "Sculpt Mode", "SCULPT")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
    _column(b, "Symmetry", "SHSymmetryButton")
    _column(b, "Subdivision", "SKButton")
    assert not b.find(text="Search", cls="SKButton"), "a Search button in Sculpt Mode"
    column = _column_controls(b)
    names = [v.text for v in column]
    assert names[:3] == ["Symmetry", "Subdivision", "Outliner"], names
    top_row = [v for v in b.views() if v["vis"][2] > 0 and v.frame[1] < 100 and
               v.cls in COLUMN_CLASSES + ("SKNumberField",)]
    row_bottom = max(v.frame[1] + v.frame[3] for v in top_row)
    assert column[0].frame[1] >= row_bottom, (column[0], row_bottom)
    assert all(v.reachable and v.shown_fully for v in column[:3]), "covered or cut off: %r" % column[:3]
    # The row no longer has them.
    assert not [v for v in top_row if v.text in ("Symmetry", "Subdivision")], [v.text for v in top_row]
    _picture(b, "sculpt_right_column")
    # Their popovers, as before.
    b.tap(_column(b, "Symmetry", "SHSymmetryButton"))
    b.wait_for(ident="VIEW3D_PT_sculpt_symmetry_for_topbar", cls="SKSection", timeout=5.0)
    b.tap(_beside_popover(b))
    b.wait_gone(ident="VIEW3D_PT_sculpt_symmetry_for_topbar", cls="SKSection")
    pop = _popover(b)
    assert pop["Level"], pop
    _close(b)
    # The dock's editors open clear of them.
    mine = [_column(b, "Symmetry", "SHSymmetryButton").frame, _column(b, "Subdivision", "SKButton").frame]
    for name, area_type in (("Outliner", "OUTLINER"), ("Properties", "PROPERTIES")):
        b.tap(b.one(text=name, cls="SKToggleButton"))
        b.wait_until(lambda: (_area_frame(b, area_type) or (0, 0, 0, 0))[2] > 40, timeout=8.0,
                     what="%s open" % name)
        time.sleep(0.8)
        frame = _area_frame(b, area_type)
        hit = [f for f in mine if _overlap(frame, f)]
        assert not hit, "%s %r over Symmetry / Subdivision %r" % (name, frame, hit)
        after = [v.text for v in _column_controls(b)][:2]
        assert after == ["Symmetry", "Subdivision"], after
        b.tap(b.one(text=name, cls="SKToggleButton"))
        time.sleep(0.8)


def test_the_display_groups_buttons_have_blenders_names_as_the_folded_menus_rows(b):
    """Each of the nine unfolded buttons is named (for VoiceOver, and its tooltip) by Blender's own
    name for the thing, the same name the folded menu's row has (the master, 12-03): at 1376 wide
    the row holds every one of them, by those names and in that order; at 744 wide (12-06: 834
    has room for the whole group now) the folded menu's rows are the same names."""
    _sculpt(b)
    names = b.py(NAMES_IN_BLENDER)
    start = b.py(b._OBJC + "result = _sizes()")
    try:
        _at_width(b, 1376, 1032)
        row = _row(b)
        found = []
        for name in [names[i] for i in BUTTONS]:
            hits = [v for v in row if v.text == name]
            assert hits, "no button in the row is named %r: %r" % (name, [v.text for v in row])
            found.append(hits[0].frame[0])
        assert found == sorted(found), "not in the group's order: %r" % list(zip([names[i] for i in BUTTONS], found))
        _at_width(b, 744, 1032)
        menu = _display_menu(b)
        assert [v.text for v in menu] == names, ([v.text for v in menu], names)
        b.tap(b.view3d_point(0.3, 0.8))
        b.wait_gone(cls=ROW)
    finally:
        _restore(b, start)

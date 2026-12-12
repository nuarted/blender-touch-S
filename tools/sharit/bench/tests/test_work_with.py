# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The two ways to work (-=S=- decision 44, phase 1): Preferences > Input > Work with, Automatic,
Fingers or Apple Pencil. The choice changes only what one finger does on content, in the Touch
interface; the Pencil's rows never depend on it (`wm_ios_input_table.cc`, the rows "..._fingers").

Working with fingers, where a click paints one finger is Blender's left button: a drag is a stroke,
a tap a dab, a hold the context menu alone. What the stroke runs is read from Blender's keymap at
test time (the mode's keymap item for a plain LEFTMOUSE press: `blender_default.py` Sculpt 5396,
Image Paint 5145, Vertex Paint 5201, Weight Paint 5265, Grease Pencil Brush Stroke 4185), and seen
running in the window while the finger moves; and the stroke changes what it paints. On Automatic
and on Apple Pencil a finger turns the view as before; the Desktop interface keeps its rows.

The table's own rows have their tests in `test_input_table.py`; what a stroke does to the mesh,
deeper, is sculpt's (`test_sculpt_*`)."""

import time

import test_gpencil_strokes as gps
import test_input_table as table

# The operators running modally in any window, sampled every 10 ms by a timer of Blender's from
# `start` to `stop` (a stroke takes every event while it runs: an event recorder sees only its
# press).
SAMPLE = r'''
import bpy
_ns = bpy.app.driver_namespace
_ns['sharit_running'] = []
_ns['sharit_sampling'] = True
def _sharit_sample():
    ns = bpy.app.driver_namespace
    if not ns.get('sharit_sampling'):
        return None
    for w in bpy.context.window_manager.windows:
        for op in w.modal_operators:
            if op.bl_idname not in ns['sharit_running']:
                ns['sharit_running'].append(op.bl_idname)
    return 0.01
bpy.app.timers.register(_sharit_sample, first_interval=0.0)
'''
STOP = ("import bpy\n_ns = bpy.app.driver_namespace\n_ns['sharit_sampling'] = False\n"
        "result = list(_ns.get('sharit_running', []))\n")

# The operator Blender's keymap names for a plain left press in a keymap.
LEFT_PRESS = r'''
import bpy
_kc = bpy.context.window_manager.keyconfigs
_km = _kc.user.keymaps.get(%r) or _kc.active.keymaps[%r]
result = [i.idname for i in _km.keymap_items
          if i.active and i.type == 'LEFTMOUSE' and i.value == 'PRESS' and not i.any
          and not i.shift and not i.ctrl and not i.alt and not i.oskey]
'''

# A sphere dense enough for a stroke to move or colour, in place of the factory scene's objects.
SPHERE = ("import bpy\n"
          "bpy.ops.object.mode_set(mode='OBJECT')\n"
          "bpy.ops.object.select_all(action='SELECT')\n"
          "bpy.ops.object.delete()\n"
          "bpy.ops.mesh.primitive_uv_sphere_add(segments=64, ring_count=32, radius=1.5)\n")

MODE = "import bpy\nbpy.ops.object.mode_set(mode=%r)\nresult = bpy.context.mode\n"


def _c_name(idname):
    """`sculpt.brush_stroke` as a running operator names itself: `SCULPT_OT_brush_stroke`."""
    module, name = idname.split(".")
    return module.upper() + "_OT_" + name


def _expected(b, keymap):
    items = b.py(LEFT_PRESS % (keymap, keymap))
    assert items, "the %s keymap has no plain left press" % keymap
    return items[0]


def _stroke(b, points, ms=600):
    """One finger along `points` (screen points); the operators seen running meanwhile."""
    b.py(SAMPLE)
    b.path(points, ms=ms, settle=0.6)
    return b.py(STOP)


def _across_the_middle(b):
    """A finger's path across the middle of the scene's origin (inside the sphere's outline)."""
    return [b.world_point((-0.5, 0.0, 0.0)), b.world_point((0.0, 0.0, 0.1)),
            b.world_point((0.5, 0.0, 0.0))]


def _mode(b, mode, context):
    got = b.py(MODE % mode)
    assert got == context, "the mode is %r, not %r" % (got, context)
    time.sleep(0.5)
    b.views()


def _paints(b, mode, context, keymap, measure, prepare=None):
    """Working with fingers, a finger's stroke in `mode` runs the operator `keymap` names for a
    left press, and changes what `measure` reads."""
    b.work_with("FINGERS")
    b.py(SPHERE)
    _mode(b, mode, context)
    if prepare:
        b.py(prepare)
    want = _expected(b, keymap)
    before = b.py(measure)
    rotation = table._rotation(b)
    seen = _stroke(b, _across_the_middle(b))
    assert _c_name(want) in seen, "%s did not run (the keymap's left press); running: %r" % (
        want, seen)
    after = b.py(measure)
    assert abs(after - before) > 1e-3, "the stroke changed nothing (%r, was %r)" % (after, before)
    assert table._rotation(b) == rotation, "the view turned"
    return want


# (Sculpt Mode moves the mesh's own positions, a mesh without modifiers.)
POSITIONS = ("import bpy\n"
             "result = sum(abs(v.co.x) + abs(v.co.y) + abs(v.co.z)"
             " for v in bpy.context.object.data.vertices)\n")


def test_working_with_fingers_a_finger_sculpts(b):
    _paints(b, "SCULPT", "SCULPT", "Sculpt", POSITIONS)


def test_working_with_fingers_a_finger_paints_a_texture(b):
    # An image to paint on, mid-grey (the brush's colour may be lighter or darker): the paint
    # slot makes the material too.
    prepare = ("import bpy\n"
               "bpy.ops.paint.add_texture_paint_slot(type='BASE_COLOR', slot_type='IMAGE', "
               "name='sharit_bench', color=(0.5, 0.5, 0.5, 1.0), width=128, height=128)\n")
    measure = ("import bpy\n_i = [i for i in bpy.data.images if i.name.startswith('sharit_bench')]\n"
               "result = sum(_i[-1].pixels[:]) if _i else -1.0\n")
    _paints(b, "TEXTURE_PAINT", "PAINT_TEXTURE", "Image Paint", measure, prepare)


def test_working_with_fingers_a_finger_paints_vertex_colours(b):
    # Every vertex mid-grey (the brush's colour may be lighter or darker).
    prepare = ("import bpy\n_m = bpy.context.object.data\n"
               "if not _m.color_attributes:\n"
               "    _m.color_attributes.new('Color', 'FLOAT_COLOR', 'POINT')\n"
               "    _m.color_attributes.active_color = _m.color_attributes[0]\n"
               "for _d in _m.color_attributes.active_color.data:\n"
               "    _d.color = (0.5, 0.5, 0.5, 1.0)\n"
               "_m.update()\n")
    measure = ("import bpy\n_a = bpy.context.object.data.color_attributes.active_color\n"
               "result = sum(_d.color[0] + _d.color[1] + _d.color[2] for _d in _a.data)\n")
    _paints(b, "VERTEX_PAINT", "PAINT_VERTEX", "Vertex Paint", measure, prepare)


def test_working_with_fingers_a_finger_paints_weights(b):
    # (No group yet: the stroke adds one, as with a mouse.)
    measure = ("import bpy\n"
               "result = sum(_g.weight for _v in bpy.context.object.data.vertices for _g in _v.groups)\n")
    _paints(b, "WEIGHT_PAINT", "PAINT_WEIGHT", "Weight Paint", measure)


def test_working_with_fingers_a_finger_draws_with_grease_pencil(b):
    gps._open(b)
    try:
        b.work_with("FINGERS")
        want = _expected(b, "Grease Pencil Brush Stroke")
        before = b.py(gps.STROKES)
        seen = _stroke(b, [b.view3d_point(0.4, 0.5), b.view3d_point(0.5, 0.45),
                           b.view3d_point(0.6, 0.5)])
        assert _c_name(want) in seen, "%s did not run; running: %r" % (want, seen)
        strokes = b.py(gps.STROKES)
        assert len(strokes) == len(before) + 1, "strokes %r, before %r" % (strokes, before)
    finally:
        gps._close(b)


def test_working_with_fingers_a_finger_tap_dabs(b):
    """A tap where a click sculpts is a dab: the mesh changes under it."""
    b.work_with("FINGERS")
    b.py(SPHERE)
    _mode(b, "SCULPT", "SCULPT")
    before = b.py(POSITIONS)
    b.tap(b.world_point((0.0, 0.0, 0.0)), settle=0.6)
    assert abs(b.py(POSITIONS) - before) > 1e-3, "the tap left the mesh as it was"


def _first_finger(b, p0, p1):
    """The first finger from `p0` to `p1` alone, 300 ms."""
    samples = [(0, 1, "b", p0[0], p0[1])]
    for i in range(1, 19):
        t = i / 18.0
        samples.append((int(300 * t), 1, "m", p0[0] + (p1[0] - p0[0]) * t,
                        p0[1] + (p1[1] - p0[1]) * t))
    return samples


def _sculpted_by(b, samples):
    """How much `samples` move a fresh sphere's vertices."""
    b.py(SPHERE)
    _mode(b, "SCULPT", "SCULPT")
    before = b.py(POSITIONS)
    b.touch(samples)
    time.sleep(0.8)
    return b.py(POSITIONS) - before


def test_working_with_fingers_a_second_finger_ends_the_stroke(b):
    """A second finger joining a finger's stroke ends the stroke where it is (as it stops a
    finger's orbit: two fingers then pan only once all have lifted). The same first stretch
    alone, and with a second finger joining after it and both going on across the sphere,
    sculpt about as much; a stroke that went on would sculpt more than twice as much."""
    b.work_with("FINGERS")
    b.py(SPHERE)
    _mode(b, "SCULPT", "SCULPT")
    p0 = b.world_point((-0.9, 0.0, 0.0))
    p1 = b.world_point((-0.2, 0.0, 0.0))
    p2 = b.world_point((0.9, 0.0, 0.0))
    alone = _first_finger(b, p0, p1) + [(360, 1, "e", p1[0], p1[1])]
    first = _sculpted_by(b, alone)
    assert first > 1e-3, "the first stretch alone sculpted nothing (%r)" % first
    joined = _first_finger(b, p0, p1)
    q = (p1[0], p1[1] + 120.0)
    joined.append((320, 2, "b", q[0], q[1]))
    for i in range(1, 26):  # Both together, 400 ms, on across the sphere.
        t = i / 25.0
        ms = 320 + int(400 * t)
        joined.append((ms, 1, "m", p1[0] + (p2[0] - p1[0]) * t, p1[1] + (p2[1] - p1[1]) * t))
        joined.append((ms, 2, "m", q[0] + (p2[0] - p1[0]) * t, q[1] + (p2[1] - p1[1]) * t))
    joined.append((800, 1, "e", p2[0], p2[1]))
    joined.append((800, 2, "e", q[0] + p2[0] - p1[0], q[1] + p2[1] - p1[1]))
    rotation = table._rotation(b)
    both = _sculpted_by(b, joined)
    assert both < 1.5 * first, "the stroke went on under two fingers: %r, the first stretch " \
        "alone %r" % (both, first)
    assert table._rotation(b) == rotation, "the view turned"


def _two_finger_script(p0, p1, p2):
    """One finger from `p0` to `p1` (300 ms), a second landing beside it at 320 ms, both on by
    `p2 - p1` (400 ms), both lifting."""
    joined = _first_finger(None, p0, p1)
    q = (p1[0] + 80.0, p1[1])
    joined.append((320, 2, "b", q[0], q[1]))
    for i in range(1, 26):
        t = i / 25.0
        ms = 320 + int(400 * t)
        joined.append((ms, 1, "m", p1[0] + (p2[0] - p1[0]) * t, p1[1] + (p2[1] - p1[1]) * t))
        joined.append((ms, 2, "m", q[0] + (p2[0] - p1[0]) * t, q[1] + (p2[1] - p1[1]) * t))
    joined.append((800, 1, "e", p2[0], p2[1]))
    joined.append((800, 2, "e", q[0] + p2[0] - p1[0], q[1] + p2[1] - p1[1]))
    return joined


def test_in_either_mode_a_fingers_left_drag_elsewhere_goes_on_when_a_second_finger_lands(b):
    """Anywhere else a finger's drag is a left drag in both modes (Scripting's Text editor, the
    table's `finger_drag`, as a slider's or a node's), and a second finger landing does not end it:
    only a drag from a row for working with fingers (a stroke, a box, a handle's) ends there. The
    same first stretch alone, and with a second finger joining and both going on as far again: the
    left drag's moves (a pan at each) go on, the button is let go once, not where it landed."""
    table._workspace(b, "Scripting")
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        _left_drag_goes_on(b)


def _left_drag_goes_on(b):
    c = table._region_center(b, "TEXT_EDITOR")
    p0, p1, p2 = (c[0], c[1] - 90.0), (c[0], c[1] - 30.0), (c[0], c[1] + 90.0)

    def pans_of(samples):
        table._record(b)
        b.touch(samples)
        events = table._events(b, settle=0.8)
        releases = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "RELEASE"]
        return len([e for e in events if e[0] == "TRACKPADPAN"]), releases, events

    alone, _r, _e = pans_of(_first_finger(None, p0, p1) + [(360, 1, "e", p1[0], p1[1])])
    assert alone > 3, "the first stretch alone made %d pans" % alone
    joined, releases, events = pans_of(_two_finger_script(p0, p1, p2))
    assert joined > 1.5 * alone, "the left drag ended when the second finger landed: %d pans, " \
        "the first stretch alone %d (%r)" % (joined, alone, table._kinds(events))
    assert len(releases) <= 1, table._kinds(events)
    if releases:
        assert not table._near(b, releases[0], p1, 12.0), \
            "the button was let go where the second finger landed: %r" % (releases[0],)


def test_in_pencil_mode_a_finger_turns_the_view_where_a_click_paints(b):
    """The rows from before the two modes: a finger's drag orbits and its tap only moves the
    cursor."""
    table._sculpt(b)
    b.work_with("PENCIL")
    table._drag_orbits(b)
    table._record(b)
    b.tap(table._free_point(b))
    events = table._events(b)
    assert table._types(events) == {"MOUSEMOVE"}, table._kinds(events)


def test_in_pencil_mode_a_held_finger_where_a_click_paints_is_a_resting_hand_from_the_start(b):
    """Pencil mode is the person's choice, not a Pencil seen: with no Pencil touched in this run
    of the app's life, a finger held still in Sculpt Mode presses nothing (it would sculpt a dab):
    the context menu alone, on lift."""
    table._sculpt(b)
    b.work_with("PENCIL")
    table._record(b)
    b.long_press(table._free_point(b), ms=900)
    kinds = table._kinds(table._events(b, settle=0.8))
    assert "RIGHTMOUSE/PRESS" in kinds, kinds
    assert not [k for k in kinds if k.startswith("LEFTMOUSE")], kinds


def test_touch_mode_is_the_default_and_automatic_is_gone(b):
    """The user, 12-09: the app starts in Touch mode. The setting offers Fingers and Apple Pencil,
    and its default (a new install, preferences from before it) is Fingers."""
    prop = b.py("import bpy\n_p = bpy.types.PreferencesInput.bl_rna.properties['work_with']\n"
                "result = [[i.identifier for i in _p.enum_items], _p.default]")
    assert prop == [["FINGERS", "PENCIL"], "FINGERS"], prop


def test_the_desktop_interface_keeps_its_rows_with_fingers_chosen(b):
    b.work_with("FINGERS")
    table._sculpt(b)
    table._drag_orbits(b)


test_the_desktop_interface_keeps_its_rows_with_fingers_chosen.style = "CLASSIC"


def test_working_with_fingers_the_pencil_strokes_as_ever(b):
    """The Pencil's rows never depend on the choice: its drag is a tablet's left drag."""
    b.work_with("FINGERS")
    table._sculpt(b)
    table._record(b)
    p = table._free_point(b)
    b.pencil_path([p, (p[0] + 50.0, p[1]), (p[0] + 100.0, p[1])])
    events = table._events(b)
    presses = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"]
    assert presses and all(e[4] for e in presses), table._kinds(events)
    assert "TRACKPADPAN" not in table._types(events), table._kinds(events)

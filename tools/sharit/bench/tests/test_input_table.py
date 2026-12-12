# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""SHARiT's input table (F4), `source/blender/windowmanager/intern/wm_ios_input_table.cc`: one
test for each row, named `test_row_<the row's id>`.

A test makes the gesture with real touches and reads from Blender which events arrived: a modal
operator registered here passes every event on and writes its type and value down. What an event
then does is Blender's keymap's (`scripts/presets/keyconfig/keymap_data/blender_default.py`:
TRACKPADPAN is `view3d.rotate` 1685, `view2d.pan` 977; TRACKPADZOOM is `view3d.zoom` 1699;
TOUCH_DOUBLE_TAP is `view3d.touch_frame` 1728 and `image.touch_frame` 2208; TOUCH_TWO_FINGER_TAP
is `ed.undo` 849, TOUCH_THREE_FINGER_TAP `ed.redo` 850, TOUCH_FOUR_FINGER_TAP
`screen.screen_full_area` 828), and has tests of its own.

Rows the bench cannot reach are listed in `NOT_REACHED` with the reason; the last test fails when
the table has a row with neither a test nor a reason."""

import os
import re
import time

import test_pie as pie

RECORD = r'''
import bpy
_ns = bpy.app.driver_namespace
_ns['sharit_events'] = []
_ns['sharit_events_on'] = True
_ns['sharit_events_keep'] = []
if not hasattr(bpy.types, 'SHARIT_OT_bench_events'):
    class SHARIT_OT_bench_events(bpy.types.Operator):
        bl_idname = 'sharit.bench_events'
        bl_label = 'Bench: write events down'
        _skip = {'TIMER', 'TIMER0', 'TIMER1', 'TIMER2', 'TIMER_JOBS', 'TIMER_AUTOSAVE',
                 'TIMER_REPORT', 'TIMER_REGION', 'NONE', 'WINDOW_DEACTIVATE',
                 'INBETWEEN_MOUSEMOVE'}
        def invoke(self, context, event):
            context.window_manager.modal_handler_add(self)
            return {'RUNNING_MODAL'}
        def modal(self, context, event):
            ns = bpy.app.driver_namespace
            if not ns.get('sharit_events_on'):
                return {'FINISHED'}
            if event.type not in self._skip:
                ns['sharit_events'].append([event.type, event.value, event.mouse_x, event.mouse_y,
                                            bool(event.is_tablet)])
            # (A test may keep an event type from Blender: a right press opens a menu, which
            # would take the release before it is written down here.)
            if event.type in ns.get('sharit_events_keep', ()):
                return {'RUNNING_MODAL'}
            return {'PASS_THROUGH'}
    bpy.utils.register_class(SHARIT_OT_bench_events)
if not any(o.bl_idname == 'SHARIT_OT_bench_events' for o in bpy.context.window.modal_operators):
    bpy.ops.sharit.bench_events('INVOKE_DEFAULT')
'''

# Rows no test reaches, each with why.
NOT_REACHED = {
    "hover": "the bench has no hovering Pencil or mouse pointer",
    "pencil_barrel_double_tap_sharit": "the SHARiT style always has the pie system on: the row "
                                       "above it answers (it keeps what the style did)",
    "finger_down_sharit": "the SHARiT style is outside phase B",
    "finger_hold_view3d_sharit": "the SHARiT style is outside phase B",
    "finger_hold_image_uv_sharit": "the SHARiT style is outside phase B",
    "edge_swipe_left": "a drag sent from the screen's edge is not UIKit's edge swipe on the bench",
    "edge_swipe_right": "a drag sent from the screen's edge is not UIKit's edge swipe on the bench",
    "tool_hover": "the bench has no hovering Pencil",
    "tool_flick": "nothing to see: a tool's drag sends no pan, so a fast lift leaves none "
                  "(covered by tool_drag's event list)",
    "tool_point_flick": "as tool_flick",
}


def _record(b):
    b.py(RECORD)


def _clear(b):
    b.py("bpy.app.driver_namespace['sharit_events'] = []", window=False)


def _events(b, settle=0.4):
    time.sleep(settle)
    return b.py("result = bpy.app.driver_namespace.get('sharit_events', [])", window=False)


def _kinds(events):
    """'TYPE/VALUE' of each event, runs of the same one counted once."""
    out = []
    for e in events:
        k = "%s/%s" % (e[0], e[1])
        if not out or out[-1] != k:
            out.append(k)
    return out


def _types(events):
    return {e[0] for e in events}


def _px(b, point):
    """Screen points as Blender's window pixels (the opposite of `region_point`)."""
    sx, sy, sw, sh = b.screen
    return ((point[0] - sx) * b.scale, (sy + sh - point[1]) * b.scale)


# A drag's press comes where the finger or the Pencil landed, not where UIKit knew the drag
# (about 10 points on): a handle or a small control under the touch must get it.
DRAG_SLACK = 4.0


def _near(b, event, point, slack=4.0):
    x, y = _px(b, point)
    return abs(event[2] - x) <= slack and abs(event[3] - y) <= slack


def _free_point(b):
    """A point of the 3D view clear of the cube and of the native controls."""
    c = b.view3d_point(0.5, 0.5)
    return (c[0] + 200.0, c[1] + 150.0)


def _workspace(b, name):
    b.py("bpy.context.window.workspace = bpy.data.workspaces[%r]" % name)
    b.wait_until(lambda: b.py("result = bpy.context.window.workspace.name") == name,
                 what="the workspace %s" % name)
    time.sleep(1.0)
    b.views()


def _region_center(b, area_type, region_type="WINDOW", native=False):
    """The middle of a Blender-drawn region (or of a native one), in screen points."""
    r = b.py("import _sharit_frame\n"
             "result = None\n"
             "for a in bpy.context.screen.areas:\n"
             "    if a.type == %r:\n"
             "        for r in a.regions:\n"
             "            if r.type == %r and r.width > 8 and r.height > 8:\n"
             "                result = [r.x, r.y, r.width, r.height,"
             " _sharit_frame.canvas_state(r.as_pointer())]\n" % (area_type, region_type))
    assert r, "no %s %s region shows" % (area_type, region_type)
    if native:
        assert r[4] == "shown", "the %s is not native here (%s)" % (area_type, r[4])
    else:
        assert r[4] == "none", "the %s is not Blender's own drawing here (%s)" % (area_type, r[4])
    return b.region_point(r[0] + r[2] / 2.0, r[1] + r[3] / 2.0)


def _sculpt(b):
    b.py("bpy.ops.object.mode_set(mode='SCULPT')")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    time.sleep(0.5)


def _particle_edit(b):
    """A mode where a click selects and there is no context menu by touch (the table's
    view3d_select): Particle Edit, on hair."""
    b.py("bpy.ops.object.particle_system_add()\n"
         "bpy.context.object.particle_systems[0].settings.type = 'HAIR'\n"
         "bpy.ops.object.mode_set(mode='PARTICLE_EDIT')")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "PARTICLE", what="Particle Edit")
    time.sleep(0.5)


def _image_editor(b, uv):
    """Desktop style's UV Editing workspace: Blender's own Image editor, editing UVs or not."""
    _workspace(b, "UV Editing")
    b.py("bpy.ops.object.mode_set(mode=%r)" % ("EDIT" if uv else "OBJECT"))
    time.sleep(0.5)
    return _region_center(b, "IMAGE_EDITOR")


def _rotation(b):
    return b.view3d()["rotation"]


# ---------------------------------------------------------------------------- a finger down

def test_row_finger_down(b):
    """A finger landing moves Blender's cursor there before anything else is sent."""
    _record(b)
    p = _free_point(b)
    b.drag(p, (p[0] + 80.0, p[1]))
    events = _events(b)
    assert events and events[0][0] == "MOUSEMOVE" and _near(b, events[0], p), events[:3]


# ---------------------------------------------------------------------------- finger taps

def test_row_finger_tap(b):
    """A finger tap is a left click where it lands: in the 3D view (Object Mode) and in a
    Blender-drawn editor (Scripting's Text editor), where a second tap is a second click."""
    _record(b)
    p = _free_point(b)
    b.tap(p)
    events = _events(b)
    assert _kinds(events)[-3:] == ["LEFTMOUSE/PRESS", "LEFTMOUSE/RELEASE", "LEFTMOUSE/CLICK"], _kinds(events)
    press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
    assert _near(b, press, p), (press, _px(b, p))

    _workspace(b, "Scripting")
    p = _region_center(b, "TEXT_EDITOR")
    _record(b)
    b.double_tap(p)
    events = _events(b)
    assert "TOUCH_DOUBLE_TAP" not in _types(events), _kinds(events)
    # (Blender hands a double click nothing took on again as a press, so releases are counted.)
    assert len([e for e in events if e[0] == "LEFTMOUSE" and e[1] == "RELEASE"]) == 2, _kinds(events)


def test_row_finger_tap_view3d_paint(b):
    """Where a click sculpts, a finger tap only moves the cursor."""
    _sculpt(b)
    _record(b)
    p = _free_point(b)
    b.tap(p)
    events = _events(b)
    assert _types(events) == {"MOUSEMOVE"}, _kinds(events)
    assert _near(b, events[-1], p)


def test_row_finger_tap_image_view(b):
    """In Blender's own Image editor outside UV editing a finger tap only moves the cursor;
    while editing UVs it is a click (the general row)."""
    p = _image_editor(b, uv=False)
    _record(b)
    b.tap(p)
    events = _events(b)
    assert _types(events) == {"MOUSEMOVE"}, _kinds(events)

    p = _image_editor(b, uv=True)
    _record(b)
    b.tap(p)
    assert "LEFTMOUSE" in _types(_events(b))


test_row_finger_tap_image_view.style = "CLASSIC"


# ---------------------------------------------------------------------------- double taps

def _double_tap_arrives(b, p):
    """Waits for the event (four seconds at most): what came instead is in the message, so a
    second tap that came late (two taps) is told from one that never came (one tap)."""
    _record(b)
    b.double_tap(p)
    b.wait_until(lambda: "TOUCH_DOUBLE_TAP/PRESS" in _kinds(_events(b, settle=0.1)), timeout=4.0,
                 what="the double tap (got %r)" % _kinds(_events(b, settle=0.0)))


def test_row_finger_double_tap_view3d_object(b):
    _double_tap_arrives(b, _free_point(b))


# Blender held for a moment by the first tap's release, as its handling of a tap can hold it
# (the deselect and a redraw of a view not drawn yet, a busy iPad).
STALL = '''
import bpy, time
class SHARIT_OT_bench_stall(bpy.types.Operator):
    bl_idname = 'sharit.bench_stall'
    bl_label = 'Bench: hold Blender once on a release'
    def invoke(self, context, event):
        context.window_manager.modal_handler_add(self)
        return {'RUNNING_MODAL'}
    def modal(self, context, event):
        if event.type == 'LEFTMOUSE' and event.value == 'RELEASE':
            time.sleep(%f)
            return {'FINISHED', 'PASS_THROUGH'}
        return {'PASS_THROUGH'}
if not hasattr(bpy.types, 'SHARIT_OT_bench_stall'):
    bpy.utils.register_class(SHARIT_OT_bench_stall)
bpy.ops.sharit.bench_stall('INVOKE_DEFAULT')
'''


def test_a_double_tap_is_one_though_blender_is_held_between_its_taps(b):
    """Two taps 180 ms apart are a double tap by when the finger lifted (`UITouch.timestamp`),
    not by when each tap got handled: Blender held for 0.4 s by the first tap must not turn
    them into two single taps (TOUCH_DOUBLE_TAP: `view3d.touch_frame`)."""
    p = _free_point(b)
    _record(b)
    b.py(STALL % 0.4)
    b.double_tap(p)
    b.wait_until(lambda: "TOUCH_DOUBLE_TAP/PRESS" in _kinds(_events(b, settle=0.1)), timeout=4.0,
                 what="the double tap (got %r)" % _kinds(_events(b, settle=0.0)))


def test_row_finger_double_tap_view3d_select(b):
    _particle_edit(b)
    _double_tap_arrives(b, _free_point(b))


def test_row_finger_double_tap_view3d_paint(b):
    _sculpt(b)
    _double_tap_arrives(b, _free_point(b))


def test_row_finger_double_tap_image_uv(b):
    _double_tap_arrives(b, _image_editor(b, uv=True))


test_row_finger_double_tap_image_uv.style = "CLASSIC"


def test_row_finger_double_tap_image_view(b):
    _double_tap_arrives(b, _image_editor(b, uv=False))


test_row_finger_double_tap_image_view.style = "CLASSIC"


# ---------------------------------------------------------------------------- the hold

def test_row_finger_hold(b):
    """A finger held still: a left press at once, its release on lift, then a right press (the
    context menu, which opens)."""
    _record(b)
    b.long_press(_free_point(b), ms=900)
    kinds = _kinds(_events(b, settle=0.8))
    order = [k for k in kinds if k in ("LEFTMOUSE/PRESS", "LEFTMOUSE/RELEASE", "RIGHTMOUSE/PRESS")]
    assert order == ["LEFTMOUSE/PRESS", "LEFTMOUSE/RELEASE", "RIGHTMOUSE/PRESS"], kinds
    assert [v for v in b.views() if v.cls in b.POPUP_CLASSES], "no context menu opened"


def test_row_finger_hold_view3d_paint_pencil(b):
    """Where a click paints, once an Apple Pencil has touched in this run of the app a finger
    held still is a resting hand: no left press (it would paint), only the right press on lift
    (the context menu). The whole of it, with a stroke judged by what it leaves, is in
    `test_gpencil_strokes.py`."""
    _sculpt(b)
    p = _free_point(b)
    b.pencil_tap(p)
    time.sleep(2.0)  # (For 1.5 s after the Pencil lifts a resting hand is not even the menu.)
    _record(b)
    _clear(b)
    b.long_press(p, ms=900)
    kinds = _kinds(_events(b, settle=0.8))
    assert "RIGHTMOUSE/PRESS" in kinds, kinds
    assert not [k for k in kinds if k.startswith("LEFTMOUSE")], kinds


# ---------------------------------------------------------------------------- one-finger drags

def _drag_orbits(b):
    before = _rotation(b)
    _record(b)
    p = _free_point(b)
    b.drag(p, (p[0] + 120.0, p[1] + 40.0))
    events = _events(b)
    assert "TRACKPADPAN" in _types(events) and "LEFTMOUSE" not in _types(events), _kinds(events)
    # Every pan stays at the point the drag started (it keeps going to that region).
    pans = [e for e in events if e[0] == "TRACKPADPAN"]
    assert all(e[2:4] == pans[0][2:4] for e in pans), (pans[0], pans[-1])
    assert _near(b, pans[0], p, DRAG_SLACK), (pans[0], _px(b, p))
    after = _rotation(b)
    assert max(abs(a - c) for a, c in zip(after, before)) > 0.01, "the view did not orbit"


def test_row_finger_drag_view3d_object(b):
    _drag_orbits(b)


def test_row_finger_drag_view3d_select(b):
    _particle_edit(b)
    _drag_orbits(b)


def test_row_finger_drag_view3d_paint(b):
    _sculpt(b)
    _drag_orbits(b)


def _drag_only_moves_the_cursor(b, p):
    _record(b)
    b.drag(p, (p[0] + 120.0, p[1] + 40.0))
    events = _events(b)
    assert _types(events) == {"MOUSEMOVE"}, _kinds(events)


def test_row_finger_drag_image_uv(b):
    _drag_only_moves_the_cursor(b, _image_editor(b, uv=True))


test_row_finger_drag_image_uv.style = "CLASSIC"


def test_row_finger_drag_image_view(b):
    _drag_only_moves_the_cursor(b, _image_editor(b, uv=False))


test_row_finger_drag_image_view.style = "CLASSIC"


def test_row_finger_drag(b):
    """Anywhere else a finger drag is a left drag from where the finger landed, with a pan at
    every move (Scripting's Text editor, Blender's own)."""
    _workspace(b, "Scripting")
    p = _region_center(b, "TEXT_EDITOR")
    _record(b)
    b.drag(p, (p[0] + 40.0, p[1] + 120.0))
    events = _events(b)
    kinds = _kinds(events)
    assert "LEFTMOUSE/PRESS" in kinds and "TRACKPADPAN/NOTHING" in kinds, kinds
    assert kinds.index("LEFTMOUSE/PRESS") < kinds.index("TRACKPADPAN/NOTHING"), kinds
    assert [k for k in kinds if k.startswith("LEFTMOUSE")][-1] in (
        "LEFTMOUSE/RELEASE", "LEFTMOUSE/CLICK_DRAG", "LEFTMOUSE/CLICK"), kinds
    press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
    assert _near(b, press, p, DRAG_SLACK), (press, _px(b, p))
    assert not press[4], "a finger's press came as a tablet's"


def test_row_finger_flick_list(b):
    """A finger lifted fast over a Blender-drawn list (Desktop style's Outliner): the pans go on
    after the lift."""
    p = _region_center(b, "OUTLINER")
    _record(b)
    b.drag((p[0], p[1] + 40.0), (p[0], p[1] - 80.0), ms=90, end_hold_ms=0, settle=0.0)
    _clear(b)
    events = _events(b, settle=0.6)
    assert "TRACKPADPAN" in _types(events), "no pan after the lift: %r" % _kinds(events)
    # And a slow drag that rests before it lifts leaves none.
    b.tap(p)
    time.sleep(0.5)
    b.drag((p[0], p[1] + 40.0), (p[0], p[1] - 80.0), ms=700, end_hold_ms=400, settle=0.0)
    _clear(b)
    assert "TRACKPADPAN" not in _types(_events(b, settle=0.6))


test_row_finger_flick_list.style = "CLASSIC"


# ---------------------------------------------------------------------------- two fingers and more

def test_row_two_finger_drag(b):
    before = b.view3d()["location"]
    _record(b)
    p = _free_point(b)
    b.two_finger_drag(p, (p[0] + 100.0, p[1]))
    events = _events(b)
    assert "TRACKPADPAN" in _types(events) and "LEFTMOUSE" not in _types(events), _kinds(events)
    after = b.view3d()["location"]
    assert max(abs(a - c) for a, c in zip(after, before)) > 0.01, "the view did not pan"


def test_row_pinch(b):
    before = b.view3d()["distance"]
    _record(b)
    b.pinch(_free_point(b), 80, 220)
    events = _events(b)
    assert "TRACKPADZOOM" in _types(events) and "LEFTMOUSE" not in _types(events), _kinds(events)
    assert b.view3d()["distance"] < before, "the view did not zoom in"


def _finger_taps(b, count, p=None):
    p = p or _free_point(b)
    points = [(p[0] - 60.0 * i, p[1]) for i in range(count)]
    b.touch([(0, i + 1, "b", x, y) for i, (x, y) in enumerate(points)] +
            [(80, i + 1, "e", x, y) for i, (x, y) in enumerate(points)])


def test_row_two_finger_tap(b):
    _record(b)
    _finger_taps(b, 2)
    kinds = _kinds(_events(b))
    assert "TOUCH_TWO_FINGER_TAP/PRESS" in kinds and "LEFTMOUSE/PRESS" not in kinds, kinds


def test_row_three_finger_tap(b):
    _record(b)
    _finger_taps(b, 3)
    kinds = _kinds(_events(b))
    assert "TOUCH_THREE_FINGER_TAP/PRESS" in kinds and "LEFTMOUSE/PRESS" not in kinds, kinds


def test_row_four_finger_tap(b):
    _record(b)
    p = _free_point(b)
    _finger_taps(b, 4, p)
    kinds = _kinds(_events(b, settle=1.0))
    try:
        assert "TOUCH_FOUR_FINGER_TAP/PRESS" in kinds and "LEFTMOUSE/PRESS" not in kinds, kinds
    finally:
        # It filled the screen with the editor (Blender's keymap): the same tap puts it back.
        full = "result = bpy.context.window_manager.windows[0].screen.show_fullscreen"
        if b.py(full, window=False):
            _finger_taps(b, 4, p)
            b.wait_until(lambda: not b.py(full, window=False), what="the screen back from full")


# ---------------------------------------------------------------------------- the Pencil

def test_row_pencil_tap(b):
    _record(b)
    p = _free_point(b)
    b.pencil_tap(p)
    events = _events(b)
    assert _kinds(events)[-3:] == ["LEFTMOUSE/PRESS", "LEFTMOUSE/RELEASE", "LEFTMOUSE/CLICK"], _kinds(events)
    press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
    assert press[4], "the Pencil's click did not come as a tablet's"
    assert _near(b, press, p)


def test_row_pencil_drag(b):
    """The Pencil's drag is a left drag and never a pan, also where a finger orbits; in Sculpt
    Mode too (where a finger's tap does not even click)."""
    for sculpt in (False, True):
        if sculpt:
            _sculpt(b)
        _record(b)
        p = _free_point(b)
        b.pencil_path([p, (p[0] + 50.0, p[1]), (p[0] + 100.0, p[1])])
        events = _events(b)
        kinds = _kinds(events)
        assert "LEFTMOUSE/PRESS" in kinds and "TRACKPADPAN/NOTHING" not in kinds, kinds
        assert all(e[4] for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"), events[:4]
        press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
        assert _near(b, press, p, DRAG_SLACK), (press, _px(b, p))


# ---------------------------------------------------------------------------- while a tool runs

# ---------------------------------------------------------------------------- the Pencil's barrel
#
# The double tap on the Pencil's side and its squeeze, as the window's Pencil delegate hears
# them (`bench.py`: `pencil_double_tap`, `pencil_squeeze`; iPadOS's own setting for them made up
# by `pencil_setting`). The user's choice (11-30): with the pie system on (Touch and the SHARiT
# style) the squeeze opens the pie and the double tap goes back to the tool before; without it
# (Desktop) the double tap is Blender's right press, its context menu (`blender_default.py`:
# RIGHTMOUSE is `wm.call_menu` "VIEW3D_MT_object_context_menu" and the like, per editor).
# Apple's rule (UIPencilInteraction.h: "To perform the user's preferred tap action (as set in
# Settings), consult the preferredTapAction class property"; the same for
# `preferredSqueezeAction`): at `UIPencilPreferredActionIgnore` the gesture does nothing.

def _right_presses(events):
    return [e for e in events if e[0] == "RIGHTMOUSE" and e[1] == "PRESS"]


def _set(b, how):
    b.pencil_setting(how)


def _two_brushes_picked(b):
    """Sculpt Mode in Touch, Smooth and then Clay Strips picked in the pie: the tool before the
    current one is Smooth."""
    where = pie._scene(b, "TOUCH")
    pie._pick(b, where, "Smooth")
    pie._pick(b, where, "Clay Strips")
    return where


def test_row_pencil_barrel_double_tap(b):
    """Desktop (no pie system): the double tap is Blender's right click, the button down and up
    again (until 12-03 it stayed down)."""
    _set(b, "act")
    try:
        _record(b)
        # (The right press is kept from Blender here: its context menu would take the release.)
        b.py("bpy.app.driver_namespace['sharit_events_keep'] = ['RIGHTMOUSE']", window=False)
        _clear(b)
        assert not b.pencil_double_tap(), "a pie system took the double tap in Desktop"
        events = _events(b)
        assert len(_right_presses(events)) == 1, _kinds(events)
        assert [e[1] for e in events if e[0] == "RIGHTMOUSE"][:2] == ["PRESS", "RELEASE"], (
            _kinds(events))
    finally:
        _set(b, "system")


test_row_pencil_barrel_double_tap.style = "CLASSIC"


def test_row_pencil_barrel_double_tap_pie(b):
    """Touch (the pie system is on): the double tap brings the tool before back and sends
    Blender no right press."""
    _set(b, "act")
    try:
        _two_brushes_picked(b)
        _record(b)
        _clear(b)
        assert b.pencil_double_tap(), "the pie system did not take the double tap"
        b.wait_until(lambda: b.py(pie.BRUSH) == "Smooth", what="the tool before, Smooth")
        assert not _right_presses(_events(b)), _kinds(_events(b))
    finally:
        _set(b, "system")


def test_row_pencil_barrel_double_tap_ignored(b):
    """iPadOS's setting at Ignore, in Touch: the double tap changes no tool and sends no
    right press."""
    _two_brushes_picked(b)
    _set(b, "ignore")
    try:
        _record(b)
        _clear(b)
        b.pencil_double_tap()
        time.sleep(0.6)
        assert b.py(pie.BRUSH) == "Clay Strips", b.py(pie.BRUSH)
        assert not _right_presses(_events(b)), _kinds(_events(b))
    finally:
        _set(b, "system")


def test_the_barrel_double_tap_set_to_ignore_is_nothing_in_desktop_too(b):
    """iPadOS's setting at Ignore, without a pie system: no right press either."""
    _set(b, "ignore")
    try:
        _record(b)
        _clear(b)
        b.pencil_double_tap()
        assert not _right_presses(_events(b)), _kinds(_events(b))
    finally:
        _set(b, "system")


test_the_barrel_double_tap_set_to_ignore_is_nothing_in_desktop_too.style = "CLASSIC"


def test_row_pencil_squeeze_pie(b):
    """Touch, Sculpt Mode: the squeeze opens the pie where the Pencil hovers."""
    _set(b, "act")
    try:
        where = pie._scene(b, "TOUCH")
        pie._open_by_squeeze(b, where)
    finally:
        _set(b, "system")


def test_row_pencil_squeeze_ignored(b):
    """iPadOS's setting at Ignore: the squeeze opens no pie."""
    where = pie._scene(b, "TOUCH")
    _set(b, "ignore")
    try:
        b.pencil_squeeze(where, phases=(0, 2))
        time.sleep(0.6)
        assert pie._pie(b) is None, "the pie opened though the Pencil is set to Ignore"
    finally:
        _set(b, "system")


def test_a_squeeze_is_nothing_without_a_pie_system(b):
    """Desktop: no row answers the squeeze, nothing takes it, no event reaches Blender."""
    _set(b, "act")
    try:
        _record(b)
        _clear(b)
        assert b.pencil_squeeze(_free_point(b), phases=(0, 2)) == [False, False]
        assert pie._pie(b) is None
        assert not [k for k in _kinds(_events(b)) if "MOUSEMOVE" not in k], _kinds(_events(b))
    finally:
        _set(b, "system")


test_a_squeeze_is_nothing_without_a_pie_system.style = "CLASSIC"


def _tool(b, start):
    """The tool, then the events' writer (the newest modal operator sees the events first and
    passes them on to the tool)."""
    import test_running_tools as tools
    getattr(tools, start)(b)
    _record(b)
    return tools


def _still_runs(b, tools):
    assert b.py(tools.MODAL), "the touch ended the tool"


def test_row_tool_drag(b):
    """A drag while a value tool runs (Bevel): the cursor moves by the drag's own travel from
    where it was, nothing is pressed, nothing pans; finger and Pencil alike."""
    tools = _tool(b, "bevel")
    p = _free_point(b)
    # A first drag, so that the cursor's place before the measured ones is known.
    b.drag(p, (p[0] + 30.0, p[1]))
    for drag in (lambda: b.drag(p, (p[0] + 90.0, p[1] - 40.0)),
                 lambda: b.pencil_path([p, (p[0] + 45.0, p[1] - 20.0), (p[0] + 90.0, p[1] - 40.0)])):
        before = _events(b)
        drag()
        events = _events(b)[len(before):]
        assert _types(events) == {"MOUSEMOVE"}, _kinds(events)
        # The whole travel, from where the cursor was before the touch: the first 10 points,
        # before UIKit knows the drag, count too.
        was = before[-1]
        dx, dy = events[-1][2] - was[2], events[-1][3] - was[3]
        assert abs(dx - 90.0 * b.scale) <= DRAG_SLACK, (dx, dy)
        assert abs(dy - 40.0 * b.scale) <= DRAG_SLACK, (dx, dy)
        assert not _near(b, events[0], p, 60.0), "the cursor jumped to the touch: %r" % (events[0],)
        _still_runs(b, tools)


def test_row_tool_tap(b):
    """A tap while a value tool runs is nothing: no event at all, by finger or Pencil."""
    tools = _tool(b, "bevel")
    p = _free_point(b)
    b.tap(p)
    b.pencil_tap(p)
    assert _events(b) == [], _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_finger_down(b):
    """A finger landing while a tool runs does not move the cursor (a held finger shows it:
    it lands, rests and lifts, and nothing is sent)."""
    tools = _tool(b, "bevel")
    b.touch([(0, 1, "b") + _free_point(b), (250, 1, "e") + _free_point(b)])
    assert _events(b) == [], _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_double_tap(b):
    tools = _tool(b, "bevel")
    b.double_tap(_free_point(b))
    assert _events(b) == [], _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_hold(b):
    tools = _tool(b, "bevel")
    b.long_press(_free_point(b), ms=900)
    assert _events(b, settle=0.8) == [], _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_two_finger_tap(b):
    """A two-finger tap while a tool runs is Esc: the tool ends, and it is not undo."""
    tools = _tool(b, "bevel")
    _finger_taps(b, 2)
    kinds = _kinds(_events(b))
    assert "ESC/PRESS" in kinds and "TOUCH_TWO_FINGER_TAP/PRESS" not in kinds, kinds
    b.wait_until(lambda: not b.py(tools.MODAL), what="the tool ending")


def test_row_tool_point_tap(b):
    """A tap while a pointing tool runs (Loop Cut) moves the cursor to the tap; no press."""
    tools = _tool(b, "loop_cut")
    p = _free_point(b)
    b.tap(p)
    events = _events(b)
    assert _types(events) == {"MOUSEMOVE"}, _kinds(events)
    assert _near(b, events[-1], p), (events[-1], _px(b, p))
    _still_runs(b, tools)


def test_row_tool_point_drag(b):
    """A drag while a pointing tool runs: the cursor follows the touch; no press, no pan."""
    tools = _tool(b, "loop_cut")
    p = _free_point(b)
    b.drag(p, (p[0] + 90.0, p[1]))
    events = _events(b)
    assert _types(events) == {"MOUSEMOVE"}, _kinds(events)
    assert _near(b, events[-1], (p[0] + 90.0, p[1])), (events[-1], _px(b, (p[0] + 90.0, p[1])))
    _still_runs(b, tools)


def test_row_tool_point_double_tap(b):
    """A second tap is a tap like the first: the cursor, no TOUCH_DOUBLE_TAP."""
    tools = _tool(b, "loop_cut")
    b.double_tap(_free_point(b))
    assert _types(_events(b)) == {"MOUSEMOVE"}, _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_point_hold(b):
    tools = _tool(b, "loop_cut")
    b.long_press(_free_point(b), ms=900)
    assert "LEFTMOUSE" not in _types(_events(b, settle=0.8)) and \
        "RIGHTMOUSE" not in _types(_events(b)), _kinds(_events(b))
    _still_runs(b, tools)


def test_row_tool_point_two_finger_tap(b):
    tools = _tool(b, "loop_cut")
    _finger_taps(b, 2)
    assert "ESC/PRESS" in _kinds(_events(b))
    b.wait_until(lambda: not b.py(tools.MODAL), what="the tool ending")


# ---------------------------------------------------------------------------- every row

# ---------------------------------------------------------------------------- working with fingers
#
# (-=S=- decision 44) Preferences > Input > Work with: Fingers, in the Touch interface. Where a
# click paints, one finger is Blender's left button; what its stroke then does in each mode, read
# from Blender's keymap, is in `test_work_with.py`.

def _fingers_sculpt(b):
    b.work_with("FINGERS")
    _sculpt(b)


def test_row_finger_tap_view3d_paint_fingers(b):
    """Working with fingers, where a click sculpts a finger tap is Blender's left press there (a
    dab), as a mouse's."""
    _fingers_sculpt(b)
    _record(b)
    p = _free_point(b)
    b.tap(p)
    events = _events(b)
    presses = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"]
    assert presses, _kinds(events)
    assert _near(b, presses[0], p), (presses[0], _px(b, p))
    assert not presses[0][4], "a finger's press came as a tablet's"


def test_row_finger_hold_view3d_paint_fingers(b):
    """Working with fingers, where a click sculpts a finger held still is the context menu alone:
    the right press, and no left press (a stroke is the drag, at once)."""
    _fingers_sculpt(b)
    _record(b)
    b.long_press(_free_point(b), ms=900)
    kinds = _kinds(_events(b, settle=0.8))
    assert "RIGHTMOUSE/PRESS" in kinds, kinds
    assert not [k for k in kinds if k.startswith("LEFTMOUSE")], kinds


def test_row_finger_drag_view3d_paint_fingers(b):
    """Working with fingers, where a click sculpts a finger drag is Blender's left drag from where
    the finger landed (a stroke), and the view does not turn."""
    _fingers_sculpt(b)
    before = _rotation(b)
    _record(b)
    p = _free_point(b)
    b.drag(p, (p[0] + 120.0, p[1] + 40.0))
    events = _events(b)
    kinds = _kinds(events)
    assert "LEFTMOUSE/PRESS" in kinds and "TRACKPADPAN" not in _types(events), kinds
    press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
    assert _near(b, press, p, DRAG_SLACK), (press, _px(b, p))
    assert not press[4], "a finger's press came as a tablet's"
    after = _rotation(b)
    assert max(abs(a - c) for a, c in zip(after, before)) < 1e-4, "the view turned"


def _left_drag_from(b, p):
    """A finger drag from \a p is Blender's left drag from where it landed, and the view does not
    turn. (The tool's modal operator takes the release: it is not seen here.)"""
    before = _rotation(b)
    _record(b)
    b.drag(p, (p[0] + 120.0, p[1] + 40.0))
    events = _events(b)
    kinds = _kinds(events)
    assert "LEFTMOUSE/PRESS" in kinds, kinds
    assert "TRACKPADPAN" not in _types(events), kinds
    press = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"][0]
    assert _near(b, press, p, DRAG_SLACK), (press, _px(b, p))
    assert not press[4], "a finger's press came as a tablet's"
    after = _rotation(b)
    assert max(abs(a - c) for a, c in zip(after, before)) < 1e-4, "the view turned"


def _context_menu_alone(b):
    _record(b)
    b.long_press(_free_point(b), ms=900)
    kinds = _kinds(_events(b, settle=0.8))
    assert "RIGHTMOUSE/PRESS" in kinds, kinds
    assert not [k for k in kinds if k.startswith("LEFTMOUSE")], kinds


def test_row_finger_drag_view3d_object_fingers(b):
    """Working with fingers, in Object Mode a finger drag is Blender's left drag (the active
    tool's: what it runs is in `test_work_with_objects.py`)."""
    b.work_with("FINGERS")
    _left_drag_from(b, _free_point(b))


def test_row_finger_drag_view3d_select_fingers(b):
    """Working with fingers, in Particle Edit a finger drag is Blender's left drag (the brush's)."""
    b.work_with("FINGERS")
    _particle_edit(b)
    _left_drag_from(b, _free_point(b))


def test_row_finger_hold_view3d_object_fingers(b):
    """Working with fingers, in Object Mode a finger held still is the context menu alone (no left
    press: the drag is the left drag at once), and the menu opens."""
    b.work_with("FINGERS")
    _context_menu_alone(b)
    assert [v for v in b.views() if v.cls in b.POPUP_CLASSES], "no context menu opened"


def test_row_finger_hold_view3d_select_fingers(b):
    """Working with fingers, in Particle Edit a finger held still is the right press alone."""
    b.work_with("FINGERS")
    _particle_edit(b)
    _context_menu_alone(b)


# ---------------------------------------------------------------------------- the navigation gizmo
#
# (-=S=- editors, 12-09) Within a handle's touch area (44 points across) a finger does what a click
# does, in both modes: `test_gizmo_finger.py` presses each button.

def _beside_a_navigate_button(b):
    import test_gizmo_finger as gizmo
    return gizmo._beside(gizmo._handles(b)["VIEW3D_OT_view_persportho"])


def test_row_finger_tap_view3d_navigate(b):
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        p = _beside_a_navigate_button(b)
        _record(b)
        b.tap(p)
        events = _events(b)
        presses = [e for e in events if e[0] == "LEFTMOUSE" and e[1] == "PRESS"]
        assert presses and _near(b, presses[0], p), (how, _kinds(events))
        b.tap(p)  # (Back.)
        time.sleep(0.5)


def test_row_finger_drag_view3d_navigate(b):
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        p = _beside_a_navigate_button(b)
        _record(b)
        b.drag(p, (p[0], p[1] + 60.0))
        events = _events(b)
        kinds = _kinds(events)
        assert "LEFTMOUSE/PRESS" in kinds and "TRACKPADPAN" not in _types(events), (how, kinds)


def test_row_finger_hold_view3d_navigate(b):
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        _record(b)
        b.long_press(_beside_a_navigate_button(b), ms=900)
        kinds = _kinds(_events(b, settle=0.8))
        # Nothing of its own: no right press (the lift is the tap's one left click).
        assert not [k for k in kinds if k.startswith("RIGHTMOUSE")], (how, kinds)
        assert kinds.count("LEFTMOUSE/PRESS") <= 1, (how, kinds)


def test_every_row_of_the_table_has_a_test(b):
    here = os.path.dirname(os.path.abspath(__file__))
    source = os.path.normpath(os.path.join(
        here, "..", "..", "..", "..", "source", "blender", "windowmanager", "intern",
        "wm_ios_input_table.cc"))
    with open(source) as f:
        rows = re.findall(r'^\s*\{"(\w+)",\s*(?:GHOST_kIOSPointer\w+|ANY_POINTER),', f.read(), re.M)
    assert len(rows) > 20, "the table's rows were not found in %s" % source
    assert len(set(rows)) == len(rows), "two rows share an id"
    # The canvases' rows have their tests beside the canvases' other touches, the running tools'
    # two-finger rows beside those tools' other checks.
    canvas = set()
    for name in ("test_canvas_touches.py", "test_two_fingers_in_tools.py"):
        with open(os.path.join(here, name)) as f:
            canvas |= set(re.findall(r"^def (test_row_\w+)\(", f.read(), re.M))
    missing = [r for r in rows if ("test_row_" + r) not in globals() and
               ("test_row_" + r) not in canvas and r not in NOT_REACHED]
    assert not missing, "rows with neither a test nor a reason: %r" % missing
    stale = [r for r in NOT_REACHED if r not in rows] + [
        n[9:] for n in list(globals()) + sorted(canvas)
        if n.startswith("test_row_") and n[9:] not in rows]
    assert not stale, "tests or reasons for rows the table no longer has: %r" % stale


test_every_row_of_the_table_has_a_test.keep_state = True

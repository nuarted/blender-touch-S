# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Video Sequencer's canvases under a finger and the Pencil (F4 step 3, piece f): the
timeline, the preview and the channels.

Blender's rule, from its tools (`space_toolsystem_toolbar.py`, 'SEQUENCER' and 'PREVIEW') and
their keymaps (`blender_default.py`):
- Timeline, Select Box (`km_sequencer_tool_generic_select_box`, 8861): its tweak takes a strip
  under the press and moves it (`transform.seq_slide`); elsewhere the drag draws a box. So a
  finger on a strip moves it (row `canvas_finger_drag_item`), a finger elsewhere moves the view
  (row `canvas_finger_drag_empty`), the Pencil's drag is Blender's.
- Timeline, Blade (`km_sequencer_tool_blade`, 8987: `sequencer.split` on a click): the Pencil
  cuts; a finger moves the view and its tap cuts nothing (rows `canvas_finger_drag_paint`,
  `canvas_finger_tap_paint`; decision 32, the master 12-03). The manual,
  `video_editing/edit/montage/editing.rst`, "Split": "splits the selected strips in two".
- Preview, Tweak (`km_sequencer_preview_tool_generic_select`, 8911): `sequencer.select` on the
  press and the drag moves the strip's image: a finger on the image moves it, beside it moves the
  view.
- Preview, Move (`km_sequencer_preview_tool_move`, 9062: `transform.translate` on a drag
  anywhere): the Pencil moves the strip; a finger moves the view.
- Channels: a list (row `canvas_finger_drag_list`).
Each test acts by touch and reads the result from Blender.
"""

import time

import test_input_table as rows

# The Sequencer's native canvases are on in Touch (`seq_native_on`, `sharit_seq_canvas.mm`; the
# user, 12-05: "Keep it on". The switch `sharit_seq_` is gone).
CANVASES = ("import _sharit_frame\nresult = []\n"
            "for a in bpy.context.screen.areas:\n"
            "    if a.type == 'SEQUENCE_EDITOR':\n"
            "        for r in a.regions:\n"
            "            if r.type in ('WINDOW', 'PREVIEW', 'CHANNELS') and r.width > 8 and r.height > 8:\n"
            "                result.append(_sharit_frame.canvas_state(r.as_pointer()))")


# The startup file has no Video Editing workspace: the Animation workspace's Dope Sheet becomes
# the timeline and its 3D View the preview (`_video_editing`). Its sequencer scene is the scene,
# with one color strip, "A", on channel 2 from frame 10 for 30 frames, nothing selected; its
# image a third of the frame, in the middle.
STRIPS = (
    "ws = bpy.data.workspaces['Animation']\n"
    "sc = bpy.data.scenes[0]\n"
    "ws.sequencer_scene = sc\n"
    "ed = sc.sequence_editor_create()\n"
    "for s in list(ed.strips):\n"
    "    ed.strips.remove(s)\n"
    "s = ed.strips.new_effect(name='A', type='COLOR', channel=2, frame_start=10, length=30)\n"
    "s.color = (0.9, 0.3, 0.2)\n"
    "s.transform.scale_x = s.transform.scale_y = 0.33\n"
    "s.select = False\n"
    "sc.frame_current = 25\n"
    "bpy.ops.ed.undo_push(message='strips')\n")
TURN = ("def turn(types, view_type):\n"
        "    a = max([a for a in bpy.context.screen.areas if a.type in types],"
        " key=lambda a: a.width * a.height)\n"
        "    a.type = 'SEQUENCE_EDITOR'\n"
        "    a.spaces.active.view_type = view_type\n"
        "turn(('DOPESHEET_EDITOR',), 'SEQUENCER')\n"
        "turn(('VIEW_3D',), 'PREVIEW')\n")
SC = "sc = bpy.data.workspaces['Animation'].sequencer_scene\n"
STRIP = SC + "s = sc.sequence_editor.strips['A']\n"
NAMES = SC + "result = sorted(s.name for s in sc.sequence_editor.strips)"
START = STRIP + "result = s.frame_start"
SELECTED = SC + "result = sorted(s.name for s in sc.sequence_editor.strips if s.select)"
OFFSET = STRIP + "result = [round(s.transform.offset_x, 1), round(s.transform.offset_y, 1)]"
DESELECT = (SC + "for s in sc.sequence_editor.strips:\n    s.select = False\n"
            "bpy.ops.ed.undo_push(message='none selected')")

AREA = ("a = max([a for a in bpy.context.screen.areas if a.type == 'SEQUENCE_EDITOR'"
        " and a.spaces.active.view_type == %r], key=lambda a: a.width * a.height)\n"
        "r = [r for r in a.regions if r.type == %r][0]\n")
TIMELINE = ("SEQUENCER", "WINDOW")
PREVIEW = ("PREVIEW", "PREVIEW")
VIEW = ("result = [round(v, 3) for v in"
        " r.view2d.region_to_view(0.0, 0.0) + r.view2d.region_to_view(r.width, r.height)]")


def _in(where, code):
    return (AREA % where) + "with bpy.context.temp_override(area=a, region=r):\n    " + code


def _view(b, where):
    return b.py((AREA % where) + VIEW)


def _point(b, where, x, y):
    """The screen point of a place of the region's view."""
    px, py = b.py((AREA % where) +
                  "p = r.view2d.view_to_region(%f, %f, clip=False)\n"
                  "result = [r.x + p[0], r.y + p[1]]" % (x, y))
    return b.region_point(px, py)


def _moved(a, c, by=0.5):
    return max(abs(x - y) for x, y in zip(a, c)) > by


def _tool(b, where, idname):
    b.py(_in(where, "bpy.ops.wm.tool_set_by_id(name=%r, space_type='SEQUENCE_EDITOR')" % idname))
    time.sleep(0.4)


def _video_editing(b):
    """The strip made, the Animation workspace shown with its Dope Sheet a timeline and its 3D
    View a preview, the timeline framing all of it."""
    b.py(STRIPS)
    rows._workspace(b, "Animation")
    b.py(TURN)
    b.wait_until(lambda: b.py(CANVASES) == ["shown"] * 3,
                 what="the timeline, its channels and the preview drawn natively (%r)" % b.py(CANVASES))
    b.py(_in(TIMELINE, "bpy.ops.sequencer.view_all()"))
    time.sleep(0.6)
    b.views()


def _strip_middle(b):
    """The middle of strip A in the timeline (frame 25, channel 2's middle)."""
    return _point(b, TIMELINE, 25.0, 2.5)


def _beside_the_strip(b):
    """Empty timeline: channel 5 at frame 25."""
    return _point(b, TIMELINE, 25.0, 5.5)


def test_fingers_and_pencil_in_the_sequencer_timeline(b):
    """Select Box (Blender's default timeline tool): the Pencil from empty space across strip A
    draws Blender's box, which selects it; a finger on the strip moves it in time and the view
    stays; a finger beside it moves the view and moves no strip."""
    _video_editing(b)
    _tool(b, TIMELINE, "builtin.select_box")
    strip, beside = _strip_middle(b), _beside_the_strip(b)
    view = _view(b, TIMELINE)
    b.pencil_path([(strip[0] - 60.0, beside[1]), (strip[0], strip[1]),
                   (strip[0] + 40.0, strip[1] + 10.0)])
    b.wait_until(lambda: b.py(SELECTED) == ["A"], what="the Pencil's box selecting strip A")
    assert not _moved(_view(b, TIMELINE), view), "the Pencil's box moved the view"
    start = b.py(START)
    view = _view(b, TIMELINE)
    b.drag(strip, (strip[0] + 90.0, strip[1]))
    b.wait_until(lambda: b.py(START) != start, what="the finger moving strip A in time")
    assert not _moved(_view(b, TIMELINE), view), "the finger's drag on the strip moved the view"
    b.py(DESELECT)
    start = b.py(START)
    view = _view(b, TIMELINE)
    beside = _beside_the_strip(b)
    b.drag(beside, (beside[0] - 90.0, beside[1] + 30.0))
    b.wait_until(lambda: _moved(_view(b, TIMELINE), view),
                 what="the finger's drag beside the strip moving the view")
    assert b.py(START) == start, "the finger's drag beside the strip moved it"
    assert b.py(SELECTED) == [], "the finger's drag beside the strip drew a box"


def test_blade_cuts_with_the_pencil_and_a_finger_moves_the_view(b):
    """Blade: a finger's tap on strip A cuts nothing and its drag moves the view; the Pencil's tap
    on the strip cuts it in two (`sequencer.split` on a click, `use_cursor_position`)."""
    _video_editing(b)
    _tool(b, TIMELINE, "builtin.blade")
    strip = _strip_middle(b)
    b.tap(strip)
    time.sleep(0.8)
    assert b.py(NAMES) == ["A"], "a finger's tap cut the strip (%r)" % b.py(NAMES)
    view = _view(b, TIMELINE)
    b.drag(strip, (strip[0] - 90.0, strip[1] + 20.0))
    b.wait_until(lambda: _moved(_view(b, TIMELINE), view),
                 what="the finger's drag moving the view with Blade on")
    assert b.py(NAMES) == ["A"], "the finger's drag cut the strip (%r)" % b.py(NAMES)
    strip = _strip_middle(b)
    b.pencil_tap(strip)
    b.wait_until(lambda: len(b.py(NAMES)) == 2,
                 what="the Pencil's tap cutting strip A in two (%r)" % b.py(NAMES))


def test_fingers_and_pencil_in_the_sequencer_preview(b):
    """Preview, Tweak: a finger on the strip's image moves it (its offset) and the view stays; a
    finger beside the image moves the view. Move: a finger on the image (away from its gizmo)
    moves the view, not the strip; the Pencil's drag moves the strip; a finger on Move's gizmo (the
    strip's middle) moves the strip, as Blender's gizmo does."""
    _video_editing(b)
    b.py(_in(PREVIEW, "bpy.ops.sequencer.view_all_preview()"))
    time.sleep(0.6)
    _tool(b, PREVIEW, "builtin.select")
    w, h = b.py(SC + "result = [sc.render.resolution_x, sc.render.resolution_y]")
    image = _point(b, PREVIEW, 0.0, 0.0)
    beside = _point(b, PREVIEW, w * 0.4, h * 0.4)
    offset, view = b.py(OFFSET), _view(b, PREVIEW)
    b.drag(image, (image[0] + 60.0, image[1] + 30.0))
    b.wait_until(lambda: b.py(OFFSET) != offset, what="the finger moving the strip's image")
    assert not _moved(_view(b, PREVIEW), view, 1.0), "the finger's drag on the image moved the view"
    offset, view = b.py(OFFSET), _view(b, PREVIEW)
    b.drag(beside, (beside[0] - 60.0, beside[1] - 40.0))
    b.wait_until(lambda: _moved(_view(b, PREVIEW), view, 1.0),
                 what="the finger's drag beside the image moving the view")
    assert b.py(OFFSET) == offset, "the finger's drag beside the image moved the strip"
    _tool(b, PREVIEW, "builtin.move")
    b.py(STRIP + "s.select = True\nsc.sequence_editor.active_strip = s\n"
         "bpy.ops.ed.undo_push(message='A selected')")
    time.sleep(0.4)
    # On the image, away from its middle (Move's gizmo, `SEQUENCER_GGT_gizmo2d_translate`).
    offset, view = b.py(OFFSET), _view(b, PREVIEW)
    image = _point(b, PREVIEW, offset[0] + w * 0.12, offset[1] + h * 0.1)
    b.drag(image, (image[0] + 60.0, image[1]))
    b.wait_until(lambda: _moved(_view(b, PREVIEW), view, 1.0),
                 what="the finger's drag moving the view with Move on")
    assert b.py(OFFSET) == offset, "the finger's drag moved the strip with Move on"
    image = _point(b, PREVIEW, offset[0] + w * 0.12, offset[1] + h * 0.1)
    b.pencil_path([image, (image[0] + 40.0, image[1]), (image[0] + 80.0, image[1])])
    b.wait_until(lambda: b.py(OFFSET) != offset, what="the Pencil's drag moving the strip with Move")
    # Move's gizmo is an item: a finger on it moves the strip, as a click and drag on it does.
    offset, view = b.py(OFFSET), _view(b, PREVIEW)
    gizmo = _point(b, PREVIEW, offset[0], offset[1])
    b.drag(gizmo, (gizmo[0] + 60.0, gizmo[1]))
    b.wait_until(lambda: b.py(OFFSET) != offset, what="the finger moving the strip by Move's gizmo")
    assert not _moved(_view(b, PREVIEW), view, 1.0), "the finger's drag on the gizmo moved the view"


def test_the_sequencer_channels_are_a_list(b):
    """The channels beside the timeline: a finger's drag there moves the timeline's view (the list
    scrolls with it) and changes no strip."""
    _video_editing(b)
    start = b.py(START)
    view = _view(b, TIMELINE)
    c = rows._region_center(b, "SEQUENCE_EDITOR", "CHANNELS", native=True)
    b.drag(c, (c[0], c[1] + 80.0))
    b.wait_until(lambda: _moved(_view(b, TIMELINE), view),
                 what="the finger's drag in the channels moving the view")
    assert b.py(START) == start, "the drag in the channels moved a strip"


UNDO_STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"


def _steps_after(b, steps):
    """The undo steps made since `steps` was read (the test's stack stays well under Blender's
    limit of 32, so it only grows)."""
    after = b.py(UNDO_STEPS)
    assert after[:len(steps)] == steps, (steps[-3:], after[-3:])
    return after[len(steps):]


def test_a_tap_and_a_double_tap_on_a_strip_are_blenders_clicks(b):
    """Select Box: a finger's tap on strip A is Blender's click there (`sequencer.select`): A
    selected, one undo step. A double tap is Blender's click and double click, as a mouse's: the
    timeline's keymap has no double click, so Blender tries it as a press (`wm_event_system.cc`,
    "The underlying event is a press, so try and handle this"), which selects again: two steps,
    as a mouse double click makes. In the preview,
    with Tweak, a tap on the strip's image is Blender's click too: one step. F1 step 2's first
    part."""
    _video_editing(b)
    _tool(b, TIMELINE, "builtin.select_box")
    b.py(DESELECT)
    steps = b.py(UNDO_STEPS)
    b.tap(_strip_middle(b))
    b.wait_until(lambda: b.py(SELECTED) == ["A"], what="the tap selecting strip A")
    time.sleep(0.5)
    assert len(_steps_after(b, steps)) == 1, _steps_after(b, steps)
    b.py(DESELECT)
    time.sleep(0.5)
    steps = b.py(UNDO_STEPS)
    b.double_tap(_strip_middle(b))
    b.wait_until(lambda: b.py(SELECTED) == ["A"], what="the double tap selecting strip A")
    time.sleep(0.8)
    assert _steps_after(b, steps) == ["Select", "Select"], _steps_after(b, steps)
    b.py(_in(PREVIEW, "bpy.ops.sequencer.view_all_preview()"))
    _tool(b, PREVIEW, "builtin.select")
    b.py(DESELECT)
    time.sleep(0.5)
    steps = b.py(UNDO_STEPS)
    b.tap(_point(b, PREVIEW, 0.0, 0.0))
    b.wait_until(lambda: b.py(SELECTED) == ["A"], what="the tap on the image selecting strip A")
    time.sleep(0.5)
    assert len(_steps_after(b, steps)) == 1, _steps_after(b, steps)

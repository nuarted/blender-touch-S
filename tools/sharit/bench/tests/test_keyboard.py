# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A hardware keyboard works as in desktop Blender, in both interface styles (editors, 12-08).

The user, 12-08: "I want to do keyboard support as soon as possible." Before this, no key of a
hardware keyboard reached Blender outside a text field (`GHOST_SystemIOS::handleKeyEvent` was a
stub; GitHub issue 3, a Grease Pencil tester).

How the keys go (GHOST_SystemIOS.mm, "Hardware Keyboard"; GHOST_WindowIOS.mm, "Whose Keys"):
UIKit gives a key's presses to the responder holding the keyboard and up its chain; Blender's
window gives the presses no native responder took to Blender as its key events (the key, its
text, the modifiers, the repeat of a held key). Blender sends them, as on a desktop, to the editor
under its cursor: where the last touch (or the pointer) was.

How the bench presses keys (`bench.key()`, `sharit_dev_bench.mm`, `GHOST_iosBenchKey`): an iPad
app on the Mac gets its keys from AppKit, and neither UIKit's own HID path (`_enqueueHIDEvent:`
types nothing there) nor AppKit's events (the app ends) can be made inside the app. So the app
does with each key what UIKit does: a text field holding the keyboard types the key's text; any
other key goes to the method of Blender's window that UIKit's presses reach. The text is a US
layout's, given by the bench as the system would.

The keys and what they do are Blender's (`blender_default.py`): G, X, a number and Return
(`_template_items_transform_actions`, the transform's number entry); Shift-A
(`km_object_mode`, VIEW3D_MT_add); Tab (`object.mode_set` toggle); Numpad 1 / 3 / 7
(`km_view3d`, `view3d.view_axis`); Ctrl-Z, Shift-Ctrl-Z (`km_screen`, `ed.undo` / `ed.redo`); the
arrows (`km_frames`: `screen.frame_offset` with `repeat`, `screen.keyframe_jump`). The Grease
Pencil keys a 2D animator reaches for first are those of `km_grease_pencil_paint_mode` and
`km_grease_pencil_brush_stroke`, as the manual gives them (Grease Pencil > Animation > Tools:
Insert Blank Keyframe, Shift-I).
"""

import math
import time

OBJECT = "o = bpy.data.objects['Cube']\n"
LOCATION = OBJECT + "result = [round(v, 4) for v in o.location]\n"
MODE = "result = bpy.context.view_layer.objects.active.mode\n"
FRAME = "result = bpy.context.scene.frame_current\n"
# Blender's view rotations (`view3d.view_axis`, `ED_view3d_quat_from_axis`), w x y z.
FRONT = (math.sqrt(0.5), math.sqrt(0.5), 0.0, 0.0)
RIGHT = (0.5, 0.5, 0.5, 0.5)
TOP = (1.0, 0.0, 0.0, 0.0)
# The largest 3D view's space, and the largest area of a type, by its `ui_type`.
VIEW3D_SPACE = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),"
                " key=lambda a: a.width * a.height)\n_s = _a.spaces.active\n")
AREA = ("_a = max([a for a in bpy.context.window.screen.areas if a.ui_type == %r],"
        " key=lambda a: a.width * a.height)\n_s = _a.spaces.active\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n")


def _same_rotation(q, want, eps=1e-3):
    """Equal as rotations (q and -q are one rotation)."""
    return (all(abs(a - b) < eps for a, b in zip(q, want)) or
            all(abs(a + b) < eps for a, b in zip(q, want)))


def _touch_the_view(b):
    """A tap on the Cube: Blender's cursor (and so its keys) in the 3D view, the Cube selected and
    active."""
    b.tap(b.world_point((0.0, 0.0, 0.0)), settle=0.4)
    assert b.py(OBJECT + "result = o.select_get() and bpy.context.view_layer.objects.active == o")


def _move_by_keys(b):
    """G X 2 Return: the Cube moves 2 along X (Blender's transform, its number entry)."""
    before = b.py(LOCATION)
    took = b.key("g") + b.key("x") + b.key("2") + b.key("RETURN", settle=0.5)
    # The presses, (press, release) pairs' first: a release is Blender's only while it holds the
    # key, and the app losing activation lets go of every held key at once (on the Mac bench,
    # another copy's app starting can do that between a press and its release, 12-09).
    assert all(took[0::2]), "Blender did not take every press: %r" % took
    b.wait_until(lambda: b.py(LOCATION) == [round(before[0] + 2.0, 4)] + before[1:],
                 timeout=4.0, what="the Cube moved 2 along X (it is at %r)" % b.py(LOCATION))
    assert b.py("result = bpy.context.window.modal_operators[:] == [] if "
                "hasattr(bpy.context.window, 'modal_operators') else True"), \
        "the transform is still running after Return"


def _tab_toggles_edit_mode(b):
    assert b.py(MODE) == 'OBJECT'
    b.key("TAB", settle=0.6)
    b.wait_until(lambda: b.py(MODE) == 'EDIT', timeout=4.0, what="Edit Mode after Tab")
    b.key("TAB", settle=0.6)
    b.wait_until(lambda: b.py(MODE) == 'OBJECT', timeout=4.0, what="Object Mode after Tab")


def test_g_x_2_return_moves_the_cube_and_ctrl_z_undoes_it_in_touch(b):
    _touch_the_view(b)
    b.py("bpy.ops.ed.undo_push(message='before the keys')\nresult = 1\n")
    _move_by_keys(b)
    b.key("z", ctrl=True, settle=0.6)
    b.wait_until(lambda: b.py(LOCATION) == [0.0, 0.0, 0.0], timeout=4.0,
                 what="Ctrl-Z undid the move (the Cube is at %r)" % b.py(LOCATION))
    b.key("z", ctrl=True, shift=True, settle=0.6)
    b.wait_until(lambda: b.py(LOCATION) == [2.0, 0.0, 0.0], timeout=4.0,
                 what="Shift-Ctrl-Z redid it (the Cube is at %r)" % b.py(LOCATION))


def test_tab_toggles_edit_mode_in_touch(b):
    _touch_the_view(b)
    _tab_toggles_edit_mode(b)


def test_numpad_1_3_7_set_the_front_right_and_top_views(b):
    _touch_the_view(b)
    for name, want in (("NUMPAD_1", FRONT), ("NUMPAD_3", RIGHT), ("NUMPAD_7", TOP)):
        b.key(name, settle=0.3)
        # (Blender eases the view to it: Preferences > Navigation > Smooth Zoom's time.)
        b.wait_until(lambda: _same_rotation(b.view3d()["rotation"], want), timeout=4.0,
                     what="%s's view (the view's rotation is %r)" % (
                         name, b.view3d()["rotation"]))


def test_shift_a_opens_the_native_add_menu_in_touch(b):
    """A shortcut that opens a menu ends in the native menu, as a tap on the header's Add does."""
    _touch_the_view(b)
    b.key("A", settle=0.8)   # (Shift and A, as a US keyboard types a capital.)
    b.wait_for(text="Mesh", cls="SKOverlayRowCell", timeout=5.0)


SHADING = VIEW3D_SPACE + "result = _s.shading.type\n"


def test_z_opens_the_native_shading_pie_in_touch(b):
    """Z (km_3d_view, `wm.call_menu_pie` VIEW3D_MT_shading_pie), pressed and let go at once, opens
    the pie and keeps it open; in Touch it is the kit's pie (`SKPieMenu`, `sharit_popups.mm`
    supported_pie), and its Wireframe sets the view's shading."""
    _touch_the_view(b)
    assert b.py(SHADING) == 'SOLID'
    b.key("z", settle=0.8)
    pie = b.wait_until(lambda: [v for v in b.find(cls="SKPieMenu") if v.get("vis", [0, 0, 0, 0])[2] > 0],
                       timeout=5.0, what="the kit's pie open")
    b.tap(b.one(text="Wireframe", inside=pie[0]), settle=0.6)
    b.wait_until(lambda: b.py(SHADING) == 'WIREFRAME', timeout=4.0,
                 what="Wireframe from the pie set the view's shading")


def test_f3_opens_the_native_menu_search_in_touch(b):
    """F3 (km_window, `wm.search_menu`) opens the menu search as Touch's native list
    (`SHSearchListView`), and Escape closes it, running nothing."""
    _touch_the_view(b)
    b.key("F3", settle=0.8)
    b.wait_for(cls="SHSearchListView", timeout=5.0)
    b.key("ESC", settle=0.8)
    b.wait_gone(cls="SHSearchListView")


def test_a_key_held_repeats_and_a_short_press_does_not(b):
    """Right arrow, `screen.frame_offset` with `repeat` (km_frames): held 1.5 s it repeats (UIKit
    gives no repeats: GHOST's own, after 0.5 s, every 0.08 s); pressed briefly it steps once."""
    _touch_the_view(b)
    start = b.py(FRAME)
    b.key("RIGHT", settle=0.4)
    assert b.py(FRAME) == start + 1, "a short press stepped %d frames" % (b.py(FRAME) - start)
    b.key("RIGHT", hold=1.5, settle=0.4)
    stepped = b.py(FRAME) - start - 1
    # (0.5 s, then ~12 a second for 1 s: about 13; the loop's frames may merge some.)
    assert 5 <= stepped <= 16, "held 1.5 s, the key stepped %d frames" % stepped
    time.sleep(0.5)
    assert b.py(FRAME) - start - 1 == stepped, "the key went on repeating after its release"


def test_keys_typed_in_a_native_field_do_not_reach_blender(b):
    """The native Add menu's search field holds the keyboard: the letters are typed there, and a
    key it does not type (Tab) is dropped, not run in Blender under the menu."""
    _touch_the_view(b)
    b.key("A", settle=0.8)
    b.wait_for(text="Mesh", cls="SKOverlayRowCell", timeout=5.0)
    field = b.wait_for(cls="UISearchTextField", timeout=3.0)
    b.tap(field, settle=0.5)
    took = b.type_keys("gx")
    assert not any(took), "Blender took a key typed in the field: %r" % took
    assert any(v.text == "gx" for v in b.find(cls="UISearchTextField")), \
        "the field does not hold the typed text: %r" % [v.text for v in b.find(
            cls="UISearchTextField")]
    took = b.key("TAB", settle=0.5)
    assert not any(took), "Blender took Tab while the field held the keyboard"
    assert b.py(MODE) == 'OBJECT', "Tab reached Blender: %s" % b.py(MODE)
    assert b.py(LOCATION) == [0.0, 0.0, 0.0], "G reached Blender: the Cube moved"


def test_keys_go_to_the_editor_last_touched(b):
    """Blender sends keys to the editor under its cursor (as on a desktop): after a tap in the
    drawer's editor, there; after a tap in the 3D view, there. N toggles the sidebar of each
    (`wm.context_toggle space_data.show_region_ui`, km_view3d_generic, km_graph_editor_generic)."""
    import test_canvas_touches_anim as anim
    anim._editor(b, "FCURVES", "graph.view_all")
    graph = (AREA % "FCURVES") + "result = _s.show_region_ui\n"
    view = VIEW3D_SPACE + "result = _s.show_region_ui\n"
    g0, v0 = b.py(graph), b.py(view)
    # A tap on the Graph Editor's view, away from its curve (the curve's keys lie at 1, 10, 20).
    b.tap(anim._point(b, "FCURVES", 5.0, 1.8), settle=0.5)
    b.key("n", settle=0.6)
    assert b.py(graph) != g0, "N after a tap in the drawer's Graph Editor did not reach it"
    assert b.py(view) == v0, "N after a tap in the drawer's Graph Editor reached the 3D view"
    b.tap(b.view3d_point(0.5, 0.25), settle=0.5)
    b.key("n", settle=0.6)
    assert b.py(view) != v0, "N after a tap in the 3D view did not reach it"
    assert b.py(graph) != g0, "N after a tap in the 3D view reached the Graph Editor"


def test_g_x_2_return_and_tab_in_classic(b):
    _touch_the_view(b)
    _move_by_keys(b)
    _tab_toggles_edit_mode(b)


test_g_x_2_return_and_tab_in_classic.style = "CLASSIC"


# ---------------------------------------------------------------- Grease Pencil, 2D Animation

GP = ("_o = bpy.context.view_layer.objects.active\n"
      "_l = _o.data.layers.active\n")
# The brush's size and colours where Blender keeps them: the paint mode's shared ("unified")
# settings when they are shared, else the brush's own.
GP_STATE = GP + ("_p = bpy.context.tool_settings.gpencil_paint\n_b = _p.brush\n"
                 "_u = _p.unified_paint_settings\n"
                 "_c = _u if _u.use_unified_color else _b\n"
                 "_z = _u if _u.use_unified_size else _b\n"
                 "result = {'mode': _o.mode, 'frames': sorted(f.frame_number for f in _l.frames),"
                 " 'frame': bpy.context.scene.frame_current, 'size': _z.size,"
                 " 'color': [round(c, 3) for c in _c.color],"
                 " 'secondary': [round(c, 3) for c in _c.secondary_color]}\n")
TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\n"


def _draw_mode(b):
    """The 2D Animation template, in Draw Mode, Blender's cursor on its canvas (a tap: a dot)."""
    b.py(TEMPLATE, window=False)
    time.sleep(1.5)
    b.views()
    assert b.py(GP_STATE)["mode"] == 'PAINT_GREASE_PENCIL', b.py(GP_STATE)
    b.tap(b.view3d_point(0.5, 0.5), settle=0.4)
    return b.py(GP_STATE)


def test_grease_pencil_keys_of_a_2d_animator(b):
    """The 2D Animation template, in Draw Mode, the Stroke in front of the canvas:
    - ] and [ (brush.scale_size, km_grease_pencil_brush_stroke): the brush bigger, then smaller;
    - X (paint.brush_colors_flip): the brush's colours swap;
    - Shift-I (grease_pencil.insert_blank_frame): a blank keyframe on the active layer;
    - Right, then Up and Down (km_frames: a frame on; keyframe_jump to the previous and next
      key)."""
    state = _draw_mode(b)

    b.key("]", settle=0.4)
    bigger = b.py(GP_STATE)["size"]
    assert bigger > state["size"], "] did not make the brush bigger (%r, %r)" % (
        state["size"], bigger)
    b.key("[", settle=0.4)
    assert b.py(GP_STATE)["size"] < bigger, "[ did not make the brush smaller"

    b.key("x", settle=0.4)
    flipped = b.py(GP_STATE)
    assert (flipped["color"], flipped["secondary"]) == (state["secondary"], state["color"]), \
        "X did not swap the colours: %r" % flipped

    b.key("RIGHT", settle=0.4)
    frame = b.py(FRAME)
    assert frame == state["frame"] + 1, "Right did not step a frame"
    b.key("I", settle=0.6)   # (Shift-I.)
    frames = b.py(GP_STATE)["frames"]
    assert frame in frames and frame not in state["frames"], \
        "Shift-I added no keyframe at %d: %r" % (frame, frames)

    b.key("UP", settle=0.4)
    assert b.py(FRAME) < frame, "Up did not jump to the previous keyframe"
    b.key("DOWN", settle=0.4)
    assert b.py(FRAME) == frame, "Down did not jump to the next keyframe"


def test_grease_pencil_ctrl_z_takes_a_blank_keyframe_away(b):
    """Shift-I, then Ctrl-Z (km_screen, ed.undo): the blank keyframe goes again."""
    state = _draw_mode(b)
    b.key("RIGHT", settle=0.4)
    frame = b.py(FRAME)
    b.key("I", settle=0.6)
    assert frame in b.py(GP_STATE)["frames"], "Shift-I added no keyframe"
    b.key("z", ctrl=True, settle=0.8)
    b.wait_until(lambda: frame not in b.py(GP_STATE)["frames"], timeout=4.0,
                 what="Ctrl-Z took the blank keyframe away")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""What a property row does beside taking a value: its keyframe dot, its long-press menu and its
colour swatch. Each runs an action from a touch, between Blender's events (phase B, F1: the three
sites that had no test).

Written from Blender's sources:
- the dot: `source/blender/editors/interface/interface_anim.cc`, the decorator's callback: with no
  key on this frame it runs `anim.keyframe_insert_button`, with one `anim.keyframe_delete_button`,
  each with `all` only when the dot stands for the whole array (one component otherwise);
- the menu: `interface_context_menu.cc`, the property part: for an array "Insert Keyframes" and
  "Insert Single Keyframe" (once keyed: "Delete Keyframes", "Clear Keyframes"), "Reset All to
  Default Values", "Reset Single to Default Value", "Copy All to Selected", "Copy Data Path",
  "Copy Full Data Path";
- manual: `animation/keyframes/editing.rst` (insert and delete in the Properties editor)."""

KEYS = (
    "_ad = bpy.context.object.animation_data\n"
    "_out = []\n"
    "if _ad and _ad.action:\n"
    "    for _layer in _ad.action.layers:\n"
    "        for _strip in _layer.strips:\n"
    "            for _bag in _strip.channelbags:\n"
    "                for _fc in _bag.fcurves:\n"
    "                    _out.append([_fc.data_path, _fc.array_index,\n"
    "                                 [round(_k.co[0]) for _k in _fc.keyframe_points]])\n"
    "result = sorted(_out)\n")
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

LOCATION = "result = [round(v, 4) for v in bpy.context.object.location]"
COLOR = "result = [round(v, 3) for v in bpy.context.object.color]"


def _object_tab(b):
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")


def _location_dots(b):
    """The three keyframe dots of Location, X first (top to bottom)."""
    field = b.one(text="Location X", cls="SKNumberField")
    dots = [d for d in b.find(text="Keyframe Location", cls="SKDecorator")]
    assert len(dots) == 3, "Location shows %d keyframe dots, not 3: %r" % (len(dots), dots)
    dots.sort(key=lambda d: d.center[1])
    assert abs(dots[0].center[1] - field.center[1]) < 12, "the first dot is not on X's line"
    return dots


def _titles(items):
    out = []
    for item in items:
        if item.get("children") is not None:
            out += _titles(item["children"])
        else:
            out.append(item["title"])
    return out


def test_a_keyframe_dot_keys_its_own_component_and_a_second_tap_takes_the_key_off(b):
    _object_tab(b)
    frame = b.py("result = bpy.context.scene.frame_current")
    assert b.py(KEYS) == []
    b.tap(_location_dots(b)[1])
    b.wait_until(lambda: b.py(KEYS) == [["location", 1, [frame]]], what="a key on Location Y only")
    b.tap(_location_dots(b)[1])
    b.wait_until(lambda: b.py(KEYS) == [], what="the key on Location Y taken off")


def test_a_key_set_by_a_dot_is_one_undo_step(b):
    _object_tab(b)
    b.tap(_location_dots(b)[0])
    b.wait_until(lambda: len(b.py(KEYS)) == 1, what="a key on Location X")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(KEYS) == [], what="Undo taking the key back")


def test_the_long_press_menu_is_blenders_and_inserts_keys(b):
    _object_tab(b)
    frame = b.py("result = bpy.context.scene.frame_current")
    field = b.one(text="Location X", cls="SKNumberField")
    titles = _titles(b.held_menu(field))
    for want in ["Insert Keyframes", "Insert Single Keyframe", "Reset All to Default Values",
                 "Reset Single to Default Value", "Copy All to Selected", "Copy Data Path",
                 "Copy Full Data Path"]:
        assert want in titles, "the menu lacks %r: %r" % (want, titles)
    assert "Delete Keyframes" not in titles, "Delete Keyframes offered with no key: %r" % titles
    b.held_menu(field, pick="Insert Keyframes")
    b.wait_until(lambda: b.py(KEYS) == [["location", i, [frame]] for i in range(3)],
                 what="keys on all of Location")
    titles = _titles(b.held_menu(b.one(text="Location X", cls="SKNumberField")))
    assert "Delete Keyframes" in titles and "Clear Keyframes" in titles, titles
    b.held_menu(b.one(text="Location X", cls="SKNumberField"), pick="Clear Keyframes")
    b.wait_until(lambda: b.py(KEYS) == [], what="Clear Keyframes taking every key off")


def test_the_long_press_menu_resets_one_component_or_all(b):
    b.py("bpy.context.object.location = (1.0, 2.0, 3.0)\n"
         "bpy.ops.ed.undo_push(message='moved')")
    _object_tab(b)
    b.held_menu(b.one(text="Location Y", cls="SKNumberField"),
                pick="Reset Single to Default Value")
    b.wait_until(lambda: b.py(LOCATION) == [1.0, 0.0, 3.0], what="only Location Y reset")
    b.held_menu(b.one(text="Location Y", cls="SKNumberField"), pick="Reset All to Default Values")
    b.wait_until(lambda: b.py(LOCATION) == [0.0, 0.0, 0.0], what="all of Location reset")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(LOCATION) == [1.0, 0.0, 3.0], what="Undo of Reset All")


def test_a_colour_set_from_a_swatch_is_one_undo_step(b):
    """Object > Viewport Display > Color: the swatch's change runs from the picker's touches."""
    _object_tab(b)
    header = tm.need(b, text="Viewport Display", cls="SKSectionHeader")
    if header.get("v") == "Collapsed":
        b.tap(header, settle=0.5)
    b.tap(tm.need(b, text="Color", cls="SKColorSwatch"))
    b.wait_for(cls="SKColorPicker")
    b.type_number(b.one(text="Green", cls="SKNumberField"), "0")
    b.wait_until(lambda: b.py(COLOR)[1] == 0.0, what="the object's colour without green")
    b.tap(b.view3d_point(0.3, 0.85))
    b.wait_gone(cls="SKColorPicker")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(COLOR)[1] == 1.0, what="Undo giving the colour back")

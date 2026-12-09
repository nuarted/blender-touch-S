"""What a number field of Properties takes and shows (Touch, the Object tab).

These are the lines the old panels self-test (`sharit_panels_check.mm`) reported as FAIL on a
bare file on 12-02, each done here as a person does it and read from Blender:

- an expression typed on the number pad; a length typed with a unit;
- a keyframe set by the row's dot: the field's colour on its key, on another frame, and after
  its value was changed without a new key;
- custom properties: their rows, an array as one stack, limits and unit from the property's
  own settings, an edit and its undo.

Blender's behaviour, from its sources:
- A number field's text is read as an expression with the scene's units
  (`user_string_to_number`, called from `interface.cc`; the unit names are `unit.cc`'s, "cm" in
  `buMetricLenDef`), so "2*3 cm" is 0.06 m in a metric scene. In Blender the letters come from
  the keyboard; a finger has the pad's keys.
- A field's animation state (`interface_anim.cc`, the flags set there): `BUT_ANIMATED_KEY` on
  a keyframe, `BUT_ANIMATED` when animated on another frame, `BUT_ANIMATED_CHANGED` when the
  value differs from its curve (`fcurve_is_changed`); the widget colours them yellow, green and
  orange.
- Custom properties: `scripts/modules/rna_prop_ui.py` (`draw`) lists each with its value's own
  field; the limits and the unit are the property's UI data (`id_properties_ui`: `min`, `max`,
  `subtype`). A value beyond `max` is held at it (RNA clamps to the hard range).

The field's state colour is read as the control's `SKPropertyState` (the bench's view list gives
it as "ps"): 1 animated, 2 keyed, 16 changed since the key."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_row_actions as ra  # noqa: E402

ANIMATED, KEYED, CHANGED = 1, 2, 16
LOCATION = "result = [round(v, 5) for v in bpy.context.object.location]"
CUSTOM = ("import bpy\nob = bpy.context.object\n"
          "ob['sharit_float'] = 1.0\n"
          "ob.id_properties_ui('sharit_float').update(min=0.0, max=10.0, soft_min=0.0,"
          " soft_max=10.0, subtype='DISTANCE')\n"
          "ob['sharit_int'] = 3\nob['sharit_bool'] = True\nob['sharit_str'] = 'hello'\n"
          "ob['sharit_vec'] = (1.0, 2.0, 3.0)\n"
          "bpy.ops.ed.undo_push(message='custom properties')\n")
VALUE = "result = bpy.context.object[%r]"


def _pad(b, field, keys):
    """A tap on `field`, then the pad's keys by their names, as a finger taps them."""
    b.tap(field)
    pad = b.wait_for(text="Number pad", cls="SKNumberPad")
    for n, key in enumerate(keys):
        b.tap(b.one(text=key, cls="SKPadKey", inside=pad), settle=0.05)
        if n + 1 < len(keys):
            pad = b.one(text="Number pad", cls="SKNumberPad")
    b.wait_gone(text="Number pad", cls="SKNumberPad")


def _field(b, name):
    """Transform's own field called `name`. (Delta Transform, when a test before left that
    section open, has fields of the same names further down: a section's open state outlives a
    new file.)"""
    fields = b.find(text=name, cls="SKNumberField")
    assert fields, "no field called %s" % name
    return min(fields, key=lambda v: v.frame[1])


def _dot(b, name):
    """The keyframe dot on the line of Transform's field `name`."""
    field = _field(b, name)
    dots = [d for d in b.find(cls="SKDecorator") if abs(d.center[1] - field.center[1]) < 12
            and d.text.startswith("Keyframe")]
    assert len(dots) == 1, "%d keyframe dots on the line of %s" % (len(dots), name)
    return dots[0]


def _state(b, name):
    return _field(b, name).get("ps", 0)


# ---------------------------------------------------------------------------- typed text

def test_an_expression_typed_on_the_pad_is_worked_out(b):
    b.reset()
    ra._object_tab(b)
    _pad(b, _field(b, "Location Y"), ["2", "Multiply", "3", "Done"])
    b.wait_until(lambda: b.py(LOCATION)[1] == 6.0, what="Location Y at 2 x 3 = 6 m")
    assert _field(b, "Location Y").get("v") == "6 m"


def test_a_length_is_typed_with_a_unit(b):
    """2 x 3 cm is 0.06 m: the pad of a length's field has unit keys, as a keyboard has the
    letters in Blender."""
    b.reset()
    ra._object_tab(b)
    b.tap(_field(b, "Location Y"))
    pad = b.wait_for(text="Number pad", cls="SKNumberPad")
    names = [k.text for k in b.find(cls="SKPadKey", inside=pad)]
    b.tap(b.one(text="Cancel", cls="SKPadKey", inside=pad))
    b.wait_gone(text="Number pad", cls="SKNumberPad")
    units = [n for n in names if n.lower() in ("cm", "centimeters", "centimetres")]
    assert units, "the pad of Location Y has no centimetre key: %r" % names
    _pad(b, _field(b, "Location Y"), ["2", "Multiply", "3", units[0], "Done"])
    b.wait_until(lambda: abs(b.py(LOCATION)[1] - 0.06) < 1e-6, what="Location Y at 2 x 3 cm = 0.06 m")
    # (The field's text is Blender's own for the value, `BKE_unit_value_as_string_scaled`:
    # metres, since the factory scene's length unit is not adaptive.)
    assert _field(b, "Location Y").get("v") == "0.06 m"


def test_a_length_is_typed_in_inches_in_an_imperial_scene(b):
    """In an imperial scene the length keys are Blender's imperial ones (`unit.cc`,
    `buImperialLenDef`: "ft" and "in"), not the metric ones; 6 in is 0.1524 m, as Blender reads
    "6 in" typed into the field (`user_string_to_number`, the scene's unit system)."""
    b.reset()
    b.py("bpy.context.scene.unit_settings.system = 'IMPERIAL'\n"
         "bpy.ops.ed.undo_push(message='imperial')\n")
    ra._object_tab(b)
    b.tap(_field(b, "Location Y"))
    pad = b.wait_for(text="Number pad", cls="SKNumberPad")
    names = [k.text for k in b.find(cls="SKPadKey", inside=pad)]
    b.tap(b.one(text="Cancel", cls="SKPadKey", inside=pad))
    b.wait_gone(text="Number pad", cls="SKNumberPad")
    assert "ft" in names and "in" in names, "the pad of Location Y has no ft / in keys: %r" % names
    assert not [n for n in names if n in ("m", "cm", "mm")], "metric keys in an imperial scene: %r" % names
    _pad(b, _field(b, "Location Y"), ["6", "in", "Done"])
    b.wait_until(lambda: abs(b.py(LOCATION)[1] - 0.1524) < 1e-6, what="Location Y at 6 in = 0.1524 m")


def test_an_angle_field_has_no_length_keys(b):
    b.reset()
    ra._object_tab(b)
    b.tap(_field(b, "Rotation X"))
    pad = b.wait_for(text="Number pad", cls="SKNumberPad")
    names = [k.text.lower() for k in b.find(cls="SKPadKey", inside=pad)]
    b.tap(b.one(text="Cancel", cls="SKPadKey", inside=pad))
    assert not [n for n in names if n in ("cm", "mm", "m", "centimeters", "millimeters", "meters")], names


# ---------------------------------------------------------------------------- keyframe colours

def test_a_keyed_field_shows_its_state(b):
    """The dot keys Location X on frame 1: the field is keyed there (yellow), animated on
    another frame (green), and changed (orange) once its value is typed without a new key."""
    b.reset()
    ra._object_tab(b)
    assert _state(b, "Location X") == 0
    b.tap(_dot(b, "Location X"))
    b.wait_until(lambda: b.py(ra.KEYS) == [["location", 0, [1]]], what="a key on Location X, frame 1")
    b.wait_until(lambda: _state(b, "Location X") & KEYED, what="Location X shown as keyed")
    assert _state(b, "Location Y") == 0, "Location Y has a state colour: %d" % _state(b, "Location Y")
    # Another frame (set in the file; the Timeline's own scrubbing is test_timeline.py's).
    b.py("bpy.context.scene.frame_set(5)")
    b.wait_until(lambda: _state(b, "Location X") & ANIMATED and not _state(b, "Location X") & KEYED,
                 what="Location X shown as animated, not keyed, on frame 5")
    b.py("bpy.context.scene.frame_set(1)")
    b.wait_until(lambda: _state(b, "Location X") & KEYED, what="keyed again on frame 1")
    # A new value, no new key (Auto Keying is off in the factory file).
    assert not b.py("result = bpy.context.scene.tool_settings.use_keyframe_insert_auto")
    _pad(b, _field(b, "Location X"), ["3", "Done"])
    b.wait_until(lambda: b.py(LOCATION)[0] == 3.0, what="Location X at 3 m")
    b.wait_until(lambda: _state(b, "Location X") & CHANGED, what="Location X shown as changed since its key")
    assert b.py(ra.KEYS) == [["location", 0, [1]]]


def test_a_dot_keys_after_the_pad_was_cancelled(b):
    """The pad opened on Location Y, a digit typed, Cancel: nothing changed, and the next tap on
    Location X's dot keys it (the old self-test's order: a typed edit on Y, then X's dot)."""
    b.reset()
    ra._object_tab(b)
    _pad(b, _field(b, "Location Y"), ["5", "Cancel"])
    time.sleep(0.5)
    assert b.py(LOCATION)[1] == 0.0, "Cancel changed Location Y: %r" % b.py(LOCATION)
    b.tap(_dot(b, "Location X"))
    b.wait_until(lambda: b.py(ra.KEYS) == [["location", 0, [1]]], what="a key on Location X after a cancelled pad")
    b.wait_until(lambda: _state(b, "Location X") & KEYED, what="Location X shown as keyed")


def test_a_dot_keys_after_the_pad_was_done(b):
    b.reset()
    ra._object_tab(b)
    _pad(b, _field(b, "Location Y"), ["5", "Done"])
    b.wait_until(lambda: b.py(LOCATION)[1] == 5.0, what="Location Y at 5 m")
    b.tap(_dot(b, "Location X"))
    b.wait_until(lambda: b.py(ra.KEYS) == [["location", 0, [1]]], what="a key on Location X after a typed edit")
    b.wait_until(lambda: _state(b, "Location X") & KEYED, what="Location X shown as keyed")


# ---------------------------------------------------------------------------- custom properties

def _custom_properties(b):
    b.reset()
    b.py(CUSTOM)
    ra._object_tab(b)
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]
    header = b.scroll_to(panel, text="Custom Properties", cls="SKSectionHeader")
    if header.get("v") != "Expanded":
        b.tap(header)
        time.sleep(0.8)
    return panel


def test_custom_properties_get_rows(b):
    panel = _custom_properties(b)
    f = b.scroll_to(panel, text="sharit_float", cls="SKNumberField")
    assert f.get("v") == "1 m", "sharit_float (a distance) shows %r" % f.get("v")
    i = b.scroll_to(panel, text="sharit_int", cls="SKNumberField")
    assert i.get("v") == "3", i.get("v")
    s = b.scroll_to(panel, text="sharit_bool", cls="SKSwitch")
    assert s.get("v") == "1", s.get("v")
    b.scroll_to(panel, text="sharit_str", cls="SKTextField")
    assert b.find(text="hello", inside=panel), "the string's text is not shown"


def test_a_custom_array_is_one_stack_of_fields(b):
    panel = _custom_properties(b)
    b.scroll_to(panel, text="Edit sharit_vec", cls="SKButton")
    fields = [v for v in b.find(cls="SKNumberField", inside=panel) if v.text.startswith("sharit_vec")]
    assert len(fields) == 3, "sharit_vec shows %d fields: %r" % (len(fields), [(v.text, v.get("v")) for v in fields])
    fields.sort(key=lambda v: v.center[1])
    assert [v.get("v") for v in fields] == ["1.000", "2.000", "3.000"], [v.get("v") for v in fields]
    # One stack: the three touch each other.
    assert all(abs(fields[k + 1].frame[1] - (fields[k].frame[1] + fields[k].frame[3])) <= 2.0
               for k in range(2)), [v.frame for v in fields]


def test_a_custom_propertys_limit_holds_and_an_edit_undoes(b):
    panel = _custom_properties(b)
    _pad(b, b.scroll_to(panel, text="sharit_float", cls="SKNumberField"), ["2", "Decimal point", "5", "Done"])
    b.wait_until(lambda: b.py(VALUE % "sharit_float") == 2.5, what="sharit_float at 2.5")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(VALUE % "sharit_float") == 1.0, what="Undo putting sharit_float back")
    # Beyond its maximum of 10: held at 10, as Blender holds it.
    _pad(b, b.scroll_to(panel, text="sharit_float", cls="SKNumberField"), ["2", "5", "Done"])
    b.wait_until(lambda: b.py(VALUE % "sharit_float") == 10.0, what="sharit_float held at its maximum, 10")
    assert b.one(text="sharit_float", cls="SKNumberField").get("v") == "10 m"

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Typed numbers while a tool runs: the Value field of the running tool's bar
(`sharit_tool_bar.mm`) opens SHARiT's number pad, and Done hands the whole text to Blender's
number input (`ED_numinput_sharit_text_set`, `numinput.cc`), which reads it once, with the
scene's units and as an expression.

Written from Blender's sources: the manual's
`scene_layout/object/editing/transform/control/numeric_input.rst` ("pressing S 2, Return will
double the scale"; Move "with no other key presses, the translation will occur along the X
axis"; "The rotation is in clockwise direction for positive values"; Tab for the next
component: "G 1 and Tab 1 and Tab 1" moves one unit on all three axes; units and expressions:
"cm", "pi", "+ * /"); `handleNumInput` (`numinput.cc`: the text is read by
`user_string_to_number` with the value's unit, so a bare number is in the scene's own unit;
a text that is no number is reported as an error); the tools that hand their keys to it:
`transformEvent` (`transform.cc`), `edbm_bevel_modal` (`editmesh_bevel.cc`, the value is the
width, `offset`), `edbm_inset_modal` (`editmesh_inset.cc`, `thickness`), `loopcut_modal`
(`editmesh_loopcut.cc`, the number of cuts). Move, Rotate and Scale are in the Mesh menu under
Transform; Bevel Edges and Loop Cut and Slide in the Edge menu; Inset Faces in the Face menu.

Not tested: a tool with a bar that takes no numbers (none was found: every tool the bar serves
today hands its keys to the number input; the bar asks Blender each time, it has no list)."""

import math
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_running_tools as t

CENTRE = ("import bmesh\n"
          "_bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
          "result = [sum(v.co[i] for v in _bm.verts) / len(_bm.verts) for i in range(3)]\n"
          "del _bm\n")
CORNERS = ("import bmesh\n"
           "_bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
           "result = [list(v.co) for v in _bm.verts]\n"
           "del _bm\n")


def _transform(b, row):
    """Edit Mode, the whole cube selected; the header's menu, Mesh, Transform, `row`."""
    b.py("bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_all(action='SELECT')\n"
         "bpy.ops.ed.undo_push(message='picked')")
    b.wait_for(ident="builtin.extrude_region")
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Mesh", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Transform", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text=row, cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(t.MODAL), what="%s running" % row)
    b.wait_for(ident="tool.confirm")


def _type(b, keys):
    """A tap on the bar's Value field, the keys on the pad, as a person types them."""
    b.tap(b.wait_for(ident="tool.value"))
    b.wait_for(cls="SKNumberPad")
    for key in keys:
        b.tap(b.one(text=key, cls="SKPadKey"), settle=0.12)
    b.wait_gone(cls="SKNumberPad")
    time.sleep(0.4)


def _near(a, c, slack=1e-4):
    return all(abs(x - y) <= slack for x, y in zip(a, c))


def _confirm(b):
    b.tap(b.one(ident="tool.confirm"))
    t._ended(b)


def _report(b):
    """What the frame's row of reports says now ('' when it does not show)."""
    rows = b.find(text="Reports and progress")
    if not rows:
        return ""
    return " | ".join(v.text for v in b.find(inside=rows[0]) if v.text)


def _field(b):
    """What the Value field reads ("Type" when nothing is typed for the value it is on)."""
    return b.one(ident="tool.value").get("v") or ""


def _header(b):
    """Blender's own line for the running tool, as the frame shows it: `outputNumInput` writes
    the value being typed as "[text|] = value"."""
    lines = [v.text for v in b.find(cls="SKLabel") if "|]" in v.text]
    return lines[0] if lines else ""


def _field_is_blenders_text(b):
    b.wait_until(lambda: _field(b) not in ("", "Type") and ("[%s|]" % _field(b)) in _header(b),
                 what="the field reading Blender's text (field %r, Blender %r)" % (
                     _field(b), _header(b)))


# ---------------------------------------------------------------------------- Move, Rotate, Scale

def test_move_typed_2_goes_two_metres_along_x(b):
    _transform(b, "Move")
    b.tap(t.key(b, "X Axis"))
    time.sleep(0.3)
    _type(b, ["2", "Done"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_translate"], "typing ended Move"
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    _confirm(b)
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)


def test_move_with_no_axis_a_typed_number_is_x(b):
    _transform(b, "Move")
    _type(b, ["1", "Decimal point", "5", "Done"])
    assert _near(b.py(CENTRE), [1.5, 0.0, 0.0]), b.py(CENTRE)
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)
    assert _near(b.py(CENTRE), [0.0, 0.0, 0.0]), "Cancel kept the move"


def test_move_typed_with_a_unit(b):
    _transform(b, "Move")
    assert not _report(b), "a report is on the row before the text is typed: %r" % _report(b)
    _type(b, ["5", "0", "centimeters", "Done"])
    assert _near(b.py(CENTRE), [0.5, 0.0, 0.0]), b.py(CENTRE)
    assert not _report(b), "typing 50cm left a report: %r" % _report(b)
    _confirm(b)


def test_move_a_negative_number(b):
    _transform(b, "Move")
    _type(b, ["2", "Change sign", "Done"])
    assert _near(b.py(CENTRE), [-2.0, 0.0, 0.0]), b.py(CENTRE)
    _confirm(b)


def test_move_a_second_number_replaces_the_first(b):
    _transform(b, "Move")
    _type(b, ["2", "Done"])
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    _type(b, ["3", "Done"])
    assert _near(b.py(CENTRE), [3.0, 0.0, 0.0]), b.py(CENTRE)
    _confirm(b)
    assert _near(b.py(CENTRE), [3.0, 0.0, 0.0]), b.py(CENTRE)


def test_move_next_value_goes_to_y(b):
    """The manual's "G 1 and Tab 1": one unit along X and one along Y."""
    _transform(b, "Move")
    assert b.one(ident="tool.value").text == "Value 1 of 3"
    _type(b, ["1", "Done"])
    b.tap(b.wait_for(ident="tool.value.next"))
    b.wait_until(lambda: b.one(ident="tool.value").text == "Value 2 of 3", what="the second value")
    _type(b, ["1", "Done"])
    assert _near(b.py(CENTRE), [1.0, 1.0, 0.0]), b.py(CENTRE)
    _confirm(b)
    assert _near(b.py(CENTRE), [1.0, 1.0, 0.0]), b.py(CENTRE)


def test_cancel_on_the_pad_changes_nothing(b):
    _transform(b, "Move")
    _type(b, ["7", "Cancel"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_translate"], "the pad's Cancel ended Move"
    assert _near(b.py(CENTRE), [0.0, 0.0, 0.0]), b.py(CENTRE)
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)


def test_a_text_that_is_no_number_is_reported_and_changes_nothing(b):
    _transform(b, "Move")
    _type(b, ["2", "Done"])
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)
    b.reset()
    _transform(b, "Move")
    assert not _report(b), "a report is on the row before the text is typed: %r" % _report(b)
    _type(b, ["Open parenthesis", "2", "Done"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_translate"], "a wrong text ended Move"
    assert _near(b.py(CENTRE), [0.0, 0.0, 0.0]), "a wrong text moved the cube: %r" % b.py(CENTRE)
    b.wait_until(lambda: _report(b), what="the report of a wrong text")
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)


def test_a_refused_text_keeps_the_number_typed_before_it(b):
    """2, then a text that is no number: the cube stays where 2 put it (it does not go back to
    following the drag), the field reads Blender's text for 2, and one report says why."""
    _transform(b, "Move")
    _type(b, ["2", "Done"])
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    _field_is_blenders_text(b)
    typed = _field(b)
    assert not _report(b), "typing 2 left a report: %r" % _report(b)
    _type(b, ["Open parenthesis", "2", "Done"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_translate"], "a wrong text ended Move"
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), "a wrong text lost the 2: %r" % b.py(CENTRE)
    b.wait_until(lambda: _report(b), what="the report of a wrong text")
    _field_is_blenders_text(b)
    assert _field(b) == typed, "the field reads %r after a refused text, %r before" % (
        _field(b), typed)
    _confirm(b)
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)


def test_a_refused_first_text_leaves_the_field_empty(b):
    _transform(b, "Move")
    assert not _report(b), "a report is on the row before the text is typed: %r" % _report(b)
    _type(b, ["Open parenthesis", "2", "Done"])
    b.wait_until(lambda: _report(b), what="the report of a wrong text")
    time.sleep(0.5)
    assert _field(b) == "Type", "the field reads %r after a refused first text" % _field(b)
    assert _near(b.py(CENTRE), [0.0, 0.0, 0.0]), b.py(CENTRE)
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)


def test_the_field_reads_blenders_text_after_next_value_and_back(b):
    """200 cm along X, then Next Value three times (Y, Z, X again): on Y and Z nothing is
    typed; back on X the field reads what Blender made of the value (Tab rewrites the text
    from the value, `value_to_editstr`), not what was typed."""
    _transform(b, "Move")
    _type(b, ["2", "0", "0", "centimeters", "Done"])
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    _field_is_blenders_text(b)
    for label in ("Value 2 of 3", "Value 3 of 3"):
        b.tap(b.wait_for(ident="tool.value.next"))
        b.wait_until(lambda: b.one(ident="tool.value").text == label, what=label)
        assert _field(b) == "Type", "%s reads %r with nothing typed" % (label, _field(b))
    b.tap(b.wait_for(ident="tool.value.next"))
    b.wait_until(lambda: b.one(ident="tool.value").text == "Value 1 of 3", what="X again")
    _field_is_blenders_text(b)
    assert _near(b.py(CENTRE), [2.0, 0.0, 0.0]), b.py(CENTRE)
    _confirm(b)


def test_rotate_an_expression_is_read_once(b):
    """180 / 2 is 90 degrees (a bare number is in the scene's unit of rotation), with no report
    on the way: the text reaches Blender whole, not "180/" first."""
    _transform(b, "Rotate")
    assert not _report(b), "a report is on the row before the text is typed: %r" % _report(b)
    start = b.py(CORNERS)
    _type(b, ["1", "8", "0", "Divide", "2", "Done"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_rotate"], "typing ended Rotate"
    assert not _report(b), "the expression left a report: %r" % _report(b)
    _confirm(b)
    end = b.py(CORNERS)
    # The turn is about the view's axis n, by an angle a. For the cube's eight corners v (each
    # 3 long squared, and the sum of (v.n)^2 is 8 for any n) the sum of v.v' is 8 + 16 cos a:
    # 8 for a quarter turn, whatever the axis.
    total = sum(sum(p * q for p, q in zip(v, w)) for v, w in zip(start, end))
    assert abs(total - 8.0) < 1e-3, "not a quarter turn: 8 + 16 cos a = %.4f" % total


def test_scale_pi_from_the_pad(b):
    """The manual's "S 2, Return will double the scale", with the pad's pi: the letters of "pi"
    reach the number input as text, never the tool as keys."""
    _transform(b, "Scale")
    _type(b, ["Pi", "Done"])
    assert b.py(t.MODAL) == ["TRANSFORM_OT_resize"]
    assert _near(b.py(t.SIZE), [2.0 * math.pi] * 3, 1e-3), b.py(t.SIZE)
    _confirm(b)
    assert _near(b.py(t.SIZE), [2.0 * math.pi] * 3, 1e-3), b.py(t.SIZE)


def test_a_scene_in_centimetres_reads_a_bare_number_as_centimetres(b):
    b.py("bpy.context.scene.unit_settings.length_unit = 'CENTIMETERS'")
    _transform(b, "Move")
    _type(b, ["2", "Done"])
    assert _near(b.py(CENTRE), [0.02, 0.0, 0.0], 1e-6), b.py(CENTRE)
    _confirm(b)


# ---------------------------------------------------------------------------- mesh tools

def test_inset_thickness_typed(b):
    t.inset(b)
    _type(b, ["0", "Decimal point", "3", "Done"])
    thickness = b.py(t.THICKNESS)
    assert thickness and abs(thickness[0] - 0.3) < 1e-5, thickness
    _confirm(b)
    assert b.py(t.LAST_OPERATOR) == ["MESH_OT_inset"]


def test_bevel_width_typed(b):
    t.bevel(b)
    _type(b, ["0", "Decimal point", "2", "Done"])
    width = b.py(t.prop("offset"))
    assert width and abs(width[0] - 0.2) < 1e-5, width
    _confirm(b)
    assert b.py(t.LAST_OPERATOR) == ["MESH_OT_bevel"]


def test_loop_cut_number_of_cuts_typed(b):
    """Three cuts round a cube are twelve vertices more."""
    t.loop_cut(b)
    b.tap(b.world_point((1.0, 0.0, 0.3)))
    time.sleep(0.4)
    _type(b, ["3", "Done"])
    b.tap(b.one(ident="tool.confirm"))
    b.wait_until(lambda: b.py(t.COUNTS)[0] == 20, what="three cuts (twenty vertices)")
    b.tap(b.wait_for(ident="tool.confirm"))
    t._ended(b)


def test_no_value_field_without_a_tool(b):
    assert not b.find(ident="tool.value")
    t.bevel(b)
    b.wait_for(ident="tool.value")
    b.tap(b.one(ident="tool.cancel"))
    t._ended(b)
    b.wait_gone(ident="tool.value")

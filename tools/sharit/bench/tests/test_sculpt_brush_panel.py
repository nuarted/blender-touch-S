# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The SHARiT style's sculpting interface: the Brush panel (`sharit_sculpt_brush.mm`), opened by
the rail's third button (`sculpt.rail.brush`).

It is Blender's Tool tab: the 3D view sidebar's panels of category "Tool"
(`scripts/startup/bl_ui/space_view3d_toolbar.py`, `View3DPanel`: `bl_space_type = 'VIEW_3D'`,
`bl_region_type = 'UI'`, `bl_category = "Tool"`), in Blender's order (the file's `classes`), drawn
by the same native rows as Touch's Properties' Tool tab, hosted in the 3D view's sidebar region.

In Sculpt Mode with a brush, less what the user drives otherwise (12-03, after build 1+2: the
Joy-Con sets radius, strength, hardness and Add/Subtract, the top bar mirrors, the pie picks
brushes): no Brush Asset panel (`VIEW3D_PT_tools_brush_select`), no Symmetry
(`VIEW3D_PT_sculpt_symmetry`), and no Size, Strength (`UnifiedPaintPanel.prop_unified`, Brush
Settings), Hardness (`ShapePanel.draw`, `properties_paint_common.py` 753, the Shape sub-panel) or
direction rows; the Pencil's pressure toggles and curves stay, as rows of their own. Every other
row shows by Blender's own poll: the brush's `sculpt_capabilities` (`rna_brush.cc`,
`bke::brush::supports_*`), read from Blender in each test, never assumed.
"""

import time

import sculpt_steps as s
import test_pie as pie

PANEL = "sculpt.rail.panel.brush"
_B = ("_p = bpy.context.tool_settings.sculpt\n_b = _p.brush\n"
      "_u = _p.unified_paint_settings\n")
CAPS = _B + ("_c = _b.sculpt_capabilities\n"
             "result = {'normal': _c.has_normal_radius, 'tilt': _c.has_tilt,\n"
             "          'smooth': _c.has_auto_smooth, 'smooth_p': _c.has_auto_smooth_pressure,\n"
             "          'size_p': _c.has_size_pressure, 'strength_p': _c.has_strength_pressure,\n"
             "          'name': _b.name}")
# Blender's order (`space_view3d_toolbar.py`, `classes`), the two taken out left out.
SCULPT_ORDER = ["Brush Settings", "Dyntopo", "Remesh", "Options"]
GONE_SECTIONS = ["Brush Asset", "Symmetry"]
# The rows' names: RNA's (`rna_brush.cc`).
GONE_FIELDS = ["Size", "Strength", "Hardness", "Direction"]
CAPABILITY_FIELDS = (("normal", "Normal Radius"), ("tilt", "Tilt Strength"),
                     ("smooth", "Auto-Smooth"))


def _card(b):
    return b.one(ident=PANEL)


def _open(b, sculpt=True):
    """The ball, in Sculpt Mode with Draw (or left in Object Mode), the Brush panel open."""
    s.ball(b)
    if sculpt:
        s.sculpt_mode(b)
        s.brush(b, "Draw")
    button = b.wait_for(ident="sculpt.rail.brush")
    if button.get("v") != "1":
        b.tap(button)
    b.wait_for(ident=PANEL)
    # The rail finds the panel by its class name: a class the linker left out shows an empty card.
    assert b.find(cls="SHSculptBrushPanel", shown=False), "the Brush panel's class is not in the app"
    b.wait_for(timeout=5.0, ident="sculpt.brush.rows")
    time.sleep(0.6)
    return _card(b)


def _headers(b):
    return [h.text for h in sorted(b.find(cls="SKSectionHeader", inside=_card(b), shown=False),
                                   key=lambda v: v.frame[1])]


def _header(b, title):
    """A section's header in the panel, scrolled into sight as a person scrolls the panel."""
    return b.scroll_to(b.one(ident="sculpt.brush.scroll"), text=title, cls="SKSectionHeader",
                       inside=_card(b))


def _expanded(view):
    return view.get("v") in ("Expanded", "expanded", "1")


def _fields(b):
    return [v.text for v in b.find(cls="SKNumberField", inside=_card(b), shown=False)]


def _check_rows_follow_the_brush(b):
    """The number rows Blender's poll gives the active brush, and none it takes away."""
    caps = b.py(CAPS)
    fields = _fields(b)
    for key, name in CAPABILITY_FIELDS:
        assert (name in fields) == bool(caps[key]), (
            "%s: %s %s, Blender's capability says %r (fields %r)" %
            (caps["name"], name, "shown" if name in fields else "missing", caps[key], fields))
    for name in GONE_FIELDS:
        assert name not in fields, "%s shows %s (the Joy-Con's)" % (caps["name"], name)
    switches = [v.text for v in b.find(cls="SKSwitch", inside=_card(b), shown=False)]
    assert ("Size Pressure" in switches) == bool(caps["size_p"]), (caps, switches)
    assert ("Strength Pressure" in switches) == bool(caps["strength_p"]), (caps, switches)


def test_the_brush_panel_is_blenders_tool_tab_less_what_the_user_drives_otherwise(b):
    """With Draw: Blender's Sculpt Mode panels in Blender's order, without Brush Asset and
    Symmetry; Brush Settings without Size, Strength and Direction, its other rows by Draw's own
    capabilities; the Pencil's pressure toggles as rows; Size Unit kept. A card wider than the
    other two."""
    _open(b)
    heads = _headers(b)
    at = [heads.index(t) for t in SCULPT_ORDER if t in heads]
    assert len(at) == len(SCULPT_ORDER), "missing Tool tab panels: %r" % heads
    assert at == sorted(at), "not in Blender's order: %r" % heads
    for gone in GONE_SECTIONS:
        assert gone not in heads, "%s shows: %r" % (gone, heads)
    _check_rows_follow_the_brush(b)
    assert b.find(text="Size Unit", inside=_card(b), shown=False), "Size Unit is gone"
    assert _card(b).frame[2] > 300, "the card is as narrow as the others: %r" % (_card(b).frame,)


test_the_brush_panel_is_blenders_tool_tab_less_what_the_user_drives_otherwise.style = s.SHARIT


def test_a_brush_picked_in_the_pie_shows_its_own_rows_at_once(b):
    """Smooth, then Clay Strips, picked in the pie (the Pencil's squeeze, a tap on the entry):
    each time the panel's rows are that brush's by Blender's polls, without a touch on it."""
    _open(b)
    where = s.at(b, 0.0, 0.0)
    for name in ("Smooth", "Clay Strips"):
        pie._pick(b, where, name)
        time.sleep(0.8)
        _check_rows_follow_the_brush(b)


test_a_brush_picked_in_the_pie_shows_its_own_rows_at_once.style = s.SHARIT


def test_a_number_typed_in_the_panel_is_the_brushs_in_blender(b):
    """Normal Radius (Draw has it: read from Blender first) typed in the panel is the brush's
    `normal_radius_factor`."""
    _open(b)
    assert b.py(CAPS)["normal"], "Draw has no Normal Radius here: the test's premise"
    b.type_number(b.one(text="Normal Radius", cls="SKNumberField", inside=_card(b)), "0.25")
    b.wait_until(lambda: b.py(_B + "result = round(_b.normal_radius_factor, 4)") == 0.25,
                 what="Normal Radius in Blender")


test_a_number_typed_in_the_panel_is_the_brushs_in_blender.style = s.SHARIT


def test_the_brush_panel_follows_blender(b):
    """A value changed in Blender shows in the panel's field without a touch."""
    _open(b)
    b.py(_B + "_b.normal_radius_factor = 0.75")
    b.wait_until(lambda: "0.75" in (b.one(text="Normal Radius", cls="SKNumberField",
                                          inside=_card(b)).get("v") or ""),
                 what="the panel's Normal Radius showing 0.75")


test_the_brush_panel_follows_blender.style = s.SHARIT


def test_size_pressure_is_a_row_of_its_own_and_sets_blender(b):
    """Size's Pencil pressure, kept as its own row (no Size slider): a tap sets the brush's
    `use_pressure_size`."""
    _open(b)
    assert b.py(CAPS)["size_p"], "Draw has no size pressure here: the test's premise"
    row = b.scroll_to(b.one(ident="sculpt.brush.scroll"), text="Size Pressure", cls="SKSwitch",
                      inside=_card(b))
    pressure = _B + "result = _b.use_pressure_size"
    before = b.py(pressure)
    b.tap(row)
    b.wait_until(lambda: b.py(pressure) == (not before), what="Size Pressure toggled in Blender")


test_size_pressure_is_a_row_of_its_own_and_sets_blender.style = s.SHARIT


def test_remesh_opens_and_stays_open_as_blenders_panel(b):
    """Remesh (closed by default, `PANEL_TYPE_DEFAULT_CLOSED`) opens by its header; closed and
    opened again, the Brush panel shows Remesh still open: the state is Blender's panel's in the
    sidebar region, not the native view's."""
    _open(b)
    header = _header(b, "Remesh")
    if not _expanded(header):
        b.tap(header)
        b.wait_until(lambda: _expanded(b.one(text="Remesh", cls="SKSectionHeader",
                                             inside=_card(b), shown=False)),
                     what="Remesh open")
    time.sleep(0.6)
    b.tap(b.one(ident="sculpt.rail.brush"))
    b.wait_gone(ident=PANEL)
    b.tap(b.one(ident="sculpt.rail.brush"))
    b.wait_for(ident=PANEL)
    time.sleep(0.8)
    assert _expanded(b.one(text="Remesh", cls="SKSectionHeader", inside=_card(b), shown=False))


test_remesh_opens_and_stays_open_as_blenders_panel.style = s.SHARIT


def test_the_brush_panel_shows_the_tool_tab_of_the_mode(b):
    """In Object Mode the sidebar's Tool tab has no brush panels (their `bl_context` is a paint
    mode's, `.paint_common` / `.sculpt_mode`); entering Sculpt Mode the panel shows them without
    a touch on it."""
    _open(b, sculpt=False)
    assert b.py("result = bpy.context.mode") == "OBJECT"
    heads = _headers(b)
    assert "Brush Settings" not in heads and "Workspace" in heads, heads
    s.sculpt_mode(b)
    b.wait_until(lambda: "Brush Settings" in _headers(b), what="Sculpt Mode's Tool tab")


test_the_brush_panel_shows_the_tool_tab_of_the_mode.style = s.SHARIT


SMOOTH_TOGGLES = ["Smooth Pressure", "Show Auto-Smooth Curve"]


def test_auto_smooths_toggles_are_full_touch_targets_under_the_field(b):
    """Auto-Smooth's toggles, as Blender draws them after the value (pressure, then the curve's
    visibility; `rna_brush.cc` / `rna_sculpt_paint.cc` names), each a full 44 x 44 pt target on a
    line of its own under the field, in that order (two toggles stacked beside a one-line field
    were 30 x 22 pt each)."""
    _open(b)
    caps = b.py(CAPS)
    assert caps["smooth"] and caps["smooth_p"], "Draw lacks Auto-Smooth pressure here: %r" % caps
    field = b.scroll_to(b.one(ident="sculpt.brush.scroll"), text="Auto-Smooth", cls="SKNumberField",
                        inside=_card(b))
    toggles = [b.one(text=name, cls="SKToggleButton", inside=_card(b), shown=False)
               for name in SMOOTH_TOGGLES]
    xs = [t.frame[0] for t in toggles]
    assert xs == sorted(xs), "not in Blender's order: %r" % [(t.get("l"), t.frame) for t in toggles]
    for t in toggles:
        assert t.frame[2] >= 44 and t.frame[3] >= 44, "%s is %r" % (t.get("l"), t.frame)
        assert t.frame[1] >= field.frame[1] + field.frame[3] - 0.5, "%s is not under the field" % t.get("l")


test_auto_smooths_toggles_are_full_touch_targets_under_the_field.style = s.SHARIT

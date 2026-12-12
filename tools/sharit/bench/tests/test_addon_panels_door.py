# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An add-on's panels in a Properties tab are reachable in Touch (the user, 12-08: "Blender-drawn
today, native after").

A native Properties tab shows only its described sections, so an add-on's own panels (Fast64's
on the Object tab) were never drawn. Now the native tab ends with a row naming them ("Bench
Panels: 1 panel") and "Show in Blender's Layout"; the tab then shows as Blender lays it out, the
add-on's panel included, with "Back to Touch's Layout" at its top.

The layout reader (first version, `sharit_layout_reader.cc`) shows an add-on's panel natively
when it reads every button of it; the row counts the others.

The test's own add-on (a legacy one-file add-on in the user's add-ons folder, enabled and removed
by the test), two panels in the Object tab (`bl_context = 'object'`): "Bench Read Panel", the
object's Pass Index and a label (the reader reads it whole: a native section), and "Bench
Blender Panel", a popover button (the reader's first version reads no popover: left to
Blender's layout). Blender draws an add-on's panel where its own `panel_add_check` (`area.cc`)
says: its context, the workspace's add-on filter, its poll."""

import test_property_fields as pf

import os

import test_row_actions as ra

MODULE = "sharit_bench_panels_addon"
SOURCE = '''bl_info = {"name": "Bench Panels", "blender": (4, 2, 0), "category": "Object"}
import bpy


class SHARIT_BENCH_PT_read(bpy.types.Panel):
    bl_label = "Bench Read Panel"
    bl_space_type = 'PROPERTIES'
    bl_region_type = 'WINDOW'
    bl_context = 'object'

    def draw(self, context):
        self.layout.label(text="Read by Touch")
        self.layout.prop(context.object, "pass_index")
        self.layout.prop(context.object, "hide_render", text="Show in Renders", invert_checkbox=True)
        self.layout.template_ID(context.object, "active_material", new="material.new")
        row = self.layout.row(align=True)
        row.operator("object.select_all", text="Select All").action = 'SELECT'
        row.operator("object.select_all", text="", icon='X').action = 'DESELECT'


class SHARIT_BENCH_PT_blender(bpy.types.Panel):
    bl_label = "Bench Blender Panel"
    bl_space_type = 'PROPERTIES'
    bl_region_type = 'WINDOW'
    bl_context = 'object'

    def draw(self, context):
        self.layout.popover("VIEW3D_PT_shading")


def register():
    bpy.utils.register_class(SHARIT_BENCH_PT_read)
    bpy.utils.register_class(SHARIT_BENCH_PT_blender)


def unregister():
    bpy.utils.unregister_class(SHARIT_BENCH_PT_blender)
    bpy.utils.unregister_class(SHARIT_BENCH_PT_read)
'''

INSTALL = '''import os, addon_utils
_d = bpy.utils.user_resource('SCRIPTS', path="addons", create=True)
with open(os.path.join(_d, %r + ".py"), "w") as _f:
    _f.write(%r)
addon_utils.modules_refresh()
bpy.ops.preferences.addon_enable(module=%r)
result = %r in bpy.context.preferences.addons
''' % (MODULE, SOURCE, MODULE, MODULE)

REMOVE = '''import os, addon_utils
if %r in bpy.context.preferences.addons:
    bpy.ops.preferences.addon_disable(module=%r)
_p = os.path.join(bpy.utils.user_resource('SCRIPTS', path="addons"), %r + ".py")
if os.path.exists(_p):
    os.remove(_p)
addon_utils.modules_refresh()
result = %r in bpy.context.preferences.addons
''' % (MODULE, MODULE, MODULE, MODULE)


def _properties_list(b):
    return [v for v in b.find(cls="SKScrollView")
            if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]


def _blender_block(b, panel):
    """Blender's own drawing of `panel` in a Properties editor now (None: not drawn)."""
    for blk in b.blender_ui():
        if blk.get("area") == "PROPERTIES" and blk.get("panel") == panel:
            return blk
    return None


def _blender_button(b, text):
    for blk in b.blender_ui():
        if blk.get("area") != "PROPERTIES":
            continue
        for but in blk.get("buttons") or ():
            if but.get("text") == text and but.get("f"):
                return but
    return None


def test_an_add_ons_properties_panel_shows_in_blenders_layout_and_back(b):
    """The Object tab, the test's add-on enabled: the native tab names its panel; Show in
    Blender's Layout gives Blender's tab with the add-on's panel; Back to Touch's Layout gives the
    native tab again. Without the add-on the native tab has no such row."""
    b.py(REMOVE)
    try:
        ra._object_tab(b)
        assert not b.find(text="Add-ons", cls="SKSectionHeader", shown=False), \
            "an Add-ons row with no add-on's panel"
        assert b.py(INSTALL) is True, "the test's add-on did not enable"
        scroller = _properties_list(b)
        row = b.scroll_to(scroller, text="Bench Panels: 1 panel")
        assert row, "no row naming the add-on's panel"
        button = b.scroll_to(scroller, ident="addons.show_blender_layout")
        b.tap(button)
        b.wait_until(lambda: _blender_block(b, "SHARIT_BENCH_PT_blender") is not None, timeout=8.0,
                     what="Blender's Object tab with the add-on's panel")
        b.wait_until(lambda: not b.find(text="Transform", cls="SKSectionHeader"), timeout=5.0,
                     what="the native tab gone")
        b.wait_until(lambda: _blender_button(b, "Back to Touch's Layout") is not None, timeout=5.0,
                     what="Back to Touch's Layout at the top of Blender's tab")
        back = _blender_button(b, "Back to Touch's Layout")
        x, y, w, h = back["f"]
        b.tap((x + w / 2.0, y + h / 2.0))
        b.wait_for(timeout=8.0, text="Transform", cls="SKSectionHeader")
        assert b.scroll_to(_properties_list(b), text="Bench Panels: 1 panel")
    finally:
        b.py(REMOVE)


def test_an_add_ons_panel_the_reader_reads_is_a_native_section_that_edits(b):
    """The test's add-on enabled: "Bench Read Panel" is a native section of the Object tab (its
    label, its Pass Index as a number field), and the field sets the object's Pass Index."""
    b.py(REMOVE)
    try:
        assert b.py(INSTALL) is True, "the test's add-on did not enable"
        ra._object_tab(b)
        scroller = _properties_list(b)
        header = b.scroll_to(scroller, text="Bench Read Panel", cls="SKSectionHeader")
        if header.get("v") != "Expanded":
            b.tap(header)
        assert b.scroll_to(scroller, text="Read by Touch")
        try:
            field = b.scroll_to(scroller, text="Pass Index", cls="SKNumberField")
        except AssertionError:
            near = [(v.cls, v.text, v.get("id")) for v in b.find(inside=scroller)
                    if v.cls.startswith("SK") and v.cls not in ("SKSectionHeader",)][-14:]
            raise AssertionError("no Pass Index field; last views: %r" % near)
        b.py("bpy.context.object.pass_index = 0\nresult = 0")
        pf._pad(b, field, ["7", "Done"])
        b.wait_until(lambda: b.py("result = bpy.context.object.pass_index") == 7,
                     what="Pass Index 7 from the add-on's native section")
        assert not b.find(text="Bench Blender Panel", cls="SKSectionHeader", shown=False), \
            "a panel the reader can't read whole shown natively"
        # `invert_checkbox=True`: on while hide_render is off; a tap sets hide_render.
        b.py("bpy.context.object.hide_render = False\nresult = 0")
        renders = b.scroll_to(scroller, text="Show in Renders", cls="SKSwitch")
        assert renders.get("v") in ("1", "On", "on", True), "Show in Renders not on: %r" % {k: v for k, v in renders.items() if k not in ("id", "hit", "w", "p", "a", "i", "vis", "c", "l", "ctl", "f")}
        b.tap(renders, settle=0.6)
        b.wait_until(lambda: b.py("result = bpy.context.object.hide_render") is True,
                     what="the inverted switch sets hide_render")
        b.py("bpy.context.object.hide_render = False\nresult = 0")
        # `template_ID`: the object's material as the engine's data-block picker.
        name = b.py("result = bpy.context.object.active_material.name")
        # A row of operators, as Blender laid it out: side by side, the icon-only one narrow.
        b.scroll_to(scroller, text="Select All", cls="SKButton")
        ops = sorted(b.find(ident="op:object.select_all", inside=scroller), key=lambda v: v.frame[0])
        assert len(ops) == 2, ops
        assert abs(ops[0].center[1] - ops[1].center[1]) < 2.0, "not on one line: %r" % ops
        assert ops[0].frame[2] > ops[1].frame[2] * 2, "the icon-only button not narrow: %r" % ops
        try:
            b.scroll_to(scroller, text=name)
        except AssertionError:
            sw = b.one(text="Show in Renders", cls="SKSwitch", shown=False)
            below = sorted([(v.frame[1], v.cls, v.text) for v in b.find(inside=scroller)
                            if v.frame[1] > sw.frame[1] and v.cls.startswith("SK")])[:12]
            raise AssertionError("no picker showing %s; below the switch: %r" % (name, below))
    finally:
        b.py(REMOVE)

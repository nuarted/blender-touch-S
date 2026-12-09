# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An add-on's panels in a Properties tab are reachable in Touch (the user, 12-08: "Blender-drawn
today, native after").

A native Properties tab shows only its described sections, so an add-on's own panels (Fast64's
on the Object tab) were never drawn. Now the native tab ends with a row naming them ("Bench
Panels: 1 panel") and "Show in Blender's Layout"; the tab then shows as Blender lays it out, the
add-on's panel included, with "Back to Touch's Layout" at its top.

The test's own add-on (a legacy one-file add-on in the user's add-ons folder, enabled and removed
by the test): one panel in the Object tab (`bl_context = 'object'`), drawing the object's Pass
Index. Blender draws an add-on's panel where its own `panel_add_check` (`area.cc`) says: its
context, the workspace's add-on filter, its poll."""

import os

import test_row_actions as ra

MODULE = "sharit_bench_panels_addon"
SOURCE = '''bl_info = {"name": "Bench Panels", "blender": (4, 2, 0), "category": "Object"}
import bpy


class SHARIT_BENCH_PT_one(bpy.types.Panel):
    bl_label = "Bench Add-on Panel"
    bl_space_type = 'PROPERTIES'
    bl_region_type = 'WINDOW'
    bl_context = 'object'

    def draw(self, context):
        self.layout.prop(context.object, "pass_index")


def register():
    bpy.utils.register_class(SHARIT_BENCH_PT_one)


def unregister():
    bpy.utils.unregister_class(SHARIT_BENCH_PT_one)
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
        b.wait_until(lambda: _blender_block(b, "SHARIT_BENCH_PT_one") is not None, timeout=8.0,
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

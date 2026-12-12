# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An add-on's sidebar panel tagged for a mode shows in that mode only, as Blender shows it
(interface, 12-09; a fault in what shipped in 1.03).

Blender's rule (`panel_add_check` in `area.cc`, with the 3D view sidebar's contexts,
`ED_view3d_buttons_contexts`): a panel whose `bl_context` is set ("mesh_edit") is drawn only
while the mode is that one; a panel without one, in every mode. In 1.03 the dock rail's list of
add-on categories (`sharit_addon_sidebar.cc`) and the layout reader's read of a category
(`sharit_panels.mm`) skipped the rule: a category whose only panels were for Edit Mode was a tab
in Object Mode that opened empty, and a mode's panel showed in every mode.

The add-on is the test's own (one text file in the user's add-ons folder), two categories:
- "SHARiT Edit Only": one panel tagged for Edit Mesh (the scene's Start Frame).
- "SHARiT Mixed": one panel without a tag (the scene's End Frame) and one tagged for Edit Mesh
  (the scene's Frame Step).
Each panel reads whole, so a tap shows it natively in the dock (`test_addon_sidebar_native.py`)."""

import time

import test_addon_sidebar as sidebar

MODULE = "sharit_test_panels_mode"
EDIT_ONLY = "SHARiT Edit Only"
MIXED = "SHARiT Mixed"
ADDON_SOURCE = '''
bl_info = {"name": "SHARiT Test Panels Mode", "blender": (5, 0, 0), "category": "3D View"}
import bpy


class VIEW3D_PT_sharit_mode_edit_only(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_context = "mesh_edit"
    bl_label = "Edit Only Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_start")


class VIEW3D_PT_sharit_mode_untagged(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_label = "Untagged Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_end")


class VIEW3D_PT_sharit_mode_mixed_edit(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_context = "mesh_edit"
    bl_label = "Edit Mode Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_step")


_classes = (VIEW3D_PT_sharit_mode_edit_only, VIEW3D_PT_sharit_mode_untagged,
            VIEW3D_PT_sharit_mode_mixed_edit)


def register():
    for c in _classes:
        bpy.utils.register_class(c)


def unregister():
    for c in reversed(_classes):
        bpy.utils.unregister_class(c)
''' % (EDIT_ONLY, MIXED, MIXED)

ENABLE = ("import addon_utils, os\n"
          "_d = bpy.utils.user_resource('SCRIPTS', path='addons', create=True)\n"
          "open(os.path.join(_d, %r), 'w').write(%r)\n"
          "addon_utils.modules_refresh()\n"
          "addon_utils.enable(%r, default_set=True)\n"
          "result = %r in {a.module for a in bpy.context.preferences.addons}\n"
          % (MODULE + ".py", ADDON_SOURCE, MODULE, MODULE))
REMOVE = ("import addon_utils, os\n"
          "addon_utils.disable(%r, default_set=True)\n"
          "_p = os.path.join(bpy.utils.user_resource('SCRIPTS', path='addons'), %r)\n"
          "if os.path.exists(_p):\n    os.remove(_p)\n"
          "result = 1\n" % (MODULE, MODULE + ".py"))
OBJECT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
          "bpy.ops.object.mode_set(mode='OBJECT')\nresult = bpy.context.mode")
EDIT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
        "bpy.ops.object.mode_set(mode='EDIT')\nresult = bpy.context.mode")
HEADER = "SKSectionHeader"


def _tab_shown(b, category):
    return bool(sidebar.rail_tabs(b, text=category))


def _wait_tab(b, category, shown):
    # (The rail's list is kept half a second: a mode change shows in it after that.)
    b.wait_until(lambda: _tab_shown(b, category) == shown, timeout=6.0,
                 what="the %r tab %s the rail" % (category, "in" if shown else "out of"))


def _tap_tab(b, category):
    b.wait_until(lambda: sidebar.rail_tabs(b, text=category), timeout=6.0,
                 what="%r in the rail" % category)
    tab = sidebar.rail_tabs(b, text=category)[0]
    if not tab.reachable:
        b.scroll_to(b.first(cls="UIScrollView", inside=sidebar.rail(b)), text=category,
                    cls="SKTabButton")
        tab = sidebar.rail_tabs(b, text=category)[0]
    b.tap(tab, settle=0.8)


def _back_to_properties(b):
    b.tap(sidebar.rail_tabs(b, text="Object")[0], settle=0.8)


def test_a_category_whose_only_panels_are_for_edit_mode_is_no_tab_in_object_mode(b):
    b.reset()
    b.py(sidebar.HIDE)
    sidebar._open_properties(b)
    try:
        assert b.py(OBJECT) == "OBJECT"
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        # Object Mode: the untagged panel's category is a tab; the Edit-only one is not.
        _wait_tab(b, MIXED, True)
        time.sleep(0.8)
        assert not _tab_shown(b, EDIT_ONLY), \
            "the category whose only panel is for Edit Mode is a tab in Object Mode"
        # Edit Mode: it comes back, and its panel shows natively.
        assert b.py(EDIT) == "EDIT_MESH"
        _wait_tab(b, EDIT_ONLY, True)
        _tap_tab(b, EDIT_ONLY)
        b.wait_for(timeout=6.0, text="Edit Only Panel", cls=HEADER)
        _back_to_properties(b)
        # Object Mode again: gone again.
        assert b.py(OBJECT) == "OBJECT"
        _wait_tab(b, EDIT_ONLY, False)
    finally:
        b.py(OBJECT)
        b.py(REMOVE)


def test_a_panel_for_edit_mode_shows_in_edit_mode_only_and_an_untagged_one_in_every_mode(b):
    b.reset()
    b.py(sidebar.HIDE)
    sidebar._open_properties(b)
    try:
        assert b.py(OBJECT) == "OBJECT"
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        # Object Mode: the untagged panel, not the one for Edit Mode.
        _tap_tab(b, MIXED)
        b.wait_for(timeout=6.0, text="Untagged Panel", cls=HEADER)
        assert not b.find(text="Edit Mode Panel", cls=HEADER, shown=False), \
            "the panel for Edit Mode shows in Object Mode"
        assert b.py(sidebar.SIDEBAR)[0] is False, "Blender's sidebar opened"
        _back_to_properties(b)
        # Edit Mode: both, in Blender's order. (The rail settled first: the Edit-only category
        # joins it, and the tabs move.)
        assert b.py(EDIT) == "EDIT_MESH"
        _wait_tab(b, EDIT_ONLY, True)
        time.sleep(0.6)
        _tap_tab(b, MIXED)
        b.wait_for(timeout=6.0, text="Edit Mode Panel", cls=HEADER)
        assert b.find(text="Untagged Panel", cls=HEADER, shown=False), \
            "the untagged panel is gone in Edit Mode"
        _back_to_properties(b)
    finally:
        b.py(OBJECT)
        b.py(REMOVE)

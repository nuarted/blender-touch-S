# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An add-on's sidebar category the layout reader reads whole shows natively in the dock
(interface with editors, 12-08; the user's "Blender-drawn today, native after", the native
half).

Editors' dock tab for an add-on's category (`test_addon_sidebar.py`) opens Blender's own sidebar
on it. When the reader (`sharit_layout_reader.cc`) reads every panel of the category whole, the
same tap shows them in the dock's Properties as native sections instead, read and run in the main
3D view's sidebar region, as Blender draws and runs them there.

The add-on's tab stays selected while its panels show, as any tab of the rail (iOS's tab bars);
another tab gives Properties back.

The add-on is the test's own (a legacy one-file add-on in the user's add-ons folder): one panel
in a category of its own (`bl_region_type = 'UI'`, `bl_category`), the object's Pass Index and a
button that runs its operator, whose poll asks for the 3D view (`context.area.type`), as many
sidebar operators do."""

import time

import test_addon_sidebar as sidebar
import test_property_fields as pf

MODULE = "sharit_test_sidebar_native"
CATEGORY = "SHARiT Native"
ADDON_SOURCE = '''
bl_info = {"name": "SHARiT Test Sidebar Native", "blender": (5, 0, 0), "category": "3D View"}
import bpy


class SHARIT_OT_test_native_bump(bpy.types.Operator):
    bl_idname = "sharit_test.native_bump"
    bl_label = "Bump"
    bl_options = {'REGISTER'}

    @classmethod
    def poll(cls, context):
        return context.area is not None and context.area.type == 'VIEW_3D'

    def execute(self, context):
        context.scene["sharit_test_native_bump"] = context.scene.get("sharit_test_native_bump", 0) + 1
        return {'FINISHED'}


class VIEW3D_PT_sharit_test_native(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_label = "SHARiT Native Panel"

    def draw(self, context):
        self.layout.prop(context.object, "pass_index")
        self.layout.operator("sharit_test.native_bump", text="Bump")


def register():
    bpy.utils.register_class(SHARIT_OT_test_native_bump)
    bpy.utils.register_class(VIEW3D_PT_sharit_test_native)


def unregister():
    bpy.utils.unregister_class(VIEW3D_PT_sharit_test_native)
    bpy.utils.unregister_class(SHARIT_OT_test_native_bump)
''' % CATEGORY

ENABLE = ("import addon_utils, os\n"
          "_d = bpy.utils.user_resource('SCRIPTS', path='addons', create=True)\n"
          "open(os.path.join(_d, %r), 'w').write(%r)\n"
          "addon_utils.modules_refresh()\n"
          "addon_utils.enable(%r, default_set=True)\n"
          "bpy.context.scene['sharit_test_native_bump'] = 0\n"
          "result = %r in {a.module for a in bpy.context.preferences.addons}\n"
          % (MODULE + ".py", ADDON_SOURCE, MODULE, MODULE))
REMOVE = ("import addon_utils, os\n"
          "addon_utils.disable(%r, default_set=True)\n"
          "_p = os.path.join(bpy.utils.user_resource('SCRIPTS', path='addons'), %r)\n"
          "if os.path.exists(_p):\n    os.remove(_p)\n"
          "result = 1\n" % (MODULE, MODULE + ".py"))
BUMPS = "result = bpy.context.scene.get('sharit_test_native_bump', 0)"


def _tab(b):
    b.wait_until(lambda: sidebar.rail_tabs(b, text=CATEGORY), timeout=6.0,
                 what="%r in the rail" % CATEGORY)
    tab = sidebar.rail_tabs(b, text=CATEGORY)[0]
    if not tab.reachable:
        b.scroll_to(b.first(cls="UIScrollView", inside=sidebar.rail(b)), text=CATEGORY,
                    cls="SKTabButton")
        tab = sidebar.rail_tabs(b, text=CATEGORY)[0]
    return tab


def test_an_add_ons_sidebar_category_read_whole_shows_natively_in_the_dock(b):
    b.py(sidebar.HIDE)
    sidebar._open_properties(b)
    try:
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        b.tap(_tab(b), settle=0.8)
        b.wait_for(timeout=6.0, text="SHARiT Native Panel", cls="SKSectionHeader")
        assert b.py(sidebar.SIDEBAR)[0] is False, "Blender's sidebar opened for a category read whole"
        # Its button runs the add-on's operator, in the 3D view's sidebar (its poll passes).
        b.tap(b.one(text="Bump", cls="SKButton"), settle=0.6)
        b.wait_until(lambda: b.py(BUMPS) == 1, timeout=5.0,
                     what="the add-on's Bump run from the dock")
        # Its Pass Index sets the object's.
        b.py("bpy.context.object.pass_index = 0\nresult = 0")
        pf._pad(b, b.one(text="Pass Index", cls="SKNumberField"), ["4", "Done"])
        b.wait_until(lambda: b.py("result = bpy.context.object.pass_index") == 4,
                     what="Pass Index 4 from the dock")
        # Another tab (Object): Properties' own again, the add-on's no longer selected.
        b.tap(sidebar.rail_tabs(b, text="Object")[0], settle=0.8)
        b.wait_until(lambda: not b.find(text="SHARiT Native Panel", cls="SKSectionHeader"),
                     timeout=6.0, what="Properties' own tab back")
        time.sleep(0.3)
        assert b.py(sidebar.SIDEBAR)[0] is False
    finally:
        b.py(REMOVE)
        b.py(sidebar.HIDE)

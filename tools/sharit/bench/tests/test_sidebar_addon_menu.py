# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The native 3D sidebar's add-on categories are behind one More button at the tab row's end
(interface, 12-09; the user: "if we have a bunch of add-ons ... we can't just have the top bar
really, really long ... if I choose it, it replaces the sidebar").

Wanted:
- The tab row holds only the categories with a panel of Blender's own; add-ons don't change its
  tabs or their widths.
- The More button shows while an add-on has a category for this mode. Its menu: "Default", then
  each add-on category; one for another mode is not listed.
- Choosing a category shows its panels, its name standing in the tab row's place. "Default"
  brings back the tab row at the tab that was open before.
- The choice is Blender's (the region's active category): it survives closing and opening the
  sidebar.

The add-on is the test's own (one text file in the user's add-ons folder): categories "SHARiT
Alpha" and "SHARiT Beta" (each one panel with one setting, read whole), and "SHARiT Edit Mode"
(a panel tagged for Edit Mesh)."""

import time

from test_sidebar_blender_buttons import EDIT, N_OPEN, OBJECT, _open_sidebar

MODULE = "sharit_test_sidebar_menu"
ALPHA, BETA, EDIT_ONLY = "SHARiT Alpha", "SHARiT Beta", "SHARiT Edit Mode"
ADDON_SOURCE = '''
bl_info = {"name": "SHARiT Test Sidebar Menu", "blender": (5, 0, 0), "category": "3D View"}
import bpy


class VIEW3D_PT_sharit_menu_alpha(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_label = "Alpha Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_start")


class VIEW3D_PT_sharit_menu_beta(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_label = "Beta Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_end")


class VIEW3D_PT_sharit_menu_edit(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_context = "mesh_edit"
    bl_label = "Edit Mode Panel"

    def draw(self, context):
        self.layout.prop(context.scene, "frame_step")


_classes = (VIEW3D_PT_sharit_menu_alpha, VIEW3D_PT_sharit_menu_beta, VIEW3D_PT_sharit_menu_edit)


def register():
    for c in _classes:
        bpy.utils.register_class(c)


def unregister():
    for c in reversed(_classes):
        bpy.utils.unregister_class(c)
''' % (ALPHA, BETA, EDIT_ONLY)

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
# (The choice is Blender's record of the tabs chosen, `ARegion.panels_category_active`, which
# Python doesn't reach: `active_panel_category` asks the region's last layout, and the native
# panel's region isn't laid out. So it is read from what the panel shows.)


def _tabs(b):
    """The tab row's tabs: their names and frames."""
    strip = b.one(ident="view3d-sidebar.tabs")
    return [(v.get("t") or v.get("l"), tuple(v.frame))
            for v in b.find(cls="SKTabButton", inside=strip, shown=False)]


def _pick(b, name):
    """`name` picked in the More button's menu (the system's pull-down: `b.system_menu`, which
    checks that a touch reaches the button and runs the item's own action)."""
    b.system_menu(b.one(ident="view3d-sidebar.more"), pick=name)
    time.sleep(0.6)


def _menu(b):
    """The More menu's rows, top to bottom, flattened through its inline sections: (title, on)."""
    out = []

    def walk(items):
        for i in items:
            if i.get("children"):
                walk(i["children"])
            elif i.get("title"):
                out.append((i["title"], bool(i.get("on"))))
    walk(b.system_menu(b.one(ident="view3d-sidebar.more")))
    return out


def _headers(b):
    side = b.one(ident="view3d-sidebar")
    return {v.get("t") for v in b.find(cls="SKSectionHeader", inside=side, shown=False)}


def test_add_ons_are_behind_the_more_button_and_replace_the_sidebar_when_chosen(b):
    b.reset()
    b.py(REMOVE)
    assert b.py(OBJECT) == "OBJECT"
    _open_sidebar(b)
    time.sleep(0.6)
    before = _tabs(b)
    assert [t for t, _ in before][:3] == ["Item", "Tool", "View"], before
    assert not b.find(ident="view3d-sidebar.more"), "a More button with no add-on"
    try:
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        more = b.wait_for(ident="view3d-sidebar.more", timeout=6.0)
        assert more.frame[2] >= 44.0 - 0.5 and more.frame[3] >= 44.0 - 0.5, more.frame
        time.sleep(0.6)
        # The tab row: the same tabs, the same widths.
        after = _tabs(b)
        assert [t for t, _ in after] == [t for t, _ in before], (before, after)
        assert all(abs(f0[2] - f1[2]) <= 0.5 for (_, f0), (_, f1) in zip(before, after)), \
            (before, after)
        # The menu: Default (checked), then the two categories for Object Mode, not Edit Mode's.
        assert _menu(b) == [("Default", True), (ALPHA, False), (BETA, False)], _menu(b)

        # View, then Alpha: its panel and its name in the row's place.
        b.tap(b.one(text="View", cls="SKTabButton", inside=b.one(ident="view3d-sidebar.tabs")),
              settle=0.6)
        _pick(b, ALPHA)
        b.wait_for(text="Alpha Panel", cls="SKSectionHeader", timeout=5.0)
        title = b.one(ident="view3d-sidebar.title")
        assert (title.get("t") or title.get("l")) == ALPHA, title
        assert not b.find(ident="view3d-sidebar.tabs"), "the tab row still shows beside a choice"
        assert (b.one(ident="view3d-sidebar.more").get("v") or "") == ALPHA
        assert _menu(b) == [("Default", False), (ALPHA, True), (BETA, False)], _menu(b)

        # Closed and opened: still Alpha.
        b.key("n")
        b.wait_gone(timeout=6.0, ident="view3d-sidebar")
        _open_sidebar(b)
        b.wait_for(text="Alpha Panel", cls="SKSectionHeader", timeout=5.0)
        title = b.one(ident="view3d-sidebar.title")
        assert (title.get("t") or title.get("l")) == ALPHA, title

        # Beta, then Default: back to View, the tab row as before.
        _pick(b, BETA)
        b.wait_for(text="Beta Panel", cls="SKSectionHeader", timeout=5.0)
        assert "Alpha Panel" not in _headers(b)
        _pick(b, "Default")
        # (View's own panels: its 3D Cursor.)
        b.wait_for(text="3D Cursor", cls="SKSectionHeader", timeout=5.0)
        b.wait_for(ident="view3d-sidebar.tabs", timeout=5.0)
        assert not b.find(ident="view3d-sidebar.title")

        # Edit Mode: its own category is listed and chosen; back in Object Mode it has nothing,
        # so the sidebar is back at Default (Blender's tabs, the latest chosen: View).
        assert b.py(EDIT) == "EDIT_MESH"
        b.wait_until(lambda: EDIT_ONLY in [t for t, _ in _menu(b)], timeout=5.0,
                     what="Edit Mode's category in the menu")
        _pick(b, EDIT_ONLY)
        b.wait_for(text="Edit Mode Panel", cls="SKSectionHeader", timeout=5.0)
        assert b.py(OBJECT) == "OBJECT"
        b.wait_for(ident="view3d-sidebar.tabs", timeout=5.0)
        b.wait_for(text="3D Cursor", cls="SKSectionHeader", timeout=5.0)
        assert not b.find(ident="view3d-sidebar.title")
        assert _menu(b)[0] == ("Default", True), _menu(b)
    finally:
        b.py(REMOVE)
        b.py(OBJECT)
        if any(b.py(N_OPEN)):
            b.key("n")

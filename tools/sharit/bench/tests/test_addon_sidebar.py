"""An add-on's sidebar category is a button in the dock's tab rail (editors, 12-08).

The user, 12-08: "Blender-drawn today, native after". An add-on's panels must be reachable in
Touch today, drawn by Blender, after a tap. Before this, an add-on's N-sidebar tabs (Fast64's
Fast64, SM64, Z64, MK64) could only be reached from Editors > Blender's Own > Blender's Sidebar,
which no tester found.

Wanted:
- Each category of the main editor's sidebar that only add-ons fill gets a 44 pt button in the
  dock's tab rail, named after the category.
- A tap opens Blender's own sidebar on that category (`panel_category_active_set` plus the
  sidebar shown, as Editors > Blender's Sidebar does), and the add-on's button there works.
- A second tap closes the sidebar.
- Disabled, the add-on's button leaves the rail. With no add-on there is none
  (`sharit_addon_sidebar.cc`).

The add-on is the test's own, written into the user's add-ons folder: one panel in a category of
its own (Blender's `bpy.types.Panel`, `bl_region_type = 'UI'`, `bl_category`), with one tall
button that runs its operator. The panel has no header, so the button stands at the sidebar's
top."""

import time

MODULE = "sharit_test_sidebar"
CATEGORY = "SHARiT Test"
RAIL = "SKTabRail"

ADDON_SOURCE = '''
bl_info = {"name": "SHARiT Test Sidebar", "blender": (5, 0, 0), "category": "3D View"}
import bpy


class SHARIT_OT_test_bump(bpy.types.Operator):
    bl_idname = "sharit_test.bump"
    bl_label = "Bump"
    bl_options = {'REGISTER'}

    def execute(self, context):
        context.scene["sharit_test_bump"] = context.scene.get("sharit_test_bump", 0) + 1
        return {'FINISHED'}


class VIEW3D_PT_sharit_test(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = %r
    bl_label = "SHARiT Test"
    bl_options = {'HIDE_HEADER'}

    def draw(self, context):
        col = self.layout.column()
        col.scale_y = 4.0
        col.operator("sharit_test.bump", text="Bump")
        # (interface, with editors, 12-08) The panel holds a popover, which the layout reader
        # declines, so this category stays Blender's sidebar: the fallback this test is about.
        # A category the reader reads whole shows natively in the dock instead:
        # test_addon_sidebar_native.py. (At the panel's end: Bump stays at its top.)
        self.layout.popover("VIEW3D_PT_shading")


def register():
    bpy.utils.register_class(SHARIT_OT_test_bump)
    bpy.utils.register_class(VIEW3D_PT_sharit_test)


def unregister():
    bpy.utils.unregister_class(VIEW3D_PT_sharit_test)
    bpy.utils.unregister_class(SHARIT_OT_test_bump)
''' % CATEGORY

ENABLE = ("import addon_utils, os\n"
          "_d = bpy.utils.user_resource('SCRIPTS', path='addons', create=True)\n"
          "open(os.path.join(_d, %r), 'w').write(%r)\n"
          "addon_utils.modules_refresh()\n"
          "addon_utils.enable(%r, default_set=True)\n"
          "bpy.context.scene['sharit_test_bump'] = 0\n"
          "result = %r in {a.module for a in bpy.context.preferences.addons}\n"
          % (MODULE + ".py", ADDON_SOURCE, MODULE, MODULE))
DISABLE = ("import addon_utils\naddon_utils.disable(%r, default_set=True)\n"
           "result = %r in {a.module for a in bpy.context.preferences.addons}\n" % (MODULE, MODULE))
REMOVE = ("import addon_utils, os\n"
          "addon_utils.disable(%r, default_set=True)\n"
          "_p = os.path.join(bpy.utils.user_resource('SCRIPTS', path='addons'), %r)\n"
          "if os.path.exists(_p):\n    os.remove(_p)\n"
          "result = 1\n" % (MODULE, MODULE + ".py"))
# The main 3D view's sidebar: shown (Blender's flag and a real size) and its category.
SIDEBAR = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
           "         key=lambda a: a.width * a.height)\n"
           "_r = next(r for r in _a.regions if r.type == 'UI')\n"
           "result = [_a.spaces.active.show_region_ui and _r.width > 20, _r.active_panel_category,\n"
           "          _r.x, _r.y, _r.width, _r.height]\n")
# Blender's default (Preferences > Interface > Region Overlap): the sidebar is laid out in the
# room the native controls leave, beside the dock's rail. (Off, Blender puts it at the view's
# right edge, under the dock: a fault of the frame's, both for this button and for Editors >
# Blender's Sidebar.)
OVERLAP = ("_p = bpy.context.preferences.system\nresult = _p.use_region_overlap\n"
           "_p.use_region_overlap = %r\n")
HIDE = ("for _a in bpy.context.window.screen.areas:\n"
        "    if _a.type == 'VIEW_3D':\n        _a.spaces.active.show_region_ui = False\n"
        "result = 1\n")


def rail(b):
    """The dock's tab rail (the 3D view's sidebar has a tab strip of the same kind)."""
    return next(v for v in b.find(cls=RAIL, shown=False) if v.get("id") != "view3d-sidebar.tabs")


def rail_tabs(b, **how):
    """The rail's tab buttons that fit `how`, scrolled out of sight too."""
    return b.find(cls="SKTabButton", inside=rail(b), shown=False, **how)


def _open_properties(b):
    if not b.dock_tabs():
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_until(lambda: b.dock_tabs(), what="the dock's tabs")
    time.sleep(0.6)


def _addon_tab(b, timeout=6.0):
    """The add-on's button in the rail, scrolled into reach."""
    b.wait_until(lambda: rail_tabs(b, text=CATEGORY), timeout=timeout,
                 what="the add-on's button in the rail")
    tab = rail_tabs(b, text=CATEGORY)[0]
    if not tab.reachable:
        b.scroll_to(b.first(cls="UIScrollView", inside=rail(b)), text=CATEGORY,
                    cls="SKTabButton")
        tab = rail_tabs(b, text=CATEGORY)[0]
    return tab


def test_an_add_ons_sidebar_category_is_a_dock_button_that_opens_blenders_sidebar(b):
    b.py(HIDE)
    overlap = b.py(OVERLAP % True)
    _open_properties(b)
    assert not rail_tabs(b, text=CATEGORY)
    try:
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        tab = _addon_tab(b)
        assert tab.frame[3] >= 44.0 - 0.5, "the add-on's button is %.1f pt high" % tab.frame[3]

        # The tap: Blender's sidebar on the add-on's category.
        b.tap(tab, settle=0.6)
        # (interface, with editors, 12-08) Not read natively into the dock (its popover): read
        # natively, its Bump would be a native button in the dock.
        assert not b.find(text="Bump", cls="SKButton"), \
            "the category was read natively into the dock, not left to Blender's sidebar"
        b.wait_until(lambda: b.py(SIDEBAR)[:2] == [True, CATEGORY], timeout=6.0,
                     what="Blender's sidebar shown on %r" % CATEGORY)
        time.sleep(0.5)
        # Its button, drawn by Blender: no header, so it stands at the sidebar's top (4 rows tall,
        # 20 px a row at the interface's scale); a tap at its middle runs it.
        shown, cat, x, y, w, h = b.py(SIDEBAR)
        rail_view = rail(b)
        right = b.region_point(x + w, y)[0]
        assert right <= rail_view.frame[0] + 0.5, (
            "Blender's sidebar ends at %.0f pt, under the dock's rail (%.0f pt)" % (right, rail_view.frame[0]))
        unit = b.py("result = bpy.context.preferences.system.ui_scale * 20.0")
        point = b.region_point(x + w * 0.4, y + h - 2.5 * unit)
        b.tap(point, settle=0.4)
        b.wait_until(lambda: b.py("result = bpy.context.scene.get('sharit_test_bump', 0)") == 1,
                     timeout=5.0, what="the add-on's Bump run by a tap in Blender's sidebar")

        # A second tap on the dock's button closes the sidebar again.
        b.tap(_addon_tab(b), settle=0.6)
        b.wait_until(lambda: b.py(SIDEBAR)[0] is False, timeout=6.0,
                     what="Blender's sidebar closed by the second tap")

        # Disabled, the add-on's button goes.
        assert b.py(DISABLE) is False
        b.wait_until(lambda: not rail_tabs(b, text=CATEGORY),
                     timeout=6.0, what="the add-on's button gone from the rail")
    finally:
        b.py(REMOVE)
        b.py(HIDE)
        b.py(OVERLAP % overlap)


def test_with_region_overlap_off_blenders_sidebar_still_stands_beside_the_dock(b):
    """Preferences > Interface > Region Overlap off: in Touch the 3D view runs on under the native
    controls, so a sidebar laid out beside the view (not over it) stood at the view's right edge,
    under the dock, and a tester who had switched it off saw an add-on that did nothing. The 3D
    view's side regions overlap in Touch whatever the preference says (`area.cc`,
    `ED_region_is_overlap`), so the frame lays Blender's sidebar in the room the native controls
    leave: left of the dock's rail, by the add-on's button and by Editors > Blender's Sidebar
    alike, and its button runs."""
    b.py(HIDE)
    overlap = b.py(OVERLAP % False)
    _open_properties(b)
    try:
        assert b.py(ENABLE) is True, "the test's add-on is not enabled"
        b.tap(_addon_tab(b), settle=0.6)
        b.wait_until(lambda: b.py(SIDEBAR)[:2] == [True, CATEGORY], timeout=6.0,
                     what="Blender's sidebar shown on %r" % CATEGORY)
        time.sleep(0.8)
        shown, cat, x, y, w, h = b.py(SIDEBAR)
        rail_view = rail(b)
        right = b.region_point(x + w, y)[0]
        assert right <= rail_view.frame[0] + 0.5, (
            "Blender's sidebar ends at %.0f pt, under the dock's rail (%.0f pt)" % (right, rail_view.frame[0]))
        unit = b.py("result = bpy.context.preferences.system.ui_scale * 20.0")
        b.tap(b.region_point(x + w * 0.4, y + h - 2.5 * unit), settle=0.4)
        b.wait_until(lambda: b.py("result = bpy.context.scene.get('sharit_test_bump', 0)") == 1,
                     timeout=5.0, what="the add-on's Bump run by a tap in Blender's sidebar")
        b.tap(_addon_tab(b), settle=0.6)
        b.wait_until(lambda: b.py(SIDEBAR)[0] is False, timeout=6.0,
                     what="Blender's sidebar closed by the second tap")

        # Editors > Sidebar (the 3D view's: the native panel, which leaves this category to
        # Blender's drawing): the same place.
        b.tap(b.one(text="Editors", cls="SKButton"), settle=0.8)
        b.tap(b.one(text="Sidebar", cls="SKOverlayRowCell"), settle=0.6)
        b.wait_until(lambda: b.py(SIDEBAR)[0] is True, timeout=6.0,
                     what="Blender's sidebar shown from the Editors list")
        time.sleep(0.8)
        shown, cat, x, y, w, h = b.py(SIDEBAR)
        right = b.region_point(x + w, y)[0]
        assert right <= rail_view.frame[0] + 0.5, (
            "from Editors, Blender's sidebar ends at %.0f pt, under the dock's rail (%.0f pt)"
            % (right, rail_view.frame[0]))
    finally:
        b.py(REMOVE)
        b.py(HIDE)
        b.py(OVERLAP % overlap)

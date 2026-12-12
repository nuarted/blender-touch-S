# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's Preferences, native (-=S=- 12-06, the user: "the preference window still looks like
blender in touch mode"; decision 40).

From Blender's sources (`space_userpref.py`): the sections are `Preferences.active_section`'s
items; Interface's panels are `USERPREF_PT_interface_*` (Display's `show_splash` is "Splash
Screen"), Viewport's `USERPREF_PT_viewport_*` (Display's `show_object_info` is "Object Info");
`USERPREF_HT_header` shows Save Preferences while `use_preferences_save` is off;
`USERPREF_MT_save_load` holds Auto-Save Preferences."""

import time

import prefs_steps as prefs

SECTIONS = ("p = bpy.context.preferences\n"
            "items = p.bl_rna.properties['active_section'].enum_items\n"
            "result = [i.name for i in items if i.identifier != 'KEYMAP' and\n"
            "          (i.identifier != 'EXPERIMENTAL' or p.view.show_developer_ui)]")
VIEW = "bpy.context.preferences.view"


def _flip_switch(b, text, prop):
    before = b.py("result = " + prop)
    switch = b.scroll_to(b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL)),
                         text=text, cls="SKSwitch")
    b.tap(switch, settle=0.6)
    b.wait_until(lambda: b.py("result = " + prop) != before, what="%s switched by a tap" % text)
    return before


def _put_back(b, *props):
    """Each preference (`bpy.context.preferences.<owner>.<name>`) as Blender ships it (its RNA
    default), and saved if one was not. Every test here that changes a preference ends with it,
    not with the value the copy held before: a run cut between the change and its putting back
    leaves the change, Blender saves it, and a test that read its "before" from the copy would
    carry it on for ever (copy 3's Global Undo, 12-08; copy 2's Wire color, 12-09).
    (editors, 12-09, the master's word.)"""
    code = "_changed = []\n"
    for prop in props:
        owner, name = prop.rsplit(".", 1)
        code += ("_r = %s.bl_rna.properties[%r]\n"
                 "_d = tuple(_r.default_array) if getattr(_r, 'is_array', False) else _r.default\n"
                 "_v = %s\n"
                 "if (tuple(_v) if getattr(_r, 'is_array', False) else _v) != _d:\n"
                 "    setattr(%s, %r, _d)\n"
                 "    _changed.append(%r)\n") % (owner, name, prop, owner, name, prop)
    code += "if _changed:\n    bpy.ops.wm.save_userpref()\nresult = _changed\n"
    return b.py(code)


def test_preferences_is_a_native_sheet_with_blenders_sections(b):
    """The Preferences button opens the native sheet: a sidebar of Blender's sections in its
    order, Interface's panels as native rows (Resolution Scale), and Done closes it. No Blender
    window opens."""
    b.py("bpy.context.preferences.active_section = 'INTERFACE'")
    prefs.open_native(b)
    try:
        names = b.py(SECTIONS)
        shown = [v.text for v in b.find(cls="UILabel", inside=b.one(ident=prefs.SIDEBAR))]
        for name in names[:6]:
            assert name in shown, "%r is not in the sidebar: %r" % (name, shown)
        # (The Keymap waits for the keyboard and shortcut work, a later release: the user, 12-06.)
        assert "Keymap" not in shown, "the sidebar shows Keymap"
        b.wait_for(text="Resolution Scale", timeout=5.0)
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
    finally:
        prefs.close_native(b)


def test_a_switch_in_interface_sets_the_preference(b):
    """Interface > Display > Splash Screen: a tap sets `view.show_splash`, as Blender's own
    checkbox does; a second tap puts it back."""
    b.py("bpy.context.preferences.active_section = 'INTERFACE'")
    prefs.open_native(b)
    try:
        before = _flip_switch(b, "Splash Screen", VIEW + ".show_splash")
        _flip_switch(b, "Splash Screen", VIEW + ".show_splash")
        assert b.py("result = " + VIEW + ".show_splash") == before
    finally:
        prefs.close_native(b)
        _put_back(b, VIEW + ".show_splash")


def test_viewport_is_native_too(b):
    """The sidebar's Viewport: its panels as native rows; Display > Object Info sets
    `view.show_object_info`."""
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Viewport")
        b.wait_for(text="Limit Size", shown=False, timeout=5.0)  # (Further down: Textures.)
        before = _flip_switch(b, "Object Info", VIEW + ".show_object_info")
        _flip_switch(b, "Object Info", VIEW + ".show_object_info")
        assert b.py("result = " + VIEW + ".show_object_info") == before
        assert b.py("result = bpy.context.preferences.active_section") == "VIEWPORT"
    finally:
        prefs.close_native(b)
        _put_back(b, VIEW + ".show_object_info")


def test_a_section_not_native_yet_opens_blenders_own(b):
    """Developer Tools (not native yet; every section shown without Developer Extras is, since
    12-07): its sidebar row opens Blender's own Preferences at Developer Tools, so no setting is
    out of reach. That window shows that
    section only (the user, 12-07: from Blender's own list "even if I go back up to interface
    or viewport ... it never goes back to liquid glass"): its sections' list, Blender's
    navigation bar, is not drawn; Done closes it and the native sheet is back."""
    prefs.open_blender(b, "Developer Tools")
    try:
        assert b.py("result = bpy.context.preferences.active_section") == "DEVELOPER_TOOLS"
        time.sleep(0.8)
        nav = [blk for blk in b.blender_ui()
               if blk.get("area") == "PREFERENCES" and blk.get("region") == "NAVIGATION_BAR" and
               any(but.get("shown") for but in blk.get("buttons", []))]
        regions = b.py("result = [r.width for w in bpy.context.window_manager.windows[1:]\n"
                       "          for a in w.screen.areas if a.type == 'PREFERENCES'\n"
                       "          for r in a.regions if r.type == 'NAVIGATION_BAR']")
        assert not nav or all(w <= 1 for w in regions), \
            "Blender's window shows its sections' list (%r)" % regions
        b.tap(b.wait_for(text="Done", cls="UIButton"))
        b.wait_gone(text="Done", cls="UIButton")
        # The sheet again.
        b.wait_for(ident=prefs.SIDEBAR, timeout=6.0)
        b.wait_still(b.one(ident=prefs.SIDEBAR))
        time.sleep(0.4)
    finally:
        if b.find(text="Done", cls="UIButton"):
            b.tap(b.one(text="Done", cls="UIButton"))
            b.wait_gone(text="Done", cls="UIButton")
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        prefs.restore_developer_ui(b)
        b.py("bpy.context.preferences.active_section = 'INTERFACE'")


def test_save_preferences_shows_while_auto_save_is_off(b):
    """Blender's header: Save Preferences shows while the preferences don't save themselves.
    Auto-save off (set by a script here: the menu is UIKit's own), the sheet shows Save
    Preferences; auto-save back on, it goes."""
    b.py("bpy.context.preferences.use_preferences_save = False")
    try:
        prefs.open_native(b)
        b.wait_until(lambda: [v for v in b.find(text="Save Preferences") if v.visible[2] > 0] or
                     [v for v in b.find(text="* Save Preferences") if v.visible[2] > 0],
                     timeout=4.0, what="Save Preferences in the bar")
        b.py("bpy.context.preferences.use_preferences_save = True")
        time.sleep(1.2)  # (The bar follows within half a second.)
        assert not [v for v in b.find(text="Save Preferences") if v.visible[2] > 0]
    finally:
        prefs.close_native(b)
        _put_back(b, "bpy.context.preferences.use_preferences_save")


# Piece 2 (-=S=- 12-06): a switch of each further native section, by Blender's name for it
# (`space_userpref.py`'s panels): the sidebar's section, its row, the preference it sets.
SWITCHES = (
    ("Editing", "Enter Edit Mode", "bpy.context.preferences.edit.use_enter_edit_mode"),
    ("Animation", "Show Warning", "bpy.context.preferences.edit.use_auto_keying_warning"),
    ("Input", "Continuous Grab", "bpy.context.preferences.inputs.use_mouse_continuous"),
    ("System", "Global Undo", "bpy.context.preferences.edit.use_global_undo"),
    ("Save & Load", "Save Prompt", "bpy.context.preferences.view.use_save_prompt"),
)


def test_each_further_section_is_native_and_its_switch_sets_the_preference(b):
    """Editing, Animation, Input, System and Save & Load: native rows (no Blender window opens);
    a switch of each, tapped, sets its preference; a second tap puts it back."""
    # (editors, by the master's word, 12-08: a run cut between the two taps left copy 3's Global
    # Undo off, and Blender saved it; `finally` puts each as Blender ships it, and saves.)
    prefs.open_native(b)
    faults = []
    try:
        for section, text, prop in SWITCHES:
            prefs.show_section(b, section)
            if b.find(text="Done", cls="UIButton"):
                faults.append("%s opened Blender's Preferences" % section)
                break
            try:
                before = _flip_switch(b, text, prop)
                _flip_switch(b, text, prop)
                if b.py("result = " + prop) != before:
                    faults.append("%s > %s did not go back" % (section, text))
            except Exception as e:  # (Each section's own fault, then the next.)
                faults.append("%s > %s: %s" % (section, text, str(e).splitlines()[-1][:160]))
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _put_back(b, *[prop for _section, _text, prop in SWITCHES])
    assert not faults, "; ".join(faults)


DIRS = "bpy.context.preferences.filepaths.script_directories"
CLEAR_DIRS = ("while len(%s):\n    bpy.ops.preferences.script_directory_remove(index=0)\n"
              "result = 1" % DIRS)
FONTS = "bpy.context.preferences.filepaths.font_directory"


def _in_detail(b, **how):
    detail = b.one(ident=prefs.DETAIL)
    return sorted([v for v in b.find(inside=detail, **how) if v.visible[2] > 0],
                  key=lambda v: v.frame[1])


def _picked(b, folder):
    """The system's folder picker (out of the bench's sight) answered with `folder`, through the
    app's own step, as `test_modifier_reach.py` does."""
    import test_modifier_reach as picker
    picker.wait_selector(b, "folder")
    assert picker.files(b, "pick:" + folder).startswith("picked"), "the picker's answer refused"


def test_file_paths_is_native_with_path_rows_and_script_directories(b):
    """File Paths (`USERPREF_PT_file_paths_*`): native rows, each path with its folder button.
    Fonts' button opens the system's folder picker and the folder picked is the path.
    Script Directories: Add opens the picker too (`preferences.script_directory_add` is a folder
    selector; the directory is named after its folder), and each one's Remove removes that one
    (`script_directory_remove(index=i)`): of two, the second's Remove leaves the first."""
    import os
    for name in ("bench_fonts", "bench_scripts_a", "bench_scripts_b"):
        os.makedirs(os.path.join(b.docs, name), exist_ok=True)
    b.py(CLEAR_DIRS)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "File Paths")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        b.wait_for(text="Fonts", timeout=5.0)
        assert b.py("result = bpy.context.preferences.active_section") == "FILE_PATHS"

        # Fonts' folder button (the first path row's).
        browse = _in_detail(b, ident="op:buttons.directory_browse")
        assert browse, "no folder button by a path"
        b.tap(browse[0], settle=0.5)
        _picked(b, "bench_fonts")
        b.wait_until(lambda: "bench_fonts" in b.py("result = " + FONTS), timeout=4.0,
                     what="Fonts set to the folder picked")

        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        for folder in ("bench_scripts_a", "bench_scripts_b"):
            b.tap(b.scroll_to(scroller, text="Add", cls="SKButton"), settle=0.5)
            _picked(b, folder)
            b.wait_until(lambda: folder in b.py("result = [d.name for d in %s]" % DIRS),
                         timeout=4.0, what="%s added as a script directory" % folder)
        # (Both items in sight: scrolled to the section after them.)
        b.scroll_to(scroller, text="Applications")
        b.wait_until(lambda: len(_in_detail(b, text="Remove", cls="SKButton")) == 2,
                     timeout=5.0, what="a Remove for each script directory")
        removes = _in_detail(b, text="Remove", cls="SKButton")
        b.tap(removes[-1], settle=0.6)
        time.sleep(1.0)
        left = b.py("result = [d.name for d in %s]" % DIRS)
        assert left == ["bench_scripts_a"], "after the second's Remove: %r (Removes at %r)" % (
            left, [r.frame for r in removes])
    finally:
        import test_modifier_reach as picker
        if not picker.files(b, "read").startswith("none"):
            picker.files(b, "cancel")
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py(CLEAR_DIRS)
        _put_back(b, FONTS)


THEME_WIRE = "bpy.context.preferences.themes[0].view_3d.wire"


def test_themes_is_native_with_its_areas_and_reset(b):
    """Themes (`space_userpref.py`: `USERPREF_PT_theme` and the panels
    `ThemeGenericClassGenerator` makes, one per theme area): native, a section per area by its
    name (3D Viewport...), each with its struct's settings (`_theme_generic`: 3D Viewport's
    "Wire" color among them) and its pointers as sub-sections; Reset is Blender's
    `preferences.reset_default_theme`, tapped: a changed color comes back."""
    # Blender's default theme first, its Wire the color Reset must give back (editors, 12-09:
    # read from the copy, a run cut after the magenta below left copy 2's Wire magenta, saved,
    # and every later run compared Reset against magenta and put magenta back).
    came, default = b.py("_c = [round(v, 4) for v in %s]\n"
                         "bpy.ops.preferences.reset_default_theme()\n"
                         "result = [_c, list(%s)]" % (THEME_WIRE, THEME_WIRE))
    assert default != [1.0, 0.0, 1.0], default
    b.py("%s = (1.0, 0.0, 1.0)\nresult = 1" % THEME_WIRE)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Themes")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "THEMES"
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.wait_for(text="Reset", cls="SKButton", timeout=6.0)
        # (The sections, scrolled out of sight or not: `scroll_to` only goes down.)
        headers = [v.text for v in b.find(cls="SKSectionHeader",
                                          inside=b.one(ident=prefs.DETAIL), shown=False)]
        for area in ("User Interface", "3D Viewport", "Outliner", "Text Style", "Strip Colors"):
            assert area in headers, "no %s section: %r" % (area, headers)
        # 3D Viewport opened: Blender's own settings of it, Wire among them.
        b.tap(b.scroll_to(scroller, text="3D Viewport", cls="SKSectionHeader"), settle=0.8)
        assert b.scroll_to(scroller, text="Wire"), "3D Viewport shows no Wire"
        # Reset, by touch: the theme back to Blender's default.
        # (Reset is at the top: back up there by the sidebar's row, as a person might.)
        prefs.show_section(b, "Themes")
        b.tap(b.wait_for(text="Reset", cls="SKButton"), settle=1.0)
        b.wait_until(lambda: [round(v, 3) for v in b.py("result = list(%s)" % THEME_WIRE)] ==
                     [round(v, 3) for v in default], timeout=5.0,
                     what="Reset giving the Wire color back")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        # Blender's default theme again, saved if the test left it changed or the copy came with
        # another (what is saved, not only what Blender holds now).
        b.py("_w = [round(v, 4) for v in %s]\nbpy.ops.preferences.reset_default_theme()\n"
             "_d = [round(v, 4) for v in %s]\n"
             "if _w != _d or %r != _d:\n    bpy.ops.wm.save_userpref()\n"
             "result = 1" % (THEME_WIRE, THEME_WIRE, came))


USER_MATCAPS = ("result = [l.name for l in bpy.context.preferences.studio_lights\n"
                "          if l.is_user_defined and l.type == 'MATCAP']")
INSTALL_MATCAP = """
import os
d = bpy.utils.system_resource('DATAFILES', path="studiolights/matcap")
names = sorted(f for f in os.listdir(d) if f.endswith(('.exr', '.png')))
bpy.ops.preferences.studiolight_install(directory=d, files=[{"name": names[0]}], type='MATCAP')
result = names[0]
"""


def test_lights_is_native_and_a_matcap_is_removed_by_its_row(b):
    """Lights (`StudioLightPanelMixin`): MatCaps, HDRIs and Studio Lights with Install..., and
    the user's own lights of each kind, each by its name with Blender's Remove
    (`preferences.studiolight_uninstall`, `index` = the light's own index). A MatCap installed
    (Blender's own, by script: the system picker is the user's), removed by a tap on its row's
    Remove; the Editor's Edit Studio Light switch sets `system.use_studio_light_edit`."""
    for name in b.py(USER_MATCAPS):
        b.py("l = [l for l in bpy.context.preferences.studio_lights if l.name == %r][0]\n"
             "bpy.ops.preferences.studiolight_uninstall(index=l.index)\nresult = 1" % name)
    installed = b.py(INSTALL_MATCAP)
    assert b.py(USER_MATCAPS), "the MatCap did not install"
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Lights")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "LIGHTS"
        headers = [v.text for v in b.find(cls="SKSectionHeader",
                                          inside=b.one(ident=prefs.DETAIL), shown=False)]
        for title in ("MatCaps", "HDRIs", "Studio Lights", "Editor"):
            assert title in headers, (title, headers)
        b.wait_for(text=installed, shown=False, timeout=5.0)
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        removes = [v for v in b.find(text="Remove", cls="SKButton",
                                     inside=b.one(ident=prefs.DETAIL)) if v.visible[2] > 0]
        assert removes, "no Remove for the MatCap"
        b.tap(sorted(removes, key=lambda v: v.frame[1])[0], settle=0.8)
        b.wait_until(lambda: not b.py(USER_MATCAPS), timeout=5.0,
                     what="the MatCap removed by its row's Remove")
        # The Editor (closed): its Edit Studio Light switch.
        b.tap(b.scroll_to(scroller, text="Editor", cls="SKSectionHeader"), settle=0.8)
        before = _flip_switch(b, "Edit Studio Light", "bpy.context.preferences.system.use_studio_light_edit")
        _flip_switch(b, "Edit Studio Light", "bpy.context.preferences.system.use_studio_light_edit")
        assert b.py("result = bpy.context.preferences.system.use_studio_light_edit") == before
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        for name in b.py(USER_MATCAPS):
            b.py("l = [l for l in bpy.context.preferences.studio_lights if l.name == %r][0]\n"
                 "bpy.ops.preferences.studiolight_uninstall(index=l.index)\nresult = 1" % name)
        _put_back(b, "bpy.context.preferences.system.use_studio_light_edit")


SUPPORT_URL = "import bl_operators.wm as w\nresult = w.SHARIT_DONATE_URL"


def test_buy_me_coffee_is_native_and_its_button_opens_the_link(b):
    """Buy Me Coffee (`USERPREF_PT_donate`; the words: `BLI_sharit_support.hh`): native, its
    sentence and its button (`wm.sharit_support_open`, by `wm.url_open`): a tap hands the shipped
    link to UIApplication's openURL (the app's own record of it, `test_donate.py`'s hook)."""
    import test_donate as donate
    shipped = b.py(SUPPORT_URL)
    b.py(donate.HOOK_ON)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Buy Me Coffee")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "DONATE"
        b.wait_for(text="-=S=- is free and open source. If it helps your work, you can support "
                   "its development.", timeout=5.0)
        button = b.wait_for(text="Buy Me Coffee", cls="SKButton", timeout=5.0)
        b.tap(button, settle=0.8)
        b.wait_until(lambda: b.py(donate.OPENED), timeout=4.0, what="openURL called")
        assert b.py(donate.OPENED) == [shipped], b.py(donate.OPENED)
    finally:
        b.py(donate.HOOK_OFF)
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)


def test_navigation_is_native_with_the_gamepads_live_lines(b):
    """Navigation (`USERPREF_PT_navigation_*`): native; Orbit & Pan's Orbit Around Selection
    switch sets `inputs.use_rotate_around_active`; Gamepad's lines follow the controller as
    Blender's do: none, then the bench's stand-in by name (it reports no battery)."""
    b.gamepad_off()
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Navigation")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "NAVIGATION"
        headers = [v.text for v in b.find(cls="SKSectionHeader",
                                          inside=b.one(ident=prefs.DETAIL), shown=False)]
        for title in ("Orbit & Pan", "Zoom", "Fly & Walk", "Gamepad"):
            assert title in headers, (title, headers)
        before = _flip_switch(b, "Orbit Around Selection",
                              "bpy.context.preferences.inputs.use_rotate_around_active")
        _flip_switch(b, "Orbit Around Selection",
                     "bpy.context.preferences.inputs.use_rotate_around_active")
        assert b.py("result = bpy.context.preferences.inputs.use_rotate_around_active") == before
        line = lambda ident: next((v.text for v in b.find(ident=ident, shown=False) if v.text), "")
        b.wait_until(lambda: line("prefs.gamepad.connection") == "No controller connected",
                     timeout=4.0, what="no controller")
        b.gamepad()
        b.wait_until(lambda: line("prefs.gamepad.connection") ==
                     "Connected: SHARiT bench controller", timeout=4.0, what="the stand-in named")
        b.wait_until(lambda: line("prefs.gamepad.battery") == "Battery level not supported",
                     timeout=4.0, what="no battery reported")
    finally:
        b.gamepad_off()
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _put_back(b, "bpy.context.preferences.inputs.use_rotate_around_active")


LIBS = "bpy.context.preferences.filepaths.asset_libraries"
BENCH_LIBS = "result = [l.name for l in %s if l.name.startswith('bench_assets')]" % LIBS
CLEAR_LIBS = ("for i in reversed(range(len(%s))):\n"
              "    if %s[i].name.startswith('bench_assets'):\n"
              "        bpy.ops.preferences.asset_library_remove(index=i)\nresult = 1" % (LIBS, LIBS))
ESSENTIALS = "bpy.context.preferences.asset_libraries.use_online_essentials"


def test_asset_libraries_is_native_and_a_library_is_added_set_and_removed(b):
    """Asset Libraries (`USERPREF_PT_file_paths_asset_libraries`, drawn by
    `userpref_asset_libraries_panel_draw`): native. Add opens the system's folder picker
    (`preferences.asset_library_add` with type LOCAL is a folder selector; the library is named
    after its folder); each library by its name with `draw_active_library_settings`' rows: its
    Enabled switch sets `enabled`, its Remove removes that one
    (`asset_library_remove(index=i)`): of two, the second's Remove leaves the first. Essentials'
    Include Online Essentials sets `asset_libraries.use_online_essentials`."""
    import os
    for name in ("bench_assets_a", "bench_assets_b"):
        os.makedirs(os.path.join(b.docs, name), exist_ok=True)
    b.py(CLEAR_LIBS)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Asset Libraries")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "ASSETS"
        detail = b.one(ident=prefs.DETAIL)
        headers = [v.text for v in b.find(cls="SKSectionHeader", inside=detail, shown=False)]
        for title in ("Asset Libraries", "Essentials"):
            assert title in headers, (title, headers)
        scroller = b.first(cls="SKScrollView", inside=detail)
        for folder in ("bench_assets_a", "bench_assets_b"):
            b.tap(b.scroll_to(scroller, text="Add Local Asset Library", cls="SKButton"),
                  settle=0.5)
            _picked(b, folder)
            b.wait_until(lambda: folder in b.py(BENCH_LIBS), timeout=4.0,
                         what="%s added as an asset library" % folder)
        # The second's own section (closed, by its name): Enabled, then Remove.
        b.tap(b.scroll_to(scroller, text="bench_assets_b", cls="SKSectionHeader"), settle=0.8)
        enabled = "[l for l in %s if l.name == 'bench_assets_b'][0].enabled" % LIBS
        _flip_switch(b, "Enabled", enabled)
        assert b.py("result = " + enabled) is False, "Enabled's tap left it on"
        _flip_switch(b, "Enabled", enabled)
        b.tap(b.scroll_to(scroller, text="Remove", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: b.py(BENCH_LIBS) == ["bench_assets_a"], timeout=4.0,
                     what="the second removed by its Remove, the first kept")
        # Essentials (closed): Include Online Essentials.
        b.tap(b.scroll_to(scroller, text="Essentials", cls="SKSectionHeader"), settle=0.8)
        essentials = _flip_switch(b, "Include Online Essentials", ESSENTIALS)
        _flip_switch(b, "Include Online Essentials", ESSENTIALS)
        assert b.py("result = " + ESSENTIALS) == essentials
    finally:
        import test_modifier_reach as picker
        if not picker.files(b, "read").startswith("none"):
            picker.files(b, "cancel")
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py(CLEAR_LIBS)
        _put_back(b, ESSENTIALS)


def test_asset_libraries_internet_notice_continue_offline(b):
    """`USERPREF_PT_assets`: while online access is off and not yet handled, and an online
    library (Online Essentials) is on, Blender asks "Internet Access Required"; its Continue
    Offline is `wm.context_set_boolean` on `preferences.extensions.use_online_access_handled`,
    after which the notice is gone."""
    b.py("p = bpy.context.preferences\np.system.use_online_access = False\n"
         "p.extensions.use_online_access_handled = False\n"
         "p.asset_libraries.use_online_essentials = True\nresult = 1")
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Asset Libraries")
        detail = b.one(ident=prefs.DETAIL)
        b.wait_for(text="Internet Access Required", cls="SKSectionHeader", shown=False,
                   timeout=5.0)
        scroller = b.first(cls="SKScrollView", inside=detail)
        b.tap(b.scroll_to(scroller, text="Continue Offline", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: b.py("result = bpy.context.preferences.extensions."
                                  "use_online_access_handled") is True,
                     timeout=4.0, what="Continue Offline sets use_online_access_handled")
        b.wait_until(lambda: not b.find(text="Internet Access Required", cls="SKSectionHeader",
                                        inside=b.one(ident=prefs.DETAIL), shown=False),
                     timeout=4.0, what="the notice gone")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _put_back(b, "bpy.context.preferences.system.use_online_access",
                  "bpy.context.preferences.extensions.use_online_access_handled", ESSENTIALS)


NW = "node_wrangler"
NW_ON = "result = %r in {a.module for a in bpy.context.preferences.addons}" % NW
ADDON_SEARCH = "bpy.context.window_manager.addon_search"
ADDON_STATE = ("p = bpy.context.preferences\nwm = bpy.context.window_manager\n"
               "result = [%r in {a.module for a in p.addons}, wm.addon_search, "
               "p.view.show_addons_enabled_only]" % NW)


def _addons_restore(b, state):
    on, search, enabled_only = state
    b.py("import addon_utils\n"
         "p = bpy.context.preferences\n"
         "if %r and %r not in {a.module for a in p.addons}:\n"
         "    addon_utils.enable(%r, default_set=True)\n"
         "if not %r and %r in {a.module for a in p.addons}:\n"
         "    addon_utils.disable(%r, default_set=True)\n"
         "bpy.context.window_manager.addon_search = %r\n"
         "p.view.show_addons_enabled_only = %r\n"
         "for t in bpy.context.window_manager.addon_tags:\n"
         "    t.show_tag = True\n"
         "result = 1" % (on, NW, NW, on, NW, NW, search, enabled_only))


def _addon_headers(b):
    return [v.text for v in b.find(cls="SKSectionHeader", inside=b.one(ident=prefs.DETAIL),
                                   shown=False)]


def test_addons_is_native_a_search_finds_one_and_its_switch_enables_it(b):
    """Add-ons (the extensions add-on's `addons_panel_draw`): native. Its search
    (`window_manager.addon_search`, typed) narrows the list as `addons_panel_draw_items` does
    (name or tagline): "wrangler" shows Node Wrangler, not Rigify. Its switch is Blender's
    checkbox (`preferences.addon_enable` / `addon_disable` with its module); open, a core
    add-on shows "Built-in" (`addon_draw_item_expanded`) and, enabled, Preferences... (its
    `AddonPreferences` has a draw of its own)."""
    import test_search as ts
    state = b.py(ADDON_STATE)
    b.py("import addon_utils\naddon_utils.disable(%r, default_set=True)\n"
         "bpy.context.window_manager.addon_search = ''\n"
         "bpy.context.preferences.view.show_addons_enabled_only = False\nresult = 1" % NW)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "ADDONS"
        b.wait_until(lambda: "Rigify" in _addon_headers(b), timeout=5.0, what="the add-ons listed")
        detail = b.one(ident=prefs.DETAIL)
        field = b.first(cls="SKTextField", inside=detail)
        b.tap(field, settle=0.6)
        ts.keys(b, "wrangler{RETURN}")
        b.wait_until(lambda: b.py("result = " + ADDON_SEARCH) == "wrangler", timeout=4.0,
                     what="the search typed")
        b.wait_until(lambda: "Node Wrangler" in _addon_headers(b) and
                     "Rigify" not in _addon_headers(b), timeout=5.0, what="the list narrowed")
        b.tap(b.one(ident="addon.enable:" + NW), settle=0.8)
        b.wait_until(lambda: b.py(NW_ON), timeout=5.0, what="Node Wrangler enabled by its switch")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, text="Node Wrangler", cls="SKSectionHeader"), settle=0.8)
        b.wait_for(text="Built-in", shown=False, timeout=4.0)
        b.wait_for(ident="addon.preferences:" + NW, shown=False, timeout=4.0)
        b.tap(b.one(ident="addon.enable:" + NW), settle=0.8)
        b.wait_until(lambda: not b.py(NW_ON), timeout=5.0, what="Node Wrangler disabled by its switch")
        assert not b.find(ident="addon.preferences:" + NW, shown=False), \
            "Preferences... shown for a disabled add-on"
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _addons_restore(b, state)


NW_EXPANDED = ("import addon_utils\n"
               "m = [m for m in addon_utils.modules(refresh=False) if m.__name__ == %r][0]\n"
               "result = bool(addon_utils.module_bl_info(m).get('show_expanded'))" % NW)


def test_addons_row_opens_with_blenders_own_open_state_and_folding_clears_it(b):
    """An add-on's row open in Blender (`show_expanded`, as `preferences.addon_show` sets it for
    View Details, and as a click on Blender's row arrow toggles it with
    `preferences.addon_expand`): the native row is open with it, its lines shown; folded by a
    tap, Blender's flag is cleared too, so the two agree."""
    state = b.py(ADDON_STATE)
    b.py("import addon_utils\n"
         "m = [m for m in addon_utils.modules(refresh=False) if m.__name__ == %r][0]\n"
         "addon_utils.module_bl_info(m)['show_expanded'] = True\n"
         "bpy.context.window_manager.addon_search = 'Node Wrangler'\n"
         "bpy.context.preferences.view.show_addons_enabled_only = False\nresult = 1" % NW)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        b.wait_until(lambda: "Node Wrangler" in _addon_headers(b), timeout=5.0,
                     what="Node Wrangler listed")
        b.wait_for(text="Built-in", shown=False, timeout=4.0)
        header = b.one(text="Node Wrangler", cls="SKSectionHeader", shown=False)
        assert header.get("v") == "Expanded", "the row not open with Blender's show_expanded"
        b.tap(header, settle=0.8)
        b.wait_until(lambda: b.py(NW_EXPANDED) is False, timeout=5.0,
                     what="folding the row clears Blender's show_expanded")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("import addon_utils\n"
             "m = [m for m in addon_utils.modules(refresh=False) if m.__name__ == %r][0]\n"
             "addon_utils.module_bl_info(m)['show_expanded'] = False\nresult = 1" % NW)
        _addons_restore(b, state)


def test_addons_tags_hide_and_show_add_ons(b):
    """Add-ons' Tags (`USERPREF_PT_addons_tags`, `tags_panel_draw`): None hides every tag
    (`extensions.userpref_tags_set`, `value` False), then the Node tag's switch shows its add-ons
    only (`tags_exclude_match`): Node Wrangler listed, Rigify (Rigging) not; All shows all."""
    state = b.py(ADDON_STATE)
    b.py("bpy.context.window_manager.addon_search = ''\n"
         "bpy.context.preferences.view.show_addons_enabled_only = False\nresult = 1")
    tags = "result = {t.name: t.show_tag for t in bpy.context.window_manager.addon_tags}"
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, text="Tags", cls="SKSectionHeader"), settle=0.8)
        b.tap(b.scroll_to(scroller, text="None", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: b.py(tags) and not any(b.py(tags).values()), timeout=4.0,
                     what="every tag hidden by None")
        _flip_switch(b, "Node", "bpy.context.window_manager.addon_tags['Node'].show_tag")
        b.wait_until(lambda: "Node Wrangler" in _addon_headers(b) and
                     "Rigify" not in _addon_headers(b), timeout=5.0,
                     what="the Node tag's add-ons only")
        b.tap(b.scroll_to(scroller, text="All", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: all(b.py(tags).values()), timeout=4.0, what="every tag shown by All")
        b.wait_until(lambda: "Rigify" in _addon_headers(b), timeout=5.0, what="Rigify back")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _addons_restore(b, state)


def test_addon_preferences_open_in_blenders_page_for_that_add_on(b):
    """An add-on's own Preferences box is drawn by the add-on (`USERPREF_PT_addons
    .draw_addon_preferences`), so Preferences... opens Blender's Add-ons at that add-on: its
    search is the add-on's name (as Blender's install does) and its row expanded; Done brings
    the native sheet back."""
    state = b.py(ADDON_STATE)
    b.py("import addon_utils\naddon_utils.enable(%r, default_set=True)\n"
         "bpy.context.window_manager.addon_search = 'wrangler'\nresult = 1" % NW)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, text="Node Wrangler", cls="SKSectionHeader"), settle=0.8)
        b.tap(b.scroll_to(scroller, ident="addon.preferences:" + NW), settle=0.5)
        b.wait_for(text="Done", cls="UIButton", timeout=8.0)
        assert b.py("result = bpy.context.preferences.active_section") == "ADDONS"
        assert b.py("result = " + ADDON_SEARCH) == "Node Wrangler"
        assert b.py("import addon_utils\n"
                    "m = [m for m in addon_utils.modules(refresh=False) if m.__name__ == %r][0]\n"
                    "result = addon_utils.module_bl_info(m)['show_expanded']" % NW) is True
        prefs.close_blender(b)
    finally:
        if b.find(text="Done", cls="UIButton"):
            b.tap(b.one(text="Done", cls="UIButton"))
            b.wait_gone(text="Done", cls="UIButton")
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("import addon_utils\n"
             "m = [m for m in addon_utils.modules(refresh=False) if m.__name__ == %r][0]\n"
             "addon_utils.module_bl_info(m)['show_expanded'] = False\nresult = 1" % NW)
        _addons_restore(b, state)


EXT_MANIFEST = ('schema_version = "1.0.0"\nid = "sharit_bench_ext"\nversion = "1.0.0"\n'
                'name = "Bench Extension"\ntagline = "A bench extension"\n'
                'maintainer = "SHARiT bench"\ntype = "add-on"\nblender_version_min = "4.2.0"\n'
                'license = ["SPDX:GPL-3.0-or-later"]\n')
EXT_DIR = ("import os\n"
           "r = [r for r in bpy.context.preferences.extensions.repos if r.module == 'user_default'][0]\n"
           "d = os.path.join(r.directory, 'sharit_bench_ext')\n")
EXT_ADD = (EXT_DIR + "os.makedirs(d, exist_ok=True)\n"
           "open(os.path.join(d, 'blender_manifest.toml'), 'w').write(%r)\n"
           "open(os.path.join(d, '__init__.py'), 'w').write('def register():\\n    pass\\n"
           "def unregister():\\n    pass\\n')\n"
           "bpy.ops.extensions.repo_refresh_all()\nresult = 1" % EXT_MANIFEST)
EXT_REMOVE = (EXT_DIR + "import shutil\nshutil.rmtree(d, ignore_errors=True)\n"
              "bpy.ops.extensions.repo_refresh_all()\nresult = 1")
EXT_STATE = ("p = bpy.context.preferences\nwm = bpy.context.window_manager\n"
             "result = [wm.extension_search, p.extensions.use_online_access_handled, "
             "p.active_section]")


def _ext_restore(b, state):
    search, handled, _section = state
    b.py("bpy.context.window_manager.extension_search = %r\n"
         "bpy.context.preferences.extensions.use_online_access_handled = %r\n"
         "result = 1" % (search, handled))


def test_get_extensions_is_native_and_lists_an_installed_extension(b):
    """Get Extensions (the extensions add-on's `extensions_panel_draw`): native. An extension
    in the User Default repository (its folder and `blender_manifest.toml`, read by Refresh
    Local) is under Installed by its name; open, `extension_draw_item`'s lines (Maintainer) and
    the item menu's View Details (`preferences.addon_show`: Add-ons at that add-on); a typed
    search (`extension_search`) that matches nothing leaves it out."""
    import test_search as ts
    state = b.py(EXT_STATE)
    b.py(EXT_ADD)
    b.py("bpy.context.window_manager.extension_search = ''\nresult = 1")
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Get Extensions")
        assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
        assert b.py("result = bpy.context.preferences.active_section") == "EXTENSIONS"
        b.wait_until(lambda: "Installed" in _addon_headers(b) and
                     "Bench Extension" in _addon_headers(b), timeout=6.0,
                     what="the extension under Installed")
        # A search that matches nothing (the search field is the page's first row).
        b.tap(b.first(cls="SKTextField", inside=b.one(ident=prefs.DETAIL)), settle=0.6)
        ts.keys(b, "zzqx{RETURN}")
        b.wait_until(lambda: b.py("result = bpy.context.window_manager.extension_search") == "zzqx",
                     timeout=4.0, what="the search typed")
        b.wait_until(lambda: "Bench Extension" not in _addon_headers(b), timeout=5.0,
                     what="the extension left out by the search")
        b.py("bpy.context.window_manager.extension_search = ''\nresult = 1")
        b.wait_until(lambda: "Bench Extension" in _addon_headers(b), timeout=5.0,
                     what="the extension back")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, text="Bench Extension", cls="SKSectionHeader"), settle=0.8)
        b.wait_for(text="SHARiT bench", shown=False, timeout=4.0)
        b.tap(b.scroll_to(scroller, text="View Details", cls="SKButton"), settle=0.8)
        b.wait_until(lambda: b.py("result = bpy.context.preferences.active_section") == "ADDONS",
                     timeout=4.0, what="View Details shows the add-on in Add-ons")
        assert b.py("result = bpy.context.window_manager.addon_search") == "Bench Extension"
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py(EXT_REMOVE)
        _ext_restore(b, state)
        b.py("bpy.context.window_manager.addon_search = ''\n"
             "bpy.context.preferences.active_section = 'INTERFACE'\nresult = 1")


def test_get_extensions_online_request_continue_offline(b):
    """`extensions_panel_draw_online_extensions_request_impl`: offline, not yet handled, with
    an enabled remote repository, Blender asks "Online Extensions"; its Continue Offline is
    `wm.context_set_boolean` on `extensions.use_online_access_handled`, and the request goes."""
    state = b.py(EXT_STATE)
    b.py("p = bpy.context.preferences\np.extensions.use_online_access_handled = False\n"
         "result = [bpy.app.online_access, any(r.enabled and r.use_remote_url "
         "for r in p.extensions.repos)]")
    assert b.py("result = bpy.app.online_access") is False, "the bench is online: no request"
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Get Extensions")
        b.wait_until(lambda: "Online Extensions" in _addon_headers(b), timeout=6.0,
                     what="the Online Extensions request")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, ident="extensions.online.continue_offline"), settle=0.8)
        b.wait_until(lambda: b.py("result = bpy.context.preferences.extensions."
                                  "use_online_access_handled") is True,
                     timeout=4.0, what="Continue Offline sets use_online_access_handled")
        b.wait_until(lambda: "Online Extensions" not in _addon_headers(b), timeout=5.0,
                     what="the request gone")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _ext_restore(b, state)


def test_get_extensions_repository_switch_enables_it(b):
    """The Repositories popover (`USERPREF_PT_extensions_repos`, `USERPREF_UL_extension_repos`):
    each repository by its name with its enabled checkbox: User Default's switch, by a tap,
    sets its `enabled`; again, back."""
    enabled = ("result = [r for r in bpy.context.preferences.extensions.repos "
               "if r.module == 'user_default'][0].enabled")
    before = b.py(enabled)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Get Extensions")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.tap(b.scroll_to(scroller, text="Repositories", cls="SKSectionHeader"), settle=0.8)
        header = b.scroll_to(scroller, text="User Default", cls="SKSectionHeader")
        cy = header.frame[1] + header.frame[3] / 2.0

        def header_switch():
            h = b.one(text="User Default", cls="SKSectionHeader", shown=False)
            y = h.frame[1] + h.frame[3] / 2.0
            near = [v for v in b.find(cls="SKSwitch", inside=b.one(ident=prefs.DETAIL))
                    if abs(v.frame[1] + v.frame[3] / 2.0 - y) < 22.0]
            assert near, "no switch on User Default's header (at y %.0f)" % y
            return near[0]
        b.tap(header_switch(), settle=0.8)
        b.wait_until(lambda: b.py(enabled) != before, timeout=4.0, what="the repository switched")
        b.tap(header_switch(), settle=0.8)
        b.wait_until(lambda: b.py(enabled) == before, timeout=4.0, what="switched back")
        del cy
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("[r for r in bpy.context.preferences.extensions.repos "
             "if r.module == 'user_default'][0].enabled = %r\nresult = 1" % before)

"""A script that changes the interface style, with per-item panels on screen (Touch).

Found 12-02: with a modifier on the object and Properties on its Modifiers tab, a script that
sets `preferences.view.interface_style = 'CLASSIC'` and nothing else kills the app within a few
seconds (Blender's crash text: `wm_handlers_do_intern`). The two switches SHARiT itself offers
(Preferences and the gear menu: both run `wm.ios_switch_interface` after a question) do not; a
file that starts in Classic does not; the Object tab does not.

A style set by a script is switched to at once (`wm_ios_native_ui.cc`,
`preferences_follow_style`), where a person's choice is asked about and then carried out by the
operator. An add-on may set the preference, and so may a test: the app must stay alive, show the
other style, and come back.

Per-item panels are the ones Blender makes per list item (`PANEL_TYPE_INSTANCED`): a modifier's
(`MOD_ui_common.cc`), a constraint's (`buttons_context.cc` / `object_constraint.cc`'s panels).

The cause (found with a debugger, 12-02) is in Blender's own code and needs no style switch:
unregistering a panel type frees every per-item panel (`rna_ui.cc`, `rna_Panel_unregister` ->
`ui::panels_free_instanced` with no context), and a per-item panel that is animating (its open
state just changed: `panel_set_expansion_from_list_data`) has a handler and a timer on its window
that were left behind. The last test takes that road in the Classic style: a modifier's panel is
folded and, a moment later, a panel type is unregistered, as when an add-on with a panel is
turned off.

NOTE for other tests: setting the style by the preference without loading a file after it is
this road. `b.reset(style)` sets it and loads the factory file in the same script, which is the
road every other test takes."""

import time

STYLE = "result = bpy.context.preferences.view.interface_style"


def _switch(b, style):
    """The style set by a script, nothing else; then the app is asked five seconds later."""
    try:
        b.py("import bpy\nbpy.context.preferences.view.interface_style = %r" % style)
    except Exception:  # (The answer may never come if the app dies at once.)
        pass
    time.sleep(5.0)
    assert b.alive(), "the app died after a script set the interface style to %s" % style
    assert b.py(STYLE) == style


def _there_and_back(b, what):
    _switch(b, "CLASSIC")
    assert not b.find(text="Undo", cls="SKButton"), "%s: Touch's frame is still there in Classic" % what
    _switch(b, "TOUCH")
    b.wait_for(text="Undo", cls="SKButton", timeout=10.0)


def test_with_a_modifier_on_the_modifiers_tab(b):
    import test_modifiers as tm
    b.reset()
    tm.open_modifiers_tab(b)
    tm.add_by_touch(b, "Generate", "Bevel")
    time.sleep(0.8)
    _there_and_back(b, "a modifier on the Modifiers tab")
    assert b.py("result = [m.type for m in bpy.context.object.modifiers]") == ["BEVEL"]
    b.reset()


def test_with_a_constraint_on_the_constraints_tab(b):
    b.reset()
    b.py("import bpy\nbpy.context.object.constraints.new('LIMIT_LOCATION')\nbpy.ops.ed.undo_push(message='a constraint')")
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Constraints", cls="SKTabButton"))
    time.sleep(1.0)
    _there_and_back(b, "a constraint on the Constraints tab")
    assert b.py("result = [c.type for c in bpy.context.object.constraints]") == ["LIMIT_LOCATION"]
    b.reset()


def test_with_no_per_item_panel_on_screen(b):
    """The Object tab: no per-item panel. (It did not crash when the fault was found; it stays.)"""
    b.reset()
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")
    _there_and_back(b, "the Object tab")
    b.reset()


PANEL = (
    "import bpy\n"
    "class SHARIT_PT_bench_dummy(bpy.types.Panel):\n"
    "    bl_label = 'Bench Dummy'\n"
    "    bl_space_type = 'PROPERTIES'\n"
    "    bl_region_type = 'WINDOW'\n"
    "    bl_context = 'scene'\n"
    "    def draw(self, context):\n"
    "        pass\n"
    "bpy.app.driver_namespace['sharit_bench_dummy'] = SHARIT_PT_bench_dummy\n"
    "bpy.utils.register_class(SHARIT_PT_bench_dummy)\n")
FOLD_THEN_UNREGISTER = (
    "import bpy\n"
    "def _off_and_on():\n"
    "    cls = bpy.app.driver_namespace['sharit_bench_dummy']\n"
    "    bpy.utils.unregister_class(cls)\n"
    "    bpy.utils.register_class(cls)\n"
    "    return None\n"
    "m = bpy.context.object.modifiers[0]\n"
    "m.show_expanded = not m.show_expanded\n"
    "for a in bpy.context.window.screen.areas:\n"
    "    a.tag_redraw()\n"
    "bpy.app.timers.register(_off_and_on, first_interval=%r)\n")


def test_in_classic_a_panel_type_unregistered_while_a_modifiers_panel_animates(b):
    b.reset(style="CLASSIC")
    b.py("import bpy\nbpy.context.object.modifiers.new('Bevel', 'BEVEL')\n"
         "for a in bpy.context.window.screen.areas:\n"
         "    if a.type == 'PROPERTIES':\n"
         "        a.spaces[0].context = 'MODIFIER'\n"
         "bpy.ops.ed.undo_push(message='a modifier')\n")
    b.py(PANEL)
    time.sleep(1.5)
    try:
        # The panel folds or unfolds (its animation runs for a moment); the panel type goes and
        # comes back at several moments of it.
        for interval in (0.02, 0.05, 0.1, 0.15, 0.25, 0.05, 0.1):
            b.py(FOLD_THEN_UNREGISTER % interval)
            time.sleep(1.5)
            assert b.alive(), ("the app died: a panel type unregistered %.2f s after a modifier's "
                               "panel began to fold" % interval)
        assert b.py("result = [m.type for m in bpy.context.object.modifiers]") == ["BEVEL"]
    finally:
        if b.alive():
            b.py("import bpy\ncls = bpy.app.driver_namespace.pop('sharit_bench_dummy', None)\n"
                 "if cls is not None and cls.is_registered:\n    bpy.utils.unregister_class(cls)\n")
        else:
            b.launch()
        b.reset()


"""A Properties section is open or closed as the file says (Touch).

Seen on 12-02 in the whole set: a section a test had opened was still open for the tests after
it, though each began with a new factory file.

Blender's behaviour: a panel's open or closed state is the panel's own (`PNL_CLOSED` in the
region's panel list, `interface_panel.cc`), saved with the file's interface. A new file from the
factory settings (`wm.read_homefile(use_factory_startup=True)`, which loads the interface)
shows every panel as the factory file has it: Delta Transform closed (`properties_object.py`,
`OBJECT_PT_delta_transform`, `bl_options = {'DEFAULT_CLOSED'}`), Transform open.

The kinds of section, by where Blender keeps the state (all of them read from Blender, none kept
natively):
- one of Blender's panels: the region's own entry for it (`ui::panel_find_by_type`,
  `ui::panel_is_closed`), made at the first header tap by Blender's own lines
  (`ui::panel_ensure`, lifted out of `ui::panel_begin`) and standing where Blender's layout would
  have put it;
- a per-item panel's sub-panel (a modifier's): a bit of the item's own `ui_expand_flag`
  (`interface_panel.cc`, `panel_set_expansion_from_list_data`);
- a layout panel bound to a property (`layout.panel_prop`, `MOD_subsurf.cc`): that boolean
  (`open_advanced_panel`, `rna_modifier.cc`);
- SHARiT's own sections (no panel of Blender's behind them: "All Properties (automatic
  layout)"): their default at every file load.

What Blender has is read from Blender's own layout of the same Properties editor in the Classic
style (`b.blender_ui()`: a block per panel; a folded panel's block has no buttons) and from
Python where a property exists."""

import time

FACTORY = ("import bpy\nbpy.ops.wm.read_homefile(use_factory_startup=True, use_empty=False)\n"
           "bpy.context.preferences.view.interface_style = 'TOUCH'\n")


def _object_tab(b):
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")
    time.sleep(0.6)


def _state(b, name):
    return b.one(text=name, cls="SKSectionHeader").get("v")


def test_a_new_file_shows_its_own_sections(b):
    b.reset()
    _object_tab(b)
    if _state(b, "Delta Transform") == "Expanded":
        # (Left open by a test before this one: that is the fault itself.)
        raise AssertionError("Delta Transform is open in a new factory file before anything was tapped")
    assert _state(b, "Transform") == "Expanded"
    b.tap(b.one(text="Delta Transform", cls="SKSectionHeader"))
    b.wait_until(lambda: _state(b, "Delta Transform") == "Expanded", what="Delta Transform opened")
    b.tap(b.one(text="Transform", cls="SKSectionHeader"))
    b.wait_until(lambda: _state(b, "Transform") == "Collapsed", what="Transform closed")
    # A new file, as File > New does it.
    b.py(FACTORY, timeout=60.0, window=False)
    time.sleep(1.5)
    _object_tab(b)
    # (Delta Transform is a sub-panel of Transform: it is on screen only while Transform is open.)
    assert _state(b, "Transform") == "Expanded", (
        "a new file shows Transform %s, as the last file left it (the factory file has it open)"
        % _state(b, "Transform").lower())
    assert _state(b, "Delta Transform") == "Collapsed", (
        "a new file shows Delta Transform %s, as the last file left it (the factory file has it closed)"
        % _state(b, "Delta Transform").lower())


# ---------------------------------------------------------------------------- Blender's own layout

CLASSIC = ("import bpy\nbpy.context.preferences.view.interface_style = 'CLASSIC'\n"
           "for a in bpy.context.window.screen.areas:\n"
           "    if a.type == 'PROPERTIES':\n"
           "        a.spaces[0].context = %r\n"
           "    a.tag_redraw()\n")


def _blender_panels(b, context):
    """Blender's own panels of Properties' tab `context` that have a header, top to bottom:
    [(idname, open)], as Blender lays them out in the Classic style (its reader gives a block per
    panel with `closed`, the last laid out first). Read until two readings agree.
    (The style is set by a script here with no file load after it: the road
    `test_style_script_switch.py` is about.)"""
    b.py(CLASSIC % context)
    last = None
    end = time.time() + 20.0
    while True:
        time.sleep(0.6)
        blocks = [k for k in b.blender_ui() if k.get("area") == "PROPERTIES" and
                  k.get("region") == "WINDOW" and k.get("panel") and k.get("label") and
                  not k["panel"].startswith("PROPERTIES_PT_")]   # (the editor's own, not a tab's)
        now = [(k["panel"], not k.get("closed")) for k in reversed(blocks)]
        if now and now == last:
            return now
        last = now
        assert time.time() < end, "Blender's own layout of Properties did not come to rest: %r" % (now,)


def test_blenders_own_layout_still_makes_its_panels_with_their_default(b):
    """The core lines that make a panel were lifted into `ui::panel_ensure`: Blender's own first
    layout of the Object tab in a new file still has Transform open and Delta Transform, Relations
    and Visibility closed (`DEFAULT_CLOSED` in `properties_object.py`), Transform first."""
    b.reset(style="CLASSIC")
    panels = _blender_panels(b, "OBJECT")
    state = dict(panels)
    assert panels[0][0] == "OBJECT_PT_transform", panels[:3]
    assert state["OBJECT_PT_transform"] is True, panels
    for closed in ("OBJECT_PT_delta_transform", "OBJECT_PT_relations", "OBJECT_PT_visibility"):
        assert state[closed] is False, "%s is open in Blender's own first layout: %r" % (closed, panels)


def test_a_section_opened_in_touch_is_open_and_in_its_place_in_blenders_layout(b):
    """Visibility opened by a tap in Touch, in a file whose Object tab Blender never laid out:
    Blender's own layout then shows it open, the others as their defaults, and every panel in
    the order of a file Touch never touched."""
    b.reset(style="CLASSIC")
    reference = [name for name, _ in _blender_panels(b, "OBJECT")]
    b.reset()
    _object_tab(b)
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]
    header = b.scroll_to(panel, text="Visibility", cls="SKSectionHeader")
    assert header.get("v") == "Collapsed"
    b.tap(header)
    b.wait_until(lambda: _state(b, "Visibility") == "Expanded", what="Visibility opened")
    b.tap(b.scroll_to(panel, text="Relations", cls="SKSectionHeader"))
    time.sleep(0.8)
    panels = _blender_panels(b, "OBJECT")
    state = dict(panels)
    assert state.get("OBJECT_PT_visibility") is True, "Blender's layout has Visibility closed: %r" % panels
    assert state.get("OBJECT_PT_relations") is True, "Blender's layout has Relations closed: %r" % panels
    assert state.get("OBJECT_PT_transform") is True and state.get("OBJECT_PT_collections") is False, panels
    assert [name for name, _ in panels] == reference, (
        "the panels' order differs from a file Touch never touched: %r, there %r" % ([n for n, _ in panels], reference))


# ---------------------------------------------------------------------------- the other kinds

def _modifier_card(b, kind, name):
    import test_modifiers as tm
    b.py("import bpy\nbpy.context.object.modifiers.new(%r, %r)\nbpy.ops.ed.undo_push(message='a modifier')" % (name, kind))
    tm.open_modifiers_tab(b)
    return tm, tm.card_of(b, name)


def test_a_modifiers_sub_panel_is_open_as_the_modifiers_own_flag_says(b):
    """A per-item panel: Multires' Advanced sub-panel. Opened in Touch, Blender's own layout of
    the same modifier shows it open (the modifier's `ui_expand_flag` is the one state)."""
    b.reset()
    tm, card = _modifier_card(b, "MULTIRES", "Multires")
    header = b.one(text="Advanced", cls="SKSectionHeader", inside=card)
    assert header.get("v") == "Collapsed"
    b.tap(header)
    b.wait_until(lambda: b.one(text="Advanced", cls="SKSectionHeader", inside=tm.card_of(b, "Multires")).get("v") == "Expanded",
                 what="Advanced opened")
    time.sleep(0.6)
    state = dict(_blender_panels(b, "MODIFIER"))
    assert state.get("MOD_PT_Multires_advanced") is True, "Blender's layout has Advanced closed: %r" % state
    assert state.get("MOD_PT_Multires_generate") is False, "Blender's layout has Generate open: %r" % state


def test_a_layout_panel_is_open_as_its_property_says(b):
    """A layout panel bound to a property: Subdivision Surface's Advanced (`open_advanced_panel`)."""
    b.reset()
    tm, card = _modifier_card(b, "SUBSURF", "Subdivision")
    OPEN = "result = bpy.context.object.modifiers['Subdivision'].open_advanced_panel"
    header = b.one(text="Advanced", cls="SKSectionHeader", inside=card)
    assert (header.get("v") == "Expanded") == b.py(OPEN)
    was = b.py(OPEN)
    b.tap(header)
    b.wait_until(lambda: b.py(OPEN) == (not was), what="open_advanced_panel following the tap")
    # Set in the file: the section follows at its next build (a tab left and come back to).
    b.py("bpy.context.object.modifiers['Subdivision'].open_advanced_panel = %r" % was)
    b.tap(b.one(text="Object", cls="SKTabButton"))
    time.sleep(0.6)
    b.tap(b.one(text="Modifiers", cls="SKTabButton"))
    b.wait_until(lambda: (b.one(text="Advanced", cls="SKSectionHeader", inside=tm.card_of(b, "Subdivision")).get("v") == "Expanded") == was,
                 what="the section following the property")


def test_a_section_of_sharits_own_is_as_its_default_after_a_new_file(b):
    b.reset()
    _object_tab(b)
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]
    name = "All Properties (automatic layout)"
    header = b.scroll_to(panel, text=name, cls="SKSectionHeader")
    assert header.get("v") == "Collapsed"
    b.tap(header)
    b.wait_until(lambda: _state(b, name) == "Expanded", what="the section opened")
    b.py(FACTORY, timeout=60.0, window=False)
    time.sleep(1.5)
    _object_tab(b)
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]
    assert b.scroll_to(panel, text=name, cls="SKSectionHeader").get("v") == "Collapsed", (
        "a new file shows SHARiT's own section as the last file left it")


def test_a_node_groups_panel_is_open_as_the_modifiers_property_says(b):
    """A Geometry Nodes modifier's interface panel: Blender binds it to the modifier's own
    `properties.panels.open_<the panel's identifier>` (`node_caller_ui.cc`,
    `draw_interface_panel_as_panel`)."""
    import test_modifiers as tm
    b.reset()
    b.py("import bpy\nob = bpy.context.object\n"
         "g = bpy.data.node_groups.new('Bench Group', 'GeometryNodeTree')\n"
         "g.interface.new_socket('Geometry', in_out='INPUT', socket_type='NodeSocketGeometry')\n"
         "g.interface.new_socket('Geometry', in_out='OUTPUT', socket_type='NodeSocketGeometry')\n"
         "p = g.interface.new_panel('Bench Panel')\n"
         "g.interface.new_socket('Size', in_out='INPUT', socket_type='NodeSocketFloat', parent=p)\n"
         "i = g.nodes.new('NodeGroupInput'); o = g.nodes.new('NodeGroupOutput')\n"
         "g.links.new(i.outputs[0], o.inputs[0])\n"
         "m = ob.modifiers.new('Bench Nodes', 'NODES'); m.node_group = g\n"
         "bpy.ops.ed.undo_push(message='a node modifier')\n")
    OPEN = ("m = bpy.context.object.modifiers['Bench Nodes']\n"
            "names = [k for k in m.properties.panels.bl_rna.properties.keys() if k.startswith('open_')]\n"
            "result = [len(names), getattr(m.properties.panels, names[0]) if names else None]")
    count, was = b.py(OPEN)
    assert count == 1, "the modifier has %d panel properties" % count
    tm.open_modifiers_tab(b)
    header = b.wait_for(text="Bench Panel", cls="SKSectionHeader")
    assert (header.get("v") == "Expanded") == was, "the section is %s, Blender's property says open = %r" % (header.get("v"), was)
    b.tap(header)
    b.wait_until(lambda: b.py(OPEN)[1] == (not was), what="the modifier's panel property following the tap")


def test_a_nodes_panel_is_open_as_blenders_layout_panel_says(b):
    """A node's own panel in the Material tab's node view (the Principled BSDF's Subsurface):
    Blender keeps it as a layout panel's state in the Surface panel (`node_templates.cc`,
    `Layout::panel`). Opened in Touch, Blender's own layout of the same tab shows more of the
    node's settings than in a file Touch never touched."""
    def surface_buttons():
        b.py(CLASSIC % "MATERIAL")
        last = None
        for _ in range(30):
            time.sleep(0.6)
            blocks = [k for k in b.blender_ui() if k.get("area") == "PROPERTIES" and "surface" in (k.get("panel") or "").lower()]
            now = sum(len(k.get("buttons", [])) for k in blocks)
            if now and now == last:
                return now
            last = now
        raise AssertionError("Blender's own Surface panel did not come to rest")

    b.reset(style="CLASSIC")
    reference = surface_buttons()
    b.reset()
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Material", cls="SKTabButton"))
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Surface", cls="SKSectionHeader", inside=v)][0]
    header = b.scroll_to(panel, text="Subsurface", cls="SKSectionHeader")
    assert header.get("v") == "Collapsed", "the Principled BSDF's Subsurface panel is open in a new file"
    b.tap(header)
    b.wait_until(lambda: b.one(text="Subsurface", cls="SKSectionHeader").get("v") == "Expanded", what="Subsurface opened")
    time.sleep(0.6)
    opened = surface_buttons()
    assert opened > reference, ("Blender's own Surface panel shows %d buttons after Subsurface was opened in "
                                "Touch, %d in a file Touch never touched" % (opened, reference))


def test_a_saved_files_sections_and_load_ui_off(b):
    """Blender's rule for a file's interface: a file opened with its interface shows its own
    panels' states; opened with Load UI off, the interface stays as it is (`wm_files.cc`,
    `load_ui`)."""
    b.reset()
    paths = b.py("import bpy, os\n"
                 "plain = os.path.join(bpy.app.tempdir, 'sections_plain.blend')\n"
                 "bpy.ops.wm.save_as_mainfile(filepath=plain, copy=True)\n"
                 "result = [plain, os.path.join(bpy.app.tempdir, 'sections_closed.blend')]")
    _object_tab(b)
    b.tap(b.one(text="Transform", cls="SKSectionHeader"))
    b.wait_until(lambda: _state(b, "Transform") == "Collapsed", what="Transform closed")
    b.py("import bpy\nbpy.ops.wm.save_as_mainfile(filepath=%r, copy=True)" % paths[1])

    def opened(path, load_ui):
        b.py("import bpy\nbpy.ops.wm.open_mainfile(filepath=%r, load_ui=%r)" % (path, load_ui),
             timeout=60.0, window=False)
        time.sleep(1.5)
        _object_tab(b)
        return _state(b, "Transform")

    b.py(FACTORY, timeout=60.0, window=False)
    time.sleep(1.5)
    _object_tab(b)
    assert _state(b, "Transform") == "Expanded"
    assert opened(paths[1], True) == "Collapsed", "the file saved with Transform closed opens with it open"
    assert opened(paths[0], False) == "Collapsed", "Load UI off changed the interface: Transform is open"
    assert opened(paths[0], True) == "Expanded", "the file saved with Transform open opens with it closed"


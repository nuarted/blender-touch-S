"""Rows of Properties that come from the file, an add-on or a library (Touch).

The rest of the lines the old panels self-test (`sharit_panels_check.mm`) reported as FAIL on a
bare file on 12-02. Each needs a scene the self-test no longer gets (its script is gone); here
the scene is made in the file by Python (a file's content, not a person's touch), and the row is
then used as a person uses it and read from Blender.

Blender's behaviour, from its sources:
- A Geometry Nodes modifier shows its group's inputs by their names, each with the socket's own
  field and unit (`geometry_nodes_caller_ui.cc`, `draw_property_for_socket`). The socket's
  minimum and maximum are the input's soft range in Blender 5.3 (read from the property in the
  test), so a typed value beyond them is kept.
- A property changed in a library override has `BUT_OVERRIDDEN` (`interface.cc`) and is drawn
  in the override colour (`interface_anim.cc`).
- The eyedropper beside a data-block field picks the object tapped in the 3D view; Esc cancels
  (`eyedroppers/eyedropper_datablock.cc`). In Touch a bar with Cancel shows while it runs.
- An add-on can add a section to a tab with a description file
  (`<add-on>/sharit_panels/<tab>.json`, `sharit_panel_desc.cc`, `addon_files`; for tests
  `Documents/sharit_panels/addons/<add-on>/<tab>.json`): it goes after the section its `after`
  names. This one is SHARiT's own rule, not Blender's."""

import json
import os
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402
import test_property_fields as pf  # noqa: E402
import test_row_actions as ra  # noqa: E402

OVERRIDDEN = 8

NODES = ("import bpy\nob = bpy.context.object\n"
         "g = bpy.data.node_groups.new('Bench Group', 'GeometryNodeTree')\n"
         "g.interface.new_socket('Geometry', in_out='INPUT', socket_type='NodeSocketGeometry')\n"
         "g.interface.new_socket('Geometry', in_out='OUTPUT', socket_type='NodeSocketGeometry')\n"
         "s = g.interface.new_socket('Size', in_out='INPUT', socket_type='NodeSocketFloat')\n"
         "s.subtype = 'DISTANCE'; s.min_value = 0.0; s.max_value = 10.0; s.default_value = 1.0\n"
         "g.interface.new_socket('Count', in_out='INPUT', socket_type='NodeSocketInt')\n"
         "g.interface.new_socket('Smooth', in_out='INPUT', socket_type='NodeSocketBool')\n"
         "g.interface.new_socket('Offset', in_out='INPUT', socket_type='NodeSocketVector')\n"
         "g.interface.new_socket('Target', in_out='INPUT', socket_type='NodeSocketObject')\n"
         "i = g.nodes.new('NodeGroupInput'); o = g.nodes.new('NodeGroupOutput')\n"
         "g.links.new(i.outputs[0], o.inputs[0])\n"
         "m = ob.modifiers.new('Bench Nodes', 'NODES'); m.node_group = g\n"
         "bpy.ops.ed.undo_push(message='a node modifier')\n")
# (Blender 5.3 keeps a node modifier's input values in `properties.inputs.<identifier>.value`.)
SIZE = ("m = bpy.context.object.modifiers['Bench Nodes']\n"
        "ident = [s.identifier for s in m.node_group.interface.items_tree if s.name == 'Size'][0]\n"
        "result = m.path_resolve('properties.inputs.%s.value' % ident)")


RANGE = ("m = bpy.context.object.modifiers['Bench Nodes']\n"
         "ident = [s.identifier for s in m.node_group.interface.items_tree if s.name == 'Size'][0]\n"
         "p = m.path_resolve('properties.inputs.%s' % ident).bl_rna.properties['value']\n"
         "result = [p.soft_max, p.hard_max]")


def test_a_node_modifiers_inputs_show_by_name_with_their_limits(b):
    b.reset()
    b.py(NODES)
    tm.open_modifiers_tab(b)
    size = b.wait_for(text="Size", cls="SKNumberField")
    assert size.get("v") == "1 m", "Size (a distance) shows %r" % size.get("v")
    b.one(text="Count", cls="SKNumberField")
    b.one(text="Smooth", cls="SKSwitch")
    offset = [v for v in b.find(cls="SKNumberField") if v.text.startswith("Offset")]
    assert [v.text for v in sorted(offset, key=lambda v: v.center[1])] == ["Offset X", "Offset Y", "Offset Z"]
    b.one(text="Target", cls="SKSearchField")
    # An edit and its undo; then beyond the socket's maximum of 10.
    pf._pad(b, size, ["4", "Done"])
    b.wait_until(lambda: b.py(SIZE) == 4.0, what="Size at 4")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(SIZE) == 1.0, what="Undo putting Size back")
    # Beyond the socket's maximum of 10. In Blender 5.3 the socket's minimum and maximum are the
    # input's SOFT range (what a drag sweeps); its hard range is read here from Blender's own
    # property, and a typed value is held only by that, as in Blender's panel.
    soft_max, hard_max = b.py(RANGE)
    assert soft_max == 10.0, soft_max
    pf._pad(b, b.one(text="Size", cls="SKNumberField"), ["2", "5", "Done"])
    b.wait_until(lambda: b.py(SIZE) == min(25.0, hard_max), what="Size at the typed 25, or Blender's hard maximum")


# ---------------------------------------------------------------------------- library override

OVERRIDE = (
    "import bpy, os\n"
    "path = os.path.join(bpy.app.tempdir, 'bench_lib.blend')\n"
    "src = bpy.data.objects.new('Lib Empty', None)\n"
    "bpy.data.libraries.write(path, {src})\n"
    "bpy.data.objects.remove(src)\n"
    "with bpy.data.libraries.load(path, link=True) as (data_from, data_to):\n"
    "    data_to.objects = ['Lib Empty']\n"
    "linked = data_to.objects[0]\n"
    "bpy.context.collection.objects.link(linked)\n"
    "ov = linked.override_create(remap_local_usages=True)\n"
    "if ov.name not in bpy.context.collection.objects:\n"
    "    bpy.context.collection.objects.link(ov)\n"
    "for o in bpy.context.view_layer.objects:\n"
    "    o.select_set(o == ov)\n"
    "bpy.context.view_layer.objects.active = ov\n"
    "ov.location.x = 2.0\n"
    "ov.override_library.operations_update()\n"
    "bpy.ops.ed.undo_push(message='a library override')\n"
    "result = [ov.name, ov.override_library is not None,\n"
    "          sorted(p.rna_path for p in ov.override_library.properties)]\n")


def test_an_overridden_property_shows_the_override_colour(b):
    b.reset()
    made = b.py(OVERRIDE)
    assert made[1] and "location" in made[2], "the override was not made: %r" % (made,)
    ra._object_tab(b)
    b.wait_until(lambda: pf._field(b, "Location X").get("v") == "2 m",
                 what="the override object's Location X in the tab")
    b.wait_until(lambda: pf._field(b, "Location X").get("ps", 0) & OVERRIDDEN,
                 what="Location X in the override colour")
    scale = pf._field(b, "Scale X").get("ps", 0)
    assert not scale & OVERRIDDEN, "Scale X (not overridden) is in the override colour"


# ---------------------------------------------------------------------------- the eyedropper

TARGET = ("import bpy\n"
          "t = bpy.data.objects.new('Bench Target', None)\n"
          "t.empty_display_size = 1.0\n"
          "bpy.context.collection.objects.link(t)\n"
          "t.location = (0.0, -4.0, 0.0)\n"
          "bpy.ops.ed.undo_push(message='a target')\n")
TARGET_AT = ("import bpy\nfrom bpy_extras.view3d_utils import location_3d_to_region_2d\n"
             "best = None\n"
             "for a in bpy.context.screen.areas:\n"
             "    if a.type == 'VIEW_3D':\n"
             "        for r in a.regions:\n"
             "            if r.type == 'WINDOW' and (best is None or r.width * r.height > best[1].width * best[1].height):\n"
             "                best = (a, r)\n"
             "p = location_3d_to_region_2d(best[1], best[0].spaces[0].region_3d, bpy.data.objects['Bench Target'].location)\n"
             "result = [best[1].x + p.x, best[1].y + p.y]\n")
PARENT = "result = bpy.data.objects['Cube'].parent.name if bpy.data.objects['Cube'].parent else None"


def _parent_eyedropper(b):
    panel = [v for v in b.find(cls="SKScrollView") if b.find(text="Transform", cls="SKSectionHeader", inside=v)][0]
    header = b.one(text="Relations", cls="SKSectionHeader")
    if header.get("v") != "Expanded":
        b.tap(header)
        time.sleep(0.8)
    parent = b.scroll_to(panel, text="Parent", cls="SKSearchField")
    droppers = [v for v in b.find(text="Eyedropper", cls="SKButton")
                if abs(v.center[1] - parent.center[1]) < 12]
    assert len(droppers) == 1, "%d eyedroppers beside Parent" % len(droppers)
    return droppers[0]


def test_the_eyedropper_beside_parent_picks_the_object_tapped(b):
    b.reset()
    b.py(TARGET)
    ra._object_tab(b)
    b.tap(_parent_eyedropper(b))
    cancel = b.wait_for(text="Cancel", cls="SKButton", timeout=5.0)
    assert cancel.reachable
    x, y = b.py(TARGET_AT)
    b.tap(b.region_point(x, y))
    b.wait_until(lambda: b.py(PARENT) == "Bench Target", what="the cube's parent picked")
    b.wait_gone(text="Cancel", cls="SKButton")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(PARENT) is None, what="Undo taking the parent off")


def test_the_eyedroppers_cancel_picks_nothing(b):
    b.reset()
    b.py(TARGET)
    ra._object_tab(b)
    b.tap(_parent_eyedropper(b))
    b.tap(b.wait_for(text="Cancel", cls="SKButton", timeout=5.0))
    b.wait_gone(text="Cancel", cls="SKButton")
    assert b.py(PARENT) is None
    # The view is the view again: a tap on the target selects it, it is not picked as parent.
    x, y = b.py(TARGET_AT)
    b.tap(b.region_point(x, y))
    time.sleep(0.6)
    assert b.py(PARENT) is None


# ---------------------------------------------------------------------------- an add-on's section

def test_an_add_ons_description_file_adds_its_section(b):
    """The file is there when the app starts (descriptions are read once), so the app is started
    again with it, and again without it afterwards."""
    folder = os.path.join(b.docs, "sharit_panels", "addons", "sharit_bench_addon")
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "properties_object.json"), "w") as f:
        json.dump({"sections": [{"id": "SHARIT_BENCH_PT_addon", "title": "Bench Add-on",
                                 "after": "OBJECT_PT_relations",
                                 "rows": [{"prop": "pass_index", "text": "Pass Index"}]}]}, f)
    try:
        b.quit()
        time.sleep(1.0)
        b.launch()
        b.reset()
        ra._object_tab(b)
        heads = [h.text for h in sorted(b.find(cls="SKSectionHeader", shown=False),
                                        key=lambda h: h.frame[1])]
        # (An add-on's section says whose it is after its title.)
        mine = [h for h in heads if h.startswith("Bench Add-on") and "sharit_bench_addon" in h]
        assert len(mine) == 1, "no section of the add-on: %r" % heads
        assert heads.index(mine[0]) == heads.index("Relations") + 1, heads
        header = b.one(text=mine[0], cls="SKSectionHeader")
        if header.get("v") != "Expanded":
            b.tap(header)
        field = b.wait_for(text="Pass Index", cls="SKNumberField")
        pf._pad(b, field, ["7", "Done"])
        b.wait_until(lambda: b.py("result = bpy.context.object.pass_index") == 7, what="Pass Index 7")
    finally:
        shutil.rmtree(os.path.join(b.docs, "sharit_panels", "addons", "sharit_bench_addon"),
                      ignore_errors=True)
        b.quit()
        time.sleep(1.0)
        b.launch()

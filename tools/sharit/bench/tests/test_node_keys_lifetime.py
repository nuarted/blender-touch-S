# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The node canvas's own views through the things that free and remake a material's node tree
and the editor showing it: undo, and a file load. The tree is a material's own (an embedded node
tree, in no list of Blender's data: its key names the material and the path through it).

A person's steps, in the Shading workspace with its drawer open (the Shader Editor in it):
a tap on Principled BSDF selects it, a tap on its rows opens the inspector beside it (Blender's
sidebar for the node, `sharit_node_inspector.mm`), a value typed there sets the socket's value
(Blender's `default_value`), Undo takes it back. (Undo with the inspector open is the keyboard's
Command-Z, `ed.undo` in `km_screen`: the popover covers the Undo button, as any popover on iOS;
the bench has no keyboard, so the test runs `ed.undo` in the window as the key does.) After the undo the inspector
still shows that node, with Blender's value as undo left it, and a value typed there goes to the
tree undo remade. After a file load the inspector is gone with the editor it was in, and the new
file's node opens one as before.

Sources: `sharit_node_inspector.mm` (F2, 12-04: the inspector keeps its node by name, never a
pointer: its region's place `keys::Place` and the node's key `keys::Data`, the material and the
path through it); `sharit_keys.cc` (`Data::of`: an embedded data-block is named by its owner,
`RNA_path_from_real_ID_to_struct`); Blender's memfile undo (`BKE_memfile_undo_decode`: the
material and its tree are read again, at new addresses). The app runs with `MallocScribble`, so
the old tree read through an old address shows."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import workspace_steps as steps  # noqa: E402

TREE = "bpy.data.materials['Material'].node_tree"
UNDO = ("with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):\n"
        "    bpy.ops.ed.undo()\n")
ROUGHNESS = "result = round(%s.nodes['Principled BSDF'].inputs['Roughness'].default_value, 3)" % TREE


def _shading(b):
    """The Shading workspace with its drawer open: the material's tree on the native canvas."""
    steps.switch_workspace(b, "Shading")
    if b.one(text="Drawer", cls="SKToggleButton").get("v") != "1":
        steps.toggle(b, "Drawer")
    b.wait_until(lambda: any(i["label"] == "Node Principled BSDF"
                             for i in b.canvas_items("NODE_EDITOR")),
                 what="Principled BSDF on the canvas")


def _open_inspector(b):
    """A tap on the node selects it; a tap on its Roughness row opens the inspector beside it."""
    items = b.canvas_items("NODE_EDITOR")
    node = [i for i in items if i["label"] == "Node Principled BSDF"][0]
    b.tap(node["center"])
    time.sleep(0.6)
    row = [i for i in b.canvas_items("NODE_EDITOR")
           if i["label"] == "Roughness, input of Principled BSDF"][0]
    # The row's middle, on the node's body (the socket itself is at the row's left end).
    b.tap((node["center"][0], row["center"][1]))
    return b.wait_at_rest(text="Roughness", cls="SKNumberField")


def _inspector_open(b):
    return bool(b.find(text="Principled BSDF", cls="UILabel"))


def _shows(b, value):
    b.wait_until(lambda: (b.find(text="Roughness", cls="SKNumberField") or [{}])[0].get("v") == value,
                 what="the inspector's Roughness at %s" % value)


def test_the_inspector_of_a_materials_node_through_undo_and_a_file_load(b):
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    b.reset()
    _shading(b)
    assert b.py(ROUGHNESS) == 0.5
    field = _open_inspector(b)
    assert field.get("v") == "0.500", field.get("v")

    b.type_number(field, "0.9")
    b.wait_until(lambda: b.py(ROUGHNESS) == 0.9, what="Roughness 0.9 in Blender")
    _shows(b, "0.900")

    # Undo reads the material and its tree again, at new addresses.
    b.py(UNDO)
    b.wait_until(lambda: b.py(ROUGHNESS) == 0.5, what="Roughness back to 0.5 after undo")
    assert _inspector_open(b), "the inspector closed on undo; its node is still there"
    _shows(b, "0.500")
    # A value typed now goes to the tree undo made.
    b.type_number(b.wait_at_rest(text="Roughness", cls="SKNumberField"), "0.3")
    b.wait_until(lambda: b.py(ROUGHNESS) == 0.3, what="Roughness 0.3 in the tree after undo")
    _shows(b, "0.300")

    # A file load: every editor and tree is new; the inspector goes with its editor.
    b.reset()
    _shading(b)
    time.sleep(0.8)
    assert not _inspector_open(b), "the inspector of the file before is still shown"
    assert b.py(ROUGHNESS) == 0.5
    field = _open_inspector(b)
    assert field.get("v") == "0.500", field.get("v")
    b.type_number(field, "0.7")
    b.wait_until(lambda: b.py(ROUGHNESS) == 0.7, what="Roughness 0.7 after the file load")
    assert b.alive()

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The node editor's walk: a small Geometry Nodes tree built by touch, step by step, as a person
does it in the Geometry Nodes workspace as it opens (the node editor in the drawer under the 3D
view). Each step is a test; the scene a step starts from is set up through Python, nothing under
test is. (The master's order, 11-29: "Geometry Nodes easy by touch".)

The walk: New (in `test_node_framing.py`); a node from the bar's Add; dropped on the link; a value
typed on its field; a second node from a long press on the empty canvas; linked by a drag from
socket to socket; deleted from its long-press menu; Undo. Part 2 (11-30): a link dragged from a
socket and dropped on empty canvas, Blender's search of the nodes that take it, a pick.

Written from Blender's sources (PHASE1.md, "Writing a test"), each step's gesture as Blender
defines it; manual pages under interface/controls/nodes/, keymap `km_node_editor` in
`blender_default.py`:
- Add: the Add menu (`NODE_MT_add`, Shift-A; Touch's Add sheet lists the same entries).
- Dropped on a link: editing.rst ("Dragging a node on top of an existing link will ...
  insert"), arranging.rst (Auto-Offset); the node moved by a drag (`node.translate_attach` on
  the select mouse's CLICK_DRAG): the drag starts on the node's header.
- Socket to socket: editing.rst, "Connecting Sockets" (LMB-drag from a socket, release on
  another); `node.link` on LEFTMOUSE CLICK_DRAG: the drag starts on the socket.
- A link dropped on empty canvas: node_editors.rst (the search of compatible nodes);
  `space_node/link_drag_search.cc`.
- The long-press menu: Blender's context menu (`NODE_MT_context_menu` on the context-menu
  event, RMB); Delete is `node.delete` (X), Mute `node.mute_toggle` (M), both on the selection.
- A value on a node: the node's own field (the socket's value), as Blender draws it.
"""

import time

import test_search as _search
import workspace_steps as steps
from test_geometry_nodes import TREE, _sheet_row

ROW = "SKOverlayRowCell"

GROUP = "bpy.context.object.modifiers[0].node_group"
NODES = "result = [n.name for n in %s.nodes]" % GROUP
LINKS = ("result = [[l.from_node.name, l.from_socket.name, l.to_node.name, l.to_socket.name] "
         "for l in %s.links]" % GROUP)
OFFSET = "result = list(%s.nodes['Set Position'].inputs['Offset'].default_value)" % GROUP
# The highest vertex of the cube as the modifier makes it.
TOP = """
_d = bpy.context.evaluated_depsgraph_get()
_o = bpy.context.object.evaluated_get(_d)
result = round(max(v.co.z for v in _o.data.vertices), 3)
"""

# The tree with Set Position between Group Input and Group Output (as the first steps leave it).
WITH_SET_POSITION = TREE + """
_s = _g.nodes.new("GeometryNodeSetPosition"); _s.location = (-60, 120)
for _l in list(_g.links):
    _g.links.remove(_l)
_g.links.new(_i.outputs[0], _s.inputs[0]); _g.links.new(_s.outputs[0], _u.inputs[0])
for _n in _g.nodes:
    _n.select = False
"""


def _open(b, setup=None):
    """Geometry Nodes as it opens, the drawer open (the node editor shows in it)."""
    if setup:
        # (An undo step of its own: a script's changes push none, and the walk's Undo would go
        # back past them.)
        b.py(setup + "\nbpy.ops.ed.undo_push(message='Walk setup')\n")
    steps.switch_workspace(b, "Geometry Nodes")
    if b.one(text="Drawer", cls="SKToggleButton").get("v") != "1":
        steps.toggle(b, "Drawer")
    time.sleep(1.2)


def _item(b, label):
    return b.canvas_item("NODE_EDITOR", label)


def _links(b):
    return [tuple(l) for l in b.py(LINKS)]


def test_a_node_from_the_bar_dropped_on_the_link_is_inserted(b):
    """New, then the bar's Add > Geometry > Write > Set Position, then the node dragged by its
    header onto the link between Group Input and Group Output: it is linked in between."""
    _open(b)
    b.tap(b.one(text="New Node Tree", cls="SKButton", inside=b.one(ident="drawer.bar")))
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    b.wait_until(lambda: b.py("result = len(bpy.context.object.modifiers)") == 1, what="the tree")
    time.sleep(1.0)
    b.tap(b.one(text="Add", cls="SKButton", inside=b.one(ident="drawer.bar")))
    b.tap(_sheet_row(b, "Geometry"))
    b.tap(_sheet_row(b, "Write"))
    b.tap(_sheet_row(b, "Set Position"))
    b.wait_until(lambda: "Set Position" in b.py(NODES), what="the Set Position node")
    b.wait_gone(cls="UITableView")
    time.sleep(0.8)
    head = _item(b, "Node Set Position")
    inp = _item(b, "Geometry, output of Group Input")["center"]
    out = _item(b, "Geometry, input of Group Output")["center"]
    # Its header to just above the link's middle (the node then lies across the link).
    start = (head["frame"][0] + 40.0, head["center"][1])
    end = ((inp[0] + out[0]) / 2.0 - 60.0, (inp[1] + out[1]) / 2.0 - 20.0)
    b.drag(start, end, ms=900, hold_ms=150)
    b.wait_until(lambda: ("Set Position", "Geometry", "Group Output", "Geometry") in _links(b),
                 what="Set Position linked in")
    assert ("Group Input", "Geometry", "Set Position", "Geometry") in _links(b), _links(b)


def test_a_node_added_from_the_bar_is_in_sight(b):
    """The bar's Add > Geometry > Write > Set Position in the drawer: the node comes up clear of
    the tool strip with its last row (Offset Z) on the canvas, so the next tap can edit it.
    (Until 11-30 Blender put its top left corner at the view's middle and the tall node ran off
    the canvas's bottom; Offset Z was under the screen's edge.)"""
    _open(b, TREE + "\nbpy.ops.ed.undo_push(message='Walk setup')\n")
    b.tap(b.one(text="Add", cls="SKButton", inside=b.one(ident="drawer.bar")))
    b.tap(_sheet_row(b, "Geometry"))
    b.tap(_sheet_row(b, "Write"))
    b.tap(_sheet_row(b, "Set Position"))
    b.wait_until(lambda: "Set Position" in b.py(NODES), what="the Set Position node")
    b.wait_gone(cls="UITableView")
    time.sleep(1.2)  # (The view's smooth move.)
    strip = [v for v in b.find(cls="SKSegmentedControl")
             if b._is_inside(b.one(text="Cut Links", cls="SKSegmentView"), v, b.views(refresh=False))][0]
    head = _item(b, "Node Set Position")
    assert head["frame"][1] >= strip.frame[1] + strip.frame[3], (head["frame"], strip.frame)
    off = _item(b, "Offset, input of Set Position")["center"]
    pitch = _item(b, "Position, input of Set Position")["center"][1] - \
        _item(b, "Selection, input of Set Position")["center"][1]
    screen_bottom = b.screen[1] + b.screen[3]  # (Some views reach below the window.)
    assert off[1] + 2.4 * pitch <= screen_bottom, (off, pitch, screen_bottom)


def test_a_value_typed_on_the_pad_is_set(b):
    """Set Position selected by a tap, then a tap on its Offset Z field: the inspector with the
    node's values; a tap on its Z, 1 on the number pad and Done: the offset is (0, 0, 1), the cube
    is a metre higher, and the inspector is back with the value. (Until 11-30 Done did nothing:
    the pad opened as a popover of its own in the inspector's place, the inspector closed and
    freed its rows, the pad's field with them.)"""
    _open(b, WITH_SET_POSITION)
    assert b.py(TOP) == 1.0
    b.tap(_item(b, "Node Set Position")["center"])
    time.sleep(0.5)
    # The Z field on the node: under the Offset socket's row, two vector rows down (the node's
    # rows from its sockets, whatever the zoom).
    off = _item(b, "Offset, input of Set Position")["center"]
    out = _item(b, "Geometry, output of Set Position")["center"]
    pitch = _item(b, "Position, input of Set Position")["center"][1] - \
        _item(b, "Selection, input of Set Position")["center"][1]
    b.tap((off[0] + 0.61 * (out[0] - off[0]), off[1] + 1.84 * pitch))
    z = b.wait_at_rest(text="Offset Z", cls="SKNumberField")
    b.type_number(z, "1")
    b.wait_until(lambda: b.py(OFFSET) == [0.0, 0.0, 1.0], what="the offset (0, 0, 1)")
    assert b.py(TOP) == 2.0, b.py(TOP)
    # The inspector again, with the value, for the next edit.
    z = b.wait_at_rest(text="Offset Z", cls="SKNumberField")
    assert z.reachable, z
    assert "1" in (z.get("v") or ""), z.get("v")


def test_a_node_from_a_long_press_is_linked_socket_to_socket(b):
    """A long press on the empty canvas: Add, Mesh > Operations > Extrude Mesh; then a drag from
    Set Position's Geometry output to Extrude Mesh's Mesh input, and one from Extrude Mesh's
    Mesh output to Group Output: the cube is extruded."""
    _open(b, WITH_SET_POSITION)
    before = b.py("_d = bpy.context.evaluated_depsgraph_get()\n"
                  "result = len(bpy.context.object.evaluated_get(_d).data.polygons)")
    inp = _item(b, "Node Group Input")
    # Under Group Input's body, above the screen's edge.
    b.long_press((inp["center"][0], min(inp["frame"][1] + 115.0, 1012.0)))
    b.tap(_sheet_row(b, "Mesh"))
    b.tap(_sheet_row(b, "Operations"))
    b.tap(_sheet_row(b, "Extrude Mesh"))
    b.wait_until(lambda: "Extrude Mesh" in b.py(NODES), what="the Extrude Mesh node")
    b.wait_gone(cls="UITableView")
    time.sleep(0.8)
    b.drag(_item(b, "Geometry, output of Set Position")["center"],
           _item(b, "Mesh, input of Extrude Mesh")["center"], ms=900, hold_ms=100)
    b.wait_until(lambda: ("Set Position", "Geometry", "Extrude Mesh", "Mesh") in _links(b),
                 what="Set Position to Extrude Mesh")
    b.drag(_item(b, "Mesh, output of Extrude Mesh")["center"],
           _item(b, "Geometry, input of Group Output")["center"], ms=900, hold_ms=100)
    b.wait_until(lambda: ("Extrude Mesh", "Mesh", "Group Output", "Geometry") in _links(b),
                 what="Extrude Mesh to Group Output")
    after = b.py("_d = bpy.context.evaluated_depsgraph_get()\n"
                 "result = len(bpy.context.object.evaluated_get(_d).data.polygons)")
    assert after > before, (before, after)


def test_a_node_deleted_from_its_long_press_menu_comes_back_with_undo(b):
    """A long press on Set Position's header: its menu; Delete: the node is gone (and Blender's
    Delete keeps no link through it); the Undo button: it is back, linked as before."""
    _open(b, WITH_SET_POSITION)
    links = sorted(_links(b))
    b.long_press(_item(b, "Node Set Position")["center"])
    b.tap(b.wait_at_rest(text="Delete", cls=ROW))
    b.wait_until(lambda: "Set Position" not in b.py(NODES), what="the node gone")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: "Set Position" in b.py(NODES), what="the node back")
    assert sorted(_links(b)) == links, _links(b)


def test_the_long_press_menu_acts_on_the_pressed_node(b):
    """Group Input selected by a tap, then a long press on Set Position and Delete: Set Position
    is gone and Group Input is still there. (Until 11-30 the long press opened Blender's menu with
    the selection as it was, so Delete removed Group Input, the node the finger was NOT on.)"""
    _open(b, WITH_SET_POSITION + "\nbpy.ops.ed.undo_push(message='Walk setup')\n")
    b.tap(_item(b, "Node Group Input")["center"])
    time.sleep(0.5)
    b.long_press(_item(b, "Node Set Position")["center"])
    b.tap(b.wait_at_rest(text="Delete", cls=ROW))
    b.wait_until(lambda: "Set Position" not in b.py(NODES), what="Set Position gone")
    assert sorted(b.py(NODES)) == ["Group Input", "Group Output"], b.py(NODES)


def test_mute_from_the_long_press_menu_and_undo(b):
    """A long press on Set Position, Show/Hide > Mute: the node is muted (the cube is where it
    would be without it: its offset no longer applies); Undo: not muted, the offset applies."""
    _open(b, WITH_SET_POSITION.replace("_s.location = (-60, 120)",
                                       "_s.location = (-60, 120); _s.inputs['Offset'].default_value = (0, 0, 1)")
          + "\nbpy.ops.ed.undo_push(message='Walk setup')\n")
    assert b.py(TOP) == 2.0
    b.long_press(_item(b, "Node Set Position")["center"])
    b.tap(b.wait_at_rest(text="Show/Hide", cls=ROW))
    b.tap(b.wait_at_rest(text="Mute", cls=ROW))
    b.wait_until(lambda: b.py("result = %s.nodes['Set Position'].mute" % GROUP), what="muted")
    assert b.py(TOP) == 1.0, b.py(TOP)
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: not b.py("result = %s.nodes['Set Position'].mute" % GROUP), what="not muted")
    assert b.py(TOP) == 2.0, b.py(TOP)


def test_the_canvas_goes_with_its_tree(b):
    """New, then Undo: the tree taken back (the editor has no tree now): the editor is Blender's empty
    one again, with no tool strip and no path label naming the tree that is gone. (Seen 11-30:
    both stayed over the empty editor.)"""
    _open(b)
    b.tap(b.one(text="New Node Tree", cls="SKButton", inside=b.one(ident="drawer.bar")))
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    b.wait_until(lambda: b.py("result = len(bpy.context.object.modifiers)") == 1, what="the tree")
    b.wait_for(text="Cut Links", cls="SKSegmentView")
    time.sleep(0.6)
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py("result = len(bpy.context.object.modifiers)") == 0,
                 what="the tree taken back")
    time.sleep(1.0)
    b.wait_gone(text="Cut Links", cls="SKSegmentView")
    labels = [v.text for v in b.find(cls="UILabel") if "›" in (v.text or "")]
    assert not labels, "a path label over the empty editor: %r" % labels


MODAL = "result = [o.bl_idname for o in bpy.context.window.modal_operators]"
EXTRUDE_AT = "result = [round(v, 1) for v in %s.nodes['Extrude Mesh'].location]" % GROUP

# Set Position with its output free (the link to Group Output taken off).
OUTPUT_FREE = WITH_SET_POSITION + """
for _l in list(_g.links):
    if _l.from_node == _s:
        _g.links.remove(_l)
"""


def _drop_and_search(b, typed):
    """Set Position's Geometry output dragged onto empty canvas, then `typed` in the search that
    comes up and a tap on its first result."""
    start = _item(b, "Geometry, output of Set Position")["center"]
    b.drag(start, (start[0] + 160.0, start[1] + 40.0), ms=900, hold_ms=150)
    b.wait_for(cls="SHSearchListView")
    _search.keys(b, typed)
    b.wait_until(lambda: _search.rows(b), timeout=4.0, what="results for %r" % typed)
    b.tap(_search.rows(b)[0][0])
    b.wait_gone(cls="SHSearchListView")
    b.wait_until(lambda: "Extrude Mesh" in b.py(NODES), what="the Extrude Mesh node")
    time.sleep(1.2)  # (The view's smooth move.)


def test_a_link_dropped_on_the_canvas_adds_a_linked_node_that_stays_put(b):
    """A link dragged from Set Position's output and dropped on empty canvas: Blender's search of
    the nodes that take it; "extrude" and a tap on Extrude Mesh: the node comes linked, where the
    link was dropped, and stays there: the next touch is the person's (a pan pans the view, a tap
    does not move the node).

    From Blender's sources: the manual (interface/controls/nodes/node_editors.rst: a connection
    dragged from a socket and dropped "above an empty space" opens "a search menu with a list of
    compatible nodes"; the pick adds the node, "which can then be moved and placed");
    `blender_default.py` `km_node_editor` ("node.link" on LEFTMOUSE CLICK_DRAG, the drag starts
    on the socket); `space_node/link_drag_search.cc` (`link_drag_search_exec_fn`: the node's
    linked socket at the drop, then `NODE_OT_translate_attach_remove_on_cancel`, the hold on the
    pointer until a click). SHARiT's Touch departs from the last step on purpose: no pointer
    shows, so the node is placed at the drop and moved by its header like any node. (Until 11-30
    the hold ran: a pan moved the node and a tap threw it to where the finger touched.)"""
    _open(b, OUTPUT_FREE)
    _drop_and_search(b, "extrude")
    assert ("Set Position", "Geometry", "Extrude Mesh", "Mesh") in _links(b), _links(b)
    assert b.py(MODAL) == [], "the node is held on the pointer: %r" % b.py(MODAL)
    placed = b.py(EXTRUDE_AT)
    # A tap on empty canvas, then a pan by one finger: the node stays where it is in the tree.
    frame = _item(b, "Node Group Input")["frame"]
    empty = (frame[0] + frame[2] / 2.0, frame[1] - 60.0)
    b.tap(empty)
    time.sleep(0.6)
    b.drag(empty, (empty[0] + 80.0, empty[1] - 40.0), ms=600)
    time.sleep(0.8)
    assert b.py(EXTRUDE_AT) == placed, (b.py(EXTRUDE_AT), placed)


def test_a_node_from_a_dropped_link_is_in_sight(b):
    """The node the dropped link's search adds comes up whole on the canvas, clear of the tool
    strip, its last row above the window's bottom; Undo takes it and its link off together.
    (Until 11-30 Extrude Mesh ran off the drawer's bottom over Group Output.)"""
    _open(b, OUTPUT_FREE)
    _drop_and_search(b, "extrude")
    strip = [v for v in b.find(cls="SKSegmentedControl")
             if b._is_inside(b.one(text="Cut Links", cls="SKSegmentView"), v, b.views(refresh=False))][0]
    head = _item(b, "Node Extrude Mesh")
    assert head["frame"][1] >= strip.frame[1] + strip.frame[3], (head["frame"], strip.frame)
    last = _item(b, "Offset Scale, input of Extrude Mesh")["center"]
    pitch = last[1] - _item(b, "Offset, input of Extrude Mesh")["center"][1]
    screen_bottom = b.screen[1] + b.screen[3]  # (Some views reach below the window.)
    # (Below Offset Scale: Individual, one row.)
    assert last[1] + 1.6 * pitch <= screen_bottom, (last, pitch, screen_bottom)
    # Undo takes the node and its link off together (the hold's undo step was Blender's).
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: "Extrude Mesh" not in b.py(NODES), what="the node gone after Undo")
    assert _links(b) == [("Group Input", "Geometry", "Set Position", "Geometry")], _links(b)

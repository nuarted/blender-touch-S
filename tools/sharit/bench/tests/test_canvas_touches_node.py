# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The node editor's canvas under a finger and the Pencil (F4 step 3, piece e).

Blender's rule, from its default keymap (`blender_default.py`, `km_node_editor` 2302) and the
manual (interface/controls/nodes/: selecting.rst, arranging.rst, editing.rst "Connecting
Sockets"): a left press selects the node under it and lets the event through
(`_template_node_select`, `select_passthrough`, 2311); a left drag is then, in the keymap's
order, the box select called with "tweak" (`node.select_box` 2336: `space_node/node_select.cc`
`node_box_select_invoke` passes the drag through when it starts on a node), a link when it starts
on a socket (`node.link` 2349), a resize on a node's edge (`node.resize` 2353), and the move of
the selected nodes (`node.translate_attach` 2436). So a drag from empty space draws Blender's
box, which selects the nodes it touches (`node_box_select_exec`); a drag from a node moves it; a
drag from a socket draws a link.

So on the canvas: a finger on a node moves it and a finger on a socket draws a link (row
`canvas_finger_drag_item`); a finger on empty space moves the view (row
`canvas_finger_drag_empty`); the Pencil's drag is Blender's left drag everywhere, so from empty
space it is Blender's own Box Select.
"""

import time

from test_geometry_nodes import NODE_AREA, TREE, open_node_editor

GROUP = "bpy.context.object.modifiers[0].node_group"
# Group Input -> Group Output, nothing selected, as one undo step.
SETUP = TREE + ("for _n in _g.nodes:\n"
                "    _n.select = False\n"
                "bpy.ops.ed.undo_push(message='Canvas setup')\n")
PLACES = "result = {n.name: [round(v, 1) for v in n.location] for n in %s.nodes}" % GROUP
SELECTED = "result = sorted(n.name for n in %s.nodes if n.select)" % GROUP
DESELECT = ("for _n in %s.nodes:\n"
            "    _n.select = False\n"
            "bpy.ops.ed.undo_push(message='No node selected')\n" % GROUP)
LINKS = ("result = [[l.from_node.name, l.from_socket.name, l.to_node.name, l.to_socket.name] "
         "for l in %s.links]" % GROUP)
UNLINK = ("for _l in list(%s.links):\n"
          "    %s.links.remove(_l)\n"
          "bpy.ops.ed.undo_push(message='No link')\n" % (GROUP, GROUP))
VIEW = NODE_AREA + ("result = [round(v, 2) for v in"
                    " _r.view2d.region_to_view(0.0, 0.0) +"
                    " _r.view2d.region_to_view(_r.width, _r.height)]")
# The operators Blender has run and registered, by name (the last is the newest).
RAN = "result = [o.bl_idname for o in bpy.context.window_manager.operators]"
LINK = ["Group Input", "Geometry", "Group Output", "Geometry"]


def _item(b, label):
    return b.canvas_item("NODE_EDITOR", label)


def _same(p, q, by=0.5):
    return all(abs(x - y) <= by for x, y in zip(p, q))


def _empty_place(b):
    """A place on empty canvas: above Group Input, clear of both nodes."""
    frame = _item(b, "Node Group Input")["frame"]
    return (frame[0] + frame[2] / 2.0, frame[1] - 70.0)


def test_fingers_and_pencil_in_the_node_canvas(b):
    """A finger on a node's header moves the node (`node.translate_attach`) and not the view; a
    finger on empty canvas moves the view, moves no node and selects none; the Pencil from empty
    canvas across a node is Blender's Box Select (`node.select_box`), which selects the node it
    touches, moves nothing and leaves the view where it is."""
    open_node_editor(b, SETUP)
    time.sleep(0.8)
    # A finger on a node.
    view, places = b.py(VIEW), b.py(PLACES)
    head = _item(b, "Node Group Output")
    start = (head["frame"][0] + 40.0, head["center"][1])
    b.drag(start, (start[0] + 50.0, start[1] + 60.0), ms=700, hold_ms=150)
    time.sleep(0.6)
    after = b.py(PLACES)
    assert after["Group Output"] != places["Group Output"], "the finger on a node did not move it"
    assert after["Group Input"] == places["Group Input"], (after, places)
    assert _same(b.py(VIEW), view), "the finger on a node moved the view"
    # A finger on empty canvas.
    b.py(DESELECT)
    view, places = b.py(VIEW), b.py(PLACES)
    empty = _empty_place(b)
    b.drag(empty, (empty[0] + 80.0, empty[1] + 30.0), ms=600)
    time.sleep(0.6)
    assert not _same(b.py(VIEW), view), "the finger on empty canvas did not move the view"
    assert b.py(PLACES) == places, "the finger on empty canvas moved a node"
    assert b.py(SELECTED) == [], "the finger on empty canvas drew a selection box"
    # The Pencil from empty canvas, across Group Input's corner.
    view, places = b.py(VIEW), b.py(PLACES)
    frame = _item(b, "Node Group Input")["frame"]
    b.pencil_path([(frame[0] - 40.0, frame[1] - 40.0), (frame[0], frame[1]),
                   (frame[0] + 30.0, frame[1] + 12.0)])
    b.wait_until(lambda: b.py(SELECTED) == ["Group Input"],
                 what="the Pencil's box selecting the node it touched")
    assert b.py(RAN)[-1] == "NODE_OT_select_box", b.py(RAN)[-3:]
    assert b.py(PLACES) == places, "the Pencil's box moved a node"
    assert _same(b.py(VIEW), view), "the Pencil's box moved the view"


def test_a_finger_and_the_pencil_link_sockets_in_the_node_canvas(b):
    """A drag from a socket to another draws a link (`node.link`), by a finger and by the
    Pencil; no node moves and the view stays."""
    open_node_editor(b, SETUP)
    time.sleep(0.8)
    for who in ("finger", "Pencil"):
        b.py(UNLINK)
        time.sleep(0.5)
        assert b.py(LINKS) == []
        view, places = b.py(VIEW), b.py(PLACES)
        out = _item(b, "Geometry, output of Group Input")["center"]
        inp = _item(b, "Geometry, input of Group Output")["center"]
        if who == "finger":
            b.drag(out, inp, ms=800, hold_ms=150)
        else:
            b.pencil_path([out, ((out[0] + inp[0]) / 2.0, (out[1] + inp[1]) / 2.0), inp], ms=800)
        b.wait_until(lambda: b.py(LINKS) == [LINK], what="the %s's link" % who)
        assert b.py(PLACES) == places, "the %s's link moved a node" % who
        assert _same(b.py(VIEW), view), "the %s's link moved the view" % who

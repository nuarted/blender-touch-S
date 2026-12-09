# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""What a touch does on the node editor's canvas, step by step: the undo steps each act makes and
their order. Written before F1 step 2 moved the canvas's acts into the door, to hold them as they
were (`notes/editors-F1-node-gestures-1204.md`).

Blender's sources: `sharit_node_gestures.cc` (the canvas's tap: a tap on empty canvas deselects,
one "Select" step, `finish_selection`; the edge resize, one "Resize Node" step; the stroke tools
Lasso and Cut Links: `node.select_lasso` and `node.links_cut` with the stroke as their `path`;
the long press: on a node it selects it, on empty canvas it opens the Add sheet,
`sharit_node_add_sheet.mm`); `space_node/node_select.cc` (`NODE_OT_select_lasso`),
`space_node/node_relationships.cc` (`NODE_OT_links_cut`), `ed_undo.cc` (the steps, read with
`_sharit_frame.undo_steps`). The tool is chosen on the canvas's tool strip
(`sharit_node_tools.mm`), by a tap as a person does."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_node_walk as walk  # noqa: E402
from test_geometry_nodes import TREE, _sheet_row  # noqa: E402

STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"
LAST_OP = ("_o = bpy.context.window_manager.operators[-1]\n"
           "result = [_o.bl_idname, len(_o.properties.path)]")
WIDTH = "result = round(%s.nodes['Group Output'].width, 1)" % walk.GROUP
SELECTED = "result = sorted(n.name for n in %s.nodes if n.select)" % walk.GROUP
# Every node selected, as one undo step: a tap on empty canvas then has something to deselect.
SETUP = TREE + "\nfor _n in _g.nodes:\n    _n.select = True\n"


def _steps(b):
    return b.py(STEPS)


def _new_steps(b, before, wait=0.8):
    """The undo steps made since `before` (the history as it was then, a prefix of it now)."""
    time.sleep(wait)
    now = _steps(b)
    assert now[:len(before)] == before, "the history changed under the act: %r -> %r" % (
        before[-3:], now[-4:])
    return now[len(before):]


def _tool(b, name):
    b.tap(b.one(text=name, cls="SKSegmentView"))
    b.wait_until(lambda: b.one(text=name, cls="SKSegmentView").get("sel") == 1,
                 what="the %s tool chosen" % name)


def _empty(b):
    """Empty canvas above Group Input."""
    f = walk._item(b, "Node Group Input")["frame"]
    return (f[0] + f[2] / 2.0, f[1] - 70.0)


def _cut_stroke(b):
    """A stroke across the Group Input to Group Output link."""
    out = walk._item(b, "Geometry, output of Group Input")["center"]
    inp = walk._item(b, "Geometry, input of Group Output")["center"]
    mid = ((out[0] + inp[0]) / 2.0, (out[1] + inp[1]) / 2.0)
    return [(mid[0], mid[1] - 60.0), (mid[0], mid[1]), (mid[0], mid[1] + 60.0)]


def _lasso_stroke(b):
    """A loop around Group Input."""
    f = walk._item(b, "Node Group Input")["frame"]
    x0, y0, x1, y1 = f[0] - 24.0, f[1] - 24.0, f[0] + f[2] + 24.0, f[1] + f[3] + 140.0
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0 + 6.0)]


def test_each_act_on_the_node_canvas_is_one_undo_step(b):
    """A tap on empty canvas: one "Select" step, nothing selected. A drag on Group Output's right
    edge: one "Resize Node" step, the node wider. Lasso around Group Input: one "Lasso Select"
    step, Group Input selected, the operator's path as long as the stroke. Cut Links across the
    link: one "Cut Links" step, no link. A node from the Add sheet: one "Add Node" step."""
    walk._open(b, SETUP)
    _tool(b, "Select")
    before = _steps(b)
    b.tap(_empty(b))
    made = _new_steps(b, before)
    assert made == ["Select"], made
    assert b.py(SELECTED) == [], b.py(SELECTED)

    before, width = _steps(b), b.py(WIDTH)
    f = walk._item(b, "Node Group Output")["frame"]
    edge = (f[0] + f[2] - 3.0, f[1] + f[3] + 24.0)
    b.drag(edge, (edge[0] + 70.0, edge[1]), ms=700, hold_ms=150)
    made = _new_steps(b, before)
    assert made == ["Resize Node"], made
    assert b.py(WIDTH) > width, (width, b.py(WIDTH))

    _tool(b, "Lasso")
    before = _steps(b)
    b.pencil_path(_lasso_stroke(b), ms=900)
    made = _new_steps(b, before)
    assert made == ["Lasso Select"], made
    assert b.py(SELECTED) == ["Group Input"], b.py(SELECTED)
    op, points = b.py(LAST_OP)
    assert op == "NODE_OT_select_lasso" and points >= 5, (op, points)

    _tool(b, "Cut Links")
    before = _steps(b)
    b.pencil_path(_cut_stroke(b), ms=600)
    made = _new_steps(b, before)
    assert made == ["Cut Links"], made
    assert b.py(walk.LINKS) == [], b.py(walk.LINKS)
    op, points = b.py(LAST_OP)
    assert op == "NODE_OT_links_cut" and points >= 3, (op, points)

    _tool(b, "Select")
    before = _steps(b)
    inp = walk._item(b, "Node Group Input")
    b.long_press((inp["center"][0], min(inp["frame"][1] + 115.0, 1012.0)))
    b.tap(_sheet_row(b, "Mesh"))
    b.tap(_sheet_row(b, "Operations"))
    b.tap(_sheet_row(b, "Extrude Mesh"))
    b.wait_until(lambda: "Extrude Mesh" in b.py(walk.NODES), what="the Extrude Mesh node")
    made = _new_steps(b, before)
    assert made == ["Add Node"], made


def test_acts_given_at_once_act_in_their_order(b):
    """Cut Links chosen; a tap on empty canvas and at once a stroke across the link: the tap's
    "Select" step comes before the stroke's "Cut Links". Then Select chosen; a drag on Group
    Output's right edge and at once a tap on empty canvas: "Resize Node" then "Select". (A long
    press on a node opens its menu, so a drag right after it closes the menu, as on iOS: no order
    to keep there.)"""
    walk._open(b, SETUP)
    _tool(b, "Cut Links")
    before = _steps(b)
    b.tap(_empty(b), settle=0.0)
    b.pencil_path(_cut_stroke(b), ms=400)
    made = _new_steps(b, before)
    assert made == ["Select", "Cut Links"], made

    _tool(b, "Select")
    before = _steps(b)
    f = walk._item(b, "Node Group Output")["frame"]
    edge = (f[0] + f[2] - 3.0, f[1] + f[3] + 24.0)
    b.drag(edge, (edge[0] + 70.0, edge[1]), ms=500, hold_ms=150)
    b.tap(_empty(b), settle=0.0)
    made = _new_steps(b, before)
    assert made == ["Resize Node", "Select"], made

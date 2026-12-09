# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The node editor's tool strip takes taps: a tap on a tool chooses it, and the tap is not also
the canvas's (no undo step, the selection kept).

Sources: `sharit_node_tools.mm` (the strip, the kit's `SKSegmentedControl`, a custom UIControl,
`SKSegmented.m`); `sharit_editor_canvas.mm` (`gestureRecognizer:shouldReceiveTouch:`: the canvas's
recognizers leave a control among the client's overlay views alone; before (12-04) the canvas's
tap recognizer took the touch, cancelled the control's tracking, and the tap was a tap on empty
canvas: every node deselected, one "Select" step, the tool unchanged); `sharit_node_gestures.cc`
(the tap on empty canvas). Read through the strip's own segments and Blender's undo steps."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_node_walk as walk  # noqa: E402
from test_geometry_nodes import TREE  # noqa: E402

STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"
SELECTED = "result = sorted(n.name for n in %s.nodes if n.select)" % walk.GROUP


def _chosen(b):
    return [v.text for v in b.find(cls="SKSegmentView")
            if v.text in ("Select", "Cut Links", "Mute Links", "Add Reroute", "Lasso", "Circle",
                          "Annotate") and v.get("sel") == 1]


def test_a_tap_on_the_tool_strip_chooses_the_tool_and_nothing_else(b):
    """Every node selected; a tap on Lasso, then on Cut Links, then on Select: each is the chosen
    tool after its tap, no undo step is made and both nodes stay selected."""
    walk._open(b, TREE + "\nfor _n in _g.nodes:\n    _n.select = True\n")
    steps = b.py(STEPS)
    for name in ("Lasso", "Cut Links", "Select"):
        b.tap(b.one(text=name, cls="SKSegmentView"))
        b.wait_until(lambda: _chosen(b) == [name], what="%s chosen (now %r)" % (name, _chosen(b)))
    time.sleep(0.5)
    assert b.py(STEPS) == steps, "the taps made undo steps: %r" % b.py(STEPS)[len(steps):]
    assert b.py(SELECTED) == ["Group Input", "Group Output"], b.py(SELECTED)

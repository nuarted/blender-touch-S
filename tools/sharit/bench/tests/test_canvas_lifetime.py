# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A native canvas through the things that free and remake Blender's editors and regions: undo,
redo, a workspace switch away and back, a file load. After each, the canvas still takes a tap and
a drag as a person gives them, and Blender acts (no crash, with freed memory scribbled over).

Sources: `sharit_editor_canvas.mm` (F2, 12-04: a host keeps its place by name, `keys::Place`, and
work queued for later keeps the host's number, never a region's address; `HostMap`); `sharit_keys`
(`Place::resolve`); `sharit_node_gestures.cc` (a tap on empty canvas: one "Select" step; an edge
drag: "Resize Node"). The app runs with `MallocScribble`, so a freed region read through an old
address shows."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_node_canvas_acts as acts  # noqa: E402
import test_node_walk as walk  # noqa: E402
import workspace_steps as steps  # noqa: E402

STEPS = acts.STEPS


def _taps_and_drags(b, when):
    """A tap on empty canvas is one "Select" step; a drag on Group Output's edge "Resize Node"."""
    before = b.py(STEPS)
    b.tap(acts._empty(b))
    made = acts._new_steps(b, before)
    assert made == ["Select"], "%s: the tap made %r" % (when, made)
    before, width = b.py(STEPS), b.py(acts.WIDTH)
    f = walk._item(b, "Node Group Output")["frame"]
    edge = (f[0] + f[2] - 3.0, f[1] + f[3] + 24.0)
    b.drag(edge, (edge[0] + 50.0, edge[1]), ms=600, hold_ms=150)
    made = acts._new_steps(b, before)
    assert made == ["Resize Node"], "%s: the drag made %r" % (when, made)
    assert b.py(acts.WIDTH) > width, when


def test_the_node_canvas_through_undo_a_workspace_switch_and_a_file_load(b):
    """Geometry Nodes, Select chosen: a tap and a drag act. Then after undo and redo (the Undo and
    Redo buttons), after a switch to Layout and back, and after the file is loaded again from its
    setup: each time a tap and a drag still act, and the app is alive."""
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    b.reset()
    walk._open(b, acts.SETUP)
    acts._tool(b, "Select")
    _taps_and_drags(b, "at first")

    b.tap(b.one(text="Undo", cls="SKButton"))
    time.sleep(0.6)
    b.tap(b.one(text="Redo", cls="SKButton"))
    time.sleep(0.8)
    _taps_and_drags(b, "after undo and redo")

    steps.switch_workspace(b, "Layout")
    time.sleep(1.0)
    steps.switch_workspace(b, "Geometry Nodes")
    time.sleep(1.2)
    _taps_and_drags(b, "after a workspace switch")

    b.reset()
    walk._open(b, acts.SETUP)
    acts._tool(b, "Select")
    _taps_and_drags(b, "after a file load")
    assert b.alive()

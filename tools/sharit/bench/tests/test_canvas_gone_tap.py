# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A tap where a native canvas is still in the window after its editor went (a workspace switch),
before the hosts' validity pass has taken the canvas away: the tap must not reach the host (its
region is gone), but what is there now, Blender's window; and the app lives. Then the pass takes
the canvas away.

The crash it guards against (batch F, 12-04 20:27, `running_tools`): `-[SHCanvasView onTap:]` →
`touch_make` → `region_px_from_point` read the host's region, which F2 finds by name each time
(`keys::Place::resolve`): the name found nothing, and the null region was read. The two-finger tap
before it went to that canvas instead of the 3D view under it.

The canvas normally goes within 0.2 s (the validity pass in the canvases' watch, and after a
region's draw). The bench can't tap inside that gap at will, so the development switch
`canvas_sync_hold_<n>` holds the pass while the test taps; the gap is otherwise the same. The
switch of workspace, to Scripting (whose editors draw themselves: no canvas of its own lies over the
gone one), is made by Python (`window.workspace`, as the workspace menu sets it); the tap is a
person's.

Sources: `sharit_editor_canvas.mm` (`-[SHCanvasView liveHost]` and `pointInside:withEvent:`,
`onTap:`, `touch_make`; `canvas_hosts_sync`); `sharit_keys.cc` (`Place::resolve`: nothing when the
window shows another screen)."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_node_walk as walk  # noqa: E402

HOLD = "canvas_sync_hold_99999999"
SWITCH = ("_w = bpy.context.window_manager.windows[0]\n"
          "_w.workspace = bpy.data.workspaces['Scripting']\n")
WORKSPACE = "result = bpy.context.window.workspace.name"


def _canvases(b):
    return [v for v in b.find(cls="SHCanvasView") if v.visible[3] > 100]


def test_a_tap_on_a_canvas_whose_editor_went_reaches_blender_and_the_canvas_goes(b):
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    b.reset()
    walk._open(b, walk.WITH_SET_POSITION)
    canvas = _canvases(b)
    assert canvas, "no node canvas in the drawer"
    where = canvas[0].center
    hold = os.path.join(b.docs, HOLD)
    b._write(hold, "on")
    try:
        b.py(SWITCH)
        time.sleep(0.6)
        assert b.py(WORKSPACE) == "Scripting"
        # Only the gone editor's canvas there (Scripting's editors draw themselves: no canvas of
        # theirs covers it, as Layout's timeline would).
        here = [v for v in _canvases(b) if abs(v.center[1] - where[1]) < 2.0]
        assert len(here) == 1, \
            "%d canvases where the gone editor's was (1 expected: the gone one)" % len(here)
        for _ in range(3):
            hit = b.tap(where)
            assert b.alive(), "the app died on a tap on the gone editor's canvas"
            assert hit != "SHCanvasView", "the tap went to the gone editor's canvas"
    finally:
        b._remove(hold)
    b.wait_until(lambda: not [v for v in _canvases(b) if abs(v.center[1] - where[1]) < 2.0],
                 timeout=3.0, what="the gone editor's canvas taken away")
    assert b.alive()

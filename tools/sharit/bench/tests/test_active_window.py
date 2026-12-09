# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""After a second window closes (Preferences), the main window has the focus again: the puck's
latched Shift reaches Blender with the next tap in the 3D view, so the tap adds to the selection.

Blender's sources: `GHOST_SystemIOS::disposeWindow` (the focus back to the main window),
`GHOST_SystemIOS::getModifierKeys` and `GHOST_ISystem::setGamepadModifierKeys` (the held keys,
`GHOST_SystemIOS.mm`); `wm_window_update_eventstate_modifiers` (`wm_window.cc`, Blender matches
its held keys to GHOST's when a window becomes active); the puck (`SKPuck`, `SKModifiers`) and
the `touch_puck_request` "show" (`sharit_touch_layout.mm`): the Mac bench always has a hardware
keyboard, which hides the puck."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_preferences as tp  # noqa: E402


SETUP = (
    "import bpy\n"
    "bpy.ops.mesh.primitive_cube_add(location=(0, 2.6, 0), size=1)\n"
    "bpy.context.object.name = 'Second'\n"
    "first = bpy.data.objects['Cube']\n"
    "for o in bpy.context.view_layer.objects:\n"
    "    o.select_set(False)\n"
    "first.select_set(True)\n"
    "bpy.context.view_layer.objects.active = first\n"
    "result = 1\n")
SELECTED = "result = sorted(o.name for o in bpy.context.selected_objects)"


def _puck(b, what):
    """The puck's development request answered (`run/touch_puck.txt`)."""
    tag = "aw%d" % int(time.time() * 1000)
    out = os.path.join(b.docs, "run", "touch_puck.txt")
    b._write(os.path.join(b.docs, "touch_puck_request"), "%s|%s" % (tag, what))

    def done():
        try:
            with open(out) as f:
                return ("done %s" % tag) in f.read()
        except OSError:
            return False
    b.wait_until(done, timeout=5.0, what="the puck's %s" % what)


def _shift(b):
    """The puck's Shift key: its top quadrant (Shift at the top, `SKPuck.h`)."""
    pucks = b.find(cls="SKPuck")
    assert pucks, "no puck on the screen"
    x, y, w, h = pucks[0].frame
    return (x + w / 2.0, y + h * 0.18)


def test_a_latched_shift_reaches_the_first_tap_after_preferences_closes(b):
    """Cube selected; Preferences opened and closed with Done; Shift tapped on the puck, then a tap
    on the second cube in the 3D view: both cubes are selected (Blender's Shift-click extends).
    Before (12-04) only the second cube was: closing Preferences left GHOST with no active window
    (`GHOST_WindowManager::removeWindow`), so the puck's Shift went to no window, and the tap that
    gave the focus back came without it."""
    _puck(b, "show")
    _puck(b, "expand")  # (Every launch starts it as its dot, 12-07.)
    try:
        b.py(SETUP)
        time.sleep(0.5)
        tp._open(b)
        tp._close(b)
        time.sleep(0.5)
        second = b.world_point((0, 2.6, 0))
        b.tap(_shift(b), settle=0.3)
        b.tap(second, settle=0.6)
        assert b.py(SELECTED) == ["Cube", "Second"], \
            "selected after Shift and a tap: %r (the Shift didn't reach Blender)" % b.py(SELECTED)
    finally:
        _puck(b, "hide")

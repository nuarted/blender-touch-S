# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The -=S=- style's top bar, as the user asked on 12-06: the Preferences gear in a glass of its
own at the very right of the top bar, nothing right of it, as in the other interfaces."""

import time

import sculpt_steps as s

STATE = ("_w = bpy.context.window\n"
         "result = [_w.workspace.name, bpy.context.mode, len(bpy.context.window_manager.windows)]\n")


def _top(b):
    """The top bar's controls a person can see (the upper 80 points of the screen)."""
    return [v for v in b.find(cls="UIButton*") if v.frame[1] < 80]


def test_the_gear_is_the_top_bars_rightmost_control_and_opens_preferences(b):
    b.wait_until(lambda: b.find(text="Settings", cls="UIButton*"), what="the gear", timeout=10.0)
    gear = b.one(text="Settings", cls="UIButton*")
    top = _top(b)
    right_edge = gear.frame[0] + gear.frame[2]
    beyond = [v for v in top if v["a"] != gear["a"] and v.frame[0] + v.frame[2] > right_edge + 1]
    assert not beyond, "controls right of the gear: %r" % beyond
    # Its own glass: no other control between it and the one to its left closer than the gap
    # between two glasses (the controls inside one glass touch).
    left = [v for v in top if v.frame[0] + v.frame[2] <= gear.frame[0] + 1]
    if left:
        nearest = max(left, key=lambda v: v.frame[0] + v.frame[2])
        gap = gear.frame[0] - (nearest.frame[0] + nearest.frame[2])
        assert gap >= 8, "the gear shares a glass with %r (gap %.1f)" % (nearest, gap)
    windows = b.py(STATE)[2]
    # The gear's menu is UIKit's own (a pull-down): on the Mac it shows outside the app's views,
    # where the bench's touches can't go (`bench.system_menu`).
    items = [i["title"] for i in b.system_menu(gear)]
    assert "Preferences" in items, items
    b.system_menu(gear, pick="Preferences")
    b.wait_until(lambda: b.py(
        "result = any(a.type == 'PREFERENCES' for w in bpy.context.window_manager.windows "
        "for a in w.screen.areas)"), what="Preferences open", timeout=10.0)
    assert b.py(STATE)[2] >= windows



test_the_gear_is_the_top_bars_rightmost_control_and_opens_preferences.style = s.SHARIT

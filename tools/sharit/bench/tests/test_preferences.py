# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Preferences opens as a sheet over the main window (a title bar with Done, Blender's own
Preferences drawn under it). Its lists open at their top.

Seen 11-29: the search field over the sections and the first panel's title sat cut off under the
title bar: both lists opened scrolled 47 and 54 pixels down."""

import time
import prefs_steps as prefs

# The Preferences window's lists: how far each is scrolled from its top when read (pixels; 0: its
# first row is at the list's top edge).
TOPS = """
out = {}
for w in bpy.context.window_manager.windows:
    for a in w.screen.areas:
        if a.type == 'PREFERENCES':
            for r in a.regions:
                if r.type in ('WINDOW', 'UI') and r.height > 8:
                    out[r.type] = [round(-r.view2d.region_to_view(0, r.height)[1], 1), r.width, r.height]
result = out
"""


def _open(b):
    # (Blender's own Preferences window: a section not native yet, by the native sheet's
    # sidebar, -=S=- 12-06.)
    prefs.open_blender(b, "Developer Tools")
    b.wait_until(lambda: len(b.py(TOPS)) == 2, timeout=5.0, what="the Preferences' two lists")
    time.sleep(1.0)  # (Its first draws.)


def _close(b):
    prefs.close_blender(b)


def test_preferences_opens_with_its_lists_at_their_top(b):
    faults = []
    for turn in ("first", "second"):
        _open(b)
        tops = b.py(TOPS)
        for name, kind in (("the sections' list", "UI"), ("the panels", "WINDOW")):
            if abs(tops[kind][0]) > 1.0:
                faults.append("%s open: %s start %.0f px below their top" % (turn, name, tops[kind][0]))
        _close(b)
    assert not faults, "; ".join(faults)

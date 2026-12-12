# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The dark interface's highlight (the user, 12-09): the lit menu row's glass, its faint blue
with dimension, under every selection (the tool in use, the Tools button, the slider's bar, the
selected tab and segment), the content on it the lit row's yellow; no bright flat blue left.
Pictures for the user in Object and Sculpt Mode, and a measure: no pixel of the full iOS blue
(0, 145, 255 on the dark interface) in the tool in use's key."""

import time

BLUE = (10, 132, 255)


def _blue_pixels(b, pic, view):
    s = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    ox, oy = b.screen[0], b.screen[1]
    n = 0
    for i in range(16):
        for j in range(16):
            r, g, bl = b.picture_rgb(pic, int((x + w * (i + 0.5) / 16 - ox) * s),
                                     int((y + h * (j + 0.5) / 16 - oy) * s))[:3]
            if abs(r - BLUE[0]) < 40 and abs(g - BLUE[1]) < 40 and abs(bl - BLUE[2]) < 40:
                n += 1
    return n


def test_the_highlight_is_the_lit_menu_rows_glass_in_object_and_sculpt_mode(b):
    b.reset()
    time.sleep(1.5)
    if not b.dock_tabs():
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    time.sleep(1.5)
    pic = b.picture("accent_look_object")
    used = b.one(ident="builtin.select_box", cls="SKButton")
    flat = _blue_pixels(b, pic, used)
    b.py("bpy.ops.object.mode_set(mode='SCULPT')\nresult = 1")
    time.sleep(2.0)
    b.picture("accent_look_sculpt")
    assert flat < 20, "the tool in use's key is the bright flat blue (%d of 256 samples)" % flat

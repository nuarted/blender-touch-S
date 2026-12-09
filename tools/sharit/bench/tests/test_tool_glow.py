# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The tool in use in Touch's tool column, lit as a solid accent key with a glowing edge (the
user, 12-07, comparing with their Joy-Con status app: "It's like solid blue, but then if you look
on the edges, it's glowing, like around the perimeter ... Instead of the faded blue gradient we
have now, I want this solid look with a glowing perimeter around it to really make it pop";
12-06: "Have the icon turn white"). `sharit_touch_layout.mm`, `tool_lit` / `SHToolGlow`: its
icon white on a key filled with the accent (inset 3 pt in the button), the accent's light around
the key's edge.

Judged in the app's own picture (what a person sees): the active tool's brightest pixels are
white (its icon); the key's corners and its middle around the icon are the solid accent
(`SKTheme.accent`, the system's blue: the same blue as the open Tools button's toolbox); between
the key's edge and the button's, the accent's light (blue, though not the solid key)."""

import colorsys
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_tool_column_fold as fold  # noqa: E402


def _pixels(b, view):
    picture = b.picture("tool_glow")
    scale = b.picture_scale(picture, b.one(cls="SHTouchLayoutView")["f"][2])
    x, y, w, h = view["f"]
    grid = {}
    for py in range(int(y * scale), int((y + h) * scale)):
        for px in range(int(x * scale), int((x + w) * scale)):
            grid[(px - x * scale) / scale, (py - y * scale) / scale] = b.picture_rgb(picture, px, py)
    return grid, w, h


def _mean(colours):
    return tuple(sum(c[i] for c in colours) / len(colours) for i in range(3))


def test_the_tool_in_use_glows_and_its_icon_is_white(b):
    b.reset()
    fold._settled(b, True)
    time.sleep(0.6)
    tool = b.one(ident="builtin.select_box")
    assert tool.get("sel"), "Select Box is not the tool in use: %r" % tool
    grid, w, h = _pixels(b, tool)
    colours = list(grid.values())
    bright = sorted(colours, key=lambda c: -sum(c))[:max(10, len(colours) // 25)]
    assert min(_mean(bright)) > 200, "the icon is not white: %r" % (_mean(bright),)
    # The key (inset 3 pt): its corners, 3 to 6 pt inside it, the solid accent. (Not the bottom
    # right one: the tool's variants mark, a small white triangle, is drawn there.)
    for name, xs, ys in (("top left", (6, 9), (6, 9)), ("top right", (w - 9, w - 6), (6, 9)),
                         ("bottom left", (6, 9), (h - 9, h - 6))):
        c = _mean([v for (cx, cy), v in grid.items()
                   if xs[0] <= cx <= xs[1] and ys[0] <= cy <= ys[1]])
        assert fold._is_accent(c), "the key's %s corner is not the solid accent: %r" % (name, c)
    # Its middle around the icon: the solid accent too (the bluest there).
    middle = [v for (cx, cy), v in grid.items() if abs(cx - w / 2) < 12 and abs(cy - h / 2) < 12]
    blue = _mean(sorted(middle, key=lambda c: -(c[2] - c[0]))[:max(10, len(middle) // 4)])
    assert fold._is_accent(blue), "the key's middle is not the solid accent: %r" % (blue,)
    gh, gs, gv = colorsys.rgb_to_hsv(*(x / 255.0 for x in blue))
    assert 0.55 < gh < 0.63 and gs > 0.5 and gv > 0.6, (blue, gh)
    # The glow: between the key's edge and the button's (its left and right, mid-height), the
    # accent's light, blue though not the solid key.
    for name, xs in (("left", (0.3, 2.2)), ("right", (w - 2.2, w - 0.3))):
        band = _mean([v for (cx, cy), v in grid.items()
                      if xs[0] <= cx <= xs[1] and abs(cy - h / 2) < 8])
        bh = colorsys.rgb_to_hsv(*(x / 255.0 for x in band))[0]
        assert band[2] - band[0] > 40 and 0.53 < bh < 0.65, (
            "no accent glow at the key's %s edge: %r (hue %.3f)" % (name, band, bh))


def test_another_tool_has_its_own_colours_and_no_glow(b):
    b.reset()
    fold._settled(b, True)
    time.sleep(0.6)
    move = b.one(ident="builtin.move")
    assert not move.get("sel"), move
    grid, w, h = _pixels(b, move)
    blue = sorted(grid.values(), key=lambda c: -(c[2] - c[0]))[:20]
    assert _mean(blue)[2] - _mean(blue)[0] < 100, "Move glows though not in use: %r" % (_mean(blue),)

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The tool in use in Touch's tool column, lit as the lit menu row is (-=S=-, 12-09, the user:
"copy the exact code, whatever highlighting that object and use that ... the new way we
highlight": the subdued blue glass with dimension, "not just the flat color blue", and on it the
row's yellow, not white). `sharit_touch_layout.mm`, `tool_lit` / `SHToolGlow`: over the dark
interface a highlight glass (`SKMakeHighlightGlass`, inset 3 pt in the button) tinted with
`SKTheme.accentFill`, the icon in `SKTheme.accentContent`. (Before 12-09: a solid bright key, a
glowing edge, a white icon.) Over the light canvas the same (`test_light_canvas.py`).

Judged in the app's own picture (what a person sees): the tool's brightest pixels are the yellow
(its icon); the glass's corners and its middle around the icon are a subdued blue (the system
blue's hue, darker than the bright key it replaced); no bright blue anywhere on it."""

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


def _is_yellow(c):
    """The lit menu row's yellow (`SKTheme.menuHighlightContent`, rgb 255 176 43), as the
    picture shows it, blended a little with what lies under the glyph's edge."""
    r, g, b_ = c
    return r > 200 and 130 < g < 215 and b_ < 130


def _is_lit_glass(c):
    """The lit row's glass: the system blue's hue, subdued (the bright key it replaced was
    value 1.0)."""
    h, s, v = colorsys.rgb_to_hsv(*(x / 255.0 for x in c))
    return 0.53 < h < 0.65 and s > 0.35 and 0.2 < v < 0.82


def test_the_tool_in_use_is_lit_glass_and_its_icon_is_yellow(b):
    b.reset()
    fold._settled(b, True)
    time.sleep(0.6)
    tool = b.one(ident="builtin.select_box")
    assert tool.get("sel"), "Select Box is not the tool in use: %r" % tool
    grid, w, h = _pixels(b, tool)
    colours = list(grid.values())
    bright = sorted(colours, key=lambda c: -sum(c))[:max(10, len(colours) // 25)]
    assert _is_yellow(_mean(bright)), "the icon is not the lit row's yellow: %r" % (_mean(bright),)
    # The glass (inset 3 pt): along its left and right edges, between the glass's edge and the
    # icon (Select Box's dashed square reaches the corners), the bluest there.
    for name, xs in (("left", (4, 8)), ("right", (w - 8, w - 4))):
        band = [v for (cx, cy), v in grid.items() if xs[0] <= cx <= xs[1] and abs(cy - h / 2) < 10]
        c = _mean(sorted(band, key=lambda c: -(c[2] - c[0]))[:max(6, len(band) // 3)])
        assert _is_lit_glass(c), "the glass's %s edge is not the lit row's blue: %r" % (name, c)
    # Its middle around the icon (the bluest there): the same subdued blue.
    middle = [v for (cx, cy), v in grid.items() if abs(cx - w / 2) < 12 and abs(cy - h / 2) < 12]
    blue = _mean(sorted(middle, key=lambda c: -(c[2] - c[0]))[:max(10, len(middle) // 4)])
    assert _is_lit_glass(blue), "the glass's middle is not the lit row's blue: %r" % (blue,)
    # No bright blue on it (the old key, system blue at full strength).
    bright_blue = [v for v in colours if v[2] > 220 and v[2] - v[0] > 150]
    assert len(bright_blue) < len(colours) // 50, (
        "%d bright blue pixels of %d" % (len(bright_blue), len(colours)))


def test_another_tool_has_its_own_colours_and_no_glow(b):
    b.reset()
    fold._settled(b, True)
    time.sleep(0.6)
    move = b.one(ident="builtin.move")
    assert not move.get("sel"), move
    grid, w, h = _pixels(b, move)
    blue = sorted(grid.values(), key=lambda c: -(c[2] - c[0]))[:20]
    assert _mean(blue)[2] - _mean(blue)[0] < 100, "Move glows though not in use: %r" % (_mean(blue),)

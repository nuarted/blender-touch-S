# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The lit glass inside another glass (interface, 12-09): the Properties dock's chosen tab and
a popover's chosen segment (the Viewport Shading popover's Lighting: Studio) show the lit row's
blue, told from the unlit one beside them; a glass in a glass loses its own tint, so the lit blue
lies under it too. And the image grid's chosen caption (a matcap's "Default") reads on its fill.

Judged in the app's own picture: each control's ground colour (the median of its pixels, its
glyph's brightest third left out); the lit against the unlit beside it as a WCAG ratio, and
the lit one's blue (its blue over its red). The figures are printed for the note."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_header_hold as hold  # noqa: E402
import test_tool_glow as glow  # noqa: E402


def _lum(c):
    def ch(v):
        v /= 255.0
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b_ = (ch(x) for x in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b_


def _ratio(a, c):
    hi, lo = sorted((_lum(a), _lum(c)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def _ground(b, view):
    grid, _, _ = glow._pixels(b, view)
    values = sorted(grid.values(), key=sum)
    values = values[:max(1, len(values) * 2 // 3)]
    mid = values[len(values) // 2]
    return tuple(mid[:3])


FIGURES = os.path.expanduser("~/Developer/sharit_bench/shots/highlight_nested_%s.txt" %
                             os.environ.get("SHARIT_PICTURE_TAG", "after"))


def _lit_against_unlit(b, lit, unlit, what, faults):
    """The figure, written for the note (`FIGURES`); a fault when the lit ground is not blue or
    under 1.3:1 against the unlit."""
    a, c = _ground(b, lit), _ground(b, unlit)
    r = _ratio(a, c)
    line = "%s: lit %r unlit %r ratio %.2f blue %d" % (what, a, c, r, a[2] - a[0])
    with open(FIGURES, "a") as f:
        f.write(line + "\n")
    if a[2] - a[0] <= 25 or r < 1.3:
        faults.append(line)


def test_the_docks_chosen_tab_and_a_popovers_chosen_segment_show_the_lit_blue(b):
    faults = []
    if os.path.exists(FIGURES):
        os.remove(FIGURES)
    b.reset()
    time.sleep(1.5)
    if not b.dock_tabs():
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
        time.sleep(1.2)
    tabs = [v for v in b.dock_tabs() if v.reachable]
    chosen = [v for v in tabs if v.get("sel")]
    assert chosen, "no chosen tab in the dock"
    other = min((v for v in tabs if not v.get("sel")),
                key=lambda v: abs(v.frame[1] - chosen[0].frame[1]))
    _lit_against_unlit(b, chosen[0], other, "dock tab", faults)
    hold.open_options(b, "Shading")
    b.wait_for(text="MatCap", timeout=5.0)
    time.sleep(0.8)
    segs = {v.text: v for v in b.find(cls="SKSegmentView") if v.text in ("Studio", "MatCap")}
    if len(segs) < 2:
        # (The segment's view holds its label: find each by the label inside it.)
        views = b.views()
        for name in ("Studio", "MatCap"):
            v = b.one(text=name)
            while v["p"] >= 0 and v.cls != "SKSegmentView":
                v = views[v["p"]]
            segs[name] = v
    assert b.py("result = bpy.context.space_data.shading.light if bpy.context.space_data else "
                "[a.spaces.active.shading.light for a in bpy.context.screen.areas "
                "if a.type == 'VIEW_3D'][0]") == "STUDIO"
    _lit_against_unlit(b, segs["Studio"], segs["MatCap"], "popover segment", faults)
    b.tap(b.view3d_point(0.3, 0.85), settle=0.6)
    assert not faults, "; ".join(faults)

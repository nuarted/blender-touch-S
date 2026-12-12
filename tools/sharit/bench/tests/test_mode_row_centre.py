# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The mode row's middle is centred on the workspace button (-=S=- interface, 12-09, the master's
ruling for the user's "Sculpting ... Texture Paint ... off-centre").

What stands in the mode row between the mode button's group (left) and the display group
(right) -- the mode's own group (Edit Mode's select modes, a paint mode's fields), the mode's
popovers or their folded Mode Options, and the transform group -- is centred as one on the
workspace button's middle, the standard gap between its groups (`sk_fitFirstRow`). The gaps to
the left and right groups come first: then the middle stands the gap from the group it would
reach, and the test says which.

The light test: Object, Edit Mesh, Sculpt, Vertex Paint, Texture Paint, Grease Pencil Draw and Pose
at 1376 and 1194 points wide; 834 and 744 are measured and reported. And Mode Options (the
folded popovers) has Blender's Options glyph, not the editor menus' More: at 834 in Sculpt Mode
the row's two menu buttons look different."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import test_header_transform_group as hg  # noqa: E402
from bench import IPAD_POINTS  # noqa: E402

MIDDLE = ("mode-row.edit", "mode-row.gp-edit", "mode-row.paint", "mode-row.options",
          "mode-row.transform")
GAP = 10.0
MODES = (
    ("Object Mode", hg.MODE % "OBJECT"),
    ("Edit Mode", hg.MODE % "EDIT"),
    ("Sculpt Mode", hg.MODE % "SCULPT"),
    ("Vertex Paint", hg.MODE % "VERTEX_PAINT"),
    ("Texture Paint", hg.MODE % "TEXTURE_PAINT"),
    ("Grease Pencil Draw", hg.PENCIL % "PAINT_GREASE_PENCIL"),
    ("Pose Mode", hg.ARMATURE % "POSE"),
)
SIZES = "result = _sizes()"


def _shown(b, ident):
    found = [v for v in b.find(ident=ident) if v.get("vis", [0, 0, 0, 0])[2] > 0]
    return found[0] if found else None


def _measure(b):
    """The middle's union (left, right), the workspace button's middle, and the left and right
    groups' inner edges."""
    parts = [v.frame for v in (_shown(b, i) for i in MIDDLE) if v]
    ws = b.one(ident="workspace").frame
    left = b.one(ident="mode-row.left").frame
    right = _shown(b, "mode-row.view")
    if not parts:
        return None
    lo = min(f[0] for f in parts)
    hi = max(f[0] + f[2] for f in parts)
    return {"left": lo, "right": hi, "centre": (lo + hi) / 2, "ws": ws[0] + ws[2] / 2,
            "left_end": left[0] + left[2], "right_start": right.frame[0] if right else None,
            "parts": len(parts)}


def _judge(m):
    """'centred', or which rule moved it; None when no rule explains it."""
    off = m["centre"] - m["ws"]
    if abs(off) <= 1.0:
        return "centred"
    if off > 0 and abs(m["left"] - (m["left_end"] + GAP)) <= 1.0:
        return "moved right: the gap after the mode button's group"
    if off < 0 and m["right_start"] is not None and abs(m["right"] - (m["right_start"] - GAP)) <= 1.0:
        return "moved left: the gap before the display group"
    return None


def _set_mode(b, name, code):
    b.py(code + "result = 1", timeout=30.0)
    time.sleep(1.2)  # (The row's refresh and fit.)


def _run_width(b, width, strict):
    b.size_window(width, b.py(b._OBJC + SIZES)[3])
    time.sleep(1.0)
    report = []
    for name, code in MODES:
        b.reset()
        _set_mode(b, name, code)
        m = _measure(b)
        if m is None:
            report.append((name, "no middle"))
            continue
        rule = _judge(m)
        line = "%4d pt  %-20s middle %.1f..%.1f centre %.1f, workspace %.1f (%+.1f): %s" % (
            width, name, m["left"], m["right"], m["centre"], m["ws"], m["centre"] - m["ws"],
            rule or "NO RULE")
        print(line)
        report.append((name, rule))
        if strict or rule is None:
            b.picture("mode_row_centre_%d_%s" % (width, name.replace(" ", "_")))
    return report


def _test_at(b, width, strict):
    try:
        report = _run_width(b, width, strict)
    finally:
        # (Back to the copy's standard size, not the size the test began at: a window already
        # wrong then would stay wrong for every later test.)
        b.size_window(*IPAD_POINTS)
    if strict:
        bad = [(n, r) for n, r in report if r is None]
        assert not bad, "the middle off the workspace button with no rule for it at %d: %r" % (
            width, bad)


def test_the_middle_is_centred_at_1376(b):
    _test_at(b, 1376, True)


def test_the_middle_is_centred_at_1194(b):
    _test_at(b, 1194, True)


def test_the_middle_measured_at_834_and_744(b):
    _test_at(b, 834, False)
    _test_at(b, 744, False)


def _glyph(b, pic, view):
    """The button's pixels on a 12 x 12 grid inside it, for a comparison."""
    sc = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    out = []
    for i in range(12):
        for j in range(12):
            px = x + w * (0.2 + 0.6 * i / 11)
            py = y + h * (0.2 + 0.6 * j / 11)
            out.append(b.picture_rgb(pic, int((px - b.screen[0]) * sc),
                                     int((py - b.screen[1]) * sc))[:3])
    return out


def test_mode_options_has_the_options_glyph_not_more(b):
    try:
        b.size_window(834, IPAD_POINTS[1])
        time.sleep(1.0)
        b.reset()
        _set_mode(b, "Sculpt Mode", hg.MODE % "SCULPT")
        b.wait_until(lambda: b.find(text="Mode Options", cls="SKButton"), timeout=5.0,
                     what="Sculpt Mode's popovers folded into Mode Options at 834")
        options = b.one(text="Mode Options", cls="SKButton")
        menus = b.one(text="View, Select, Add, Object", cls="SKButton") if b.find(
            text="View, Select, Add, Object", cls="SKButton") else next(
            v for v in b.find(cls="SKButton", inside=b.one(ident="mode-row.left"))
            if v.text not in ("Mode", "Exit Full Screen") and v.frame[2] > 0)
        pic = b.picture("mode_row_options_glyph_834")
        a, c = _glyph(b, pic, options), _glyph(b, pic, menus)
        diff = sum(sum(abs(p[k] - q[k]) for k in range(3)) for p, q in zip(a, c)) / len(a)
        print("Mode Options against %r: %.1f a pixel" % (menus.text, diff))
        assert diff > 12.0, "Mode Options and the editor's menus look the same (%.1f)" % diff
    finally:
        b.size_window(*IPAD_POINTS)

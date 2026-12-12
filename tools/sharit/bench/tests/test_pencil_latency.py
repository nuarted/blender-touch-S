# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Apple Pencil's way to the screen, measured: a Grease Pencil stroke beside a Sculpt Mode
stroke (`_sharit_frame.latency`: from the Pencil's sample to the frame showing it, and its parts:
the stroke taking the sample, Blender's redraw, the present).

The numbers go to `notes/pencil-latency-1208.txt` (the same measurement runs on the iPad from
`notes/pencil-latency-probe-1208.py`). The bench's touches are made up, so the Pencil's own clock
(sample to delivery) means nothing here: the redraw and the present are what the Mac shows."""

import os
import re
import time

import sculpt_steps as s
import test_gpencil_strokes as g

NOTE = os.path.expanduser("~/Developer/sharit_parallel/notes/pencil-latency-1208.txt")


def _measure(b, path, ms=3000):
    b.py("import _sharit_frame\n_sharit_frame.latency(True)\n")
    try:
        b.pencil_path(path, ms=ms, pressure=0.7)
        time.sleep(0.5)
    finally:
        text = b.py("import _sharit_frame\nresult = _sharit_frame.latency(False)\n")
    return text


def _p50(text, name):
    m = re.search(re.escape(name) + r" p50 ([0-9.]+)", text)
    return float(m.group(1)) if m else None


def _note(what, text):
    with open(NOTE, "a") as f:
        f.write("%s %s: %s\n" % (time.strftime("%m-%d %H:%M"), what, text))


def test_grease_pencil_strokes_latency_is_measured(b):
    g._open(b)
    try:
        path = [b.view3d_point(0.3, 0.35), b.view3d_point(0.65, 0.4), b.view3d_point(0.35, 0.6),
                b.view3d_point(0.65, 0.65)]
        first = _measure(b, path)
        # With something on the canvas already: twenty scribbles, then the same stroke again.
        for k in range(20):
            y = 0.3 + 0.02 * k
            b.pencil_path([b.view3d_point(0.3, y), b.view3d_point(0.5, y + 0.05),
                           b.view3d_point(0.7, y)], ms=250, pressure=0.7, settle=0.05)
        later = _measure(b, path)
    finally:
        g._close(b)
    _note("Grease Pencil, empty canvas", first)
    _note("Grease Pencil, 21 strokes on it", later)
    assert _p50(first, "step->screen") is not None, "no step was measured: %r" % (first,)
    assert _p50(first, "step->handed over") is not None, first


def test_sculpt_strokes_latency_is_measured(b):
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    path = [s.at(b, -0.4, -0.2), s.at(b, 0.4, 0.0), s.at(b, -0.4, 0.2), s.at(b, 0.4, 0.4)]
    text = _measure(b, path)
    _note("Sculpt Mode, the ball of 24,576 faces, Draw", text)
    assert _p50(text, "step->screen") is not None, "no step was measured: %r" % (text,)

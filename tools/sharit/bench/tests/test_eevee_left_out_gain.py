# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""What leaving EEVEE out of a plain-background view gains (12-10, measure only): the same Pencil
stroke in the 2D Animation template three ways, EEVEE left out, EEVEE running, left out again
(the switch `gp_eevee_left_out`), each three times. For each: the Pencil's way to the screen
(`_sharit_frame.latency`), Blender's redraw (step -> handed over), and how many frames the 3D
view draws in the 3 s after the stroke's lift (EEVEE keeps drawing while its samples come).

The numbers go to `notes/gp-eevee-left-out-gain-1210.txt`. The test fails only when nothing was
measured."""

import os
import re
import time

import test_gpencil_strokes as g
import test_pencil_latency as lat
import test_gpencil_draw_cost as cost

NOTE = os.path.expanduser("~/Developer/sharit_parallel/notes/gp-eevee-left-out-gain-1210.txt")
SWITCH = ("import _sharit_frame\n_sharit_frame.gp_switch('gp_eevee_left_out', %s)\n"
          "_sharit_frame.gp_counters('gp_eevee_left_out.', True)\n")
COUNTS = ("import _sharit_frame\n_c = _sharit_frame.gp_counters('gp_eevee_left_out.', True)\n"
          "result = [_c.get('gp_eevee_left_out.left', 0), _c.get('gp_eevee_left_out.ran', 0)]\n")
FINISH = "import _sharit_frame\nresult = _sharit_frame.finish()\n"
WAYS = (("OUT", "True"), ("EEVEE", "False"), ("OUT", "True"))


def _note(line):
    with open(NOTE, "a") as f:
        f.write(line + "\n")


def test_the_gain_of_leaving_eevee_out_is_measured(b):
    _gain(b, 0)


def test_the_gain_of_leaving_eevee_out_over_3000_strokes_is_measured(b):
    _gain(b, 3000)


def _gain(b, strokes):
    rows = []
    g._open(b)
    try:
        if strokes:
            b.py(cost.FILL % (strokes, 100), timeout=120.0)
            time.sleep(2.0)
        path = [b.view3d_point(0.3, 0.35), b.view3d_point(0.65, 0.4), b.view3d_point(0.35, 0.6),
                b.view3d_point(0.65, 0.65)]
        for repeat in range(3):
            for way, on in WAYS:
                b.py(SWITCH % on)
                time.sleep(2.0)  # EEVEE's samples of the last change done
                b.py(COUNTS)
                b.py(FINISH)
                text = lat._measure(b, path)
                # The GPU's busy time over the stroke, by the frames of it (as
                # test_gpencil_present_cost.py reads it).
                gpu = b.py(FINISH)
                during = b.py(COUNTS)
                m = re.search(r"frames (\d+)", str(text))
                frames = int(m.group(1)) if m else 0
                gpu_frame = gpu["gpu_ms"] / frames if frames else None
                time.sleep(3.0)
                after = b.py(COUNTS)
                rows.append((repeat, way, text, during, after, gpu_frame))
    finally:
        b.py("import _sharit_frame\n_sharit_frame.gp_switch('gp_eevee_left_out', None)\n")
        g._close(b)
    _note("%s gp_eevee_left_out, 2D Animation template, %d strokes of 100 points under it, one 3 s stroke:"
          % (time.strftime("%m-%d %H:%M"), strokes))
    for repeat, way, text, during, after, gpu_frame in rows:
        _note("  run %d %-5s pencil->screen p50 %s, step->handed over p50 %s, step->screen p50 %s; "
              "GPU a frame %s ms; view frames during (out/ran) %r, in the 3 s after %r"
              % (repeat + 1, way, lat._p50(text, "pencil->screen"),
                 lat._p50(text, "step->handed over"), lat._p50(text, "step->screen"),
                 None if gpu_frame is None else round(gpu_frame, 2), during, after))
        _note("      " + " | ".join(line.strip() for line in str(text).splitlines() if line.strip()))
    for repeat, way, text, during, after, gpu_frame in rows:
        assert lat._p50(text, "step->screen") is not None, "nothing measured (%s): %r" % (way, text)

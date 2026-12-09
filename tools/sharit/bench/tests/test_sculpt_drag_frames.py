# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Every frame drawn while a brush moves a dense Multires mesh shows one whole mesh.

The user, 12-07, on the iPad (a 25 million face Multires mesh, Grab at a large radius): "the mesh
when I'm moving explode. When I stop, it goes back to normal." The draw cache draws straight from
the arrays the sculpt code writes (its direct buffers, no copy); the GPU was still drawing a frame
from them while the next step put the stroke's vertices back and moved them again, so that frame
showed some tiles of one state and some of another: cracks, holes and blocks. The data was never
wrong. A step now waits for the frame still being drawn before it writes
(`bke::pbvh::direct_draw_wait`); `direct_wait_off_` "on" is the control (as before).

Judged by the app's own pictures of its window taken while the Pencil drags: the ball's middle is
smooth, before and during the drag (a torn frame has sharp steps there: cracks and blocks)."""

import os
import threading
import time

import pixels
import sculpt_steps as s

MULTIRES = ("_o = _ob()\n"
            "_m = _o.modifiers.new('Multires', 'MULTIRES')\n"
            "for _ in range(5):\n"
            "    bpy.ops.object.multires_subdivide(modifier=_m.name, mode='CATMULL_CLARK')\n")

# The whole ball under the brush, as the user's 490 px on their mesh.
RADIUS = ("_u = bpy.context.tool_settings.sculpt.unified_paint_settings\n"
          "_u.size = 1100\n_u.strength = 1.0\n")

NOTE = os.path.expanduser("~/Developer/sharit_parallel/notes/sculpt-drag-frames-1207.txt")


def _switch(b, on):
    """The control: `direct_wait_off_` "on": steps don't wait for the frame being drawn."""
    b._write(os.path.join(b.docs, "direct_wait_off_%d" % int(time.time() * 1000)),
             "on" if on else "off")
    time.sleep(2.7)  # The switches are read again within about 2.5 s.


def _steps(path):
    """Sharp steps in the ball's middle (a box 0.3 of the picture wide at its centre): places
    where the picture changes by more than 5 of 255 within two pixels."""
    w, h, rows, bpp, bpc = pixels.load(path)
    half = int(w * 0.15)
    n = 0
    for y in range(h // 2 - half, h // 2 + half, 2):
        row, below = rows[y], rows[y + 2]
        for x in range(w // 2 - half, w // 2 + half, 2):
            if abs(row[x * bpp] - row[(x + 2) * bpp]) > 5 or abs(row[x * bpp] - below[x * bpp]) > 5:
                n += 1
    return n


def _drag(b, tag, shots=8):
    """A five second Pencil drag across the ball and back; the steps in each picture taken
    while it moves."""
    path = [s.at(b, -0.2, 0.1), s.at(b, 0.5, 0.4), s.at(b, -0.4, -0.4)]
    done = []

    def drag():
        try:
            b.pencil_path(path, ms=5000, pressure=1.0)
        finally:
            done.append(1)

    thread = threading.Thread(target=drag)
    thread.start()
    time.sleep(0.5)
    out = []
    while not done and len(out) < shots:
        out.append(_steps(b.shot("drag_%s_%02d" % (tag, len(out)))))
    thread.join()
    time.sleep(1.0)
    return out


def _set_up(b):
    s.ball(b, level=5)
    s.run(b, MULTIRES + s.UNDO_STEP % "Multires")
    s.run(b, s.FRONT_VIEW % 3.2)
    s.sculpt_mode(b)
    assert s.sculpted_faces(b) == 6 * 4 ** 10, s.sculpted_faces(b)
    s.brush(b, "Grab")
    b.py(RADIUS)
    b.py("bpy.context.tool_settings.sculpt.show_brush = False\n")


def _undo(b, steps):
    if s.undo_steps(b) != steps:
        b.py("bpy.ops.ed.undo()")
        b.wait_until(lambda: s.undo_steps(b) == steps, timeout=20.0, what="the Undo of the drag")
        time.sleep(1.0)


def _whole_frames(b, style):
    _set_up(b)
    try:
        still = _steps(b.shot("drag_%s_still" % style))
        steps = s.undo_steps(b)
        frames = _drag(b, style)
        assert len(frames) >= 4, "only %d pictures during the drag" % len(frames)
        assert s.undo_steps(b) != steps, "the drag sculpted nothing"
        _undo(b, steps)
        # The control: without the wait, the same drag tears (the check sees what it is for).
        _switch(b, True)
        try:
            control = _drag(b, style + "_control")
        finally:
            _switch(b, False)
        _undo(b, steps)
    finally:
        b.py("bpy.context.tool_settings.sculpt.show_brush = True\n")
    line = "%s %s: still %d, during the drag %r; control (no wait) %r" % (
        time.strftime("%m-%d %H:%M"), style, still, frames, control)
    with open(NOTE, "a") as f:
        f.write(line + "\n")
    # A whole frame of the smooth ball has the fewest steps there are (the still picture can have
    # more: the brush's ring before the first stroke): a torn one has many more than that.
    base = min(frames + [still])
    limit = base + max(40, base // 5)
    torn = [n for n in frames if n > limit]
    assert not torn, "torn frames during the drag (over %d steps): %s" % (limit, line)
    assert [n for n in control if n > limit], "the control tore no frame, the check proves nothing: " + line


def test_a_grab_drag_on_dense_multires_draws_whole_frames_touch(b):
    _whole_frames(b, "touch")


def test_a_grab_drag_on_dense_multires_draws_whole_frames_sharit(b):
    _whole_frames(b, "sharit")


def test_what_the_wait_costs(b):
    """The numbers (for the master): one Pencil stroke under the stage timer on the same mesh,
    with the wait and without it, Grab at the large radius and Draw at its own."""
    _set_up(b)
    out = {}
    try:
        for brush, radius in (("Grab", RADIUS), ("Draw", "")):
            s.brush(b, brush)
            if not radius:
                b.py("bpy.context.tool_settings.sculpt.unified_paint_settings.size = 100\n")
            for control in (False, True):
                _switch(b, control)
                steps = s.undo_steps(b)
                start = time.time()
                log = s.stroke_times(b, (-0.3, 0.1), (0.4, 0.3), ms=3000)
                out["%s %s" % (brush, "no wait" if control else "wait")] = (
                    round(time.time() - start, 2), log.strip()[-400:])
                _undo(b, steps)
    finally:
        _switch(b, False)
        b.py("bpy.context.tool_settings.sculpt.show_brush = True\n")
    with open(NOTE, "a") as f:
        for key, value in out.items():
            f.write("%s cost %s: %r\n" % (time.strftime("%m-%d %H:%M"), key, value))
    assert "direct_waits=" in out["Grab wait"][1], out["Grab wait"]


test_a_grab_drag_on_dense_multires_draws_whole_frames_touch.style = s.TOUCH
test_a_grab_drag_on_dense_multires_draws_whole_frames_sharit.style = s.SHARIT
test_what_the_wait_costs.style = s.TOUCH

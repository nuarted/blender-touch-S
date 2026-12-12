# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The GPU sculpting kernels' first compile keeps nobody waiting (`sculpt_gpu_warm.hh`).

The user, 12-09, on the iPad just after an install: "very first press when I hit symmetry, toggle
it on, and hit X to make it X symmetry, it freezes for a little while, a couple of seconds ... I
kind of kept tapping it because I thought the whole program froze"; and "the very first time I
ever touch the pencil to the geometry, there's always a long pause".

Metal compiles the kernels from source once after an install (seconds), then keeps them in its
cache on disk; the bench's cache is always warm, so a plain run cannot see the first time. These
tests start the app with `SHARIT_GPU_KERNELS_COLD=<seconds>` (bench builds only): the kernels'
source is new to Metal at that launch, so it is compiled again, and the kernels are held "not
ready" that many seconds more: the test acts while, for the app, the compile is still going."""

import os
import re
import time

import bench
import sculpt_steps as s
import test_sculpt_controls as sc

STDERR = os.path.join(bench.APP_OUTPUT, "stderr.log")
# (Written by a module when its kernels are ready, after the hold.)
COMPILED = re.compile(
    r"GPU sculpting \((mesh|multires)\): (\d+) kernels compiled ahead in (\d+) ms, ([-+0-9.]+) MB")
# From the tap's start (the tap itself takes about 0.4 s on the bench) to Blender holding the
# mirror, and to the button saying so. With the kernels made, measured 12-09 on a busy Mac: 0.42
# to 0.62 s and 0.57 to 0.78 s. With the first compile on the main thread, as it was: 3.9 s.
ANSWER_WITHIN = 1.2
BUTTON_WITHIN = 1.6
# A 0.4 s Pencil stroke on the dense ball, from touch-down to the app answering after it.
STROKE_WITHIN = 2.5


def _compiled():
    """The modules whose kernels this launch has ready: {name: (kernels, ms, MB)}."""
    try:
        with open(STDERR, errors="replace") as f:
            text = f.read()
    except OSError:
        return {}
    return {m.group(1): (int(m.group(2)), int(m.group(3)), float(m.group(4)))
            for m in COMPILED.finditer(text)}


def _cold_launch(b, hold):
    """The app started again with the variable, in the factory file. (The reset before: one after
    the launch then finds nothing that makes it start the app again, without the variable.)"""
    b.reset()
    b.quit()
    b.launch(env={"SHARIT_GPU_KERNELS_COLD": str(hold)})
    b.reset()
    got = b.py("import os\nresult = os.environ.get('SHARIT_GPU_KERNELS_COLD')")
    assert got == str(hold), "the app runs without the variable: %r" % (got,)


def _normal_launch(b):
    b.quit()
    b.launch()


def _switch(b, name, on):
    """A dev switch set as the app reads them (`<name><number>`, the largest number wins; read on
    a directory watch and a 2 s timer)."""
    path = os.path.join(b.docs, "%s%d" % (name, int(time.time() * 1000)))
    with open(path, "w") as f:
        f.write("on" if on else "off")
    time.sleep(2.5)


def _gpu_dabs(b, act):
    """The dabs the GPU did while `act` ran (the sculpt timing totals: debug value 7312 writes
    them to `sculpt_timing.log` on the app's next turn and counts again)."""
    b.py("bpy.app.debug_value = 7312\nresult = 1")
    time.sleep(0.5)
    act()
    b.py("bpy.app.debug_value = 7312\nresult = 1", timeout=60.0)
    time.sleep(0.5)
    line = b.py(
        "import os\n"
        "try:\n"
        "    result = open(os.path.join(os.path.expanduser('~/Documents'),\n"
        "                               'sculpt_timing.log')).read().strip().splitlines()[-1]\n"
        "except Exception:\n"
        "    result = ''\n"
        "bpy.app.debug_value = 0\n")
    m = re.search(r"\bgpu_dabs=(\d+)", line or "")
    return int(m.group(1)) if m else 0


def _timed_stroke(b):
    """A Pencil stroke across the ball: (seconds from touch-down until the app answers after it,
    what it changed)."""
    s.snap(b)
    p0, p1 = s.at(b, -0.35, 0.0), s.at(b, 0.35, 0.0)
    mid = ((p0[0] + p1[0]) / 2.0, (p0[1] + p1[1]) / 2.0)
    t0 = time.time()
    b.pencil_path([p0, mid, p1], ms=400, pressure=0.6, settle=0.0)
    b.py("result = 1", timeout=60.0)
    took = time.time() - t0
    time.sleep(0.4)
    return took, s.diff(b)


def _switch_mirror_x(b):
    """Mirror X switched on as a person does it, timed from the tap that does it: (seconds until
    Blender holds the mirror, seconds until the Symmetry button says so). The tap is on the
    Symmetry button where that toggles the mirror, on the X of its popover where the button opens
    Blender's Symmetry popover."""
    t0 = time.time()
    b.tap(sc._symmetry(b))
    answered = None
    while answered is None:
        if b.py(sc.MIRROR) == [True, False, False]:
            answered = time.time() - t0
        elif b.find(ident=sc.SYMMETRY_POPOVER, cls="SKSection"):
            time.sleep(0.5)
            target = sc._mirror(b, "X")
            t0 = time.time()
            b.tap(target)
            b.wait_until(lambda: b.py(sc.MIRROR) == [True, False, False], what="use_mirror_x on")
            answered = time.time() - t0
        else:
            assert time.time() - t0 < 10.0, "the tap on Symmetry did nothing in 10 s"
    b.wait_until(lambda: sc._symmetry(b).get("v") == "Mirror X", what="the button saying Mirror X")
    said = time.time() - t0
    sc._close_symmetry(b)
    return answered, said


def test_nothing_waits_while_the_kernels_compile(b):
    """A dense ball in Sculpt Mode while the kernels' first compile is still going (held for
    three minutes). Mirror X switched on is answered as fast as at any other time: the mesh is
    evaluated again by the switch and its normals are wanted at once, and the CPU makes them. And
    the first Pencil stroke sculpts at once, on Blender's own code, mirrored. (Before: the main
    thread compiled the kernels at whichever came first: 3.9 s on the bench with Metal's cache
    cold.)"""
    _cold_launch(b, 180)
    try:
        s.ball(b, level=8)
        s.sculpt_mode(b)
        b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
        s.brush(b, "Draw")
        time.sleep(1.0)
        assert not _compiled(), "the kernels were ready before the tap: %r" % (_compiled(),)
        answered, said = _switch_mirror_x(b)
        print("mirror: answered %.2f s, button %.2f s" % (answered, said))
        assert answered < ANSWER_WITHIN, (
            "Blender held the mirror %.2f s after the tap began (bound %.1f s)" %
            (answered, ANSWER_WITHIN))
        assert said < BUTTON_WITHIN, (
            "the button said Mirror X %.2f s after the tap began (bound %.1f s)" %
            (said, BUTTON_WITHIN))
        # The first stroke of this run of the app, the kernels still not there.
        took, changed = _timed_stroke(b)
        print("first stroke: %.2f s, %r" % (took, changed))
        assert changed["moved"] > 100, "the first stroke moved %r" % (changed,)
        assert changed["x_pos"] > 0 and changed["x_neg"] > 0, (
            "the first stroke is not mirrored: %r" % (changed,))
        assert took < STROKE_WITHIN, (
            "the first stroke took %.2f s from touch-down to the app's answer (bound %.1f s)" %
            (took, STROKE_WITHIN))
        assert not _compiled(), (
            "the kernels became ready during the test (%r): it tested nothing" % (_compiled(),))
    finally:
        _normal_launch(b)


def test_the_kernels_are_compiled_ahead_and_taken_up_between_strokes(b):
    """A launch whose kernels are new to Metal: within a minute and a half both modules (plain
    meshes, multires) have compiled theirs on their own thread, every kernel a pipeline, with
    nobody having touched Sculpt Mode. Strokes on a dense ball then sculpt, and the GPU does
    their dabs (with the switch that sends every dab its way): the kernels were taken up."""
    _cold_launch(b, 0)
    try:
        b.wait_until(lambda: set(_compiled()) == {"mesh", "multires"}, timeout=90.0,
                     what="both modules' kernels compiled ahead")
        compiled = _compiled()
        print("compiled ahead:", compiled)
        # (33 and 60 pipelines are used today; each module has at least its own.)
        assert compiled["mesh"][0] >= 33, compiled
        assert compiled["multires"][0] >= 55, compiled
        s.ball(b, level=8)
        s.sculpt_mode(b)
        s.brush(b, "Draw")
        _switch(b, "gpu_dense_any_", True)
        try:
            took, changed = _timed_stroke(b)
            print("first stroke: %.2f s" % took)
            assert changed["moved"] > 100, "the first stroke moved %r" % (changed,)
            assert took < STROKE_WITHIN, "the first dense stroke took %.2f s" % took
            done = []
            dabs = _gpu_dabs(b, lambda: done.append(_timed_stroke(b)))
            assert done[0][1]["moved"] > 100, "the second stroke moved %r" % (done[0][1],)
            assert dabs > 0, "the GPU did no dab of the second stroke: the kernels were not taken up"
        finally:
            _switch(b, "gpu_dense_any_", False)
    finally:
        _normal_launch(b)

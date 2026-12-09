# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""F7 step 4, the idle stop: after a second with nothing happening, when Blender has nothing to do
(`WM_ios_loop_busy`), the main view's frames stop; one timer runs a turn at the next timer due
(Blender's, Python's) or at the heartbeat (one a second); any wake starts the frames at once.
`Documents/perf_mode*` "nostop" keeps the 30 Hz idle.

Each test starts from the stop and reads it from `Documents/perf.log`'s "loop:" line (`stop=on
asleep=N%`, `heartbeat_work`, `busy`); a test's `b.py` is itself a wake (the bench wakes the loop
for it), so the stop is read from the file, never asked of Blender.

Sources: `GHOST_SystemIOS.mm` (`loop_after_turn`, `loop_sleep_start`, `loop_sleep_turn`,
`loop_unpause`, `loop_system_wakes_install`, the "loop:" line); `wm_window.cc`
(`WM_ios_loop_busy`); `BLI_timer.cc` (`BLI_timer_next_due`); `sharit_dev_bench.mm` (the wake for a
Python request). The bench can't drive the light/dark appearance, the on-screen keyboard's frame
or an external display: those wakes are the iPad's hand test."""

import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_node_canvas_acts as acts  # noqa: E402
import test_node_walk as walk  # noqa: E402
from test_bench import _METAL_VIEW  # noqa: E402

LINE = re.compile(r" loop: \w+ turns/s main=([\d.]+) main_hidden=([\d.]+) window=([\d.]+);"
                  r" wakes pointer=(\d+) key=(\d+) window=(\d+) other=(\d+) call=(\d+);.*"
                  r"; system=(\d+); stop=(\w+) asleep=(\d+)% sleeps=(\d+) timer_turns=(\d+) "
                  r"heartbeat=(\d+) heartbeat_work=(\d+) busy(.*)$")
NOSTOP = "perf_mode_999_nostop"


def _size(b):
    try:
        return os.path.getsize(os.path.join(b.docs, "perf.log"))
    except OSError:
        return 0


def _lines(b, since):
    """The "loop:" lines written after byte `since`, as dicts."""
    with open(os.path.join(b.docs, "perf.log"), errors="replace") as f:
        f.seek(since)
        text = f.read()
    out = []
    for line in text.splitlines():
        m = LINE.search(line)
        if m:
            g = m.groups()
            out.append({"main": float(g[0]), "hidden": float(g[1]), "window_turns": float(g[2]),
                        "pointer": int(g[3]), "key": int(g[4]), "window": int(g[5]),
                        "call": int(g[7]), "system": int(g[8]), "stop": g[9],
                        "asleep": int(g[10]), "sleeps": int(g[11]), "timer_turns": int(g[12]),
                        "heartbeat": int(g[13]), "heartbeat_work": int(g[14]),
                        "busy": g[15].strip()})
    return out


def _quiet(b, seconds):
    """Nothing touched for `seconds` (no `b.py` either): the loop lines of that time, the first
    (begun before) left out."""
    since = _size(b)
    time.sleep(seconds)
    lines = _lines(b, since)
    assert len(lines) >= 2, "no perf.log loop lines in %.0f s" % seconds
    return lines[1:]


def _asleep(b):
    """Untouched until a whole perf.log window was mostly stopped."""
    lines = _quiet(b, 12.0)
    assert lines[-1]["stop"] == "on", lines[-1]
    assert lines[-1]["asleep"] >= 60, "not stopped after 12 s untouched: %r" % lines[-1]
    return lines[-1]


def test_untouched_the_loop_stops_and_nostop_keeps_the_30_hz_idle(b):
    """Layout untouched: the main view's frames stop (most of a window asleep, at most the
    heartbeat's turn a second, and no heartbeat that found work). With "nostop", 30 turns a
    second as before the stop."""
    b.reset()
    line = _asleep(b)
    assert line["main"] <= 1.5, line
    assert line["heartbeat_work"] == 0, line
    path = os.path.join(b.docs, NOSTOP)
    b._write(path, "nostop")
    try:
        b.tap(b.view3d_point(0.85, 0.85))  # (A wake: the mode is read in a turn.)
        lines = _quiet(b, 14.0)
        assert lines[-1]["stop"] == "off", lines[-1]
        assert lines[-1]["asleep"] == 0, lines[-1]
        assert lines[-1]["main"] >= 25.0, lines[-1]
    finally:
        b._remove(path)


def test_a_tap_from_the_stop_acts_within_two_frames(b):
    """Geometry Nodes, the drawer's node canvas, Select. From the stop, a tap on empty canvas:
    one "Select" step, its act within 25 ms of the touch (`canvas_act_ms_`), as at the idle rate
    before."""
    b.reset()
    walk._open(b, acts.SETUP)
    acts._tool(b, "Select")
    switch = os.path.join(b.docs, "canvas_act_ms_99999999")
    record = os.path.join(b.run, "canvas_act_ms.txt")
    b._write(switch, "on")
    try:
        b._remove(record)
        _asleep(b)
        before = b.py(acts.STEPS)
        b.tap(acts._empty(b))
        assert acts._new_steps(b, before) == ["Select"]
        with open(record) as f:
            taps = [float(l.split()[1]) for l in f if l.startswith("tap")]
        assert taps and taps[-1] <= 25.0, "the tap acted %r ms after its touch" % taps
    finally:
        b._remove(switch)


TIMER = """
import time, os
_path = os.path.join(os.path.expanduser('~'), 'Documents', 'run', 'idle_timer.txt')
if os.path.exists(_path):
    os.remove(_path)
def _sharit_idle_timer():
    with open(_path, 'w') as f:
        f.write('%.4f' % time.time())
    return None
bpy.app.timers.register(_sharit_idle_timer, first_interval=4.0)
result = time.time()
"""


def test_a_python_timer_fires_on_time_while_the_loop_is_stopped(b):
    """A `bpy.app.timers` function registered for 4 s: the loop stops after its second (nothing
    else to do) and runs the turn at the timer's time (`BLI_timer_next_due`), not at a heartbeat
    later: it fires 4.0 to 4.1 s after it was registered."""
    b.reset()
    out = os.path.join(b.run, "idle_timer.txt")
    since = _size(b)
    registered = b.py(TIMER)
    deadline = time.time() + 8.0
    while time.time() < deadline and not os.path.exists(out):
        time.sleep(0.05)
    assert os.path.exists(out), "the timer did not fire in 8 s"
    # (The timer's `open(..., 'w')` makes the file before it writes the time: wait for the text.)
    text = ""
    while time.time() < deadline + 1.0 and not text:
        with open(out) as f:
            text = f.read().strip()
        if not text:
            time.sleep(0.02)
    fired = float(text)
    late = fired - registered - 4.0
    assert -0.02 <= late <= 0.1, "the timer fired %.3f s after its time" % late
    time.sleep(6.0)
    lines = _lines(b, since)
    assert any(l["timer_turns"] >= 1 for l in lines), lines


PLAY = """
_s = bpy.context.scene
_s.frame_start = 1; _s.frame_end = 12; _s.render.fps = 24; _s.frame_current = 1
_s.sync_mode = 'NONE'
with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):
    bpy.ops.screen.animation_play()
result = 1
"""
PLAYING = ("result = [bpy.context.scene.frame_current, "
           "bool(bpy.context.screen.is_animation_playing)]")


def test_playback_started_from_the_stop_plays_and_the_loop_stops_after(b):
    """From the stop, playback of frames 1 to 12 at 24 fps: it plays, frame after frame, for 3 s
    (a playing animation keeps the loop running; it loops at the end), is stopped by the test
    (`animation_cancel`), and the loop stops again after."""
    b.reset()
    _asleep(b)
    b.py(PLAY)
    seen = set()
    deadline = time.time() + 3.0
    while time.time() < deadline:
        frame, playing = b.py(PLAYING)
        assert playing, "playback stopped by itself at frame %d" % frame
        seen.add(frame)
        time.sleep(0.05)
    assert len(seen) >= 8, "playback showed only frames %r in 3 s" % sorted(seen)
    b.py("with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):\n"
         "    bpy.ops.screen.animation_cancel(restore_frame=False)\nresult = 1")
    assert not b.py(PLAYING)[1]
    _asleep(b)


def test_a_window_resize_from_the_stop_reaches_blender_at_once(b):
    """From the stop, the Mac's window made narrower (as rotation, Stage Manager and Split View
    resize the iPad's): the system's size change wakes the loop, and Blender's window has the new
    width within 0.5 s, before any request of the test's (read after)."""
    b.reset()
    _asleep(b)
    since = _size(b)
    width0 = b.py("result = bpy.context.window_manager.windows[0].width")
    _asleep(b)
    try:
        b.size_window(1100, 1032)
        time.sleep(0.5)
        lines = _lines(b, since)
        width = b.py("result = bpy.context.window_manager.windows[0].width")
        assert width < width0, "Blender's window is %d wide after the resize (was %d)" % (
            width, width0)
        time.sleep(6.0)
        lines = _lines(b, since)
        assert sum(l["window"] + l["system"] for l in lines) >= 1, lines
    finally:
        b.size_window(1376, 1032)


def test_a_request_of_the_bench_from_the_stop_answers_within_a_tenth(b):
    """From the stop, the bench's Python request wakes the loop (`sharit_dev_bench.mm`): it
    answers within 0.1 s, not at the next heartbeat."""
    b.reset()
    _asleep(b)
    started = time.time()
    assert b.py("result = 1") == 1
    took = time.time() - started
    assert took <= 0.15, "a request took %.3f s from the stop" % took


# The app hides itself, as a Mac app does (Command-H): its scene goes to the background, as the
# iPad's does when another app takes the screen.
_NSAPP = ("_nsapp = _msg(_msg(_objc.objc_getClass(b'NSApplication'), b'sharedApplication'),\n"
          "              b'%s', None, restype=None, argtypes=(ctypes.c_void_p,))\nresult = 1")


def test_in_the_background_a_wake_leaves_the_frames_paused_until_the_front(b):
    """From the stop (its own pause of the main view's frames), the app goes to the background:
    the bench's requests there wake the loop and are answered, but the frames stay paused (no GPU
    work in the background; `loop_release_pause` gives the stop's pause back only with the scene in
    front). Back in front, they run again, and the loop stops again after.

    (Measured 12-05: MTKView pauses itself in the background and runs again in front, but a
    `setPaused:NO` made in the background holds. Before the fix the stop's wake could clear a pause
    it hadn't made, e.g. on the way to the background; that fault is caught deterministically by
    `test_bench.the_bench_app_keeps_running_when_its_frames_stop`. This test guards the
    background path; it passed on the code before the fix too.)"""
    b.reset()
    _asleep(b)
    try:
        b.py(b._OBJC + _NSAPP % "hide:")
        b.wait_until(b.in_background, timeout=5.0, what="the app in the background")
        for _ in range(5):
            assert b.py("result = 1", timeout=20.0) == 1
        assert b.py(_METAL_VIEW + "result = _paused()") is True, (
            "a wake in the background started the frames")
    finally:
        b.py(b._OBJC + _NSAPP % "unhide:", timeout=30.0)
        b.wait_until(lambda: not b.in_background(), timeout=5.0, what="the app in front")
        b.place_window()
    assert b.py(_METAL_VIEW + "result = _paused()") is False, "back in front, the frames stayed paused"
    _asleep(b)

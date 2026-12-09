# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Who runs Blender's main loop (F7 steps 1 and 2, `notes/editors-F7-driver-design-1204.md`):
`ghost_ios_loop_turn` in `GHOST_SystemIOS.mm` is the only place a turn (`WM_main_loop_body`) runs,
and `Documents/perf.log`'s "loop:" line counts the turns by caller and the wakes by kind.

- The main window's frames are the clock. A second window (Preferences, a panel: an iPad window of
  its own, `is_scene_window_`) runs turns only while the main window's frames have stopped (its
  scene in the background or out of sight; on the bench, its Metal view paused).
- Every event pushed to GHOST wakes the loop (`GHOST_System::pushEvent` calls
  `GHOST_iosLoopWakeEvent`), so a key at the idle rate waits about a frame of the full rate, not
  the idle rate's 33 ms.
"""

import os
import re
import time

import test_bench as tb
import test_preferences as tp
import test_search as ts

LOOP = re.compile(r" loop: (\w+) turns/s main=([\d.]+) main_hidden=([\d.]+) window=([\d.]+);"
                  r".*wait_ms(.*)$")


def _perf_size(b):
    try:
        return os.path.getsize(os.path.join(b.docs, "perf.log"))
    except OSError:
        return 0


def _loop_lines(b, since):
    """perf.log's "loop:" lines written after byte `since`: (rules, main, main_hidden, window,
    {kind: (mean ms, max ms, count)})."""
    with open(os.path.join(b.docs, "perf.log"), errors="replace") as f:
        f.seek(since)
        text = f.read()
    out = []
    for line in text.splitlines():
        m = LOOP.search(line)
        if not m:
            continue
        waits = {k: (float(mean), float(mx), int(n)) for k, mean, mx, n in
                 re.findall(r" (\w+) ([\d.]+)/([\d.]+) \((\d+)\)", m.group(5))}
        out.append((m.group(1), float(m.group(2)), float(m.group(3)), float(m.group(4)), waits))
    return out


def _idle(b, seconds):
    """Nothing happens for `seconds`, and at least two whole perf.log windows (5 s each) pass."""
    since = _perf_size(b)
    time.sleep(seconds)
    lines = _loop_lines(b, since)
    assert len(lines) >= 2, "no perf.log loop lines in %.0f s" % seconds
    return lines[1:]  # (The first window began before the wait.)


def _asleep_percent(b):
    """The newest perf.log "loop:" line's share of its window the loop was stopped (F7 step 4)."""
    with open(os.path.join(b.docs, "perf.log"), errors="replace") as f:
        found = re.findall(r" loop: .* asleep=(\d+)%", f.read())
    return int(found[-1]) if found else 0


def test_with_preferences_open_the_main_window_is_the_one_clock(b):
    """Preferences open, both windows' frames running, nothing happening: the main window runs
    every turn, at the idle rate (30 a second), or the loop stops (F7 step 4: nothing to do, the
    main window's frames paused). Preferences' own frames run none either way (before, they ran
    one whenever 30 ms passed without a turn, under the idle rate's 33 ms frame: about as many
    again, and the loop never idled; with the stop, they ran it at ~20 a second while it was
    stopped, `ghost_ios_window_turn_due` in `GHOST_SystemIOS.mm`)."""
    tp._open(b)
    try:
        for rules, main, hidden, window, _ in _idle(b, 12.0):
            assert rules == "new", rules
            assert window < 1.0, "Preferences' frames ran %.1f turns/s beside the main window's" % (
                window)
            asleep = _asleep_percent(b)
            assert main >= 20.0 or asleep >= 60, (
                "the main window ran %.1f turns/s at idle, %d%% asleep" % (main, asleep))
    finally:
        tp._close(b)


# (Development, tests only: the main window's frames run no turn, as when its scene is in the
# background and iOS stops them. A file of the app's Documents, the highest suffix: the newest
# wins; written and removed from here, since `b.py` needs a turn.)
MAIN_OFF = "loop_main_off_99999999"


def test_a_second_window_takes_turns_and_input_while_the_main_window_has_none(b):
    """Preferences open; the main window's frames stop running turns (`loop_main_off_`, as iOS
    stops a scene in the background; today Preferences and panels are panels in the main window's
    scene, so this is the case a paused main view alone would make). Preferences' own frames run
    the turns: Blender still answers, and a tap on Done closes Preferences at once. The bench's
    own background frames, which start after 0.75 s without a turn, are not needed."""
    tp._open(b)
    path = os.path.join(b.docs, MAIN_OFF)
    b._write(path, "on")
    try:
        lines = _idle(b, 12.0)
        for rules, main, hidden, window, _ in lines:
            assert window >= 10.0, "with the main window's turns off Preferences ran %.1f turns/s" % (
                window)
            assert main + hidden < 1.0, (main, hidden)
        assert b.py("result = 1", timeout=5.0) == 1
        started = time.time()
        b.tap(b.one(text="Done", cls="UIButton"))
        b.wait_gone(text="Done", cls="UIButton", timeout=2.0)
        took = time.time() - started
        # (The native sheet comes back after Blender's window, opened from it: closed too.)
        import prefs_steps
        prefs_steps.sheet_back_closed(b)
        assert took < 2.0, "Done took %.1f s with the main window's turns off" % took
    finally:
        b._remove(path)
    b.wait_until(lambda: b.py("result = len(bpy.context.window_manager.windows)") == 1,
                 what="Preferences closed in Blender")


def test_a_key_at_the_idle_rate_waits_about_a_frame(b):
    """After two seconds of nothing (the idle rate, 30 frames a second), Esc three times as a
    keyboard gives it (`Documents/sharit_key_request`; Esc does nothing in the 3D view): each key
    wakes the loop, and waits at most 25 ms for the turn that takes it (before: until the idle
    rate's next frame, up to 33 ms)."""
    # (A tap first makes the main window GHOST's active window: after a second window closes it
    # is not, and `GHOST_iosDevKey` then pushes no key until a touch. An open fault, 12-04,
    # reported to the master; this test is about the wait, not that.)
    b.tap(b.view3d_point(0.85, 0.85))
    time.sleep(2.5)
    since = _perf_size(b)
    ts.keys(b, "{ESC}")
    time.sleep(2.5)
    ts.keys(b, "{ESC}")
    time.sleep(2.5)
    ts.keys(b, "{ESC}")
    deadline = time.time() + 12.0
    keys = []
    while time.time() < deadline:
        keys = [w["key"] for *_, w in _loop_lines(b, since) if "key" in w]
        if sum(n for _, _, n in keys) >= 3:
            break
        time.sleep(1.0)
    assert sum(n for _, _, n in keys) >= 3, keys
    worst = max(mx for _, mx, _ in keys)
    assert worst <= 25.0, "a key waited %.1f ms for its turn (%r)" % (worst, keys)

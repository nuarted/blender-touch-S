# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Touch layout's refresh waits while a stroke runs (-=S=- interface, 12-10; Grease Pencil
speed, the user's first concern).

The layout refreshes five times a second (`touch_layout_tick`, `sharit_touch_layout.mm`). Over a
long Grease Pencil stroke that cost the main thread a hitch every 200 ms (gp-master's profile:
11.6 % of it, ~20 ms a refresh). Now a stroke holds it back, with the Pencil or a finger alike
(its modal operator runs), and one refresh comes at the lift, at once, so Undo and the rest
follow what the stroke made.

Read from the app: the layout's count of refreshes and whether a stroke holds them back
(`touch_puck_request` "refreshes"), sampled while the Pencil is still on the canvas (the stroke
plays on another thread)."""

import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_gpencil_strokes as gs  # noqa: E402
import test_header_transform_group as hg  # noqa: E402
import test_puck_stick as ps  # noqa: E402


def _refreshes(b):
    words = dict(w.split("=", 1) for w in ps._request(b, "refreshes").split("|"))
    return int(words["count"]), words["stroking"] == "1", float(words["ms"])


def _middle(b):
    x, y, w, h = b.one(cls="SHTouchLayoutView")["f"]
    return x + w / 2.0, y + h / 2.0


def _held_stroke(b, points, seconds, pencil=True):
    """A stroke of `seconds` along `points`, played on a thread; returns the samples taken while
    it ran: (time since it began, count, stroking)."""
    play = b.pencil_path if pencil else b.path
    done = threading.Event()

    def run():
        try:
            play(points, ms=int(seconds * 1000), settle=0.0)
        finally:
            done.set()

    t = threading.Thread(target=run)
    began = time.time()
    t.start()
    samples = []
    time.sleep(0.6)  # (The stroke under way.)
    while not done.is_set() and time.time() - began < seconds - 0.3:
        count, stroking, _ = _refreshes(b)
        samples.append((time.time() - began, count, stroking))
        time.sleep(0.4)
    t.join(timeout=seconds + 20.0)
    return samples


def _check(b, samples, what):
    held = [s for s in samples if s[2]]
    print("%s: during the stroke %r" % (what, samples))
    assert len(held) >= 3, "%s: the app did not see the stroke run (%r)" % (what, samples)
    counts = {c for _, c, _ in held}
    assert len(counts) == 1, "%s: the layout refreshed while the stroke ran: %r" % (what, held)
    before = held[-1][1]
    # The lift: one refresh at once (the next five-a-second one would come up to 200 ms later).
    end = time.time() + 0.6
    while time.time() < end:
        count, stroking, _ = _refreshes(b)
        if not stroking and count > before:
            break
        time.sleep(0.05)
    count, stroking, _ = _refreshes(b)
    assert not stroking and count > before, "%s: no refresh at the lift (%d, %r)" % (
        what, count, stroking)


def test_a_grease_pencil_stroke_holds_the_refresh_and_undo_follows_at_the_lift(b):
    b.reset()
    gs._open(b)
    try:
        cx, cy = _middle(b)
        points = [(cx - 300 + 60 * i, cy + (40 if i % 2 else -40)) for i in range(11)]
        samples = _held_stroke(b, points, 4.0)
        _check(b, samples, "Grease Pencil Draw, the Pencil")
        b.wait_until(lambda: len(b.py(gs.STROKES)) == 1, timeout=5.0, what="one stroke drawn")
        # Undo, tapped as a person does right after the lift, takes the stroke away.
        b.tap(b.one(text="Undo", cls="SKButton"))
        b.wait_until(lambda: b.py(gs.STROKES) == [], timeout=5.0,
                     what="Undo took the stroke away (%r)" % (b.py(gs.STROKES),))
        _, _, ms = _refreshes(b)
        count, _, _ = _refreshes(b)
        print("refreshes so far: %d, %.1f ms each on the bench" % (count, ms / max(count, 1)))
    finally:
        gs._close(b)


def test_a_sculpt_stroke_holds_the_refresh_too(b):
    b.reset()
    b.py(hg.MODE % "SCULPT" + "result = 1", timeout=30.0)
    time.sleep(1.2)
    cx, cy = _middle(b)
    # (Across the cube in the middle of the default scene.)
    points = [(cx - 80 + 16 * i, cy + (20 if i % 2 else -20)) for i in range(11)]
    samples = _held_stroke(b, points, 4.0)
    _check(b, samples, "Sculpt Mode, the Pencil")
    b.py(hg.MODE % "OBJECT" + "result = 1", timeout=30.0)


def test_without_a_stroke_the_refresh_goes_on(b):
    """(At most five a second, as Blender's loop turns: an idle Blender turns it less often.)"""
    b.reset()
    first, stroking, _ = _refreshes(b)
    b.wait_until(lambda: _refreshes(b)[0] > first, timeout=4.0,
                 what="a refresh with no stroke running")
    assert not stroking

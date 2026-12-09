#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Random touches (phase B's gate: "one hour of random touches without a crash"; the design:
`notes/editors-random-touches-design-1205.md`). What a person does, at random, for a set time:
taps, double taps, long presses, drags, flicks, two-finger pans and pinches, Pencil strokes, taps,
squeezes and double taps, hovers; Preferences, the dock's toggles, workspaces, the main area's
editor, the Touch and Classic styles, undo and redo. Every `--checkpoint` actions, Blender's
factory file again (`Bench.reset`), its style and workspace drawn too, so the state never drifts
far.

    random_touches.py --seed 7 --minutes 10           a run
    random_touches.py --replay <actions.jsonl> --from 120 [--to 151]
                                                       the same touches again, from a checkpoint
    random_touches.py --seed 7 --plant 30             action 30 crashes the app (proves the capture)
    random_touches.py --seed 7 --plant-hang 30        action 30 blocks it for 60 s (a hang)
    random_touches.py --seed 7 --without pencil_squeeze   a kind left out (a known fault's)

Run through the bench: `bench_test.sh <who> -- python3 -u random_touches.py ...`, with
`SHARIT_BENCH_APP_ENV="MallocScribble=1"` for freed memory overwritten.

The seed alone draws the same choices; a choice of "a view on screen" depends on the screen, so
every action is logged as done (its points, the view's class and text) in `actions.jsonl`, and a
replay plays that log from a checkpoint (the factory file) exactly.

Never touched: a view whose text names quitting, saving, a file written or read, a web link or
Help (`DENY`). A quit that happens anyway (Blender's own drawing in Classic) is logged and the app
started again. On a crash (the app gone) or a hang (no answer in 15 s): `crash_<n>/` keeps the
seed, the last 200 actions, the bench's crash evidence (`Bench.crash_evidence`) or a sample, and
the replay command; the run goes on. Exit 0 when nothing crashed or hung.

A skip (the bench couldn't do an action, a view gone or a point it couldn't reach, and the app
answered at once) is no fault: each is one line in `skips.jsonl` (the action and the bench call's
error), and the run's end prints them grouped by kind and reason.
"""

import argparse
import collections
import json
import math
import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import bench  # noqa: E402

W, H = bench.IPAD_POINTS
MARGIN = 8.0
# Every how many checkpoints the app is started anew (a replay's longest: RELAUNCH x checkpoint).
RELAUNCH = 5

# Never touched (a view's text or label, whole words, any case).
DENY = re.compile(
    r"\b(quit|exit|save|saved|export|import|open|recent|recover|revert|link|append|install|"
    r"remove|delete|uninstall|help|manual|tutorials?|support|report a bug|bug|website|"
    r"donate|credits|release notes|developer|python api|load factory|factory|reset|"
    r"share|print|email|safari|url|https?)\b", re.I)

# The interface styles a checkpoint draws from (the names Python uses).
STYLES = ("TOUCH", "TOUCH", "TOUCH", "CLASSIC")

# The action kinds and their weights.
KINDS = (
    ("tap_view", 22), ("tap_point", 10), ("double_tap", 5), ("long_press", 5), ("drag", 9),
    ("flick", 4), ("pan2", 5), ("pinch", 5), ("pencil_stroke", 6), ("pencil_tap", 3),
    ("pencil_squeeze", 2), ("pencil_double_tap", 2), ("hover", 3), ("preferences", 1),
    ("dock", 3), ("workspace", 3), ("editor", 3), ("style", 1), ("undo", 3), ("redo", 2),
)

EDITORS = (
    "import bpy\n"
    "a = bpy.context.screen.areas[0]\n"
    "result = [i.identifier for i in a.bl_rna.properties['ui_type'].enum_items]\n")
WORKSPACES = "import bpy\nresult = [w.name for w in bpy.data.workspaces]\n"
GUARDS = (
    "import bpy\n"
    "p = bpy.context.preferences\n"
    "p.use_preferences_save = False\n"
    "result = 1\n")


class Stop(Exception):
    """The app crashed or hung: the action's evidence is kept and the app started again."""

    def __init__(self, kind, summary):
        super().__init__(summary)
        self.kind = kind
        self.summary = summary


def _clamp(p, rx=0.0, ry=0.0):
    """`p` inside the window, `rx` and `ry` more from its edges (a two-finger gesture's fingers sit
    that far either side of its point: `Bench.two_finger_drag`, `Bench.pinch`)."""
    return (min(max(p[0], MARGIN + rx), W - MARGIN - rx),
            min(max(p[1], MARGIN + ry), H - MARGIN - ry))


def _denied(views, p):
    """A view under `p` whose text names something never touched."""
    for v in views:
        x, y, w, h = v.frame
        if x <= p[0] <= x + w and y <= p[1] <= y + h and v.text and DENY.search(v.text):
            return v
    return None


class Driver:
    def __init__(self, b, out, seed):
        self.b = b
        self.out = out
        self.seed = seed
        self.rng = random.Random(seed)
        self.log = open(os.path.join(out, "actions.jsonl"), "a")
        self.last = collections.deque(maxlen=200)
        self.index = 0
        self.checkpoint = 0
        self.launch_cp = 0
        self.checkpoints = 0
        self.counts = collections.Counter()
        self.stops = []
        self.skips = None
        self.skip_reasons = collections.Counter()
        self._editors = None
        self.without = set()
        self._workspaces = None

    # ------------------------------------------------------------------ drawing an action

    def _views(self):
        try:
            return [v for v in self.b.views() if v.get("hit")]
        except bench.BenchError:
            return []

    def _point(self, views, canvas_only=False):
        """A random point of the screen not on a denied view; with `canvas_only`, in a canvas
        (a native canvas or Blender's own drawing, never a native control)."""
        canvases = [v for v in views if v.cls in ("SHCanvasView",)]
        for _ in range(12):
            if canvas_only and canvases and self.rng.random() < 0.6:
                v = canvases[int(self.rng.random() * len(canvases))]
                x, y, w, h = v.visible
                p = (x + self.rng.random() * w, y + self.rng.random() * h)
            else:
                p = (self.rng.uniform(MARGIN, W - MARGIN), self.rng.uniform(MARGIN, H - MARGIN))
            p = _clamp(p)
            if not _denied(views, p):
                return [round(p[0], 1), round(p[1], 1)]
        return [round(W / 2, 1), round(H / 2, 1)]

    def _near(self, p, reach):
        a = self.rng.uniform(0, 6.283)
        r = self.rng.uniform(reach * 0.3, reach)
        q = _clamp((p[0] + r * math.cos(a), p[1] + r * math.sin(a)))
        return [round(q[0], 1), round(q[1], 1)]

    def draw(self):
        """The next action, as a dict that `perform` does (and a replay does again)."""
        kinds = [(k, w) for k, w in KINDS if k not in self.without]
        total = sum(w for _, w in kinds)
        pick = self.rng.random() * total
        for kind, weight in kinds:
            pick -= weight
            if pick < 0:
                break
        views = self._views()
        a = {"k": kind}
        if kind == "tap_view":
            ok = [v for v in views if v.text and not DENY.search(v.text)] or views
            if ok:
                v = ok[int(self.rng.random() * len(ok))]
                a.update(at=[round(c, 1) for c in v.center], cls=v.cls, text=v.text[:60])
            else:
                a.update(k="tap_point", at=self._point(views))
        elif kind in ("tap_point", "double_tap", "long_press", "pencil_tap", "hover"):
            a["at"] = self._point(views, canvas_only=kind != "hover")
            if kind == "long_press":
                a["ms"] = int(self.rng.uniform(500, 1500))
        elif kind in ("drag", "flick", "pan2", "pencil_stroke"):
            start = self._point(views, canvas_only=True)
            reach = {"drag": 400, "flick": 300, "pan2": 300, "pencil_stroke": 250}[kind]
            pts = [start]
            for _ in range(1 if kind != "pencil_stroke" else self.rng.randint(2, 5)):
                pts.append(self._near(pts[-1], reach))
            if kind == "pan2":
                # (Its fingers are 35 pt either side of each point, `Bench.two_finger_drag`.)
                pts = [_clamp(p, rx=35.0) for p in pts]
            a["points"] = pts
            a["ms"] = int(self.rng.uniform(60, 140) if kind == "flick" else self.rng.uniform(250, 900))
            if kind == "drag":
                a["hold_ms"] = int(self.rng.choice((0, 0, 0, 300, 600)))
            if kind == "pencil_stroke":
                a["pressure"] = round(self.rng.uniform(0.15, 1.0), 2)
        elif kind == "pinch":
            at = self._point(views, canvas_only=True)
            a["from"] = round(self.rng.uniform(60, 260), 1)
            a["to"] = round(self.rng.uniform(60, 260), 1)
            a["angle"] = round(self.rng.uniform(-0.6, 0.6), 2)
            # (Its fingers are half the wider spread either side of its point, along the angle.)
            r = max(a["from"], a["to"]) / 2.0
            a["at"] = _clamp(at, rx=r * abs(math.cos(a["angle"])), ry=r * abs(math.sin(a["angle"])))
        elif kind == "pencil_squeeze":
            a["at"] = self._point(views, canvas_only=True)
            a["phases"] = self.rng.choice(([0, 2], [0, 2], [0, 3]))
        elif kind == "dock":
            a["name"] = self.rng.choice(("Drawer", "Outliner", "Properties"))
        elif kind == "workspace":
            if self._workspaces is None:
                self._workspaces = self._safe_py(WORKSPACES) or ["Layout"]
            a["name"] = self._workspaces[int(self.rng.random() * len(self._workspaces))]
        elif kind == "editor":
            if self._editors is None:
                self._editors = self._safe_py(EDITORS) or ["VIEW_3D"]
            a["type"] = self._editors[int(self.rng.random() * len(self._editors))]
            a["area"] = int(self.rng.random() * 4)
        elif kind == "style":
            a["style"] = self.rng.choice(("TOUCH", "CLASSIC"))
        return a

    def draw_checkpoint(self):
        if self._workspaces is None:
            self._workspaces = self._safe_py(WORKSPACES) or ["Layout"]
        # Every `RELAUNCH`th checkpoint (and the first) starts the app anew: what a crash needs
        # may be native state a factory file keeps (12-05: a Preferences window that outlived its
        # close, then a squeeze), so a replay starts at the last relaunch, never further back.
        relaunch = self.checkpoints % RELAUNCH == 0
        self.checkpoints += 1
        return {"k": "checkpoint", "relaunch": relaunch, "style": self.rng.choice(STYLES),
                "workspace": self._workspaces[int(self.rng.random() * len(self._workspaces))]}

    # ------------------------------------------------------------------ doing it

    def _safe_py(self, code, timeout=20.0):
        try:
            return self.b.py(code, timeout=timeout)
        except bench.ScriptError:
            return None

    def _tap_named(self, text, cls):
        found = [v for v in self._views() if v.text == text and v.cls == cls]
        if found:
            self.b.tap(found[0])
            return True
        return False

    def perform(self, a):
        b = self.b
        k = a["k"]
        if k == "checkpoint":
            if a.get("relaunch"):
                b.quit()
                if b.alive():
                    subprocess.run(["pkill", "-9", "-f", bench.PROCESS_MATCH])
                    time.sleep(1.0)
                b.launch()
            b.reset(a["style"])
            self._safe_py(GUARDS)
            self._safe_py("import bpy\nws = bpy.data.workspaces.get(%r)\n"
                          "if ws:\n    bpy.context.window.workspace = ws\nresult = 1\n" % a["workspace"])
            time.sleep(0.5)
        elif k == "plant":
            b.py("import ctypes\nctypes.string_at(0)\nresult = 1\n", timeout=10.0)
        elif k == "plant_hang":
            b.py("import time\ntime.sleep(60)\nresult = 1\n", timeout=10.0)
        elif k in ("tap_view", "tap_point"):
            b.tap(a["at"], settle=0.15)
        elif k == "double_tap":
            b.double_tap(a["at"], settle=0.15)
        elif k == "long_press":
            b.long_press(a["at"], ms=a["ms"], settle=0.15)
        elif k == "drag":
            b.drag(a["points"][0], a["points"][1], ms=a["ms"], hold_ms=a.get("hold_ms", 0), settle=0.15)
        elif k == "flick":
            b.drag(a["points"][0], a["points"][1], ms=a["ms"], end_hold_ms=0, settle=0.6)
        elif k == "pan2":
            b.two_finger_drag(a["points"][0], a["points"][1], ms=a["ms"], settle=0.15)
        elif k == "pinch":
            b.pinch(a["at"], a["from"], a["to"], angle=a["angle"], settle=0.15)
        elif k == "pencil_stroke":
            b.pencil_path(a["points"], ms=a["ms"], pressure=a["pressure"], settle=0.15)
        elif k == "pencil_tap":
            b.pencil_tap(a["at"], settle=0.15)
        elif k == "pencil_squeeze":
            b.pencil_squeeze(a["at"], phases=tuple(a["phases"]), settle=0.3)
        elif k == "pencil_double_tap":
            b.pencil_double_tap(settle=0.3)
        elif k == "hover":
            b.hover(a["at"], settle=0.15)
            b.hover_end(settle=0.05)
        elif k == "preferences":
            if not self._tap_named("Done", "UIButton"):
                if self._tap_named("Preferences", "SKButton"):
                    time.sleep(1.0)
        elif k == "dock":
            self._tap_named(a["name"], "SKToggleButton")
        elif k == "workspace":
            if not self._tap_named(a["name"], "SKButton"):
                self._safe_py("import bpy\nws = bpy.data.workspaces.get(%r)\n"
                              "if ws:\n    bpy.context.window.workspace = ws\nresult = 1\n" % a["name"])
            time.sleep(0.3)
        elif k == "editor":
            self._safe_py("import bpy\nareas = bpy.context.screen.areas\n"
                          "if areas:\n    areas[%d %% len(areas)].ui_type = %r\nresult = 1\n"
                          % (a["area"], a["type"]))
            time.sleep(0.3)
        elif k == "style":
            self._safe_py("import bpy\nbpy.context.preferences.view.interface_style = %r\n"
                          "result = 1\n" % a["style"])
            time.sleep(1.0)
        elif k in ("undo", "redo"):
            name = "Undo" if k == "undo" else "Redo"
            if not self._tap_named(name, "SKButton"):
                self._safe_py("import bpy\ntry:\n    bpy.ops.ed.%s()\nexcept Exception:\n    pass\n"
                              "result = 1\n" % k)

    # ------------------------------------------------------------------ the run

    def note(self, a):
        a = dict(a, i=self.index, cp=self.checkpoint, t=round(time.time(), 2))
        self.last.append(a)
        self.log.write(json.dumps(a) + "\n")
        self.log.flush()

    def note_skip(self, a, e):
        """A skip (the bench couldn't do the action; the app answered at once): the action and the
        bench call's error, one line in `skips.jsonl` (`actions.jsonl` stays as drawn, for
        replays), and its reason counted for the run's end."""
        said = "%s: %s" % (type(e).__name__, " ".join(str(e).split()))
        if self.skips is None:
            self.skips = open(os.path.join(self.out, "skips.jsonl"), "a")
        self.skips.write(json.dumps(dict(a, i=self.index, cp=self.checkpoint, error=said)) + "\n")
        self.skips.flush()
        # (Grouped by kind and the error's start: a view's text or a point varies per skip.)
        self.skip_reasons[(a.get("k", "?"), said[:80])] += 1

    def guarded(self, a):
        """Does `a`; a crash or hang is a Stop (after its evidence is kept and the app is started
        again). Anything the bench could not do (a view gone, a touch it couldn't reach) is
        logged and the run goes on."""
        b = self.b
        try:
            self.perform(a)
            if not b.alive():
                raise bench.AppCrashed("the app went away")
            return None
        except bench.AppCrashed as e:
            return self.stop("crash", str(e))
        except (bench.BenchError, bench.ScriptError, AssertionError, OSError, ValueError) as e:
            if not b.alive():
                return self.stop("crash", str(e))
            try:
                if b.py("result = 1", timeout=15.0) == 1:
                    self.counts["skipped"] += 1
                    self.note_skip(a, e)
                    return None
            except (bench.BenchError, bench.AppCrashed):
                pass
            if not b.alive():
                return self.stop("crash", str(e))
            return self.stop("hang", str(e))

    def stop(self, kind, said):
        b = self.b
        n = len(self.stops) + 1
        out = os.path.join(self.out, "%s_%d" % (kind, n))
        os.makedirs(out, exist_ok=True)
        if kind == "hang":
            pids = subprocess.run(["pgrep", "-f", bench.PROCESS_MATCH], capture_output=True,
                                  text=True).stdout.split()
            if pids:
                try:
                    subprocess.run(["sample", pids[0], "3", "-file", os.path.join(out, "hang_sample.txt")],
                                   capture_output=True, timeout=120)
                except Exception:
                    pass
            b.quit()
            if b.alive():
                subprocess.run(["pkill", "-9", "-f", bench.PROCESS_MATCH])
                time.sleep(1.0)
            summary = "no answer in 15 s (%s); sampled and killed" % said
        else:
            try:
                summary = b.crash_evidence(out)
            except Exception as e:
                summary = "no evidence kept: %s: %s" % (type(e).__name__, e)
        if kind == "crash" and "Blender quit" in summary:
            kind = "quit"
        with open(os.path.join(out, "last200.jsonl"), "w") as f:
            for a in self.last:
                f.write(json.dumps(a) + "\n")
        replay = ("bench_test.sh <who> -- python3 -u random_touches.py --replay %s --from %d --to %d"
                  % (os.path.join(self.out, "actions.jsonl"), self.launch_cp, self.index))
        with open(os.path.join(out, "seed.txt"), "w") as f:
            f.write("seed %s\naction %d (checkpoint %d, launch %d)\n%s\n%s\nreplay: %s\n" % (
                self.seed, self.index, self.checkpoint, self.launch_cp, said, summary, replay))
        line = "%s at action %d (checkpoint %d): %s" % (kind.upper(), self.index, self.checkpoint, summary)
        print(line, flush=True)
        print("       evidence: %s" % out, flush=True)
        if kind != "quit":
            self.stops.append((kind, self.index, out))
        self.counts[kind] += 1
        self.relaunch()
        return kind

    def relaunch(self):
        for attempt in range(3):
            try:
                self.b.launch()
                return
            except bench.BenchError as e:
                print("relaunch: %s" % e, flush=True)
                time.sleep(5.0)
        raise SystemExit("the bench app does not start again")

    def keep_in_front(self):
        try:
            if self.b.in_background():
                self.b.place_window()
                self.counts["placed"] += 1
        except Exception:
            pass

    def run(self, minutes, every, plant, plant_hang=0):
        end = time.time() + minutes * 60.0
        started = time.time()
        self.relaunch()
        need_checkpoint = True
        while time.time() < end:
            if need_checkpoint or self.index - self.checkpoint >= every:
                a = self.draw_checkpoint()
                self.index += 1
                self.checkpoint = self.index
                if a["relaunch"]:
                    self.launch_cp = self.index
                self.note(a)
                if self.guarded(a):
                    continue
                need_checkpoint = False
                continue
            self.index += 1
            a = ({"k": "plant"} if plant and self.index == plant else
                 {"k": "plant_hang"} if plant_hang and self.index == plant_hang else self.draw())
            self.note(a)
            self.counts[a["k"]] += 1
            stopped = self.guarded(a)
            if stopped:
                # (The app was started anew: the next checkpoint is a relaunch, so a replay of
                # what follows starts there.)
                need_checkpoint = True
                self.checkpoints = 0
                continue
            if self.index % 20 == 0:
                self.keep_in_front()
            if self.index % 100 == 0:
                print("%5d actions, %4.1f min, crashes %d, hangs %d" % (
                    self.index, (time.time() - started) / 60.0, self.counts["crash"],
                    self.counts["hang"]), flush=True)
        return started

    def replay(self, path, first, last):
        with open(path) as f:
            actions = [json.loads(line) for line in f if line.strip()]
        todo = [a for a in actions if a["i"] >= first and (last is None or a["i"] <= last)]
        if not todo or todo[0]["k"] != "checkpoint":
            raise SystemExit("action %d is not a checkpoint (replay from a relaunch)" % first)
        # (A replay always starts from a new app, whatever its first checkpoint said.)
        todo[0] = dict(todo[0], relaunch=True)
        self.relaunch()
        for a in todo:
            self.index = a["i"]
            if a["k"] == "checkpoint":
                self.checkpoint = a["i"]
                if a.get("relaunch"):
                    self.launch_cp = a["i"]
            self.note(a)
            print("replay %d %s" % (a["i"], a["k"]), flush=True)
            if self.guarded(a):
                return 1
        return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", type=int)
    parser.add_argument("--minutes", type=float, default=10.0)
    parser.add_argument("--checkpoint", type=int, default=40)
    parser.add_argument("--plant", type=int, default=0)
    parser.add_argument("--plant-hang", type=int, default=0)
    parser.add_argument("--without", default="",
                        help="action kinds left out, comma separated (a known fault's, until fixed)")
    parser.add_argument("--replay")
    parser.add_argument("--from", dest="first", type=int, default=1)
    parser.add_argument("--to", dest="last", type=int)
    args = parser.parse_args()
    b = bench.Bench()
    if args.replay:
        out = os.path.join(bench.RESULTS_DIR, "random_touches",
                           "replay_%s" % time.strftime("%m%d_%H%M%S"))
        os.makedirs(out, exist_ok=True)
        d = Driver(b, out, "replay")
        stopped = d.replay(args.replay, args.first, args.last)
        print("replay: %s" % ("STOPPED: %s" % d.stops[-1][0] if d.stops else "no crash, no hang"))
        return 1 if d.stops else 0
    seed = args.seed if args.seed is not None else int(time.time()) % 100000
    out = os.path.join(bench.RESULTS_DIR, "random_touches", "seed_%d_%s" % (
        seed, time.strftime("%m%d_%H%M%S")))
    os.makedirs(out, exist_ok=True)
    print("random touches: seed %d, %.0f min, a checkpoint every %d; %s" % (
        seed, args.minutes, args.checkpoint, out), flush=True)
    print("app environment: %s" % (os.environ.get("SHARIT_BENCH_APP_ENV") or "(none)"), flush=True)
    d = Driver(b, out, seed)
    d.without = set(k for k in args.without.split(",") if k)
    if d.without:
        print("left out: %s" % ", ".join(sorted(d.without)), flush=True)
    started = d.run(args.minutes, args.checkpoint, args.plant, args.plant_hang)
    minutes = (time.time() - started) / 60.0
    kinds = ", ".join("%s %d" % (k, n) for k, n in sorted(d.counts.items()))
    print("done: %d actions in %.1f min; crashes %d, hangs %d, quits %d, skipped %d" % (
        d.index, minutes, d.counts["crash"], d.counts["hang"], d.counts["quit"], d.counts["skipped"]))
    print("kinds: %s" % kinds)
    if d.skip_reasons:
        print("skips by reason (each in %s):" % os.path.join(out, "skips.jsonl"))
        for (kind, said), n in d.skip_reasons.most_common():
            print("  %4d %s: %s" % (n, kind, said))
    for kind, index, where in d.stops:
        print("  %s at action %d: %s" % (kind, index, where))
    print("PASS" if not d.stops else "FAIL")
    return 0 if not d.stops else 1


if __name__ == "__main__":
    sys.exit(main())

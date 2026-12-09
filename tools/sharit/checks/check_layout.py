#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
F5, the layout check (`SHARiT_PLAN_REVIEW_2026-11-30.md`, section 4; `PHASE_B.md`).

After every passing test the bench lists what the screen it left would show a person: controls
that overlap, touch targets under 44 x 44 pt, text cut off, words broken across lines
(`tools/sharit/bench/layout_check.py`). A run writes them to `<results>/layout_run.json`. This
compares a run with the baseline (`layout_baseline.json`: per test, per rule, a count), which
may only go down, as `check_door.py` and `check_pointers.py`.

  check_layout.py [run.json]            compare (default: the bench's last full run); a count
                                        above the baseline fails (exit 1)
  check_layout.py [run.json] --list     also print every finding
  check_layout.py [run.json] --update   write the baseline from the run (to start it, or to
                                        lower it after fixes: tests not in the run keep theirs)
  check_layout.py [run.json] --gate     phase B's gate: none left, or each listed below

A test missing from the baseline counts as zero, so a new test must come without findings, or
with its findings listed by `--update` and said in its hand-off.
"""

import argparse
import json
import os
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
BASELINE = HERE / "layout_baseline.json"
DEFAULT_RUN = pathlib.Path(os.path.expanduser("~/Developer/sharit_bench/results/layout_run.json"))
RULES = ("overlap", "small", "cut", "broken word", "blender-drawn", "content")
# Listed, compared with the baseline, and not counted by the gate (the editor's content).
NOT_GATED = ("content",)


def counts(findings):
    out = {}
    for rule, _ in findings:
        out[rule] = out.get(rule, 0) + 1
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("run", nargs="?", default=str(DEFAULT_RUN))
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--gate", action="store_true")
    args = parser.parse_args()
    run = json.load(open(args.run))
    base = json.load(open(BASELINE)) if BASELINE.exists() else {}

    totals = {r: 0 for r in RULES}
    for findings in run.values():
        for r, n in counts(findings).items():
            totals[r] = totals.get(r, 0) + n
    print("%d test(s) checked; %s" % (len(run), ", ".join("%s %d" % (r, totals[r]) for r in RULES)))

    if args.update:
        for test, findings in run.items():
            c = counts(findings)
            if c:
                base[test] = c
            else:
                base.pop(test, None)
        with open(BASELINE, "w") as f:
            json.dump(dict(sorted(base.items())), f, indent=1, sort_keys=True)
            f.write("\n")
        print("baseline written: %s (%d test(s) with findings)" % (BASELINE, len(base)))
        return 0

    worse = []
    better = 0
    for test, findings in sorted(run.items()):
        now = counts(findings)
        was = base.get(test, {})
        for r in RULES:
            if now.get(r, 0) > was.get(r, 0):
                worse.append((test, r, was.get(r, 0), now.get(r, 0)))
            elif now.get(r, 0) < was.get(r, 0):
                better += 1
        if args.list and findings:
            print(test)
            for r, what in findings:
                print("    %-11s %s" % (r, what))
    for test, r, was, now in worse:
        print("MORE   %-52s %s: %d, the baseline %d" % (test, r, now, was))
    if better:
        print("%d count(s) below the baseline: lower it (--update)" % better)
    if args.gate:
        left = sum(n for r, n in totals.items() if r not in NOT_GATED)
        print("gate: %s" % ("none left" if not left else "%d left" % left))
        return 1 if left else 0
    return 1 if worse else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Runs the bench's tests against the running Mac bench app.

    python3 run_tests.py                 every test, once
    python3 run_tests.py -k modifier     the tests whose name has "modifier"
    python3 run_tests.py --repeat 3      the gate of R5: three clean runs in a row
    python3 run_tests.py --list
    python3 run_tests.py --part 2/6      the second of six even slices (short bench turns)
    python3 run_tests.py --only names    the tests named in a file, one a line

A test is a function `test_*(b)` in `tests/test_*.py`; `b` is a `bench.Bench`. Each test starts
from Blender's factory file in Touch (`b.reset()`), unless the function has `keep_state = True`.
A failed test leaves a picture and the view list in ~/Developer/sharit_bench/results/<test>/
(a worker's run: results/<who>/<test>/, so sessions do not write over each other's evidence).
An error that is not one of a test's own checks (a mistake in a test or in the bench's code)
fails that test and leaves its traceback there; a launch macOS refuses is tried again once and
then costs that one test as "BENCH". Neither ends the run.
A test for a fault that is known and not fixed yet carries `test_x.open_fault = "<what>"`: it is
run, listed as "open", and does not fail the run; once it passes it fails the run as "FIXED" until
the mark is taken off (so a fix always ends with the test counting).
An app crash fails the test, is reported as a crash, and the app is started again.
An app that is still running but no longer answers after a failed test is frozen: its threads are
sampled into the test's results folder (hang_sample.txt), the test is reported as "HANG", and
the app is killed, so the next test starts a fresh one (a freeze costs one test, not the rest).
"""

import argparse
import glob
import importlib.util
import json
import os
import subprocess
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import bench  # noqa: E402
import layout_check  # noqa: E402


def discover(pattern):
    tests = []
    for path in sorted(glob.glob(os.path.join(HERE, "tests", "test_*.py"))):
        name = os.path.basename(path)[:-3]
        spec = importlib.util.spec_from_file_location(name, path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for attr in sorted(dir(module)):
            if attr.startswith("test_") and callable(getattr(module, attr)):
                full = "%s.%s" % (name[5:], attr[5:])
                if pattern is None or pattern in full:
                    tests.append((full, getattr(module, attr)))
    return tests


def keep_evidence(b, name):
    out = os.path.join(bench.RESULTS_DIR, name)
    os.makedirs(out, exist_ok=True)
    try:
        os.replace(b.shot("_fail"), os.path.join(out, "screen.png"))
    except Exception:
        pass
    try:
        with open(os.path.join(out, "views.json"), "w") as f:
            json.dump(b.views(), f)
    except Exception:
        pass
    return out


def keep_crash_evidence(b, name):
    """After the app went away: what is known of its end (`Bench.crash_evidence`), printed in a
    line under the CRASH. Never raises: the run goes on."""
    out = os.path.join(bench.RESULTS_DIR, name)
    try:
        summary = b.crash_evidence(out)
    except Exception as e:
        summary = "no evidence kept: %s: %s" % (type(e).__name__, e)
    print("       end: %s" % summary, flush=True)
    print("       evidence: %s" % out, flush=True)


def frozen(b, name):
    """After a test that did not pass. True when the app is running and does not answer: its
    threads are sampled (what it is stuck in) and it is killed, so the next test gets a new app."""
    if not b.alive():
        return False
    try:
        if b.py("result = 1", timeout=15.0) == 1:
            return False
    except (bench.BenchError, bench.AppCrashed):
        pass
    if not b.alive():
        return False
    out = os.path.join(bench.RESULTS_DIR, name)
    os.makedirs(out, exist_ok=True)
    sample = os.path.join(out, "hang_sample.txt")
    pids = subprocess.run(["pgrep", "-f", bench.PROCESS_MATCH], capture_output=True, text=True).stdout.split()
    if pids:
        try:
            subprocess.run(["sample", pids[0], "3", "-file", sample], capture_output=True, timeout=120)
        except Exception:
            pass
    b.quit()
    if b.alive():
        subprocess.run(["pkill", "-9", "-f", bench.PROCESS_MATCH])
        time.sleep(1.0)
    print("HANG   %-52s the app stopped answering; it was sampled and killed" % name, flush=True)
    print("       sample: %s" % sample, flush=True)
    return True


# The layout check's findings of this run, by test (F5): written to
# `<results>/layout_run.json` at the end, for `tools/sharit/checks/check_layout.py`.
LAYOUT = {}


def run_once(b, tests, verbose):
    failed = []
    for name, fn in tests:
        started = time.time()
        try:
            b.launch()
            if not getattr(fn, "keep_state", False):
                b.reset(getattr(fn, "style", "TOUCH"))
            open_fault = getattr(fn, "open_fault", None)
            if open_fault:
                try:
                    fn(b)
                except (AssertionError, bench.ScriptError):
                    print("open   %-52s %s" % (name, open_fault), flush=True)
                    continue
                except bench.AppCrashed:
                    # (A known fault that ends the app: still open; the next test starts a new app.)
                    print("open   %-52s %s (the app crashed)" % (name, open_fault), flush=True)
                    keep_crash_evidence(b, name)
                    continue
                except bench.BenchError as e:
                    # An open fault may not freeze the app unseen.
                    print("BENCH  %-52s %s" % (name, e), flush=True)
                    failed.append((name, "hang" if frozen(b, name) else "bench"))
                    continue
                print("FIXED  %-52s it passes now: take its open_fault mark off" % name, flush=True)
                failed.append((name, "fixed"))
                continue
            fn(b)
            if not b.alive():
                raise bench.AppCrashed("the app went away at the end of the test")
            print("pass   %-52s %5.1f s" % (name, time.time() - started), flush=True)
            # F5 (editors, 12-06): the screen the test left, checked for overlapping controls,
            # small targets and cut text; reported, never failed (`layout_check.py`).
            LAYOUT[name] = layout_check.after_test(b, name, bench.RESULTS_DIR)
        except bench.AppCrashed as e:
            print("CRASH  %-52s %s" % (name, e), flush=True)
            keep_crash_evidence(b, name)
            failed.append((name, "crash"))
        except (AssertionError, bench.ScriptError) as e:
            where = keep_evidence(b, name)
            said = str(e).strip().splitlines()
            if said:
                said = said[-1]
            else:
                # A bare `assert`: the line that failed says it.
                frame = traceback.extract_tb(e.__traceback__)[-1]
                said = "line %d: %s" % (frame.lineno, frame.line)
            alive = b.alive()
            if alive and b.screen_locked():
                # (The Mac, not SHARiT: its screen locked, every scene in the background.)
                print("BENCH  %-52s the Mac's screen was locked: void, run it again when it is "
                      "unlocked; evidence: %s" % (name, where), flush=True)
                print("       the test said: %s" % said[:220], flush=True)
                failed.append((name, "bench"))
                continue
            background = b.in_background() if alive else False
            if background:
                # (The Mac, not SHARiT: the window out of sight, e.g. under another bench's.)
                # What the test said is printed too: a void that hides a real fault is found by
                # its words (12-03, a whole build's failures read as void).
                print("BENCH  %-52s the app was in the background (its window out of sight): "
                      "void, run it again; evidence: %s" % (name, where), flush=True)
                print("       the test said: %s" % said[:220], flush=True)
                if verbose:
                    traceback.print_exc()
                failed.append((name, "bench"))
                continue
            print("FAIL   %-52s %s" % (name, said[:220]), flush=True)
            if verbose:
                traceback.print_exc()
            print("       evidence: %s" % where, flush=True)
            if background is None:
                print("       (whether the app was in the background is unknown: the bench "
                      "couldn't ask it)", flush=True)
            failed.append((name, "hang" if frozen(b, name) else "fail"))
        except bench.BenchError as e:
            print("BENCH  %-52s %s" % (name, e), flush=True)
            # (Its reason in the evidence folder too: a filtered output cuts the line, 12-06.)
            out = os.path.join(bench.RESULTS_DIR, name)
            os.makedirs(out, exist_ok=True)
            with open(os.path.join(out, "bench_error.txt"), "w") as f:
                f.write("%s\n" % e)
            failed.append((name, "hang" if frozen(b, name) else "bench"))
        except Exception as e:
            # Anything else (a mistake in a test or in the bench's own code): that test fails and
            # says why; the run goes on to its total. (It used to end the whole run with a
            # traceback and no total, which a filtered output then hid.)
            out = os.path.join(bench.RESULTS_DIR, name)
            os.makedirs(out, exist_ok=True)
            with open(os.path.join(out, "traceback.txt"), "w") as f:
                traceback.print_exc(file=f)
            print("FAIL   %-52s an error outside the test's own checks: %s: %s" % (
                name, type(e).__name__, str(e).strip().splitlines()[-1][:160] if str(e).strip() else ""),
                flush=True)
            print("       traceback: %s" % os.path.join(out, "traceback.txt"), flush=True)
            failed.append((name, "hang" if frozen(b, name) else "fail"))
    return failed


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("-k", dest="pattern")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--part", help="i/n: the i-th of n even slices of the (sorted) tests, "
                        "so a long set runs in several short bench turns")
    parser.add_argument("--only", help="a file of test names, one a line: just those tests "
                        "(the ones a run lost to the Mac's sleep, run again)")
    parser.add_argument("-v", dest="verbose", action="store_true")
    args = parser.parse_args()
    tests = discover(args.pattern)
    if args.only:
        with open(args.only) as f:
            wanted = set(line.strip() for line in f if line.strip())
        tests = [t for t in tests if t[0] in wanted]
    if args.part:
        i, n = (int(v) for v in args.part.split("/"))
        size = -(-len(tests) // n)
        tests = tests[(i - 1) * size:i * size]
    if args.list:
        for name, _ in tests:
            print(name)
        return 0
    if not tests:
        print("no tests match")
        return 2
    b = bench.Bench()
    worst = 0
    for turn in range(args.repeat):
        if args.repeat > 1:
            print("--- run %d of %d" % (turn + 1, args.repeat), flush=True)
        failed = run_once(b, tests, args.verbose)
        print("%d of %d passed" % (len(tests) - len(failed), len(tests)), flush=True)
        if LAYOUT:
            total = sum(len(v) for v in LAYOUT.values())
            # Merged into what earlier runs wrote, test by test (a set run in parts, `--part`, adds
            # up; delete the file to start a count afresh).
            path = os.path.join(bench.RESULTS_DIR, "layout_run.json")
            try:
                with open(path) as f:
                    merged = json.load(f)
            except (OSError, ValueError):
                merged = {}
            merged.update({k: [list(x) for x in v] for k, v in LAYOUT.items()})
            with open(path, "w") as f:
                json.dump(merged, f, indent=1, sort_keys=True)
            print("layout: %d finding(s) in %d of %d checked test(s) (%s)" % (
                total, sum(1 for v in LAYOUT.values() if v), len(LAYOUT),
                os.path.join(bench.RESULTS_DIR, "layout_run.json")), flush=True)
        if failed:
            worst = 1
    return worst


if __name__ == "__main__":
    sys.exit(main())

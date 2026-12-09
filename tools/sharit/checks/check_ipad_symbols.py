#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT Authors
#
# SPDX-License-Identifier: GPL-2.0-or-later
"""
F6, on or out (`SHARiT_PLAN_REVIEW_2026-11-30.md`, section 4): in the iPad app a piece of Touch is
on, or it is not there. The development switches (`Documents/<prefix><n>` files), the self-tests
and the test bench's hooks are compiled into bench builds only (the root CMakeLists'
WITH_SHARIT_BENCH; the iPad app is configured with it OFF, which defines WITH_SHARIT_IPAD).

This check reads the iPad app's binary (`nm`, and its strings) and fails on what must not be
there:
  bench      the test bench's own code: its request files, its window and touch making
  private    Apple's private selectors the bench uses to make touches (App Review)
  reader     the switch reader (`GPU_ios_dev_switch`, the Documents watcher), from step 3 on
  switches   a switch's prefix as a string, from step 3 on (each owner converts its call sites to
             `SHARIT_DEV_SWITCH`, which is `false` in the iPad app)

  check_ipad_symbols.py <binary>             every kind; the exit status is 1 on any
  check_ipad_symbols.py <binary> --step 1    bench and private only (the reader and the switches
                                             stay until every owner has converted)
  check_ipad_symbols.py <binary> --list      also print each switch prefix still in the binary

The binary: the app's executable inside its `.app` (the iPad build's, never a bench build's).
"""

import argparse
import pathlib
import re
import subprocess
import sys

NM = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/nm"

# The test bench's own strings (`sharit_dev_bench.mm`, `sharit_bench.mm`): its request files.
# (`sharit_key_request` is read by GHOST and the touch layout, always built: their owners'
# conversion, step 2.)
BENCH = re.compile(rb"sharit_(touch|views|hover|look|record|blender_ui|menu)_request|"
                   rb"sharit_views\.json|SHARiT test bench")
# Apple's private selectors the bench calls to make touches (`sharit_dev_bench.mm`).
PRIVATE = [b"_setType:", b"_setPressure:resetPrevious:", b"_setMaximumPossiblePressure:",
           b"_setAltitudeAngle:", b"_setIsTapToClick:", b"_setIsFirstTouchForView:",
           b"_touchesEvent", b"_setLocationInWindow:resetPrevious:", b"_setHidEvent:"]
# The switch reader's symbols.
READER = re.compile(r"GPU_ios_dev_switch|ios_shader_stats.*dev_switch|ios_switch_names")
# A switch's prefix as the code writes it: lower case words ending in "_", as a whole C string.
SWITCH_DIR = pathlib.Path(__file__).resolve().parents[3] / "source"


def switch_prefixes():
    """Every prefix the source passes to a switch, read from the tree beside this check."""
    names = set()
    pattern = re.compile(r'(?:GPU_ios_dev_switch|SHARIT_DEV_SWITCH)\("([a-z0-9_]+)"\)')
    for path in list(SWITCH_DIR.rglob("*.cc")) + list(SWITCH_DIR.rglob("*.mm")) + \
            list(SWITCH_DIR.parent.joinpath("intern", "ghost").rglob("*.mm")):
        try:
            names.update(pattern.findall(path.read_text(errors="replace")))
        except OSError:
            pass
    return names


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("binary")
    parser.add_argument("--step", type=int, default=3)
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    data = pathlib.Path(args.binary).read_bytes()
    symbols = subprocess.run([NM, "-a", args.binary], capture_output=True, text=True).stdout
    found = []
    for m in sorted(set(match.group(0) for match in BENCH.finditer(data))):
        found.append(("bench", m.decode()))
    for name in PRIVATE:
        if b"\0" + name + b"\0" in data or name in data:
            found.append(("private", name.decode()))
    if args.step >= 3:
        for line in sorted(set(l.split()[-1] for l in symbols.splitlines() if l.strip())):
            if READER.search(line):
                found.append(("reader", line))
        present = [p for p in sorted(switch_prefixes()) if b"\0" + p.encode() + b"\0" in data]
        found += [("switches", p) for p in present]
    elif args.list:
        present = [p for p in sorted(switch_prefixes()) if b"\0" + p.encode() + b"\0" in data]
        print("switch prefixes still in the binary: %d" % len(present))
        for p in present:
            print("  " + p)
    for kind, what in found:
        print("%-9s %s" % (kind, what))
    if found:
        print("FAIL: %d thing(s) of the bench builds in the iPad app" % len(found))
        return 1
    print("ok: nothing of the bench builds in the iPad app (step %d)" % args.step)
    return 0


if __name__ == "__main__":
    sys.exit(main())

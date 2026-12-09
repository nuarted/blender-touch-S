#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT Authors
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
F1, the door (`SHARiT_PLAN_REVIEW_2026-11-30.md`, section 4; `PHASE_B.md`).

Every action of a native control reaches Blender through one place, the door
(`source/blender/editors/sharit/sharit_door.*`), which sets the window, editor and region it
belongs to and runs it inside Blender's event handling. This check counts what goes around it:
in Touch's native code, outside the door's own files,

  context    a `CTX_wm_*_set` call (setting Blender's context by hand)
  operator   a direct operator call (`WM_operator_name_call*`, `WM_operator_call*`, a repeat)
  write      a raw property write (`RNA_*_set*`)
  undo       an undo push (`ED_undo_push*`, `ED_undo_grouped_push*`)

Allowed to hold them: the door's files, and `sharit_panel_bind.cc`, the one layer that writes a
row's value (its setters must assert `door::inside()`).

  check_door.py            compare with the baseline; a count above it fails (exit 1)
  check_door.py --list     also print every place found
  check_door.py --update   write the baseline from the tree as it is (only to lower it)
  check_door.py --gate     phase B's gate: every count must be zero

The baseline (`door_baseline.json`) may only go down.
"""

import argparse
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import sharit_scan  # noqa: E402

BASELINE = pathlib.Path(__file__).resolve().parent / "door_baseline.json"

ALLOWED = re.compile(r"/(sharit_door\.(hh|mm|cc)|sharit_panel_bind\.cc)$")

KINDS = {
    "context": re.compile(r"\bCTX_wm_\w+_set\s*\("),
    "operator": re.compile(
        # (`WM_operator_repeat_check` only asks whether an operator can repeat: a read.)
        r"\b(?:WM_operator_name_call\w*|WM_operator_call\w*|WM_operator_repeat(?!_check)\w*"
        r"|ED_undo_operator_repeat\w*)\s*\("
    ),
    "write": re.compile(
        r"\bRNA_(?:property_)?(?:boolean|int|float|enum|string|pointer|collection)\w*_set\w*\s*\("
    ),
    "undo": re.compile(r"\b(?:ED_undo_push\w*|ED_undo_grouped_push\w*)\s*\("),
}


def scan():
    """{file: {kind: [line numbers]}} for the counted files, and the same for bench-only ones."""
    counted, bench_only = {}, {}
    for rel in sharit_scan.native_files():
        if ALLOWED.search("/" + rel):
            continue
        text = sharit_scan.blanked(sharit_scan.read(rel))
        places = {}
        for kind, pattern in KINDS.items():
            lines = [text.count("\n", 0, m.start()) + 1 for m in pattern.finditer(text)]
            if lines:
                places[kind] = lines
        if places:
            (bench_only if sharit_scan.is_bench_only(rel) else counted)[rel] = places
    return counted, bench_only


def totals(found):
    out = {kind: 0 for kind in KINDS}
    for places in found.values():
        for kind, lines in places.items():
            out[kind] += len(lines)
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--gate", action="store_true")
    args = parser.parse_args()

    counted, bench_only = scan()
    now = {rel: {kind: len(lines) for kind, lines in places.items()} for rel, places in counted.items()}
    total = totals(counted)

    if args.list:
        for rel in sorted(counted):
            for kind, lines in sorted(counted[rel].items()):
                print("%s  %-8s %3d  lines %s" % (rel, kind, len(lines), " ".join(map(str, lines))))

    print("outside the door, in %d files: %s" % (
        len(counted), ", ".join("%s %d" % (kind, total[kind]) for kind in KINDS)))
    bench_total = totals(bench_only)
    if any(bench_total.values()):
        print("(test-only files, not counted, leave the iPad build with F6: %s)" % (
            ", ".join("%s %d" % (kind, bench_total[kind]) for kind in KINDS)))

    if args.update:
        BASELINE.write_text(json.dumps(now, indent=1, sort_keys=True) + "\n", encoding="utf-8")
        print("baseline written: %s" % BASELINE.name)
        return 0

    if args.gate:
        if any(total.values()):
            print("GATE NOT PASSED: every count must be zero")
            return 1
        print("gate passed")
        return 0

    if not BASELINE.is_file():
        print("no baseline yet (check_door.py --update)")
        return 1
    base = json.loads(BASELINE.read_text(encoding="utf-8"))
    worse = []
    for rel, kinds in sorted(now.items()):
        for kind, count in sorted(kinds.items()):
            before = base.get(rel, {}).get(kind, 0)
            if count > before:
                worse.append("%s: %s %d, was %d (lines %s)" % (
                    rel, kind, count, before, " ".join(map(str, counted[rel][kind]))))
    if worse:
        print("MORE THAN THE BASELINE (route these through the door):")
        for line in worse:
            print("  " + line)
        return 1
    base_total = {kind: sum(kinds.get(kind, 0) for kinds in base.values()) for kind in KINDS}
    if any(total[kind] < base_total[kind] for kind in KINDS):
        print("below the baseline (%s): lower it with --update" % (
            ", ".join("%s %d" % (kind, base_total[kind]) for kind in KINDS)))
    print("ok: nothing above the baseline")
    return 0


if __name__ == "__main__":
    sys.exit(main())

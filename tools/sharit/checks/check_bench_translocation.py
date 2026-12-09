#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The bench's launch guard against a leftover translocation mount, checked with made-up `mount`
output: nothing is mounted, unmounted or launched.

macOS runs a wrapped iPad app from a translocation mount of its `Wrapper`. A relaunch while lsd
removes the last one can leave it stuck (12-06: copies 1 and 2), and every launch into it brings
macOS's modal "did not intend to run on this Mac". `Bench._wait_translocation_gone` waits for the
copy's mount to go. If it stays, it clears it (`diskutil unmount`, `lsregister`) only when the copy
isn't running and no file is open on it, and otherwise stops. This checks the two pure parts:
`Bench._stale_mounts` (which mounts are this copy's), `Bench._clear_plan` (launch, clear or
stop) and `Bench._settle_step` (a launch waits until the copy has been settled for SETTLE s, not
only until the mount went: 12-07, a launch 1-2 ms after lsd removed it left a mount only root clears). Run: python3 check_bench_translocation.py. Exit status 0 when every case holds."""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "bench"))
os.environ.setdefault("SHARIT_BENCH_N", "2")
import bench  # noqa: E402

B = bench.Bench
HOME = os.path.expanduser("~/Developer/sharit_bench")
APP1 = os.path.join(HOME, "SHARiT-bench.app")
APP2 = os.path.join(HOME, "SHARiT-bench2.app")
X = "/private/var/folders/cb/9nj211hn0w79klt03nsbmc0m0000gn/X/"
MOUNTS = "\n".join([
    "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)",
    APP1 + "/Wrapper on " + X + "06B1F82A-4A1C-5516-8107-8FBB10B2D326 (nullfs, local, nodev, "
    "nosuid, read-only, nobrowse, mounted by someone)",
    APP2 + "/Wrapper on " + X + "BF66EB71-0E28-5EC5-838A-3EA96CFF3AB8 (nullfs, local, nodev, "
    "nosuid, read-only, nobrowse, mounted by someone)",
    # Another app's translocation, and a copy whose name starts like copy 2's: neither is copy 2's.
    "/Applications/Other.app/Wrapper on " + X + "11111111 (nullfs, local, read-only)",
    APP2[:-4] + "3.app/Wrapper on " + X + "22222222 (nullfs, local, read-only)",
])

failed = 0


def check(what, got, want):
    global failed
    ok = got == want
    failed += not ok
    print("%s  %s: %r" % ("ok  " if ok else "FAIL", what, got) + ("" if ok else " (want %r)" % (want,)))


check("copy 2's mounts among others", B._stale_mounts(MOUNTS, APP2),
      [X + "BF66EB71-0E28-5EC5-838A-3EA96CFF3AB8"])
check("copy 1's mounts", B._stale_mounts(MOUNTS, APP1), [X + "06B1F82A-4A1C-5516-8107-8FBB10B2D326"])
check("no mounts in an empty list", B._stale_mounts("", APP2), [])
check("a mount point with a space in it",
      B._stale_mounts(APP2 + "/Wrapper on /tmp/a b (nullfs, local)", APP2), ["/tmp/a b"])

mp = [X + "BF66EB71"]
check("none left: launch", B._clear_plan([], "", ""), ("launch", []))
check("left over, copy not running, nothing open: clear", B._clear_plan(mp, "", ""), ("clear", mp))
check("the copy is running: stop, don't touch it", B._clear_plan(mp, "4242", "")[0], "stop")
check("files open on it: stop", B._clear_plan(mp, "", "Blender 4242 /x")[0], "stop")
check("running and files open: stop", B._clear_plan(mp, "4242", "Blender 4242 /x")[0], "stop")

S = B.SETTLE
check("not clear: no settle time", B._settle_step(False, 100.0, 105.0), (None, False))
check("just cleared: starts the clock", B._settle_step(True, None, 100.0), (100.0, False))
check("cleared 1 ms ago (the race): wait", B._settle_step(True, 100.0, 100.001), (100.0, False))
check("cleared SETTLE ago: launch", B._settle_step(True, 100.0, 100.0 + S), (100.0, True))
check("mount back after clearing: clock restarts", B._settle_step(False, 100.0, 101.0), (None, False))
check("SETTLE covers lsd's tail (>= 1 s)", S >= 1.0, True)

print("%s" % ("every case holds" if not failed else "%d case(s) failed" % failed))
sys.exit(1 if failed else 0)

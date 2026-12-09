#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The script runner's gate (`wm_ios_script_runner_gate.hh`), tried on the Mac with made-up facts.

The development script runner (`run_dropped_scripts`, `wm_ios_native_ui.cc`) runs a `.py` file
dropped into `Documents/run/`. It may run only in our own development installs: an embedded
profile, `get-task-allow` in it, and our team in the app's own signed entitlements. A side-loaded
beta (decision 23: AltStore or SideStore) is re-signed with each user's own free development
certificate, so it has a development profile with `get-task-allow` but another team: the runner
must be off there (the master, 12-06).

This compiles the header alone (it makes no system call) into a tiny program and checks every
case, including another team's development profile. Run: python3 check_script_runner_gate.py.
Exit status 0 when every case holds."""

import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HEADER = os.path.normpath(os.path.join(
    HERE, "..", "..", "..", "source", "blender", "windowmanager", "intern",
    "wm_ios_script_runner_gate.hh"))

# (has profile, get-task-allow, team, runner on?, what it stands for)
CASES = [
    (True, True, "Y5N465VUQG", True, "our development install or bench copy"),
    (True, True, "ABCDE12345", False, "a side-loaded beta, re-signed with a user's own team"),
    (True, False, "Y5N465VUQG", False, "our TestFlight or Ad Hoc build (no get-task-allow)"),
    (False, False, "Y5N465VUQG", False, "an App Store install (no embedded profile)"),
    (False, True, "Y5N465VUQG", False, "no profile, whatever the entitlements say"),
    (True, True, "", False, "no team found in the signature"),
    (True, True, "Y5N465VUQ", False, "a team that only starts like ours"),
    (True, True, "y5n465vuqg", False, "our team in other letters"),
]

PROGRAM = r"""
#include "%s"
#include <cstdio>
#include <cstring>
int main(int argc, char **argv)
{
  using namespace blender::wm::ios_script_runner;
  Facts facts;
  facts.has_profile = argv[1][0] == '1';
  facts.get_task_allow = argv[2][0] == '1';
  facts.team = argv[3];
  const Decision d = decide(facts);
  std::printf("%%s|%%s\n", d.on ? "on" : "off", d.why.c_str());
  return 0;
}
"""


def main():
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "gate.cc")
        exe = os.path.join(tmp, "gate")
        with open(src, "w") as f:
            f.write(PROGRAM % HEADER)
        built = subprocess.run(["clang++", "-std=c++17", "-Wall", "-Werror", src, "-o", exe],
                               capture_output=True, text=True)
        if built.returncode != 0:
            print("FAIL: the header did not compile alone:\n" + built.stderr)
            return 1
        failed = 0
        for has_profile, allow, team, want, what in CASES:
            out = subprocess.run([exe, "1" if has_profile else "0", "1" if allow else "0", team],
                                 capture_output=True, text=True).stdout.strip()
            got, why = out.split("|", 1)
            ok = (got == "on") == want
            failed += not ok
            print("%s  %-3s  %s: %s" % ("ok  " if ok else "FAIL", got, what, why))
        print("%d of %d cases hold" % (len(CASES) - failed, len(CASES)))
        return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

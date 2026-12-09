# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The development script runner's gate on the bench app itself (12-06, the master).

`run_dropped_scripts` (`wm_ios_native_ui.cc`) runs a `.py` file dropped into `Documents/run/`,
which the Files app can reach. It may run only in our own development installs
(`wm_ios_script_runner_gate.hh`): the app carries `embedded.mobileprovision`, its entitlements grant
`get-task-allow`, and the app's own signed entitlements name our team, Y5N465VUQG. A side-loaded
beta, re-signed with a user's own team, has the first two but not the third.
(`tools/sharit/checks/check_script_runner_gate.py` tries the decision with made-up facts, another
team's among them.)

Here the gate reads the bench app's real profile and signature. The same facts are read on the Mac
from the app's files (`security cms` on its profile, `codesign` on its signature), so the gate is
checked against the truth, not against itself. At launch the bench build prints one line saying
whether the runner is on and why. It must say "on" for these facts, and then a script must
run (every bench test depends on that)."""

import os
import plistlib
import re
import subprocess
import time

import bench

LINE = re.compile(r"SHARiT script runner: (on|off) \((.*)\)")


def _wrapped_app():
    wrapper = os.path.join(bench.APP, "Wrapper")
    return os.path.join(wrapper, [n for n in os.listdir(wrapper) if n.endswith(".app")][0])


def _facts_from_the_files():
    """(has profile, get-task-allow, team) from the bench app's own files, read on the Mac."""
    app = _wrapped_app()
    profile = os.path.join(app, "embedded.mobileprovision")
    has_profile = os.path.exists(profile)
    allow = False
    if has_profile:
        raw = subprocess.run(["security", "cms", "-D", "-i", profile], capture_output=True).stdout
        allow = bool(plistlib.loads(raw).get("Entitlements", {}).get("get-task-allow"))
    ents = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", app],
                          capture_output=True).stdout
    ents = plistlib.loads(ents[ents.find(b"<?xml"):]) if b"<?xml" in ents else {}
    team = ents.get("com.apple.developer.team-identifier") or \
        ents.get("application-identifier", "").split(".")[0]
    return has_profile, allow, team


def _launch_line(b):
    """The gate's line from this launch's stdout (the app relaunched, so the file is fresh)."""
    b.quit()
    b.launch()
    out = os.path.join(bench.APP_OUTPUT, "stdout.log")
    end = time.time() + 20.0
    while time.time() < end:
        b.py("result = 1")  # (A tick or two: the gate decides on the runner's first look.)
        if os.path.exists(out):
            for line in open(out, errors="replace"):
                m = LINE.search(line)
                if m:
                    return m.group(1), m.group(2)
        time.sleep(0.3)
    raise AssertionError("no 'SHARiT script runner:' line in %s" % out)


def test_the_gate_reads_the_bench_apps_own_profile_and_team(b):
    has_profile, allow, team = _facts_from_the_files()
    assert has_profile and allow, "the bench app's files: profile %r, get-task-allow %r" % (
        has_profile, allow)
    assert team == "Y5N465VUQG", "the bench app is signed by team %r" % team
    state, why = _launch_line(b)
    assert state == "on", "the runner is %s on our signed bench app: %s" % (state, why)
    assert "Y5N465VUQG" in why and "get-task-allow" in why, why
    # The runner runs (b.py goes through it): 2 + 3 inside the app.
    assert b.py("result = 2 + 3") == 5

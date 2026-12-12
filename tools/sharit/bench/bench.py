# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The Mac test bench's driver (SHARiT_TOUCH_PLAN.md, R1, R5, R6).

Runs on the Mac, outside the app, and talks to the bench app (SHARiT built for this Mac, see
~/Developer/sharit_bench/README.md) through files in its Documents folder:

- `py(code)` runs Python inside the app and returns what the code put in `result`;
- `views()` lists every native view on screen, `find()` / `one()` pick some by what they say;
- `tap()`, `drag()`, `long_press()`, `pinch()`... send real touches (UIKit hit-tests them, as a
  finger's);
- `shot(name)` saves the app's picture of its window.

A test taps what a person would tap, then reads from Blender what changed. Nothing in a test
calls a control's code directly.
"""

import collections
import glob
import json
import math
import os
import re
import subprocess
import time

BENCH_DIR = os.path.expanduser("~/Developer/sharit_bench")
# Which bench copy (SHARIT_BENCH_N, set by bench_test.sh): the first is SHARiT's own bundle; the
# extra ones have their own app identifier, container and process name, so several sessions can
# test at the same time.
_N = os.environ.get("SHARIT_BENCH_N", "1")
_SUFFIX = "" if _N == "1" else _N
APP = os.path.join(BENCH_DIR, "SHARiT-bench%s.app" % _SUFFIX)
BUNDLE_ID = "com.y5n465vuqg.blender" + (".bench" + _N if _SUFFIX else "")
# (macOS runs a wrapped iPad app from a private copy of its path, ".../d/Wrapper/...".)
PROCESS_MATCH = "/d/Wrapper/Blender%s.app/Blender" % _SUFFIX
# The user's iPad: iPad Pro 13-inch (M5), landscape, in points.
IPAD_POINTS = (1376, 1032)
# Whose build this is ("" for the master's, else the worker's name; from SHARIT_BENCH_BUILD, set
# by bench_test.sh), and where a failed test leaves its evidence: the master's in `results/`, a
# worker's in `results/<who>/`, so two sessions' runs of the same test do not write over each
# other's (seen 12-02: a failure folder nobody could place).
WHO = os.path.basename(os.environ.get("SHARIT_BENCH_BUILD", "")).replace("build_ios_bench", "").strip("_")
RESULTS_DIR = os.path.join(BENCH_DIR, "results", WHO) if WHO else os.path.join(BENCH_DIR, "results")
# The app's own stdout and stderr, per bench copy (`open --stdout/--stderr`), the last launch's and
# the one before it (`.prev`): what a CRASH keeps (12-04: two quits with no crash report and
# nothing kept).
APP_OUTPUT = os.path.join(BENCH_DIR, "results", "_app", "copy" + _N)
# The last requests the bench sent the app (time, file, start of its text): what a CRASH keeps.
_SENT = collections.deque(maxlen=24)



# Kit controls that keep a touch that began on them (`SKTouchClaiming`): a panel does not scroll
# for a drag that starts on one.
CLAIMING_CLASSES = ("SKColorWheel", "SKColorSquare", "SKColorStrip", "SKGrip")

class BenchError(Exception):
    """The bench could not do what was asked (not a fault in SHARiT)."""


class AppCrashed(Exception):
    """The app went away while it was being driven."""


class ScriptError(Exception):
    """Python run inside the app raised."""


class View(dict):
    """One native view from the view list."""

    @property
    def cls(self):
        return self["c"]

    @property
    def text(self):
        return self.get("t") or self.get("l") or ""

    @property
    def frame(self):
        return tuple(self["f"])

    @property
    def visible(self):
        return tuple(self["vis"])

    @property
    def center(self):
        x, y, w, h = self["vis"]
        return (x + w / 2.0, y + h / 2.0)

    @property
    def shown_fully(self):
        """Nothing of it is cut off by a view it sits in."""
        fx, fy, fw, fh = self["f"]
        vx, vy, vw, vh = self["vis"]
        return fw > 0 and fh > 0 and abs(fw - vw) < 0.6 and abs(fh - vh) < 0.6

    @property
    def reachable(self):
        """A touch at the middle of what shows reaches it."""
        return bool(self.get("hit"))

    def __repr__(self):
        return "<%s %r at %s>" % (self["c"], self.text, [round(v) for v in self["f"]])


class Bench:
    def __init__(self):
        self.docs = self._find_documents()
        self.run = os.path.join(self.docs, "run")
        os.makedirs(self.run, exist_ok=True)
        self._n = 0
        self._tag = "b%d" % os.getpid()
        self._views = None
        self.screen = (0.0, 0.0, 0.0, 0.0)
        self.scale = 2.0

    # ------------------------------------------------------------------ the app

    @staticmethod
    def _find_documents():
        import plistlib
        for d in glob.glob(os.path.expanduser("~/Library/Containers/*/Data/Documents")):
            meta = os.path.join(os.path.dirname(os.path.dirname(d)),
                                ".com.apple.containermanagerd.metadata.plist")
            try:
                with open(meta, "rb") as f:
                    if plistlib.load(f).get("MCMMetadataIdentifier") == BUNDLE_ID:
                        return d
            except (OSError, ValueError):
                continue
        raise BenchError("no container for %s: launch that bench copy once (make_bench.sh)"
                         % BUNDLE_ID)

    @staticmethod
    def alive():
        return subprocess.run(["pgrep", "-f", PROCESS_MATCH], capture_output=True).returncode == 0

    def recovery_dir(self):
        """Where the app keeps the copy it offers after closing with unsaved changes."""
        found = glob.glob(os.path.join(os.path.dirname(self.docs), "Library",
                                       "Application Support", "Blender", "*", "config"))
        return os.path.join(found[0], "recovery")

    LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                  "LaunchServices.framework/Support/lsregister")

    @staticmethod
    def _stale_mounts(mount_text, app=None):
        """The mount points of translocation mounts of `app`'s Wrapper (default: this copy's) in
        `mount`'s output: lines "<app>/Wrapper on <mount point> (nullfs, ...)"."""
        prefix = os.path.join(app or APP, "Wrapper") + " on "
        return [l[len(prefix):].rsplit(" (", 1)[0] for l in mount_text.splitlines()
                if l.startswith(prefix)]

    @staticmethod
    def _clear_plan(mount_points, app_running, open_files):
        """What to do about mounts still there after the wait: ("launch", []) with none;
        ("clear", mount points) when the copy isn't running and nothing has a file open on them
        (a mount lsd failed to remove: 12-06, errno 16 at the app's death); ("stop", why) when
        the copy runs or something holds them (they are someone's, not left over)."""
        if not mount_points:
            return "launch", []
        if app_running:
            return "stop", "the copy is running (%s)" % app_running
        if open_files:
            return "stop", "files are open on it: %s" % open_files
        return "clear", list(mount_points)

    # How long the copy must stay settled (no translocation mount, not running) before a launch:
    # lsd's removal of the last mount runs on past the mount's going (see below).
    SETTLE = 2.0

    @classmethod
    def _settle_step(cls, clear, gone_at, now):
        """One look of the launch's wait. `clear`: the copy has no mount and isn't running;
        `gone_at`: since when it has been clear (None: it wasn't). Returns the new `gone_at` and
        whether it has been clear for SETTLE seconds."""
        if not clear:
            return None, False
        gone_at = now if gone_at is None else gone_at
        return gone_at, now - gone_at >= cls.SETTLE

    @classmethod
    def _wait_translocation_gone(cls, timeout=10.0):
        """macOS runs a wrapped iPad app from a translocation mount of its Wrapper (lsd's
        `SecTranslocateCreateGeneric`, one per app path) and removes it after the app quits. A
        launch in that moment (12-06 09:24: 58 ms after the last instance quit) takes the mount
        while lsd removes it; lsd finds it busy (errno 16), leaves it for good, and every later
        launch of that copy brings macOS's modal "the developer did not intend for it to run on
        this Mac" in front of whoever uses the Mac. So: wait until the copy's mount is gone. If
        it stays and is only a leftover (the copy isn't running, no file is open on it), clear
        it as the master did by hand (12-06): `diskutil unmount` (the user's own mount: no root;
        `umount` is refused), `lsregister -u` its translocated app, `lsregister -f` the copy's
        real app. Stop rather than launch into a mount that is still there.

        The mount going is not the end of lsd's work: a launch within ms of lsd's "removed
        mountpoint" (12-06 19:41 and 23:04, 12-07 06:14; 1-2 ms each) fails to translocate
        (ENOENT), and the launch's retry leaves a mount whose app is missing ("expected app not
        inside mountpoint") that the kernel holds busy for good: no process, no open file, and
        `diskutil` fails; only root's `umount -f` clears it. Half of all relaunches came within
        0.25 s of the removal (251 of 497, 12-06 to 12-07). So the launch waits until the copy has
        been settled (no mount, not running) for SETTLE seconds, not only until the mount is
        gone."""
        end = time.time() + timeout
        gone_at = None
        while True:
            mounts = cls._stale_mounts(
                subprocess.run(["/sbin/mount"], capture_output=True, text=True).stdout)
            running = subprocess.run(["pgrep", "-f", PROCESS_MATCH], capture_output=True,
                                     text=True).stdout.split()
            now = time.time()
            gone_at, settled = cls._settle_step(not mounts and not running, gone_at, now)
            if settled or (mounts and now > end):
                break
            if not mounts and now > end + cls.SETTLE:
                break
            time.sleep(0.1)
        held = []
        for point in mounts:
            held += subprocess.run(["lsof", "-nP", "+f", "--", point], capture_output=True,
                                   text=True, timeout=30).stdout.splitlines()[1:]
        action, what = cls._clear_plan(mounts, " ".join(running), "; ".join(held[:3]))
        if action == "launch":
            return
        if action == "clear":
            wrapper = os.path.join(APP, "Wrapper")
            wrapped = [n for n in os.listdir(wrapper) if n.endswith(".app")]
            left = list(what)
            # Up to three tries, 2 s apart (12-06: a mount that was busy for a moment, the last
            # instance's exit or lsd's own clean-up, was free by the next test's launch), the
            # copy and the files open on it asked again before each.
            for attempt in range(3):
                if attempt:
                    time.sleep(2.0)
                    running = subprocess.run(["pgrep", "-f", PROCESS_MATCH], capture_output=True,
                                             text=True).stdout.split()
                    held = []
                    for point in left:
                        held += subprocess.run(["lsof", "-nP", "+f", "--", point],
                                               capture_output=True, text=True,
                                               timeout=30).stdout.splitlines()[1:]
                    again, why = cls._clear_plan(left, " ".join(running), "; ".join(held[:3]))
                    if again != "clear":
                        what = why
                        break
                for point in left:
                    print("bench: clearing a leftover translocation mount of %s: %s (try %d)" % (
                        APP, point, attempt + 1))
                    subprocess.run(["/usr/sbin/diskutil", "unmount", point], capture_output=True)
                    for name in wrapped:
                        subprocess.run([cls.LSREGISTER, "-u",
                                        os.path.join(point, "d", "Wrapper", name)],
                                       capture_output=True)
                left = cls._stale_mounts(
                    subprocess.run(["/sbin/mount"], capture_output=True, text=True).stdout)
                if not left:
                    subprocess.run([cls.LSREGISTER, "-f", APP], capture_output=True)
                    return
            else:
                what = "diskutil could not unmount %s in three tries" % left[0]
        raise BenchError("a translocation mount of %s is still there (%s); launching into it "
                         "brings macOS's 'did not intend to run on this Mac' alert. Clear it with "
                         "`diskutil unmount <mount point>`, then `lsregister -u` its translocated "
                         "app and `lsregister -f` the copy's app." % (APP, what))

    def launch(self, timeout=120.0, keep_recovery=False, env=None):
        """Starts the app if it is not running, and waits until it answers. `env`: environment
        variables for this launch (e.g. {"MallocScribble": "1"}: freed memory is overwritten, so
        a use of it crashes at once). With no `env`, `SHARIT_BENCH_APP_ENV` gives one for every
        launch of a run (e.g. "MallocScribble=1": the whole run with freed memory overwritten)."""
        if env is None:
            env = dict(kv.split("=", 1) for kv in os.environ.get("SHARIT_BENCH_APP_ENV", "").split()
                       if "=" in kv)
        if not self.alive():
            for name in ("sharit_touch_request", "sharit_views_request"):
                self._remove(os.path.join(self.docs, name))
            for old in glob.glob(os.path.join(self.run, "*.py")):
                self._remove(old)
            # A crash or a kill with unsaved changes leaves a recovery copy, and the next launch
            # (anyone's: the bench is shared) then opens "Recover Unsaved Work?" over the app.
            # The bench holds only test files: the copy goes.
            recovery = os.path.join(os.path.dirname(self.docs), "Library", "Application Support",
                                    "Blender", "*", "config", "recovery", "*")
            os.makedirs(self.run, exist_ok=True)
            for old in ([] if keep_recovery else glob.glob(recovery)):
                self._remove(old)
            self._wait_translocation_gone()
            # macOS now and then refuses one launch (`open` error -600, a busy Mac). That is the
            # Mac, not SHARiT, and it must not end a whole run (two were lost to it, 12-02 and
            # 12-03): tried again once, and then a BenchError, which costs one test.
            os.makedirs(APP_OUTPUT, exist_ok=True)
            for stream in ("stdout", "stderr"):
                now = os.path.join(APP_OUTPUT, stream + ".log")
                if os.path.exists(now):
                    os.replace(now, now + ".prev")
            command = (["open"] + [x for k, v in (env or {}).items() for x in ("--env", "%s=%s" % (k, v))]
                       + ["--stdout", os.path.join(APP_OUTPUT, "stdout.log"),
                          "--stderr", os.path.join(APP_OUTPUT, "stderr.log")]
                       + [APP])
            self.pid = None
            self.launched_at = time.time()
            for attempt in (1, 2):
                opened = subprocess.run(command, capture_output=True, text=True)
                if opened.returncode == 0:
                    break
                if attempt == 2:
                    raise BenchError("macOS did not launch the bench app (`open` exit %d: %s)" % (
                        opened.returncode, (opened.stderr or "").strip()[:200]))
                time.sleep(3.0)
                # A refused launch may have been a failed translocation (12-07 06:14:57): the
                # retry 3 s later met the half-made mount. Wait for the copy to settle again.
                self._wait_translocation_gone()
        end = time.time() + timeout
        while time.time() < end:
            if self.alive():
                try:
                    if self.py("result = 1", timeout=8.0) == 1:
                        break
                except (BenchError, AppCrashed):
                    pass
            time.sleep(0.5)
        else:
            raise BenchError("the bench app did not start answering in %d s" % timeout)
        if getattr(self, "pid", None) is None:
            pids = subprocess.run(["pgrep", "-f", PROCESS_MATCH], capture_output=True,
                                  text=True).stdout.split()
            self.pid = int(pids[0]) if pids else None
            if getattr(self, "launched_at", None) is None:
                self.launched_at = time.time()
        self.place_window()
        self.size_window(*IPAD_POINTS)

    # Where each bench copy's Mac window sits (top left, in Mac points). Copies that test at the
    # same time must not cover each other wholly: a wholly covered window puts its scene in the
    # background and voids the test (12-04: all copies at one place voided tests in parallel runs).
    # Each copy keeps a strip no other copy covers, whatever the window order.
    _ORIGINS = {"1": (440, 150), "2": (230, 90), "3": (20, 30)}

    def _origin(self):
        return self._ORIGINS.get(_N, (20, 30))

    def place_window(self):
        """Moves the app's Mac window to this copy's place, keeping its size."""
        mac_w, mac_h, _, _ = self.py(self._OBJC + "result = _sizes()")
        x, y = self._origin()
        self.py(self._OBJC + (
            "_p = _msg(_msg(_objc.objc_getClass(b'UIWindowSceneGeometryPreferencesMac'), b'alloc'),\n"
            "          b'initWithSystemFrame:', _Rect(%f, %f, %f, %f), argtypes=(_Rect,))\n"
            "_msg(_scene, b'requestGeometryUpdateWithPreferences:errorHandler:', _p, None,\n"
            "     restype=None, argtypes=(ctypes.c_void_p, ctypes.c_void_p))\n"
            % (x, y, mac_w, mac_h)))
        time.sleep(0.5)

    _OBJC = r"""
import ctypes
_objc = ctypes.CDLL('/usr/lib/libobjc.A.dylib')
_objc.objc_getClass.restype = ctypes.c_void_p; _objc.objc_getClass.argtypes = [ctypes.c_char_p]
_objc.sel_registerName.restype = ctypes.c_void_p; _objc.sel_registerName.argtypes = [ctypes.c_char_p]
def _msg(obj, sel, *args, restype=ctypes.c_void_p, argtypes=()):
    f = ctypes.cast(_objc.objc_msgSend, ctypes.CFUNCTYPE(restype, ctypes.c_void_p, ctypes.c_void_p, *argtypes))
    return f(obj, _objc.sel_registerName(sel), *args)
class _Rect(ctypes.Structure):
    _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double), ('w', ctypes.c_double), ('h', ctypes.c_double)]
_app = _msg(_objc.objc_getClass(b'UIApplication'), b'sharedApplication')
_scene = _msg(_msg(_msg(_app, b'connectedScenes'), b'allObjects'), b'objectAtIndex:', 0, argtypes=(ctypes.c_ulong,))
def _sizes():
    fr = _msg(_msg(_scene, b'effectiveGeometry'), b'systemFrame', restype=_Rect)
    bd = _msg(_msg(_scene, b'coordinateSpace'), b'bounds', restype=_Rect)
    return [fr.w, fr.h, bd.w, bd.h]
"""

    def in_background(self):
        """True when the app is a background app: on the Mac its window is out of sight (covered
        by another window, another desktop, hidden), its Metal view pauses and UIKit holds back
        presentations (a panel does not open). A test failing so failed for the Mac, not SHARiT.
        The app's state (UIApplicationStateBackground, 2) or a window's scene's
        (UISceneActivationStateBackground, 2): a window on another macOS desktop leaves the app
        active (0) while its scene is in the background (the master's bench, 11-30). None when the
        app couldn't be asked (unknown)."""
        try:
            return self.py(self._OBJC + (
                "_set = _msg(_msg(_app, b'connectedScenes'), b'allObjects')\n"
                "_scenes = [_msg(_set, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))\n"
                "           for i in range(_msg(_set, b'count', restype=ctypes.c_ulong))]\n"
                "result = int(_msg(_app, b'applicationState', restype=ctypes.c_long)) == 2 or "
                "any(int(_msg(s, b'activationState', restype=ctypes.c_long)) == 2 for s in _scenes)"),
                timeout=10.0) is True
        except Exception:
            # -=S=- (12-06): unknown, not "no" (a read that failed was taken for an app in front,
            # so a failure in the background read as a real FAIL); falsy for callers that ask
            # yes or no.
            return None

    @staticmethod
    def screen_locked():
        """True while the Mac's screen is locked (the console session's `CGSSessionScreenIsLocked`,
        absent when unlocked): every app's scenes are in the background then, UIKit holds back
        sheets and a text field takes no caret move (12-05: a run in a locked stretch failed or
        voided test after test)."""
        try:
            out = subprocess.run(["ioreg", "-d1", "-w0", "-k", "IOConsoleUsers"],
                                 capture_output=True, text=True, timeout=5.0).stdout
        except (OSError, subprocess.SubprocessError):
            return False
        return '"CGSSessionScreenIsLocked"=Yes' in out

    def size_window(self, width, height):
        """Sizes the app's window so the app sees `width` x `height` points (the Mac shows an
        iPad app scaled down, with a title bar, so the Mac window's own size is worked out from
        what the app reports)."""
        sizes = self.py(self._OBJC + "result = _sizes()")
        for _ in range(6):
            mac_w, mac_h, app_w, app_h = sizes
            if abs(app_w - width) <= 1.0 and abs(app_h - height) <= 1.0:
                self._views = None
                return
            # The Mac shows the app at a fixed scale (0.77) under a title bar; work from the
            # difference, so a window that is already close is not thrown by rounding.
            scale = 0.77 if abs(mac_w / app_w - 0.77) < 0.02 else mac_w / app_w
            bar = round(mac_h - app_h * scale)
            self.py(self._OBJC + (
                "_p = _msg(_msg(_objc.objc_getClass(b'UIWindowSceneGeometryPreferencesMac'), b'alloc'),\n"
                "          b'initWithSystemFrame:', _Rect(%f, %f, %f, %f), argtypes=(_Rect,))\n"
                "_msg(_scene, b'requestGeometryUpdateWithPreferences:errorHandler:', _p, None,\n"
                "     restype=None, argtypes=(ctypes.c_void_p, ctypes.c_void_p))\n"
                % (self._origin() + (mac_w + (width - app_w) * scale,
                                     mac_h + (height - app_h) * scale))))
            # (The Mac may be busy building: give the window time to follow.)
            end = time.time() + 10.0
            while time.time() < end:
                time.sleep(0.5)
                now = self.py(self._OBJC + "result = _sizes()")
                if now != sizes:
                    break
            time.sleep(0.5)
            sizes = self.py(self._OBJC + "result = _sizes()")
        raise BenchError("the window could not be sized to %d x %d (it is %d x %d)" %
                         (width, height, sizes[2], sizes[3]))

    def quit(self):
        subprocess.run(["pkill", "-f", PROCESS_MATCH])
        end = time.time() + 10
        while self.alive() and time.time() < end:
            time.sleep(0.2)

    def _check_alive(self):
        if not self.alive():
            raise AppCrashed("the bench app is not running (crashed or quit)")

    @staticmethod
    def _remove(path):
        try:
            os.remove(path)
        except FileNotFoundError:
            pass

    def _token(self):
        self._n += 1
        return "%s_%04d" % (self._tag, self._n)

    def crash_evidence(self, out):
        """After the app went away: what is known of its end, kept in `out`.
        - `requests.txt`: the last requests the bench sent (oldest first).
        - `stdout.txt`, `stderr.txt`: the tail of the app's own output.
        - `system_log.txt`: the unified log for the app's process since its launch (its own
          os_log/NSLog lines), and what runningboard and launchd said of that process: how it
          ended (an exit status, a signal, a termination by the system).
        - `reports.txt`: diagnostic reports written since the launch, any process (copied in).
        Returns a one-line summary (the end as the system reported it, when found)."""
        os.makedirs(out, exist_ok=True)
        with open(os.path.join(out, "requests.txt"), "w") as f:
            for when, name, text in _SENT:
                f.write("%s  %s\n    %s\n" % (when, name, text.replace("\n", "\n    ")))
        for stream in ("stdout", "stderr"):
            try:
                with open(os.path.join(APP_OUTPUT, stream + ".log"), errors="replace") as f:
                    lines = f.readlines()[-300:]
                with open(os.path.join(out, stream + ".txt"), "w") as f:
                    f.writelines(lines)
            except OSError:
                pass
        pid = getattr(self, "pid", None)
        since = max(getattr(self, "launched_at", None) or time.time() - 600, time.time() - 1800)
        start = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(since - 2))
        summary = "pid %s, no end found in the system log" % pid
        if pid:
            predicate = ('processID == %d OR ((process == "runningboardd" OR process == "launchd" '
                         'OR process == "kernel" OR process == "UIKitSystem") '
                         'AND eventMessage CONTAINS "%d")' % (pid, pid))
            # (The system log takes a moment to have the end: read again until it does, 12-04.)
            for attempt in range(4):
                try:
                    shown = subprocess.run(["log", "show", "--style", "compact", "--info",
                                            "--start", start, "--predicate", predicate],
                                           capture_output=True, text=True, timeout=120).stdout
                except Exception as e:
                    shown = "log show failed: %s\n" % e
                if "Process exited:" in shown or "termination reported" in shown:
                    break
                time.sleep(2.0)
            lines = shown.splitlines()
            with open(os.path.join(out, "system_log.txt"), "w") as f:
                f.write("\n".join(lines[-2000:]) + "\n")
            # How it ended, most telling first (12-04, measured: `os._exit(3)` gives runningboard's
            # "termination reported by launchd (0, 0, 768)", a wait status: exit 3; `kill -9`
            # gives "(2, 9, 9)"; FrontBoard's "Process exited: <RBSProcessExitContext| voluntary>"
            # and the reason it was flagged for exit come with either).
            mine = [l for l in lines if "SafariPlatformSupport" not in l]
            found = []
            for key in ("termination reported by launchd", "Process exited:",
                        "pending exit for reason", "jetsam", "signal"):
                hits = [l for l in mine if key in l]
                if hits:
                    found.append(hits[-1].split("] ", 2)[-1].strip()[:200])
            if found:
                summary = "pid %d: %s" % (pid, " | ".join(found[:3]))
        try:
            with open(os.path.join(APP_OUTPUT, "stdout.log"), errors="replace") as f:
                tail = f.read()[-4000:]
            if "Blender quit" in tail:
                summary += " | stdout says \"Blender quit\" (Blender's own WM_exit)"
        except OSError:
            pass
        # Blender's own crash log (`crashlog_file_generate`: `<temp>/blender.crash.txt`, or
        # `<file name>.crash.txt`), written by its signal handler: the backtrace. macOS's own
        # report may be missing (12-04: ReportCrash failed on the bench app's corpse, "proc_name
        # <error>", and wrote no .ips).
        crash_logs = [c for c in glob.glob(os.path.join(os.path.dirname(self.docs), "tmp", "**",
                                                        "*.crash.txt"), recursive=True)
                      if os.path.getmtime(c) >= since - 2]
        for c in crash_logs:
            try:
                with open(c, "rb") as src, open(os.path.join(out, os.path.basename(c)), "wb") as dst:
                    dst.write(src.read())
            except OSError:
                pass
        if crash_logs:
            summary += " | Blender's crash log: %s" % ", ".join(os.path.basename(c) for c in crash_logs)
        reports = [r for r in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*"))
                   if os.path.isfile(r) and os.path.getmtime(r) >= since - 2]
        with open(os.path.join(out, "reports.txt"), "w") as f:
            f.write("\n".join(reports) + ("\n" if reports else "none since the launch\n"))
        for r in reports:
            try:
                with open(r, "rb") as src, open(os.path.join(out, os.path.basename(r)), "wb") as dst:
                    dst.write(src.read())
            except OSError:
                pass
        if reports:
            summary += "; %d diagnostic report(s)" % len(reports)
        return summary

    @staticmethod
    def _sent(name, text):
        _SENT.append((time.strftime("%H:%M:%S", time.localtime()) + ".%03d" % (time.time() % 1 * 1000),
                      name, text[:600]))

    @staticmethod
    def _write(path, text):
        if not path.endswith(".py"):
            # (`py` records its own: the test's code, not the wrapper around it.)
            Bench._sent(os.path.basename(path), text)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, path)

    def _wait_file(self, path, timeout, what):
        end = time.time() + timeout
        while time.time() < end:
            if os.path.exists(path):
                return
            time.sleep(0.01)
            if int((end - time.time()) * 100) % 50 == 0:
                self._check_alive()
        self._check_alive()
        raise BenchError("no answer in %.0f s: %s" % (timeout, what))

    # ------------------------------------------------------------------ Python in the app

    def py(self, code, timeout=30.0, window=True):
        """Runs `code` inside the app (bpy is imported). Returns the value the code leaves in
        `result` (it must be something JSON can hold). The code runs with the main window as the
        context's window (between events Blender's context has none); `window=False` for code
        that loads a file."""
        token = self._token()
        out = os.path.join(self.run, token + ".json")
        run = ("    exec(compile(%r, 'bench', 'exec'), _ns)\n" if not window else
               "    _win = bpy.context.window or bpy.context.window_manager.windows[0]\n"
               # (The SHARiT style shows the 3D view on a full-screen screen, a temporary one,
               # which an override may not name: the window alone gives the same screen.)
               "    _over = {'window': _win} if (_win.screen.is_temporary or _win.screen.show_fullscreen) else\\\n"
               "            {'window': _win, 'screen': _win.screen}\n"
               "    with bpy.context.temp_override(**_over):\n"
               "        exec(compile(%r, 'bench', 'exec'), _ns)\n")
        script = (
            "import json, os, traceback\n"
            "import bpy\n"
            "_ns = {'bpy': bpy, 'result': None}\n"
            "try:\n"
            + run +
            "    _res = {'ok': True, 'result': _ns.get('result')}\n"
            "    _text = json.dumps(_res)\n"
            "except BaseException:\n"
            "    _text = json.dumps({'ok': False, 'error': traceback.format_exc()})\n"
            "_out = os.path.expanduser('~/Documents/run/%s.json')\n"
            "open(_out + '.tmp', 'w').write(_text)\n"
            "os.replace(_out + '.tmp', _out)\n"
        ) % (code, token)
        self._sent("python " + token, code)
        self._write(os.path.join(self.run, token + ".py"), script)
        self._wait_file(out, timeout, "python in the app")
        with open(out) as f:
            answer = json.load(f)
        for path in (out, os.path.join(self.run, token + ".log"),
                     os.path.join(self.run, "done", token + ".py")):
            self._remove(path)
        if not answer["ok"]:
            raise ScriptError(answer["error"])
        return answer["result"]

    # ------------------------------------------------------------------ the view list

    def views(self, refresh=True, timeout=10.0):
        if self._views is not None and not refresh:
            return self._views
        token = self._token()
        out = os.path.join(self.run, "sharit_views.json")
        self._remove(out)
        self._write(os.path.join(self.docs, "sharit_views_request"), token)
        end = time.time() + timeout
        while True:
            self._wait_file(out, max(0.1, end - time.time()), "the view list")
            try:
                with open(out) as f:
                    data = json.load(f)
            except (ValueError, FileNotFoundError):
                data = None
            if data and data.get("token") == token:
                break
            if time.time() > end:
                raise BenchError("the view list did not come")
            time.sleep(0.01)
        self.screen = tuple(data["screen"])
        self.scale = data["scale"]
        self.windows = data["windows"]
        self._views = [View(v) for v in data["views"]]
        return self._views

    def find(self, text=None, cls=None, ident=None, contains=None, inside=None, shown=True,
             refresh=True):
        """Views by what they say. `text`: the exact text or accessibility label; `contains`: part
        of it; `cls`: the class name ("SK*": every class that starts so); `ident`: the accessibility identifier;
        `inside`: only views within this view; `shown`: only views with a visible part."""
        views = self.views(refresh=refresh)
        at = None if inside is None else self._now(inside, views)
        out = []
        for v in views:
            if shown and (v["vis"][2] <= 0 or v["vis"][3] <= 0):
                continue
            if text is not None and v.get("t") != text and v.get("l") != text:
                continue
            if contains is not None and contains not in (v.get("t") or "") and \
                    contains not in (v.get("l") or ""):
                continue
            if cls is not None and (v["c"] != cls if not cls.endswith("*") else
                                    not v["c"].startswith(cls[:-1])):
                continue
            if ident is not None and v.get("id") != ident:
                continue
            if inside is not None and not self._under(v, at, views):
                continue
            out.append(v)
        return out

    @staticmethod
    def _now(view, views):
        """Where `view` is in `views`, a dump that may be newer than the one it was found in. A
        view is known by its address ("a"), not its place in the list ("i"): a view added or
        taken away before it moves every place after it (the rail's Brush card opening moved the
        Objects card, and `inside=` the card held from before found nothing, 12-03). An address
        that is gone, or that now holds a view of another class (UIKit reused the freed memory),
        is a view no longer there: an error, never a match."""
        for w in views:
            if w["a"] == view["a"]:
                if w["c"] != view["c"]:
                    raise AssertionError("%r is gone: its address now holds a %s" % (view, w["c"]))
                return w["i"]
        raise AssertionError("%r is gone: it is not on the screen any more" % (view,))

    @staticmethod
    def _under(v, at, views):
        p = v["p"]
        while p >= 0:
            if p == at:
                return True
            p = views[p]["p"]
        return False

    @classmethod
    def _is_inside(cls, v, ancestor, views):
        """Whether `v` (of `views`) is within `ancestor`, which may come from an older dump."""
        return cls._under(v, cls._now(ancestor, views), views)

    def one(self, **how):
        """The one view that fits (the test fails when there is none, or more than one)."""
        found = self.find(**how)
        if len(found) != 1:
            raise AssertionError("expected one view for %r, found %d: %r" % (how, len(found), found[:6]))
        return found[0]

    def first(self, **how):
        found = self.find(**how)
        if not found:
            raise AssertionError("no view for %r" % (how,))
        return found[0]

    def dock_tabs(self, **how):
        """The tabs of the dock's tab rail (Properties' tabs) that fit `how`, as shown now: none
        while the dock is closed. Only the dock's own rail (`SKTabRail`), never the 3D view's
        sidebar's tab strip of the same kind (`view3d-sidebar.tabs`), which a search for
        `SKTabButton` alone also finds. (interface, 12-09)"""
        rails = [v for v in self.find(cls="SKTabRail", shown=False)
                 if v.get("id") != "view3d-sidebar.tabs"]
        if not rails:
            return []
        return self.find(cls="SKTabButton", inside=rails[0], **how)

    def wait_for(self, timeout=5.0, **how):
        """Waits until a view fits, and returns the first."""
        end = time.time() + timeout
        while True:
            found = self.find(**how)
            if found:
                return found[0]
            if time.time() > end:
                raise AssertionError("no view for %r after %.1f s" % (how, timeout))
            time.sleep(0.1)

    def wait_at_rest(self, timeout=5.0, **how):
        """Waits until a view fits and has stopped moving (a popover opens with an animation: a
        tap goes where the view is, so it waits for it to arrive), and returns the first."""
        end = time.time() + timeout
        last = None
        while True:
            found = self.find(**how)
            if found and last is not None and found[0]["f"] == last:
                return found[0]
            last = found[0]["f"] if found else None
            if time.time() > end:
                raise AssertionError("no view at rest for %r after %.1f s" % (how, timeout))
            time.sleep(0.12)

    def wait_gone(self, timeout=5.0, **how):
        end = time.time() + timeout
        while self.find(**how):
            if time.time() > end:
                raise AssertionError("still shown after %.1f s: %r" % (timeout, how))
            time.sleep(0.1)

    def wait_until(self, check, timeout=5.0, what="the condition"):
        """Waits until `check()` is true (a value in Blender follows a touch a moment later)."""
        end = time.time() + timeout
        while True:
            value = check()
            if value:
                return value
            if time.time() > end:
                raise AssertionError("%s did not come true in %.1f s" % (what, timeout))
            time.sleep(0.1)

    # ------------------------------------------------------------------ touches

    @staticmethod
    def _point(where):
        if isinstance(where, View):
            if not where.reachable:
                raise AssertionError("a touch cannot reach %r (covered or cut off)" % (where,))
            return where.center
        return (float(where[0]), float(where[1]))

    def touch(self, samples, timeout=None):
        """Sends a touch script: (ms, finger, phase, x, y) with phase 'b', 'm', 'e' or 'c'; a
        sixth value, a pressure from 0 to 1, makes it the Apple Pencil's touch. Returns the class
        of the first view touched."""
        token = self._token()
        lines = ["id " + token]
        lines += [("%d %d %s %.2f %.2f" % tuple(s[:5])) + (" %.3f" % s[5] if len(s) > 5 else "")
                  for s in samples]
        out = os.path.join(self.run, "sharit_touch.txt")
        self._remove(out)
        self._write(os.path.join(self.docs, "sharit_touch_request"), "\n".join(lines) + "\n")
        length = max(s[0] for s in samples) / 1000.0
        end = time.time() + (timeout or (length * 3 + 10.0))
        while True:
            self._wait_file(out, max(0.1, end - time.time()), "the touch script")
            try:
                with open(out) as f:
                    words = f.read().split(None, 2)
            except FileNotFoundError:
                words = []
            if len(words) >= 2 and words[1] == token:
                break
            if time.time() > end:
                raise BenchError("the touch script did not finish")
            time.sleep(0.01)
        self._views = None
        if words[0] != "done":
            raise BenchError("touch script: " + " ".join(words[2:]))
        self._check_alive()
        # (`lifted=1`: UIKit's drag took the touch over, its lift; the script ended there.)
        self.last_lifted = "lifted=1" in words[2].split()
        hit = [w for w in words[2].split() if w.startswith("hit=")]
        return hit[0][4:] if hit else ""

    def tap(self, where, hold_ms=70, settle=0.25):
        x, y = self._point(where)
        hit = self.touch([(0, 1, "b", x, y), (hold_ms, 1, "e", x, y)])
        time.sleep(settle)
        return hit

    def double_tap(self, where, settle=0.25):
        x, y = self._point(where)
        hit = self.touch([(0, 1, "b", x, y), (60, 1, "e", x, y),
                          (180, 1, "b", x, y), (240, 1, "e", x, y)])
        time.sleep(settle)
        return hit

    def long_press(self, where, ms=800, settle=0.25):
        x, y = self._point(where)
        hit = self.touch([(0, 1, "b", x, y), (ms, 1, "e", x, y)])
        time.sleep(settle)
        return hit

    @staticmethod
    def _line(p0, p1, ms, start_ms, finger, hold_ms):
        steps = max(6, int(ms / 16))
        out = [(start_ms, finger, "b", p0[0], p0[1])]
        for i in range(1, steps + 1):
            t = i / steps
            out.append((start_ms + hold_ms + int(ms * t), finger, "m",
                        p0[0] + (p1[0] - p0[0]) * t, p0[1] + (p1[1] - p0[1]) * t))
        return out

    def drag(self, start, end, ms=400, hold_ms=0, end_hold_ms=120, settle=0.3):
        """One finger from `start` to `end`. `hold_ms`: resting on the start first (a long press
        that then drags)."""
        p0, p1 = self._point(start), self._point(end)
        samples = self._line(p0, p1, ms, 0, 1, hold_ms)
        # The finger rests before it lifts (samples at the same place, as a resting finger
        # gives): a list then stops where it was dragged to. With `end_hold_ms=0` the finger
        # lifts while moving: a flick, and the list coasts on.
        for t in range(16, end_hold_ms, 16):
            samples.append((hold_ms + ms + t, 1, "m", p1[0], p1[1]))
        samples.append((hold_ms + ms + max(end_hold_ms, 16), 1, "e", p1[0], p1[1]))
        hit = self.touch(samples)
        time.sleep(settle)
        return hit

    def path(self, points, ms=600, settle=0.3):
        """One finger along `points` at an even speed (a stroke)."""
        points = [self._point(p) for p in points]
        lengths = [math.dist(points[i], points[i + 1]) for i in range(len(points) - 1)]
        total = sum(lengths) or 1.0
        samples = [(0, 1, "b", points[0][0], points[0][1])]
        at = 0.0
        for i, length in enumerate(lengths):
            steps = max(2, int(ms * (length / total) / 16))
            for s in range(1, steps + 1):
                t = s / steps
                samples.append((int(ms * (at + length * t) / total), 1, "m",
                                points[i][0] + (points[i + 1][0] - points[i][0]) * t,
                                points[i][1] + (points[i + 1][1] - points[i][1]) * t))
            at += length
        samples.append((ms + 60, 1, "e", points[-1][0], points[-1][1]))
        hit = self.touch(samples)
        time.sleep(settle)
        return hit

    def pencil_path(self, points, ms=600, pressure=0.6, settle=0.3):
        """The Apple Pencil along `points` (a stroke: the Pencil sculpts and paints; fingers
        navigate)."""
        points = [self._point(p) for p in points]
        lengths = [math.dist(points[i], points[i + 1]) for i in range(len(points) - 1)]
        total = sum(lengths) or 1.0
        samples = [(0, 1, "b", points[0][0], points[0][1], pressure)]
        at = 0.0
        for i, length in enumerate(lengths):
            steps = max(2, int(ms * (length / total) / 16))
            for s in range(1, steps + 1):
                t = s / steps
                samples.append((int(ms * (at + length * t) / total), 1, "m",
                                points[i][0] + (points[i + 1][0] - points[i][0]) * t,
                                points[i][1] + (points[i + 1][1] - points[i][1]) * t, pressure))
            at += length
        samples.append((ms + 60, 1, "e", points[-1][0], points[-1][1], 0.0))
        hit = self.touch(samples)
        time.sleep(settle)
        return hit

    def _answered(self, request, answer, lines, what, timeout=10.0):
        """Writes a request of lines under a token and waits for the answer file's `done
        <token>`; returns the words after the token."""
        token = self._token()
        out = os.path.join(self.run, answer)
        self._remove(out)
        self._write(os.path.join(self.docs, request), "\n".join(["id " + token] + lines) + "\n")
        end = time.time() + timeout
        while True:
            self._wait_file(out, max(0.1, end - time.time()), what)
            try:
                with open(out) as f:
                    words = f.read().split()
            except FileNotFoundError:
                words = []
            if len(words) >= 2 and words[0] == "done" and words[1] == token:
                self._views = None
                self._check_alive()
                return words[2:]
            if time.time() > end:
                raise BenchError(what + " was not answered")
            time.sleep(0.01)

    def pencil_squeeze(self, where=None, phases=(0, 2), gap=0.15, settle=0.4):
        """The Apple Pencil's squeeze with the Pencil hovering at `where` (None: nowhere near
        the screen), as the window's Pencil delegate hears it: began (0), changed (1), ended
        (2), cancelled (3). Returns, per phase, whether the pie system took it."""
        taken = []
        for i, phase in enumerate(phases):
            if i:
                time.sleep(gap)
            line = "squeeze %d" % phase
            if where is not None:
                line += " %.2f %.2f" % self._point(where)
            taken += self._answered("sharit_pencil_request", "sharit_pencil.txt", [line],
                                    "the Pencil squeeze")
        time.sleep(settle)
        return [t == "1" for t in taken]

    def objects_drop(self, name, at, drop=True, settle=0.6):
        """The sculpt rail's Objects panel: its row `name` held at screen point `at` (after a lift
        made by touch), what the panel shows there, and with `drop` let go there. Returns what it
        showed: "line <row>", "line end", "into <folder>", "combine <object>", "none" or
        "nopanel". (A drag session after the lift follows the system's own touches only: this
        stands in for carrying the row.)"""
        x, y = self._point(at)
        words = self._answered("sharit_objects_drop_request", "sharit_objects_drop.txt",
                               ["%s %.2f %.2f %s" % ("drop" if drop else "show", x, y, name)],
                               "the Objects panel's drop")
        time.sleep(settle)
        return " ".join(words)

    def pencil_double_tap(self, settle=0.4):
        """The Apple Pencil's double tap on its side. Returns whether the pie system took it."""
        taken = self._answered("sharit_pencil_request", "sharit_pencil.txt", ["doubletap"],
                               "the Pencil double tap")
        time.sleep(settle)
        return taken == ["1"]

    def pencil_setting(self, how):
        """iPadOS's Pencil setting for squeeze and double tap, made up: "ignore", "act", or
        "system" (the system's own again)."""
        self._answered("sharit_pencil_request", "sharit_pencil.txt", ["setting " + how],
                       "the Pencil setting")

    GAMEPAD_BUTTONS = {"up": 1 << 0, "down": 1 << 1, "left": 1 << 2, "right": 1 << 3,
                       "a": 1 << 4, "b": 1 << 5, "x": 1 << 6, "y": 1 << 7, "l1": 1 << 8,
                       "r1": 1 << 9, "stick": 1 << 10, "right_stick": 1 << 11,
                       "select": 1 << 12, "start": 1 << 13, "home": 1 << 14}

    def gamepad(self, buttons=(), stick=(0.0, 0.0), l2=0.0, hold=0.25, settle=0.3,
                release=True, right_stick=(0.0, 0.0), r2=0.0):
        """A made-up game controller: `buttons` (names of GAMEPAD_BUTTONS) held, the left stick
        at `stick` (up and right positive), the L2 trigger at `l2`, for `hold` seconds; then
        everything let go (the controller stays connected) unless `release` is False.
        `gamepad_off()` takes the controller away."""
        bits = 0
        for name in buttons:
            bits |= self.GAMEPAD_BUTTONS[name]
        self._answered("sharit_gamepad_request", "sharit_gamepad.txt",
                       ["pad %d %.3f %.3f %.3f %.3f %.3f %.3f" % (
                           bits, stick[0], stick[1], right_stick[0], right_stick[1], l2, r2)],
                       "the controller")
        time.sleep(hold)
        if release:
            self._answered("sharit_gamepad_request", "sharit_gamepad.txt",
                           ["pad 0 0 0 0 0 0 0"], "the controller")
            time.sleep(settle)

    def gamepad_off(self):
        self._answered("sharit_gamepad_request", "sharit_gamepad.txt", ["off"],
                       "the controller")

    # ------------------------------------------------------------------ a hardware keyboard

    # (editors, 12-08) A US keyboard's layout, as the system would apply it: the HID usage
    # (keyboard page) of each character's key, and whether Shift types it.
    _US_KEYS = dict(
        [(chr(ord("a") + i), (0x04 + i, False)) for i in range(26)] +
        [(chr(ord("A") + i), (0x04 + i, True)) for i in range(26)] +
        [(str((i + 1) % 10), (0x1E + i, False)) for i in range(10)] +
        list(zip("!@#$%^&*()", [(0x1E + i, True) for i in range(10)])) +
        [(c, (u, False)) for c, u in zip("-=[]\\;'`,./ ", (0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x33,
                                                          0x34, 0x35, 0x36, 0x37, 0x38, 0x2C))] +
        [(c, (u, True)) for c, u in zip("_+{}|:\"~<>?", (0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x33,
                                                         0x34, 0x35, 0x36, 0x37, 0x38))])
    _US_UNSHIFTED = {u: c for c, (u, sh) in _US_KEYS.items() if not sh}
    # Named keys: (usage, text, on the number pad).
    KEY_NAMES = dict(
        [("RETURN", (0x28, "\r", False)), ("ESC", (0x29, "\x1b", False)),
         ("BACKSPACE", (0x2A, "\x08", False)), ("TAB", (0x2B, "\t", False)),
         ("SPACE", (0x2C, " ", False)), ("INSERT", (0x49, "", False)), ("HOME", (0x4A, "", False)),
         ("PAGE_UP", (0x4B, "", False)), ("DEL", (0x4C, "\x7f", False)), ("END", (0x4D, "", False)),
         ("PAGE_DOWN", (0x4E, "", False)), ("RIGHT", (0x4F, "", False)),
         ("LEFT", (0x50, "", False)), ("DOWN", (0x51, "", False)), ("UP", (0x52, "", False)),
         ("NUMPAD_SLASH", (0x54, "/", True)), ("NUMPAD_ASTERISK", (0x55, "*", True)),
         ("NUMPAD_MINUS", (0x56, "-", True)), ("NUMPAD_PLUS", (0x57, "+", True)),
         ("NUMPAD_ENTER", (0x58, "\r", True)), ("NUMPAD_PERIOD", (0x63, ".", True)),
         ("NUMPAD_0", (0x62, "0", True))] +
        [("NUMPAD_%d" % (i + 1), (0x59 + i, str(i + 1), True)) for i in range(9)] +
        [("F%d" % (i + 1), (0x3A + i, "", False)) for i in range(12)])
    # The modifiers: (left key's usage, UIKeyModifierFlags bit).
    MODIFIERS = {"shift": (0xE1, 1 << 17), "ctrl": (0xE0, 1 << 18), "alt": (0xE2, 1 << 19),
                 "cmd": (0xE3, 1 << 20)}
    _NUMERIC_PAD = 1 << 21

    @staticmethod
    def _hex(text):
        return text.encode("utf-8").hex() if text else "-"

    def _keyboard(self, lines):
        return [w == "1" for w in self._answered("sharit_keyboard_request", "sharit_keyboard.txt",
                                                 lines, "the keyboard")]

    # A key held for less than this is pressed and released in one request (`key`).
    ONE_REQUEST_HOLD = 0.3

    def key(self, name, shift=False, ctrl=False, alt=False, cmd=False, hold=0.05, settle=0.25):
        """A hardware keyboard's key, pressed and released: `name` is one character (as a US
        keyboard types it: "A" is Shift and A) or a name of KEY_NAMES ("RETURN", "NUMPAD_1",
        "F3"...). The modifiers asked for are pressed first and released last, as fingers do.
        `hold`: seconds between the press and the release (a held key repeats after 0.5 s). A
        hold shorter than `ONE_REQUEST_HOLD` is a plain keystroke: press and release go in one
        request, taken in order at once (-=S=- editors, 12-10: as two requests, a busy app or Mac
        could take the release more than 0.5 s after the press, and the app's own key repeat,
        GHOST_SystemIOS's timer, typed the key again).
        The app hands each key to the code UIKit's presses reach (`GHOST_iosBenchKey`), after a
        text field holding the keyboard has typed it. Returns, per press and release, whether
        Blender took it."""
        if name in self.KEY_NAMES:
            usage, text, pad = self.KEY_NAMES[name]
            ignoring = text
        else:
            usage, shifted = self._US_KEYS[name]
            shift = shift or shifted
            pad = False
            ignoring = self._US_UNSHIFTED.get(usage, name)
            text = name
        if shift and name not in self.KEY_NAMES and len(name) == 1:
            text = name if shifted else name.upper()
        flags = 0
        down, up = [], []
        for mod, on in (("ctrl", ctrl), ("alt", alt), ("shift", shift), ("cmd", cmd)):
            if on:
                m_usage, bit = self.MODIFIERS[mod]
                flags |= bit
                down.append("down %d %d - -" % (m_usage, flags))
                up.insert(0, (m_usage, bit))
        key_flags = flags | (self._NUMERIC_PAD if pad else 0)
        down.append("down %d %d %s %s" % (usage, key_flags, self._hex(text), self._hex(ignoring)))
        lines = ["up %d %d %s %s" % (usage, key_flags, self._hex(text), self._hex(ignoring))]
        for m_usage, bit in up:
            flags &= ~bit
            lines.append("up %d %d - -" % (m_usage, flags))
        if hold < self.ONE_REQUEST_HOLD:
            took = self._keyboard(down + lines)
        else:
            took = self._keyboard(down)
            time.sleep(hold)
            took += self._keyboard(lines)
        time.sleep(settle)
        return took

    def type_keys(self, text, settle=0.25):
        """Types `text` key by key on a US hardware keyboard (Shift where it takes it)."""
        took = []
        for c in text:
            took += self.key(c, settle=0.03)
        time.sleep(settle)
        return took

    def pencil_tap(self, where, pressure=0.5, settle=0.25):
        x, y = self._point(where)
        hit = self.touch([(0, 1, "b", x, y, pressure), (70, 1, "e", x, y, 0.0)])
        time.sleep(settle)
        return hit

    def scroll_to(self, scroller, tries=12, step=300.0, **how):
        """Scrolls the list or panel `scroller` (a view) up by dragging until a view fits `how`,
        and returns it. A person scrolls a long menu the same way."""
        for _ in range(tries):
            found = [v for v in self.find(**how) if v.reachable and v.shown_fully]
            if found:
                return found[0]
            x, y, w, h = scroller.visible
            y0, y1 = y + h * 0.75, y + h * 0.75 - min(step, h * 0.6)
            # (Starting beside the controls that keep a touch that began on them, the colour
            # wheel and value bar and grips, as a person scrolls. -=S=- 12-09.)
            claimed = [v.visible for v in self.views() if v.cls in CLAIMING_CLASSES and
                       v.visible[2] > 0]
            cx = x + w / 2.0
            for fx in (0.5, 0.08, 0.92, 0.3, 0.7):
                cx = x + w * fx
                if not any(c[0] - 4 <= cx <= c[0] + c[2] + 4 and
                           c[1] - 4 <= y0 <= c[1] + c[3] + 4 for c in claimed):
                    break
            self.drag((cx, y0), (cx, y1), ms=350, end_hold_ms=250, settle=0.2)
            self.wait_still(scroller)
        raise AssertionError("no view for %r after scrolling" % (how,))

    def wait_still(self, scroller, timeout=5.0):
        """Waits until a list or panel has stopped moving (a tap on a moving list only stops
        it, on any iPad)."""
        end = time.time() + timeout
        last = None
        while time.time() < end:
            now = [v.get("scroll") for v in self.views() if v["a"] == scroller["a"]]
            if now == last:
                return
            last = now
            time.sleep(0.15)
        raise AssertionError("%r kept moving for %.0f s" % (scroller, timeout))

    def two_finger_drag(self, start, end, spread=70.0, ms=400, settle=0.3):
        p0, p1 = self._point(start), self._point(end)
        h = spread / 2.0
        a = self._line((p0[0] - h, p0[1]), (p1[0] - h, p1[1]), ms, 0, 1, 0)
        b = self._line((p0[0] + h, p0[1]), (p1[0] + h, p1[1]), ms, 0, 2, 0)
        samples = a + b + [(ms + 80, 1, "e", p1[0] - h, p1[1]), (ms + 80, 2, "e", p1[0] + h, p1[1])]
        hit = self.touch(samples)
        time.sleep(settle)
        return hit

    def pinch(self, center, from_spread, to_spread, ms=400, angle=0.0, settle=0.3):
        """Two fingers `from_spread` points apart around `center`, moved to `to_spread` apart."""
        c = self._point(center)
        dx, dy = math.cos(angle), math.sin(angle)
        f, t = from_spread / 2.0, to_spread / 2.0
        a = self._line((c[0] - dx * f, c[1] - dy * f), (c[0] - dx * t, c[1] - dy * t), ms, 0, 1, 0)
        b = self._line((c[0] + dx * f, c[1] + dy * f), (c[0] + dx * t, c[1] + dy * t), ms, 0, 2, 0)
        samples = a + b + [(ms + 80, 1, "e", c[0] - dx * t, c[1] - dy * t),
                           (ms + 80, 2, "e", c[0] + dx * t, c[1] + dy * t)]
        hit = self.touch(samples)
        time.sleep(settle)
        return hit

    # ------------------------------------------------------------------ system menus

    def held_menu(self, view, pick=None, timeout=10.0):
        """The menu a long press on `view` shows (UIKit's context menu: on a property's control,
        Blender's property menu). As `system_menu`, and with its limits: the Mac shows this menu
        outside the app's views too, so the items come from the view's own context-menu
        interaction and a pick runs the item's action; that a touch reaches the view is checked
        first."""
        return self.system_menu(view, pick=pick, timeout=timeout, held=True)

    def system_menu(self, view, pick=None, timeout=10.0, held=False):
        """The system menu a pull-down button shows (UIKit's own `UIMenu`): its items as
        {'title', 'on', 'disabled', 'children'}. With `pick` (a title, or a list of titles down
        its submenus) the item's own action is run, as the system runs it for a finger's pick.

        THIS IS NOT A TOUCH, and it is the only such thing here. It is for UIKit's system menus
        only (a pull-down button's `UIMenu`), never for SHARiT's own menus, lists and popovers,
        which are views and take touches. The Mac shows a system menu as a Mac menu, outside the
        app's views, where the bench's touches cannot go. What SHARiT answers for is covered: the
        items the control offers and what picking one does. That a tap opens the menu is UIKit's
        part; what UIKit needs for it is checked first, here and in the app: a touch reaches the
        control, it is enabled, it has a menu and shows it as its primary action."""
        if not view.reachable:
            raise AssertionError("a touch cannot reach %r (covered or cut off)" % (view,))
        if view.get("ctl") and not view.get("en", 1):
            raise AssertionError("%r is disabled: a tap would open no menu" % (view,))
        token = self._token()
        out = os.path.join(self.run, "sharit_menu.json")
        self._remove(out)
        x, y = view.center
        lines = ["id " + token, "at %.2f %.2f" % (x, y)]
        if held:
            lines.append("held")
        if pick is not None:
            lines += ["pick " + p for p in ([pick] if isinstance(pick, str) else pick)]
        self._write(os.path.join(self.docs, "sharit_menu_request"), "\n".join(lines) + "\n")
        end = time.time() + timeout
        while True:
            self._wait_file(out, max(0.1, end - time.time()), "the system menu")
            try:
                with open(out) as f:
                    data = json.load(f)
            except (ValueError, FileNotFoundError):
                data = None
            if data and data.get("token") == token:
                break
            if time.time() > end:
                raise BenchError("the system menu did not come")
            time.sleep(0.01)
        self._views = None
        if data.get("error"):
            raise AssertionError("the menu of %r: %s%s" % (
                view, data["error"],
                " (it has %r)" % [i["title"] for i in data.get("items", [])] if pick else ""))
        if pick is not None:
            time.sleep(0.25)
        return data.get("items", [])

    # ------------------------------------------------------------------ typing a number

    _PAD_KEYS = {".": "Decimal point", "-": "Change sign"}

    def type_number(self, field, text, confirm="Done"):
        """Taps a number field, types `text` on SHARiT's number pad as a finger does and taps
        Done (`confirm="Cancel"`: Cancel). The pad opens with the field's value selected, so the
        first digit replaces it; a "-" anywhere in `text` is the pad's sign key, tapped last."""
        self.tap(field)
        pad = self.wait_for(text="Number pad", cls="SKNumberPad")
        keys = [c for c in text if c != "-"] + (["-"] if "-" in text else [])
        for key in keys:
            self.tap(self.one(text=self._PAD_KEYS.get(key, key), cls="SKPadKey", inside=pad),
                     settle=0.05)
            pad = self.one(text="Number pad", cls="SKNumberPad")
        self.tap(self.one(text=confirm, cls="SKPadKey", inside=pad))
        self.wait_gone(text="Number pad", cls="SKNumberPad")

    # ------------------------------------------------------------------ values in Blender

    _JSON = (
        "def _j(v):\n"
        "    if v is None or isinstance(v, (bool, int, float, str)):\n"
        "        return v\n"
        "    if isinstance(v, (set, frozenset)):\n"
        "        return sorted(v)\n"
        "    if hasattr(v, 'rna_type'):\n"
        "        return {'name': getattr(v, 'name', ''), 'type': v.rna_type.identifier}\n"
        "    try:\n"
        "        return [_j(x) for x in v]\n"
        "    except TypeError:\n"
        "        return repr(v)\n")

    def value(self, expression):
        """What a Python expression is worth in the app, as something JSON holds: a vector as a
        list, a set sorted, a data-block or struct as {'name', 'type'}. A native property
        control's identifier is such an expression after its `prop:` (`prop_key()`)."""
        return self.py(self._JSON + "result = _j(%s)\n" % expression)

    @staticmethod
    def prop_key(view):
        """The Blender property a native control edits, as a Python expression
        (`bpy.data.objects["Cube"].modifiers["Array"].count`), or None: the control's
        accessibility identifier is `prop:<expression>`."""
        ident = view.get("id") or ""
        return ident[5:] if ident.startswith("prop:") else None

    def prop_info(self, key):
        """Blender's own description (RNA) of the property a key names: type, subtype, unit,
        limits, an enum's items, whether it can be edited now."""
        return self.py(
            "import re\n"
            "_m = re.match(r'^(.*)\\.(\\w+)(?:\\[(\\d+)\\])?$', %r)\n"
            "_o = eval(_m.group(1))\n"
            "_p = _o.bl_rna.properties[_m.group(2)]\n"
            "result = {'owner': _m.group(1), 'identifier': _p.identifier, 'name': _p.name,\n"
            "          'type': _p.type, 'subtype': _p.subtype, 'unit': _p.unit,\n"
            "          'index': int(_m.group(3)) if _m.group(3) else -1,\n"
            "          'readonly': bool(_p.is_readonly),\n"
            "          'editable': not _o.is_property_readonly(_p.identifier),\n"
            "          'array': getattr(_p, 'array_length', 0)}\n"
            "if _p.type in {'INT', 'FLOAT'}:\n"
            "    result.update(hard_min=_p.hard_min, hard_max=_p.hard_max, soft_min=_p.soft_min,\n"
            "                  soft_max=_p.soft_max)\n"
            "if _p.type == 'ENUM':\n"
            "    result.update(flag=bool(_p.is_enum_flag), items=[[i.identifier, i.name] for i in _p.enum_items])\n"
            "if _p.type == 'POINTER':\n"
            "    result.update(pointer=_p.fixed_type.identifier)\n" % key)

    # ------------------------------------------------------------------ Blender's own interface

    def blender_ui(self, expand=False, timeout=10.0):
        """Blender's own buttons as it last laid them out (every editor's regions and its popups),
        one entry per block: `area` and `region` (their type names), `name`, `panel` (its idname)
        and `panel_data` (an instanced panel's own data, a modifier, as a Python expression), and
        `buttons`: `type`, `text`, `key` (the property it edits, as `prop_key()` gives for a
        native control), `op` (its operator), `menu` (the menu a menu button opens), `disabled`, `inactive`, `f` (its frame, screen
        points). This is how a test reads "what Blender shows" to compare the native interface
        with; in Desktop style a touch at a button's frame works Blender's own button.
        `expand=True` first opens every panel and sub-panel (a folded panel has no buttons);
        Blender draws them on its next turn, so read again a moment later."""
        token = self._token()
        out = os.path.join(self.run, "sharit_blender_ui.json")
        self._remove(out)
        self._write(os.path.join(self.docs, "sharit_blender_ui_request"),
                    token + (" expand" if expand else ""))
        end = time.time() + timeout
        while True:
            self._wait_file(out, max(0.1, end - time.time()), "Blender's interface")
            try:
                with open(out) as f:
                    data = json.load(f)
            except (ValueError, FileNotFoundError):
                data = None
            if data and data.get("token") == token:
                return data["blocks"]
            if time.time() > end:
                raise BenchError("Blender's interface did not come")
            time.sleep(0.01)

    def blender_drawn(self, timeout=10.0):
        """F5's "blender-drawn" ledger (decision 40, 12-06: in Touch, nothing should look like
        Blender's own windows or menus): every region on screen whose own drawing shows, one
        entry each: `area` and `region` (type names; `area` "" and `popup` 1 for a popup or
        menu), `points` (how many of 9 points over it show Blender's drawing), `buttons` (its
        buttons that show) and `blocks` (their blocks' names: a menu's idname). Empty outside
        Touch (`touch` 0 in the app's answer). `sharit_dev_bench.mm`, #blender_drawn_region."""
        token = self._token()
        out = os.path.join(self.run, "sharit_blender_drawn.json")
        self._remove(out)
        self._write(os.path.join(self.docs, "sharit_blender_drawn_request"), token)
        end = time.time() + timeout
        while True:
            self._wait_file(out, max(0.1, end - time.time()), "the blender-drawn ledger")
            try:
                with open(out) as f:
                    data = json.load(f)
            except (ValueError, FileNotFoundError):
                data = None
            if data and data.get("token") == token:
                return data["regions"] if data.get("touch") else []
            if time.time() > end:
                raise BenchError("the blender-drawn ledger did not come")
            time.sleep(0.01)

    # ------------------------------------------------------------------ pictures

    def shot(self, name, timeout=10.0):
        """Saves the app's picture of its window (Touch style) and returns the path."""
        src = os.path.join(self.run, "sharit_screenshot.png")
        self._remove(src)
        self._write(os.path.join(self.docs, "sharit_screenshot_request"), "1")
        end = time.time() + timeout
        while time.time() < end:
            if os.path.exists(src) and os.path.getsize(src) > 0:
                time.sleep(0.1)
                break
            time.sleep(0.05)
        else:
            self._check_alive()
            raise BenchError("no picture came")
        out_dir = os.path.join(BENCH_DIR, "shots")
        os.makedirs(out_dir, exist_ok=True)
        out = os.path.join(out_dir, name + ".png")
        os.replace(src, out)
        return out

    def picture(self, name, timeout=10.0):
        """What is on the screen: the app's own picture of its window (`shot`), whatever drew it
        (SHARiT's frame or Blender's path) with the native views over it, read into pixels
        (`pixels.load`: width, height, rows, bytes a pixel, bits a channel). Its path is
        `self.last_picture`.

        Not `bpy.ops.screen.screenshot` for what a person sees: Blender's screenshot draws the
        window again through Blender's own path (`WM_window_pixels_read`), so it never sees what
        SHARiT's frame put on the screen (12-04: the frame lost the brush ring in Touch, and a
        test reading Blender's screenshot passed)."""
        import pixels
        self.last_picture = self.shot(name, timeout=timeout)
        return pixels.load(self.last_picture)

    @staticmethod
    def picture_scale(picture, width_pt):
        """The picture's pixels per screen point (the bench's touches are in points)."""
        return picture[0] / float(width_pt)

    @staticmethod
    def picture_rgb(picture, x, y):
        """The (r, g, b) of the picture's pixel at (x, y), from its top left, 0..255 (of 16 bits a
        channel, the high byte: `pixels.load` gives bytes a channel)."""
        w, h, rows, bpp, bpc = picture
        row = rows[y]
        return tuple(row[x * bpp + c * bpc] for c in range(3))

    # ------------------------------------------------------------------ every frame of a change

    def record_start(self, watch, ms=1500):
        """Starts the app's frame recorder (`sharit_dev_bench.mm`): for `ms` from now, where each
        view of the `watch` kinds (class names, accessibility identifiers or labels) is in every
        frame. Do the change, then `record_result()`."""
        started = os.path.join(self.run, "sharit_record_started.txt")
        self._remove(started)
        self._remove(os.path.join(self.run, "sharit_record.json"))
        self._record_ms = ms
        self._write(os.path.join(self.docs, "sharit_record_request"),
                    "id rec\nms %d\n" % ms + "".join("watch %s\n" % w for w in watch))
        self._wait_file(started, 5.0, "the frame recorder's start")

    def record_result(self):
        """The recording asked for by `record_start()`, when its time is over: a list of
        `(ms, views)`, one per sample that differs from the one before; a view is a dict with
        `c` (class), `id`, `label` and `f` (its frame on screen as drawn then: x, y, w, h)."""
        path = os.path.join(self.run, "sharit_record.json")
        self._wait_file(path, self._record_ms / 1000.0 + 10.0, "the frame recording")
        time.sleep(0.1)
        with open(path) as f:
            data = json.load(f)
        if data.get("count", 0) < 10:
            raise BenchError("the frame recorder took %d samples only" % data.get("count", 0))
        return [(s["ms"], s["views"]) for s in data["samples"]]

    # ------------------------------------------------------------------ a hover

    def hover(self, where, settle=0.1):
        """The Pencil above the screen (or a pointer) at `where`, a view or a point: the bench
        cannot make UIKit's hover event, so the app gives the point to the hover handler of the
        native list under it (`sharit_dev_bench.mm`, "A hover"), the method the system's hover
        recognizer calls. True when a list was there. The hover stays until the next `hover()`
        or `hover_end()`."""
        x, y = self._point(where)
        return self._hover("at %.1f %.1f\n" % (x, y), settle)

    def hover_end(self, settle=0.1):
        """The hover leaves (the Pencil lifted away)."""
        return self._hover("end\n", settle)

    def _hover(self, line, settle):
        answer = os.path.join(self.run, "sharit_hover.txt")
        self._remove(answer)
        self._write(os.path.join(self.docs, "sharit_hover_request"), "id hov\n" + line)
        self._wait_file(answer, 5.0, "the hover's answer")
        time.sleep(settle)
        self._views = None
        with open(answer) as f:
            return f.read().strip().endswith("list")

    # ------------------------------------------------------------------ a look

    def reduce_transparency(self, on, settle=0.4):
        """The kit's Reduce Transparency look: True, False, or None for the system's own setting
        (which the bench never changes: it is the user's). Put it back to None when done."""
        answer = os.path.join(self.run, "sharit_look.txt")
        self._remove(answer)
        self._write(os.path.join(self.docs, "sharit_look_request"),
                    "id look\nreduce_transparency %s\n" % ("system" if on is None else "on" if on else "off"))
        self._wait_file(answer, 5.0, "the look's answer")
        time.sleep(settle)
        self._views = None

    # ------------------------------------------------------------------ a known start

    # The native things that open over the interface and close on a tap beside them.
    POPUP_CLASSES = ("SKPopoverContainer", "SKMenuPopover", "SHSearchListView")

    # The pie system's pie as it comes (`GHOSTPieStore`, `GHOST_NativeUIIOS.mm`): a pie left open
    # is closed (its own close), and each pie the app has loaded (Sculpt Mode's, Edit Mesh's) is
    # given the pie's own "Reset to Defaults" command (`pie_reset`: the factory palettes, the
    # first one showing, saved). A pie the app has not loaded yet holds nothing in memory: its
    # file goes, from inside the app, and the app starts it from the factory pie when it is first
    # needed. Answers what was done.
    _PIE_RESET = r"""
import os
_objc.class_getInstanceVariable.restype = ctypes.c_void_p
_objc.class_getInstanceVariable.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
_objc.object_getIvar.restype = ctypes.c_void_p
_objc.object_getIvar.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
_ui_class = _objc.objc_getClass(b'GHOSTNativeUI')
_ui = _msg(_ui_class, b'shared') if _ui_class else None
def _ivar(name):
    iv = _objc.class_getInstanceVariable(_ui_class, name)
    return _objc.object_getIvar(_ui, iv) if iv else None
def _ns(text):
    return _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', text,
                argtypes=(ctypes.c_char_p,))
result = []
if _ui:
    _open = _ivar(b'_pie')
    if _open:
        _msg(_open, b'close')
        result.append('closed')
    _dir = bpy.utils.user_resource('CONFIG')
    for _name, _file in ((b'_pieStore', 'ios_sculpt_pie.json'),
                         (b'_modelPieStore', 'ios_model_pie.json')):
        _store = _ivar(_name)
        if _store:
            _cmd = _msg(_objc.objc_getClass(b'NSDictionary'), b'dictionaryWithObject:forKey:',
                        _ns(b'pie_reset'), _ns(b'cmd'), argtypes=(ctypes.c_void_p, ctypes.c_void_p))
            _msg(_store, b'handleCommand:current:', _cmd, None,
                 argtypes=(ctypes.c_void_p, ctypes.c_void_p))
            result.append('reset ' + _file)
        elif os.path.exists(os.path.join(_dir, _file)):
            os.remove(os.path.join(_dir, _file))
            result.append('removed ' + _file)
"""

    def reset_pie(self):
        """The pie system's pies as they come (see `_PIE_RESET`); returns what was done."""
        return self.py("import bpy\n" + self._OBJC + self._PIE_RESET, window=False)

    # A native editor's text size, as a pinch on it sets it, is kept across launches
    # (`sharit.panels.scale.<editor>`, `sharit.outliner.scale`, `sharit_panels.mm` and
    # `sharit_outliner.mm`). Found 12-06: bench copy 2's Properties were kept at 0.75 (pinched by
    # random touches over them), and from then on every test that taps a place inside a
    # Properties text field (`text_fields`) failed there, for days, on any build. So every test
    # starts at the editors' own size: a kept size is removed with the app closed (the app reads
    # it when it makes the editor) and the app is started again. Only when one was kept.
    _PINCH_SCALE = re.compile(r'^\s*"?(sharit\.[A-Za-z_.]*scale[A-Za-z_.]*)"?\s*=', re.M)

    def _prefs_domain(self):
        return os.path.join(os.path.dirname(self.docs), "Library", "Preferences", BUNDLE_ID)

    def _reset_pinch_scales(self):
        domain = self._prefs_domain()
        kept = subprocess.run(["defaults", "read", domain], capture_output=True, text=True).stdout
        keys = sorted(set(self._PINCH_SCALE.findall(kept)))
        if not keys:
            return
        self.quit()
        for key in keys:
            subprocess.run(["defaults", "delete", domain, key], capture_output=True)
        self.launch()

    # (editors, 12-08) Preferences other tests need as Blender ships them, put back by `reset()`
    # when one is not (and only then saved, and named in the log). Blender keeps preferences
    # across launches, and a test cut off between changing one and changing it back leaves it
    # changed for every later test on that copy. One line each: the preference, its value, and
    # what breaks without it. Found: bench copy 3's Global Undo off (12-08, the sessions'
    # restart at 16:39 cut `test_preferences_native.py`'s switch test between its two taps).
    KEPT_PREFERENCES = (
        # Every undo: `ed.undo`'s poll refuses with it off (core.number_pad_sets_a_value_and_undo_
        # redo_follow, keyboard's Ctrl-Z tests, every test that undoes between its steps).
        ("edit.use_global_undo", True),
        # The same tests, with no steps to undo to.
        ("edit.undo_steps", 32),
        # Blender's regions laid over its 3D view, as test places assume (test_addon_sidebar
        # turns it off and back; Classic's region places).
        ("system.use_region_overlap", True),
        # (interface, 12-09) Touch's Undo and Redo arrows and its puck shown, through the same two
        # switches the person has: they ship hidden (the user, 12-09), and every test that finds
        # or taps them turns them on here, in one place. A test of the shipped defaults starts
        # from preferences of its own (`test_hidden_by_default.py`).
        ("view.show_touch_undo_redo", True),
        ("view.show_touch_puck", True),
    )

    def _reset_kept_preferences(self):
        code = ("import bpy\n_p = bpy.context.preferences\nresult = []\n"
                "for _path, _value in %r:\n"
                "    _owner, _name = _path.split('.')\n"
                "    _o = getattr(_p, _owner)\n"
                "    if getattr(_o, _name) != _value:\n"
                "        result.append('%%s was %%r' %% (_path, getattr(_o, _name)))\n"
                "        setattr(_o, _name, _value)\n"
                "if result:\n"
                "    bpy.ops.wm.save_userpref()\n" % (self.KEPT_PREFERENCES,))
        wrong = self.py(code, window=False)
        if wrong:
            print("bench: preferences put back and saved: %s" % "; ".join(wrong), flush=True)

    # (editors, 12-09; decision 44) Preferences > Input > Work with, what one finger does: every
    # test starts on this. Pencil mode unless the run says otherwise: the tests written before the
    # two modes expect one finger to turn the view (`SHARIT_BENCH_WORK_WITH=FINGERS` runs them in
    # Touch mode, the app's default). Not saved: a test that wants the other mode asks for it with
    # `work_with`, and the next reset puts it back.
    WORK_WITH = os.environ.get("SHARIT_BENCH_WORK_WITH", "PENCIL")

    def work_with(self, how):
        """Preferences > Input > Work with: "FINGERS" (Touch mode) or "PENCIL" (not saved; asked
        at the start of each gesture, so the next one follows it)."""
        self.py("import bpy\n_i = bpy.context.preferences.inputs\n"
                "if _i.work_with != %r:\n    _i.work_with = %r\n" % (how, how), window=False)

    def files_request(self, step, timeout=10.0):
        """One step of the native file selector's development request (`sharit_files.mm`):
        "read", "cancel", ... Its answer."""
        report = os.path.join(self.run, "touch_files.txt")
        self._remove(report)
        self._write(os.path.join(self.docs, "touch_files_request"), "bench|" + step)
        self._wait_file(report, timeout, "the file selector's answer to %r" % step)
        time.sleep(0.1)
        with open(report) as f:
            line = f.read().strip().split("\n")[-1]
        return line.split(" " + step + ": ", 1)[-1]

    def _reset_file_selector(self):
        """A file selector left waiting, closed by its Cancel (`sharit_files.mm`'s "cancel": the
        picker's window, a sheet, the library browser, the operator ended as a Cancel ends it;
        also one whose operator is gone). Returns what was waiting, or None."""
        waiting = self.files_request("read")
        if waiting.startswith("none"):
            return None
        self.files_request("cancel")
        end = time.time() + 5.0
        while not self.files_request("read").startswith("none"):
            if time.time() > end:
                raise BenchError("a file selector left waiting did not close: %s" % waiting)
            time.sleep(0.2)
        time.sleep(0.5)  # (The picker's window going, UIKit's dismissal.)
        self._views = None
        return waiting

    # What the app's windows other than Blender's present (their root controllers'), and the
    # presentation containers left in them with no controller (-=S=- sculpt, 12-10).
    _OVERLAY_PRESENTED = _OBJC + r"""
_objc.object_getClassName.restype = ctypes.c_char_p
_objc.object_getClassName.argtypes = [ctypes.c_void_p]
def _cls(o):
    return _objc.object_getClassName(o).decode() if o else ""
def _list(arr):
    return [_msg(arr, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))
            for i in range(_msg(arr, b'count', restype=ctypes.c_ulong))] if arr else []
_found = []
for _s in _list(_msg(_msg(_app, b'connectedScenes'), b'allObjects')):
    if not _msg(_s, b'respondsToSelector:', _objc.sel_registerName(b'windows'),
                restype=ctypes.c_bool, argtypes=(ctypes.c_void_p,)):
        continue
    for _w in _list(_msg(_s, b'windows')):
        if _cls(_w) == 'GHOSTUIWindow':
            continue
        _root = _msg(_w, b'rootViewController')
        _chain = []
        _p = _msg(_root, b'presentedViewController') if _root else None
        while _p and len(_chain) < 8:
            _chain.append(_cls(_p))
            _p = _msg(_p, b'presentedViewController')
        _containers = sum(1 for _v in _list(_msg(_w, b'subviews'))
                          if _cls(_v) == 'UITransitionView')
        if _chain or _containers > 1:
            _found.append([_cls(_w), _cls(_root), _chain, _containers])
        if _chain and DISMISS:
            _msg(_root, b'dismissViewControllerAnimated:completion:', False, None, restype=None,
                 argtypes=(ctypes.c_bool, ctypes.c_void_p))
result = _found
"""

    def _reset_overlay_presentations(self):
        """What the app's own windows (the native overlay and the others, not Blender's) still
        present, dismissed at once, its class logged first: a presentation a test left (or one
        the app left half-done while out of sight, run 29: an empty container over the whole
        window) takes every touch, and every later test would fail. Returns what was found:
        [window, root, [presented, ...], containers]; also kept in `self.reset_presented`."""
        found = self.py("DISMISS = True\n" + self._OVERLAY_PRESENTED, window=False) or []
        self.reset_presented = found
        for win, root, chain, containers in found:
            print("       (reset: %s's %s presented %s, %d container(s): dismissed)" % (
                win, root, " > ".join(chain) or "nothing", containers), flush=True)
        if found:
            time.sleep(0.3)
            self._views = None
            left = self.py("DISMISS = False\n" + self._OVERLAY_PRESENTED, window=False) or []
            if any(chain for _, _, chain, _ in left):
                raise BenchError("a presentation the reset dismissed is still there: %s" % left)
        return found

    def reset(self, style="TOUCH", pie=True, tools=True, kept=True):
        """Blender's factory startup file in the given interface style, popups closed, and (with
        `pie`) the pie system's pies as they come. A test that checks that a changed pie is kept
        across a relaunch passes `pie=False` on the reset after the relaunch. With `tools`, Touch's
        tool column open (it is kept across launches when folded into its Tools button: a test
        that left it folded would leave every later test without tools); a test of the folded
        column kept across a relaunch passes `tools=False`. With `kept` False the bench's kept
        preferences are left as they are (a test of the shipped defaults, interface 12-09)."""
        # (editors, 12-09) Before anything that taps: a file selector a failed test left waiting
        # (the system's document picker in its own window over every other, a Save or Import
        # sheet, the library browser) takes every touch, and each later test failed "a touch
        # cannot reach" (run 20: 54 in a row after header.import_opens_and_closes). Its Cancel.
        self._reset_file_selector()
        # (sculpt, 12-10) Then what the app's own windows present (an alert, a sheet): dismissed,
        # and named in the log, so a presentation left behind names itself.
        self._reset_overlay_presentations()
        # The pie first: a pie left open (a test that failed with it open) stands at the middle
        # of the screen, and a tap there (the popup taps below, the next test's) is a tap on its
        # centre, which steps to the next palette and saves it. Four such steps left bench copy
        # 1's pie on Cloth (12-03, 11:59), and every later test there that picks from the pie's
        # first palette failed.
        self._reset_pinch_scales()
        if kept:
            self._reset_kept_preferences()
            self.work_with(self.WORK_WITH)
        if pie:
            self.reset_pie()
        # A native menu or popup the test before left open (it failed with one open, or ended
        # so) stays over the next file and covers its buttons: a tap beside it closes it, as a
        # person would. Before the file is loaded, so whatever that tap did goes with the file.
        # (The places are the 1376 x 1032 window's, scaled to the window as it is: a test that
        # sized it smaller (sculpt_controls at 1194 x 834) left the first one below the window,
        # and the reset failed there, hiding what the test had found, 12-06.)
        for _ in range(4):
            views = self.views()
            left = [v for v in views if v.cls in self.POPUP_CLASSES]
            if not left:
                break
            win = [v for v in views if v.cls == "GHOSTUIWindow"]
            sx = win[0].frame[2] / 1376.0 if win else 1.0
            sy = win[0].frame[3] / 1032.0 if win else 1.0
            for x, y in ((688.0 * sx, 1000.0 * sy), (688.0 * sx, 560.0 * sy), (240.0 * sx, 1000.0 * sy),
                         (1130.0 * sx, 1000.0 * sy), (688.0 * sx, 130.0 * sy)):
                if not any(v.frame[0] - 8 <= x <= v.frame[0] + v.frame[2] + 8 and
                           v.frame[1] - 8 <= y <= v.frame[1] + v.frame[3] + 8 for v in left):
                    self.tap((x, y), settle=0.6)
                    break
            else:
                break
        # A draw handler a test put in (test_modifiers' LOOK keeps one in `sharit_bench_state`
        # for the app's run) goes with its test: left in, every later 3D view had an add-on's
        # handler, and SHARiT's frame rightly gave the view to Blender's path ("draw handlers
        # (add-ons)", the sculpt frame tests after -k frame's modifier tests, 12-03). The count
        # goes too, so LOOK puts its handler in again in the next test that uses it. (Reset runs
        # only between tests: a test keeps its handler for its whole length.)
        self.py(
            "import sys, bpy\n"
            "_state = sys.modules.get('sharit_bench_state')\n"
            "if _state is not None and getattr(_state, 'handle', None) is not None:\n"
            "    bpy.types.SpaceView3D.draw_handler_remove(_state.handle, 'WINDOW')\n"
            "if _state is not None:\n"
            "    for _name in ('handle', 'draws'):\n"
            "        if hasattr(_state, _name):\n"
            "            delattr(_state, _name)\n",
            window=False)
        self.py(
            "import bpy\n"
            "if bpy.context.preferences.view.interface_style != %r:\n"
            "    bpy.context.preferences.view.interface_style = %r\n"
            "bpy.ops.wm.read_homefile(use_factory_startup=True, use_empty=False)\n" % (style, style),
            timeout=60.0, window=False)
        # The dock closed, Blender's popups (the splash) closed and the frame's row of reports
        # empty (an error waits there for a tap: the test before's is not this test's): the app's
        # own start-state request does these and then writes a picture, which says it is done.
        shot = os.path.join(self.run, "sharit_screenshot.png")
        self._remove(shot)
        time.sleep(0.3)
        self._write(os.path.join(self.docs, "sharit_screenshot_request"),
                    "reset closed" if style == "TOUCH" else "reset")
        if style == "TOUCH":
            end = time.time() + 10.0
            while not os.path.exists(shot):
                if time.time() > end:
                    self._check_alive()
                    raise BenchError("the start state did not come (no picture in 10 s)")
                time.sleep(0.05)
        else:
            time.sleep(2.5)
        time.sleep(0.2)
        self._remove(shot)
        self._views = None
        if style == "TOUCH":
            # The frame is built a moment after the file loads (longer on a busy Mac): a test
            # starts when it is there and has stopped changing.
            # (11-30: a script's switch back to Touch could be taken for a person's and put back:
            # fixed in the app, `preferences_follow_style`; no restart here any more, so the fault
            # shows if it ever comes back.)
            # (interface 12-09: the Tools button, there in every mode; the Undo arrows waited for
            # before are hidden by default now.)
            self.wait_for(timeout=20.0, ident="tools-toggle")
            count, end = -1, time.time() + 10.0
            while time.time() < end:
                now = len(self.views())
                if now == count:
                    break
                count = now
                time.sleep(0.2)
            # (editors, 12-05) The tool column open, as a person would open it: a tap on its Tools
            # button.
            toggle = [v for v in self.views() if v.get("id") == "tools-toggle"]
            if tools and toggle and toggle[0].get("v") == "collapsed":
                self.tap(toggle[0], settle=0.8)
                self._views = None

    def region_point(self, x_px, y_px):
        """A point in Blender's window pixels (y up from the bottom) as screen points."""
        sx, sy, sw, sh = self.screen
        return (sx + x_px / self.scale, sy + sh - y_px / self.scale)

    # ------------------------------------------------------------------ editor canvases

    def canvas_items(self, area_type):
        """What a native editor canvas says is on it (the list it gives VoiceOver: a node editor's
        nodes and sockets, a timeline's markers...), for the editor of `area_type` on screen
        (`'NODE_EDITOR'`): each with its `label`, `value`, `frame` and `center` in screen points.
        A tap at the centre takes the thing, as VoiceOver's double tap does."""
        self.views(refresh=self._views is None)
        (x, y, w, h), text = self.py(
            "import _sharit_frame\n"
            "_a = [a for a in bpy.context.window.screen.areas if a.type == %r and a.x >= 0][0]\n"
            "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
            "result = [[_r.x, _r.y, _r.width, _r.height],\n"
            "          _sharit_frame.canvas_accessibility(_r.as_pointer())]\n" % area_type)
        left, top = self.region_point(x, y + h)
        items = []
        for line in text.splitlines():
            label, value, frame = [part.strip() for part in line.rsplit("|", 2)]
            fx, fy, fw, fh = [float(v) for v in frame.split()]
            items.append({"label": label, "value": value,
                          "frame": (left + fx, top + fy, fw, fh),
                          "center": (left + fx + fw / 2.0, top + fy + fh / 2.0)})
        return items

    def canvas_item(self, area_type, label):
        """The one thing on the canvas with that label."""
        found = [i for i in self.canvas_items(area_type) if i["label"] == label]
        if len(found) != 1:
            raise AssertionError("expected one %r on the canvas, found %d (it has: %s)" % (
                label, len(found), ", ".join(i["label"] for i in self.canvas_items(area_type))))
        return found[0]

    # ------------------------------------------------------------------ the 3D view

    _VIEW3D = (
        "from bpy_extras import view3d_utils\n"
        "from mathutils import Vector\n"
        "_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D']\n"
        "_a = max(_a, key=lambda a: a.width * a.height)\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
        "_v = _a.spaces.active.region_3d\n"
    )

    def view3d(self):
        """The largest 3D view: its region in window pixels and where the view is."""
        return self.py(self._VIEW3D + (
            "result = {'region': [_r.x, _r.y, _r.width, _r.height],\n"
            "          'rotation': list(_v.view_rotation), 'distance': _v.view_distance,\n"
            "          'location': list(_v.view_location), 'perspective': _v.view_perspective}\n"))

    def world_point(self, xyz):
        """Where a point of the scene shows in the largest 3D view, in screen points."""
        self.views(refresh=self._views is None)
        px = self.py(self._VIEW3D + (
            "_p = view3d_utils.location_3d_to_region_2d(_r, _v, Vector(%r))\n"
            "result = [_r.x + _p.x, _r.y + _p.y] if _p else None\n" % (tuple(xyz),)))
        if px is None:
            raise AssertionError("the point %r is behind the view" % (xyz,))
        return self.region_point(px[0], px[1])

    def view3d_point(self, fx, fy):
        """A point of the largest 3D view by fraction (0 to 1 from its left and its top), in
        screen points. Mind the native controls over the view's edges."""
        self.views(refresh=self._views is None)
        x, y, w, h = self.view3d()["region"]
        return self.region_point(x + w * fx, y + h * (1.0 - fy))


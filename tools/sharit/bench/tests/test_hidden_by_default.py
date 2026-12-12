# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Undo and Redo arrows are hidden by default and the puck is shown, as its dot (the user,
12-09: "By default, when you start, I want ... the undo and redo gizmos hidden ... This would only
be on the first startup. If a user turns them on, they will remain"; then, decision 44: "put the
puck on the screen on the bottom left, but make sure the puck is minimized").

- The factory preferences hide the arrows and show the puck (`UserDef_InterfaceStyle.flag`'s
  default, `DNA_userdef_types.h`).
- Preferences saved by an earlier build take that once, on this build's first start
  (`blo_do_versions_userdef`), marked done by `USER_INTERFACE_STYLE_HIDDEN_DEFAULTS_SET` and
  `USER_INTERFACE_STYLE_PUCK_SHOWN_SET`, then keep the person's choice. (Preferences that took the
  first hidden default, both hidden, get the puck shown once by the second mark. No file of that
  build is kept here: Python can't write the marks.) `data/userpref_before_1209.blend` is such a file: copy 2's
  preferences as the build before this one saved them, both shown, no mark.
- A choice made with the Gizmos popover's two switches is saved by the app itself as it goes to
  the background (`WM_ios_app_entered_background`, iOS ends apps without a quit) and read back
  at the next start.

These tests start from preferences of their own (the bench's copy's own are put aside and put
back after) and reset with `kept=False`: the bench turns both switches on for every other test
(`Bench.KEPT_PREFERENCES`)."""

import glob
import os
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import test_puck_option as po  # noqa: E402
import test_puck_stick as ps  # noqa: E402
import test_tool_column_full_height as fh  # noqa: E402
import test_undo_redo_option as ur  # noqa: E402

PUCK = "result = bpy.context.preferences.view.show_touch_puck"
BEFORE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "data",
                      "userpref_before_1209.blend")
BACKGROUND = (
    "_c = _msg(_objc.objc_getClass(b'NSNotificationCenter'), b'defaultCenter')\n"
    "_n = _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:',\n"
    "          b'UIApplicationDidEnterBackgroundNotification', argtypes=(ctypes.c_char_p,))\n"
    "_msg(_c, b'postNotificationName:object:', _n, None, restype=None,\n"
    "     argtypes=(ctypes.c_void_p, ctypes.c_void_p))\nresult = 1\n")


def _config(b):
    found = glob.glob(os.path.join(os.path.dirname(b.docs), "Library", "Application Support",
                                   "Blender", "*", "config"))
    assert len(found) == 1, "the bench copy's config folder: %r" % found
    return found[0]


class _OwnPreferences:
    """The copy's saved preferences put aside (and back after); `source` as its userpref.blend,
    or none: a first start."""

    def __init__(self, b, source):
        self.b, self.source = b, source

    def __enter__(self):
        b = self.b
        self.config = _config(b)
        self.aside = os.path.join(b.run, "preferences_aside")
        shutil.rmtree(self.aside, ignore_errors=True)
        os.makedirs(self.aside)
        b.quit()
        for path in glob.glob(os.path.join(self.config, "userpref*.blend")):
            shutil.move(path, os.path.join(self.aside, os.path.basename(path)))
        if self.source:
            shutil.copy(self.source, os.path.join(self.config, "userpref.blend"))
        b.launch()
        time.sleep(3.0)
        return self

    def relaunch(self, save=True):
        """As a person leaves the app (the app saves its preferences as it goes to the
        background) and starts it again."""
        if save:
            self.b.py(self.b._OBJC + BACKGROUND)
            time.sleep(2.0)
        self.b.quit()
        self.b.launch()
        time.sleep(3.0)

    def __exit__(self, *exc):
        b = self.b
        b.quit()
        for path in glob.glob(os.path.join(self.config, "userpref*.blend")):
            os.remove(path)
        for path in glob.glob(os.path.join(self.aside, "userpref*.blend")):
            shutil.move(path, os.path.join(self.config, os.path.basename(path)))
        b.launch()
        return False


FORGET_PLACE = (
    "_d = _msg(_objc.objc_getClass(b'NSUserDefaults'), b'standardUserDefaults')\n"
    "_k = _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', b'sharit.touch.puck',\n"
    "          argtypes=(ctypes.c_char_p,))\n"
    "_msg(_d, b'removeObjectForKey:', _k, restype=None, argtypes=(ctypes.c_void_p,))\n"
    "_msg(_d, b'synchronize')\nresult = 1\n")


def _forget_place(b):
    """The puck's place a person dragged it to, forgotten (as on a new iPad)."""
    b.py(b._OBJC + FORGET_PLACE)


def _shown(b):
    return b.py(PUCK), b.py(ur.PREF)


def _see(b, puck, arrows, what):
    po._keyboard_rule(b, False)  # (The Mac's keyboard hides the puck: shown as on an iPad.)
    try:
        b.wait_until(lambda: bool(po._puck(b)) == puck, timeout=8.0,
                     what="%s: the puck %s" % (what, "shown" if puck else "hidden"))
        b.wait_until(lambda: (len(ur._arrows(b)) == 2) == arrows, timeout=8.0,
                     what="%s: the arrows %s" % (what, "shown" if arrows else "hidden"))
    finally:
        po._keyboard_rule(b, True)


def _dot_frame(b):
    """The puck's dot: its frame (x y w h) in the window, as the app reports it."""
    c = ps._controls(b)
    assert c["collapsed"] and not c["hidden"], "the puck is not its dot: %r" % (c,)
    return tuple(c["group"])


def _flip_both(b):
    """With the person's two switches, the Gizmos popover's Puck and Undo and Redo rows."""
    b.tap(po._puck_row(b), settle=0.6)
    po._close(b)
    b.tap(ur._row(b), settle=0.6)
    po._close(b)


def test_a_first_start_shows_the_puck_as_its_dot_lower_left_and_hides_the_arrows(b):
    _forget_place(b)
    with _OwnPreferences(b, None) as own:
        b.reset(kept=False)
        assert _shown(b) == (True, False), "a first start shows (puck, arrows) %r" % (_shown(b),)
        _see(b, True, False, "a first start")
        # Its dot: lower left, clear of the tool column, in the window's lower part.
        po._keyboard_rule(b, False)
        try:
            dot = _dot_frame(b)
            column = fh._column(b).frame
            wx, wy, ww, wh = fh._window(b)
            print("first start: the puck's dot %r, the column %r, the window %r" % (
                dot, column, (wx, wy, ww, wh)))
            b.picture("puck_dot_first_start")
            assert dot[0] >= column[0] + column[2], "the dot is over the tool column: %r %r" % (
                dot, column)
            assert dot[0] + dot[2] < wx + ww * 0.25, "the dot is not at the left: %r" % (dot,)
            assert dot[1] > wy + wh * 0.6, "the dot is not in the lower part: %r" % (dot,)
            # A person drags the dot to the right: it stays there, and after a relaunch too.
            centre = (dot[0] + dot[2] / 2, dot[1] + dot[3] / 2)
            to = (wx + ww * 0.5, centre[1] - 120.0)
            print("the drag landed on", b.drag(centre, to, ms=500, settle=0.6))
            moved = _dot_frame(b)
            print("dragged to %r: the dot %r" % (to, moved))
            assert abs(moved[0] + moved[2] / 2 - to[0]) < 12, "the drag did not move the dot"
        finally:
            po._keyboard_rule(b, True)
        own.relaunch(save=True)
        b.reset(kept=False)
        po._keyboard_rule(b, False)
        try:
            time.sleep(1.0)
            again = _dot_frame(b)
            print("relaunched: the dot %r" % (again,))
            # (Kept as a fraction of the window, whose height on the Mac bench differs by a few
            # points from launch to launch.)
            assert abs(again[0] - moved[0]) < 8 and abs(again[1] - moved[1]) < 8, (
                "the moved dot went back at the relaunch: %r, was %r" % (again, moved))
            assert abs(again[0] - dot[0]) > 100, "the dot went home at the relaunch: %r" % (again,)
        finally:
            po._keyboard_rule(b, True)
            _forget_place(b)
        assert b.py(fh.EDIT) == "EDIT_MESH"
        fh._reaches_bottom(b, "a first start")


def test_an_earlier_builds_preferences_hide_them_once_then_the_choice_stays(b):
    assert os.path.exists(BEFORE), BEFORE
    with _OwnPreferences(b, BEFORE) as own:
        b.reset(kept=False)
        assert _shown(b) == (True, False), "an earlier build's preferences, first start: %r" % (
            _shown(b),)
        # Both flipped with the switches, the app left and started again: kept.
        _flip_both(b)
        assert _shown(b) == (False, True), "the switches did not flip both: %r" % (_shown(b),)
        own.relaunch()
        b.reset(kept=False)
        assert _shown(b) == (False, True), "flipped, then a relaunch: %r" % (_shown(b),)
        _see(b, False, True, "flipped, relaunched")
        # And back, kept.
        _flip_both(b)
        assert _shown(b) == (True, False), "the switches did not flip both back: %r" % (_shown(b),)
        own.relaunch()
        b.reset(kept=False)
        assert _shown(b) == (True, False), "flipped back, then a relaunch: %r" % (_shown(b),)
        _see(b, True, False, "flipped back, relaunched")

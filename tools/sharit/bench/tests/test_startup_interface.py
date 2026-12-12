# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The interface a launch starts in, and switching to Desktop right after a launch (the user,
12-10, for the TestFlight build; a tester: "Ideally, I'd love for Blender to launch in desktop mode
by default. I've tried saving my preferences, but whenever I launch the app and switch to desktop
mode, it crashes. The only workaround I've found is to open one of my existing saved files and
then switch").

- Preferences > Interface > Startup Interface: Touch the first launch ever; Desktop, once a person
  picks it, every launch until they pick Touch again. Kept in `startup_interface.txt` in Blender's
  config directory (Library/Application Support: an app update keeps it), apart from each
  interface's own preferences, which a switch swaps.
- A switch to Desktop as a person makes it (Preferences, the "Switch to Desktop?" question's OK)
  right after a launch, after New File and from the factory startup: the app lives, in Desktop.
- A file saved in Touch opens in Desktop, and one saved in Desktop opens in Touch."""

import glob
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import prefs_steps as prefs  # noqa: E402
import test_style_switch as ss  # noqa: E402

STYLE = "result = bpy.context.preferences.view.interface_style"
STARTUP = "result = bpy.context.preferences.view.startup_interface"


def _config(b, name):
    return glob.glob(os.path.join(os.path.dirname(b.docs), "Library", "Application Support",
                                  "Blender", "*", "config", name))


def _relaunch(b):
    """Quit and launch again, as a person does: New File on the welcome sheet when it shows (it
    does with Splash Screen on)."""
    b.quit()
    b.launch()
    end = time.time() + 8.0
    while time.time() < end:
        found = b.find(ident="welcome.new")
        if found and found[0].reachable:
            b.tap(found[0], settle=2.0)
            return
        time.sleep(0.3)


def _reset(b, style="TOUCH"):
    """The bench's reset, Touch's Preferences sheet closed first (the reset taps under it)."""
    if b.find(ident=prefs.SIDEBAR):
        prefs.close_native(b)
    b.reset(style)


def _alive(b, style):
    """Blender answers, in `style`, and a touch on the content leaves it alive."""
    b.wait_until(lambda: b.py(STYLE) == style, timeout=10.0, what="the interface is " + style)
    for _ in range(3):
        b.tap((688, 520), settle=0.4)
    assert b.py("result = len(bpy.context.screen.areas)") > 0
    assert b.alive(), "the app is gone"
    # (A style set by a script within 1.5 s of a press is taken as a person's and asked about
    # first, `preferences_follow_style`: the bench's reset after this waits past that.)
    time.sleep(1.8)


def _person_to_desktop(b):
    """Preferences > Interface > Desktop, and the question's OK, as a person does in Touch."""
    b.py("bpy.context.preferences.active_section = 'INTERFACE'\n")
    prefs.open_native(b)
    segments = sorted(b.find(text="Desktop", cls="SKSegmentView"), key=lambda v: v.frame[1])
    assert segments, "no Desktop in Preferences > Interface"
    b.tap(segments[0], settle=0.8)  # (Interface Style, the first row.)
    assert ss._header_step(b, "dialog:ok") == "pressed"
    _alive(b, "CLASSIC")


def _set_startup(b, style):
    b.py("bpy.context.preferences.view.startup_interface = %r\nresult = 0" % style)


def test_a_first_launch_ever_starts_in_touch(b):
    for f in _config(b, "startup_interface.txt"):
        os.remove(f)
    try:
        _reset(b, "CLASSIC")  # (Desktop used last: a launch still starts in Touch.)
        _relaunch(b)
        assert b.py(STYLE) == "TOUCH"
        assert b.py(STARTUP) == "TOUCH"
    finally:
        _reset(b)


def test_desktop_picked_as_the_startup_interface_starts_every_launch_in_it(b):
    _reset(b)
    try:
        b.py("bpy.context.preferences.active_section = 'INTERFACE'\n")
        prefs.open_native(b)
        segments = sorted(b.find(text="Desktop", cls="SKSegmentView"), key=lambda v: v.frame[1])
        assert len(segments) >= 2, "no Startup Interface row: %r" % (segments,)
        b.tap(segments[-1], settle=0.8)  # (Startup Interface, the second row.)
        b.wait_until(lambda: b.py(STARTUP) == "CLASSIC", what="the startup interface is Desktop")
        assert b.py(STYLE) == "TOUCH", "picking the startup interface switched the interface"
        prefs.close_native(b)
        # Kept where an update keeps it, and outside the preferences.
        files = _config(b, "startup_interface.txt")
        assert files and "Application Support" in files[0], files
        _relaunch(b)
        _alive(b, "CLASSIC")
        # Saving preferences in Desktop, then a launch: still Desktop.
        b.py("import bpy\nbpy.ops.wm.save_userpref()\nresult = 0")
        _relaunch(b)
        _alive(b, "CLASSIC")
        # Back to Touch: the next launch is in Touch.
        _set_startup(b, "TOUCH")
        _relaunch(b)
        _alive(b, "TOUCH")
    finally:
        _set_startup(b, "TOUCH")
        _reset(b)


def test_desktop_right_after_a_launch_does_not_crash(b):
    _reset(b)
    _relaunch(b)
    try:
        _person_to_desktop(b)
    finally:
        _reset(b)


def test_desktop_from_the_factory_startup_does_not_crash(b):
    _reset(b)
    try:
        _person_to_desktop(b)
    finally:
        _reset(b)


def test_desktop_after_file_new_does_not_crash(b):
    _reset(b)
    b.py("import bpy\nbpy.ops.wm.read_homefile(app_template='')\nresult = 0", timeout=60.0)
    time.sleep(1.0)
    try:
        _person_to_desktop(b)
    finally:
        _reset(b)


def test_a_file_saved_in_one_interface_opens_in_the_other(b):
    touch_file = os.path.join(b.run, "saved_in_touch.blend")
    desktop_file = os.path.join(b.run, "saved_in_desktop.blend")
    try:
        _reset(b)
        b.py("import bpy\nbpy.ops.wm.save_as_mainfile(filepath=%r)\nresult = 0" % touch_file,
             timeout=60.0)
        _reset(b, "CLASSIC")
        b.py("import bpy\nbpy.ops.wm.open_mainfile(filepath=%r)\nresult = 0" % touch_file,
             timeout=60.0)
        time.sleep(1.5)
        _alive(b, "CLASSIC")
        b.py("import bpy\nbpy.ops.wm.save_as_mainfile(filepath=%r)\nresult = 0" % desktop_file,
             timeout=60.0)
        _reset(b)
        b.py("import bpy\nbpy.ops.wm.open_mainfile(filepath=%r)\nresult = 0" % desktop_file,
             timeout=60.0)
        time.sleep(1.5)
        _alive(b, "TOUCH")
        assert b.find(text="Undo", cls="SKButton"), "the Touch frame is not there"
    finally:
        _reset(b)

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Every launch starts in the Touch style (the user, 12-07: "Touch should be default start
interface every time ... no matter what, you save the file as it always starts in touch. And if
they want to go to another interface, they can. But touch is default start interface").

`wm_ios_native_ui.cc`, `preferences_follow_style`: on its first turn the app switches to Touch's
preferences whatever style the saved ones have (the style left last keeps its own beside them). A
.blend holds no style, so opening one changes nothing. Here: the style switched to -=S=- (or
Desktop), which writes it into the saved preferences, and a file saved in it; the app quit and
launched again: Touch; the file opened: still Touch; switching to that style again in the session
works as before."""

import os
import time

STYLE = "result = bpy.context.preferences.view.interface_style"


def _relaunch_in(b, style):
    path = os.path.join(b.docs, "start_in_touch_%s.blend" % style.lower())
    try:
        os.remove(path)
    except FileNotFoundError:
        pass
    b.reset(style)
    assert b.py(STYLE) == style, "the switch to %s didn't take" % style
    # (The switch saved the preferences, with this style: `preferences_swap`.)
    # A mark of this file (a name: -=S=- starts in Sculpt Mode, where nothing can be added).
    b.py("bpy.data.objects[0].name = 'StartInTouchMark'\n"
         "bpy.ops.wm.save_as_mainfile(filepath=%r)\nresult = 1" % path)
    assert os.path.exists(path), "the file wasn't saved"
    b.quit()
    b.launch()
    b.wait_until(lambda: b.py(STYLE) == "TOUCH", timeout=10.0,
                 what="the launch in Touch (it is %s)" % b.py(STYLE))
    # Settled: still Touch a moment later (no switch back to the saved style).
    time.sleep(1.5)
    assert b.py(STYLE) == "TOUCH", b.py(STYLE)
    # The file saved in the other style opens in Touch.
    b.py("bpy.ops.wm.open_mainfile(filepath=%r)\nresult = 1" % path)
    b.wait_until(lambda: "StartInTouchMark" in b.py("result = [o.name for o in bpy.data.objects]"),
                 what="the file open")
    time.sleep(1.0)
    assert b.py(STYLE) == "TOUCH", "opening the file changed the style to %s" % b.py(STYLE)
    # Switching to that style in the session still works.
    b.reset(style)
    assert b.py(STYLE) == style, "switching to %s in the session didn't work" % style
    b.reset("TOUCH")
    os.remove(path)


def test_after_sharit_and_a_saved_file_a_launch_starts_in_touch(b):
    _relaunch_in(b, "NATIVE_IOS")


def test_after_desktop_and_a_saved_file_a_launch_starts_in_touch(b):
    _relaunch_in(b, "CLASSIC")

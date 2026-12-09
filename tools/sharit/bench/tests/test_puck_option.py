# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's puck (Shift, Alt, Ctrl and the Quick Menu, lower left) shown or hidden by the person
(the user, 12-06: "I want to be able to turn it off and not use it if I don't need it, because I'm
going to be using the Joy-Con instead of the puck ... But I want it there for people who aren't
using the Joy-Con").

The option is a row of the Gizmos popover, which a hold on the 3D view row's Show Gizmo opens
(interface's header-hold, 12-05): "Puck", Blender's preference `show_touch_puck` (`rna_userdef.cc`,
`UserDef_InterfaceStyle.flag`, kept with the preferences; on by default). The puck reads it at
each refresh (`sharit_touch_layout.mm`, `SKPuck.userHidden`, which a hardware keyboard's own
hiding doesn't undo)."""

import os
import time

PREF = "result = bpy.context.preferences.view.show_touch_puck"


def _puck(b):
    return [v for v in b.find(cls="SKPuck") if v.get("vis", [0, 0, 0, 0])[2] > 0]


def _gizmo_button(b):
    found = [v for v in b.find(text="Show Gizmo") if v.cls.endswith("Button") and v.frame[1] < 120]
    assert found, "no Show Gizmo button in the 3D view's row"
    return found[0]


def _close(b):
    b.tap(b.view3d_point(0.3, 0.85), settle=0.6)


def _puck_row(b):
    """The popover's "Puck" control (a switch of Blender's panel, as the native popover lays it
    out)."""
    b.long_press(_gizmo_button(b), ms=800, settle=0.6)
    b.wait_for(text="Puck", timeout=6.0)
    rows = [v for v in b.find(text="Puck") if v.get("ctl") and v.reachable]
    assert rows, "the Puck row can't be touched: %r" % b.find(text="Puck")
    return rows[0]


# The puck hides itself while a hardware keyboard is attached (`SKPuck.hidesWithHardwareKeyboard`),
# and the Mac the bench runs on has one: for this test that rule is off, as on an iPad without a
# keyboard, by the app's own development request (`touch_puck_request` "show"/"hide",
# `sharit_touch_layout.mm`). The option under test, `userHidden`, hides it whatever the keyboard.
def _keyboard_rule(b, on):
    """The request sent, and sent again if no answer comes (the app reads it every half second
    from its Touch layout, which a fresh launch builds a moment after it answers scripts)."""
    out = os.path.join(b.docs, "run", "touch_puck.txt")
    for _ in range(3):
        tag = "po%d" % int(time.time() * 1000)
        b._write(os.path.join(b.docs, "touch_puck_request"), "%s|%s" % (tag, "hide" if on else "show"))
        end = time.time() + 5.0
        while time.time() < end:
            try:
                with open(out) as f:
                    if ("done %s" % tag) in f.read():
                        return
            except OSError:
                pass
            time.sleep(0.1)
    raise AssertionError("the puck's keyboard rule %s: no answer" % ("on" if on else "off"))


def test_the_puck_option_hides_and_shows_the_puck_and_is_kept(b):
    """The Gizmos popover's Puck off: the puck goes, and the preferences are marked changed, so
    the app's save on going to the background (`WM_ios_app_entered_background`, as Blender saves
    them on quit; iOS ends apps without a quit) keeps the choice. (Not by saving and relaunching
    here: the bench's copies are shared, and a test that saved its preferences left the next run
    in another interface style, 12-06.) On again: the puck is back."""
    _keyboard_rule(b, False)
    b.wait_until(lambda: bool(_puck(b)), timeout=10.0, what="the puck shown (no keyboard rule)")
    assert b.py(PREF) is True, "the option is off to begin with"
    try:
        b.py("bpy.context.preferences.is_dirty = False")
        b.tap(_puck_row(b), settle=0.6)
        b.wait_until(lambda: b.py(PREF) is False, what="show_touch_puck off")
        assert b.py("result = bpy.context.preferences.is_dirty"), \
            "the change is not marked for the preferences' save"
        _close(b)
        b.wait_until(lambda: not _puck(b), what="the puck gone")
        b.tap(_puck_row(b), settle=0.6)
        b.wait_until(lambda: b.py(PREF) is True, what="show_touch_puck on")
        _close(b)
        b.wait_until(lambda: bool(_puck(b)), timeout=10.0, what="the puck back")
    finally:
        b.py("bpy.context.preferences.view.show_touch_puck = True")
        _keyboard_rule(b, True)

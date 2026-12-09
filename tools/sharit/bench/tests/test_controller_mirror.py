# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The controller's right side mirrors its left (the user, 12-07: "the right-hand side of the
controller is a direct mirror with the same mappings. So instead of L1 and L2, it would be R1 and
R2. It would be R3 to click, and ... the right-hand side analog stick ... and it would be the
right-hand buttons ... if someone's left-handed"). `GHOST_SystemIOS.mm`, `mirror_right_side`:
R1 = L1, R2 = L2, R3 = L3, the right stick = the left, the face diamond by position = the D-pad
(top Up, right Right, bottom Down, left Left); with a pie open the face buttons keep their own
jobs (A picks).

By the bench's stand-in controller (`b.gamepad`: the state every controller iPadOS knows, and the
Switch 2 driver, arrive in), judged as the left side's own tests judge it (`test_pie.py`:
the meters, the orbit; `test_puck_joycon_layout.py`: the held keys, the Quick Menu)."""

import time

import sculpt_steps as s
import test_pie as pie
import test_puck_joycon_layout as layout


def test_r1_r2_and_both_show_the_same_meters_as_l1_l2_and_both(b):
    """R1: Size (as L1), R2: Falloff (as L2), both: Strength (as both), shown while held."""
    pie._scene(b, s.TOUCH)
    try:
        b.gamepad()
        for hold, key in (({"buttons": ("r1",)}, "Size"), ({"r2": 1.0}, "Falloff"),
                          ({"buttons": ("r1",), "r2": 1.0}, "Strength")):
            b.gamepad(release=False, **hold)
            b.wait_for(text=key, cls="UILabel", timeout=5.0)
            b.gamepad()
            b.wait_gone(text=key, cls="UILabel", timeout=5.0)
    finally:
        b.gamepad_off()


def test_the_right_stick_orbits_the_view_as_the_left_does(b):
    pie._scene(b, s.TOUCH)
    before = b.py(pie.VIEW)
    try:
        b.gamepad()
        b.gamepad(right_stick=(1.0, 0.0), hold=0.8)
        after = b.py(pie.VIEW)
        assert pie._turned(before, after) > 0.01, (before, after)
    finally:
        b.gamepad_off()


def test_the_face_buttons_hold_the_d_pads_keys_by_position(b):
    """Top (Y) as Up, right (B) as Right, bottom (A) as Down: the same keys held."""
    try:
        b.gamepad()
        b.py(layout.PROBE)
        time.sleep(0.4)
        for face, want in (("y", [True, False, False]), ("b", [False, True, False]),
                           ("a", [False, False, True])):
            b.gamepad(buttons=(face,), release=False)
            b.wait_until(lambda: b.py(layout.SEEN) == [want] * 3, timeout=5.0,
                         what="%s holding %r (seen %r)" % (face, want, b.py(layout.SEEN)))
        b.gamepad()
        b.wait_until(lambda: b.py(layout.SEEN) == [[False, False, False]] * 3, what="all let go")
    finally:
        b.gamepad_off()


def test_the_left_face_button_opens_the_quick_menu_as_d_pad_left(b):
    try:
        b.gamepad()
        assert not [v for v in b.views() if v.cls in b.POPUP_CLASSES], "a popup is open already"
        b.gamepad(buttons=("x",), hold=0.12)
        b.wait_until(lambda: [v for v in b.views() if v.cls in b.POPUP_CLASSES] or
                     [x for x in b.blender_ui() if not x.get("area")],
                     timeout=5.0, what="the Quick Menu open")
    finally:
        b.tap(b.view3d_point(0.3, 0.85), settle=0.5)
        b.gamepad_off()

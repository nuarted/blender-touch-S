# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's window bar: a game controller's icon while one is connected; a tap (finger or Pencil)
shows its battery in a popover (the user, 12-06; `sharit_gamepad_status.mm`). VoiceOver says the
controller and its battery: "Joy-Con, battery about 90%".

The controller is the bench's stand-in (`b.gamepad`, the controller gamepad navigation reads),
with its battery as a Switch 2 Joy-Con's "Power Info" byte (`power`, the request's own line):
0x20 is level 8 on battery, "About 90%" (8 * 10 / 9 = 8.9, rounded to 10), the byte seen on both
Joy-Cons 12-04 (`test_joycon_battery.py`). The stand-in's name is not a Joy-Con's, so VoiceOver
says its name."""

import os

IDENT = "main.bar.gamepad"
NAME = "SHARiT bench controller"


def _power(b, value):
    b._answered("sharit_gamepad_request", "sharit_gamepad.txt", ["power %d" % value],
                "the controller")


def _icon(b):
    found = [v for v in b.find(ident=IDENT) if v.visible[2] > 0]
    return found[0] if found else None


def test_a_connected_controller_shows_its_icon_and_battery_and_goes_when_disconnected(b):
    b.gamepad_off()
    b.wait_until(lambda: _icon(b) is None, timeout=4.0, what="no controller icon")
    try:
        _power(b, 0x20)
        b.gamepad()
        b.wait_until(lambda: _icon(b), timeout=4.0, what="the controller icon")
        b.wait_until(lambda: _icon(b).get("l") == NAME + ", battery about 90%", timeout=4.0,
                     what="VoiceOver's label: the controller and its battery")

        b.tap(_icon(b), settle=0.6)
        b.wait_for(text="Battery: About 90%", timeout=4.0)
        assert b.find(text=NAME), "the controller's name in its row"

        # Charging now: the shown row follows the driver's reading.
        _power(b, 0x23)
        b.wait_for(text="Battery: About 90% \u00b7 Charging", timeout=4.0)

        b.gamepad_off()
        b.wait_until(lambda: _icon(b) is None, timeout=4.0, what="the icon gone")
        b.wait_gone(text="Battery: About 90% \u00b7 Charging", timeout=4.0)
    finally:
        b.gamepad_off()


def test_the_pencil_opens_the_battery_too(b):
    try:
        _power(b, 0x08)
        b.gamepad()
        b.wait_until(lambda: _icon(b), timeout=4.0, what="the controller icon")
        b.pencil_tap(_icon(b), settle=0.6)
        b.wait_for(text="Battery: About 20% \u00b7 Low", timeout=4.0)
    finally:
        b.gamepad_off()


def _battery(b, level, state):
    b._answered("sharit_gamepad_request", "sharit_gamepad.txt",
                ["battery %.3f %d" % (level, state)], "the controller")


def test_any_controller_shows_its_own_battery_or_says_it_has_none(b):
    """The user, 12-07: "when any controller is connected, the icon will be on there and it will
    display battery level if supported. If not ... say battery level not supported". A
    controller iPadOS knows reports its own (`GCController.battery`: a level and a state); one
    that reports none says so."""
    b.gamepad_off()
    try:
        # A controller iPadOS knows, at 80 % and charging.
        _power(b, -1)
        _battery(b, 0.8, 1)
        b.gamepad()
        b.wait_until(lambda: _icon(b), timeout=4.0, what="the controller icon")
        b.tap(_icon(b), settle=0.6)
        b.wait_for(text="Battery: About 80% · Charging", timeout=4.0)
        b.tap(b.view3d_point(0.3, 0.85), settle=0.5)
        # One that reports none.
        _battery(b, -1.0, -1)
        b.wait_until(lambda: _icon(b), timeout=4.0, what="the controller icon")
        b.tap(_icon(b), settle=0.6)
        b.wait_for(text="Battery level not supported", timeout=4.0)
        b.tap(b.view3d_point(0.3, 0.85), settle=0.5)
    finally:
        b.gamepad_off()
    b.wait_until(lambda: _icon(b) is None, timeout=4.0, what="no controller, no icon")

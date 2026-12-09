# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The puck and its on-screen controller light up what a game controller holds (the user, 12-07:
"If I have a Joy-Con connected and I have the puck turned on and the interface is showing, I want
the Joy-Con to light up on the screen when I'm using it ... So if I'm doing instructional
tutorials, the viewer can see what I'm pressing when I'm pressing it").

`gamepad_tick` (`wm_ios_native_ui.cc`) hands the controller's state, as Blender reads it, to
`touch_pad_mirror` (`sharit_touch_layout.mm`) each turn: D-pad up / right / down / left light the
puck's Shift / Ctrl / Alt / Quick Menu; L1 and L2 light theirs; the left stick moves the on-screen
thumb (and lights it). Here with the bench's made-up controller (`Bench.gamepad`); what is lit and
where the thumb is come from the app's own report (`touch_puck_request` "controls"). Minimized,
nothing lights."""

import time

import test_puck_stick as ps


def _lit(b):
    return ps._controls(b)["lit"]


def test_the_controllers_buttons_light_their_twins_while_held(b):
    """Each held alone: its twin lights, and goes out when let go."""
    try:
        ps._shown(b)
        b.gamepad()
        assert _lit(b) == set(), "lit before anything is held: %r" % _lit(b)
        for buttons, l2, want in ((("up",), 0.0, {"Shift"}), (("right",), 0.0, {"Ctrl"}),
                                  (("down",), 0.0, {"Alt"}), (("l1",), 0.0, {"L1"}),
                                  ((), 1.0, {"L2"}), (("l1",), 1.0, {"L1", "L2"})):
            b.gamepad(buttons=buttons, l2=l2, release=False)
            b.wait_until(lambda: _lit(b) == want, timeout=4.0,
                         what="%r lighting %r (lit %r)" % (buttons or "L2", want, _lit(b)))
            b.gamepad(release=False)
            b.wait_until(lambda: _lit(b) == set(), timeout=4.0,
                         what="%r let go (lit %r)" % (buttons or "L2", _lit(b)))
        # D-pad left: the Quick Menu key (held past the hold time it opens the mode's pie, as the
        # puck's key does; let go at the middle, nothing is picked). (L1 / L2 above set a select
        # mode, and so Edit Mode: the mode is compared with itself.)
        mode = b.py("result = bpy.context.mode")
        b.gamepad(buttons=("left",), release=False)
        b.wait_until(lambda: _lit(b) == {"Quick Menu"}, timeout=4.0,
                     what="left lighting the Quick Menu (lit %r)" % _lit(b))
        b.gamepad(release=False)
        b.wait_until(lambda: _lit(b) == set(), timeout=4.0, what="left let go")
        time.sleep(0.4)
        assert b.py("result = bpy.context.mode") == mode, (
            "letting go picked from the pie: %s, was %s" % (b.py("result = bpy.context.mode"), mode))
    finally:
        b.gamepad_off()
        b.py("bpy.ops.object.mode_set(mode='OBJECT')")
        ps._done(b)


def test_the_on_screen_thumb_follows_the_controllers_stick(b):
    """The stick pushed (0.6 right, 0.4 down): the on-screen thumb stands there (within 3 pt) and
    is lit; let go, back in the middle, out; the click lights it too."""
    try:
        c = ps._shown(b)
        mx, my = ps._mid(c["stick"])
        travel = c["travel"]
        b.gamepad()
        b.gamepad(stick=(0.6, -0.4), release=False)

        def at():
            return ps._mid(ps._controls(b)["thumb"])
        want = (mx + 0.6 * travel, my + 0.4 * travel)  # (Down is +y on screen.)
        b.wait_until(lambda: abs(at()[0] - want[0]) < 3.0 and abs(at()[1] - want[1]) < 3.0,
                     timeout=4.0, what="the thumb at %r (it is at %r)" % (want, at()))
        assert "stick" in _lit(b), _lit(b)
        b.gamepad(release=False)
        b.wait_until(lambda: abs(at()[0] - mx) < 1.0 and abs(at()[1] - my) < 1.0, timeout=4.0,
                     what="the thumb back in the middle (it is at %r)" % (at(),))
        b.wait_until(lambda: "stick" not in _lit(b), timeout=4.0, what="the stick out")
        b.gamepad(buttons=("stick",), release=False)
        b.wait_until(lambda: "stick" in _lit(b), timeout=4.0, what="the click lighting it")
        b.gamepad(release=False)
        b.wait_until(lambda: _lit(b) == set(), timeout=4.0, what="all out")
    finally:
        b.gamepad_off()
        ps._done(b)


def test_minimized_nothing_lights(b):
    """The puck shrunk to its dot: the controller's buttons and stick light nothing."""
    try:
        ps._shown(b)
        b.gamepad()
        c = ps._controls(b, "collapse")
        assert c["collapsed"], c
        b.gamepad(buttons=("up", "l1"), stick=(0.8, 0.0), l2=1.0, release=False)
        time.sleep(0.6)
        assert _lit(b) == set(), "lit while minimized: %r" % _lit(b)
        b.gamepad(release=False)
        c = ps._controls(b, "expand")
        b.wait_until(lambda: _lit(b) == set(), timeout=4.0, what="nothing lit after expanding")
    finally:
        b.gamepad_off()
        ps._done(b)

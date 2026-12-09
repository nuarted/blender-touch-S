# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The puck's on-screen controller (the user, 12-07: "above the puck, I want a circle the same size
as the puck ... an on touchscreen analog stick ... that would work exactly as the analog stick on
the Joy-Con works ... And above that ... two buttons that ... mimic ... the L1 and L2 button ... L1
... on the right hand side, and then the L2 ... on the left hand side ... so anybody with the
touchscreen could have the same controls and functionality as someone with the Joy-Con").

`SKPuckControls` (the kit), the puck's `accessoryView` (`SKPuck`), shown while the puck is
expanded; what it does goes into the controller's state where every reader of the controller
reads it (`GHOST_ISystem::getGamepadState`, `GHOST_iosTouchPadSet`). So each test does by touch
what a test of the controller does with the bench's made-up controller (`Bench.gamepad`), and
judges by the same outcome: the view turned as far, the same select mode, the same meter. The
frames come from the app's own development request (`touch_puck_request` "controls")."""

import math
import os
import time

VIEW = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
        "         key=lambda a: a.width * a.height)\n"
        "_v = _a.spaces.active.region_3d\n"
        "result = {'rotation': list(_v.view_rotation), 'location': list(_v.view_location),\n"
        "          'distance': _v.view_distance}\n")
SET_VIEW = ("_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
            "         key=lambda a: a.width * a.height)\n"
            "_v = _a.spaces.active.region_3d\n"
            "_v.view_rotation = %r\n_v.view_location = %r\n_v.view_distance = %r\n"
            "_a.tag_redraw()\nresult = 1\n")
SELECT_MODE = "result = list(bpy.context.tool_settings.mesh_select_mode)\n"
NAV_ON = "result = bpy.context.preferences.inputs.gamepad_navigation.use_gamepad\n"


def _request(b, what):
    """Sends `touch_puck_request` and returns the app's answer (sent again if none comes: the
    app reads it every half second from its Touch layout)."""
    out = os.path.join(b.docs, "run", "touch_puck.txt")
    for _ in range(3):
        tag = "ps%d" % int(time.time() * 1000)
        b._write(os.path.join(b.docs, "touch_puck_request"), "%s|%s" % (tag, what))
        end = time.time() + 5.0
        while time.time() < end:
            try:
                with open(out) as f:
                    text = f.read()
            except OSError:
                text = ""
            if ("done %s" % tag) in text:
                for line in text.splitlines():
                    if line.startswith("[puck] %s " % tag):
                        return line.split(": ", 1)[1]
            time.sleep(0.1)
    raise AssertionError("the puck's %s: no answer" % what)


def _controls(b, what="controls"):
    """The on-screen controller as the app reports it: flags, and frames (x, y, w, h) in the
    window."""
    words = _request(b, what).split("|")
    out = {}
    for w in words[0].split():
        k, v = w.split("=")
        out[k] = v == "1"
    for w in words[1:]:
        k, v = w.split("=", 1)
        if k == "lit":  # (Names: what is lit now, "_" for a space.)
            out[k] = {x.replace("_", " ") for x in v.split(",") if x}
            continue
        nums = [float(x) for x in v.split()]
        out[k] = nums if len(nums) > 1 else nums[0]
    return out


def _mid(r):
    return r[0] + r[2] / 2.0, r[1] + r[3] / 2.0


def _overlap(r, s):
    return not (r[0] + r[2] <= s[0] or s[0] + s[2] <= r[0] or
                r[1] + r[3] <= s[1] or s[1] + s[3] <= r[1])


def _shown(b):
    """The puck shown as on an iPad without a keyboard (the Mac bench has one, which hides it),
    expanded; its controller's frames once laid out."""
    _request(b, "show")
    b.wait_until(lambda: _controls(b, "expand")["shown"], timeout=8.0,
                 what="the puck's controller shown")
    time.sleep(0.4)
    return _controls(b)


def _done(b):
    _request(b, "expand")
    _request(b, "hide")


def _hold(b, fingers, ms):
    """Fingers that each go down at their place (`(x, y)`, or `((x0, y0), (x1, y1))`: down at the
    first, moved to the second in 100 ms), rest there for `ms`, and lift together."""
    samples = []
    for n, where in enumerate(fingers, start=1):
        start, end = (where if isinstance(where[0], (tuple, list)) else (where, where))
        samples.append((0, n, "b", start[0], start[1]))
        for i in range(1, 7):
            t = i / 6.0
            samples.append((int(100 * t), n, "m", start[0] + (end[0] - start[0]) * t,
                            start[1] + (end[1] - start[1]) * t))
        for t in range(116, 100 + ms, 16):
            samples.append((t, n, "m", end[0], end[1]))
        samples.append((100 + ms, n, "e", end[0], end[1]))
    samples.sort(key=lambda s: s[0])
    b.touch(samples)


def test_the_expanded_puck_shows_the_stick_and_l2_l1_above_it(b):
    """Expanded, the puck has above it a stick as wide as itself and above that L2 on the left
    and L1 on the right, each at least 44 pt tall, none of it over Undo and Redo; shrunk to its
    dot, all of that goes, and comes back when it grows again."""
    try:
        c = _shown(b)
        puck, stick, l1, l2 = c["puck"], c["stick"], c["l1"], c["l2"]
        assert abs(stick[2] - puck[2]) < 1.0, ("the stick isn't the puck's size", stick, puck)
        assert abs(_mid(stick)[0] - _mid(puck)[0]) < 1.0, ("the stick isn't over the puck", c)
        assert stick[1] + stick[3] <= puck[1] + 0.5, ("the stick isn't above the puck", c)
        assert l2[1] + l2[3] <= stick[1] + 0.5 and l1[1] + l1[3] <= stick[1] + 0.5, c
        assert _mid(l2)[0] < _mid(stick)[0] < _mid(l1)[0], ("L2 left, L1 right", l2, l1)
        assert min(l1[3], l2[3], l1[2], l2[2]) >= 44.0, ("under 44 pt", l1, l2)
        assert not _overlap(c["group"], c["undo"]), ("over Undo", c["group"], c["undo"])
        # The labels a person (and VoiceOver) reads.
        names = {v.text for v in b.find(cls="UILabel") if v.text in ("L1", "L2")}
        assert names == {"L1", "L2"}, names

        c = _controls(b, "collapse")
        assert c["collapsed"] and not c["shown"], c
        b.wait_until(lambda: _controls(b)["alpha"] < 0.01, what="the controller faded")
        c = _controls(b, "expand")
        assert c["shown"] and not c["collapsed"], c
        b.wait_until(lambda: _controls(b)["alpha"] > 0.99, what="the controller back")
    finally:
        _done(b)


def test_the_puck_option_off_hides_the_controller_too(b):
    """Gizmos > Puck off (Blender's preference `show_touch_puck`): the stick and L1 / L2 go with
    the puck."""
    try:
        _shown(b)
        b.py("bpy.context.preferences.view.show_touch_puck = False")
        b.wait_until(lambda: _controls(b)["hidden"], timeout=5.0, what="the puck hidden")
        c = _controls(b)
        assert not c["shown"], c
        assert not [v for v in b.find(cls="UILabel") if v.text in ("L1", "L2")
                    and v.get("vis", [0, 0, 0, 0])[2] > 0], "L1 / L2 still shown"
    finally:
        b.py("bpy.context.preferences.view.show_touch_puck = True\n"
             "bpy.context.preferences.is_dirty = False")
        _done(b)


def _angle(r0, r1):
    d = abs(sum(x * y for x, y in zip(r0["rotation"], r1["rotation"])))
    return 2.0 * math.acos(min(1.0, d))


def test_the_on_screen_stick_orbits_the_view_as_the_controllers_stick(b):
    """The same push (0.7 to the right) for the same time turns the view as far and the same way,
    by the controller's stick and by a thumb on the on-screen stick; let go, it stays."""
    assert b.py(NAV_ON) is True, "gamepad navigation is off"
    try:
        c = _shown(b)
        start = b.py(VIEW)

        b.gamepad(stick=(0.7, 0.0), hold=0.8, settle=0.4)
        b.gamepad_off()
        by_pad = b.py(VIEW)
        b.py(SET_VIEW % (start["rotation"], start["location"], start["distance"]))
        time.sleep(0.4)
        assert _angle(start, b.py(VIEW)) < 1e-3, "the view didn't go back"

        mx, my = _mid(c["stick"])
        travel = c["travel"]
        _hold(b, [((mx, my), (mx + 0.7 * travel, my))], 800)
        time.sleep(0.4)
        by_touch = b.py(VIEW)
        a_pad, a_touch = _angle(start, by_pad), _angle(start, by_touch)
        assert a_pad > 0.05, ("the controller's stick didn't turn the view", a_pad)
        assert a_touch > 0.05, ("the on-screen stick didn't turn the view", a_touch)
        assert 0.6 < a_touch / a_pad < 1.6, ("not as far", a_pad, a_touch)
        assert _angle(by_pad, by_touch) < 0.5 * a_pad, ("not the same way", by_pad, by_touch)
        time.sleep(0.5)
        assert _angle(by_touch, b.py(VIEW)) < 1e-4, "the view goes on turning after the lift"
        assert not _controls(b)["collapsed"], "the stick's touch shrank the puck"
    finally:
        b.gamepad_off()
        _done(b)


def test_l1_l2_by_touch_pick_the_select_mode_in_edit_mode(b):
    """In Edit Mode, held on the screen as on the controller: L1 vertex, L1 with L2 (two fingers)
    edge, L2 face."""
    try:
        c = _shown(b)
        b.py("bpy.ops.object.mode_set(mode='EDIT')\nbpy.ops.mesh.select_mode(type='FACE')")
        b.wait_until(lambda: b.py("result = bpy.context.mode") == "EDIT_MESH", what="Edit Mode")
        l1, l2 = _mid(c["l1"]), _mid(c["l2"])
        _hold(b, [l1], 500)
        b.wait_until(lambda: b.py(SELECT_MODE) == [True, False, False], what="vertex select")
        _hold(b, [l1, l2], 500)
        b.wait_until(lambda: b.py(SELECT_MODE) == [False, True, False], what="edge select")
        _hold(b, [l2], 500)
        b.wait_until(lambda: b.py(SELECT_MODE) == [False, False, True], what="face select")
    finally:
        b.py("bpy.ops.object.mode_set(mode='OBJECT')")
        _done(b)


BRUSH_VALUES = ("_p = bpy.context.tool_settings.sculpt\n_b = _p.brush\n"
                "_u = _p.unified_paint_settings\n"
                "result = {'size': (_u.size if _b.use_unified_size else _b.size),\n"
                "          'strength': (_u.strength if _b.use_unified_strength else _b.strength),\n"
                "          'hardness': _b.hardness}\n")


def test_l1_held_and_the_stick_by_touch_set_the_size_meter_as_the_controllers(b):
    """In Sculpt Mode, L1 held on the screen brings up the Size meter as the controller's L1 does;
    the thumb then on the stick, pushed right, makes the brush larger, as the controller's stick
    does. (The meter's capture, over everything while it is up, leaves the stick's touch to it.)"""
    try:
        c = _shown(b)
        b.py("bpy.ops.object.mode_set(mode='SCULPT')")
        b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
        time.sleep(0.5)
        before = b.py(BRUSH_VALUES)
        l1 = _mid(c["l1"])
        mx, my = _mid(c["stick"])
        travel = c["travel"]
        # L1 down first; the thumb on the stick once the meter is up; both lift together.
        samples = [(0, 1, "b", l1[0], l1[1])]
        for t in range(16, 1500, 16):
            samples.append((t, 1, "m", l1[0], l1[1]))
        samples.append((1500, 1, "e", l1[0], l1[1]))
        samples.append((500, 2, "b", mx, my))
        for i in range(1, 7):
            samples.append((500 + int(100 * i / 6.0), 2, "m", mx + travel * i / 6.0, my))
        for t in range(616, 1500, 16):
            samples.append((t, 2, "m", mx + travel, my))
        samples.append((1500, 2, "e", mx + travel, my))
        samples.sort(key=lambda s: s[0])
        b.touch(samples)
        time.sleep(0.6)
        after = b.py(BRUSH_VALUES)
        assert after["size"] > before["size"], (before, after)
        assert after["strength"] == before["strength"], (before, after)
        b.wait_gone(text="Size", cls="UILabel")
    finally:
        b.py("bpy.ops.object.mode_set(mode='OBJECT')")
        _done(b)

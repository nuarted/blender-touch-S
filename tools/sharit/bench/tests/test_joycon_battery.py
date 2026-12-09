# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Preferences > Navigation > Gamepad shows the battery of the Switch 2 Joy-Con SHARiT is
connected to: its own level, and whether it charges, in words. The level is read only while that
panel shows, since reading it pauses the controller's input for a moment.

The sources:
- The level: Nintendo's default input report (0x07 L, 0x08 R), its "Power Info" byte at offset
  1: bit 0 external power, bit 1 charging, bits 2-5 the level 0-9 (ndeadly/
  switch2_controller_research, `hid_reports.md`). Seen on both Joy-Cons 12-04 (the Joy-Con
  Status session, USB and BLE): 0x23 (external power, charging, level 8), then 0x20 (level 8).
- Over BLE a Joy-Con streams one input report at a time: turning the default report on stops
  report 0x05, SHARiT's input (iPad, 12-04). So the driver (`GHOST_Switch2ControllerIOS.mm`,
  `BatterySampler`): with the panel shown, the default report on; at its first report, off, and
  0x05 off and on again; no 0x05 within 1 s, asked again, three tries, then "lost". A sample at
  once when the panel shows, then every 60 s. Back to 0x05 at once when the panel no longer
  shows, the app goes to the background or quits; a disconnect forgets it all.
- The line (`space_userpref.py`, `USERPREF_PT_navigation_gamepad.battery_text`): "Battery: About
  N%" with N = level / 9 rounded to 10, then " · Charging" (bit 1), " · Charged" (bit 0 and level
  9), " · Plugged In, Not Charging" (bit 0 below 9) or " · Low" (on battery, 20 % or less);
  "Battery: Reconnect the controller" when input did not come back.

The driver is driven through its bench link (`_sharit_frame.switch2_bench`): no peripheral, the
switches it asks for written down, time a clock of the bench's own, the reports bytes in the
layouts above. 0x20 and 0x23 are the bytes seen on the Joy-Cons; the others are made to the bit
layout (no Joy-Con at those levels was at hand)."""

import prefs_steps as prefs

JOYCON_L, JOYCON_R, PRO = 0x2067, 0x2066, 0x2069
BACK = "status_off input_off input_on"
SWITCHES = {"status_on", "status_off", "input_off", "input_on"}

# (Power Info, the line). Level 8: 8 * 10 / 9 = 8.9 -> 90 %; 2 -> 2.2 -> 20 %; 4 -> 4.4 -> 40 %.
CASES = [
    (0x20, "Battery: About 90%"),                                # level 8, on battery (seen)
    (0x23, "Battery: About 90% · Charging"),                     # level 8, power, charging (seen)
    (0x08, "Battery: About 20% · Low"),                          # level 2
    (0x00, "Battery: About 0% · Low"),                           # level 0
    (0x25, "Battery: About 100% · Charged"),                     # level 9, power, not charging
    (0x11, "Battery: About 40% · Plugged In, Not Charging"),     # level 4, power, not charging
]

PAD = "import _bpy\nresult = _bpy._gamepad_state()\n"
SECTION = "result = bpy.context.preferences.active_section"


def _input_report():
    """A report 0x05: 0x3C bytes, the sticks at their centre (00 08 80 at 0x0A and 0x0D)."""
    r = bytearray(0x3C)
    r[0x0A:0x0D] = b"\x00\x08\x80"
    r[0x0D:0x10] = b"\x00\x08\x80"
    return bytes(r)


def _status_report(power, counter=1):
    """A default report: byte 0 a counter, byte 1 Power Info (the rest left at zero)."""
    r = bytearray(0x40)
    r[0] = counter & 0xFF
    r[1] = power
    return bytes(r)


def _bench(b, op, value=0.0, report=None):
    return b.py("import _sharit_frame\nresult = _sharit_frame.switch2_bench(%r, %r, %r)\n"
                % (op, float(value), report))


class Link:
    """The bench link, with every switch the driver asked for kept in order (the panel's own
    timer may ask between two of the test's calls)."""

    def __init__(self, b, pid=JOYCON_L):
        self.b = b
        self.switches = []
        self.last = self.op("link", pid)

    def op(self, op, value=0.0, report=None):
        r = _bench(self.b, op, value, report)
        # (The driver's notes for the log, "note:..." with spaces, are left out: switches only.)
        words = [w for w in r["switches"].split(" ") if w in SWITCHES]
        self.switches += words
        self.last = r
        return r

    def take(self):
        s, self.switches = " ".join(self.switches), []
        return s

    def to_status(self):
        """A sample asked for: the panel shown after not showing."""
        self.op("want", 0)
        self.take()
        r = self.op("want", 1)
        assert r["mode"] == "Status" and self.take() == "status_on", (r, self.switches)

    def close(self):
        _bench(self.b, "unlink")


def test_a_sample_switches_to_the_default_report_and_back_on_every_way_out(b):
    b.reset()
    link = Link(b)
    try:
        assert link.last["mode"] == "Input" and link.last["power_info"] == -1, link.last
        # Shown: the default report on, input at rest; a late 0x05 changes nothing.
        link.to_status()
        assert b.py(PAD)["connected"], "the controller looks gone while its level is read"
        link.op("input", report=_input_report())
        assert link.last["mode"] == "Status", link.last
        # Its report: the level kept, 0x05 on again; the first 0x05 ends the switch.
        r = link.op("status", report=_status_report(0x23))
        assert r["mode"] == "Back" and r["power_info"] == 0x23 and link.take() == BACK, r
        assert link.op("input", report=_input_report())["mode"] == "Input"
        assert b.py(PAD)["power_info"] == 0x23

        # Every way out while the default report streams: back to 0x05 at once.
        for way in ("want", "background", "terminate"):
            link.to_status()
            r = link.op(way, 0)
            assert r["mode"] == "Back" and link.take() == BACK, (way, r)
            assert link.op("input", report=_input_report())["mode"] == "Input", way
            link.op("foreground")
        # No default report comes: back after 2 s anyway.
        link.to_status()
        link.op("want", 1)
        link.op("tick", 2.5)
        assert link.last["mode"] == "Back" and link.take() == BACK, link.last
        link.op("input", report=_input_report())
        # A disconnect while it streams: all forgotten (a reconnect starts on 0x05).
        link.to_status()
        r = link.op("unlink")
        assert r["mode"] == "Input" and r["power_info"] == -1, r
        assert not b.py(PAD).get("connected")
        # The Pro Controller (no default report known): never switched.
        link = Link(b, PRO)
        link.op("want", 1)
        assert link.last["mode"] == "Input" and link.take() == "", link.last
    finally:
        link.close()


def test_input_that_does_not_come_back_is_asked_for_again_then_said(b):
    b.reset()
    link = Link(b)
    try:
        link.to_status()
        link.op("status", report=_status_report(0x20))
        assert link.take() == BACK
        # No 0x05: asked again after 1 s, twice; then lost, and the line says so.
        for _ in range(2):
            link.op("want", 1)
            r = link.op("tick", 1.1)
            assert r["mode"] == "Back" and link.take() == BACK, r
        link.op("want", 1)
        r = link.op("tick", 1.1)
        assert r["mode"] == "Lost" and r["lost"] and link.take() == "", r
        pad = b.py(PAD)
        assert pad.get("connected") and pad["battery_lost"], pad
        line = b.py("import _bpy\nfrom bl_ui.space_userpref import USERPREF_PT_navigation_gamepad as P\n"
                    "result = P.battery_text(_bpy._gamepad_state())\n")
        assert line == "Battery: Reconnect the controller", line
        # Its input back: all well again.
        r = link.op("input", report=_input_report())
        assert r["mode"] == "Input" and not r["lost"] and not b.py(PAD)["battery_lost"], r
    finally:
        link.close()


def test_the_level_is_read_once_then_every_minute_while_shown(b):
    b.reset()
    link = Link(b)
    try:
        link.to_status()
        link.op("status", report=_status_report(0x20))
        link.op("input", report=_input_report())
        link.take()
        # Shown on (renewed each 2 s): nothing for 58 s, then a sample at 60.
        for _ in range(29):
            link.op("tick", 2.0)
            link.op("want", 1)
        assert link.take() == "", "a sample before its minute"
        link.op("tick", 2.5)
        link.op("want", 1)
        assert link.last["mode"] == "Status" and link.take() == "status_on", link.last
    finally:
        link.close()


def _gamepad_labels(b):
    return [but.get("text", "") for block in b.blender_ui()
            if block.get("panel") == "USERPREF_PT_navigation_gamepad"
            for but in block.get("buttons", [])]


def _battery_line(b):
    lines = [t for t in _gamepad_labels(b) if t.startswith("Battery")]
    return lines[0] if lines else None


def _native_lines(b):
    """Touch's native Preferences > Navigation > Gamepad (since 12-07): its two live lines
    (`sharit_gamepad_status.mm`), the connection and the battery."""
    out = []
    for ident in ("prefs.gamepad.connection", "prefs.gamepad.battery"):
        found = [v for v in b.find(ident=ident, shown=False) if v.text and v.frame[2] > 0]
        if found:
            out.append(found[0].text)
    return out


def _check_cases(b, link, native=False):
    lines = _native_lines if native else _gamepad_labels
    battery = lambda: next((t for t in lines(b) if t.startswith("Battery")), None)
    for power, line in CASES:
        link.op("status", report=_status_report(power))
        link.op("input", report=_input_report())
        b.wait_until(lambda: battery() == line, timeout=4.0,
                     what="%r for Power Info 0x%02x (shown: %r)" % (line, power, lines(b)))
        assert "Connected: Joy-Con 2 (L)" in lines(b), lines(b)


def _open_navigation_touch(b):
    # (Navigation is native since 12-07: the sheet's own page, its Gamepad lines live.)
    prefs.open_native(b)
    prefs.show_section(b, "Navigation")
    b.wait_until(lambda: b.py(SECTION) == "NAVIGATION", timeout=4.0, what="Navigation shown")
    b.wait_until(lambda: _native_lines(b), timeout=4.0, what="the Gamepad lines shown")


def test_in_touch_the_panel_reads_the_level_while_it_shows_and_lets_go_when_closed(b):
    b.reset()
    section = b.py(SECTION)
    link = Link(b)
    try:
        assert link.op("read")["mode"] == "Input"
        _open_navigation_touch(b)
        # Shown: the panel's timer asked for a sample.
        b.wait_until(lambda: link.op("read")["mode"] == "Status", timeout=4.0,
                     what="a sample asked for when the panel showed")
        assert link.take().startswith("status_on")
        battery = [t for t in _native_lines(b) if t.startswith("Battery")]
        assert battery in ([], ["Battery: Reading\u2026"]), "a level before any was read: %r" % battery
        _check_cases(b, link, native=True)
        # Closed while a sample is out: back to 0x05 within the timer's second.
        link.op("want", 0)
        b.wait_until(lambda: link.op("read")["mode"] == "Status", timeout=4.0,
                     what="a sample asked for again by the panel")
        link.take()
        prefs.close_native(b)
        b.wait_until(lambda: link.op("read")["mode"] == "Back", timeout=4.0,
                     what="0x05 asked for again when Preferences closed")
        assert BACK in link.take()
    finally:
        link.close()
        b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_in_classic_the_panel_shows_the_same_lines(b):
    b.reset("CLASSIC")
    section = b.py(SECTION)
    link = Link(b)
    try:
        b.py("bpy.ops.screen.userpref_show(section='NAVIGATION')\n")
        b.wait_until(lambda: _gamepad_labels(b), timeout=8.0, what="the Gamepad panel in Classic")
        b.wait_until(lambda: link.op("read")["mode"] == "Status", timeout=4.0,
                     what="a sample asked for when the panel showed")
        _check_cases(b, link)
        # Another section: the panel no longer shows, and nothing more is read.
        link.op("want", 0)
        b.wait_until(lambda: link.op("read")["mode"] == "Status", timeout=4.0,
                     what="a sample asked for again by the panel")
        b.py("bpy.context.preferences.active_section = 'INTERFACE'\n")
        b.wait_until(lambda: link.op("read")["mode"] == "Back", timeout=4.0,
                     what="0x05 asked for again when the section changed")
    finally:
        link.close()
        b.py("bpy.context.preferences.active_section = %r\n" % section)
        b.reset("TOUCH")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""F2 in the popups: a popup SHARiT shows natively is named by its region's serial
(`ARegionRuntime::serial`, `keys::TempRegion`), never by the region's address. Blender gives a
closed popup's address to the next popup at once. A native menu's tap, an alert's button or a
popover's dismissal may then run after its popup closed, and must find nothing, not the next
popup at the same address.

The bench's entry `_sharit_frame.popups_key_probe` keeps the key of the native menu that shows
(as a native menu's handler keeps it), cancels it as a tap outside does, and picks an item
through the kept key (as a late tap on the gone menu would)."""

import time

import bench

MENU = "VIEW3D_MT_mesh_add"  # Add > Mesh: its "Plane" adds a plane, which shows if it ran.
OBJECTS = "result = len(bpy.data.objects)"


def _probe(b, op):
    return b.py("import _sharit_frame\nresult = _sharit_frame.popups_key_probe(%r)\n" % op)


def _state(b):
    words = _probe(b, "state").split()
    return {words[i]: int(words[i + 1]) for i in range(0, len(words), 2)}


def _open_menu(b):
    b.py("w = bpy.context.window_manager.windows[0]\n"
         "a = max([a for a in w.screen.areas if a.type == 'VIEW_3D'], key=lambda a: a.width * a.height)\n"
         "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
         "with bpy.context.temp_override(window=w, area=a, region=r):\n"
         "    bpy.ops.wm.call_menu(name=%r)\n" % MENU)
    b.wait_until(lambda: _state(b)["open"] == 1, timeout=4.0, what="the menu shown natively")


def _close(b):
    assert _probe(b, "cancel") == "cancelled"
    b.wait_until(lambda: _state(b)["open"] == 0, timeout=4.0, what="the menu closed")


def test_a_closed_popups_key_names_nothing(b):
    b.reset()
    _open_menu(b)
    assert _probe(b, "remember") == "remembered"
    s = _state(b)
    assert s["remembered_resolves"] == 1 and s["newest_is_remembered"] == 1, s
    _close(b)
    s = _state(b)
    assert s["remembered_resolves"] == 0, "a closed popup's key still names a region: %r" % s


def _late_tap_reaches_nothing(b, objects):
    """A late tap on the closed menu's "Plane" (through its kept key) with the next menu open: it
    must not reach the next menu."""
    assert _probe(b, "pick_remembered:Plane") == "asked"
    time.sleep(1.0)
    assert b.py(OBJECTS) == objects, "the closed menu's item ran in the next one"
    assert _state(b)["open"] == 1, "the next menu was closed by the closed one's tap"


def test_a_late_tap_on_a_closed_menu_never_reaches_the_next_one(b):
    """Whatever address Blender gives the next menu: the closed one's key names nothing, the new
    one is not taken for it, and a late tap on the closed one runs nothing."""
    b.reset()
    objects = b.py(OBJECTS)
    _open_menu(b)
    assert _probe(b, "remember") == "remembered"
    _close(b)
    _open_menu(b)
    s = _state(b)
    assert s["newest_is_remembered"] == 0 and s["remembered_resolves"] == 0, s
    _late_tap_reaches_nothing(b, objects)
    _close(b)


def test_the_next_popup_at_the_same_address_is_never_taken_for_the_closed_one(b):
    """The same, in the case an address would get wrong: the next menu at the closed one's
    address. Blender gives it by chance (mostly within a try or two; the keys hold no address, so
    nothing can stand in for it): after 30 tries without it the case is reported not run (BENCH),
    not failed. Every try checks the rest."""
    b.reset()
    objects = b.py(OBJECTS)
    for attempt in range(30):
        _open_menu(b)
        assert _probe(b, "remember") == "remembered"
        _close(b)
        _open_menu(b)
        s = _state(b)
        # The new popup is never the one remembered, whatever its address.
        assert s["newest_is_remembered"] == 0 and s["remembered_resolves"] == 0, s
        if s["same_address"]:
            _late_tap_reaches_nothing(b, objects)
            _close(b)
            print("    the next popup at the same address: made (try %d)" % (attempt + 1))
            return
        _close(b)
    raise bench.BenchError("not run: Blender gave the next popup another address in 30 tries, so "
                           "the same-address case was not made (the other checks held each try)")

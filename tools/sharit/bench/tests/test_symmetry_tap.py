# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The -=S=- style's Symmetry button (the top bar's, shown for any mesh), 12-09. The user: "if I just
tap it, I want it to automatically just go to X symmetry, because that's what I'm doing 99% of the
time with symmetry ... if you want to change that, you can hold down the butterfly and then change
it to Y or Z or something else."

As Touch's button (`test_sculpt_controls.py`): a tap switches the active mesh's mirror
(`use_mirror_x / y / z`, `rna_mesh.cc`): on is Mirror X alone, or the axes it had when a tap last
switched it off; off is all three off. A hold opens the menu of the three axes (the system's own
long-press menu: read through `Bench.system_menu(held=True)`, which is not a touch, see there).
The rule is one function for both styles (`ed::sharit_sculpt::symmetry_tap`).
"""

import time

import sculpt_steps as s

MIRROR = "m = bpy.context.object.data\nresult = [m.use_mirror_x, m.use_mirror_y, m.use_mirror_z]"


def _button(b):
    return b.one(text="Symmetry", cls="UIButton")


def _says(b, value):
    b.wait_until(lambda: _button(b).get("v") == value, what="the Symmetry button saying %s" % value)


def _is(b, mirror, what):
    b.wait_until(lambda: b.py(MIRROR) == mirror, what=what)


def test_a_tap_switches_the_mirror_and_a_hold_has_the_axes(b):
    s.ball(b)
    s.sculpt_mode(b)
    assert b.py(MIRROR) == [False, False, False]
    _says(b, "No mirror")
    # A tap: Mirror X alone. No menu comes with it: the menu is the hold's.
    b.tap(_button(b))
    _is(b, [True, False, False], "use_mirror_x alone on a tap")
    _says(b, "Mirror X")
    # A second tap: all off.
    time.sleep(0.5)
    b.tap(_button(b))
    _is(b, [False, False, False], "no mirror on the second tap")
    _says(b, "No mirror")
    # The hold's menu: the three axes, none on; Y and Z chosen there.
    items = b.system_menu(_button(b), held=True)
    assert [(i["title"], bool(i.get("on"))) for i in items] == [
        ("X", False), ("Y", False), ("Z", False)], items
    b.system_menu(_button(b), held=True, pick="Y")
    _is(b, [False, True, False], "use_mirror_y on from the hold's menu")
    b.system_menu(_button(b), held=True, pick="Z")
    _is(b, [False, True, True], "use_mirror_z on from the hold's menu")
    _says(b, "Mirror Y, Z")
    # Off by a tap, on by a tap: Y and Z again.
    time.sleep(0.5)
    b.tap(_button(b))
    _is(b, [False, False, False], "Y and Z off by a tap")
    time.sleep(0.5)
    b.tap(_button(b))
    _is(b, [False, True, True], "Y and Z back on a tap")
    _says(b, "Mirror Y, Z")


test_a_tap_switches_the_mirror_and_a_hold_has_the_axes.style = s.SHARIT


def test_in_edit_mode_a_tap_switches_the_mirror_too(b):
    """The button shows for any mesh; the mirror is the mesh's in every mode."""
    s.object_start(b)
    b.py("bpy.ops.object.mode_set(mode='EDIT')")
    time.sleep(1.0)
    b.views()
    assert b.py(MIRROR) == [False, False, False]
    b.tap(_button(b))
    _is(b, [True, False, False], "use_mirror_x alone on a tap, in Edit Mode")
    _says(b, "Mirror X")
    time.sleep(0.5)
    b.tap(_button(b))
    _is(b, [False, False, False], "no mirror on the second tap, in Edit Mode")


test_in_edit_mode_a_tap_switches_the_mirror_too.style = s.SHARIT


def test_voiceover_hears_a_toggle_and_reaches_the_axes_without_a_hold(b):
    """VoiceOver, as Touch's button: the value ("No mirror" / "Mirror X"), the hold's hint, and a
    custom action "Symmetry Options" for the axes the hold's menu offers."""
    s.ball(b)
    s.sculpt_mode(b)
    _says(b, "No mirror")
    v = _button(b)
    got = b.py(b._OBJC + (
        "_v = ctypes.c_void_p(%d)\n"
        "_s = lambda o: ctypes.string_at(_msg(o, b'UTF8String')).decode() if o else ''\n"
        "_acts = _msg(_v, b'accessibilityCustomActions')\n"
        "_n = _msg(_acts, b'count', restype=ctypes.c_ulong) if _acts else 0\n"
        "result = [_s(_msg(_v, b'accessibilityHint'))] + [_s(_msg(_msg(_acts, b'objectAtIndex:', i,"
        " argtypes=(ctypes.c_ulong,)), b'name')) for i in range(_n)]") % int(v["a"], 16))
    assert got[0] == "Touch and hold for options.", got
    assert got[1:] == ["Symmetry Options"], got


test_voiceover_hears_a_toggle_and_reaches_the_axes_without_a_hold.style = s.SHARIT


BUSY = r'''
import bpy, time
def _sharit_busy(scene, depsgraph=None):
    ob = bpy.context.view_layer.objects.active
    if ob is not None and ob.data.use_mirror_x:
        bpy.app.handlers.depsgraph_update_post.remove(_sharit_busy)
        bpy.app.driver_namespace['sharit_busy'] = True
        time.sleep(1.5)
bpy.app.driver_namespace['sharit_busy'] = False
bpy.app.handlers.depsgraph_update_post.append(_sharit_busy)
'''
BUSY_END = r'''
import bpy
for _h in list(bpy.app.handlers.depsgraph_update_post):
    if getattr(_h, '__name__', '') == '_sharit_busy':
        bpy.app.handlers.depsgraph_update_post.remove(_h)
result = bool(bpy.app.driver_namespace.get('sharit_busy'))
'''


def test_taps_made_while_the_app_is_busy_are_not_taken(b):
    """As Touch's (`test_sculpt_controls.py`): the mirror's own change holds the app for a second
    and a half and three more taps are made meanwhile; the mirror stays as the first tap set it,
    and a tap after the app has caught up is taken."""
    s.ball(b)
    s.sculpt_mode(b)
    assert b.py(MIRROR) == [False, False, False]
    x, y = _button(b).center
    taps = []
    for ms in (0, 500, 900, 1300):
        taps += [(ms, 1, "b", x, y), (ms + 60, 1, "e", x, y)]
    b.py(BUSY)
    try:
        b.touch(taps)
        time.sleep(1.0)
        mirror = b.py(MIRROR)
    finally:
        was_busy = b.py(BUSY_END)
    assert was_busy, "the app was not held busy by the mirror's change: the test shows nothing"
    assert mirror == [True, False, False], \
        "taps made while the app was busy were taken: the mirror is %r" % (mirror,)
    time.sleep(0.5)
    b.tap(_button(b))
    _is(b, [False, False, False], "a tap taken once the app has caught up")


test_taps_made_while_the_app_is_busy_are_not_taken.style = s.SHARIT

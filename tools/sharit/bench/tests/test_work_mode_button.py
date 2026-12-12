# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The top row's mode button (-=S=- interface, 12-09; decision 44, the user: "an icon of a finger
... that'll be the icon for touch interface ... when you click it, replace it with the icon of a
pencil ... you have to use the pencil to press the icon to switch the mode, but you can switch back
to touch with your finger or the pencil").

- Beside the controller's icon in the top row's right group; the system's pointing hand (down)
  in Touch mode, the Apple Pencil in Pencil mode. It shows `preferences.inputs.work_with`
  (editors' setting): FINGERS is Touch mode, anything else Pencil mode.
- In Touch mode the Pencil's press goes to Pencil mode; a finger's shows a short tip and changes
  nothing. In Pencil mode either goes back.
- Preferences > Input > Touch: "Work With", Fingers or Apple Pencil, the same setting.

Each test leaves the setting as Blender ships it (its RNA default)."""

import time

import prefs_steps as prefs

WORK = "bpy.context.preferences.inputs.work_with"
GET = "result = " + WORK
PUT_BACK = ("_i = bpy.context.preferences.inputs\n"
            "_i.work_with = _i.bl_rna.properties['work_with'].default\n"
            "result = _i.work_with")


def _button(b):
    return b.one(ident="main.bar.work_with")


def _set(b, value):
    b.py("%s = %r" % (WORK, value))
    b.wait_until(lambda: b.py(GET) == value, what="work_with %s" % value)


def _shows(b, fingers, what):
    want = "Fingers" if fingers else "Apple Pencil"
    b.wait_until(lambda: _button(b).get("v") == want, timeout=4.0,
                 what="%s: the button says %s (it says %r)" % (what, want, _button(b).get("v")))


def test_the_button_is_in_the_top_rows_right_group_and_follows_the_setting(b):
    b.reset()
    try:
        btn = _button(b)
        assert btn.frame[1] < 80, "the mode button is not in the top row: %r" % (btn.frame,)
        prefs_btn = b.one(text="Preferences", cls="SKButton") if b.find(
            text="Preferences", cls="SKButton") else None
        if prefs_btn:
            assert btn.frame[0] < prefs_btn.frame[0], "the mode button is right of Preferences"
        _set(b, "FINGERS")
        _shows(b, True, "set to FINGERS")
        b.picture("work_mode_fingers")
        _set(b, "PENCIL")
        _shows(b, False, "set to PENCIL")
        b.picture("work_mode_pencil")
        _set(b, "FINGERS")
        _shows(b, True, "back to FINGERS")
    finally:
        b.py(PUT_BACK)


def test_the_pencil_switches_a_finger_does_not_and_either_goes_back(b):
    b.reset()
    try:
        _set(b, "FINGERS")
        _shows(b, True, "Touch mode")
        # A finger in Touch mode: no change, a tip says how.
        b.tap(_button(b), settle=0.4)
        tip = b.find(contains="Tap with Apple Pencil", shown=False)
        assert tip, "a finger's press showed no tip"
        time.sleep(0.6)
        assert b.py(GET) == "FINGERS", "a finger's press changed the mode"
        b.wait_until(lambda: not b.find(contains="Tap with Apple Pencil"), timeout=5.0,
                     what="the tip goes by itself")
        # The Pencil: Pencil mode, at once.
        t = time.time()
        b.pencil_tap(_button(b), settle=0.0)
        _shows(b, False, "the Pencil's press")
        b.wait_until(lambda: b.py(GET) == "PENCIL", what="the Pencil's press sets PENCIL")
        print("the Pencil's press to Pencil mode: %.2f s" % (time.time() - t))
        # A finger goes back.
        b.tap(_button(b), settle=0.3)
        _shows(b, True, "a finger's press in Pencil mode")
        b.wait_until(lambda: b.py(GET) == "FINGERS", what="a finger goes back")
        # And the Pencil goes back too.
        b.pencil_tap(_button(b), settle=0.3)
        _shows(b, False, "the Pencil again")
        b.pencil_tap(_button(b), settle=0.3)
        _shows(b, True, "the Pencil's press in Pencil mode")
        assert b.py(GET) == "FINGERS"
    finally:
        b.py(PUT_BACK)


def _row_pick(b, name):
    """Preferences > Input > Touch's Work With: picks `name` as a finger does. Two items fit as a
    segmented control (a tap on the segment); more (Automatic too, while the setting has it)
    adapt to a pull-down menu (its system menu's item). Returns the row's items as shown."""
    b.wait_until(lambda: _button(b).reachable, what="the top row reachable (no sheet)")
    prefs.open_native(b)
    try:
        detail = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        row = b.scroll_to(detail, text="Work With", cls="SHEnumAdaptive")
        b.picture("work_mode_preferences_row")
        menus = b.find(cls="SKPullDownButton", inside=row)
        if menus:
            items = [i["title"] for i in b.system_menu(menus[0])]
            b.system_menu(menus[0], pick=name)
        else:
            segments = b.find(cls="SKSegmentView", inside=row)
            items = [v.text for v in segments]
            b.tap(next(v for v in segments if v.text == name), settle=0.6)
        return items
    finally:
        prefs.close_native(b)


def test_the_preferences_row_and_the_button_agree(b):
    b.reset()
    b.py("bpy.context.preferences.active_section = 'INPUT'")
    try:
        _set(b, "FINGERS")
        items = _row_pick(b, "Apple Pencil")
        print("the row's items:", items)
        assert "Fingers" in items and "Apple Pencil" in items, items
        b.wait_until(lambda: b.py(GET) == "PENCIL", what="the row's Apple Pencil sets PENCIL")
        _shows(b, False, "set by the Preferences row")
        b.wait_until(lambda: _button(b).reachable, what="the button reachable, the sheet closed")
        b.tap(_button(b), settle=0.4)
        b.wait_until(lambda: b.py(GET) == "FINGERS", what="the button's press sets FINGERS")
        _row_pick(b, "Apple Pencil")
        _shows(b, False, "the row again")
        _row_pick(b, "Fingers")
        _shows(b, True, "the row's Fingers")
    finally:
        b.py(PUT_BACK)
        b.py("bpy.context.preferences.active_section = 'INTERFACE'")

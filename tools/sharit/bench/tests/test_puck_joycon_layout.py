# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The puck's four keys and a game controller's four buttons in the same places (the user, 12-07:
"the top should be Shift, the right should be Control, the bottom should be Alt, and then the left
still stay quick menu"; 12-06: "If the Joy-Con control doesn't have Quick Menu set to the button
that's on the far left on the 4 buttons, that's where it should be").

The puck: `SKPuckLayoutPrototype` (`SKPuck.m`), its keys' labels in its quadrants. The
controller: `gamepad_tick` (`wm_ios_native_ui.cc`): D-pad up holds Shift, right Ctrl, down Alt,
and left opens the Quick Menu (Quick Favorites, `WM_OT_call_menu` `SCREEN_MT_user_menu`, as the
puck's key does), here with the bench's made-up controller (`Bench.gamepad`). The keys held are
read as an operator sees them: a modal operator of the test's own writes down `Event.shift`,
`.ctrl` and `.alt` at each timer event."""

import os
import time

def _puck_request(b, what):
    tag = "pj%d" % int(time.time() * 1000)
    out = os.path.join(b.docs, "run", "touch_puck.txt")
    b._write(os.path.join(b.docs, "touch_puck_request"), "%s|%s" % (tag, what))

    def done():
        try:
            with open(out) as f:
                return ("done %s" % tag) in f.read()
        except OSError:
            return False
    b.wait_until(done, timeout=5.0, what="the puck's %s" % what)


def _centre(v):
    x, y, w, h = v.frame
    return x + w / 2.0, y + h / 2.0


def test_the_pucks_keys_are_shift_top_ctrl_right_alt_bottom_quick_menu_left(b):
    # (The Mac bench has a hardware keyboard, which hides the puck: shown for this test.)
    _puck_request(b, "show")
    _puck_request(b, "expand")  # (Every launch starts it as its dot, 12-07.)
    try:
        b.wait_until(lambda: bool(b.find(cls="SKPuck")), what="the puck shown")
        puck = b.one(cls="SKPuck")
        cx, cy = _centre(puck)
        # (The keys' labels carry their symbols: "⇧ Shift", "⌥ Alt", "⌃ Ctrl", "Quick Menu".)
        found = {v.text.replace("\n", " "): _centre(v) for v in b.find(cls="UILabel", inside=puck)
                 if v.text}
        labels = {}
        for key in ("Shift", "Ctrl", "Alt", "Quick Menu"):
            hits = [c for t, c in found.items() if t == key or t.endswith(" " + key)]
            assert hits, "no %s key on the puck: %r" % (key, found)
            labels[key] = hits[0]
        assert labels["Shift"][1] < cy - 10.0, ("Shift not at the top", labels, cy)
        assert labels["Ctrl"][0] > cx + 10.0, ("Ctrl not on the right", labels, cx)
        assert labels["Alt"][1] > cy + 10.0, ("Alt not at the bottom", labels, cy)
        assert labels["Quick Menu"][0] < cx - 10.0, ("Quick Menu not on the left", labels, cx)
    finally:
        _puck_request(b, "hide")


MODE = "result = bpy.context.mode"


def _pie_entries(b):
    """The open kit pie's entries (`SKPieMenu`'s capsules), by their text."""
    pies = [v for v in b.find(cls="SKPieMenu") if v.get("vis", [0, 0, 0, 0])[2] > 0]
    if not pies:
        return []
    return sorted(v.text for v in b.find(cls="UILabel", inside=pies[0]) if v.text)


def test_the_puck_and_the_controller_hold_open_the_same_pie(b):
    """Held, the puck's Quick Menu key opens the mode's pie (its finger then drags and lifts to
    pick); held, the controller's D-pad left opens the same pie, with the same entries."""
    _puck_request(b, "show")
    _puck_request(b, "expand")  # (Every launch starts it as its dot, 12-07.)
    try:
        puck = b.wait_for(cls="SKPuck")
        qm = [v for v in b.find(cls="UILabel", inside=puck) if "Quick" in (v.text or "")][0]
        b.long_press(qm, ms=900, settle=0.6)
        b.wait_until(lambda: _pie_entries(b), timeout=5.0, what="the puck's pie")
        by_puck = _pie_entries(b)
        b.tap(b.view3d_point(0.85, 0.85), settle=0.6)
        b.wait_until(lambda: not _pie_entries(b), what="the puck's pie closed")
        b.gamepad()
        b.gamepad(buttons=("left",), hold=0.8, release=False)
        b.wait_until(lambda: _pie_entries(b), timeout=5.0, what="the controller's pie")
        assert _pie_entries(b) == by_puck, (_pie_entries(b), by_puck)
        b.gamepad()  # (Let go at the middle: nothing picked.)
        b.wait_until(lambda: not _pie_entries(b), what="the controller's pie closed")
        assert b.py(MODE) == "OBJECT", "letting go at the middle picked %s" % b.py(MODE)
    finally:
        b.gamepad_off()
        _puck_request(b, "hide")


def test_the_controllers_held_left_and_stick_pick_from_the_pie(b):
    """D-pad left held: the pie; the left stick pushed right points at its right entry (Blender's
    object mode pie: Edit Mode, east); letting go of D-pad left picks it, as the finger's lift."""
    try:
        b.gamepad()
        b.gamepad(buttons=("left",), hold=0.8, release=False)
        b.wait_until(lambda: _pie_entries(b), timeout=5.0, what="the controller's pie")
        b.gamepad(buttons=("left",), stick=(1.0, 0.0), hold=0.5, release=False)
        # (D-pad left let go with the stick still pushed, as a person does; then the stick.)
        b.gamepad(stick=(1.0, 0.0), hold=0.4, release=False)
        b.gamepad()
        b.wait_until(lambda: b.py(MODE) == "EDIT_MESH", timeout=5.0,
                     what="Edit Mode picked (the mode is %s)" % b.py(MODE))
        assert not _pie_entries(b), "the pie stayed open after the pick"
    finally:
        b.gamepad_off()
        b.py("bpy.ops.object.mode_set(mode='OBJECT')")


def test_the_controllers_left_button_opens_the_quick_menu(b):
    try:
        b.gamepad()
        assert not [v for v in b.views() if v.cls in b.POPUP_CLASSES], "a popup is open already"
        assert not [x for x in b.blender_ui() if not x.get("area")], "a menu is open already"
        b.gamepad(buttons=("left",), hold=0.12)
        # (A press let go before the hold time: what the puck's key's tap opens, the menu's block.)
        b.wait_until(lambda: [x for x in b.blender_ui() if not x.get("area")],
                     timeout=5.0, what="the Quick Menu open")
    finally:
        b.gamepad_off()


# A modal operator of the test's own that writes down, at each timer event, the keys Blender's
# events carry (`Event.alt`, `.shift`, `.ctrl`): what an operator sees while a button is held.
PROBE = r"""
import bpy, sys
_st = sys.modules.setdefault('sharit_keys_probe', type(sys)('sharit_keys_probe'))
_st.seen = []
class SHARIT_OT_keys_probe(bpy.types.Operator):
    bl_idname = "sharit.keys_probe"
    bl_label = "Keys probe"
    def modal(self, context, event):
        if event.type == 'TIMER':
            _st.seen.append([event.shift, event.ctrl, event.alt])
            if len(_st.seen) > 60:
                context.window_manager.event_timer_remove(self._t)
                return {'FINISHED'}
        return {'PASS_THROUGH'}
    def invoke(self, context, event):
        self._t = context.window_manager.event_timer_add(0.05, window=context.window)
        context.window_manager.modal_handler_add(self)
        return {'RUNNING_MODAL'}
try:
    bpy.utils.register_class(SHARIT_OT_keys_probe)
except Exception:
    pass
bpy.ops.sharit.keys_probe('INVOKE_DEFAULT')
result = 1
"""
SEEN = "import sys\nresult = sys.modules['sharit_keys_probe'].seen[-3:]"


def test_the_controllers_buttons_hold_the_pucks_keys(b):
    """Held on the controller, as on the puck: up Shift, right Ctrl, down Alt (each alone)."""
    try:
        b.gamepad()
        b.py(PROBE)
        time.sleep(0.4)
        for button, want in (("up", [True, False, False]), ("right", [False, True, False]),
                             ("down", [False, False, True])):
            b.gamepad(buttons=(button,), release=False)
            b.wait_until(lambda: b.py(SEEN) == [want] * 3, timeout=5.0,
                         what="%s holding %r (seen %r)" % (button, want, b.py(SEEN)))
        b.gamepad()
        b.wait_until(lambda: b.py(SEEN) == [[False, False, False]] * 3, what="all let go")
    finally:
        b.gamepad_off()

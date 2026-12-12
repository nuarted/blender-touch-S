# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's Undo and Redo arrows (lower left) shown or hidden by the person, as the puck can be
(the user, 12-08: "you can turn on the puck on and off and hide it ... I want you to be able to
hide those as well, since you can already 2-finger tap, 3-finger tap to undo and redo ... put
that option right by where we hide the puck").

"Undo and Redo" is the row after "Puck" in the Gizmos popover (a hold on the 3D view row's Show
Gizmo): Blender's preference `show_touch_undo_redo` (`rna_userdef.cc`, `UserDef.interface_style`
`USER_INTERFACE_STYLE_HIDE_UNDO_REDO`), kept with the preferences as the Puck's is; on by default.
Hidden, the tool column runs on to the screen's bottom (12-09, `test_tool_column_full_height.py`)
and the puck's dot, whose home is beside the arrows, rests there still: the standard gap right of
the column, at their height (unless the person moved it). Two- and three-finger taps still undo
and redo."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import sculpt_steps as s  # noqa: E402
import test_input_table as rows  # noqa: E402
import test_light_canvas as lc  # noqa: E402
import test_puck_option as po  # noqa: E402

PREF = "result = bpy.context.preferences.view.show_touch_undo_redo"
ON = "bpy.context.preferences.view.show_touch_undo_redo = True\nresult = 1"
OFF = "bpy.context.preferences.view.show_touch_undo_redo = False\nresult = 1"
SAVE = "bpy.ops.wm.save_userpref()\nresult = 1"
GP_DRAW = ("_o = next(o for o in bpy.context.scene.objects if o.type == 'GREASEPENCIL')\n"
           "bpy.context.view_layer.objects.active = _o\n"
           "bpy.ops.object.mode_set(mode='PAINT_GREASE_PENCIL')\nresult = bpy.context.mode")
LOCATION = "result = round(bpy.data.objects['Cube'].location.x, 3)"


def _arrows(b):
    return [v for v in b.find(cls="SKButton") if v.text in ("Undo", "Redo") and v.frame[0] < 120
            and v.get("vis", [0, 0, 0, 0])[2] > 0]


def _row(b):
    b.long_press(po._gizmo_button(b), ms=800, settle=0.6)
    b.wait_for(text="Undo and Redo", timeout=6.0)
    found = [v for v in b.find(text="Undo and Redo") if v.get("ctl") and v.reachable]
    assert found, "the Undo and Redo row can't be touched: %r" % b.find(text="Undo and Redo")
    return found[0]


def test_the_undo_and_redo_option_hides_and_shows_the_arrows_and_is_kept(b):
    """Off in the Gizmos popover: the arrows go, the puck's dot takes their place, the choice is
    marked for the preferences' save and stays across a new file. On again: they are back."""
    b.reset()
    po._keyboard_rule(b, False)
    try:
        b.wait_until(lambda: len(_arrows(b)) == 2, timeout=8.0, what="Undo and Redo shown")
        assert b.py(PREF) is True, "the option is off to begin with"
        column = b.one(cls="SHToolScrollView").frame
        window = b.one(cls="SHTouchLayoutView")["f"]
        # (The dot's home at the bottom left, -=S=- 12-09 decision 44: the standard gap right of
        # the column and above the window's bottom, 15 pt radius; the same with the arrows or
        # without them.)
        home_x = column[0] + column[2] + 10.0 + 15.0
        line_y = window[1] + window[3] - 10.0 - 15.0
        b.py("bpy.context.preferences.is_dirty = False")
        b.tap(_row(b), settle=0.6)
        b.wait_until(lambda: b.py(PREF) is False, what="show_touch_undo_redo off")
        assert b.py("result = bpy.context.preferences.is_dirty"), \
            "the change is not marked for the preferences' save"
        po._close(b)
        b.wait_until(lambda: not _arrows(b), what="the arrows gone")
        # The puck's dot where it rests: right of the column, at the bottom left.
        # (The dot's middle is its frame's: the puck's view reaches past the screen's edge, so
        # the part shown is not centred on it.)
        def dot():
            p = po._puck(b)
            return p and (p[0].frame[0] + p[0].frame[2] / 2, p[0].frame[1] + p[0].frame[3] / 2)
        b.wait_until(lambda: dot() and abs(dot()[0] - home_x) < 8.0 and abs(dot()[1] - line_y) < 30.0,
                     timeout=5.0, what="the puck's dot right of the column at the bottom left "
                     "(%r, home %.1f, %.1f)" % (dot(), home_x, line_y))
        # A new file keeps the choice (preferences are not the file's).
        b.py("bpy.ops.wm.read_homefile()\nresult = 1", timeout=60.0)
        time.sleep(2.0)
        assert b.py(PREF) is False, "the choice lost with a new file"
        b.wait_until(lambda: not _arrows(b), timeout=5.0, what="the arrows still gone")
        b.tap(_row(b), settle=0.6)
        b.wait_until(lambda: b.py(PREF) is True, what="show_touch_undo_redo on")
        po._close(b)
        b.wait_until(lambda: len(_arrows(b)) == 2, timeout=8.0, what="the arrows back")
    finally:
        b.py(ON)
        po._keyboard_rule(b, True)


def test_two_and_three_finger_taps_undo_and_redo_with_the_arrows_hidden(b):
    b.reset()
    try:
        b.py("bpy.context.preferences.view.show_touch_undo_redo = False\nresult = 1")
        b.wait_until(lambda: not _arrows(b), timeout=5.0, what="the arrows hidden")
        b.py("bpy.data.objects['Cube'].location.x = 3.0\nbpy.ops.ed.undo_push(message='moved')")
        assert b.py(LOCATION) == 3.0
        p = b.view3d_point(0.55, 0.5)
        rows._finger_taps(b, 2, p)
        b.wait_until(lambda: b.py(LOCATION) == 0.0, what="undo by a two-finger tap")
        rows._finger_taps(b, 3, p)
        b.wait_until(lambda: b.py(LOCATION) == 3.0, what="redo by a three-finger tap")
    finally:
        b.py(ON)


def _hidden_and_back(b, where):
    """Off: both arrows gone; on: both back (in `where`, said in a failure)."""
    b.py(OFF)
    b.wait_until(lambda: not _arrows(b), timeout=5.0, what="the arrows hidden in %s" % where)
    b.py(ON)
    b.wait_until(lambda: len(_arrows(b)) == 2, timeout=8.0, what="the arrows back in %s" % where)


def test_the_option_hides_both_arrows_in_sculpt_mode_and_grease_pencil_draw(b):
    """The option hides both arrows wherever they show: Sculpt Mode, and Grease Pencil Draw in
    the 2D Animation template (the light canvas, `test_light_canvas.py`); on brings them back."""
    b.reset()
    try:
        s.ball(b)
        s.sculpt_mode(b)
        b.wait_until(lambda: len(_arrows(b)) == 2, timeout=8.0, what="the arrows in Sculpt Mode")
        _hidden_and_back(b, "Sculpt Mode")
        b.py(lc.TEMPLATE, timeout=60.0)
        time.sleep(2.0)
        assert b.py(GP_DRAW) == "PAINT_GREASE_PENCIL", "not in Grease Pencil Draw"
        b.wait_until(lambda: any(lc._state(b).values()), timeout=8.0, what="the light canvas on")
        b.wait_until(lambda: len(_arrows(b)) == 2, timeout=8.0,
                     what="the arrows over the light canvas")
        _hidden_and_back(b, "Grease Pencil Draw over the light canvas")
    finally:
        b.py(ON)


def _touch(v):
    """A control's touch area (its hit size around its middle, else its frame)."""
    x, y, w, h = v.frame
    if v.get("hs"):
        hw, hh = v["hs"]
        return (x + w / 2 - hw / 2, y + h / 2 - hh / 2, hw, hh)
    return v.frame


def _small_or_crossed(b):
    """Controls in the lower left (the tool column's end, the puck, beside them) whose touch area
    is under 44 pt, or crosses another's."""
    sx, sy, sw, sh = b.screen
    near = [v for v in b.views() if v.get("ctl") and v.reachable and v.frame[0] < sx + 200 and
            v.frame[1] > sy + sh - 260]
    faults = ["%s %r: %r" % (v.cls, v.text, _touch(v)[2:]) for v in near
              if min(_touch(v)[2:]) < 43.5]
    for i, a in enumerate(near):
        for c in near[i + 1:]:
            ax, ay, aw, ah = _touch(a)
            cx, cy, cw, ch = _touch(c)
            if ax < cx + cw - 1 and cx < ax + aw - 1 and ay < cy + ch - 1 and cy < ay + ah - 1:
                if a["p"] != c["i"] and c["p"] != a["i"]:
                    faults.append("%r and %r cross" % (a.text or a.cls, c.text or c.cls))
    return faults


def test_with_the_arrows_hidden_nothing_moves_into_a_touch_area_under_44_pt(b):
    """Hidden, the puck's dot takes the arrows' place: every control there is still touched over
    44 pt and none crosses another's touch area."""
    b.reset()
    po._keyboard_rule(b, False)
    try:
        b.py(OFF)
        b.wait_until(lambda: not _arrows(b), timeout=5.0, what="the arrows hidden")
        time.sleep(1.0)
        faults = _small_or_crossed(b)
        assert not faults, "; ".join(faults)
    finally:
        b.py(ON)
        po._keyboard_rule(b, True)


def test_the_choice_survives_a_relaunch(b):
    """Off and saved (Blender's own preferences writer, which the app runs when it goes to the
    background: `WM_ios_app_entered_background`), the app ended and started again: still off,
    the arrows still hidden. Put back on and saved after (the bench's copies are shared)."""
    b.reset()
    try:
        b.py(OFF)
        b.py(SAVE)
        b.quit()
        b.launch()
        # (No reset here: it puts the bench's kept preferences back, this one among them.)
        time.sleep(3.0)
        assert b.py(PREF) is False, "the choice lost across a relaunch"
        b.wait_until(lambda: not _arrows(b), timeout=8.0, what="the arrows hidden after a relaunch")
    finally:
        b.py(ON)
        b.py(SAVE)

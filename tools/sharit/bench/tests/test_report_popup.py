# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A report never takes a touch (12-07, seen by sculpt on main): Erase Multires Displacement on a
mesh without Multires makes Blender report "Only supported in multiresolution mode" in its report
popup (`UI_popup_menu_reports`: a menu of text only). Touch showed it as a native menu, which is
modal, and the next 2-4 strokes went to it. Now that popup closes at once, unseen
(`sharit_popups.mm`); Touch's own report capsule (non-modal) shows the report.

From the manual (`brushes.rst`): Erase Multires Displacement "remove[s] displacement information
on a Multiresolution modifier" (nothing to do without one); Draw "pushing vertices inwards and
outwards". The scene and strokes: `sculpt_steps.py`."""

import time

import sculpt_steps as s


def test_a_refused_stroke_s_report_takes_no_touch_and_the_next_stroke_sculpts(b):
    b.reset()
    s.ball(b)
    s.sculpt_mode(b)
    s.brush(b, "Erase Multires Displacement")
    s.snap(b)
    s.stroke(b, (-0.3, 0.3), (0.3, 0.3))
    time.sleep(0.6)
    menus = [v for v in b.views() if v.cls in b.POPUP_CLASSES]
    assert not menus, "a popup is open after the refused stroke: %r" % menus
    assert s.diff(b)["moved"] == 0, "Erase Multires moved the plain mesh"
    # The very next stroke, with Draw, sculpts: no tap first.
    s.brush(b, "Draw")
    s.snap(b)
    s.stroke(b, (-0.3, -0.2), (0.3, -0.2))
    d = s.diff(b)
    assert d["moved"] >= 20, "the stroke after the report moved only %d vertices" % d["moved"]
    assert b.py("result = bpy.context.mode") == "SCULPT"


POPUP = """
def draw(self, context):
    self.layout.label(text="Bench note first line")
    self.layout.label(text="Bench note second line")
bpy.context.window_manager.popup_menu(draw, title="Bench Note")
result = 1
"""


def test_a_message_popup_of_text_only_goes_to_the_report_capsule(b):
    """A popup of text only that is not a report (a script's `popup_menu` with a message, the
    master 12-07): no menu is left open, its text is not lost (the report capsule shows its first
    line, as an Info report), and the next stroke sculpts."""
    b.reset()
    s.ball(b)
    s.sculpt_mode(b)
    b.py(POPUP)
    time.sleep(0.8)
    menus = [v for v in b.views() if v.cls in b.POPUP_CLASSES]
    assert not menus, "the message popup is open: %r" % menus
    shown = [v.text for v in b.views() if v.text and "Bench note first line" in v.text]
    assert shown, "the message did not reach the report capsule"
    s.brush(b, "Draw")
    s.snap(b)
    s.stroke(b, (-0.3, -0.2), (0.3, -0.2))
    assert s.diff(b)["moved"] >= 20, "the stroke after the message did not sculpt"

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A native text field takes the keyboard on a tap only. A finger that goes down on it and
drags scrolls the list it is in, as a form's fields do on an iPad; a tap starts the entry; a
second tap inside the entry places the cursor.

Seen on the bench 11-29: a drag that started on a modifier's name did not scroll the Properties'
list, and the name was opened for typing."""

import time

import test_modifiers as tm
import test_panel_scroll as ps


def _entry(b):
    """The open text entry's cursor (UIKit's own view), or None while nothing is being typed."""
    views = b.views()
    if not [v for v in views if v.cls == "UIFieldEditor"]:
        return None
    cursors = [v for v in views if v.cls == "UIStandardTextCursorView"]
    return cursors[0] if cursors else True


def _name_field(b):
    b.py("ob = bpy.context.object\nfor t in ('OCEAN', 'BEVEL'):\n    ob.modifiers.new('', t)\n")
    tm.open_modifiers_tab(b)
    return tm.need(b, text="Modifier Name", cls="SKTextField")


def _end_entry(b):
    b.tap(b.one(text="Add Modifier", cls="SKButton", shown=False)
          if b.find(text="Add Modifier", cls="SKButton") else b.view3d_point(0.3, 0.6), settle=0.5)


def test_a_drag_that_starts_on_a_text_field_scrolls_the_list(b):
    field = _name_field(b)
    x = field.frame[0] + field.frame[2] / 2.0
    y = field.frame[1] + field.frame[3] / 2.0
    faults = []
    for ms in (300, 900):
        before = ps._list(b)["scroll"][1]
        b.drag((x, y), (x, y - 160.0), ms=ms, end_hold_ms=200)
        b.wait_still(ps._list(b))
        after = ps._list(b)["scroll"][1]
        if after - before < 120.0:
            faults.append("dragged 160 pt up from the name in %d ms, the list went from %.0f to %.0f" % (
                ms, before, after))
        if _entry(b) is not None:
            faults.append("the drag opened the name for typing")
        # Back, from the list's margin.
        view = ps._list(b)
        b.drag((view.frame[0] + 5.0, y - 160.0), (view.frame[0] + 5.0, y + 200.0), ms=300, end_hold_ms=200)
        b.wait_still(ps._list(b))
        field = tm.need(b, text="Modifier Name", cls="SKTextField")
        x = field.frame[0] + field.frame[2] / 2.0
        y = field.frame[1] + field.frame[3] / 2.0
    assert not faults, "; ".join(faults)


def test_a_tap_on_a_text_field_opens_it_and_a_second_tap_places_the_cursor(b):
    field = _name_field(b)
    assert _entry(b) is None
    b.tap(field, settle=0.6)
    assert _entry(b) is not None, "a tap on the name did not open it for typing"
    # (The entry opens with the whole name selected, as Blender's does.) A tap in the middle of
    # the text, then one at its start: the cursor is where the finger was. (Not further right:
    # the field's clear button is there while it is being edited.)
    field = sorted(b.find(text="Modifier Name", cls="SKTextField"), key=lambda v: v.frame[1])[0]
    y = field.frame[1] + field.frame[3] / 2.0
    b.tap((field.frame[0] + 28.0, y), settle=0.5)
    middle = _entry(b)
    assert middle not in (None, True), "no cursor after a tap inside the entry: %r" % (middle,)
    b.tap((field.frame[0] + 10.0, y), settle=0.5)
    start = _entry(b)
    assert start not in (None, True), "no cursor after a second tap inside the entry"
    assert middle.frame[0] - start.frame[0] > 8.0, "the cursor did not follow the tap: x %.0f, then %.0f" % (
        middle.frame[0], start.frame[0])
    assert b.py(tm.MODIFIERS)[0][0] == "Ocean", b.py(tm.MODIFIERS)


def test_a_touch_that_leaves_a_text_field_before_lifting_does_not_open_it(b):
    """Sideways off the field (the list does not scroll that way): not a tap, so no entry."""
    field = _name_field(b)
    x = field.frame[0] + field.frame[2] / 2.0
    y = field.frame[1] + field.frame[3] / 2.0
    b.drag((x, y), (x - 200.0, y), ms=500, end_hold_ms=200)
    assert _entry(b) is None, "a touch that ended outside the name opened it for typing"

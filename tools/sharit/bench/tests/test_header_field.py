# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A native header's text field is touched over 44 pt (the master's ruling A, 12-09: once, in
the kit's header `text` item, for every header that holds a field). It was drawn 38 to 40 pt in
its group and answered only that: under Apple's least touch target.

What was chosen (`sharit_header.mm`): the field keeps the header's look, drawn 38 pt as its
neighbours (`k_item`), and answers touches over 44 pt, up and down (`SHHeaderSearchField`);
its group's row answers its 3 pt padding above and below (`SHHeaderGroupRow`), so a touch there
reaches the field. Nothing in the header moves.

Read: the field's hit height (the bench's "hs", its own `pointInside`), and Blender's filter
text after a tap 2 pt inside the top and the bottom of the 44 pt area and a typed name (a tap
that missed the field types nothing into Blender). In the drawer's bar and in the top row
(full screen)."""

import time

import test_channel_search as cs
import test_drawer_headers_anim as anim
import test_drawer_headers as headers
import test_search

TYPED = "Zq"


def _settled(b, inside):
    return cs._field(b, inside)


def _items_stay(b, inside, field):
    """The field and the items beside it in its group's row are drawn at the header's item
    height (38 pt, `k_item`): the field's 44 pt is its touch area, not its size, so nothing in
    the row grew or moved with it. (The groups' glass around the row is 44 pt: 38 and its 3 pt
    padding above and below, as before.)"""
    bar = b.one(ident=inside)
    fx, fy, fw, fh = field.frame
    assert fh <= 40.5, "the field is drawn %.1f pt tall: %r" % (fh, field)
    rows = [r for r in b.find(cls="SHHeaderGroupRow", inside=bar)
            if r.frame[0] - 0.5 <= fx and fx + fw <= r.frame[0] + r.frame[2] + 0.5]
    assert rows, "the field is not in a header group's row"
    row = rows[0]
    items = [v for v in b.find(cls="SK*", inside=row) + b.find(cls=cs.FIELD, inside=row)
             if v.visible[2] > 0 and v.frame[3] > 20]
    tall = [(v.cls, v.frame) for v in items if v.frame[3] > 40.5]
    assert not tall, "items in the field's row drawn taller than the header's items: %r" % tall
    assert row.frame[3] <= 40.5, "the field's row is %.1f pt tall: %r" % (row.frame[3], row)


def _edge_taps(b, ui_type, inside):
    field = _settled(b, inside)
    _items_stay(b, inside, field)
    x, y, w, h = field.frame
    mid = y + h / 2.0
    for name, ty in (("top", mid - 20.0), ("bottom", mid + 20.0)):
        b.py(cs.SET_FILTER % (ui_type, ""))
        time.sleep(0.4)
        b.tap((x + w * 0.5, ty), settle=0.6)
        test_search.keys(b, TYPED)
        b.wait_until(lambda: b.py(cs.FILTER % ui_type)[0] == TYPED, timeout=5.0,
                     what="%s: a tap %s pt from the field's middle (its %s edge) opens it (%r)" %
                     (ui_type, ty - mid, name, b.py(cs.FILTER % ui_type)))
        test_search.keys(b, "{RETURN}")
        time.sleep(0.5)
    b.py(cs.SET_FILTER % (ui_type, ""))


def test_the_drawer_bars_search_field_answers_44_pt(b):
    b.py(cs.KEYS)
    anim._layout_with(b, "Graph Editor", "FCURVES")
    b.py(cs.KEYS)
    anim._native(b, "Graph Editor")
    time.sleep(0.5)
    cs._no_small_fields(b)
    _edge_taps(b, "FCURVES", headers.BAR)


def test_the_top_rows_search_field_answers_44_pt(b):
    anim._layout_with(b, "Graph Editor", "FCURVES")
    b.py(cs.KEYS)
    anim._native(b, "Graph Editor")
    b.tap(b.one(ident=cs.FILL))
    b.wait_for(ident=cs.MAIN_BAR)
    time.sleep(0.9)
    cs._no_small_fields(b)
    _edge_taps(b, "FCURVES", "header:filters")
    b.tap(b.one(ident=cs.MAIN_EXIT))
    b.wait_for(ident=headers.BAR)

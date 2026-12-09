# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The brush picker in Sculpt Mode (the Sculpting workspace), by touch: a tile picks its brush,
Search finds one, a catalog narrows the shelf, and the Radius and Strength fields take values."""

import os
import time

import workspace_steps as steps

BRUSH = ("_b = bpy.context.tool_settings.sculpt.brush\n"
         "result = _b.name if _b else None")

UNIFIED = ("_ts = bpy.context.tool_settings\n"
           "_u = getattr(_ts.sculpt, 'unified_paint_settings', None) or _ts.unified_paint_settings\n"
           "_b = _ts.sculpt.brush\n")


def _keys(b, text, timeout=10.0):
    """Types into the text field that holds the keyboard, as the keyboard does."""
    report = os.path.join(b.run, "sharit_key.txt")
    b._remove(report)
    b._write(os.path.join(b.docs, "sharit_key_request"), text)
    b._wait_file(report, timeout, "the keys %r" % text)
    time.sleep(0.4)


def _shelf(b):
    steps.switch_workspace(b, "Sculpting")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    b.tap(b.one(ident="brushes"))
    b.wait_for(cls="SHAssetShelfView")
    time.sleep(0.4)
    return b.one(cls="SHAssetShelfView")


def _tile(b, name):
    shelf = b.one(cls="SHAssetShelfView")
    tiles = b.find(text=name, cls="SKPreviewTile", inside=shelf)
    if not tiles or not tiles[0].reachable:
        b.scroll_to(b.first(cls="UICollectionView", inside=shelf), text=name, cls="SKPreviewTile")
    return b.one(text=name, cls="SKPreviewTile", inside=b.one(cls="SHAssetShelfView"))


def _picked(b, name):
    b.wait_until(lambda: b.py(BRUSH) == name, what="the brush %r (it is %r)" % (name, b.py(BRUSH)))


def test_a_tile_picks_its_brush(b):
    _shelf(b)
    assert b.py(BRUSH) == "Draw"
    b.tap(_tile(b, "Draw Sharp"))
    _picked(b, "Draw Sharp")
    # Picking again from a shelf opened anew: the shelf shows the new brush as chosen.
    if not b.find(cls="SHAssetShelfView"):
        b.tap(b.one(ident="brushes"))
        b.wait_for(cls="SHAssetShelfView")
    b.tap(_tile(b, "Inflate/Deflate"))
    _picked(b, "Inflate/Deflate")


def test_a_brush_far_down_the_shelf_is_reached_by_scrolling(b):
    _shelf(b)
    b.tap(_tile(b, "Grab"))
    _picked(b, "Grab")


def test_search_finds_a_brush(b):
    shelf = _shelf(b)
    b.tap(b.first(contains="Search", inside=shelf))
    _keys(b, "snake")
    b.wait_until(lambda: sorted(t.text for t in b.find(cls="SKPreviewTile", inside=b.one(cls="SHAssetShelfView")))
                 == ["Elastic Snake Hook", "Snake Hook"], what="the shelf narrowed to the two Snake Hooks (%r)" %
                 [t.text for t in b.find(cls="SKPreviewTile")])
    b.tap(b.one(text="Snake Hook", cls="SKPreviewTile"))
    _picked(b, "Snake Hook")


def test_a_catalog_narrows_the_shelf(b):
    shelf = _shelf(b)
    every = set(t.text for t in b.find(cls="SKPreviewTile", inside=shelf))
    chip = b.find(text="Paint", cls="SHShelfChip", inside=shelf)
    if not chip or not chip[0].reachable:
        b.tap(b.one(text="Catalogs", inside=shelf))
        chip = [b.wait_for(text="Paint")]
    b.tap(chip[0])
    time.sleep(0.6)
    paint = set(t.text for t in b.find(cls="SKPreviewTile", inside=b.one(cls="SHAssetShelfView")))
    assert paint and "Draw" not in paint, "the Paint catalog shows %r" % sorted(paint)
    assert paint != every
    b.tap(b.one(text=sorted(paint)[0], cls="SKPreviewTile"))
    _picked(b, sorted(paint)[0])


def test_the_radius_field_takes_a_number(b):
    steps.switch_workspace(b, "Sculpting")
    b.type_number(b.one(text="Radius", cls="SKNumberField"), "80")
    b.wait_until(lambda: b.py(UNIFIED + "result = _u.size if _b.use_unified_size else _b.size") == 80,
                 what="radius 80")


def test_the_strength_field_takes_a_number(b):
    steps.switch_workspace(b, "Sculpting")
    b.type_number(b.one(text="Strength", cls="SKNumberField"), "0.25")
    b.wait_until(lambda: abs(b.py(UNIFIED + "result = _u.strength if _b.use_unified_strength else _b.strength")
                             - 0.25) < 1e-4, what="strength 0.25")


def test_a_new_file_opens_the_shelf_on_all(b):
    """The shelf's catalog is the file's (Blender keeps it in the screen): after Paint was chosen,
    Blender's factory file opens the shelf on All again."""
    shelf = _shelf(b)
    chip = b.find(text="Paint", cls="SHShelfChip", inside=shelf)
    if not chip or not chip[0].reachable:
        b.tap(b.one(text="Catalogs", inside=shelf))
        chip = [b.wait_for(text="Paint")]
    b.tap(chip[0])
    time.sleep(0.6)
    assert "Draw" not in [t.text for t in b.find(cls="SKPreviewTile")]
    b.reset()
    steps.switch_workspace(b, "Sculpting")
    b.tap(b.one(ident="brushes"))
    shelf = b.wait_for(cls="SHAssetShelfView")
    shown = [t.text for t in b.find(cls="SKPreviewTile", inside=shelf)]
    assert "Draw" in shown, "the shelf of a new file shows %r" % shown




def _choose_paint(b, shelf):
    chip = b.find(text="Paint", cls="SHShelfChip", inside=shelf)
    if not chip or not chip[0].reachable:
        b.tap(b.one(text="Catalogs", inside=shelf))
        chip = [b.wait_for(text="Paint")]
    b.tap(chip[0])
    time.sleep(0.6)


def _all_chip(b):
    found = b.find(text="All", cls="SHShelfChip", inside=b.one(cls="SHAssetShelfView"), shown=False)
    assert found, "the shelf has no All chip"
    return found[0]


def test_the_chip_row_stays_where_a_person_scrolled_it(b):
    """With Paint chosen the row shows Paint (All may scroll out of sight); a drag brings All back,
    and the shelf changing for something else (typing in Search) leaves the row there: a person
    gets back to All."""
    shelf = _shelf(b)
    _choose_paint(b, shelf)
    if not _all_chip(b).reachable:
        chips = [v for v in b.find(cls="SHShelfChip", inside=b.one(cls="SHAssetShelfView"))
                 if v.reachable and v.text and v.text != "Catalogs"]
        start = chips[0].center
        b.drag(start, (start[0] + 220, start[1]))
        b.wait_until(lambda: _all_chip(b).reachable, what="All in reach after a drag")
    b.tap(b.one(cls="UISearchTextField", inside=b.one(cls="SHAssetShelfView")))
    _keys(b, "a")
    time.sleep(0.8)
    assert _all_chip(b).reachable, "typing in Search scrolled the row away from All again"
    b.tap(_all_chip(b))
    b.wait_until(lambda: _all_chip(b).get("sel"), what="All chosen")

"""The Outliner with ten thousand objects (Touch).

The old Outliner self-test (`sharit_outliner_check.mm`) reported "10,000 rows or more in the
native list" as FAIL on a bare file on 12-02: that line only says its scene was not loaded (the
factory file has five rows); the self-test's scene script is gone. What matters to a person is
tested here: a file with ten thousand objects opens in the Outliner, its rows are Blender's
objects in Blender's order, a flick moves through them, and a row still does what a row does.

Blender's behaviour (`space_outliner`, View Layer display mode): the objects of a collection are
listed under it by name; a click on an object's row makes it the active, selected object
(`outliner_select.cc`, `outliner_item_select` with `OL_ITEM_SELECT | OL_ITEM_ACTIVATE`)."""

import time

COUNT = 10000
MANY = ("import bpy\n"
        "c = bpy.data.collections.new('Many')\n"
        "bpy.context.scene.collection.children.link(c)\n"
        "for i in range(%d):\n"
        "    c.objects.link(bpy.data.objects.new('Item.%%05d' %% i, None))\n"
        "bpy.ops.ed.undo_push(message='ten thousand objects')\n"
        "result = len(bpy.data.objects)\n" % COUNT)
ACTIVE = "result = [bpy.context.object.name if bpy.context.object else None, [o.name for o in bpy.context.selected_objects]]"


ROW = "SHOutlinerRowView"


def _items(b):
    """The object rows on screen, top to bottom: their names."""
    rows = [v for v in b.find(cls=ROW) if v.text.startswith("Item.") and v.reachable]
    return [v.text for v in sorted(rows, key=lambda v: v.center[1])]


def _row(b, name):
    return b.one(text=name, cls=ROW)


def test_ten_thousand_objects_open_scroll_and_select(b):
    b.reset()
    assert b.py(MANY, timeout=120.0) >= COUNT
    began = time.time()
    b.tap(b.one(text="Outliner", cls="SKToggleButton"))
    b.wait_until(lambda: "Item.00000" in _items(b), timeout=30.0, what="the first of the ten thousand rows")
    opened = time.time() - began
    assert opened < 15.0, "the Outliner took %.1f s to show ten thousand objects" % opened
    first = _items(b)
    assert first == sorted(first) and first[0] == "Item.00000", first[:5]
    # A row does what a row does.
    target = first[3]
    row = _row(b, target)
    b.tap(row)
    b.wait_until(lambda: b.py(ACTIVE) == [target, [target]], what="%s active and selected" % target)
    # Flicks move on through the list, in order, and the app keeps answering.
    seen = first[-1]
    x, y = row.center
    for _ in range(6):
        b.drag((x, y + 300), (x, y - 300), ms=120, end_hold_ms=0, settle=0.2)
    # (A flicked list coasts on, and a tap on a moving list stops it without picking the row, as
    # everywhere on the iPad: the rows are used once none of them moves any more.)
    def _places():
        return sorted((v.text, round(v.frame[1], 1)) for v in b.find(cls=ROW))
    b.wait_until(lambda: (lambda one: bool(one) and (time.sleep(0.7), _places())[1] == one)(_places()),
                 timeout=20.0, what="the list at rest")
    later = _items(b)
    assert later == sorted(later), later[:5]
    assert later[0] > seen, "six flicks did not pass the first screen: %r, then %r" % (first[:2], later[:2])
    target = later[2]
    b.tap(_row(b, target))
    b.wait_until(lambda: b.py(ACTIVE) == [target, [target]], what="%s active and selected" % target)

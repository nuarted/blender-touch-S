# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Properties' list keeps its rows in sight when what it holds gets shorter than where it is
scrolled to: a card deleted, another tab chosen.

Seen on the bench 11-29: scrolled 604 pt down a list that had shrunk to 239 pt, the panel showed
nothing at all (not even Add Modifier) until a finger moved it."""

import time

import test_modifiers as tm


def _list(b):
    host = b.one(cls="SHPanelHost")
    return [v for v in b.find(cls="SKScrollView", inside=host, refresh=False) if v.get("scroll")][0]


def _past_its_end(b):
    """How far the list rests beyond its end (0: it shows its rows as far as they go)."""
    view = _list(b)
    offset, content = view["scroll"][1], view["scroll"][3]
    return max(0.0, offset - max(0.0, content - view.frame[3]))


def _scroll_to_the_end(b):
    for _ in range(30):
        view = _list(b)
        offset, content = view["scroll"][1], view["scroll"][3]
        x, y, w, h = view.frame
        if offset + h >= content - 1.0:
            return view
        # (On the list's margin, beside the rows: a finger that goes down on a text field starts
        # typing on the Mac bench and the list stays; that is a question of its own.)
        b.drag((x + 5.0, y + h * 0.75), (x + 5.0, y + h * 0.25), ms=300, end_hold_ms=250)
        b.wait_still(view)
    raise AssertionError("a finger cannot scroll the Properties' list to its end")


def test_a_shorter_tab_chosen_from_far_down_a_long_one_shows_its_rows(b):
    tm.open_modifiers_tab(b)
    b.tap(tm.need(b, text="Object", cls="SKTabButton"), settle=0.8)
    for _ in range(12):
        folded = [h for h in b.find(cls="SKSectionHeader") if h.get("v") in ("collapsed", "Collapsed", "0")]
        if not folded:
            break
        b.tap(tm.need(b, text=folded[0].text, cls="SKSectionHeader"), settle=0.4)
    view = _scroll_to_the_end(b)
    assert view["scroll"][1] > 200, "the Object tab is too short for this test: %r" % (view["scroll"],)
    b.tap(b.one(text="Modifiers", cls="SKTabButton"), settle=1.0)
    assert _past_its_end(b) <= 1.0, "the Modifiers tab rests %.0f pt past its end: %r" % (
        _past_its_end(b), _list(b)["scroll"])
    add = b.one(text="Add Modifier", cls="SKButton", shown=False)
    assert add.shown_fully and add.reachable, "Add Modifier is not in sight: %r" % (add.frame,)


def test_a_card_deleted_from_the_end_of_the_list_leaves_the_list_at_its_end(b):
    b.py("ob = bpy.context.object\n"
         "for t in ('OCEAN', 'BEVEL', 'SOLIDIFY', 'ARRAY'):\n    ob.modifiers.new('', t)\n")
    tm.open_modifiers_tab(b)
    _scroll_to_the_end(b)
    faults = []
    for _ in range(3):
        names = [m[0] for m in b.py(tm.MODIFIERS)]
        card = tm.card_of(b, names[-1])
        # (Delete is in the card's Options menu, in the card's header.)
        options = tm.need(b, text="Modifier Options", cls="SKPullDownButton", inside=card)
        b.system_menu(options, pick="Delete")
        time.sleep(0.8)
        b.wait_until(lambda: len(b.py(tm.MODIFIERS)) == len(names) - 1, timeout=3.0,
                     what="the modifier deleted in Blender")
        time.sleep(0.5)
        if _past_its_end(b) > 1.0:
            faults.append("after deleting %s the list rests %.0f pt past its end (%r)" % (
                names[-1], _past_its_end(b), _list(b)["scroll"]))
        _scroll_to_the_end(b)
    assert not faults, "; ".join(faults)


def test_a_value_set_far_down_a_card_leaves_the_list_where_it_is(b):
    """The list is rebuilt after a change: it stays where the finger left it."""
    b.py("ob = bpy.context.object\nfor t in ('OCEAN', 'BEVEL'):\n    ob.modifiers.new('', t)\n")
    tm.open_modifiers_tab(b)
    _scroll_to_the_end(b)
    before = _list(b)["scroll"][1]
    assert before > 200, _list(b)["scroll"]
    switches = [s for s in b.find(cls="SKSwitch", inside=_list(b)) if s.shown_fully and s.reachable]
    assert switches, "no switch in sight at the list's end"
    b.tap(switches[-1], settle=0.8)
    time.sleep(0.5)
    after = _list(b)["scroll"][1]
    assert abs(after - before) <= 1.0, "the list moved from %.0f to %.0f" % (before, after)


def _typing(b):
    """A native text field is being edited (UIKit's field editor is in it)."""
    return bool([v for v in b.views() if v.cls == "UIFieldEditor"])


def test_a_name_being_typed_when_another_file_is_loaded_does_no_harm(b):
    """Seen 11-29, a crash (finish_edit, an abort inside RNA_path_full_ID_py): a text entry was
    still open in a card when the file was loaded again; ending it wrote through the row's
    pointers to data that was gone."""
    b.py("bpy.context.object.modifiers.new('Bevel', 'BEVEL')\n")
    tm.open_modifiers_tab(b)
    name = tm.need(b, text="Modifier Name", cls="SKTextField")
    b.tap(name, settle=0.6)
    assert _typing(b), "a tap on the modifier's name did not start typing"
    # Another file while the entry is open (the load itself is not the test's subject).
    b.py("bpy.ops.wm.read_homefile(use_factory_startup=True, use_empty=False)\n",
         timeout=60.0, window=False)
    time.sleep(1.5)
    assert b.alive(), "the app went away"
    # The entry ends (a tap on the 3D view), and the interface works: a modifier is added by
    # touch in the new file.
    b.tap(b.view3d_point(0.3, 0.6), settle=0.8)
    assert b.alive(), "the app went away when the entry ended"
    assert b.py(tm.MODIFIERS) == [], b.py(tm.MODIFIERS)
    tm.open_modifiers_tab(b)
    tm.add_by_touch(b, "Generate", "Bevel")
    b.wait_until(lambda: [m[1] for m in b.py(tm.MODIFIERS)] == ["BEVEL"], timeout=4.0,
                 what="a Bevel added in the new file")

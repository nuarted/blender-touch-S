# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A modifier card's header (plan decision 29): fold, type icon, name, Options, grip. The name
has the room; Delete is the last, red item of the Options menu.

Seen 11-29: the name had 84 pt of a 324 pt card ("Subdivi...") beside five controls."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

# Blender's own names for a new modifier of each type, in the order of the Add menu.
NAMES = ("ob = bpy.context.object\n"
         "ob.modifiers.clear()\n"
         "out = []\n"
         "for t in %r:\n"
         "    try:\n"
         "        bpy.ops.object.modifier_add(type=t)\n"
         "        out.append(ob.modifiers[-1].name)\n"
         "    except Exception:\n"
         "        pass\n"
         "result = out\n")


def _flat(items):
    out = []
    for item in items:
        if item.get("children"):
            out += _flat(item["children"])
        else:
            out.append(item)
    return out


def _types():
    return [t for menu in tm.MENU["MESH"].values() for t in menu]


def test_a_cards_name_shows_whole_at_the_docks_usual_width(b):
    """Every default name of up to 15 characters is whole in its field (the field says when its
    text is wider than its room; no picture)."""
    types = _types()
    faults, checked = [], 0
    for at in range(0, len(types), 8):
        names = b.py(NAMES % (types[at:at + 8],))
        tm.open_modifiers_tab(b) if at == 0 else time.sleep(0.8)
        fields = {v.text: v for v in b.find(cls="SKKitTextField", shown=False) if v.text}
        for name in names:
            if len(name) > 15:
                continue
            field = fields.get(name)
            assert field is not None, "no name field shows %r (fields: %r)" % (name, sorted(fields))
            checked += 1
            if field.get("cut"):
                faults.append("%s (%.0f pt)" % (name, field.frame[2]))
    assert checked >= 30, "only %d names were checked" % checked
    assert not faults, "names cut off in their fields: " + ", ".join(faults)


def test_delete_is_the_last_red_item_of_the_cards_menu_and_removes_the_modifier(b):
    b.py("ob = bpy.context.object\nfor t in ('BEVEL', 'SOLIDIFY'):\n    bpy.ops.object.modifier_add(type=t)\n")
    tm.open_modifiers_tab(b)
    card = tm.card_of(b, "Bevel")
    assert not b.find(text="Delete Modifier", cls="SKButton", shown=False), \
        "Delete is still a button in the card's header"
    options = tm.need(b, text="Modifier Options", cls="SKPullDownButton", inside=card)
    items = _flat(b.system_menu(options))
    assert items and items[-1]["title"] == "Delete", [i["title"] for i in items]
    assert items[-1].get("destructive"), "Delete is not marked destructive (the system's red)"
    before = tm.look(b)
    b.system_menu(tm.need(b, text="Modifier Options", cls="SKPullDownButton",
                          inside=tm.card_of(b, "Bevel")), pick="Delete")
    b.wait_until(lambda: [m[1] for m in b.py(tm.MODIFIERS)] == ["SOLIDIFY"], timeout=3.0,
                 what="Bevel deleted, Solidify kept")
    fault = tm.not_followed(b, before)
    assert fault is None, fault


def test_the_cards_header_reads_fold_icon_name_options_grip(b):
    b.py("bpy.ops.object.modifier_add(type='SUBSURF')\n")
    tm.open_modifiers_tab(b)
    card = tm.card_of(b, "Subdivision")
    header = sorted(b.find(cls="SKSectionHeader", inside=card), key=lambda v: v.frame[1])[0]
    name = b.one(text="Modifier Name", cls="SKTextField", inside=header)
    options = b.one(text="Modifier Options", cls="SKPullDownButton", inside=header)
    assert name.frame[0] + name.frame[2] <= options.frame[0] + 1.0, (name.frame, options.frame)
    assert abs(options.frame[2] - 44.0) <= 2.0, "the Options button is %.0f pt wide" % options.frame[2]
    # One glyph in it, not two.
    glyphs = [v for v in b.find(cls="UIImageView", inside=options, shown=False) if v.frame[2] > 1]
    assert len(glyphs) == 1, "the Options button shows %d glyphs" % len(glyphs)
    assert name.frame[2] >= 130.0, "the name has %.0f pt of the card's %.0f" % (
        name.frame[2], card.frame[2])
    controls = [v for v in b.find(inside=header, shown=False) if v.get("ctl") and v.frame[0] > options.frame[0] + 10]
    assert not controls, "a control stands right of Options: %r" % controls

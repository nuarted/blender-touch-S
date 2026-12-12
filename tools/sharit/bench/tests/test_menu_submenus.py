"""A native menu's hover and its submenus (the Add Modifier menu of Properties' Modifiers tab).

The user, 12-01: "with my pencil, I can hover, but I want to see what I'm hovering over. ...
those modifiers should pop out to the left when I hover. And the same with generate. ... right
now I have clicked generate and it pops up a completely new window ... Those should all show up
on the left hand side when I hover." And of the look: "only arrow on selected or hovered one";
the highlight is the kit's glass, tinted, one piece that moves.

The rules tested (`SKOverlayList.m`, `SKMenus.m`, `SKPopover.m`, `sharit_popups.mm`):
- the row under a hover is under the highlight, and no other; the highlight is one view, a glass
  view of the kit, the same view after the hover moves to another row;
- the arrow shows only on the row that is hovered or whose submenu is open;
- a hover that rests on a row with a submenu for the dwell (0.3 s) opens the submenu; rows
  crossed on the way do not;
- the submenu is beside its menu, on the side with room (the left, for Properties at the right
  of the screen), inside the screen, the menu still shown;
- the hover moving into the submenu keeps it; resting on another row of the menu closes it;
- a finger's tap opens the same submenu in the same place;
- a modifier picked in the submenu is added by Blender's own operator.

The look (the user, 12-02, of three pictures of the same menu: "C, the glow"): the glass is
tinted with the accent at alpha 0.26, so the menu shows through and the blue glows from behind;
the lit label and the arrow are in the tool icons' orange (`SKTheme menuHighlightContent`,
#FFB02B). The label must read: at least 4.5 to 1 against the glass under it (WCAG 2's ratio
for text), on the menu's lit row and on the submenu's, measured in the app's own picture.

The bench cannot make UIKit's hover event: `b.hover()` gives the point to the list's own hover
handler, the method the system's recognizer calls. That the Pencil's hover reaches the list on
the iPad is the hand test's.

The menu is Blender's `OBJECT_MT_modifier_add` (`properties_data_modifier.py`): Edit, Generate,
Deform, Normals and Physics are its submenus for a mesh; Generate holds Bevel, Deform holds
Armature (`OBJECT_MT_modifier_add_generate`, `OBJECT_MT_modifier_add_deform`)."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import pixels  # noqa: E402

ROW = "SKOverlayRowCell"
DWELL = 0.3
ORANGE = (255, 176, 43)   # SKTheme menuHighlightContent
# 4.5 to 1 is the rule. The picture's label pixels are blended with the glass at their edges
# and the glass is not one flat colour, so the same state measures a few hundredths apart from
# picture to picture (4.50 to 4.58 on the day it was chosen): a tenth of margin.
CONTRAST = 4.5
MARGIN = 0.1


def _open_menu(b):
    b.reset()
    tm.open_modifiers_tab(b)
    b.tap(b.wait_for(text="Add Modifier", cls="SKButton"))
    b.wait_for(text="Generate", cls=ROW)
    time.sleep(0.5)


def _row(b, text):
    return b.one(text=text, cls=ROW)


def _highlights(b):
    return [v for v in b.find(ident="menu.highlight") if v.visible[2] > 0 and v.visible[3] > 0]


def _arrows(b):
    return b.find(ident="menu.arrow")


def _inside(inner, outer, slack=1.0):
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return (ix >= ox - slack and iy >= oy - slack and ix + iw <= ox + ow + slack and
            iy + ih <= oy + oh + slack)


def _submenus(b):
    return b.find(ident="menu.submenu")


def _menu_frame(b):
    """The parent menu's surface: the popover container that holds the Generate row."""
    views = b.views()
    v = _row(b, "Generate")
    while v["p"] >= 0:
        v = views[v["p"]]
        if v.cls == "SKPopoverContainer" and v.get("id") != "menu.submenu":
            return v.frame
    raise AssertionError("the menu's surface was not found")


def _modifiers(b):
    return b.py("import bpy\nresult = [m.type for m in bpy.context.object.modifiers]")


def test_no_row_is_lit_and_no_arrow_shows_before_a_hover(b):
    _open_menu(b)
    assert not _highlights(b), "a highlight shows with no hover"
    assert not _arrows(b), "an arrow shows on a row that is neither hovered nor open"


def test_a_hover_lights_its_row_and_no_other(b):
    _open_menu(b)
    row = _row(b, "Geometry Nodes")
    assert b.hover(row), "no native list under the hover"
    time.sleep(0.3)
    lit = _highlights(b)
    assert len(lit) == 1, "%d highlights" % len(lit)
    assert lit[0].cls == "SKGlassView", "the highlight is a %s, not the kit's glass" % lit[0].cls
    assert _inside(lit[0].frame, row.frame), "the highlight %s is not on the row %s" % (
        lit[0].frame, row.frame)
    # A row that opens no submenu has no arrow.
    assert not _arrows(b), "an arrow on a row with no submenu"
    b.hover_end()
    time.sleep(0.4)
    assert not _highlights(b), "the highlight stays after the hover left"


def test_the_highlight_is_one_view_that_moves(b):
    _open_menu(b)
    b.hover(_row(b, "Geometry Nodes"))
    time.sleep(0.3)
    first = _highlights(b)
    b.hover(_row(b, "Deform"))
    time.sleep(0.2)   # (under the dwell: no submenu yet)
    second = _highlights(b)
    assert len(first) == 1 and len(second) == 1
    assert first[0]["a"] == second[0]["a"], "another view is the highlight after the hover moved"
    time.sleep(0.4)
    row = _row(b, "Deform")
    lit = _highlights(b)
    mine = [v for v in lit if _inside(v.frame, row.frame)]
    assert len(mine) == 1, "the highlight is not on Deform: %s" % [v.frame for v in lit]


def test_the_arrow_shows_only_on_the_hovered_row(b):
    _open_menu(b)
    b.hover(_row(b, "Deform"))
    time.sleep(0.15)
    arrows = _arrows(b)
    row = _row(b, "Deform")
    assert len(arrows) == 1, "%d arrows" % len(arrows)
    assert _inside(arrows[0].frame, row.frame), "the arrow is not on the hovered row"
    # -=S=- (12-09, the user: "object has an arrow pointing to the left, but then the menu pops
    # to the right"): the arrow stands on the side its submenu opens on (a chevron.left in the
    # leading column, a chevron.right at the trailing end), already before the submenu shows, and
    # it stays there once the submenu is open.
    before = _side(arrows[0].frame, row.frame)
    b.wait_for(text="Armature", cls=ROW, timeout=3.0)
    time.sleep(0.4)
    sub, row = _submenus(b)[0].frame, _row(b, "Deform")
    opened = "leading" if sub[0] + sub[2] * 0.5 < row.frame[0] + row.frame[2] * 0.5 else "trailing"
    arrows = _arrows(b)
    assert len(arrows) == 1, "%d arrows with the submenu open" % len(arrows)
    after = _side(arrows[0].frame, row.frame)
    assert after == opened, "the submenu opened %s, the arrow is %s: %s in %s" % (
        opened, after, arrows[0].frame, row.frame)
    assert before == opened, "before the submenu showed, the arrow was %s; it opened %s" % (
        before, opened)


def _side(arrow, row):
    """Which end of its row an arrow stands at: the leading column (left of 30 % of the row) or
    the trailing end (right of 70 %)."""
    if arrow[0] + arrow[2] < row[0] + row[2] * 0.3:
        return "leading"
    if arrow[0] > row[0] + row[2] * 0.7:
        return "trailing"
    return "in the middle"


def test_a_hover_that_rests_opens_the_submenu_beside_the_menu(b):
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    time.sleep(0.1)
    assert not _submenus(b), "the submenu opened before the dwell"
    bevel = b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.6)
    subs = _submenus(b)
    assert len(subs) == 1, "%d submenus" % len(subs)
    sub, menu = subs[0].frame, _menu_frame(b)
    sx, sy, sw, sh = b.screen
    assert _inside(sub, (sx, sy, sw, sh), slack=0.5), "the submenu %s leaves the screen" % (sub,)
    assert sub[0] + sub[2] <= menu[0] + 8.0, (
        "the submenu %s is not to the left of its menu %s" % (sub, menu))
    # The menu is still shown and its rows can be reached.
    for name in ("Edit", "Generate", "Deform", "Normals", "Physics"):
        assert _row(b, name).reachable, "the menu's row %s is covered" % name
    # Generate keeps the highlight and its arrow while its submenu is open.
    arrows = _arrows(b)
    assert len(arrows) == 1 and _inside(arrows[0].frame, _row(b, "Generate").frame), (
        "the arrow is not on the open row")
    assert bevel.reachable


def test_rows_crossed_on_the_way_open_nothing(b):
    _open_menu(b)
    for name in ("Edit", "Generate", "Deform"):
        b.hover(_row(b, name), settle=0.05)
    b.hover(_row(b, "Geometry Nodes"))
    time.sleep(DWELL + 0.6)
    assert not _submenus(b), "a row crossed by the hover opened its submenu"


def test_the_hover_moving_into_the_submenu_keeps_it(b):
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    bevel = b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.5)
    b.hover(bevel)
    time.sleep(DWELL + 0.6)
    assert len(_submenus(b)) == 1, "the submenu closed when the hover moved into it"
    bevel = _row(b, "Bevel")
    lit = [v for v in _highlights(b) if _inside(v.frame, bevel.frame)]
    assert len(lit) == 1, "the submenu's row under the hover is not lit"
    assert lit[0].cls == "SKGlassView"
    # The menu's row keeps its highlight and arrow.
    generate = _row(b, "Generate")
    assert [v for v in _highlights(b) if _inside(v.frame, generate.frame)], (
        "the open row lost its highlight")
    assert len(_arrows(b)) == 1


def test_resting_on_another_row_closes_the_submenu(b):
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.4)
    b.hover(_row(b, "Geometry Nodes"))
    b.wait_until(lambda: not _submenus(b), timeout=3.0, what="the submenu closed")
    assert _row(b, "Generate").reachable, "the menu went with its submenu"
    assert not b.find(text="Bevel", cls=ROW)


def test_another_rows_submenu_takes_the_place(b):
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.4)
    b.hover(_row(b, "Deform"))
    b.wait_for(text="Armature", cls=ROW, timeout=3.0)
    time.sleep(0.6)
    assert not b.find(text="Bevel", cls=ROW), "Generate's submenu stays beside Deform's"
    assert len(_submenus(b)) == 1
    arrows = _arrows(b)
    assert len(arrows) == 1 and _inside(arrows[0].frame, _row(b, "Deform").frame)


def test_a_fingers_tap_opens_the_same_submenu_in_the_same_place(b):
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.6)
    by_hover = _submenus(b)[0].frame
    _open_menu(b)
    b.tap(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.6)
    subs = _submenus(b)
    assert len(subs) == 1
    assert all(abs(subs[0].frame[i] - by_hover[i]) <= 1.0 for i in range(4)), (
        "by a tap the submenu is at %s, by a hover at %s" % (subs[0].frame, by_hover))
    assert _row(b, "Generate").reachable, "the menu went when its row was tapped"


def test_a_modifier_picked_in_the_submenu_is_added(b):
    _open_menu(b)
    assert _modifiers(b) == []
    b.tap(_row(b, "Generate"))
    b.tap(b.wait_for(text="Bevel", cls=ROW, timeout=3.0))
    b.wait_until(lambda: _modifiers(b) == ["BEVEL"], timeout=5.0, what="the Bevel modifier")
    b.wait_until(lambda: not b.find(cls=ROW), timeout=3.0, what="the menu and its submenu closed")
    tm.card_of(b, "Bevel")


def test_a_pick_in_the_menu_while_a_submenu_is_open(b):
    """Generate's submenu open, then a row of the menu itself that is no submenu: the submenu
    goes, the row's own action runs (Search opens Blender's search of the menu)."""
    _open_menu(b)
    b.tap(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.5)
    b.tap(_row(b, "Deform"))
    b.wait_for(text="Armature", cls=ROW, timeout=3.0)
    b.tap(_row(b, "Armature"))
    b.wait_until(lambda: _modifiers(b) == ["ARMATURE"], timeout=5.0, what="the Armature modifier")
    b.wait_until(lambda: not b.find(cls=ROW), timeout=3.0, what="the menus closed")


def test_a_tap_outside_closes_the_menu_and_its_submenu(b):
    _open_menu(b)
    b.tap(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    time.sleep(0.5)
    b.tap(b.view3d_point(0.2, 0.5))
    b.wait_until(lambda: not b.find(cls=ROW), timeout=3.0, what="the menu and its submenu closed")
    assert _modifiers(b) == []
    # The menu opens again (nothing of the last one is left open in Blender).
    b.tap(b.wait_for(text="Add Modifier", cls="SKButton"))
    b.wait_for(text="Generate", cls=ROW)
    b.tap(b.view3d_point(0.2, 0.5))
    b.wait_until(lambda: not b.find(cls=ROW), timeout=3.0, what="the menu closed")


def test_the_lit_label_reads_on_the_glass(b):
    """Generate lit with its submenu open, Bevel lit in the submenu: each lit row's label
    against the glass under it, in the app's picture."""
    _open_menu(b)
    b.hover(_row(b, "Generate"))
    b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
    b.hover(_row(b, "Bevel"))
    time.sleep(1.2)   # (the glass has materialized and come to rest)
    lit = _highlights(b)
    assert len(lit) == 2, "%d highlights with a submenu's row lit" % len(lit)
    picture = b.shot("menu_lit_label")
    for v in lit:
        ground, label, ratio = pixels.label_contrast(picture, v.frame, ORANGE, scale=b.scale)
        where = "the submenu's row" if v.frame[0] < _menu_frame(b)[0] else "the menu's row"
        assert ratio >= CONTRAST - MARGIN, (
            "the lit label on %s measures %.2f to 1 (glass %r, label %r); 4.5 is wanted"
            % (where, ratio, ground, label))
    b.hover_end()


def test_the_lit_label_reads_with_reduce_transparency(b):
    """Reduce Transparency: a person who turns it on wants things clearer. The highlight is the
    same look made solid (the menu's solid material with the accent over it at the glass's own
    alpha, `SKGlassView solidKeepsTintAlpha`), so the label keeps its 4.5 to 1. The look is asked
    of the kit (`b.reduce_transparency`); the Mac's own setting is not touched."""
    _open_menu(b)
    b.reduce_transparency(True)
    try:
        b.hover(_row(b, "Generate"))
        b.wait_for(text="Bevel", cls=ROW, timeout=3.0)
        b.hover(_row(b, "Bevel"))
        time.sleep(1.2)
        lit = _highlights(b)
        assert len(lit) == 2, "%d highlights with a submenu's row lit" % len(lit)
        picture = b.shot("menu_lit_label_solid")
        for v in lit:
            ground, label, ratio = pixels.label_contrast(picture, v.frame, ORANGE, scale=b.scale)
            where = "the submenu's row" if v.frame[0] < _menu_frame(b)[0] else "the menu's row"
            assert ratio >= CONTRAST - MARGIN, (
                "Reduce Transparency: the lit label on %s measures %.2f to 1 (fill %r, label %r); "
                "4.5 is wanted" % (where, ratio, ground, label))
            # The fill is the faint blue, not grey (the tint is there) and not the full blue.
            assert ground[2] - ground[0] >= 12, "Reduce Transparency: the lit row has no blue: %r" % (ground,)
        b.hover_end()
    finally:
        b.reduce_transparency(None)

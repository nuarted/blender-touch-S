"""The SHARiT style's sculpting rail (the user, 12-03: `notes/master-sharit-sculpt-ui-1203.md`, A;
build 1).

The rail is Touch's right column and its panels are Touch's dock parts (the user, 12-03, after
build 1+2: "I want to mimic the way the touch looks"): three toggles, Objects, Divide, Brush, in
the column's glass where Touch's column stands; a tap opens the button's panel where Touch's dock
opens, a second tap closes it; several may be open, stacked top-down in the rail's order with the
dock's gap, each as tall as its content (sharing only when the room is short). On, a toggle has its own on look.

The panels are other files' (`sharit_sculpt_rail.hh`); until one is in the app its button opens
an empty glass card with the panel's name."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

STYLE = "NATIVE_IOS"
BUTTONS = (("sculpt.rail.objects", "Objects"), ("sculpt.rail.divide", "Divide"),
           ("sculpt.rail.brush", "Brush"))
PANEL = "sculpt.rail.panel.%s"


def _rail(b):
    """The SHARiT style, the factory file, every panel of the rail closed. (Which panels are open
    is kept while the app runs, across files, as a sidebar is: a test before may have left one
    open; it is closed by its button, as a person would.)"""
    b.reset(STYLE)
    b.wait_for(timeout=10.0, ident="sculpt.rail.objects")
    for ident, _ in BUTTONS:
        if b.one(ident=ident).get("v") == "1":
            b.tap(b.one(ident=ident))
    for ident, _ in BUTTONS:
        b.wait_until(lambda: b.one(ident=ident).get("v") == "0", what="%s closed" % ident)
    time.sleep(0.5)


def _open(b, key):
    button = b.one(ident="sculpt.rail." + key)
    if button.get("v") != "1":
        b.tap(button)
    b.wait_for(timeout=5.0, ident=PANEL % key)
    time.sleep(0.6)
    return b.one(ident=PANEL % key)


# ---------------------------------------------------------------------------- the rail

def test_the_rail_shows_three_named_buttons_in_the_sharit_style_only(b):
    _rail(b)
    buttons = [b.one(ident=ident) for ident, _ in BUTTONS]
    assert [v.text or v.get("l") for v in buttons] == [name for _, name in BUTTONS], [
        (v.text, v.get("l")) for v in buttons]
    ys = [v.frame[1] for v in buttons]
    assert ys == sorted(ys), "not top to bottom: %r" % ys
    width = b.py(b._OBJC + "result = _sizes()")[2]
    for v in buttons:
        assert v.reachable and v.shown_fully, "%s cannot be reached" % v.text
        assert v.frame[0] + v.frame[2] > width - 80, "%s is not at the right edge" % v.text
        assert v.get("v") == "0", "%s is lit with no panel open" % v.text
    b.reset("TOUCH")
    time.sleep(1.0)
    assert not b.find(ident="sculpt.rail.objects"), "the rail shows in Touch"


def test_a_tap_opens_a_panel_beside_the_rail_and_a_second_closes_it(b):
    _rail(b)
    button = b.one(ident="sculpt.rail.objects")
    b.tap(button)
    panel = b.wait_for(timeout=5.0, ident=PANEL % "objects")
    button = b.one(ident="sculpt.rail.objects")
    assert button.get("v") == "1", "the button is not lit with its panel open"
    assert panel.frame[0] + panel.frame[2] <= button.frame[0], "the panel is not left of the rail"
    assert panel.reachable
    b.tap(button)
    b.wait_gone(ident=PANEL % "objects")
    assert b.one(ident="sculpt.rail.objects").get("v") == "0"


def test_panels_open_together_stack_in_the_rails_order_and_fit_the_window(b):
    _rail(b)
    for key in ("brush", "objects", "divide"):
        b.tap(b.one(ident="sculpt.rail." + key))
        time.sleep(0.4)
    time.sleep(0.6)
    panels = [b.one(ident=PANEL % key) for key in ("objects", "divide", "brush")]
    ys = [p.frame[1] for p in panels]
    assert ys == sorted(ys), "the panels are not in the rail's order: %r" % ys
    height = b.py(b._OBJC + "result = _sizes()")[3]
    for upper, lower in zip(panels, panels[1:]):
        assert upper.frame[1] + upper.frame[3] <= lower.frame[1] + 0.5, "two panels overlap"
    assert panels[-1].frame[1] + panels[-1].frame[3] <= height, "a panel runs off the window"
    for key in ("objects", "divide", "brush"):
        assert b.one(ident="sculpt.rail." + key).get("v") == "1"


# ---------------------------------------------------------------------------- the panels in the app

CLASSES = ("SHSculptObjectsPanel", "SHSculptDividePanel", "SHSculptBrushPanel")

def test_the_three_panels_are_in_the_app_and_open_as_themselves(b):
    """Each panel's class is in the app (a panel file nothing refers to is left out by the linker:
    its keep function, `sharit_sculpt_rail.hh`), and each button opens that panel, not the empty
    card. Fails until all three panels' patches are in."""
    _rail(b)
    found = b.py(b._OBJC + "result = [bool(_objc.objc_getClass(n)) for n in (%s,)]\n"
                 % ", ".join("b%r" % c for c in CLASSES))
    missing = [c for c, ok in zip(CLASSES, found) if not ok]
    assert not missing, "not in the app: %r" % missing
    for key in ("objects", "divide", "brush"):
        b.tap(b.one(ident="sculpt.rail." + key))
        card = b.wait_for(timeout=5.0, ident=PANEL % key)
        assert not b.find(cls="SHSculptRailEmptyPanel", inside=card), "%s opens the empty card" % key


def _close_sharit(b):
    for key in ("objects", "divide", "brush"):
        v = b.one(ident="sculpt.rail." + key)
        if v.get("v") == "1":
            b.tap(v)
            time.sleep(0.3)


def _near(a, b_, tol=1.0):
    return all(abs(x - y) <= tol for x, y in zip(a, b_))


def test_the_rail_and_two_panels_stand_exactly_where_touchs_column_and_dock_do(b):
    """At the same window: the rail's column is Touch's right column's place and width; Objects
    and Divide open stand where Touch's Outliner and Properties open together (the dock: its left
    edge, width, top and the gap between its parts), each within a point; their heights are their
    own content's. Read from Touch itself, not from numbers in this test."""
    _rail(b)
    for key in ("objects", "divide"):
        b.tap(b.one(ident="sculpt.rail." + key))
        time.sleep(0.5)
    time.sleep(1.0)
    column = b.one(ident="sculpt.rail.column").frame
    cards = [b.one(ident=PANEL % key).frame for key in ("objects", "divide")]
    _close_sharit(b)
    b.reset("TOUCH")
    time.sleep(1.0)
    for name in ("Outliner", "Properties"):
        b.tap(b.one(text=name, cls="SKToggleButton"))
        time.sleep(0.8)
    time.sleep(1.5)
    try:
        toggle = b.one(text="Outliner", cls="SKToggleButton").frame
        touch_column = [v.frame for v in b.find(cls="SKGlassView")
                        if v.frame[0] <= toggle[0] and v.frame[0] + v.frame[2] >= toggle[0] + toggle[2]
                        and v.frame[2] < 60][0]
        hosts = [b.one(cls="SHOutlinerHost").frame, b.one(cls="SHPanelHost").frame]
    finally:
        for name in ("Outliner", "Properties"):
            v = b.one(text=name, cls="SKToggleButton")
            if v.get("v") == "1":
                b.tap(v)
                time.sleep(0.3)
    assert _near(column[:3], touch_column[:3]), "the column %r, Touch's %r" % (column, touch_column)
    # Place and width as the dock's parts; each card's height is its own content's (the master,
    # 12-03), the gap between two as the dock's.
    for card, host in zip(cards, hosts):
        assert _near((card[0], card[2]), (host[0], host[2])), "a card at %r, Touch's dock part at %r" % (card, host)
    assert _near((cards[0][1],), (hosts[0][1],)), "the first card's top %r, the dock's %r" % (cards[0], hosts[0])
    gap = cards[1][1] - (cards[0][1] + cards[0][3])
    touch_gap = hosts[1][1] - (hosts[0][1] + hosts[0][3])
    assert _near((gap,), (touch_gap,)), "the gap between cards %r, the dock's %r" % (gap, touch_gap)

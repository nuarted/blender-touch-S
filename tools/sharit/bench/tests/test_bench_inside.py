"""The bench's `inside=` knows a view by its address, not by its place in the view list
(`bench.py`: `Bench._now`). On 12-03 the rail's Brush card opened while a test held the Objects
card from before: the card's place in the list moved, and `inside=card` found nothing though
the button was there. A view held across a re-layout is found again; a view that is gone is an
error, never a match."""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sculpt_steps as s
import test_sculpt_objects_panel as p

BRUSH_PANEL = "sculpt.rail.panel.brush"


def test_a_card_held_while_another_card_closes_still_holds_its_buttons(b):
    """The rail's Brush card opened, then the Objects card opened again (so it comes after the
    Brush card in the list) and found, then the Brush card closed: the Objects card's place in
    the list moves back, and the card held from before still holds the Separate button."""
    p._open(b)
    b.tap(b.wait_for(ident="sculpt.rail.objects"))
    b.wait_gone(ident="sculpt.rail.panel.objects")
    if not b.find(ident=BRUSH_PANEL):
        b.tap(b.wait_for(ident="sculpt.rail.brush"))
    b.wait_for(ident=BRUSH_PANEL)
    b.tap(b.wait_for(ident="sculpt.rail.objects"))
    card = b.wait_for(ident="sculpt.rail.panel.objects")
    b.wait_for(ident="sculpt.objects.separate")
    b.tap(b.wait_for(ident="sculpt.rail.brush"))
    b.wait_gone(ident=BRUSH_PANEL)
    now = b._now(card, b.views())
    assert now != card["i"], "the card kept its place (%d): this test shows nothing" % now
    separate = b.one(ident="sculpt.objects.separate", inside=card)
    assert separate.get("l") == "Separate", separate


def test_a_card_that_is_gone_is_an_error_not_a_match(b):
    """The Objects card found, then closed by its rail button: looking inside it is an error
    that says the card is gone."""
    card = p._open(b)
    b.tap(b.wait_for(ident="sculpt.rail.objects"))
    b.wait_gone(ident="sculpt.objects")
    try:
        b.find(ident="sculpt.objects.separate", inside=card)
    except AssertionError as error:
        assert "is gone" in str(error), error
    else:
        raise AssertionError("inside= a closed card was no error")


for _fn in (test_a_card_held_while_another_card_closes_still_holds_its_buttons,
            test_a_card_that_is_gone_is_an_error_not_a_match):
    _fn.style = s.SHARIT

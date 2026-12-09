"""The bench's reset puts the pie system's pie back as it comes (`bench.py`: `reset_pie`). On
12-03 a pie left open stood at the middle of the screen, taps there stepped it to its Cloth
palette and saved that, and every later test on that bench copy that picks from the first palette
(Sculpt) failed. Judged as a person sees it: the pie's centre names the palette showing."""

import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sculpt_steps as s
import test_pie as pie


def _file(b):
    found = glob.glob(os.path.join(os.path.dirname(b.docs), "Library", "Application Support",
                                   "Blender", "*", "config", "ios_sculpt_pie.json"))
    return found[0] if found else None


def _active(b):
    f = _file(b)
    return json.load(open(f)).get("active") if f and os.path.exists(f) else None


def _centre_title(b, where):
    pie._open_by_squeeze(b, where)
    title = pie._centre(b).text
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)
    return title


def test_a_pie_left_open_on_cloth_is_closed_and_reset(b):
    """The pie open and stepped to Cloth by four taps on its centre (saved so): after the reset
    no pie is open, the file says the first palette, and the pie opens on Sculpt."""
    where = pie._scene(b, s.TOUCH)
    pie._open_by_squeeze(b, where)
    for _ in range(4):
        b.tap(pie._centre(b))
        time.sleep(0.4)
    assert pie._centre(b).text == "Cloth", pie._centre(b).text
    assert _active(b) == 4, _active(b)
    done = b.reset_pie()
    b.reset(s.TOUCH)
    assert pie._pie(b) is None, "the pie is still open"
    assert _active(b) == 0, _active(b)
    where = pie._scene(b, s.TOUCH)
    assert _centre_title(b, where) == "Sculpt"


def test_a_saved_cloth_page_before_the_pie_is_loaded_goes(b):
    """Cloth saved while the app was closed, so the app has not read it yet: the reset takes the
    file away from inside the app, and the pie opens on Sculpt. (12-06: the bench's reset removes
    the saved page, so a run that starts here had none to change: the pie is stepped once first,
    as a person does, and the app saves the page.)"""
    if _file(b) is None:
        where = pie._scene(b, s.TOUCH)
        pie._open_by_squeeze(b, where)
        b.tap(pie._centre(b))
        b.wait_until(lambda: _active(b) == 1, what="the pie's page saved")
        b.pencil_squeeze(where, phases=(0, 2))
        b.wait_gone(cls=pie.PIE)
    b.quit()
    f = _file(b)
    assert f, "no saved pie page in the copy's container"
    data = json.load(open(f))
    data["active"] = 4
    json.dump(data, open(f, "w"))
    b.launch()
    done = b.reset_pie()
    assert "removed ios_sculpt_pie.json" in done, done
    b.reset(s.TOUCH)
    where = pie._scene(b, s.TOUCH)
    assert _centre_title(b, where) == "Sculpt"


test_a_pie_left_open_on_cloth_is_closed_and_reset.style = s.TOUCH
test_a_saved_cloth_page_before_the_pie_is_loaded_goes.style = s.TOUCH

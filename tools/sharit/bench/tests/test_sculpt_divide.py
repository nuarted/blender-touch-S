"""The SHARiT style's sculpting rail: its Divide panel (`sharit_sculpt_divide.mm`; sculpt's part
of the user's order of 12-03, `notes/master-sharit-sculpt-ui-1203.md`), reached as a person
reaches it: the rail's Divide button, then its rows; undo by the style's two-finger tap."""

import time

import sculpt_steps as s

DIVIDE_PANEL = "sculpt.rail.panel.divide"
MODE = "result = bpy.context.mode\n"
HAS_MULTIRES = "result = _multires(_ob()) is not None\n"


def _open_divide(b):
    """The rail's Divide button, tapped; its panel is then there."""
    if not b.find(ident=DIVIDE_PANEL):
        b.tap(b.wait_for(ident="sculpt.rail.divide"))
    return b.wait_for(ident=DIVIDE_PANEL)


def _row(b, name):
    return b.wait_for(ident="sculpt.divide." + name)


def _enabled(view):
    return bool(view.get("en", 1))


def _sculpt(b, levels=None):
    if levels is None:
        s.ball(b, level=3)
    else:
        s.multires_ball(b, levels=levels)
    s.sculpt_mode(b)


# ---------------------------------------------------------------------- the Divide panel

def test_the_rail_replaces_the_old_subdivision_controls_sharit(b):
    """The style's older Divide control at the right is gone while the rail shows; the rail's
    Divide button opens the panel with its five rows; a second tap closes it."""
    _sculpt(b)
    time.sleep(0.6)
    assert not [v for v in b.find(cls="UIButton") if v.text == "Divide"], \
        "the older Divide button is still shown"
    _open_divide(b)
    for name in ("divide", "level", "reconstruct", "delete_higher", "delete_lower"):
        _row(b, name)
    b.tap(b.one(ident="sculpt.rail.divide"))
    b.wait_gone(ident=DIVIDE_PANEL)


def _inside(inner, outer):
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return iw > 0 and ih > 0 and ix >= ox - 0.5 and iy >= oy - 0.5 and \
        ix + iw <= ox + ow + 0.5 and iy + ih <= oy + oh + 0.5


def test_the_panel_shows_no_words_and_its_rows_stand_as_the_user_drew_them_sharit(b):
    """The user's picture and words (12-03, `notes/sharit_divide_layout_user_1203.jpg`): "Get rid
    of the words. I don't need any words"; Divide and Reconstruct "at the very top", the levels
    underneath "1 out of 5" with no text, and "at the very bottom, 2 larger scaled versions of the
    trash can icons". No word is shown in the panel but the level's numbers; each control keeps
    its name for VoiceOver (the level's value read "n of total"); Divide and Reconstruct are
    equal tiles side by side above the level, which is as wide as both; the two deletes are below
    it, larger than a 44-point icon, each centred in its half."""
    _sculpt(b, levels=2)
    panel = _open_divide(b)
    shown = [v.get("t") for v in b.find(cls="UILabel") if (v.get("t") or "").strip() and
             _inside(v.frame, panel.frame)]
    assert not [t for t in shown if any(c.isalpha() for c in t)], shown
    level = _row(b, "level")
    assert level.get("l") == "Subdivision", level
    b.wait_until(lambda: _row(b, "level").get("v") == "2 of 2", what="the level read 2 of 2 (%r)" %
                 (_row(b, "level"),))
    divide, reconstruct = _row(b, "divide"), _row(b, "reconstruct")
    hi, lo = _row(b, "delete_higher"), _row(b, "delete_lower")
    for view, name in ((divide, "Divide"), (reconstruct, "Reconstruct"), (hi, "Delete Higher"),
                       (lo, "Delete Lower")):
        assert view.get("l") == name, view
    dx, dy, dw, dh = divide.frame
    rx, ry, rw, rh = reconstruct.frame
    lx, ly, lw, lh = level.frame
    assert abs(dw - rw) < 1.0 and abs(dy - ry) < 1.0 and dx < rx and dh >= 44, (divide, reconstruct)
    assert ly >= dy + dh - 0.5 and lx <= dx + 0.5 and lx + lw >= rx + rw - 0.5, (level, divide, reconstruct)
    for view in (hi, lo):
        x, y, w, h = view.frame
        assert y >= ly + lh - 0.5 and w > 44 and abs(w - h) < 0.6, view
    hx, lox = hi.center[0], lo.center[0]
    middle = lx + lw / 2.0
    assert abs((hx - lx) - (middle - hx)) < 2.0 and abs((lox - middle) - (lx + lw - lox)) < 2.0, \
        (hi, lo, level)


def test_divide_in_the_panel_adds_a_level_and_one_undo_takes_it_off_sharit(b):
    """On a plain mesh Divide adds the Multires modifier and its first level, the panel's level
    reads "1 / 1", and one Undo (the style's two-finger tap) leaves the plain mesh again."""
    _sculpt(b)
    _open_divide(b)
    b.tap(_row(b, "divide"))
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] == 1, what="one level")
    assert s.sculpted_faces(b) == 6 * 4 ** 4, s.sculpted_faces(b)
    b.wait_until(lambda: _row(b, "level").get("v") == "1 of 1",
                 what="the level shown as 1 / 1 (%r)" % (_row(b, "level"),))
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: not s.run(b, HAS_MULTIRES), timeout=6.0,
                 what="one Undo to take the modifier off")
    assert b.py(MODE) == "SCULPT", b.py(MODE)


def test_the_panels_level_and_delete_higher_sharit(b):
    """On the top level Delete Higher is dim; the level typed lower is the level sculpted (and
    no undo step: a property set in Sculpt Mode is none in Blender); Delete Higher then takes the
    levels above it off in one step, and one Undo brings them back."""
    _sculpt(b, levels=3)
    _open_divide(b)
    b.wait_until(lambda: not _enabled(_row(b, "delete_higher")),
                 what="Delete Higher dim on the top level")
    assert _enabled(_row(b, "delete_lower")), _row(b, "delete_lower")
    before = s.undo_steps(b)
    b.type_number(_row(b, "level"), "1")
    b.wait_until(lambda: s.levels(b)[2] == 1, what="level 1 sculpted (levels %r)" % (s.levels(b),))
    assert s.sculpted_faces(b) == 6 * 4 ** 1, s.sculpted_faces(b)
    assert s.undo_steps(b) == before, (before[-2:], s.undo_steps(b)[-3:])
    b.wait_until(lambda: _enabled(_row(b, "delete_higher")), what="Delete Higher lit")
    b.tap(_row(b, "delete_higher"))
    b.wait_until(lambda: s.levels(b)[0] == 1, what="the levels above 1 gone")
    assert s.undo_steps(b) == before + ["Delete Higher Levels"], s.undo_steps(b)[-3:]
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: s.levels(b)[0] == 3, timeout=6.0, what="one Undo to bring them back")


def test_reconstruct_in_the_panel_rebuilds_levels_under_a_dense_mesh_sharit(b):
    """Reconstruct on a dense plain mesh adds the modifier with levels rebuilt under it; the
    surface sculpted keeps its faces."""
    _sculpt(b)
    faces = s.sculpted_faces(b)
    _open_divide(b)
    b.tap(_row(b, "reconstruct"))
    b.wait_until(lambda: s.run(b, HAS_MULTIRES) and s.levels(b)[0] >= 1, timeout=20.0,
                 what="levels rebuilt under the mesh")
    assert s.sculpted_faces(b) == faces, (faces, s.sculpted_faces(b))


for _name, _fn in list(globals().items()):
    if _name.startswith("test_"):
        _fn.style = s.SHARIT

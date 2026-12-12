# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
A button that opens a menu of more choices shows the More glyph, three dots in a row, not three
lines (the user, 12-09: "If Apple does the ... more button, let's use the Apple way to do it ...
if we do have hamburger menus anywhere else, we need the more button like Apple has. I could think
of that menu that's next to the object and edit mode.").

The glyph is one for the whole app (`SKMoreSymbol`, the kit's): the top row's Menus and the mode
row's menus of the editor ("View, Select, Add, Object") draw it. Mode Options has its own glyph
(slider.horizontal.3, the master's ruling 12-10; `test_mode_row_centre`). VoiceOver's labels stay.

Read from the app's own picture of its window, as a person tells the two apart: three dots are
three marks side by side on one line; three lines are one mark across and three down.
"""

import time

import sculpt_steps as s
import test_sculpt_controls as sc


def _lum(rgb):
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]


def _ink(b, pic, view):
    """The glyph in `view`, from the picture: rows of booleans (a pixel unlike the button's own
    ground), cut to the glyph's box, and the pixels a point."""
    k = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    x0, y0 = int((x - b.screen[0]) * k), int((y - b.screen[1]) * k)
    x1, y1 = int((x + w - b.screen[0]) * k), int((y + h - b.screen[1]) * k)
    lum = [[_lum(b.picture_rgb(pic, px, py)) for px in range(x0, x1)] for py in range(y0, y1)]
    flat = sorted(v for row in lum for v in row)
    ground = flat[len(flat) // 2]
    ink = [[abs(v - ground) > 70 for v in row] for row in lum]
    rows = [i for i, row in enumerate(ink) if any(row)]
    cols = [j for j in range(len(ink[0])) if any(row[j] for row in ink)]
    assert rows and cols, "no glyph in %r" % (view,)
    return [row[cols[0]:cols[-1] + 1] for row in ink[rows[0]:rows[-1] + 1]], k


def _runs(line):
    return sum(1 for i, v in enumerate(line) if v and (i == 0 or not line[i - 1]))


def _is_three_dots(b, pic, view, what):
    ink, k = _ink(b, pic, view)
    h, w = len(ink), len(ink[0])
    across = _runs([any(row[j] for row in ink) for j in range(w)])
    down = _runs([any(row) for row in ink])
    assert (across, down) == (3, 1), \
        "%s: %d marks across and %d down (three dots are 3 and 1, three lines 1 and 3); " \
        "the glyph is %.1f x %.1f points" % (what, across, down, w / k, h / k)


def test_the_top_rows_menus_is_the_more_glyph(b):
    b.reset()
    time.sleep(1.0)
    menus = [v for v in b.find(text="Menus", cls="SKButton") if v.reachable]
    assert menus, "no Menus button"
    top = min(menus, key=lambda v: v.frame[1])
    pic = b.picture("more_buttons_top_row")
    _is_three_dots(b, pic, top, "the top row's Menus")


def test_the_mode_rows_menus_are_the_more_glyph(b):
    """The mode row's menus of the editor, in the row that is short of room: Sculpt Mode entered
    in a window 834 points wide, the 11 inch iPad upright, where the mode's popovers fold into
    Mode Options (`test_sculpt_controls`). Mode Options takes its own glyph there, not More
    (`test_mode_row_centre.test_mode_options_has_the_options_glyph_not_more`)."""
    start = b.py(b._OBJC + "result = _sizes()")
    try:
        sc._at_width(b, 834, 1032)
        pic = b.picture("more_buttons_mode_row")
        for name in ("View, Select, Add, Object",):
            found = [v for v in b.find(text=name, cls="SKButton") if v.reachable]
            assert len(found) == 1, "%d buttons named %r" % (len(found), name)
            _is_three_dots(b, pic, found[0], name)
    finally:
        sc._restore(b, start)


test_the_mode_rows_menus_are_the_more_glyph.style = s.TOUCH


# ---------------------------------------------------------------------- riders (the master, 12-09)

def test_the_sharit_styles_file_menu_shows_saves_floppy_disk(b):
    """One Save picture in the whole app: the -=S=- style's own File menu (the system's) shows
    Save with the app's floppy disk, drawn by Blender from the one SVG and kept by the native bar
    as a template image; it was the system's "square.and.arrow.down", which Touch shows for
    Import. Read from the menu the button holds: Save's picture is an image of the app's (not a
    system symbol), a template; Save As keeps its system symbol."""
    time.sleep(1.0)  # (The runner has put the app in the -=S=- style: no reset here.)
    v = b.one(text="File", cls="GHOSTMenuButton")
    got = b.py(b._OBJC + (
        "_v = ctypes.c_void_p(%d)\n"
        "_s = lambda o: ctypes.string_at(_msg(o, b'UTF8String')).decode() if o else ''\n"
        "_items = _msg(_msg(_v, b'menu'), b'children')\n"
        "result = {}\n"
        "for i in range(_msg(_items, b'count', restype=ctypes.c_ulong)):\n"
        "    it = _msg(_items, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))\n"
        "    im = _msg(it, b'image')\n"
        "    result[_s(_msg(it, b'title'))] = None if not im else [\n"
        "        bool(_msg(im, b'isSymbolImage', restype=ctypes.c_bool)),\n"
        "        int(_msg(im, b'renderingMode', restype=ctypes.c_long))]\n") % int(v["a"], 16))
    assert got.get("Save") == [False, 2], \
        "the File menu's Save does not show the app's own template picture: %r" % (got,)
    save_as = [k for k in got if k.startswith("Save As")]
    assert save_as and got[save_as[0]] and got[save_as[0]][0] is True, got


test_the_sharit_styles_file_menu_shows_saves_floppy_disk.style = s.SHARIT


def test_the_sharit_styles_bar_menu_buttons_answer_a_touch_44_points_high(b):
    """File, the mode and the workspace are drawn 36 points high and answer a touch 44 high
    (Apple's minimum; the layout check found "File" 60 x 36): a tap in the four points above
    File's picture opens nothing else and reaches File (the bench's reach test asks the app
    which view a touch there goes to)."""
    time.sleep(1.0)  # (The runner has put the app in the -=S=- style: no reset here.)
    v = b.one(text="File", cls="GHOSTMenuButton")
    x, y, w, h = v.frame
    assert h <= 36.5, "File's picture grew: %r" % (v.frame,)
    for dy in (-3.0, h + 3.0):
        hit = b.py(b._OBJC + (
            "class _Pt(ctypes.Structure):\n"
            "    _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double)]\n"
            "_v = ctypes.c_void_p(%d)\n"
            "result = bool(_msg(_v, b'pointInside:withEvent:', _Pt(%f, %f), None,"
            " restype=ctypes.c_bool, argtypes=(_Pt, ctypes.c_void_p)))\n")
            % (int(v["a"], 16), w / 2.0, dy))
        assert hit, "File does not answer a touch %.0f points %s its picture" % (
            3, "above" if dy < 0 else "below")


test_the_sharit_styles_bar_menu_buttons_answer_a_touch_44_points_high.style = s.SHARIT

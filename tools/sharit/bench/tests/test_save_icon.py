# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Save's icon is a floppy disk (the user, 12-09: "Change that check mark to like a standard floppy
disk save icon ... a simple version, but like a more standardized save icon that people would
understand as save. I don't think the check mark is actually coming across as that.").

Blender's icon for Save is `FILE_TICK` (`space_topbar.py`: `wm.save_mainfile`, `icon='FILE_TICK'`),
itself a floppy disk; -=S=- drew it as the system's "checkmark". The system has no floppy disk, so
the app's own is drawn (`release/datafiles/icons_svg/sharit_save.svg`: outline, shutter, label)
wherever Blender asks for `FILE_TICK`.

Read from the app's own picture of its window, as a person reads the glyph: a closed outline about
as wide as it is tall (a check mark has no left side and no bottom), and, down its middle, the
shutter's lower edge and the label's upper edge between the outline's top and bottom.
"""

import time


def _lum(rgb):
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]


def _ink(b, pic, view):
    """The glyph in `view`, from the picture: rows of booleans (a pixel unlike the button's own
    ground), cut to the glyph's box, and the pixels a point."""
    s = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    x0, y0 = int((x - b.screen[0]) * s), int((y - b.screen[1]) * s)
    x1, y1 = int((x + w - b.screen[0]) * s), int((y + h - b.screen[1]) * s)
    lum = [[_lum(b.picture_rgb(pic, px, py)) for px in range(x0, x1)] for py in range(y0, y1)]
    flat = sorted(v for row in lum for v in row)
    ground = flat[len(flat) // 2]  # (The glyph is thin lines: most of the button is its ground.)
    ink = [[abs(v - ground) > 70 for v in row] for row in lum]
    rows = [i for i, row in enumerate(ink) if any(row)]
    cols = [j for j in range(len(ink[0])) if any(row[j] for row in ink)]
    assert rows and cols, "no glyph in %r" % (view,)
    cut = [row[cols[0]:cols[-1] + 1] for row in ink[rows[0]:rows[-1] + 1]]
    return cut, s


def _runs(line):
    """How many separate stretches of ink a line of pixels crosses."""
    return sum(1 for i, v in enumerate(line) if v and (i == 0 or not line[i - 1]))


def _reads_as_a_floppy_disk(b, pic, view, what):
    ink, s = _ink(b, pic, view)
    h, w = len(ink), len(ink[0])
    assert w >= 12 * s and h >= 12 * s, "%s: the glyph is %.1f x %.1f points" % (what, w / s, h / s)
    assert abs(w - h) <= 0.12 * max(w, h), \
        "%s: the glyph is %.1f x %.1f points, not a disk's square" % (what, w / s, h / s)
    band = max(2, int(round(w * 0.12)))
    # The outline: the left side and the bottom whole, the top and the right but for the cut
    # corner (a check mark fills a fraction of each).
    left = sum(1 for row in ink if any(row[:band])) / float(h)
    right = sum(1 for row in ink if any(row[-band:])) / float(h)
    top = sum(1 for j in range(w) if any(row[j] for row in ink[:band])) / float(w)
    bottom = sum(1 for j in range(w) if any(row[j] for row in ink[-band:])) / float(w)
    sides = "left %.2f, right %.2f, top %.2f, bottom %.2f" % (left, right, top, bottom)
    assert left > 0.8 and bottom > 0.8 and right > 0.6 and top > 0.6, \
        "%s: no closed outline (%s of each side drawn)" % (what, sides)
    # Down the middle: the top, the shutter's lower edge, the label's upper edge, the bottom.
    middle = [any(row[w // 2 - 1:w // 2 + 2]) for row in ink]
    assert _runs(middle) >= 4, \
        "%s: %d lines down the middle, not a disk's four (top, shutter, label, bottom)" % (
            what, _runs(middle))


def test_saves_icon_is_a_floppy_disk(b):
    b.reset()
    time.sleep(1.0)
    save = b.one(text="Save", cls="SKButton")
    pic = b.picture("save_icon_top_row")
    _reads_as_a_floppy_disk(b, pic, save, "the top row's Save")
    # (And it still saves: `test_core.save_writes_the_file`.)

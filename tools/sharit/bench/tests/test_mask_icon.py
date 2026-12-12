# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Mask's picture (12-09; the user: "the mask icon. It's a picture of a mask and a brush. I
think that's too many things in the icon ... just put a straight view, front view of a mask, a
very simple version of a mask shape for that icon. Get rid of the brush").

The pie's Mask entries showed the system's "theatermask.and.paintbrush" (the pie's word table,
`GHOST_NativeUIIOS.mm`). Now they show the app's own mask seen from the front, Blender's
`sharit_mask.svg` (`ICON_SHARIT_MASK`), drawn once by Blender and kept by the native side as a
template (as the File menu's Save is). Box Mask and Lasso Mask show their own shapes. Read from
the pie as a person opens it: the controller's stick click, then L1 to the Select palette."""

import time

import sculpt_steps as s
import test_pie as pie



def _picture_of(b, view):
    return b.py(b._OBJC + (
        "_v = ctypes.c_void_p(%d)\n"
        "_s = lambda o: ctypes.string_at(_msg(o, b'UTF8String')).decode() if o else ''\n"
        "result = None\n"
        "_subs = _msg(_v, b'subviews')\n"
        "for i in range(_msg(_subs, b'count', restype=ctypes.c_ulong)):\n"
        "    sv = _msg(_subs, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))\n"
        "    if _s(_msg(_msg(sv, b'class'), b'description')) == 'UIImageView':\n"
        "        im = _msg(sv, b'image')\n"
        "        if im:\n"
        "            result = [bool(_msg(im, b'isSymbolImage', restype=ctypes.c_bool)),\n"
        "                      int(_msg(im, b'renderingMode', restype=ctypes.c_long))]\n"
        "            break\n") % int(view["a"], 16))


def _select_palette(b):
    s.ball(b)
    s.sculpt_mode(b)
    b.gamepad()
    b.gamepad(buttons=("stick",))
    b.wait_for(cls=pie.PIE)
    for _ in range(4):
        if "Mask" in [n for n, _ in pie._elements(b)]:
            return
        b.gamepad(buttons=("l1",))
        time.sleep(0.6)
    raise AssertionError("no palette of the pie shows Mask: %r" % ([n for n, _ in pie._elements(b)],))


def _close(b):
    for _ in range(3):
        b.gamepad(buttons=("b",))
    b.gamepad_off()


def _the_pies_mask_is_a_mask_seen_from_the_front(b, style):
    """The Select palette's Mask shows the app's own picture (not a system symbol), a template so
    it takes the pie's colour; Face Set Paint beside it keeps its system symbol."""
    try:
        _select_palette(b)
        time.sleep(0.5)
        got = _picture_of(b, pie._entry(b, "Mask"))
        assert got == [False, 2], "the pie's Mask does not show the app's mask (a template): %r" % (got,)
        beside = _picture_of(b, pie._entry(b, "Face Set Paint"))
        assert beside and beside[0] is True, "Face Set Paint lost its symbol: %r" % (beside,)
        b.picture("mask_icon_pie")
    finally:
        _close(b)


for _style, _tag in s.STYLES:
    def _t(b, _s=_style):
        _the_pies_mask_is_a_mask_seen_from_the_front(b, _s)
    _t.style = _style
    _t.__doc__ = _the_pies_mask_is_a_mask_seen_from_the_front.__doc__
    _t.__name__ = "test_the_pies_mask_is_a_mask_seen_from_the_front_%s" % _tag
    globals()[_t.__name__] = _t
del _t

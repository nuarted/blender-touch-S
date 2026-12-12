# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An app that takes no touch at all (the master, 12-10: "the worst thing a person can meet").

Run 29 left the native overlay window with a presentation's container and nothing in it (a plain
view over the top and the keyboard's alignment view below), and that container took every touch
(`gpencil_pie.a_double_tap_goes_between_the_pen_and_the_eraser`, window out of sight). Asked here:
can a person leave the app so by putting it out of sight while an alert opens or closes? The
alert is the app's own (the interface switch's "Switch to ...?", and Save As's name, which brings
the keyboard), presented as the menus present it; the app goes out of sight by the Mac's Hide
(the window hidden, the app in the background), and comes back as a person brings it back.

After it is back: no presentation is left without its controller, nothing of the overlay window
takes a touch over the view, and a touch on the view reaches Blender."""

import subprocess
import time

import bench
import test_view_lock as vl

# The overlay window, its root controller and what it presents, its containers, and whether it
# takes a touch at a few points over the view (a window that lets touches through gives nil).
STATE = bench.Bench._OBJC + r"""
_objc.object_getClassName.restype = ctypes.c_char_p
_objc.object_getClassName.argtypes = [ctypes.c_void_p]
def _cls(o):
    return _objc.object_getClassName(o).decode() if o else ""
def _list(arr):
    return [_msg(arr, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))
            for i in range(_msg(arr, b'count', restype=ctypes.c_ulong))]
class _Pt(ctypes.Structure):
    _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double)]
_wins = []
for _s in _list(_msg(_msg(_app, b'connectedScenes'), b'allObjects')):
    if _msg(_s, b'respondsToSelector:', _objc.sel_registerName(b'windows'),
            restype=ctypes.c_bool, argtypes=(ctypes.c_void_p,)):
        _wins += _list(_msg(_s, b'windows'))
_out = []
for _w in _wins:
    if _cls(_w) != 'GHOSTNativeOverlayWindow':
        continue
    _root = _msg(_w, b'rootViewController')
    _pres = _msg(_root, b'presentedViewController') if _root else None
    _subs = [_cls(v) + ":" + str(len(_list(_msg(v, b'subviews'))))
             for v in _list(_msg(_w, b'subviews'))]
    _hits = []
    for _x, _y in ((688, 200), (688, 520), (300, 800), (1100, 300)):
        _h = _msg(_w, b'hitTest:withEvent:', _Pt(_x, _y), None, argtypes=(_Pt, ctypes.c_void_p))
        _hits.append(_cls(_h))
    _out.append({"root": _cls(_root), "presented": _cls(_pres), "subviews": _subs,
                 "hits": _hits, "hidden": bool(_msg(_w, b'isHidden', restype=ctypes.c_bool))})
result = _out
"""

_UI = bench.Bench._OBJC + r"""
def _ns(s):
    return _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', s.encode(),
                argtypes=(ctypes.c_char_p,))
_ui = _msg(_objc.objc_getClass(b'GHOSTNativeUI'), b'shared')
"""

# The interface switch's question, as the Interface menu asks it (nothing is chosen: the bench
# dismisses it).
PRESENT_SWITCH = _UI + r"""
_msg(_ui, b'askSwitchInterface:name:', _ns('org.blender.classic'), _ns('Blender'),
     restype=None, argtypes=(ctypes.c_void_p, ctypes.c_void_p))
result = True
"""

# Save As's name (a text field: the keyboard comes with it), as after the Files picker.
PRESENT_SAVE_AS = _UI + r"""
_url = _msg(_objc.objc_getClass(b'NSURL'), b'fileURLWithPath:', _ns(bpy.app.tempdir or '/tmp'),
            argtypes=(ctypes.c_void_p,))
_msg(_ui, b'askFileNameIn:', _url, restype=None, argtypes=(ctypes.c_void_p,))
result = True
"""

# The overlay controller's presentation closed from code, animated, as a menu closes it.
DISMISS = _UI + r"""
_c = _msg(_ui, b'valueForKey:', _ns('_overlayController'), argtypes=(ctypes.c_void_p,))
_p = _msg(_c, b'presentedViewController') if _c else None
if _p:
    _msg(_c, b'dismissViewControllerAnimated:completion:', True, None, restype=None,
         argtypes=(ctypes.c_bool, ctypes.c_void_p))
result = bool(_p)
"""

HIDE = bench.Bench._OBJC + (
    "_nsc = _objc.objc_getClass(b'NSApplication')\n"
    "_nsapp = _msg(_nsc, b'sharedApplication') if _nsc else None\n"
    "if _nsapp:\n"
    "    _msg(_nsapp, b'hide:', None, restype=None, argtypes=(ctypes.c_void_p,))\n"
    "result = bool(_nsapp)\n")


def _state(b):
    s = b.py(STATE)
    assert s, "no native overlay window"
    return s[0]


def _hide(b):
    assert b.py(HIDE), "the app has no NSApplication to hide (not on the Mac?)"
    end = time.time() + 5.0
    while time.time() < end and b.in_background() is not True:
        time.sleep(0.1)
    assert b.in_background() is True, "the Hide did not put the app in the background"


def _back(b):
    """Back to the front, as a person clicks the app in the Dock (`open -b` activates it)."""
    subprocess.run(["open", "-b", bench.BUNDLE_ID], capture_output=True)
    end = time.time() + 5.0
    while time.time() < end and b.in_background() is not False:
        time.sleep(0.1)
    assert b.in_background() is False, "the app did not come back to the front"
    time.sleep(1.5)


def _clean(b, what):
    """Nothing presented, no container beyond the root's, no touch taken over the view."""
    end = time.time() + 4.0
    while True:
        s = _state(b)
        stuck = [v for v in s["subviews"][1:] if v.startswith("UITransitionView")]
        taken = [h for h in s["hits"] if h]
        if not s["presented"] and not stuck and not taken:
            return s
        if time.time() > end:
            raise AssertionError("%s: the overlay window is left %s" % (what, s))
        time.sleep(0.25)


def _touch_reaches_blender(b):
    """A person's check: the view takes a two-finger pan (its view moves)."""
    b.reset()
    before = vl._view(b)
    p = b.view3d_point(0.5, 0.55)
    samples = []
    for n, off in ((1, -40.0), (2, 40.0)):
        samples.append((0, n, "b", p[0] + off, p[1]))
        for i in range(1, 21):
            samples.append((i * 20, n, "m", p[0] + off + 5.0 * i, p[1]))
        samples.append((520, n, "e", p[0] + off + 100.0, p[1]))
    samples.sort(key=lambda s: s[0])
    b.touch(samples)
    time.sleep(0.5)
    assert vl._view(b) != before, "a two-finger pan over the view did nothing"


def _shown(b):
    end = time.time() + 4.0
    while time.time() < end:
        if _state(b)["presented"]:
            return True
        time.sleep(0.1)
    return False


def _run(b, present, order):
    assert not _state(b)["presented"], "something is presented before the test: %s" % _state(b)
    try:
        if order == "dismissed out of sight":
            b.py(present)
            assert _shown(b), "the alert did not open"
            time.sleep(0.6)
            _hide(b)
            b.py(DISMISS)
            time.sleep(1.0)
            _back(b)
        elif order == "hidden while it opens":
            # The present and the Hide in one turn of the app: the alert is still animating in.
            b.py(present + HIDE.replace(bench.Bench._OBJC, ""))
            _hide(b)
            time.sleep(1.0)
            _back(b)
            b.py(DISMISS)
            time.sleep(1.0)
        elif order == "hidden while it closes":
            b.py(present)
            assert _shown(b), "the alert did not open"
            time.sleep(0.6)
            b.py(DISMISS + HIDE.replace(bench.Bench._OBJC, ""))
            _hide(b)
            time.sleep(1.0)
            _back(b)
        _clean(b, order)
        _touch_reaches_blender(b)
    finally:
        if b.in_background():
            _back(b)
        b.py(DISMISS)


def _case(present, order):
    def test(b):
        _run(b, present, order)
    return test


for _name, _present in (("switch", PRESENT_SWITCH), ("save_as", PRESENT_SAVE_AS)):
    for _order in ("dismissed out of sight", "hidden while it opens", "hidden while it closes"):
        _t = _case(_present, _order)
        _t.__name__ = "test_%s_alert_%s_leaves_nothing_taking_touches" % (
            _name, _order.replace(" ", "_"))
        globals()[_t.__name__] = _t
del _t


def test_the_bench_reset_dismisses_what_a_test_left_presented_and_names_it(b):
    """The bench's own reset (sculpt, 12-10): an alert a test left open is dismissed before
    anything taps, and named in the log (`Bench.reset_presented`)."""
    b.py(PRESENT_SAVE_AS)
    assert _shown(b), "the alert did not open"
    b.reset()
    assert any("UIAlertController" in chain for _, _, chain, _ in b.reset_presented), \
        b.reset_presented
    _clean(b, "after the reset")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A hit test made with no event is a question, not a touch: UIKit asks it, the editor canvas
asks it for every touch it filters (`sharit_editor_canvas.mm`), and the bench's view list asks it
of every view. A nil event's type reads as 0, which is `UIEventTypeTouches`, so a
`hitTest:withEvent:` that tests only `event.type` takes each such question for a touch.

The sweep (12-04) after the name panels' fault (`test_name_panels.py`): the overrides in SHARiT
and its kit return a view and nothing more, except SHARiT's overlay window (fixed with the name
panels) and the kit's popover host (`SKPopover.m`): a pass-through popover (non-modal, a tap
outside closes it and reaches what is under it) was closed by any hit test outside it. No popover
in SHARiT is pass-through yet; the kit offers it, so the test presents one as a caller would.
(The tap outside that still closes it is a real UIKit touch, which the bench cannot send to
the keyboard's window; the fix leaves that path as it was.)
"""

import time

PROBE = "SHNilHitProbe"

_PRESENT = r"""
class _Size(ctypes.Structure):
    _fields_ = [('w', ctypes.c_double), ('h', ctypes.c_double)]
_cls = lambda n: _objc.objc_getClass(n)
_str = lambda s: _msg(_cls(b'NSString'), b'stringWithUTF8String:', s, argtypes=(ctypes.c_char_p,))
_content = _msg(_msg(_cls(b'UIView'), b'alloc'), b'init')
_msg(_content, b'setAccessibilityIdentifier:', _str(b'%s'), argtypes=(ctypes.c_void_p,))
_msg(_content, b'setBackgroundColor:', _msg(_cls(b'UIColor'), b'systemBackgroundColor'),
     argtypes=(ctypes.c_void_p,))
_win = _msg(_msg(_app, b'windows'), b'objectAtIndex:', 0, argtypes=(ctypes.c_ulong,))
_view = _msg(_msg(_win, b'rootViewController'), b'view')
_msg(_cls(b'SKPopover'),
     b'presentContent:preferredSize:fromRect:inView:options:onDismiss:',
     _content, _Size(220.0, 120.0), _Rect(400.0, 300.0, 40.0, 40.0), _view, 1 << 3, None,
     restype=None,
     argtypes=(ctypes.c_void_p, _Size, _Rect, ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p))
_msg(_content, b'setTag:', 4711, argtypes=(ctypes.c_long,))
result = True
""" % PROBE

_ASK = r"""
class _P(ctypes.Structure):
    _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double)]
_ws = _msg(_app, b'windows')
_all = [_msg(_ws, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))
        for i in range(_msg(_ws, b'count', restype=ctypes.c_ulong))]
_w = [w for w in _all if _msg(w, b'viewWithTag:', 4711, argtypes=(ctypes.c_long,))]
result = None
if _w:
    _hits = [_msg(_w[0], b'hitTest:withEvent:', _P(x, y), None, argtypes=(_P, ctypes.c_void_p))
             for x, y in ((60.0, 900.0), (1200.0, 200.0), (700.0, 700.0))]
    result = [bool(h) for h in _hits]
"""

_DISMISS = ("_msg(_objc.objc_getClass(b'SKPopover'), b'dismissCurrentAnimated:', False,"
            " restype=None, argtypes=(ctypes.c_bool,))\n"
            "result = True\n")


def _shown(b):
    return bool(b.find(ident=PROBE))


def test_a_pass_through_popover_stays_open_when_asked_with_no_event(b):
    """The kit's popovers are in the keyboard's window (`UITextEffectsWindow`), which the
    bench's touches and view list pass by; the test asks that window as UIKit and the editor
    canvas do: `hitTest:withEvent:` with no event at places outside the popover. Each answer is
    "nothing here" (the popover lets touches through), and the popover stays."""
    b.py(b._OBJC + _PRESENT)
    try:
        b.wait_until(lambda: _shown(b), timeout=3.0, what="the pass-through popover shown")
        answers = []
        for _ in range(4):
            answers.append(b.py(b._OBJC + _ASK))
            time.sleep(0.5)
        assert _shown(b), "the pass-through popover closed by itself within 2 s (%r)" % answers
        assert answers == [[False] * 3] * 4, \
            "outside the pass-through popover a hit test found a view: %r" % answers
    finally:
        b.py(b._OBJC + _DISMISS)

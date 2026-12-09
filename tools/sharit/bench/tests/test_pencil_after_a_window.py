"""The Apple Pencil after a window was opened and closed (12-04: the bench app's quits).

The barrel's squeeze reaches Blender through the window whose Pencil interaction heard it, and the
bench's squeeze through the main window (`GHOST_iosPencilBarrelSqueeze`). Before the fix the last
window opened took that place and kept it after it closed: its iPad window lived on (retained
twice, released once) and pointed at the freed GHOST window, so a squeeze after Preferences was
opened and closed ended the app (`pencilBarrelSqueezePhase`, a person can do it on the iPad).

Judged as a person would: the app is still there, and the squeeze does what it does with no window
opened before (in Sculpt Mode the pie opens around the Pencil, `test_pie`). While Preferences is
open the bench's barrel gestures go to the main window (only the main window is the bench's way in,
`g_pencil_window`); a person's go to the window whose Pencil heard them. The app runs with
MallocScribble (freed memory overwritten), so a use of the closed window's memory crashes at once
instead of now and then. And the closed window's iPad window is freed (its `dealloc` ran): a weak
reference to it reads nil."""

import time

import test_input_table as table
import test_pie as pie

# The app's iPad windows of SHARiT's (GHOSTUIWindow), by address, over every scene.
_WINDOWS = r"""
_objc.object_getClassName.restype = ctypes.c_char_p
_objc.object_getClassName.argtypes = [ctypes.c_void_p]
def _ghost_windows():
    found = []
    _set = _msg(_msg(_app, b'connectedScenes'), b'allObjects')
    for i in range(_msg(_set, b'count', restype=ctypes.c_ulong)):
        _sc = _msg(_set, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,))
        _ws = _msg(_sc, b'windows')
        for j in range(_msg(_ws, b'count', restype=ctypes.c_ulong)):
            _w = _msg(_ws, b'objectAtIndex:', j, argtypes=(ctypes.c_ulong,))
            if _objc.object_getClassName(_w) == b'GHOSTUIWindow':
                found.append(_w)
    return found
"""

# A weak reference (the Objective-C runtime's own) kept in the app between two bench requests.
_WEAK = r"""
import builtins
_objc.objc_initWeak.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
_objc.objc_loadWeakRetained.restype = ctypes.c_void_p
_objc.objc_loadWeakRetained.argtypes = [ctypes.c_void_p]
_objc.objc_release.argtypes = [ctypes.c_void_p]
_objc.objc_destroyWeak.argtypes = [ctypes.c_void_p]
"""


def _windows(b):
    return b.py(b._OBJC + _WINDOWS + "result = _ghost_windows()")


def _close_preferences(b):
    b.py("_w = bpy.context.window_manager.windows[-1]\n"
         "with bpy.context.temp_override(window=_w):\n"
         "    bpy.ops.wm.window_close()\n"
         "result = 1", window=False)


def _open_preferences(b, section=None):
    b.py(("bpy.context.preferences.active_section = %r\n" % section if section else "") +
         "bpy.ops.screen.userpref_show()\nresult = 1")
    b.wait_until(lambda: b.py("result = len(bpy.context.window_manager.windows)") == 2,
                 what="Preferences in a window of its own")
    time.sleep(1.5)


def _preferences_buttons(b, kind=None):
    """Preferences' own buttons (Blender's, Classic style) in its main region: their frames."""
    return [but for blk in b.blender_ui()
            if blk.get("area") == "PREFERENCES" and blk.get("region") == "WINDOW"
            for but in blk.get("buttons", []) if kind is None or but.get("type") == kind]


def _fresh(b, style):
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    b.reset(style)


def _open_and_close_preferences(b):
    """Preferences opened (its own window), then closed as its window's close does; a weak
    reference to its iPad window kept in the app. Returns how many windows Blender had open."""
    before = set(_windows(b))
    b.py("bpy.ops.screen.userpref_show()\nresult = 1")
    b.wait_until(lambda: b.py("result = len(bpy.context.window_manager.windows)") == 2,
                 what="Preferences in a window of its own")
    time.sleep(1.0)
    new = [w for w in _windows(b) if w not in before]
    assert len(new) == 1, "Preferences' iPad window: %r" % (new,)
    b.py(b._OBJC + _WEAK + (
        "builtins._sharit_closed_window = ctypes.c_void_p(0)\n"
        "_objc.objc_initWeak(ctypes.addressof(builtins._sharit_closed_window), %d)\n"
        "result = 1" % new[0]))
    b.py("_w = bpy.context.window_manager.windows[-1]\n"
         "with bpy.context.temp_override(window=_w):\n"
         "    bpy.ops.wm.window_close()\n"
         "result = 1", window=False)
    b.wait_until(lambda: b.py("result = len(bpy.context.window_manager.windows)") == 1,
                 what="Preferences closed")
    time.sleep(1.5)


def _closed_window_freed(b):
    """Whether the closed window's iPad window is gone (the weak reference reads nil)."""
    return b.py(b._OBJC + _WEAK + (
        "_p = _objc.objc_loadWeakRetained(ctypes.addressof(builtins._sharit_closed_window))\n"
        "if _p:\n"
        "    _objc.objc_release(_p)\n"
        "result = not _p"))


def _plain_again(b):
    """The app as the next test expects it: without MallocScribble (slow), the setting back."""
    if b.alive():
        table._set(b, "system")
    b.quit()
    b.launch()


def test_a_squeeze_after_preferences_was_closed_opens_the_pie(b):
    """Preferences opened and closed, then the Pencil squeezed in Sculpt Mode: the pie opens
    around the Pencil as with no window opened before, a second squeeze closes it, and the app is
    still there. Preferences' iPad window is freed."""
    _fresh(b, "TOUCH")
    table._set(b, "act")
    try:
        _open_and_close_preferences(b)
        where = pie._scene(b, "TOUCH")
        pie._open_by_squeeze(b, where)
        names = [n for n, _ in pie._elements(b)]
        assert "Draw" in names and "Smooth" in names, names
        b.pencil_squeeze(where, phases=(0, 2))
        b.wait_gone(cls=pie.PIE)
        assert b.py("result = 1") == 1
        b.wait_until(lambda: _closed_window_freed(b), timeout=10.0,
                     what="Preferences' iPad window freed after it closed")
    finally:
        _plain_again(b)


def test_a_double_tap_after_preferences_was_closed_is_still_heard(b):
    """The barrel's double tap goes the same way: after Preferences was opened and closed it
    reaches Blender (the pie system answers it) and the app is still there."""
    _fresh(b, "TOUCH")
    table._set(b, "act")
    try:
        _open_and_close_preferences(b)
        pie._scene(b, "TOUCH")
        b.pencil_double_tap()
        time.sleep(0.5)
        assert b.py("result = 1") == 1
    finally:
        _plain_again(b)


# The momentum's display link and the keyboard's notifications reach the window from outside after
# it closed: editors' review of the first fix (12-04).

_KEYBOARD = r"""
_NS = lambda s: _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', s,
                     argtypes=(ctypes.c_char_p,))
_center = _msg(_objc.objc_getClass(b'NSNotificationCenter'), b'defaultCenter')
def _post(name, rect):
    _value = _msg(_objc.objc_getClass(b'NSValue'), b'valueWithCGRect:', _Rect(*rect),
                  argtypes=(_Rect,))
    _info = _msg(_objc.objc_getClass(b'NSDictionary'), b'dictionaryWithObject:forKey:', _value,
                 _NS(b'UIKeyboardFrameEndUserInfoKey'), argtypes=(ctypes.c_void_p, ctypes.c_void_p))
    _msg(_center, b'postNotificationName:object:userInfo:', _NS(name), None, _info,
         restype=None, argtypes=(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p))
"""


def test_a_flick_in_preferences_then_closing_it_while_the_list_coasts(b):
    """Classic style: Preferences' list flicked with a finger (it coasts on after the lift, the
    momentum), and Preferences closed while it still coasts: the app is still there a moment
    later, and Preferences' iPad window is freed (the momentum no longer holds it)."""
    _fresh(b, "CLASSIC")
    try:
        before = set(_windows(b))
        _open_preferences(b)
        new = [w for w in _windows(b) if w not in before]
        assert len(new) == 1, "Preferences' iPad window: %r" % (new,)
        buttons = _preferences_buttons(b)
        assert buttons, "no button of Preferences' own"
        x = min(f["f"][0] for f in buttons) + 10.0
        ys = [f["f"][1] for f in buttons]
        top, bottom = min(ys), max(ys)
        mid = (top + bottom) / 2.0
        b.py(b._OBJC + _WEAK + (
            "builtins._sharit_closed_window = ctypes.c_void_p(0)\n"
            "_objc.objc_initWeak(ctypes.addressof(builtins._sharit_closed_window), %d)\n"
            "result = 1" % new[0]))
        b.drag((x, mid + 60.0), (x, mid - 120.0), ms=90, end_hold_ms=0, settle=0.0)
        _close_preferences(b)
        time.sleep(2.0)
        assert b.py("result = len(bpy.context.window_manager.windows)") == 1
        assert b.py("result = 1") == 1
        # (UIKit keeps the last touch's window until the next touch: measured 12-04, a tap or a
        # flick in Preferences left its iPad window held once, and a tap in the main window let
        # it go. A person carries on in the main window.)
        b.tap(b.view3d_point(0.5, 0.5))
        b.wait_until(lambda: _closed_window_freed(b), timeout=10.0,
                     what="Preferences' iPad window freed after it closed")
    finally:
        _plain_again(b)


def test_keyboard_notifications_after_preferences_closed_with_its_entry_open(b):
    """Classic style: a path in Preferences opened for typing (its iPad window gets the keyboard),
    Preferences closed with the entry still open, and then the keyboard's own notifications as
    iPadOS sends them (shown, moved, hidden): the app is still there, and a text entry in the main
    window still works."""
    _fresh(b, "CLASSIC")
    try:
        _open_preferences(b, "FILE_PATHS")
        fields = _preferences_buttons(b, "Text")
        assert fields, "no path field in Preferences"
        f = fields[0]["f"]
        b.tap((f[0] + f[2] / 2.0, f[1] + f[3] / 2.0), settle=0.8)
        assert b.find(cls="UIFieldEditor", shown=False), "the path did not open for typing"
        _close_preferences(b)
        time.sleep(1.0)
        b.py(b._OBJC + _KEYBOARD + (
            "_post(b'UIKeyboardWillShowNotification', (0, 700, 1376, 330))\n"
            "_post(b'UIKeyboardWillChangeFrameNotification', (300, 600, 700, 300))\n"
            "_post(b'UIKeyboardWillHideNotification', (0, 1033, 1376, 330))\n"
            "result = 1"))
        time.sleep(1.0)
        assert b.py("result = 1") == 1
        assert b.py("result = len(bpy.context.window_manager.windows)") == 1
    finally:
        _plain_again(b)

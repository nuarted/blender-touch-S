# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The bench's own tools: if these fail, no other result means anything."""

import time

SELECTED = "result = sorted(o.name for o in bpy.context.view_layer.objects if o.select_get())"
ACTIVE_TOOL = (
    "_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0]\n"
    "with bpy.context.temp_override(area=_a):\n"
    "    result = bpy.context.workspace.tools.from_space_view3d_mode(bpy.context.mode).idname\n"
)


def test_starts_in_touch_with_the_factory_file(b):
    assert b.py("result = bpy.context.preferences.view.interface_style") == "TOUCH"
    # (SHARiT's startup scene is only the cube: `versioning_defaults.cc`.)
    assert b.py("result = sorted(o.name for o in bpy.data.objects)") == ["Cube"]
    assert b.py("result = bpy.data.filepath") == ""


def test_a_tap_on_a_native_button_reaches_blender(b):
    assert b.py(ACTIVE_TOOL) == "builtin.select_box"
    b.tap(b.one(ident="builtin.move"))
    assert b.py(ACTIVE_TOOL) == "builtin.move"
    b.tap(b.one(ident="builtin.select_box"))
    assert b.py(ACTIVE_TOOL) == "builtin.select_box"


def test_a_tap_in_the_3d_view_selects(b):
    b.py("bpy.ops.object.select_all(action='DESELECT')")
    assert b.py(SELECTED) == []
    b.tap(b.world_point((0, 0, 0)))
    assert b.py(SELECTED) == ["Cube"]
    b.tap(b.view3d_point(0.5, 0.82))
    assert b.py(SELECTED) == []


def test_a_file_picker_a_test_left_open_is_closed_by_the_reset(b):
    """(editors, 12-09; run 20: a test that failed with the file picker open took 54 later tests
    with it, "a touch cannot reach ... (covered or cut off)": the picker's own window, in front
    of every other.) The top row's Import tapped, the picker left unanswered: the Tools button
    is covered. A reset: nothing waits, and a tap on the Tools button folds and unfolds the tool
    column. The reset's cost with a picker to close, beside a plain one, is printed."""
    start = time.time()
    b.reset()
    plain = time.time() - start
    b.tap(b.one(text="Import", cls="SKButton"))
    end = time.time() + 6.0
    while not b.files_request("read").startswith("open files for SHARIT_OT_import_any"):
        assert time.time() < end, "no picker came up: %s" % b.files_request("read")
        time.sleep(0.3)
    time.sleep(0.8)
    assert not b.one(ident="tools-toggle").reachable, "the picker left the Tools button reachable"
    start = time.time()
    b.reset()
    closing = time.time() - start
    print("reset: %.1f s plain, %.1f s with a picker to close" % (plain, closing))
    assert b.files_request("read").startswith("none"), b.files_request("read")
    toggle = b.one(ident="tools-toggle")
    assert toggle.reachable, "after the reset a touch cannot reach the Tools button: %r" % toggle
    was = toggle.get("v")
    b.tap(toggle, settle=0.8)
    b.wait_until(lambda: b.one(ident="tools-toggle").get("v") != was, timeout=5.0,
                 what="the tool column folding on the Tools button's tap")
    b.tap(b.one(ident="tools-toggle"), settle=0.8)
    b.wait_until(lambda: b.one(ident="tools-toggle").get("v") == was, timeout=5.0,
                 what="the tool column back")


def test_one_finger_orbits_two_pan_and_a_pinch_zooms(b):
    start = b.view3d()
    p = b.view3d_point(0.5, 0.82)
    b.drag(p, (p[0] + 150, p[1] - 40))
    orbited = b.view3d()
    assert max(abs(a - c) for a, c in zip(start["rotation"], orbited["rotation"])) > 0.05
    assert abs(orbited["distance"] - start["distance"]) < 1e-3
    b.pinch(p, 80, 220)
    zoomed = b.view3d()
    assert zoomed["distance"] < orbited["distance"] * 0.8
    b.two_finger_drag(p, (p[0] + 100, p[1]))
    panned = b.view3d()
    assert max(abs(a - c) for a, c in zip(zoomed["location"], panned["location"])) > 0.05
    assert abs(panned["distance"] - zoomed["distance"]) < zoomed["distance"] * 0.1


def test_the_view_list_knows_what_a_touch_can_reach(b):
    buttons = b.find(cls="SKButton")
    assert len(buttons) > 30
    assert b.one(text="Undo", cls="SKButton").reachable
    assert b.one(text="Preferences", cls="SKButton").shown_fully


# The app's Metal view (Blender's main loop runs in its frames), from Python in the app.
_METAL_VIEW = r"""
import ctypes
_o = ctypes.CDLL('/usr/lib/libobjc.A.dylib')
_o.objc_getClass.restype = ctypes.c_void_p; _o.objc_getClass.argtypes = [ctypes.c_char_p]
_o.sel_registerName.restype = ctypes.c_void_p; _o.sel_registerName.argtypes = [ctypes.c_char_p]
def _send(obj, sel, *args, restype=ctypes.c_void_p, argtypes=()):
    f = ctypes.cast(_o.objc_msgSend, ctypes.CFUNCTYPE(restype, ctypes.c_void_p, ctypes.c_void_p, *argtypes))
    return f(obj, _o.sel_registerName(sel), *args)
def _items(array):
    n = _send(array, b'count', restype=ctypes.c_ulong)
    return [_send(array, b'objectAtIndex:', i, argtypes=(ctypes.c_ulong,)) for i in range(n)]
_mtk = _o.objc_getClass(b'MTKView')
def _find(view):
    if _send(view, b'isKindOfClass:', _mtk, restype=ctypes.c_bool, argtypes=(ctypes.c_void_p,)):
        return view
    for sub in _items(_send(view, b'subviews')):
        found = _find(sub)
        if found:
            return found
    return None
_ui = _send(_o.objc_getClass(b'UIApplication'), b'sharedApplication')
_view = None
for _scene in _items(_send(_send(_ui, b'connectedScenes'), b'allObjects')):
    if not _send(_scene, b'respondsToSelector:', _o.sel_registerName(b'windows'), restype=ctypes.c_bool,
                 argtypes=(ctypes.c_void_p,)):
        continue
    for _w in _items(_send(_scene, b'windows')):
        _view = _view or _find(_w)
def _paused(value=None):
    if value is not None:
        _send(_view, b'setPaused:', value, restype=None, argtypes=(ctypes.c_bool,))
    return bool(_send(_view, b'isPaused', restype=ctypes.c_bool))
"""


def test_the_bench_app_keeps_running_when_its_frames_stop(b):
    """On the Mac a window out of sight (another desktop, a full-screen app before it) can make
    the bench app a background app: its Metal view pauses itself, and Blender's loop, which runs
    in the view's frames, stops. Every test then hung for as long as somebody used the Mac
    (11-29). The view is paused on purpose here, as macOS does it: the app must go on answering
    at its usual speed, and a touch must still do its work. (The view may be paused already: the
    window out of sight, e.g. under another bench's. That is the state under test; it is put back
    as it was.)"""
    was = b.py(_METAL_VIEW + "result = _paused()")
    b.py(_METAL_VIEW + "_paused(True)")
    try:
        started = time.time()
        for _ in range(10):
            assert b.py("result = 1", timeout=20.0) == 1
        each = (time.time() - started) / 10
        assert each < 1.0, "with its frames stopped the app answers in %.1f s each" % each
        assert b.py(_METAL_VIEW + "result = _paused()") is True, "the view did not stay paused"
        b.tap(b.one(text="Mode", cls="SKButton"))
        b.tap(b.wait_for(text="Edit Mode", cls="SKOverlayRowCell"))
        b.wait_until(lambda: b.py("result = bpy.context.mode") == "EDIT_MESH",
                     what="Edit Mode by touch with the frames stopped")
    finally:
        b.py(_METAL_VIEW + "_paused(%r)" % bool(was), timeout=30.0)

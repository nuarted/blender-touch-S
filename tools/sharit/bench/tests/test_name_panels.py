# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Blender's name panels put their field in edit as they open: `row.activate_init = True` in
`TOPBAR_PT_name` (F2) and `TOPBAR_PT_name_marker` (F2 or a double click on a marker),
`space_topbar.py`; Blender's keymap calls them with `keep_open` False (`blender_default.py`).

In Touch these stay Blender's own popovers (their entry is Blender's, typed on the keyboard
through GHOST's field). The panel stays open with its field in edit, the name all selected: what
is typed replaces it, Return renames and closes the popover as Blender's does (a popover not kept
open closes when its button's entry ends); kept open, it stays.

The fault (editors, 12-03): the marker panel opened from Python showed its "M_20" for under half
a second and closed with no input. SHARiT's overlay window took every hit test made with no
event (the bench's view list makes them; UIKit does too) for a touch on a native view beside
Blender's popup, and closed the popup (`SHOverlayWindow hitTest:withEvent:`).
"""

import time

import test_input_table as it


MARKER = ("s = bpy.context.scene\n"
          "for _m in list(s.timeline_markers):\n"
          "    s.timeline_markers.remove(_m)\n"
          "_m = s.timeline_markers.new('M_20', frame=20)\n"
          "_m.select = True\n"
          "bpy.ops.ed.undo_push(message='a marker')\n")
MARKER_NAMES = "result = [m.name for m in bpy.context.scene.timeline_markers]"

CALL = ("_a = max([a for a in bpy.context.screen.areas if a.type == %r],"
        " key=lambda a: a.width * a.height)\n"
        "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
        "with bpy.context.temp_override(area=_a, region=_r):\n"
        "    bpy.ops.wm.call_panel(name=%r, keep_open=%r)\n")


def _type(b, text):
    """Typing, as the keyboard does: its text to the first responder (`insertText:`); "\\n" is
    the keyboard's Return."""
    b.py(b._OBJC + (
        "_s = _msg(_objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', %r,"
        " argtypes=(ctypes.c_char_p,))\n"
        "result = bool(_msg(_app, b'sendAction:to:from:forEvent:',"
        " _objc.sel_registerName(b'insertText:'), None, _s, None,"
        " restype=ctypes.c_bool, argtypes=(ctypes.c_void_p,) * 4))\n") % text.encode())
    time.sleep(0.3)


def _popup(b, label):
    """Blender's popover holding `label` (its blocks in the popup region), or None."""
    for blk in b.blender_ui():
        if blk.get("region") == "TEMPORARY" and any(
                bt.get("text") == label for bt in blk.get("buttons") or ()):
            return blk
    return None


def _in_edit(b):
    """An entry open on the keyboard (UIKit's field editor of GHOST's field)."""
    return bool(b.find(cls="UIFieldEditor", shown=False))


def _stays_open_in_edit(b, label):
    b.wait_until(lambda: _popup(b, label) is not None, timeout=5.0, what="the %s popover" % label)
    b.wait_until(lambda: _in_edit(b), timeout=3.0, what="its field in edit")
    for _ in range(4):  # (The views read again and again, as a test does: each read is a hit test.)
        time.sleep(0.5)
        b.views()
    assert _popup(b, label) is not None, "the %s popover closed by itself within 2 s" % label
    assert _in_edit(b), "its field is no longer in edit after 2 s"


def _gone(b, label):
    b.wait_until(lambda: _popup(b, label) is None, timeout=3.0, what="the %s popover closed" % label)


def _outside(b, blk, margin=40.0):
    """A point of the 3D view clear of the popover `blk` (its buttons' frames and a margin).

    Blender opens a popover called with no button (`wm.call_panel`) at the window's last pointer
    position (`ui_block_func_POPOVER`): wherever the last tap, or the Mac's pointer over the bench
    window, was. A fixed tap point is under the popover whenever that position is there; the
    test's own closing tap became it for the next run (12-08: --repeat failed every run after the
    first)."""
    frames = [bt["f"] for bt in blk.get("buttons") or () if bt.get("f")]
    for fx, fy in ((0.4, 0.85), (0.1, 0.5), (0.9, 0.5), (0.5, 0.15), (0.1, 0.15), (0.9, 0.85)):
        x, y = b.view3d_point(fx, fy)
        if not any(f[0] - margin <= x <= f[0] + f[2] + margin and
                   f[1] - margin <= y <= f[1] + f[3] + margin for f in frames):
            return (x, y)
    raise AssertionError("no point of the 3D view is clear of the popover %r" % frames)


def _close(b, label):
    """A tap beside the popover, as a person closes it."""
    blk = _popup(b, label)
    if blk is not None:
        b.tap(_outside(b, blk))
        _gone(b, label)


def _marker_panel(b, keep_open):
    it._workspace(b, "Animation")
    b.py(MARKER)
    b.py(CALL % ("DOPESHEET_EDITOR", "TOPBAR_PT_name_marker", keep_open))
    _stays_open_in_edit(b, "Marker Name")


def test_the_marker_name_panel_stays_open_in_edit_and_return_renames_and_closes(b):
    _marker_panel(b, False)
    _type(b, "Dolly")
    assert b.py(MARKER_NAMES) == ["M_20"], "the name changed before Return: %r" % b.py(MARKER_NAMES)
    _type(b, "\n")
    b.wait_until(lambda: b.py(MARKER_NAMES) == ["Dolly"], timeout=3.0,
                 what="the marker renamed Dolly (it is %r)" % b.py(MARKER_NAMES))
    _gone(b, "Marker Name")


def test_the_marker_name_panel_kept_open_stays_after_return(b):
    _marker_panel(b, True)
    _type(b, "Dolly")
    _type(b, "\n")
    b.wait_until(lambda: b.py(MARKER_NAMES) == ["Dolly"], timeout=3.0,
                 what="the marker renamed Dolly (it is %r)" % b.py(MARKER_NAMES))
    time.sleep(1.0)
    assert _popup(b, "Marker Name") is not None, "the kept-open panel closed on Return"
    _close(b, "Marker Name")
    assert b.py(MARKER_NAMES) == ["Dolly"]


def test_f2s_name_panel_stays_open_in_edit_and_renames_the_object(b):
    b.py("_o = bpy.data.objects.new('Thing', bpy.data.meshes.new('Thing'))\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "bpy.context.view_layer.objects.active = _o\n"
         "bpy.ops.ed.undo_push(message='an object')\n")
    b.py(CALL % ("VIEW_3D", "TOPBAR_PT_name", False))
    _stays_open_in_edit(b, "Object Name")
    _type(b, "Box")
    _type(b, "\n")
    b.wait_until(lambda: b.py("result = bpy.context.view_layer.objects.active.name") == "Box",
                 timeout=3.0, what="the object renamed Box")
    _gone(b, "Object Name")

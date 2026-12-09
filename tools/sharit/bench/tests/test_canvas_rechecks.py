# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The F4 lines that were "not rechecked" (`notes/editors-F4-left-1203.md`), each held by a test
(the master's order of 12-03: cheapest first).

- Conflict 3, a drag in a time editor's top band. The rule (the user's): no invisible scrub
  band; the native frame strip scrubs. Blender's own keymap sets the frame from any press in the
  band ("Time Scrub", `km_time_scrub` in `blender_default.py`; `ED_time_scrub_event_in_region`);
  the canvases keep it out of Blender's hands (`ActionGestures::forward_to_blender`,
  `GraphGestures::forward_to_blender`, `sharit_action_editor.mm`), so a drag there pans.
- Conflict 4, a long press. The rule: a canvas opens Blender's context menu by name, where a
  right click would (`wm.call_menu` on RIGHTMOUSE: `DOPESHEET_MT_context_menu`,
  `GRAPH_MT_context_menu`, `NLA_MT_context_menu`); on a thing, about that thing (as the node
  canvas: `NodeGestures::long_press`), Blender's click on it first (`action.clickselect`).
- Conflict 7, a running tool. The rule (R4 of the inventory, `notes/editors-input-table-1130.md`):
  two fingers navigate the view, never change the tool's value. Blender's transform map changes
  the proportional size on a trackpad pan only with Alt when navigation during transform is on
  (`km_transform_modal_map`, "PROPORTIONAL_SIZE" on TRACKPADPAN with `alt_without_navigation`,
  6305); the fly map confirms on any trackpad pan (`km_view3d_fly_modal`, "CONFIRM" on
  TRACKPADPAN).
"""

import time

import test_canvas_touches as ct
import test_frame_strip_markers as fm
import test_running_tools as rt

UNDO_STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"
FRAME = "result = bpy.context.scene.frame_current"
VIEW = fm.DRAWER + ("_v = _r.view2d\n"
                    "result = [list(_v.region_to_view(0, 0)), list(_v.region_to_view(_r.width, 0)),"
                    " [_r.x, _r.y, _r.width, _r.height]]")


# ---------------------------------------------------------------------------- conflict 3

def test_a_drag_in_a_time_editors_top_band_pans_and_never_scrubs(b):
    """In the Dope Sheet, Graph Editor, NLA and Timeline, a finger's drag and the Pencil's along
    the band at the canvas's top (where Blender's own time scrub would take the press) move the
    view along time with the touch, and the frame stays where it was."""
    for ui_type in ("DOPESHEET", "FCURVES", "NLA_EDITOR", "TIMELINE"):
        fm._editor(b, ui_type)
        b.py("bpy.context.scene.frame_set(100)")
        time.sleep(0.5)
        for who in ("finger", "Pencil"):
            (left, _), (right, _), (rx, ry, rw, rh) = b.py(VIEW)
            y = ry + rh - 16  # Within Blender's scrub band (23 * the UI scale, from the top).
            a, c = b.region_point(rx + rw * 0.4, y), b.region_point(rx + rw * 0.6, y)
            if who == "finger":
                b.drag(a, c, ms=500)
            else:
                b.pencil_path([a, c], ms=500)
            time.sleep(0.6)
            (left2, _), (right2, _), _ = b.py(VIEW)
            assert b.py(FRAME) == 100, "%s, the %s's drag in the top band set frame %r" % (
                ui_type, who, b.py(FRAME))
            # (The touch went right: the view's frames go left, by about a fifth of its width.)
            shift = left - left2
            assert shift > 0.1 * (right - left) and abs((right - right2) - shift) < 1.0, (
                ui_type, who, (left, right), (left2, right2))


# ---------------------------------------------------------------------------- conflict 4

KEY_X = ("_a = [a for a in bpy.context.screen.areas if a.type == 'DOPESHEET_EDITOR'][0]\n"
         "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
         "result = _r.x + _r.view2d.view_to_region(%d, 0, clip=False)[0]")
SELECTED_KEYS = ("from bpy_extras.anim_utils import action_get_channelbag_for_slot\n"
                 "result = sorted((o.name, int(k.co.x)) for o in bpy.data.objects\n"
                 "    if o.animation_data and o.animation_data.action\n"
                 "    for c in action_get_channelbag_for_slot(o.animation_data.action,\n"
                 "                                            o.animation_data.action_slot).fcurves\n"
                 "    for k in c.keyframe_points if k.select_control_point)")


def _menu_shown(b, row):
    return b.wait_for(timeout=5.0, text=row)


def test_a_long_press_on_a_key_selects_it_and_opens_the_dope_sheets_menu(b):
    """A long press on a key: Blender's click on it (the key alone selected, its step "Select
    Keyframes"), then the Dope Sheet's context menu there (`DOPESHEET_MT_context_menu`: "Copy",
    "Interpolation Mode"...). Then a long press on empty space opens the same menu and leaves the
    selection as it is."""
    _, main = ct._dope_sheet(b)
    # A key at frame 20 of the row under the region's middle.
    x, _ = b.region_point(b.py(KEY_X % 20), 0)
    before = b.py(UNDO_STEPS)
    b.long_press((x, main[1]), ms=900)
    _menu_shown(b, "Interpolation Mode")
    keys = b.py(SELECTED_KEYS)
    assert len(keys) >= 1 and all(k[1] == 20 for k in keys), keys
    after = b.py(UNDO_STEPS)
    assert after[len(before) - 1:][:1] == before[-1:] and after[len(before):][:1] == [
        "Select Keyframes"], after[-3:]
    b.tap((main[0], main[1] - 300.0))  # Away from the menu: it closes.
    time.sleep(0.8)
    b.wait_gone(text="Interpolation Mode")

    selected = b.py(SELECTED_KEYS)
    empty = b.region_point(b.py(KEY_X % 120), 0)[0]
    b.long_press((empty, main[1]), ms=900)
    _menu_shown(b, "Interpolation Mode")
    assert b.py(SELECTED_KEYS) == selected, "the long press on empty space changed the selection"


def test_a_long_press_opens_the_graph_editors_and_the_nlas_menus(b):
    """The Graph Editor's context menu (`GRAPH_MT_context_menu`: "Interpolation Mode") and the
    NLA's (`NLA_MT_context_menu`: "Rename..." ...), by a long press on their
    canvases' empty space."""
    for ui_type, row in (("FCURVES", "Interpolation Mode"), ("NLA_EDITOR", "Rename...")):
        fm._editor(b, ui_type)
        (left, _), (right, _), (rx, ry, rw, rh) = b.py(VIEW)
        b.long_press(b.region_point(rx + rw * 0.5, ry + rh * 0.5), ms=900)
        _menu_shown(b, row)
        b.tap((700, 200))
        time.sleep(0.8)


# ---------------------------------------------------------------------------- conflict 7

PROP_SIZE = ("result = [o.properties.proportional_size for o in bpy.context.window.modal_operators"
             " if o.bl_idname == 'TRANSFORM_OT_resize']")
VIEW3D_AT = (
    "_a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'),"
    " key=lambda a: a.width * a.height)\n"
    "result = [round(v, 4) for row in _a.spaces.active.region_3d.view_matrix for v in row]")


def test_two_fingers_leave_a_running_scales_proportional_size(b):
    """Scale running from the menu with proportional editing on: a two-finger drag and a pinch
    leave Scale running with its proportional size as it was (never the count).

    That they navigate the view too (Blender's navigation with Alt, the master's decision of
    12-04) is held by `test_two_fingers_in_tools.py` (rows `tool_transform_*`)."""
    b.py("bpy.context.scene.tool_settings.use_proportional_edit = True")
    rt.scale(b)
    size = b.py(PROP_SIZE)
    centre = b.view3d_point(0.5, 0.5)
    b.two_finger_drag((centre[0] - 100.0, centre[1] + 150.0), (centre[0] + 60.0, centre[1] + 150.0))
    time.sleep(0.6)
    b.pinch(centre, 80.0, 200.0)
    time.sleep(0.6)
    assert b.py(rt.MODAL) == ["TRANSFORM_OT_resize"], "two fingers ended Scale"
    assert b.py(PROP_SIZE) == size, "two fingers changed the proportional size: %r to %r" % (
        size, b.py(PROP_SIZE))
    b.tap(b.one(ident="tool.cancel"))
    b.py("bpy.context.scene.tool_settings.use_proportional_edit = False")


def _navigation_from_the_menu(b, row):
    """The 3D view's View menu, Navigation, `row` ("Fly Navigation", "Walk Navigation"), as a
    person taps them; the tool's bar comes."""
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="View", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Navigation", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text=row, cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(rt.MODAL), what="%s running" % row)
    b.wait_for(ident="tool.bar")


def test_fly_and_walk_run_under_a_finger_and_end_from_the_bar(b):
    """Fly and Walk (`view3d.fly`, `view3d.walk`: modal, their own maps `km_view3d_fly_modal`,
    `km_view3d_walk_modal`) started from the View menu: the tool's bar comes; a finger's drag on
    the view steers (the view moves, the tool runs on); the bar's Cancel ends it.

    Two fingers in either send nothing (the master's decision of 12-04; until then Fly ended on
    them, the fly map's CONFIRM on TRACKPADPAN): `test_two_fingers_in_tools.py`, rows
    `tool_navigate_*`."""
    centre = b.view3d_point(0.5, 0.5)
    for row, op in (("Fly Navigation", "VIEW3D_OT_fly"), ("Walk Navigation", "VIEW3D_OT_walk")):
        _navigation_from_the_menu(b, row)
        assert b.py(rt.MODAL) == [op], b.py(rt.MODAL)
        view = b.py(VIEW3D_AT)
        b.drag(centre, (centre[0] + 80.0, centre[1]), ms=500)
        time.sleep(0.6)
        assert b.py(rt.MODAL) == [op], "%s: the finger's drag ended it" % row
        assert b.py(VIEW3D_AT) != view, "%s: the finger's drag did not steer" % row
        b.tap(b.one(ident="tool.cancel"))
        rt._ended(b)

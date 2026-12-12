# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The native canvases' own touches (`source/blender/editors/sharit/sharit_editor_canvas.mm`):
whose gesture a drag is. Read from Blender with the events operator of `test_input_table.py`:
a Pencil drag in the UV editor is handed to Blender as a tablet's moves
(`ghost_ios_forward_pointer`)."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_input_table as rows  # noqa: E402


def _uv_editor(b):
    rows._workspace(b, "UV Editing")
    b.py("bpy.ops.object.mode_set(mode='EDIT')\nbpy.ops.mesh.select_all(action='SELECT')")
    time.sleep(0.5)
    return rows._region_center(b, "IMAGE_EDITOR", native=True)


def _pencil_drag(b, p, finger_at=None):
    """The Pencil 120 points to the right in 0.6 s; a finger lands in the middle of it."""
    p = b._point(p)
    if finger_at is not None:
        finger_at = b._point(finger_at)
    samples = [(0, 1, "b", p[0], p[1], 0.6)]
    for i in range(1, 31):
        samples.append((i * 20, 1, "m", p[0] + 4.0 * i, p[1], 0.6))
    samples.append((660, 1, "e", p[0] + 120.0, p[1], 0.0))
    if finger_at is not None:
        samples.append((300, 2, "b", finger_at[0], finger_at[1]))
        samples.append((560, 2, "e", finger_at[0], finger_at[1]))
    return sorted(samples, key=lambda s: s[0])


def test_a_finger_landing_leaves_the_drag_the_pencils(b):
    p = _uv_editor(b)
    p = (p[0] - 100.0, p[1] + 120.0)
    rows._record(b)
    b.touch(_pencil_drag(b, p, finger_at=(p[0] + 20.0, p[1] - 200.0)))
    events = rows._events(b)
    # The events operator is a modal one, so the canvas moves Blender's cursor by the drag (as
    # while a tool runs) and clicks at the lift: every one of those moves is the Pencil's.
    moves = [e for e in events if e[0] == "MOUSEMOVE"]
    assert len(moves) > 10, rows._kinds(events)
    assert all(e[4] for e in moves), "moves of the Pencil's drag came as a finger's: %d of %d" % (
        len([e for e in moves if not e[4]]), len(moves))


def test_a_drag_while_a_tool_runs_stays_inside_the_window(b):
    """While a modal operator runs, a drag in a native canvas moves Blender's cursor on from
    where it is (`forward_begin`, `sharit_editor_canvas.mm`; the row `tool_drag` of
    `wm_ios_input_table.cc`). The cursor's place must be a place in the window: GHOST's
    `getCursorPosition` once answered without a value, and the window's cursor was whatever was
    in memory."""
    p = _uv_editor(b)
    p = (p[0] - 100.0, p[1] + 120.0)
    width, height = b.py("result = [bpy.context.window.width, bpy.context.window.height]")
    rows._record(b)
    for drag in (lambda: b.drag(p, (p[0] + 80.0, p[1])), lambda: b.touch(_pencil_drag(b, p))):
        rows._clear(b)
        drag()
        moves = [e for e in rows._events(b) if e[0] == "MOUSEMOVE"]
        assert len(moves) > 10, moves
        # The cursor goes on from where it was, so from near an edge it may pass it by the
        # drag's own travel (120 points at most, 2 pixels each, and some); memory's leftovers
        # were far beyond that.
        slack = 400
        outside = [e for e in moves if not (-slack <= e[2] <= width + slack and
                                            -slack <= e[3] <= height + slack)]
        assert not outside, "the cursor left the window (%d by %d): %r" % (width, height, outside[:3])


# ---------------------------------------------------------------------------- the table's rows
#
# F4 step 3: the canvases ask the input table (`wm_ios_input_table.cc`) what a touch is, with
# what the client says is under it (`GestureHandler::under`): empty content, an item, a list.

SCROLL = ("result = None\n"
          "for a in bpy.context.screen.areas:\n"
          "    if a.type == 'DOPESHEET_EDITOR':\n"
          "        for r in a.regions:\n"
          "            if r.type == 'CHANNELS':\n"
          "                result = r.view2d.region_to_view(0.0, 0.0)[1]\n")
# The list's rows are objects and their actions; an object's row selected is the object selected.
SELECTED = "result = len([o for o in bpy.data.objects if o.name.startswith('E') and o.select_get()])"
DESELECT = ("for o in bpy.data.objects:\n    o.select_set(False)\n"
            "bpy.ops.ed.undo_push(message='none picked')")


def _dope_sheet(b):
    """The Animation workspace's Dope Sheet (native) with more channels than fit: twenty-four
    empties with location keys, every object's channels shown. Its channel list's middle and
    its main region's middle, in screen points."""
    b.py("for _i in range(24):\n"
         "    _o = bpy.data.objects.new('E%02d' % _i, None)\n"
         "    bpy.context.scene.collection.objects.link(_o)\n"
         "    for _f in (1, 20):\n"
         "        _o.location.x = _f / 10.0\n"
         "        _o.keyframe_insert('location', frame=_f)\n"
         "bpy.ops.ed.undo_push(message='keys')")
    rows._workspace(b, "Animation")
    b.py("for a in bpy.context.screen.areas:\n"
         "    if a.type == 'DOPESHEET_EDITOR':\n"
         "        a.spaces.active.dopesheet.show_only_selected = False\n"
         "        a.tag_redraw()")
    time.sleep(0.8)
    b.views()
    return (rows._region_center(b, "DOPESHEET_EDITOR", "CHANNELS", native=True),
            rows._region_center(b, "DOPESHEET_EDITOR", native=True))


def test_row_canvas_finger_drag_list(b):
    """One finger scrolls a channel list (decision 32: one finger scrolls every list) and
    selects nothing: Blender's own answer to a left drag there is a box select
    (`anim.channels_select_box` on LEFTMOUSE CLICK_DRAG, keymap "Animation Channels",
    blender_default.py 3962), which is the Pencil's."""
    p, _main = _dope_sheet(b)
    b.py(DESELECT)
    before = b.py(SCROLL)
    b.drag((p[0], p[1] + 60.0), (p[0], p[1] - 60.0))
    b.wait_until(lambda: abs(b.py(SCROLL) - before) > 40.0,
                 what="the channel list scrolling under a finger (it stands at %r, was %r)" % (
                     b.py(SCROLL), before))
    assert b.py(SELECTED) == 0, "a finger's scroll selected %d objects" % b.py(SELECTED)


def test_pencil_drag_in_a_channel_list(b):
    """The Pencil's drag in a channel list is Blender's left drag: "Box Select: drag LMB" (the
    manual, `editors/graph_editor/channels/introduction.rst`; `anim.channels_select_box`). The
    list does not scroll."""
    p, _main = _dope_sheet(b)
    b.py(DESELECT)
    before = b.py(SCROLL)
    b.pencil_path([(p[0], p[1] + 70.0), (p[0] + 10.0, p[1]), (p[0] + 20.0, p[1] - 70.0)])
    b.wait_until(lambda: b.py(SELECTED) >= 2, what="the Pencil's box selecting channels")
    assert abs(b.py(SCROLL) - before) < 1.0, "the Pencil's drag scrolled the list"


PICKED = "result = sorted(o.name for o in bpy.data.objects if o.select_get())"


def _channel_names(b):
    """The object rows the native channel list shows, by name (its row views' labels)."""
    return sorted({v.text for v in b.find(cls="SKLabel")
                   if (v.text or "").startswith("E") and "Action" not in v.text})


def _tap_channel(b, name):
    """A finger's tap on that row's name; what Blender has selected after it."""
    b.py(DESELECT)
    time.sleep(0.3)
    label = b.one(text=name, cls="SKLabel")
    x, y, w, h = label.frame
    b.tap((x + min(w, 60.0) * 0.5, y + h * 0.5))
    time.sleep(0.6)
    return b.py(PICKED)


def _dope_filter(b, code):
    b.py("for a in bpy.context.screen.areas:\n"
         "    if a.type == 'DOPESHEET_EDITOR':\n"
         "        _d = a.spaces.active.dopesheet\n"
         "        " + code + "\n"
         "        a.tag_redraw()")
    time.sleep(1.0)


def test_finger_tap_in_a_channel_list(b):
    """A finger's tap on a channel's name is Blender's click there (`anim.channels_click`, which
    selects that row's object alone): every tap selects exactly the row the user sees, by name,
    at the list's top, after it is scrolled, with Only Show Selected on and with the search
    text set (`dopesheet.filter_text`: Blender matches it against the F-Curves' names)."""
    p, _main = _dope_sheet(b)
    shown = _channel_names(b)
    assert len(shown) >= 3, shown
    for name in shown[:3]:
        assert _tap_channel(b, name) == [name], (name, b.py(PICKED))
    b.drag((p[0], p[1] + 120.0), (p[0], p[1] - 200.0), ms=600)
    time.sleep(1.0)
    scrolled = _channel_names(b)
    assert scrolled[0] != shown[0], "the list did not scroll (%r)" % scrolled
    for name in scrolled[-2:]:
        assert _tap_channel(b, name) == [name], (name, b.py(PICKED))
    # Only Show Selected: three objects listed.
    b.py(DESELECT)
    b.py("for _n in ('E03', 'E07', 'E15'):\n    bpy.data.objects[_n].select_set(True)")
    _dope_filter(b, "_d.show_only_selected = True")
    assert _channel_names(b) == ["E03", "E07", "E15"], _channel_names(b)
    b.py("for _n in ('E03', 'E07', 'E15'):\n    bpy.data.objects[_n].select_set(True)")
    time.sleep(0.5)
    label = b.one(text="E07", cls="SKLabel")
    x, y, w, h = label.frame
    b.tap((x + min(w, 60.0) * 0.5, y + h * 0.5))
    time.sleep(0.6)
    assert b.py(PICKED) == ["E07"], b.py(PICKED)
    # The search text, every object still listed (each has an X Location curve).
    _dope_filter(b, "_d.show_only_selected = False\n        _d.filter_text = 'X Loc'")
    found = _channel_names(b)
    assert found, "the search text left no rows"
    for name in found[1:3]:
        assert _tap_channel(b, name) == [name], (name, b.py(PICKED))


def test_row_canvas_double_tap_list(b):
    """A double tap on a channel's name is Blender's double click there: its first tap is the
    click (`anim.channels_click`: the row's object alone selected, one undo step), the second
    the double click, `anim.channels_rename` (LEFTMOUSE DOUBLE_CLICK, keymap "Animation
    Channels", blender_default.py 3970), which only opens the name for typing
    (`rename_anim_channels` sets `renameIndex`; no undo step: the operator has no UNDO flag).
    The field stands over the row's name as Blender's own does (`ANIM_channel_draw_widgets`).
    A tap elsewhere ends it as a click outside Blender's field does: applied, with Blender's
    step named as the field's text names it (`apply_but_undo`: the button's `drawstr`). The
    finger's, then the Pencil's. (The bench types no text: the name stays.)"""
    _dope_sheet(b)
    for who, name, other in (("finger", "E01", "E03"), ("Pencil", "E02", "E04")):
        b.py(DESELECT)
        time.sleep(0.5)
        steps = b.py(UNDO_STEPS)
        x, y, w, h = b.one(text=name, cls="SKLabel").frame
        point = (x + min(w, 60.0) * 0.5, y + h * 0.5)
        if who == "finger":
            b.double_tap(point)
        else:
            _pencil_double_tap(b, point)
        field = b.wait_for(ident="anim channels rename")
        assert field.text == name, "the field holds %r, not the row's name" % field.text
        assert b.py(PICKED) == [name], b.py(PICKED)
        after = b.py(UNDO_STEPS)
        assert len(after) == len(steps) + 1 and after[-2] == steps[-1], (
            "the %s's double tap made undo steps %r after %r (one, the click's, expected)" % (
                who, after[len(steps) - 1:], steps[-1]))
        click = after[-1]
        # A tap on another row: the field applies and goes, the tap is that row's click.
        x, y, w, h = b.one(text=other, cls="SKLabel").frame
        b.tap((x + min(w, 60.0) * 0.5, y + h * 0.5))
        b.wait_gone(ident="anim channels rename")
        b.wait_until(lambda: b.py(PICKED) == [other], what="the tap elsewhere selecting %s" % other)
        time.sleep(0.5)
        new = b.py(UNDO_STEPS)[len(after):]
        assert sorted(new) == sorted([name, click]), (
            "after the %s's rename ended, undo steps %r (the rename's %r and the click's)" % (
                who, new, name))
        assert b.py("result = %r in bpy.data.objects" % name), "the object lost its name"


CHANNELS_REGION = ("result = None\n"
                   "for a in bpy.context.screen.areas:\n"
                   "    if a.type in ('GRAPH_EDITOR', 'NLA_EDITOR'):\n"
                   "        for r in a.regions:\n"
                   "            if r.type == 'CHANNELS':\n"
                   "                result = [r.x, r.y, r.width, r.height]")


def test_finger_tap_in_the_graph_and_nla_channel_lists(b):
    """The Graph Editor's and the NLA's channel lists (the same native list, each editor's own
    rows: `graph.clickselect` is not involved, `anim.channels_click` and `nla.channels_click`
    select the row's object): a tap on each object row wholly in sight selects exactly it."""
    for ui in ("FCURVES", "NLA_EDITOR"):
        b.reset()
        _dope_sheet(b)
        b.py("for a in bpy.context.screen.areas:\n"
             "    if a.type == 'DOPESHEET_EDITOR':\n"
             "        a.ui_type = %r" % ui)
        time.sleep(1.0)
        b.py("for a in bpy.context.screen.areas:\n"
             "    if a.type in ('GRAPH_EDITOR', 'NLA_EDITOR'):\n"
             "        a.spaces.active.dopesheet.show_only_selected = False\n"
             "        a.tag_redraw()")
        time.sleep(1.5)
        b.views()
        x, y, w, h = b.py(CHANNELS_REGION)
        bottom = b.region_point(x, y)[1]
        rows = [v for v in b.find(cls="SKLabel") if (v.text or "").startswith("E") and
                "Action" not in v.text and v.frame[1] + v.frame[3] < bottom - 12.0]
        assert len(rows) >= 3, (ui, [v.text for v in rows])
        for v in rows:
            assert _tap_channel(b, v.text) == [v.text], (ui, v.text, b.py(PICKED))


CHANNELS_OF = ("result = None\n"
               "for a in bpy.context.screen.areas:\n"
               "    if a.type == %r:\n"
               "        for r in a.regions:\n"
               "            if r.type == 'CHANNELS':\n"
               "                result = [r.x, r.y, r.width, r.height]")


def test_a_channel_row_at_the_lists_bottom_takes_a_tap_down_to_the_edge(b):
    """The NLA's and the Dope Sheet's channel regions had a bottom View2D scroller
    (`nla_track_region_init`, `action_channel_region_init`). It lies over the list, SHARiT does
    not draw it, and a list cannot scroll sideways. A tap on a row's lowest ~14 pt at the list's
    bottom went to it (`view2d.scroller_activate`: Blender had the press, the release was the
    scroller's), and the row was not selected (12-03, channel-row taps). On iOS those regions have
    no bottom scroller now. A tap on each object row in sight selects exactly it: at its middle,
    and, for the row that reaches the list's bottom, 3 pt above the edge."""
    for area_type, ui in (("NLA_EDITOR", "NLA_EDITOR"), ("DOPESHEET_EDITOR", None)):
        b.reset()
        _dope_sheet(b)
        if ui:
            b.py("for a in bpy.context.screen.areas:\n"
                 "    if a.type == 'DOPESHEET_EDITOR':\n"
                 "        a.ui_type = %r" % ui)
            time.sleep(1.0)
        b.py("for a in bpy.context.screen.areas:\n"
             "    if a.type == %r:\n"
             "        a.spaces.active.dopesheet.show_only_selected = False\n"
             "        if a.type == 'DOPESHEET_EDITOR':\n"
             "            # (Each object's row alone, so object rows reach the list's bottom.)\n"
             "            _r = [r for r in a.regions if r.type == 'CHANNELS'][0]\n"
             "            with bpy.context.temp_override(area=a, region=_r):\n"
             "                bpy.ops.anim.channels_collapse(all=True)\n"
             "            a.spaces.active.dopesheet.show_expanded_summary = True\n"
             "        a.tag_redraw()" % area_type)
        time.sleep(1.5)
        x, y, w, h = b.py(CHANNELS_OF % area_type)
        # An object row across the list's bottom: the list chooses it itself. In the NLA each
        # object's row has its Action's row under it, so which kind crosses the bottom depends on
        # the list's height (12-09: the Action's); the list scrolls by one row's pitch until an
        # object row crosses the edge (`view2d.pan`, by region pixels; down, the list opens at its
        # top).
        for pan in (0, -1, -1, -1):
            if pan:
                b.py("for a in bpy.context.screen.areas:\n"
                     "    if a.type == %r:\n"
                     "        _r = [r for r in a.regions if r.type == 'CHANNELS'][0]\n"
                     "        with bpy.context.temp_override(area=a, region=_r):\n"
                     "            bpy.ops.view2d.pan(deltax=0, deltay=%d)\n"
                     "        a.tag_redraw()" % (area_type, int(round(pan * pitch * b.scale))))
                time.sleep(0.8)
            b.views()
            bottom = b.region_point(x, y)[1]
            every = sorted((v for v in b.find(cls="SHAnimChannelRowView")
                            if (v.text or "").startswith("E") and v.visible[3] > 1.0),
                           key=lambda v: v.frame[1])
            pitch = min((q.frame[1] - p_.frame[1] for p_, q in zip(every, every[1:])
                         if q.frame[1] > p_.frame[1]), default=36.0)
            shown = [v for v in every if "Action" not in v.text]
            last = max(every, key=lambda v: v.visible[1])
            if "Action" not in last.text and last.visible[1] + last.visible[3] >= bottom - 1.0:
                break
        rows = [v for v in shown if v.visible[3] >= 8.0]
        assert len(rows) >= 3, (area_type, [v.text for v in rows])
        assert "Action" not in last.text and last.visible[1] + last.visible[3] >= bottom - 1.0, (
            area_type, "no object row reaches the list's bottom", last, bottom)
        taps = [(v, v.visible[1] + v.visible[3] * 0.5) for v in rows] + [
            (last, max(bottom - 3.0, last.visible[1] + 1.0))]
        for v, ty in taps:
            b.py(DESELECT)
            time.sleep(0.3)
            label = b.one(text=v.text, cls="SKLabel")
            b.tap((label.frame[0] + min(label.frame[2], 60.0) * 0.5, ty))
            time.sleep(0.6)
            assert b.py(PICKED) == [v.text], (area_type, v.text, ty, bottom, b.py(PICKED))


LOCATION = "result = round(bpy.data.objects['Cube'].location.x, 3)"


def _event_comes(b, kind):
    """Waits for an event of that kind (a canvas's two-finger tap is sent once UIKit knows it is
    not the first of two: a two-finger double tap is View All)."""
    b.wait_until(lambda: kind in rows._kinds(rows._events(b, settle=0.1)), timeout=3.0,
                 what="%s (got %r)" % (kind, rows._kinds(rows._events(b, settle=0.0))))
    return rows._kinds(rows._events(b, settle=0.2))


def test_two_and_three_finger_taps_in_a_canvas_are_blenders_events(b):
    """Undo and redo by taps go through Blender's keymap in a canvas too (`ed.undo` on
    TOUCH_TWO_FINGER_TAP, `ed.redo` on TOUCH_THREE_FINGER_TAP, blender_default.py 849): the
    canvas sends the events, it calls no operator."""
    _list, p = _dope_sheet(b)
    b.py("bpy.data.objects['Cube'].location.x = 3.0\nbpy.ops.ed.undo_push(message='moved')")
    assert b.py(LOCATION) == 3.0
    rows._record(b)
    time.sleep(0.5)
    rows._finger_taps(b, 2, p)
    _event_comes(b, "TOUCH_TWO_FINGER_TAP/PRESS")
    b.wait_until(lambda: b.py(LOCATION) == 0.0, what="undo by a two-finger tap in the canvas")
    rows._clear(b)
    rows._finger_taps(b, 3, p)
    _event_comes(b, "TOUCH_THREE_FINGER_TAP/PRESS")
    b.wait_until(lambda: b.py(LOCATION) == 3.0, what="redo by a three-finger tap in the canvas")


def test_tool_two_finger_tap_in_a_canvas(b):
    """While a tool runs a two-finger tap is Esc in a canvas as in the view (the table's row
    `tool_two_finger_tap`): the tool ends and nothing is undone under it."""
    # (The drawer first: opening it changes the screen, which ends a running tool.)
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(ident="drawer.bar")
    # Move from the header's menu (Mesh, Transform): the tool rail is cut short over the drawer.
    import test_running_tools as tools
    b.py("bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_all(action='SELECT')\n"
         "bpy.ops.ed.undo_push(message='picked')")
    time.sleep(0.5)
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Mesh", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Transform", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Move", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(tools.MODAL), what="Move running")
    b.wait_for(ident="tool.confirm")
    rows._record(b)
    p = rows._region_center(b, "DOPESHEET_EDITOR", native=True)
    counts = b.py(tools.COUNTS)
    rows._clear(b)
    rows._finger_taps(b, 2, p)
    kinds = _event_comes(b, "ESC/PRESS")
    assert "TOUCH_TWO_FINGER_TAP/PRESS" not in kinds, kinds
    b.wait_until(lambda: not b.py(tools.MODAL), what="the tool ending")
    assert b.py(tools.COUNTS) == counts, "the tap under a running tool changed the mesh"
    assert b.py("result = bpy.context.object.mode") == "EDIT", "the tap undid the mode"


# ---------------------------------------------------------------------------- the Image/UV canvas
#
# F4 step 3 piece (b). What Blender's left drag does at a place is read from Blender:
# - `scripts/presets/keyconfig/keymap_data/blender_default.py`: `km_image_editor_tool_uv_select`
#   (the Tweak tool: `uv.select` on the press with `select_passthrough`, and the fallback's
#   `transform.translate` on LEFTMOUSE CLICK_DRAG in `_template_items_tool_select`),
#   `km_image_editor_tool_uv_select_box` (`uv.select_box` on the tool's drag, wherever it starts),
#   `km_image_editor_tool_uv_move` (`transform.translate` on the tool's drag; its gizmo),
#   `km_mask_editing` (`mask.slide_point` on a LEFTMOUSE press), `km_image_paint`
#   (`paint.image_paint` on a LEFTMOUSE press).
# - `source/blender/editors/uvedit/uvedit_select.cc`, `uv_mouse_select_multi`: the pick of
#   `uv.select` (75 pixels; inside a face in face mode).
# - `scripts/startup/bl_ui/space_toolsystem_toolbar.py`, `IMAGE_PT_tools_active`: the tools' ids.

VIEW = ("r = [r for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'"
        " for r in a.regions if r.type == 'WINDOW'][0]\n"
        "result = list(r.view2d.view_to_region(0.0, 0.0, clip=False))")

UVS = ("import bmesh\n"
       "bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
       "uv = bm.loops.layers.uv.verify()\n"
       "result = [[round(l[uv].uv.x, 5), round(l[uv].uv.y, 5)] for f in bm.faces for l in f.loops]\n"
       "del uv, bm")

UV_SELECTED = ("import bmesh\n"
               "bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
               "result = sum(1 for f in bm.faces for l in f.loops if l.uv_select_vert)\n"
               "del bm")


IN_UV = ("a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
         "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
         "with bpy.context.temp_override(area=a, region=r):\n    ")


def _uv_tool(b, tool):
    """Makes \a tool the UV editor's active tool (asked of the editor itself)."""
    b.py(IN_UV + "bpy.ops.wm.tool_set_by_id(name=%r, space_type='IMAGE_EDITOR')" % tool)
    time.sleep(0.4)
    now = b.py("result = bpy.context.workspace.tools.from_space_image_mode('UV').idname")
    assert now == tool, "the tool is %s, not %s" % (now, tool)


def _uv_select_all(b, action):
    b.py(IN_UV + "bpy.ops.uv.select_all(action=%r)" % action)
    time.sleep(0.2)


def _uv_point(b, u, v):
    """The screen point of a place in UV space, in the UV editor's main region."""
    x, y = b.py(
        "a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
        "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
        "p = r.view2d.view_to_region(%f, %f, clip=False)\n"
        "result = [r.x + p[0], r.y + p[1]]" % (u, v))
    return b.region_point(x, y)


def _moved(a, c, by=2.0):
    return max(abs(x - y) for x, y in zip(a, c)) > by


def test_row_canvas_finger_drag_empty(b):
    """On empty content of the UV canvas a finger's drag moves the view and Blender gets no
    left drag. Empty: with the Select Box tool every place (`uv.select_box` starts its box
    wherever the drag starts, so no item takes the drag); with the Tweak tool a place where
    `uv.select` picks nothing (beyond its 75 pixels, by the pixel size, from the UVs)."""
    _uv_editor(b)
    for tool, place in (("builtin.select_box", (0.5, 0.5)), ("builtin.select", None)):
        _uv_tool(b, tool)
        p = _uv_point(b, *(place or _far_place(b)))
        view, uvs, selected = b.py(VIEW), b.py(UVS), b.py(UV_SELECTED)
        b.drag(p, (p[0] + 80.0, p[1] + 30.0))
        time.sleep(0.4)
        assert _moved(b.py(VIEW), view), "%s: the finger's drag did not move the view" % tool
        assert b.py(UVS) == uvs, "%s: the finger's drag moved UVs" % tool
        if tool == "builtin.select_box":
            assert b.py(UV_SELECTED) == selected, "the finger's drag drew a selection box"


def test_row_canvas_finger_drag_item(b):
    """With the Tweak tool a finger's drag that starts on a UV is Blender's left drag: `uv.select`
    passes the press through and `transform.translate` moves the selection; the view stays."""
    _uv_editor(b)
    _uv_tool(b, "builtin.select")
    uvs = b.py(UVS)
    u, v = uvs[0]
    p = _uv_point(b, u, v)
    view = b.py(VIEW)
    b.drag(p, (p[0] + 60.0, p[1] + 20.0))
    time.sleep(0.5)
    assert b.py(UVS) != uvs, "the finger's drag on a UV moved nothing"
    assert not _moved(b.py(VIEW), view), "the finger's drag on a UV moved the view"


def test_pencil_drag_in_the_uv_canvas_is_blenders(b):
    """The Pencil's drag is Blender's left drag on empty content too: with the Select Box tool
    it draws the box (`uv.select_box`: what is inside is selected, the rest is not)."""
    _uv_editor(b)
    _uv_tool(b, "builtin.select_box")
    _uv_select_all(b, "DESELECT")
    view = b.py(VIEW)
    a, c = _uv_point(b, -0.3, -0.3), _uv_point(b, 1.3, 1.3)
    b.pencil_path([a, ((a[0] + c[0]) / 2.0, (a[1] + c[1]) / 2.0), c])
    time.sleep(0.5)
    assert b.py(UV_SELECTED) > 0, "the Pencil's box selected nothing"
    assert not _moved(b.py(VIEW), view), "the Pencil's drag moved the view"


def test_finger_drag_on_a_gizmo_in_the_uv_canvas(b):
    """A handle of the Move tool's gizmo is an item: a finger's drag from it moves the selected
    UVs (the gizmo's own `transform.translate`); beside the gizmo the finger moves the view
    (`km_image_editor_tool_uv_move`'s drag anywhere is the Pencil's)."""
    _uv_editor(b)
    _uv_select_all(b, "SELECT")
    _uv_tool(b, "builtin.move")
    uvs = b.py(UVS)
    cu = sum(u for u, _v in uvs) / len(uvs)
    cv = sum(v for _u, v in uvs) / len(uvs)
    view = b.py(VIEW)
    p = _uv_point(b, cu, cv)
    b.drag(p, (p[0] + 60.0, p[1] + 20.0))
    time.sleep(0.5)
    moved = b.py(UVS)
    assert moved != uvs, "the finger's drag on the gizmo moved nothing"
    assert not _moved(b.py(VIEW), view), "the finger's drag on the gizmo moved the view"
    p = _uv_point(b, -0.6, -0.6)
    b.drag(p, (p[0] + 60.0, p[1] + 20.0))
    time.sleep(0.5)
    assert b.py(UVS) == moved, "a finger's drag beside the gizmo moved the UVs"
    assert _moved(b.py(VIEW), view), "a finger's drag beside the gizmo did not move the view"


PAINT_IMAGE = ("import numpy\n"
               "img = bpy.data.images.get('bench_paint') or"
               " bpy.data.images.new('bench_paint', 256, 256)\n")

PIXELS = PAINT_IMAGE + ("px = numpy.empty(256 * 256 * 4, dtype=numpy.float32)\n"
                        "img.pixels.foreach_get(px)\n"
                        "result = float(px.sum())")


def _paint_canvas(b):
    """The Image editor of the UV Editing workspace in Paint mode, on a black image."""
    rows._workspace(b, "UV Editing")
    b.py(PAINT_IMAGE +
         "a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
         "a.spaces.active.image = img\n"
         "a.spaces.active.ui_mode = 'PAINT'\n"
         "paint = bpy.context.tool_settings.image_paint\n"
         "paint.brush.color = (1, 1, 1)\n"
         "paint.unified_paint_settings.color = (1, 1, 1)")
    time.sleep(0.8)
    return rows._region_center(b, "IMAGE_EDITOR", native=True)


def test_row_canvas_finger_drag_paint(b):
    """Where a click paints (`km_image_paint`: `paint.image_paint` on a left press), a finger's
    drag moves the view and paints nothing; the Pencil's drag paints."""
    p = _paint_canvas(b)
    view, pixels = b.py(VIEW), b.py(PIXELS)
    b.drag(p, (p[0] + 80.0, p[1] + 30.0))
    time.sleep(0.5)
    assert _moved(b.py(VIEW), view), "the finger's drag did not move the view"
    assert b.py(PIXELS) == pixels, "the finger's drag painted"
    p = _uv_point(b, 0.5, 0.5)
    b.pencil_path([p, (p[0] + 20.0, p[1]), (p[0] + 40.0, p[1])])
    time.sleep(0.8)
    assert b.py(PIXELS) != pixels, "the Pencil's drag did not paint"


def test_row_canvas_finger_tap_paint(b):
    """Where a click paints, a finger's tap paints nothing (as in the 3D view's paint modes);
    the Pencil's tap is the click that paints a dab."""
    _paint_canvas(b)
    p = _uv_point(b, 0.5, 0.5)
    pixels = b.py(PIXELS)
    b.tap(p)
    time.sleep(0.5)
    assert b.py(PIXELS) == pixels, "the finger's tap painted"
    b.pencil_tap(p)
    time.sleep(0.8)
    assert b.py(PIXELS) != pixels, "the Pencil's tap did not paint"


MASK = ("mask = bpy.data.masks.get('bench_mask') or bpy.data.masks.new('bench_mask')\n"
        "if not mask.layers:\n"
        "    layer = mask.layers.new()\n"
        "    spline = layer.splines.new()\n"
        "    spline.points.add(2)\n"
        "    for point, co in zip(spline.points, ((0.3, 0.3), (0.7, 0.3), (0.5, 0.7))):\n"
        "        point.co = co\n"
        "        point.handle_left = (co[0] - 0.05, co[1])\n"
        "        point.handle_right = (co[0] + 0.05, co[1])\n")

MASK_POINTS = MASK + ("result = [[round(p.co.x, 4), round(p.co.y, 4)]"
                      " for p in mask.layers[0].splines[0].points]")


def test_finger_drag_in_the_mask_canvas(b):
    """Mask mode: a finger's drag from a mask point is Blender's left drag (`mask.slide_point`
    on the press slides the point); from empty content it moves the view."""
    rows._workspace(b, "UV Editing")
    b.py(PAINT_IMAGE + MASK +
         "a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
         "a.spaces.active.image = img\n"
         "a.spaces.active.ui_mode = 'MASK'\n"
         "a.spaces.active.mask = mask")
    time.sleep(0.8)
    rows._region_center(b, "IMAGE_EDITOR", native=True)
    points, view = b.py(MASK_POINTS), b.py(VIEW)
    p = _uv_point(b, 0.5, 0.7)
    b.drag(p, (p[0] + 60.0, p[1] + 20.0))
    time.sleep(0.5)
    slid = b.py(MASK_POINTS)
    assert slid[2] != points[2], "the finger's drag on a mask point did not slide it"
    assert not _moved(b.py(VIEW), view), "the finger's drag on a mask point moved the view"
    p = _uv_point(b, 0.05, 0.95)
    b.drag(p, (p[0] + 60.0, p[1] - 20.0))
    time.sleep(0.5)
    assert b.py(MASK_POINTS) == slid, "the finger's drag on empty content moved a mask point"
    assert _moved(b.py(VIEW), view), "the finger's drag on empty content did not move the view"


CURSOR = ("a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
          "result = [round(c, 4) for c in a.spaces.active.cursor_location]")


def _far_place(b):
    """A place beyond `uv.select`'s reach of the default cube's UVs (75 by the pixel size) that
    is well inside the UV editor's region now, in UV space."""
    w, h, places = b.py(
        "a = [a for a in bpy.context.screen.areas if a.type == 'IMAGE_EDITOR'][0]\n"
        "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
        "result = [r.width, r.height, [[u, v] + list(r.view2d.view_to_region(u, v, clip=False))"
        " for u, v in ((-1.4, 0.5), (2.4, 0.5), (0.5, -1.4), (0.5, 2.4))]]")
    for u, v, x, y in places:
        if 300 <= x <= w - 300 and 300 <= y <= h - 300:
            return (u, v)
    raise AssertionError("no empty place of the UV editor is on screen: %r" % (places,))


def test_finger_drag_with_each_uv_tool(b):
    """What the finger's drag is with each tool of the UV editor (`blender_default.py`;
    the tools of `IMAGE_PT_tools_active`, `space_toolsystem_toolbar.py`).

    Select Box, Circle and Lasso start a selection wherever the drag starts
    (`km_image_editor_tool_uv_select_box`, `..._circle`, `..._lasso`) and the Cursor tool places
    the cursor (`km_image_editor_tool_uv_cursor`: `uv.cursor_set` on the press): nothing under
    the finger is taken hold of, so its drag moves the view, on a UV too.

    Move, Rotate and Scale (gizmo tools) and Rip Region (`options={'KEYMAP_FALLBACK'}`) read
    the fallback tool's keymap beside the gizmo (`wm_event_get_keymap_from_toolsystem_ex`). The
    UV editor's fallback is Select Box unless the user chose another, so beside the gizmo
    nothing is taken hold of either and the finger moves the view. (Rotate's ring and Scale's
    cage lie over the UVs, so those two are asked away from them.)"""
    _uv_editor(b)
    side = 1.0
    for tool in ("builtin.select_box", "builtin.select_circle", "builtin.select_lasso",
                 "builtin.cursor", "builtin.move", "builtin.rip_region", "builtin.rotate",
                 "builtin.scale"):
        _uv_select_all(b, "SELECT")
        _uv_tool(b, tool)
        uvs = b.py(UVS)
        places = [None] if tool in ("builtin.rotate", "builtin.scale") else [min(uvs), None]
        for place in places:
            place = place or _far_place(b)
            p = _uv_point(b, *place)
            view, cursor = b.py(VIEW), b.py(CURSOR)
            side = -side
            b.drag(p, (p[0] + side * 70.0, p[1] + side * 30.0))
            time.sleep(0.4)
            where = "%s at %r" % (tool, place)
            assert _moved(b.py(VIEW), view), "%s: the finger's drag did not move the view" % where
            assert b.py(UVS) == uvs, "%s: the finger's drag changed UVs" % where
            assert b.py(CURSOR) == cursor, "%s: the finger's drag moved the 2D cursor" % where


def _fallback_tweak(b):
    """Tweak as the fallback of the UV editor's tools (the tool settings' "Drag" choice)."""
    b.py(IN_UV + "bpy.ops.wm.tool_set_by_id(name='builtin.select', as_fallback=True,"
                 " space_type='IMAGE_EDITOR')")
    time.sleep(0.4)
    now = b.py("result = bpy.context.workspace.tools.from_space_image_mode('UV').idname_fallback")
    assert now == "builtin.select", "the fallback is %s" % now


def test_drag_on_a_uv_with_tweak_as_the_fallback(b):
    """With Tweak as the fallback, the Move tool beside its gizmo takes hold of the UV under a
    press (`wm_event_get_keymap_from_toolsystem_ex` puts the fallback's keymap first there;
    `_template_items_tool_select`: `uv.select` with `select_passthrough` on the press,
    `transform.translate` on the drag). So a UV is an item: the finger's drag from it moves the
    UVs, as the Pencil's does; away from the UVs the finger moves the view."""
    _uv_editor(b)
    _uv_select_all(b, "SELECT")
    _uv_tool(b, "builtin.move")
    _fallback_tweak(b)
    for name, drag in (("finger", lambda p: b.drag(p, (p[0] + 60.0, p[1] + 24.0))),
                       ("Pencil", lambda p: b.pencil_path(
                           [p, (p[0] + 30.0, p[1] + 12.0), (p[0] + 60.0, p[1] + 24.0)]))):
        _uv_select_all(b, "SELECT")
        uvs, view = b.py(UVS), b.py(VIEW)
        drag(_uv_point(b, *min(uvs)))
        time.sleep(0.6)
        assert b.py(UVS) != uvs, "the %s's drag from a UV moved nothing" % name
        assert not _moved(b.py(VIEW), view), "the %s's drag from a UV moved the view" % name
    uvs, view = b.py(UVS), b.py(VIEW)
    p = _uv_point(b, *_far_place(b))
    b.drag(p, (p[0] + 60.0, p[1] + 24.0))
    time.sleep(0.5)
    assert _moved(b.py(VIEW), view), "away from the UVs the finger's drag did not move the view"
    assert b.py(UVS) == uvs, "away from the UVs the finger's drag changed UVs"


def test_pencil_drag_with_each_uv_tool(b):
    """The Pencil's drag is the tool's own left drag (the same keymaps): Select Circle and
    Lasso select what they pass over or enclose, the Cursor tool moves the 2D cursor."""
    _uv_editor(b)
    view = b.py(VIEW)
    a, c = _uv_point(b, -0.2, -0.2), _uv_point(b, 1.2, 1.2)
    for tool in ("builtin.select_circle", "builtin.select_lasso"):
        _uv_tool(b, tool)
        _uv_select_all(b, "DESELECT")
        if tool == "builtin.select_lasso":
            path = [a, (c[0], a[1]), c, (a[0], c[1]), (a[0] + 4.0, a[1] - 4.0)]
        else:
            u, v = min(b.py(UVS))
            p = _uv_point(b, u, v)
            path = [(p[0] - 30.0, p[1]), p, (p[0] + 30.0, p[1])]
        b.pencil_path(path, ms=900)
        time.sleep(0.5)
        assert b.py(UV_SELECTED) > 0, "%s: the Pencil's drag selected nothing" % tool
    _uv_tool(b, "builtin.cursor")
    cursor = b.py(CURSOR)
    p = _uv_point(b, 0.3, 0.3)
    b.pencil_path([p, (p[0] + 30.0, p[1]), (p[0] + 60.0, p[1] - 30.0)])
    time.sleep(0.5)
    assert b.py(CURSOR) != cursor, "the Pencil's drag did not move the 2D cursor"
    assert not _moved(b.py(VIEW), view), "a Pencil's drag moved the view"


# ---- A second tap on a native canvas (the master's decision 12-03) ----
# On empty content the window's TOUCH_DOUBLE_TAP, which the editor's keymap answers with its View
# All (`blender_default.py`: `node.view_all` beside Home in `km_node_editor`; `image.touch_frame`
# in `km_image`). On an item or a list row a second tap stays a tap for now. The Pencil as the finger, but
# where a click paints its second tap stays a tap (decision 32: the Pencil is the tool there).

from test_geometry_nodes import NODE_AREA, TREE, open_node_editor  # noqa: E402

NODE_VIEW = NODE_AREA + ("result = [round(v, 2) for v in"
                         " _r.view2d.region_to_view(0.0, 0.0) +"
                         " _r.view2d.region_to_view(_r.width, _r.height)]")
# Group Input -> Group Output; nothing selected.
TWO_NODES = TREE + (
    "for _x in _g.nodes:\n"
    "    _x.select = False\n"
    "bpy.ops.ed.undo_push(message='Two nodes')\n")
NODE_SELECTED = ("result = sorted(n.name for n in"
                 " bpy.context.object.modifiers[0].node_group.nodes if n.select)")


def _pencil_double_tap(b, where):
    """Two Pencil taps 180 ms apart, as `Bench.double_tap` makes a finger's."""
    x, y = b._point(where)
    b.touch([(0, 1, "b", x, y, 0.5), (60, 1, "e", x, y, 0.0),
             (180, 1, "b", x, y, 0.5), (240, 1, "e", x, y, 0.0)])
    time.sleep(0.4)


def _node_all_in_view(b):
    """Every node inside the editor's view (what `node.view_all` leaves)."""
    return b.py(NODE_AREA + "v = _r.view2d\n"
                "result = all(0 <= p[0] <= _r.width and 0 <= p[1] <= _r.height for n in _t.nodes"
                " for p in [v.view_to_region(n.location.x, n.location.y, clip=False)])")


def test_row_canvas_double_tap_empty(b):
    """A finger's double tap on the node canvas's empty space frames every node (`node.view_all`,
    the keymap's answer to TOUCH_DOUBLE_TAP), and so does the Pencil's; a single tap frames
    nothing. Its first tap is Blender's click on empty space, which deselects all (`node.select`,
    `deselect_all`), as the 3D View's double tap does (`view3d.select`): the selection goes."""
    open_node_editor(b, TWO_NODES)
    time.sleep(0.8)
    for who, twice in (("finger", lambda p: b.double_tap(p)), ("Pencil", lambda p: _pencil_double_tap(b, p))):
        # The finger moves the view until the nodes are off its left side.
        empty = rows._region_center(b, "NODE_EDITOR", native=True)
        for _ in range(3):
            b.drag((empty[0] + 200.0, empty[1]), (empty[0] - 250.0, empty[1]), ms=500)
            time.sleep(0.3)
        b.wait_until(lambda: not _node_all_in_view(b), what="a node out of view")
        view = b.py(NODE_VIEW)
        b.tap(empty)
        time.sleep(0.6)
        assert b.py(NODE_VIEW) == view, "a single tap moved the view"
        b.py("_g = bpy.context.object.modifiers[0].node_group\n_g.nodes['Group Input'].select = True\n"
             "bpy.ops.ed.undo_push(message='Group Input selected')")
        twice(empty)
        b.wait_until(lambda: _node_all_in_view(b),
                     what="the %s's double tap on empty canvas framing every node" % who)
        assert b.py(NODE_SELECTED) == [], "the %s's double tap kept the selection" % who


# Group Input -> Group Output and a group node, "Inner", below them; nothing selected.
NODES_AND_GROUP = TREE + (
    "_inner = bpy.data.node_groups.new('Inner', 'GeometryNodeTree')\n"
    "_n = _g.nodes.new('GeometryNodeGroup'); _n.node_tree = _inner; _n.label = 'Inner'\n"
    "_n.location = (-60, -260)\n"
    "for _x in _g.nodes:\n"
    "    _x.select = False\n"
    "bpy.ops.ed.undo_push(message='Nodes and a group')\n")
NODE_PATH = NODE_AREA + "result = [p.node_tree.name for p in _a.spaces.active.path]"
# Blender's undo steps up to the active one, by name.
UNDO_STEPS = "import _sharit_frame\nn, i = _sharit_frame.undo_steps()\nresult = n[:i + 1]"


def _one_more_step(b, steps, name):
    """The undo stack has exactly one step more than `steps`, named `name` (compared at the end:
    the stack drops its oldest steps at its limit)."""
    after = b.py(UNDO_STEPS)
    assert after[-2:] == [steps[-1], name], "undo steps %r after %r" % (after[-3:], steps[-1])


def test_a_tap_on_a_node_is_blenders_click(b):
    """A finger's tap on a node is Blender's click there (`node.select`): the node alone selected
    and active, one undo step ("Select"). F1 step 2's first part: the canvas no longer writes the
    selection itself."""
    open_node_editor(b, NODES_AND_GROUP)
    time.sleep(0.8)
    steps = b.py(UNDO_STEPS)
    b.tap(b.canvas_item("NODE_EDITOR", "Node Inner")["center"])
    b.wait_until(lambda: b.py(NODE_SELECTED) == ["Group"], what="the tap selecting the node")
    time.sleep(0.5)
    _one_more_step(b, steps, "Select")
    assert b.py(NODE_AREA + "result = _t.nodes.active.name") == "Group"


def test_row_canvas_double_tap_item(b):
    """A double tap on a group node is Blender's double click there: it opens the group
    (`node.group_enter_exit` on LEFTMOUSE DOUBLE_CLICK). The finger's, then (back out by
    `node.tree_path_parent`) the Pencil's. Blender sees one click and its double click: one undo
    step, the click's select."""
    open_node_editor(b, NODES_AND_GROUP)
    time.sleep(0.8)
    for who, twice in (("finger", lambda p: b.double_tap(p)), ("Pencil", lambda p: _pencil_double_tap(b, p))):
        assert b.py(NODE_PATH) == ["Geometry Nodes"], b.py(NODE_PATH)
        b.py(NODE_AREA + "for _x in _t.nodes:\n    _x.select = False\n"
             "bpy.ops.ed.undo_push(message='none selected')")
        steps = b.py(UNDO_STEPS)
        # (Its centre: the item's frame is at least 44 points, larger than this short node.)
        twice(b.canvas_item("NODE_EDITOR", "Node Inner")["center"])
        b.wait_until(lambda: b.py(NODE_PATH) == ["Geometry Nodes", "Inner"],
                     what="the %s's double tap on the group node opening it (%r)" % (who, b.py(NODE_PATH)))
        _one_more_step(b, steps, "Select")
        b.py(NODE_AREA + "with bpy.context.temp_override(area=_a, region=_r):\n"
             "    bpy.ops.node.tree_path_parent()")
        b.wait_until(lambda: b.py(NODE_PATH) == ["Geometry Nodes"], what="back in the modifier's tree")
        time.sleep(0.5)


def test_row_canvas_finger_double_tap_paint(b):
    """Where a click paints, a finger's double tap frames the image (`image.touch_frame`) and
    paints nothing; the Pencil's two taps paint and move no view."""
    p = _paint_canvas(b)
    b.drag(p, (p[0] + 160.0, p[1] + 90.0))
    time.sleep(0.5)
    view, pixels = b.py(VIEW), b.py(PIXELS)
    b.double_tap(_uv_point(b, 0.5, 0.5))
    b.wait_until(lambda: _moved(b.py(VIEW), view), what="the finger's double tap framing the image")
    assert b.py(PIXELS) == pixels, "the finger's double tap painted"
    view = b.py(VIEW)
    _pencil_double_tap(b, _uv_point(b, 0.5, 0.5))
    time.sleep(0.5)
    assert b.py(PIXELS) != pixels, "the Pencil's taps did not paint"
    assert not _moved(b.py(VIEW), view), "the Pencil's taps moved the view"

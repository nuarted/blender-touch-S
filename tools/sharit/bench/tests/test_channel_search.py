# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The animation editors' channel search in their native header (the master, 12-07, F5 "small":
the drawer's channel search was a 32 pt field in Blender's time-scrub band, which can't be 44 pt
without covering the first channel; it moves to the editor's native header as a 44 pt field).

Blender's own: the field over the channel list (`time_scrub_ui.cc`,
`ED_time_scrub_channel_search_draw`: `DopeSheet.filter_text` and its Invert,
`use_filter_invert`), shown while the channel list shows. In Touch: interface's `text` header
item (Apple's search field, 44 pt) bound to the same property, with the Invert toggle, in the
Dope Sheet's, Graph Editor's and NLA's described headers (`sharit_header_builtin.cc`); none in
the native channel list's band where that header stands in for Blender's (the drawer's bar, the
main editor's row).

Typed as a keyboard types into an open entry (`test_search.keys`)."""

import time

import test_drawer_headers as headers
import test_drawer_headers_anim as anim
import test_search
import workspace_steps as steps

# The field's height a touch reaches it by (interface, 12-09, the master's ruling): interface's
# `text` item (`sharit_header.mm`, `SHHeaderSearchField`) is drawn 38 pt as the header's other
# items and answers touches over 44 pt, up and down inside its group; the bench's hit size ("hs",
# the field's own `pointInside`) is what is read, as the layout check's "small" rule reads it.
LEAST_PT = 43.5
FIELD = "SHHeaderSearchField"


def _touch_height(v):
    """(interface, 12-09) The height a touch reaches a field by: its hit size, else its frame."""
    return v["hs"][1] if v.get("hs") else v.frame[3]

FILL, MAIN_BAR, MAIN_EXIT = "drawer.bar.fill", "main.bar", "main.bar.exit"
SPACE = ("_a = max((a for a in bpy.context.window.screen.areas if a.ui_type == %r),\n"
         "         key=lambda a: a.width * a.height)\n"
         "_s = _a.spaces.active\n")
FILTER = SPACE + "result = [_s.dopesheet.filter_text, _s.dopesheet.use_filter_invert]\n"
SET_FILTER = SPACE + "_s.dopesheet.filter_text = %r\n_a.tag_redraw()\nresult = 1\n"
# Something to list: the cube keyed on its location and rotation, and an NLA track for the NLA.
KEYS = ("_o = bpy.data.objects['Cube']\n"
        "_o.keyframe_insert('location', frame=1)\n_o.keyframe_insert('rotation_euler', frame=1)\n"
        "_o.location.x += 1.0\n_o.keyframe_insert('location', frame=20)\n"
        "_o.select_set(True)\nbpy.context.view_layer.objects.active = _o\n"
        "_t = _o.animation_data.nla_tracks.new()\n_t.name = 'Walk'\n"
        "_t.strips.new('Walk', 30, _o.animation_data.action)\nresult = 1\n")
# What a search for a name no channel has takes out of each list: the Cube's channels in the Dope
# Sheet and Graph Editor; the NLA keeps its objects and filters their tracks.
GOES = {"DOPESHEET": "Cube", "FCURVES": "Cube", "NLA_EDITOR": "Walk"}
ROW = "SHAnimChannelRowView"


def _field(b, inside):
    """The header's search field: 44 pt, a touch reaches it (measured once the header's glass has
    settled: its group grows in as it shows)."""
    b.wait_for(cls=FIELD, inside=b.one(ident=inside), timeout=5.0)
    try:
        b.wait_until(lambda: _touch_height(b.one(cls=FIELD, inside=b.one(ident=inside))) >= LEAST_PT,
                     timeout=3.0, what="the search field at its full height")
    except AssertionError:
        pass  # (Said below, with its frame.)
    field = b.one(cls=FIELD, inside=b.one(ident=inside))
    x, y, w, h = field.frame
    assert _touch_height(field) >= LEAST_PT and w >= 120.0, "the search field is %r" % (field,)
    assert field.reachable, "a touch cannot reach the search field: %r" % (field,)
    return field


def _no_small_fields(b):
    """The channel list's band holds no field of its own (the 32 pt one), and no field is smaller
    than the header's (`LEAST_PT`) once the header has settled."""
    def small():
        return [v for v in b.views() if v.cls.endswith(("TextField", FIELD)) and
                v.visible[2] > 0 and _touch_height(v) < LEAST_PT]
    try:
        b.wait_until(lambda: not small(), timeout=3.0, what="no small field")
    except AssertionError:
        raise AssertionError("a field under %.0f pt: %r" % (LEAST_PT, small()))


def _text(field):
    """The field's own text (the view list gives an empty field's label in its place)."""
    return field.get("t") or ""


def _rows(b):
    return [r.text or "" for r in b.find(cls=ROW) if r.visible[2] > 0]


def _both_ways(b, ui_type, inside):
    """Typed in the field: Blender's search, and the channel list follows; set in Blender: the
    field shows it; the Invert toggle sets Blender's Invert."""
    before = _rows(b)
    assert before, "%s: no channels listed" % ui_type
    b.tap(_field(b, inside), settle=0.6)
    # A name no channel has: the list keeps nothing of the Cube's (Blender keeps a collapsed
    # parent whose curves match, so a matching name would leave the rows as they were).
    test_search.keys(b, "Zzq")
    b.wait_until(lambda: b.py(FILTER % ui_type)[0] == "Zzq", timeout=5.0,
                 what="%s: Blender's search is the typed text (%r)" % (ui_type, b.py(FILTER % ui_type)))
    assert any(GOES[ui_type] in t for t in before), "%s: no %r row: %r" % (ui_type, GOES[ui_type], before)
    b.wait_until(lambda: not any(GOES[ui_type] in t for t in _rows(b)),
                 timeout=5.0, what="%s: the channel list filtered (%r)" % (ui_type, _rows(b)))
    test_search.keys(b, "{RETURN}")
    time.sleep(0.5)
    assert b.py(FILTER % ui_type)[0] == "Zzq"

    invert = b.one(cls="SKToggleButton", inside=b.one(ident=inside), text="Invert")
    b.tap(invert, settle=0.5)
    b.wait_until(lambda: b.py(FILTER % ui_type)[1] is True, timeout=4.0,
                 what="%s: Invert set by its toggle" % ui_type)
    b.tap(invert, settle=0.5)
    b.wait_until(lambda: b.py(FILTER % ui_type)[1] is False, timeout=4.0,
                 what="%s: Invert off again" % ui_type)

    b.py(SET_FILTER % (ui_type, "Rot"))
    b.wait_until(lambda: _text(_field(b, inside)) == "Rot", timeout=5.0,
                 what="%s: the field shows Blender's text (%r)" % (ui_type, _text(_field(b, inside))))
    b.py(SET_FILTER % (ui_type, ""))
    b.wait_until(lambda: _text(_field(b, inside)) == "", timeout=5.0,
                 what="%s: the field empty again" % ui_type)
    b.wait_until(lambda: len(_rows(b)) == len(before), timeout=5.0,
                 what="%s: every channel listed again" % ui_type)


def test_the_dope_sheets_channel_search_is_in_its_header_in_the_drawer(b):
    """Animation's drawer, the Dope Sheet: the search in its native header in the bar."""
    b.py(KEYS)
    steps.switch_workspace(b, "Animation")
    headers._pick_for_drawer(b, "Dope Sheet")
    anim._native(b, "Dope Sheet")
    time.sleep(0.5)
    _no_small_fields(b)
    _both_ways(b, "DOPESHEET", headers.BAR)


def test_the_graph_editors_channel_search_is_in_its_header_in_the_drawer(b):
    b.py(KEYS)
    anim._layout_with(b, "Graph Editor", "FCURVES")
    b.py(KEYS)
    anim._native(b, "Graph Editor")
    time.sleep(0.5)
    _no_small_fields(b)
    _both_ways(b, "FCURVES", headers.BAR)


def test_the_nlas_channel_search_is_in_its_header_in_the_drawer(b):
    anim._layout_with(b, "Nonlinear Animation", "NLA_EDITOR")
    b.py(KEYS)
    anim._native(b, "Nonlinear Animation")
    time.sleep(0.5)
    _no_small_fields(b)
    _both_ways(b, "NLA_EDITOR", headers.BAR)


def test_full_screen_the_graph_editors_search_is_in_its_top_row(b):
    """Fill Screen from the drawer's bar: the Graph Editor is the main editor, its search in the
    top row's header; back, in the drawer's bar again."""
    anim._layout_with(b, "Graph Editor", "FCURVES")
    b.py(KEYS)
    anim._native(b, "Graph Editor")
    b.tap(b.one(ident=FILL))
    b.wait_for(ident=MAIN_BAR)
    time.sleep(0.9)
    _no_small_fields(b)
    _both_ways(b, "FCURVES", "header:filters")
    b.tap(b.one(ident=MAIN_EXIT))
    b.wait_for(ident=headers.BAR)
    _field(b, headers.BAR)


def test_with_the_channel_list_hidden_there_is_no_search(b):
    """Blender shows its search only with the channel list: hidden, the header's goes too."""
    b.py(KEYS)
    anim._layout_with(b, "Graph Editor", "FCURVES")
    anim._native(b, "Graph Editor")
    _field(b, headers.BAR)
    b.py(SPACE % "FCURVES" + "_s.show_region_channels = False\nresult = 1\n")
    b.wait_until(lambda: not [v for v in b.find(cls=FIELD, inside=b.one(ident=headers.BAR))
                              if v.visible[2] > 0],
                 timeout=5.0, what="no search field with the channel list hidden")
    b.py(SPACE % "FCURVES" + "_s.show_region_channels = True\nresult = 1\n")
    _field(b, headers.BAR)

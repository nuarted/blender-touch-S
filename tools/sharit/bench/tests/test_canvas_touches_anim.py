"""The canvases of the animation editors under a finger and the Pencil (F4 step 3, piece c):
the Dope Sheet and Timeline, the Graph Editor, the NLA.

Blender's rule, from its default keymap (`blender_default.py`) and its operators: a left drag in
the main region is the editor's box select called with "tweak" (`action.select_box` 2748,
`graph.select_box` 2062, `nla.select_box` 2905). On a key, a handle or a strip that operator
passes the drag through (`action_select.cc` `actkeys_box_select_invoke`, `graph_select.cc`
`graphkeys_box_select_invoke`, `nla_select.cc` `nlaedit_box_select_invoke`) and the transform
after it in the keymap moves the selection (2803, 2119, 2943); anywhere else it draws a box.

So on the canvas: a finger on a key, handle or strip moves it (row `canvas_finger_drag_item`);
a finger anywhere else moves the view (row `canvas_finger_drag_empty`); the Pencil's drag is
Blender's left drag everywhere.
"""

import time

import test_input_table as rows

# The Animation workspace's Dope Sheet area as the editor asked for, its keys framed.
TURN = ("a = max([a for a in bpy.context.screen.areas"
        " if a.ui_type in ('DOPESHEET', 'TIMELINE', 'FCURVES', 'NLA_EDITOR')],"
        " key=lambda a: a.width * a.height)\n"
        "a.ui_type = %r\n")
AREA = ("a = max([a for a in bpy.context.screen.areas if a.ui_type == %r],"
        " key=lambda a: a.width * a.height)\n"
        "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n")
IN = AREA + "with bpy.context.temp_override(area=a, region=r):\n    "
# The Cube's X location has keys at frame 1 (0.0), 10 (1.0) and 20 (2.0). The tests take hold of
# the middle one: the others lie at the view's edges after View All, where Blender's transform
# pans the view (its edge panning) and the native ruler lies over the lowest values.
KEYED = ("o = bpy.data.objects['Cube']\n"
         "for f, x in ((1, 0.0), (10, 1.0), (20, 2.0)):\n"
         "    o.location.x = x\n"
         "    o.keyframe_insert('location', index=0, frame=f)\n"
         "bpy.ops.ed.undo_push(message='keys')")
FCURVE = ("fc = bpy.data.objects['Cube'].animation_data.action"
          ".layers[0].strips[0].channelbags[0].fcurves[0]\n")
KEYS = FCURVE + "result = [[round(k.co.x, 2), round(k.co.y, 3)] for k in fc.keyframe_points]"
KEYS_SELECTED = FCURVE + "result = len([k for k in fc.keyframe_points if k.select_control_point])"
DESELECT_KEYS = (FCURVE + "for k in fc.keyframe_points:\n"
                 "    k.select_control_point = k.select_left_handle = k.select_right_handle = False\n"
                 "bpy.ops.ed.undo_push(message='no key selected')")
VIEW = AREA + ("result = [round(v, 3) for v in"
               " r.view2d.region_to_view(0.0, 0.0) + r.view2d.region_to_view(r.width, r.height)]")
# The middle of the first row of a Dope Sheet (the summary's) in the view's y: Blender's rows
# start under the time scrub (`ANIM_UI_get_first_channel_top`: 23 by the interface scale, and a
# skip of 0.1 widget unit) and are 0.8 widget unit high (`ANIM_UI_get_channel_height`); a widget
# unit is 20 by the interface scale.
SUMMARY_ROW_Y = ("s = bpy.context.preferences.system.ui_scale\n"
                 "row_y = -(23.0 * s + 2.0 * s + 8.0 * s)\n")


def _editor(b, ui_type, view_all):
    """The Cube keyed, and the Animation workspace's Dope Sheet turned into `ui_type` with all of
    its content in view."""
    b.py(KEYED)
    rows._workspace(b, "Animation")
    b.py(TURN % ui_type)
    time.sleep(1.0)
    b.py((IN % ui_type) + "bpy.ops.%s()" % view_all)
    time.sleep(0.6)
    b.views()


def _point(b, ui_type, x, y):
    """The screen point of a place of the editor's view."""
    px, py = b.py((AREA % ui_type) +
                  "p = r.view2d.view_to_region(%f, %f, clip=False)\n"
                  "result = [r.x + p[0], r.y + p[1]]" % (x, y))
    return b.region_point(px, py)


def _dope_point(b, ui_type, frame):
    """The screen point of a frame on the summary row (the first row) of a Dope Sheet."""
    px, py = b.py(SUMMARY_ROW_Y + (AREA % ui_type) +
                  "p = r.view2d.view_to_region(%f, row_y, clip=False)\n"
                  "result = [r.x + p[0], r.y + p[1]]" % frame)
    return b.region_point(px, py)


def _moved(a, c, by=0.5):
    return max(abs(x - y) for x, y in zip(a, c)) > by


def _panned(a, c):
    """The view moved along time by more than half a frame (80 points are more than a frame in
    these views)."""
    return abs(a[0] - c[0]) > 0.5 and abs(a[2] - c[2]) > 0.5


def _stays(a, c):
    """The view did not pan or zoom: its left and right in time are where they were, and its
    bottom and top within the two units Blender's own row clamp moves them at a redraw."""
    return abs(a[0] - c[0]) < 0.02 and abs(a[2] - c[2]) < 0.02 and not _moved(a, c, 2.0)


def _apart(p, q, points=30.0):
    return abs(p[0] - q[0]) + abs(p[1] - q[1]) > points


def _finger_on_a_key(b, ui_type, key, what):
    view, keys = b.py(VIEW % ui_type), b.py(KEYS)
    b.drag(key, (key[0] + 70.0, key[1]))
    time.sleep(0.6)
    assert b.py(KEYS) != keys, "%s: the finger's drag on a key moved nothing" % what
    assert _stays(b.py(VIEW % ui_type), view), (
        "%s: the finger's drag on a key moved the view" % what)


def _finger_beside_the_keys(b, ui_type, place, what):
    b.py(DESELECT_KEYS)
    view, keys = b.py(VIEW % ui_type), b.py(KEYS)
    b.drag(place, (place[0] - 80.0, place[1] + 30.0))
    time.sleep(0.5)
    assert _panned(b.py(VIEW % ui_type), view), (
        "%s: the finger's drag beside the keys did not move the view" % what)
    assert b.py(KEYS) == keys, "%s: the finger's drag beside the keys moved a key" % what
    assert b.py(KEYS_SELECTED) == 0, "%s: the finger's drag drew a selection box" % what


def _pencil_box(b, ui_type, key, what):
    """The Pencil from beside a key, across it: Blender's box, which selects the key."""
    b.py(DESELECT_KEYS)
    view, keys = b.py(VIEW % ui_type), b.py(KEYS)
    b.pencil_path([(key[0] - 40.0, key[1] + 14.0), (key[0], key[1]),
                   (key[0] + 30.0, key[1] - 14.0)])
    b.wait_until(lambda: b.py(KEYS_SELECTED) >= 1,
                 what="%s: the Pencil's box selecting the key it crossed" % what)
    assert b.py(KEYS) == keys, "%s: the Pencil's box moved a key" % what
    assert _stays(b.py(VIEW % ui_type), view), "%s: the Pencil's box moved the view" % what


def _dope_sheet(b, ui_type):
    """A finger on a key of a Dope Sheet moves it (`transform.transform`, TIME_TRANSLATE, after
    `action.select_box` let the drag through: `actkeys_is_key_at_position`); a finger between the
    keys moves the view; the Pencil between the keys draws Blender's box."""
    _editor(b, ui_type, "action.view_all")
    key, between = _dope_point(b, ui_type, 10.0), _dope_point(b, ui_type, 5.5)
    assert _apart(key, between), (key, between)
    _pencil_box(b, ui_type, key, ui_type)
    _finger_on_a_key(b, ui_type, key, ui_type)
    _finger_beside_the_keys(b, ui_type, _dope_point(b, ui_type, 5.5), ui_type)


def test_fingers_and_pencil_in_the_dope_sheet_canvas(b):
    """The Dope Sheet's main region (keymap "Dopesheet", blender_default.py 2706)."""
    _dope_sheet(b, "DOPESHEET")


def test_fingers_and_pencil_in_the_timeline_canvas(b):
    """The Timeline is the Dope Sheet's space in its Timeline mode, with the same keymap
    (`space_action.cc` 194): the same rule."""
    _dope_sheet(b, "TIMELINE")


def test_fingers_and_pencil_in_the_graph_canvas(b):
    """The Graph Editor's main region (keymap "Graph Editor", blender_default.py 2023): a finger
    on a key moves it (`transform.translate` after `graph.select_box` let the drag through:
    `find_nearest_fcurve_vert`, 10 pixels by the pixel size); a finger anywhere else moves the
    view; the Pencil there draws Blender's box."""
    _editor(b, "FCURVES", "graph.view_all")
    key, beside = _point(b, "FCURVES", 10.0, 1.0), _point(b, "FCURVES", 5.5, 1.6)
    assert _apart(key, beside), (key, beside)
    _pencil_box(b, "FCURVES", key, "the Graph Editor")
    _finger_on_a_key(b, "FCURVES", key, "the Graph Editor")
    _finger_beside_the_keys(b, "FCURVES", _point(b, "FCURVES", 5.5, 1.6), "the Graph Editor")


STRIP = ("o = bpy.data.objects['Cube']\n"
         "ad = o.animation_data\n"
         "tr = ad.nla_tracks.new()\n"
         "st = tr.strips.new('S', 1, ad.action)\n"
         "ad.action = None\n"
         "st.select = False\n"
         "bpy.ops.ed.undo_push(message='strip')")
THE_STRIP = "st = bpy.data.objects['Cube'].animation_data.nla_tracks[0].strips[0]\n"
STRIP_AT = THE_STRIP + "result = [round(st.frame_start, 2), round(st.frame_end, 2)]"
STRIP_SELECTED = THE_STRIP + "result = st.select"
STRIP_DESELECT = THE_STRIP + "st.select = False\nbpy.ops.ed.undo_push(message='no strip selected')"


def test_fingers_and_pencil_in_the_nla_canvas(b):
    """The NLA's main region (keymap "NLA Editor", blender_default.py 2877): a finger on a strip
    moves it (`transform.transform`, TRANSLATION, after `nla.select_box` let the drag through:
    `nlaedit_mouse_is_over_strip`); a finger under the tracks moves the view; the Pencil from
    there across the strip draws Blender's box, which selects it."""
    b.py(KEYED)
    b.py(STRIP)
    rows._workspace(b, "Animation")
    b.py(TURN % "NLA_EDITOR")
    time.sleep(1.0)
    b.py((IN % "NLA_EDITOR") + "bpy.ops.nla.view_all()")
    time.sleep(0.6)
    b.views()
    # The strip lies on its track's row: the row of the track's name in the list beside it.
    row = b.one(text="NlaTrack", cls="UILabel")
    row_y = row.frame[1] + row.frame[3] * 0.5
    strip = (_point(b, "NLA_EDITOR", 10.0, 0.0)[0], row_y)
    under = (strip[0], row_y + 90.0)

    view, at = b.py(VIEW % "NLA_EDITOR"), b.py(STRIP_AT)
    b.pencil_path([(strip[0] - 30.0, under[1]), (strip[0], row_y + 40.0), (strip[0] + 20.0, row_y)])
    b.wait_until(lambda: b.py(STRIP_SELECTED), what="the Pencil's box selecting the strip")
    assert b.py(STRIP_AT) == at, "the Pencil's box moved the strip"
    assert _stays(b.py(VIEW % "NLA_EDITOR"), view), "the Pencil's box moved the view"

    b.py(STRIP_DESELECT)
    b.drag(under, (under[0] - 80.0, under[1] - 20.0))
    time.sleep(0.5)
    assert _panned(b.py(VIEW % "NLA_EDITOR"), view), "the finger under the tracks did not move the view"
    assert b.py(STRIP_AT) == at and not b.py(STRIP_SELECTED), "the finger under the tracks took the strip"

    strip = (_point(b, "NLA_EDITOR", 10.0, 0.0)[0], row_y)
    view = b.py(VIEW % "NLA_EDITOR")
    b.drag(strip, (strip[0] + 70.0, strip[1]))
    time.sleep(0.6)
    assert b.py(STRIP_AT) != at, "the finger's drag on the strip moved nothing"
    assert _stays(b.py(VIEW % "NLA_EDITOR"), view), "the finger's drag on the strip moved the view"

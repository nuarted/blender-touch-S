# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A finger on the 3D View's navigation gizmo (-=S=- editors, 12-09; the user: "make the camera
button accessible with your finger as well, not just the pencil"; the master's ruling): in both
modes (Touch and Pencil) and both interfaces a finger does what a click does on the gizmo. A tap
presses a button: Toggle the Camera View (`view3d.view_camera`), Perspective/Orthographic
(`view3d.view_persportho`), the camera lock (`wm.context_toggle` of `space_data.lock_camera`), and
an axis of the ball goes to that view (`view3d.view_axis`). A drag on the zoom button zooms
(`view3d.zoom`). Each handle's touch area is at least 44 points across (22 from its centre: a
button is 28); a finger in no handle's area is the canvas's, as before.

The gizmo: Blender's `view3d_gizmo_navigate.cc` (VIEW3D_GGT_navigate, its buttons
GIZMO_GT_button_2d, its ball VIEW3D_GT_navigate_rotate); the manual
`editors/3dview/navigate/introduction.rst` ("Navigation Gizmo"). The rows: `test_input_table.py`.
The ball's and the hand's drags by finger are in `test_gizmo_finger_drags.py` (they need sculpt's
fix of `view3d.rotate` and `view3d.move` invoked by a click)."""

import time

import test_input_table as table

TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\nresult = 1"

RV3D = ("import bpy\n_w = bpy.context.window\n"
        "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), "
        "key=lambda a: a.width * a.height)\n"
        "_s = _a.spaces.active\n_r = _s.region_3d\n")
STATE = RV3D + ("result = [_r.view_perspective, _r.is_perspective, _s.lock_camera, "
                "[list(c) for c in _r.view_rotation.to_matrix()], _r.view_distance]")


def _state(b):
    view, persp, lock, rotation, distance = b.py(STATE)
    return {"view": view, "persp": persp, "lock": lock, "rotation": rotation,
            "distance": distance}


def _points(b, px):
    """Window pixels as screen points (the opposite of `test_input_table._px`)."""
    sx, sy, sw, sh = b.screen
    return (sx + px[0] / b.scale, sy + sh - px[1] / b.scale)


# The -=S=- style hides the navigation gizmo by default (`test_default_startup.py`); a person turns
# it on: the view's Gizmos and Navigate, the preference's Navigation Controls and the ball as the
# mini axis.
SHOW = RV3D + ("_s.show_gizmo = True\n_s.show_gizmo_navigate = True\n"
               "_v = bpy.context.preferences.view\n_v.show_navigate_ui = True\n"
               "_v.mini_axis_type = 'GIZMO'\n_a.tag_redraw()\nresult = None")


def _handles(b):
    """The gizmo's shown handles (shown first): {operator: (centre in screen points, radius in
    points)}."""
    b.py(SHOW)
    time.sleep(0.5)
    out = {}
    for op, x, y, r in b.py("import _sharit_frame\nresult = _sharit_frame.navigate_gizmos()"):
        out.setdefault(op, (_points(b, (x, y)), r / b.scale))
    return out


def _beside(handle, inside=True):
    """A point left of a button's centre (away from the column of the others): outside the button's
    own circle but inside its touch area (22 points from the centre), or (`inside` False) outside
    that area too."""
    (cx, cy), r = handle
    d = (max(r, 0.0) + 22.0) / 2.0 if inside else 34.0
    assert not inside or d > r, "the button is already %r points across" % (2 * r)
    return (cx - d, cy)


def _tap_off(b, handle, inside=True):
    b.tap(_beside(handle, inside))
    time.sleep(0.6)


def _camera(b):
    """The camera button goes into the scene camera's view: the file needs one."""
    b.py("import bpy\n_sc = bpy.context.scene\n"
         "if _sc.camera is None:\n"
         "    _c = bpy.data.objects.new('Camera', bpy.data.cameras.new('Camera'))\n"
         "    _sc.collection.objects.link(_c)\n"
         "    _c.location = (7.0, -7.0, 5.0)\n"
         "    _c.rotation_euler = (1.1, 0.0, 0.8)\n"
         "    _sc.camera = _c\n"
         "result = None")


def _buttons_by_finger(b):
    """The camera, perspective/orthographic and camera lock buttons, each tapped beside it, and the
    zoom button's drag; a tap outside a button's area is nothing for it."""
    _camera(b)
    h = _handles(b)
    for op in ("VIEW3D_OT_view_camera", "VIEW3D_OT_view_persportho", "VIEW3D_OT_zoom"):
        assert op in h, "no %s button shown: %r" % (op, sorted(h))
    before = _state(b)
    # Outside the camera button's touch area (34 points left): not the camera.
    _tap_off(b, h["VIEW3D_OT_view_camera"], inside=False)
    assert _state(b)["view"] == before["view"], "a tap 34 points off pressed the camera button"
    # Perspective/Orthographic.
    _tap_off(b, h["VIEW3D_OT_view_persportho"])
    assert _state(b)["persp"] != before["persp"], "the perspective button did not toggle"
    _tap_off(b, _handles(b)["VIEW3D_OT_view_persportho"])
    assert _state(b)["persp"] == before["persp"], "the perspective button did not toggle back"
    # The zoom button's drag (downward: Blender's zoom out).
    h = _handles(b)
    start = _beside(h["VIEW3D_OT_zoom"])
    b.drag(start, (start[0], start[1] + 90.0), ms=500)
    time.sleep(0.4)
    assert abs(_state(b)["distance"] - before["distance"]) > 1e-3, "the zoom button's drag zoomed nothing"
    # The camera: into the camera's view, the lock shown there, then out again.
    _tap_off(b, _handles(b)["VIEW3D_OT_view_camera"])
    assert _state(b)["view"] == "CAMERA", "the camera button did not go into the camera's view"
    h = _handles(b)
    assert "WM_OT_context_toggle" in h, "no camera lock button in the camera's view: %r" % sorted(h)
    lock = _state(b)["lock"]
    _tap_off(b, h["WM_OT_context_toggle"])
    assert _state(b)["lock"] != lock, "the camera lock button did not toggle"
    _tap_off(b, _handles(b)["WM_OT_context_toggle"])
    _tap_off(b, _handles(b)["VIEW3D_OT_view_camera"])
    assert _state(b)["view"] != "CAMERA", "the camera button did not leave the camera's view"


def _axis_by_finger(b):
    """A tap on an axis of the ball goes to that view: found by Blender's own pick over the ball
    (a part other than the ball's middle), then tapped by a finger."""
    (cx, cy), r = _handles(b)["VIEW3D_OT_rotate"]
    found = b.py("import _sharit_frame\n"
                 "_cx, _cy, _r, _s, _sx, _sy, _sh = %r\n"
                 "result = None\n"
                 "for _i in range(-int(_r), int(_r) + 1, 2):\n"
                 "    for _j in range(-int(_r), int(_r) + 1, 2):\n"
                 "        _x, _y = int((_cx - _sx + _i) * _s), int((_sy + _sh - _cy - _j) * _s)\n"
                 "        _p = _sharit_frame.gizmo_part_at(_x, _y)\n"
                 "        if _p and _p[0] == 'VIEW3D_GGT_navigate' and _p[1] > 0 and result is None:\n"
                 "            result = [_cx + _i, _cy + _j]\n"
                 % ((cx, cy, r * 0.9, b.scale, b.screen[0], b.screen[1], b.screen[3]),))
    assert found, "no axis of the ball found by Blender's own pick"
    before = _state(b)["rotation"]
    b.tap(tuple(found))
    time.sleep(0.8)
    after = _state(b)["rotation"]
    assert after != before, "a tap on an axis of the ball did not turn the view"
    flat = [abs(v) for row in after for v in row]
    assert all(min(abs(v), abs(v - 1.0)) < 1e-3 for v in flat), \
        "the view is not along an axis: %r" % (after,)


def test_a_finger_presses_the_navigation_gizmos_buttons_in_pencil_mode(b):
    b.work_with("PENCIL")
    _buttons_by_finger(b)


def test_a_finger_presses_the_navigation_gizmos_buttons_in_touch_mode(b):
    b.work_with("FINGERS")
    _buttons_by_finger(b)


def test_a_fingers_tap_on_an_axis_goes_to_that_view_in_both_modes(b):
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        b.py(RV3D + "_r.view_perspective = 'PERSP'\n"
             "import mathutils\n_r.view_rotation = mathutils.Euler((1.1, 0.0, 0.8)).to_quaternion()\n"
             "result = None")
        time.sleep(0.5)
        _axis_by_finger(b)


def _two_d_animation(b):
    b.py(TEMPLATE)
    b.wait_until(lambda: b.py("import bpy\nresult = bpy.context.mode") == "PAINT_GREASE_PENCIL",
                 what="2D Animation's Draw mode")
    time.sleep(1.0)
    b.views()


def test_in_a_new_2d_animation_file_a_finger_takes_the_camera_button_in_draw_mode(b):
    """The user's case: a new 2D Animation file opens in Draw mode, looking through its camera,
    where a finger's tap on the canvas only moves the cursor (Pencil mode) or draws a dot (Touch
    mode). On the camera button it presses the button, in both modes; nothing is drawn. Out of the
    camera's view, the tap goes into it: Blender's toggle, and under sculpt's 2D view lock (decision
    45) the button that always ends in the camera's view, so this holds before and after it."""
    _two_d_animation(b)
    strokes = ("import bpy\n_o = bpy.context.object\n"
               "result = sum(len(d.strokes) for l in _o.data.layers for f in l.frames "
               "for d in [f.drawing])")
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        b.py(RV3D + "_r.view_perspective = 'PERSP'\nresult = None")
        time.sleep(0.5)
        drawn = b.py(strokes)
        assert _state(b)["view"] != "CAMERA"
        _tap_off(b, _handles(b)["VIEW3D_OT_view_camera"])
        b.wait_until(lambda: _state(b)["view"] == "CAMERA", timeout=3.0,
                     what="%s: the camera button took the view into the camera" % how)
        assert b.py(strokes) == drawn, "%s: a tap on the camera button drew" % how


def test_a_fingers_tap_on_the_gizmo_leaves_no_tooltip(b):
    """A finger can't hover, and the cursor stays where it lifted, over the button: Blender's
    gizmo tooltip does not open there (decision 40; as for Blender's buttons under a finger). The
    Pencil's hover keeps it."""
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        _tap_off(b, _handles(b)["VIEW3D_OT_view_persportho"])
        time.sleep(1.2)
        assert not [r for r in b.blender_drawn() if r.get("popup")], (how, b.blender_drawn())
        _tap_off(b, _handles(b)["VIEW3D_OT_view_persportho"])


def test_in_the_touch_style_a_pencils_tap_on_the_gizmo_leaves_no_tooltip(b):
    """In the Touch style no gizmo tooltip opens from any input (decision 40, the master's ruling,
    12-10): the Pencil's tap on the camera button rests the cursor on it, and Blender's tooltip
    opened there half a second later. Classic keeps Blender's (under a hovering pointer)."""
    _camera(b)
    for _ in range(2):
        before = _state(b)["view"]
        (cx, cy), _r = _handles(b)["VIEW3D_OT_view_camera"]
        b.pencil_tap((cx, cy))
        b.wait_until(lambda: _state(b)["view"] != before, timeout=3.0,
                     what="the Pencil's tap pressed the camera button")
        time.sleep(1.0)
        assert not [r for r in b.blender_drawn() if r.get("popup")], b.blender_drawn()


def test_a_finger_held_on_the_gizmo_opens_no_menu(b):
    """A hold over a button is nothing of its own (the row's): no right press and no menu. (The
    finger's lift is then the tap's, a left click on the button, as a mouse's long click is.)"""
    for how in ("PENCIL", "FINGERS"):
        b.work_with(how)
        table._record(b)
        b.long_press(_beside(_handles(b)["VIEW3D_OT_view_persportho"]), ms=900)
        kinds = table._kinds(table._events(b, settle=0.8))
        assert not [k for k in kinds if k.startswith("RIGHTMOUSE")], (how, kinds)
        assert kinds.count("LEFTMOUSE/PRESS") <= 1, (how, kinds)
        assert not [v for v in b.views() if v.cls in b.POPUP_CLASSES], "%s: a menu opened" % how

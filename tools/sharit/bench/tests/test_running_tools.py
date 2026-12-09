# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A tool that runs after it was started from a menu: the bar of T3 (`sharit_tool_bar.mm`, its
keys read from the tool's own list by `sharit_running_tool.cc`) and what a touch in the view
does meanwhile (the input table's `tool_` rows have their tests in `test_input_table.py`).

Bevel: the manual's `modeling/meshes/editing/edge/bevel.rst` (Ctrl B; move to set the width, the
wheel for segments, M width type, C clamp, V affect, click or Return to confirm, Esc to cancel);
its key list `km_bevel_modal_map` (`blender_default.py` 6562) and the list its status bar shows,
`edbm_bevel_update_status_text` (`editmesh_bevel.cc` 197 to 246); in the Edge menu as Bevel
Edges. Loop Cut: `edge/loopcut_slide.rst` (move to choose the ring, the wheel or Page Up/Down
for the number of cuts, click to confirm, then it slides); `loopcut_modal`
(`editmesh_loopcut.cc` 583 to 654), its list at 483 to 489; in the Edge menu as Loop Cut and
Slide.

Written from Blender's sources: the manual's `modeling/meshes/editing/face/inset_faces.rst`
("adjust the thickness of that border by moving the mouse", Ctrl for Depth, O Outset, B Boundary,
I Individual); `source/blender/editors/mesh/editmesh_inset.cc` (`edbm_inset_invoke` 355 to 369:
the tool measures the pointer's distance from the selection's middle when it starts;
`edbm_inset_modal` MOUSEMOVE 414: thickness = (that distance less the pointer's distance now) x
the view's size of a pixel there; LEFTMOUSE, Return confirm 457; Esc, RIGHTMOUSE cancel 409);
keymap `mesh.inset` on I (`blender_default.py` 5634), in the Face menu as Inset Faces. The
"view's size of a pixel" is `ED_view3d_pixel_size` (`view3d_project.cc` 275): the world's length
of one pixel there times the interface's pixel size (`preferences.system.pixel_size`).

Scale: the manual's `scene_layout/object/editing/transform/scale.rst` (S; the amount follows the
pointer's distance from the pivot; X, Y, Z lock an axis; click or Return confirms, Esc cancels);
`transform_mode_resize.cc` 285 (`INPUT_SPRING_FLIP`) and `transform_input.cc` `InputSpring` 45
to 55 (the factor is the pointer's distance from the pivot now over that distance at the
start); its keys are its modal key map's, `km_transform_modal_map` (`blender_default.py` 6239:
X, Y, Z `AXIS_X` to `AXIS_Z`, Shift `PRECISION`), which the status bar lists for a tool with no
list of its own (`WM_window_modal_keymap_status_draw`, `wm_event_system.cc`); in the Mesh menu
under Transform as Scale.

A tool started from a menu starts a fixed way to the right of the selection's middle
(`running_tool::start_cursor_place`, a fifth of the view's width), so a drag has a known base."""

import time

THICKNESS = ("result = [o.properties.thickness for o in bpy.context.window.modal_operators"
             " if o.bl_idname == 'MESH_OT_inset']")

# How long one pixel is in the world at the top face's middle, in the 3D view.
WORLD_PER_PIXEL = (
    "from bpy_extras import view3d_utils\n"
    "from mathutils import Vector\n"
    "_a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'),"
    " key=lambda a: a.width * a.height)\n"
    "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
    "_v = _a.spaces.active.region_3d\n"
    "_c = Vector((0.0, 0.0, 1.0))\n"
    "_p = view3d_utils.location_3d_to_region_2d(_r, _v, _c)\n"
    "_q = view3d_utils.region_2d_to_location_3d(_r, _v, (_p.x + 100.0, _p.y), _c)\n"
    "result = (_q - _c).length / 100.0\n")


PIXEL_SIZE = "result = bpy.context.preferences.system.pixel_size"
VIEW_WIDTH = ("_a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'),"
              " key=lambda a: a.width * a.height)\n"
              "result = [r for r in _a.regions if r.type == 'WINDOW'][0].width")
SIZE = ("import bmesh\n"
        "_bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
        "result = [max(v.co[i] for v in _bm.verts) - min(v.co[i] for v in _bm.verts)"
        " for i in range(3)]\n"
        "del _bm\n")
MODAL = "result = [o.bl_idname for o in bpy.context.window.modal_operators if o.bl_idname != 'SHARIT_OT_bench_events']"
COUNTS = ("import bmesh\n"
          "_bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
          "result = [len(_bm.verts), len(_bm.faces)]\n"
          "del _bm\n")
LAST_OPERATOR = "result = [o.bl_idname for o in bpy.context.window_manager.operators][-1:]"


def prop(name, operator="MESH_OT_bevel"):
    return ("result = [getattr(o.properties, %r) for o in bpy.context.window.modal_operators"
            " if o.bl_idname == %r]" % (name, operator))


def start_from_the_menu(b, menu, row, select="EDGE"):
    """Edit Mode on the cube with its top face, or the top face's front edge, selected; then
    the header's menu, `menu`, `row`, as a person taps them."""
    pick = ("e = max(bm.edges, key=lambda e: (e.verts[0].co.z + e.verts[1].co.z,"
            " -e.verts[0].co.y - e.verts[1].co.y))\ne.select_set(True)\ndel e\n"
            if select == "EDGE" else
            "f = max(bm.faces, key=lambda f: f.calc_center_median().z)\nf.select_set(True)\ndel f\n")
    b.py("import bmesh\n"
         "bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_mode(type=%r)\n"
         "bpy.ops.mesh.select_all(action='DESELECT')\n"
         "bm = bmesh.from_edit_mesh(bpy.context.object.data)\n"
         "%s"
         "bm.select_flush_mode()\n"
         "bmesh.update_edit_mesh(bpy.context.object.data)\n"
         "del bm\n"
         "bpy.ops.ed.undo_push(message='picked')" % (select, pick))
    b.wait_for(ident="builtin.extrude_region")
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text=menu, cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text=row, cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(MODAL), what="%s running" % row)
    b.wait_for(ident="tool.bar")
    b.wait_for(ident="tool.confirm")


def bevel(b):
    start_from_the_menu(b, "Edge", "Bevel Edges")


def loop_cut(b):
    start_from_the_menu(b, "Edge", "Loop Cut and Slide")


def inset(b):
    start_from_the_menu(b, "Face", "Inset Faces", select="FACE")
    b.wait_until(lambda: b.py(THICKNESS) == [0.0], what="Inset running at thickness 0")


def _inset_from_the_menu(b):
    inset(b)


def key(b, name):
    """The bar's control of that name, brought into reach as a person would (the keys between
    Cancel and Confirm scroll sideways)."""
    found = [v for v in b.find(text=name) if v.cls.startswith("SK") and v.cls != "SKLabel"]
    if not found or not found[0].reachable:
        bar = b.one(ident="tool.bar")
        scroller = b.first(cls="UIScrollView", inside=bar)
        for _ in range(8):
            found = [v for v in b.find(text=name) if v.cls.startswith("SK") and v.cls != "SKLabel"]
            if found and found[0].reachable:
                break
            x, y, w, h = scroller.visible
            b.drag((x + w * 0.8, y + h / 2.0), (x + w * 0.3, y + h / 2.0), ms=300, end_hold_ms=250)
            b.wait_still(scroller)
    assert found and found[0].reachable, "the bar has no key %r in reach: %r" % (
        name, [v.text for v in b.find(inside=b.one(ident="tool.bar")) if v.text])
    return found[0]


def _ended(b):
    b.wait_until(lambda: not b.py(MODAL), what="the tool ending")
    b.wait_gone(ident="tool.confirm")


# ---------------------------------------------------------------------------- the bar

def test_bevel_from_the_menu_shows_its_keys_as_a_bar(b):
    """The bar: Cancel leading, Confirm trailing, between them the keys of Bevel's own list in
    Blender's order and by Blender's names, each a target of at least 44 points; the list as
    text is not shown under it."""
    bevel(b)
    bar = b.one(ident="tool.bar")
    cancel, confirm = b.one(ident="tool.cancel"), b.one(ident="tool.confirm")
    assert cancel.reachable and confirm.reachable
    assert cancel.frame[0] < confirm.frame[0], "Cancel is not at the leading end"
    names = [v.text for v in b.find(inside=bar, shown=False)
             if v.cls in ("SKToggleButton", "SKButton") and v.text and
             not v.text.endswith(("crease",))]
    listed = ["Cancel", "Precision mode", "Snap", "Width Type", "Width", "Segments",
              "Profile Shape", "Clamp", "Harden", "Seam", "Sharp", "Affect (Edges)"]
    order = [n for n in names if n in listed]
    assert order == listed, "the bar's keys %r are not Blender's list %r" % (names, listed)
    assert names[-1] == "Confirm" or "Confirm" in names
    for v in b.find(inside=bar):
        if v.cls in ("SKToggleButton", "SKButton") and v.reachable:
            assert v.frame[2] >= 44.0 and v.frame[3] >= 44.0, "a target under 44 points: %r" % (v,)
    hints = [v for v in b.find(ident="key hints")]
    assert not hints, "the key list as text shows under the bar: %r" % hints


def test_bevel_keys_on_the_bar_do_what_blender_s_keys_do(b):
    """Clamp (C) toggles and lights; the Segments stepper is the wheel; Affect (V) steps to its
    next value and says so in its name."""
    bevel(b)
    assert b.py(prop("clamp_overlap")) == [False]
    b.tap(key(b, "Clamp"))
    b.wait_until(lambda: b.py(prop("clamp_overlap")) == [True], what="Clamp on")
    assert b.py(prop("segments")) == [1]
    b.tap(key(b, "Segments, increase"))
    b.tap(key(b, "Segments, increase"))
    b.wait_until(lambda: b.py(prop("segments")) == [3], what="three segments")
    b.tap(key(b, "Segments, decrease"))
    b.wait_until(lambda: b.py(prop("segments")) == [2], what="two segments")
    b.tap(key(b, "Affect (Edges)"))
    b.wait_until(lambda: b.py(prop("affect")) == ["VERTICES"], what="Affect: Vertices")
    key(b, "Affect (Vertices)")


def test_bevel_confirm_and_cancel_are_the_bar_s(b):
    """Confirm ends the tool and keeps what it made; Cancel ends it and keeps nothing; a tap in
    the view does neither (the user's decision 32)."""
    bevel(b)
    before = b.py(COUNTS)
    b.tap(key(b, "Segments, increase"))
    b.wait_until(lambda: b.py(prop("segments")) == [2], what="two segments")
    centre = b.view3d_point(0.5, 0.5)
    b.tap((centre[0] + 200.0, centre[1] + 150.0))
    b.pencil_tap((centre[0] + 200.0, centre[1] + 150.0))
    b.long_press((centre[0] + 200.0, centre[1] + 150.0))
    time.sleep(0.4)
    assert b.py(MODAL) == ["MESH_OT_bevel"], "a touch in the view ended the tool"
    assert b.py(prop("segments")) == [2]
    b.tap(b.one(ident="tool.confirm"))
    _ended(b)
    assert b.py(LAST_OPERATOR) == ["MESH_OT_bevel"]

    b.reset()
    bevel(b)
    b.tap(key(b, "Segments, increase"))
    b.wait_until(lambda: b.py(prop("segments")) == [2], what="two segments")
    b.tap(b.one(ident="tool.cancel"))
    _ended(b)
    assert b.py(COUNTS) == before, "Cancel left a change"
    assert b.py(LAST_OPERATOR) != ["MESH_OT_bevel"]


def test_inset_keys_on_the_bar(b):
    """Inset's list is written in its code, not in a key map (`edbm_inset_update_header`:
    Depth on Ctrl, Outset O, Boundary B, Individual I): the same bar, by the same names."""
    inset(b)
    assert b.py(prop("use_outset", "MESH_OT_inset")) == [False]
    b.tap(key(b, "Outset"))
    b.wait_until(lambda: b.py(prop("use_outset", "MESH_OT_inset")) == [True], what="Outset on")
    b.tap(key(b, "Individual"))
    b.wait_until(lambda: b.py(prop("use_individual", "MESH_OT_inset")) == [True], what="Individual on")
    key(b, "Depth")
    key(b, "Boundary")
    b.tap(b.one(ident="tool.cancel"))
    _ended(b)
    assert b.py(COUNTS) == [8, 6]


def test_loop_cut_from_the_menu_by_touch(b):
    """Loop Cut asks where the pointer is: a tap on the cube chooses the ring; the stepper sets
    the number of cuts; Confirm cuts and the slide runs; Confirm again ends it. Two cuts round
    a cube are eight vertices more."""
    loop_cut(b)
    side = b.world_point((1.0, 0.0, 0.3))
    b.tap(side)
    time.sleep(0.4)
    assert b.py(MODAL) == ["MESH_OT_loopcut_slide"], "the tap ended Loop Cut"
    b.tap(key(b, "Number of Cuts, increase"))
    time.sleep(0.3)
    b.tap(b.one(ident="tool.confirm"))
    b.wait_until(lambda: b.py(COUNTS)[0] == 16, what="two cuts (sixteen vertices)")
    assert b.py(MODAL) == ["MESH_OT_loopcut_slide"], "the slide did not follow the cut"
    b.tap(b.wait_for(ident="tool.confirm"))
    _ended(b)
    assert b.py(COUNTS)[0] == 16


def test_a_two_finger_tap_cancels_the_running_tool(b):
    inset(b)
    assert b.py(COUNTS) == [12, 10]
    centre = b.view3d_point(0.5, 0.5)
    x, y = centre[0] + 150.0, centre[1] + 150.0
    b.touch([(0, 1, "b", x, y), (0, 2, "b", x + 60.0, y),
             (80, 1, "e", x, y), (80, 2, "e", x + 60.0, y)])
    _ended(b)
    assert b.py(COUNTS) == [8, 6], "the inset stayed after the cancel"


# ---------------------------------------------------------------------------- the drag's size

def _a_drag_sets_a_thickness_of_its_own_length(b, drag):
    _inset_from_the_menu(b)
    per_point = b.py(WORLD_PER_PIXEL) * b.scale
    top = b.world_point((0.0, 0.0, 1.0))
    start = (top[0] + 160.0, top[1] + 40.0)
    drag(start, (start[0] - 100.0, start[1]))
    time.sleep(0.4)
    thickness = b.py(THICKNESS)
    assert thickness, "the drag ended the tool (it confirmed or cancelled)"
    # The pointer came 100 points nearer the face's middle, counted from where it landed:
    # Blender's thickness is that length times the interface's pixel size.
    whole = 100.0 * per_point * b.py(PIXEL_SIZE)
    assert 0.95 * whole <= thickness[0] <= 1.05 * whole, (
        "thickness %.3f m after a 100 point drag (Blender's rule gives %.3f m)" % (
            thickness[0], whole))


# ---------------------------------------------------------------------------- Scale

def scale(b):
    """Edit Mode, the whole cube selected; the header's menu, Mesh, Transform, Scale."""
    b.py("bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_all(action='SELECT')\n"
         "bpy.ops.ed.undo_push(message='picked')")
    b.wait_for(ident="builtin.extrude_region")
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(b.wait_for(text="Mesh", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Transform", cls="SKOverlayRowCell"))
    time.sleep(0.6)
    b.tap(b.wait_for(text="Scale", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(MODAL) == ["TRANSFORM_OT_resize"], what="Scale running")
    b.wait_for(ident="tool.bar")
    b.wait_for(ident="tool.confirm")


def _a_drag_right(b, points=100.0):
    centre = b.view3d_point(0.5, 0.5)
    start = (centre[0] + 120.0, centre[1] + 160.0)
    b.drag(start, (start[0] + points, start[1]))
    time.sleep(0.4)


def _grown(b, points=100.0):
    """What a drag of `points` away from the pivot makes of 1: the start is a fifth of the
    view's width from the pivot. The whole drag counts, from where the finger landed (two
    points of slack for whole pixels)."""
    base = 0.2 * b.py(VIEW_WIDTH) / b.scale
    return 1.0 + (points - 2.0) / base, 1.0 + (points + 2.0) / base


def test_scale_from_the_menu_has_the_bar_with_its_keys(b):
    scale(b)
    assert b.one(ident="tool.cancel") and b.one(ident="tool.confirm")
    for name in ("X Axis", "Y Axis", "Z Axis", "Precision Mode"):
        key(b, name)  # In reach, after a sideways scroll of the keys when the bar is full.


def test_scale_from_the_menu_a_drag_scales_and_confirm_keeps_it(b):
    scale(b)
    _a_drag_right(b)
    low, high = _grown(b)
    size = b.py(SIZE)
    assert b.py(MODAL) == ["TRANSFORM_OT_resize"], "the drag ended Scale"
    for axis in range(3):
        assert 2.0 * low <= size[axis] <= 2.0 * high, (
            "the cube is %r after a 100 point drag (between %.2f and %.2f expected)" % (
                size, 2.0 * low, 2.0 * high))
    b.tap(b.one(ident="tool.confirm"))
    _ended(b)
    assert b.py(LAST_OPERATOR) == ["TRANSFORM_OT_resize"]
    assert b.py(SIZE) == size, "Confirm changed the size"


def test_scale_from_the_menu_x_axis_scales_along_x_only(b):
    scale(b)
    b.tap(key(b, "X Axis"))
    time.sleep(0.3)
    _a_drag_right(b)
    low, high = _grown(b)
    size = b.py(SIZE)
    assert 2.0 * low <= size[0] <= 2.0 * high, "x is %.3f" % size[0]
    assert abs(size[1] - 2.0) < 1e-4 and abs(size[2] - 2.0) < 1e-4, (
        "X Axis did not lock the others: %r" % size)
    b.tap(b.one(ident="tool.cancel"))
    _ended(b)
    assert [round(v, 4) for v in b.py(SIZE)] == [2.0, 2.0, 2.0], "Cancel kept the scaling"


def test_inset_from_the_menu_a_finger_drag_sets_the_thickness(b):
    _a_drag_sets_a_thickness_of_its_own_length(b, lambda p0, p1: b.drag(p0, p1))



def test_inset_from_the_menu_a_pencil_drag_sets_the_thickness(b):
    _a_drag_sets_a_thickness_of_its_own_length(
        b, lambda p0, p1: b.pencil_path([p0, ((p0[0] + p1[0]) / 2.0, p0[1]), p1]))




# A tool begun by a drag that is still held (a gizmo's handle: `transform.translate` with
# `release_confirm`, `km_3d_view_tool_move`) shows no bar (`begun_by_a_held_drag`). No test: the
# bench answers a look at the views only after a touch script has ended, when the tool is over.

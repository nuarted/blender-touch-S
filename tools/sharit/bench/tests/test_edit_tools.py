# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Edit Mode on the cube, by touch and the Pencil: every tool of the tool column reached and
chosen, a Pencil tap selects a vertex, a Pencil drag on the Move gizmo moves it, Loop Cut cuts a
loop (around a cube: four vertices more), Extrude and Inset from their handles.

Every tool test here is written from Blender's sources (the rule since 11-30): the tool's manual
page, its entry in scripts/startup/bl_ui/space_toolsystem_toolbar.py and its keymap in
scripts/presets/keyconfig/keymap_data/blender_default.py, named in its docstring. Most tools
start from a handle or gizmo; a drag that starts off it is the tool's fallback (Select Box)."""

import time

ACTIVE_TOOL = ("result = bpy.context.workspace.tools.from_space_view3d_mode('EDIT_MESH')."
               "idname")

EDIT_TOOLS = ["builtin.select_box", "builtin.cursor", "builtin.move", "builtin.rotate",
              "builtin.scale", "builtin.transform", "builtin.annotate", "builtin.measure",
              "builtin.primitive_cube_add", "builtin.extrude_region", "builtin.inset_faces",
              "builtin.bevel", "builtin.loop_cut", "builtin.knife", "builtin.poly_build",
              "builtin.spin", "builtin.smooth", "builtin.edge_slide", "builtin.shrink_fatten",
              "builtin.shear", "builtin.rip_region"]

# Where each of the cube's vertices is, in Blender's window pixels.
VERTS = ("from bpy_extras.view3d_utils import location_3d_to_region_2d\n"
         "_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
         "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
         "_o = bpy.context.object\n"
         "_o.update_from_editmode()\n"
         "result = [[_r.x + p.x, _r.y + p.y] for p in (location_3d_to_region_2d(_r, _r.data,"
         " _o.matrix_world @ v.co) for v in _o.data.vertices)]\n")

SELECTED = ("_o = bpy.context.object\n_o.update_from_editmode()\n"
            "result = [v.index for v in _o.data.vertices if v.select]")


def _edit(b, select_mode="VERT", select_all=False):
    b.py("bpy.ops.object.mode_set(mode='EDIT')\n"
         "bpy.ops.mesh.select_mode(type=%r)\n"
         "bpy.ops.mesh.select_all(action=%r)\n"
         "bpy.ops.ed.undo_push(message='edit')" % (select_mode, "SELECT" if select_all else "DESELECT"))
    b.wait_for(ident="builtin.extrude_region")


def _choose(b, idname):
    tools = b.find(ident=idname)
    # A tool in the half row at the column's cut edge (faded, half of it shown) is scrolled into
    # view first, as a person would; a tap on its sliver is not what a person does (editors,
    # 12-05: the Tools button's step put Bevel in that row at the bench's size).
    if not tools or not tools[0].reachable or not tools[0].shown_fully:
        b.scroll_to(_column(b), ident=idname)
    tool = b.one(ident=idname)
    assert tool.reachable, "%s cannot be touched: %r" % (idname, tool)
    b.tap(tool)
    b.wait_until(lambda: b.py(ACTIVE_TOOL) == idname, what="the tool %s (it is %s)" % (idname, b.py(ACTIVE_TOOL)))


def _column(b):
    """The tool column's scroller."""
    return b.one(cls="SHToolScrollView")


def _vertex_point(b, index):
    x, y = b.py(VERTS)[index]
    return b.region_point(x, y)


def test_every_edit_mode_tool_can_be_reached_and_chosen(b):
    _edit(b)
    for idname in EDIT_TOOLS[1:]:
        _choose(b, idname)
    # Back up the column (a drag down) to the first tool.
    column = _column(b)
    for _ in range(6):
        first = b.find(ident=EDIT_TOOLS[0])
        if first and first[0].reachable and first[0].shown_fully:
            break
        x, y, w, h = column.visible
        b.drag((x + w / 2.0, y + h * 0.25), (x + w / 2.0, y + h * 0.85), ms=350, end_hold_ms=250)
        b.wait_still(column)
    _choose(b, EDIT_TOOLS[0])


def test_a_pencil_tap_on_a_vertex_selects_it_alone(b):
    _edit(b)
    _choose(b, "builtin.select_box")
    b.pencil_tap(_vertex_point(b, 4))
    b.wait_until(lambda: b.py(SELECTED) == [4], what="vertex 4 alone selected (%r)" % b.py(SELECTED))
    b.pencil_tap(_vertex_point(b, 2))
    b.wait_until(lambda: b.py(SELECTED) == [2], what="vertex 2 alone selected (%r)" % b.py(SELECTED))


def test_a_pencil_drag_with_move_moves_the_vertex_and_undo_puts_it_back(b):
    """From Blender's sources: the tool in space_toolsystem_toolbar.py (`builtin.move`: gizmo
    VIEW3D_GGT_xform_gizmo), its keymap in blender_default.py (km_3d_view_tool_move); the
    gizmo's centre moves freely and sits on the selection, so the vertex is selected first and
    the drag starts on it (on the gizmo's centre)."""
    _edit(b)
    _choose(b, "builtin.move")
    where = "_o = bpy.context.object\n_o.update_from_editmode()\nresult = list(_o.data.vertices[4].co)"
    before = b.py(where)
    start = _vertex_point(b, 4)
    b.pencil_tap(start)
    b.wait_until(lambda: b.py(SELECTED) == [4], what="vertex 4 selected")
    time.sleep(0.4)
    b.pencil_path([start, (start[0] + 60, start[1] - 40), (start[0] + 120, start[1] - 80)], ms=700)
    b.wait_until(lambda: b.py(where) != before, what="vertex 4 moved")
    assert b.py(SELECTED) == [4], "the drag should take vertex 4 (%r)" % b.py(SELECTED)
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(where) == before, what="vertex 4 back after Undo")


GROUP_MEMORY_EMPTY = ("from bl_ui.space_toolsystem_toolbar import VIEW3D_PT_tools_active as _V\n"
                      "_V._tool_group_active.clear()")
TOOL = ("_t = bpy.context.workspace.tools.from_space_view3d_mode('EDIT_MESH')\n"
        "result = [_t.idname, _t.idname_fallback]")


def _cube_box_drag(b, margin=40):
    """A Pencil drag from beyond one corner of the cube's vertices to beyond the other."""
    pts = b.py(VERTS)
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    a = b.region_point(min(xs) - margin, min(ys) - margin)
    c = b.region_point(max(xs) + margin, max(ys) + margin)
    b.pencil_path([a, ((a[0] + c[0]) / 2.0, (a[1] + c[1]) / 2.0), c], ms=700)


def test_select_box_chosen_from_the_column_stays_the_drag_of_move(b):
    """The user, 11-30 on the iPad: Select Box chosen in the tool column, a selection, the Move
    tool, a drag in empty space to deselect, then a drag to select again "is now in tweak mode",
    while the column still shows Select Box.

    From Blender's sources: scripts/startup/bl_ui/space_toolsystem_common.py keeps each tool
    group's chosen tool in `ToolSelectPanelHelper._tool_group_active` (written when the toolbar
    draws the group with its tool active); `_activate_by_item` gives a newly chosen tool its drag
    fallback from that memory (`tool_fallback_id`, the select group), and a gizmo tool's drag off
    its gizmo runs that fallback (`WM_GIZMOGROUPTYPE_TOOL_FALLBACK_KEYMAP`, the Move tool's
    VIEW3D_GGT_xform_gizmo); the manual's tool settings (modeling/meshes/tools/tool_settings.rst
    and the Drag setting) say the same. So in Blender, Select Box chosen stays the drag of Move.
    The memory starts empty on a launch (Tweak, the group's first); SHARiT's Touch never draws
    Blender's toolbar, so the setup empties it as a fresh launch has it."""
    _edit(b)
    b.py(GROUP_MEMORY_EMPTY)
    # Select Box is the factory file's select tool, and the column shows it.
    assert b.py(ACTIVE_TOOL) == "builtin.select_box"
    assert b.one(ident="builtin.select_box").reachable
    _cube_box_drag(b)
    b.wait_until(lambda: len(b.py(SELECTED)) >= 4, what="a box selection (%r)" % b.py(SELECTED))
    boxed = b.py(SELECTED)
    _choose(b, "builtin.move")
    # Deselect: a drag in empty space, below and left of the cube, clear of the Move gizmo (its
    # arrows reach out right, up and down-right of the cube in this view: a drag beside the cube
    # level with it started on the Y arrow's tip and moved the vertices).
    pts = b.py(VERTS)
    x0 = min(p[0] for p in pts)
    y0 = min(p[1] for p in pts)
    a, c = b.region_point(x0 - 400, y0 - 200), b.region_point(x0 - 250, y0 - 320)
    b.pencil_path([a, ((a[0] + c[0]) / 2.0, (a[1] + c[1]) / 2.0), c], ms=700)
    b.wait_until(lambda: b.py(SELECTED) == [], what="nothing selected (%r)" % b.py(SELECTED))
    # Select again with Move still the tool: a box, as Select Box was chosen.
    _cube_box_drag(b)
    b.wait_until(lambda: b.py(SELECTED) == boxed,
                 what="the same box selection again (%r, the tool %r)" % (b.py(SELECTED), b.py(TOOL)))
    assert b.py(TOOL) == ["builtin.move", "builtin.select_box"], b.py(TOOL)


OBJECT_TOOL = ("_t = bpy.context.workspace.tools.from_space_view3d_mode('OBJECT', create=True)\n"
               "result = [_t.idname, _t.idname_fallback]")


def test_a_select_tool_from_the_hold_menu_is_the_drag_of_move_in_object_mode(b):
    """The select group's hold menu in Object Mode: Select Circle picked from it, then Move; Move's
    drag off its gizmo is Select Circle, and the column's select button shows Select Circle (the
    button and the drag agree).

    From Blender's sources: the manual's tool system page (interface/tool_system.rst, "Fallback
    Tool": "the one at the top of the Toolbar", changed "by holding LMB on the toolbar button";
    a group's tools open by holding LMB on it); space_toolsystem_toolbar.py, Object Mode's list
    (`_defs_view3d_select.select` group: Tweak, Select Box, Select Circle, Select Lasso; Move,
    widget VIEW3D_GGT_xform_gizmo); space_toolsystem_common.py (`_tool_group_active`, written as
    the toolbar draws the group with its tool active; `_activate_by_item` takes the new tool's
    `idname_fallback` from it). Every mode with a select group and gizmo tools (Object, Pose,
    every Edit kind) has this same list and one memory (per toolbar, not per mode)."""
    b.py("bpy.ops.object.mode_set(mode='OBJECT')")
    b.wait_for(ident="builtin.move")
    b.py(GROUP_MEMORY_EMPTY)
    group = b.one(ident=b.py(OBJECT_TOOL)[0])
    b.long_press(group)
    b.tap(b.wait_for(text="Select Circle", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(OBJECT_TOOL)[0] == "builtin.select_circle",
                 what="Select Circle the tool (%r)" % b.py(OBJECT_TOOL))
    b.wait_for(ident="builtin.select_circle")
    move = b.one(ident="builtin.move")
    assert move.reachable, move
    b.tap(move)
    b.wait_until(lambda: b.py(OBJECT_TOOL)[0] == "builtin.move",
                 what="Move the tool (%r)" % b.py(OBJECT_TOOL))
    assert b.py(OBJECT_TOOL) == ["builtin.move", "builtin.select_circle"], b.py(OBJECT_TOOL)
    # The select group's button, not in use now, still shows the tool Move's drag runs.
    time.sleep(0.5)
    shown = b.one(ident="builtin.select_circle")
    assert shown.reachable, shown
    assert not b.find(ident="builtin.select_box"), "the select button went back to Select Box"


def test_loop_cut_by_pencil_adds_a_loop(b):
    """From Blender's sources: the manual's Loop Cut and Slide page (modeling/meshes/editing/
    edge/loopcut_slide.rst), the tool in space_toolsystem_toolbar.py (`builtin.loop_cut`: gizmo
    VIEW3D_GGT_mesh_preselect_edgering), its keymap in blender_default.py
    (km_3d_view_tool_edit_mesh_loop_cut: mesh.loopcut_slide on a press anywhere, the edge
    slide confirmed on release). So a tap on an edge cuts a loop across it, in the middle."""
    _edit(b, select_mode="EDGE")
    _choose(b, "builtin.loop_cut")
    count = "_o = bpy.context.object\n_o.update_from_editmode()\nresult = len(_o.data.vertices)"
    assert b.py(count) == 8
    # The middle of the edge between vertices 4 and 5.
    p4, p5 = _vertex_point(b, 4), _vertex_point(b, 5)
    mid = ((p4[0] + p5[0]) / 2.0, (p4[1] + p5[1]) / 2.0)
    b.pencil_tap(mid)
    time.sleep(0.5)
    b.wait_until(lambda: b.py(count) == 12, what="a loop cut (vertices %r)" % b.py(count))


TOP_FACE = ("_o = bpy.context.object\n"
            "bpy.ops.mesh.select_all(action='DESELECT')\n"
            "import bmesh\n"
            "_bm = bmesh.from_edit_mesh(_o.data)\n"
            "_bm.faces.ensure_lookup_table()\n"
            "_f = max(_bm.faces, key=lambda f: f.calc_center_median().z)\n"
            "_f.select = True\n"
            "_bm.select_flush(True)\n"
            "bmesh.update_edit_mesh(_o.data)\n"
            "bpy.ops.ed.undo_push(message='top face')\n"
            "from bpy_extras.view3d_utils import location_3d_to_region_2d\n"
            "_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
            "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
            "_p = location_3d_to_region_2d(_r, _r.data, _o.matrix_world @ _f.calc_center_median())\n"
            "result = [_r.x + _p.x, _r.y + _p.y]\n")

FACES = "_o = bpy.context.object\n_o.update_from_editmode()\nresult = len(_o.data.polygons)"


def _top_face(b):
    _edit(b, select_mode="FACE")
    return b.region_point(*b.py(TOP_FACE))


def _pencil_drag_from(b, start, dx, dy):
    b.pencil_path([start, (start[0] + dx / 2.0, start[1] + dy / 2.0), (start[0] + dx, start[1] + dy)],
                  ms=700)


def test_extrude_region_by_pencil_adds_faces(b):
    """From Blender's sources: the manual's Extrude Faces page (modeling/meshes/editing/face/
    extrude_faces.rst), the tool in space_toolsystem_toolbar.py (`builtin.extrude_region`: gizmo
    VIEW3D_GGT_xform_extrude), its keymap in blender_default.py
    (km_3d_view_tool_edit_mesh_extrude_region: mesh.extrude_context_move on
    tool_maybe_tweak_event, release_confirm). The gizmo's centre circle extrudes freely and sits
    on the selection, so the drag starts on the selected face's middle."""
    centre = _top_face(b)
    _choose(b, "builtin.extrude_region")
    _pencil_drag_from(b, centre, 0, -90)
    b.wait_until(lambda: b.py(FACES) == 10, what="an extrusion (faces %r)" % b.py(FACES))


def test_inset_faces_by_pencil_adds_faces(b):
    """From Blender's sources: the manual's Inset Faces page (modeling/meshes/editing/face/
    inset_faces.rst: the border thickens as the pointer moves); the tool in
    space_toolsystem_toolbar.py (`builtin.inset_faces`: gizmo VIEW3D_GGT_tool_generic_handle_free,
    radius 75); its keymap in blender_default.py (km_3d_view_tool_edit_mesh_inset_faces:
    mesh.inset on tool_maybe_tweak_event, release_confirm). The handle is a circle of 75 x the UI
    scale pixels around the selection (view3d_gizmo_tool_generic.cc); a drag starting outside it
    is the fallback Select Box. So the drag starts well inside the circle, 60% of its radius out,
    and goes toward the middle (mesh.inset thickens as the pointer comes closer)."""
    _edit(b, select_mode="FACE")
    cx, cy = b.py(TOP_FACE)
    r = 75.0 * b.py("result = bpy.context.preferences.system.ui_scale")
    _choose(b, "builtin.inset_faces")
    start = b.region_point(cx + 0.6 * r, cy)
    end = b.region_point(cx + 0.15 * r, cy)
    b.pencil_path([start, ((start[0] + end[0]) / 2.0, start[1]), end], ms=700)
    b.wait_until(lambda: b.py(FACES) == 10, what="an inset (faces %r)" % b.py(FACES))


# The Bevel tool's handle (`VIEW3D_GGT_tool_generic_handle_normal`, the yellow ball on its line)
# in Blender's window pixels, and the selection's middle: the handle is the middle of the
# selection pushed out along the selection's normal by the gizmo's radius (100 pixels at scale 1;
# `view3d_gizmo_tool_generic.cc`, the Normal orientation's Z). One face selected: its centre and
# its own normal (a whole closed cube's normals average to nearly nothing: no sure place).
BEVEL_HANDLE = ("from bpy_extras.view3d_utils import location_3d_to_region_2d\n"
                "import bmesh\n"
                "_a = next(a for a in bpy.context.screen.areas if a.type == 'VIEW_3D')\n"
                "_r = next(r for r in _a.regions if r.type == 'WINDOW')\n"
                "_o = bpy.context.object\n"
                "_f = [f for f in bmesh.from_edit_mesh(_o.data).faces if f.select][0]\n"
                "_m = _o.matrix_world @ _f.calc_center_median()\n"
                "_n = (_o.matrix_world.to_3x3() @ _f.normal).normalized()\n"
                "_c = location_3d_to_region_2d(_r, _r.data, _m)\n"
                "_d = (location_3d_to_region_2d(_r, _r.data, _m + _n * 0.1) - _c).normalized()\n"
                "_p = _c + _d * 100.0 * bpy.context.preferences.system.ui_scale\n"
                "result = [_r.x + _p.x, _r.y + _p.y, _r.x + _c.x, _r.y + _c.y]\n")


def test_bevel_by_pencil_adds_faces(b):
    """A Pencil drag from the Bevel tool's handle outward bevels.

    From Blender's sources: the manual's Bevel page (modeling/meshes/editing/edge/bevel.rst:
    "move the mouse ... to change it", confirmed with LMB) and the tool system page
    (interface/tool_system.rst, "Fallback Tool": the one at the top of the toolbar);
    `space_toolsystem_toolbar.py` `_defs_edit_mesh.bevel` (idname "builtin.bevel", widget
    "VIEW3D_GGT_tool_generic_handle_normal", keymap ()); `blender_default.py`
    `km_3d_view_tool_edit_mesh_bevel` ("mesh.bevel" on `tool_maybe_tweak_event`,
    release_confirm). The handle's gizmo group carries `WM_GIZMOGROUPTYPE_TOOL_FALLBACK_KEYMAP`
    (`view3d_gizmo_tool_generic.cc`), so a drag that starts OFF the handle goes to the fallback
    tool, Select Box, first (`wm_event_system.cc`, the tool's keymaps); the bevel widens as the
    pointer goes away from the selection's middle (`editmesh_bevel.cc`,
    `edbm_bevel_mouse_set_value`). So the drag starts on the handle (the yellow ball 100 px x
    ui_scale out from the middle along the normal: the gizmo's radius) and goes outward. The
    top face is the selection, as a person bevels: one face, one normal, the handle's place
    sure. (Until 11-30 this test started beside a vertex, off the handle, and took the box
    select for a fault. A quick finger drag orbits the view, as everywhere in Touch's 3D view;
    a finger held on the handle first, then dragged, bevels too.)"""
    _top_face(b)
    _choose(b, "builtin.bevel")
    hx, hy, cx, cy = b.py(BEVEL_HANDLE)
    handle, centre = b.region_point(hx, hy), b.region_point(cx, cy)
    # Outward, 120 points on from the handle (away from the middle).
    away = (handle[0] - centre[0], handle[1] - centre[1])
    length = max((away[0] ** 2 + away[1] ** 2) ** 0.5, 1.0)
    _pencil_drag_from(b, handle, 120.0 * away[0] / length, 120.0 * away[1] / length)
    b.wait_until(lambda: b.py(FACES) > 6, what="a bevel (faces %r)" % b.py(FACES))

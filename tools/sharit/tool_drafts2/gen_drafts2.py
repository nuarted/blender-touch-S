"""Generate the tool_drafts2 Tool tab sets (Properties > Tool) for SHARiT.

  python3 gen_drafts2.py [OUT_DIR]   (default: this file's folder)

Sources (Blender 5.3, `scripts/startup/bl_ui/`): space_toolsystem_toolbar.py (tsys),
space_toolsystem_common.py (tcommon), space_view3d_toolbar.py (toolbar), properties_workspace.py,
properties_paint_common.py. Shared row groups (select, cursor, transform, annotate, Drag, add
primitives, Workspace) are copied from tool_drafts/properties_tool_edit_mesh.json so the sets read
the same. Change this file, not the JSON. See NOTES.md for what is left out.
"""
import json
import os
import sys


def when_tool(ids):
    ids = list(ids)
    if len(ids) == 1:
        return "tool == '%s'" % ids[0]
    return "tool in {%s}" % ", ".join("'%s'" % i for i in ids)


def gated(rows, cond):
    """Each row gets `cond` and-ed in front of its own `when`."""
    out = []
    for r in rows:
        r = dict(r)
        r["when"] = cond if "when" not in r else "%s and %s" % (cond, r["when"])
        out.append(r)
    return out


HEADER = [{"label": "@tool", "tool_icon": True}, {"separator": True}]

# ---- Select tools (tsys.py _defs_view3d_select) ----
SELECT = [
    {"prop": "tool_op:VIEW3D_OT_select_box.mode", "text": "-", "expand": True, "when": "tool == 'builtin.select_box'"},
    {"prop": "tool_op:VIEW3D_OT_select_circle.mode", "text": "-", "expand": True, "when": "tool == 'builtin.select_circle'"},
    {"prop": "tool_op:VIEW3D_OT_select_circle.radius", "when": "tool == 'builtin.select_circle'"},
    {"prop": "tool_op:VIEW3D_OT_select_lasso.mode", "text": "-", "expand": True, "when": "tool == 'builtin.select_lasso'"},
]

# ---- Cursor (tsys.py _defs_view3d_generic.cursor) ----
CURSOR = [
    {"prop": "tool_op:VIEW3D_OT_cursor3d.use_depth", "when": "tool == 'builtin.cursor'"},
    {"prop": "tool_op:VIEW3D_OT_cursor3d.orientation", "when": "tool == 'builtin.cursor'"},
]


def transform(scale_ids=("builtin.scale", "builtin.scale_cage"), shear=False, sculpt=False):
    """tsys.py _defs_transform: Move / Rotate / Scale / Scale Cage / Transform (+ Shear: slot 2).
    In Sculpt Mode, Move / Rotate / Scale / Transform draw `sculpt.transform_mode` first
    (`draw_transform_sculpt_tool_settings`)."""
    rows = [
        {"label": "Gizmos:", "when": "tool == 'builtin.transform'"},
        {"prop": "tool_gizmo:VIEW3D_GGT_xform_gizmo.drag_action", "when": "tool == 'builtin.transform' and workspace_tool_type != 'FALLBACK'"},
    ]
    if sculpt:
        rows.append({"prop": "sculpt.transform_mode", "when": when_tool(["builtin.move", "builtin.rotate", "builtin.scale", "builtin.transform"])})
    rows.append({"prop": "scene.transform_orientation_slots[1].type", "when": when_tool(["builtin.move", "builtin.transform"])})
    rows.append({"prop": "scene.transform_orientation_slots[2].type", "when": when_tool(["builtin.rotate", "builtin.shear"] if shear else ["builtin.rotate"])})
    rows.append({"prop": "scene.transform_orientation_slots[3].type", "when": when_tool(scale_ids)})
    return rows


# ---- Annotate (tsys.py _defs_annotate.draw_settings_common, 3D View branch) ----
ANN = "tool in {'builtin.annotate', 'builtin.annotate_line', 'builtin.annotate_polygon'}"
ANNOTATE = [
    {"prop": "scene.annotation.layers.active_note", "text": "Annotation", "when": ANN + " and scene.annotation"},
    {"prop": "annotation_stroke_placement_view3d", "text": "Placement", "when": ANN},
    {"prop": "use_annotation_stroke_endpoints", "when": ANN + " and annotation_stroke_placement_view3d == 'SURFACE'"},
    {"prop": "use_annotation_project_only_selected", "when": ANN + " and annotation_stroke_placement_view3d == 'SURFACE'"},
    {"prop": "tool_op:GPENCIL_OT_annotate.arrowstyle_start", "text": "Style Start", "when": "tool == 'builtin.annotate_line'"},
    {"prop": "tool_op:GPENCIL_OT_annotate.arrowstyle_end", "text": "End", "when": "tool == 'builtin.annotate_line'"},
    {"prop": "tool_op:GPENCIL_OT_annotate.use_stabilizer", "text": "Stabilize Stroke", "when": "tool == 'builtin.annotate'"},
    {"prop": "tool_op:GPENCIL_OT_annotate.stabilizer_radius", "text": "Radius", "slider": True, "when": "tool == 'builtin.annotate'", "active": "tool_op:GPENCIL_OT_annotate.use_stabilizer"},
    {"prop": "tool_op:GPENCIL_OT_annotate.stabilizer_factor", "text": "Factor", "slider": True, "when": "tool == 'builtin.annotate'", "active": "tool_op:GPENCIL_OT_annotate.use_stabilizer"},
    {"prop": "preferences.edit.grease_pencil_eraser_radius", "text": "Radius", "when": "tool == 'builtin.annotate_eraser'"},
]

# ---- Drag (tcommon.py:845-865, TOPBAR_PT_tool_fallback; 3D View select group) ----
DG = "tool_fallback and tool != tool_fallback"
DRAG = [
    {"prop": "workspace_tool_type", "text": "-", "expand": True, "heading": "Drag", "when": DG},
    {"operator": "wm.tool_set_by_id", "text": "Tweak", "props": {"name": "builtin.select", "as_fallback": True, "space_type": "VIEW_3D"}, "when": DG},
    {"operator": "wm.tool_set_by_id", "text": "Select Box", "props": {"name": "builtin.select_box", "as_fallback": True, "space_type": "VIEW_3D"}, "when": DG},
    {"operator": "wm.tool_set_by_id", "text": "Select Circle", "props": {"name": "builtin.select_circle", "as_fallback": True, "space_type": "VIEW_3D"}, "when": DG},
    {"operator": "wm.tool_set_by_id", "text": "Select Lasso", "props": {"name": "builtin.select_lasso", "as_fallback": True, "space_type": "VIEW_3D"}, "when": DG},
    {"separator": True, "when": DG + " and workspace_tool_type == 'FALLBACK' and tool_fallback in {'builtin.select_box', 'builtin.select_circle', 'builtin.select_lasso'}"},
    {"prop": "tool_op:VIEW3D_OT_select_box.mode", "text": "-", "expand": True, "when": DG + " and workspace_tool_type == 'FALLBACK' and tool_fallback == 'builtin.select_box'"},
    {"prop": "tool_op:VIEW3D_OT_select_circle.mode", "text": "-", "expand": True, "when": DG + " and workspace_tool_type == 'FALLBACK' and tool_fallback == 'builtin.select_circle'"},
    {"prop": "tool_op:VIEW3D_OT_select_circle.radius", "when": DG + " and workspace_tool_type == 'FALLBACK' and tool_fallback == 'builtin.select_circle'"},
    {"prop": "tool_op:VIEW3D_OT_select_lasso.mode", "text": "-", "expand": True, "when": DG + " and workspace_tool_type == 'FALLBACK' and tool_fallback == 'builtin.select_lasso'"},
]

# ---- Add primitives (tsys.py _defs_view3d_add; Sculpt Mode has them too) ----
ADD_IDS = ["builtin.primitive_cube_add", "builtin.primitive_cone_add", "builtin.primitive_cylinder_add",
           "builtin.primitive_uv_sphere_add", "builtin.primitive_quad_sphere_add", "builtin.primitive_ico_sphere_add"]
ADD = gated([
    {"prop": "plane_depth", "text": "Depth"},
    {"prop": "plane_orientation", "text": "Orientation"},
    {"prop": "snap_elements_tool"},
    {"prop": "plane_axis", "expand": True},
    {"prop": "plane_axis_auto"},
    {"label": "Base"},
    {"prop": "tool_op:VIEW3D_OT_interactive_add.plane_origin_base", "expand": True},
    {"prop": "tool_op:VIEW3D_OT_interactive_add.plane_aspect_base", "expand": True},
    {"label": "Height"},
    {"prop": "tool_op:VIEW3D_OT_interactive_add.plane_origin_depth", "expand": True},
    {"prop": "tool_op:VIEW3D_OT_interactive_add.plane_aspect_depth", "expand": True},
], when_tool(ADD_IDS)) + [
    {"prop": "tool_op:MESH_OT_primitive_cone_add.vertices", "when": "tool == 'builtin.primitive_cone_add'"},
    {"prop": "tool_op:MESH_OT_primitive_cone_add.end_fill_type", "when": "tool == 'builtin.primitive_cone_add'"},
    {"prop": "tool_op:MESH_OT_primitive_cylinder_add.vertices", "when": "tool == 'builtin.primitive_cylinder_add'"},
    {"prop": "tool_op:MESH_OT_primitive_cylinder_add.end_fill_type", "when": "tool == 'builtin.primitive_cylinder_add'"},
    {"prop": "tool_op:MESH_OT_primitive_uv_sphere_add.segments", "when": "tool == 'builtin.primitive_uv_sphere_add'"},
    {"prop": "tool_op:MESH_OT_primitive_uv_sphere_add.ring_count", "when": "tool == 'builtin.primitive_uv_sphere_add'"},
    {"prop": "tool_op:MESH_OT_primitive_quad_sphere_add.segments", "when": "tool == 'builtin.primitive_quad_sphere_add'"},
    {"prop": "tool_op:MESH_OT_primitive_quad_sphere_add.method", "when": "tool == 'builtin.primitive_quad_sphere_add'"},
    {"prop": "tool_op:MESH_OT_primitive_ico_sphere_add.subdivisions", "when": "tool == 'builtin.primitive_ico_sphere_add'"},
]

# ---- Workspace (properties_workspace.py; verbatim from the existing sets) ----
WORKSPACE = {
    "id": "WORKSPACE_PT_main", "title": "Workspace", "closed": True, "data": "workspace",
    "rows": [
        {"prop": "use_pin_scene"},
        {"prop": "object_mode", "text": "Mode"},
        {"prop": "sequencer_scene"},
        {"prop": "use_scene_time_sync"},
    ],
    "children": [
        {"id": "WORKSPACE_PT_addons", "title": "Filter Add-ons", "closed": False, "header_prop": "use_filter_by_owner", "rows": []},
        {"id": "WORKSPACE_PT_custom_props", "title": "Custom Properties", "closed": True, "when": "workspace",
         "rows": [
             {"operator": "wm.properties_add", "text": "New", "icon": "ADD", "props": {"data_path": "workspace"}},
             {"auto": "custom"},
         ]},
    ],
}


def active_tool(rows, data="scene.tool_settings"):
    return {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
            "hide_header": True, "data": data, "rows": HEADER + rows}


def doc(sections):
    return {"root": "object", "sections": sections}


# =====================================================================================
# 1-5, 6: the edit modes with the default tools
# =====================================================================================

def edit_default(extra_rows=(), shear=True, drag=True):
    rows = SELECT + CURSOR + transform(shear=shear) + list(extra_rows) + ANNOTATE
    if drag:
        rows += DRAG
    return doc([active_tool(rows), WORKSPACE])


# Legacy Curve edit (tsys.py _defs_edit_curve + curve_draw_settings)
CPS = "curve_paint_settings"
CURVE_DRAW = gated([
    {"prop": CPS + ".curve_type"},
    {"separator": True},
    {"prop": CPS + ".fit_method", "when": CPS + ".curve_type == 'BEZIER'"},
    {"prop": CPS + ".error_threshold", "when": CPS + ".curve_type == 'BEZIER'"},
    {"prop": CPS + ".corner_angle", "text": "Detect Corners", "leading": CPS + ".use_corners_detect", "when": CPS + ".curve_type == 'BEZIER'"},
    {"separator": True, "when": CPS + ".curve_type == 'BEZIER'"},
    {"prop": CPS + ".radius_taper_start", "text": "Taper Start", "slider": True},
    {"prop": CPS + ".radius_taper_end", "text": "End", "slider": True},
    {"prop": CPS + ".radius_min", "text": "Radius Min"},
    {"prop": CPS + ".radius_max", "text": "Max"},
    {"prop": CPS + ".use_pressure_radius"},
    {"separator": True},
    {"prop": CPS + ".depth_mode", "expand": True},
    {"prop": CPS + ".use_project_only_selected", "when": CPS + ".depth_mode == 'SURFACE'"},
    {"prop": CPS + ".surface_offset", "when": CPS + ".depth_mode == 'SURFACE'"},
    {"prop": CPS + ".use_offset_absolute", "when": CPS + ".depth_mode == 'SURFACE'"},
    {"prop": CPS + ".use_stroke_endpoints", "when": CPS + ".depth_mode == 'SURFACE'"},
    {"prop": CPS + ".surface_plane", "when": CPS + ".depth_mode == 'SURFACE' and " + CPS + ".use_stroke_endpoints"},
    # (tsys.py:1308: the legacy Draw tool reads `curves.draw`'s stored properties too.)
    {"prop": "tool_op:CURVES_OT_draw.is_curve_2d", "text": "Curve 2D"},
    {"prop": "tool_op:CURVES_OT_draw.bezier_as_nurbs", "text": "As NURBS"},
], "tool == 'builtin.draw'")

CURVE_TOOLS = CURVE_DRAW + [
    {"prop": "tool_op:CURVE_OT_pen.close_spline", "when": "tool == 'builtin.pen'"},
    {"prop": "tool_op:CURVE_OT_pen.extrude_handle", "when": "tool == 'builtin.pen'"},
    {"prop": "tool_gizmo:VIEW3D_GGT_xform_extrude.axis_type", "expand": True, "when": "tool == 'builtin.extrude'"},
    {"prop": "tool_op:TRANSFORM_OT_vertex_random.uniform", "when": "tool == 'builtin.randomize'"},
    {"prop": "tool_op:TRANSFORM_OT_vertex_random.normal", "when": "tool == 'builtin.randomize'"},
    {"prop": "tool_op:TRANSFORM_OT_vertex_random.seed", "when": "tool == 'builtin.randomize'"},
]

# Text edit: Select Text (no settings), Cursor, annotate, Measure; no `builtin.select` group, so no
# fallback tool and no Drag row (tcommon.py:846).
TEXT = doc([active_tool(CURSOR + ANNOTATE), WORKSPACE])

# Point Cloud edit: the default tools without Shear.
POINTCLOUD = edit_default(shear=False)

# =====================================================================================
# 7: Particle Edit
# =====================================================================================

PE = "scene.tool_settings.particle_edit"
P_BRUSHES = ["builtin_brush.Comb", "builtin_brush.Smooth", "builtin_brush.Add", "builtin_brush.Length",
             "builtin_brush.Puff", "builtin_brush.Cut", "builtin_brush.Weight"]
P_USE = when_tool(P_BRUSHES)
# In a section whose data is ParticleEdit, a bare `tool` is still the condition name (the active
# tool's idname: RnaResolver::resolve checks it before any property), so ParticleEdit.tool is
# written with its full path, PET.
PET = PE + ".tool"
PARTICLE_TOOL = {
    # toolbar.py:247 VIEW3D_PT_tools_particlemode: poll `settings.brush and particle_edit_object`;
    # the body only while the active tool uses brushes (P_USE), by `settings.tool`.
    "id": "VIEW3D_PT_tools_particlemode", "title": "Particle Tool", "closed": False, "data": PE,
    "when": PE + ".brush and object",
    "rows": gated([
        {"prop": "brush.size", "slider": True},
        {"prop": "brush.count", "when": PET + " == 'ADD'"},
        {"prop": "use_default_interpolate", "when": PET + " == 'ADD'"},
        {"prop": "brush.steps", "slider": True, "when": PET + " == 'ADD'"},
        {"prop": "default_key_count", "slider": True, "when": PET + " == 'ADD'"},
        {"prop": "brush.strength", "slider": True, "when": PET + " != 'ADD'"},
        {"prop": "brush.length_mode", "expand": True, "when": PET + " == 'LENGTH'"},
        {"prop": "brush.puff_mode", "expand": True, "when": PET + " == 'PUFF'"},
        {"prop": "brush.use_puff_volume", "when": PET + " == 'PUFF'"},
        {"prop": "emitter_distance", "text": "Deflect Emitter", "leading": "use_emitter_deflect", "when": PET + " == 'COMB'"},
    ], P_USE),
}

PARTICLE_OPTIONS = {
    "id": "VIEW3D_PT_tools_particlemode_options", "title": "Options", "closed": True, "data": PE,
    "rows": [
        {"prop": "type", "text": "Editing Type"},
        {"list": "object.particle_systems", "text": "-", "active": "object.particle_systems.active_index", "rows": 2,
         "when": "type == 'PARTICLES' and object.particle_systems[1]"},
        {"list": "object.particle_systems.active.point_cache.point_caches", "text": "-",
         "active": "object.particle_systems.active.point_cache.point_caches.active_index", "rows": 2,
         "when": "type == 'PARTICLES' and object.particle_systems and object.particle_systems.active.point_cache.point_caches[1]"},
        {"label": "Point cache must be baked", "when": "not is_editable"},
        {"label": "in memory to enable editing!", "when": "not is_editable"},
        {"prop": "use_auto_velocity", "text": "Auto-Velocity", "when": "not is_hair", "active": "is_editable"},
        {"separator": True, "when": "not is_hair"},
        {"prop": "object.data.use_mirror_x", "heading": "Mirror", "active": "is_editable"},
        {"prop": "object.data.use_mirror_topology", "when": PET + " == 'ADD'", "active": "is_editable"},
        {"separator": True},
        {"prop": "use_preserve_length", "text": "Strand Lengths", "heading": "Preserve", "active": "is_editable"},
        {"prop": "use_preserve_root", "text": "Root Positions", "active": "is_editable"},
    ],
    "children": [
        {"id": "VIEW3D_PT_tools_particlemode_options_shapecut", "title": "Cut Particles to Shape", "closed": True,
         "rows": [
             {"prop": "shape_object"},
             {"operator": "particle.shape_cut", "text": "Cut"},
         ]},
        {"id": "VIEW3D_PT_tools_particlemode_options_display", "title": "Viewport Display", "closed": False,
         "rows": [
             {"prop": "display_step", "text": "Path Steps", "active": "is_editable"},
             {"prop": "show_particles", "text": "Children", "when": "is_hair", "active": "is_editable"},
             {"prop": "show_particles", "text": "Particles", "when": "not is_hair and type == 'PARTICLES'", "active": "is_editable"},
             {"prop": "fade_frames", "text": "Fade Time", "slider": True, "leading": "use_fade_time", "when": "not is_hair"},
         ]},
    ],
}


def particle_doc():
    return doc([active_tool(SELECT + CURSOR + DRAG), PARTICLE_TOOL, PARTICLE_OPTIONS, WORKSPACE])


# =====================================================================================
# 8: Sculpt / mesh paint, the non-brush tools
# =====================================================================================

def lasso_stroke(op, tool):
    w = "tool == '%s'" % tool
    a = "tool_op:%s.use_smooth_stroke" % op
    return [
        {"prop": "tool_op:%s.use_smooth_stroke" % op, "when": w},
        {"prop": "tool_op:%s.smooth_stroke_radius" % op, "text": "Radius", "slider": True, "when": w, "active": a},
        {"prop": "tool_op:%s.smooth_stroke_factor" % op, "text": "Factor", "slider": True, "when": w, "active": a},
    ]


def op_rows(op, tool, props):
    w = "tool == '%s'" % tool
    return [{"prop": "tool_op:%s.%s" % (op, p), "when": w} for p in props]


TRIM5 = ["trim_solver", "trim_mode", "trim_orientation", "trim_extrude_mode", "use_cursor_depth"]
MF = "tool_op:SCULPT_OT_mesh_filter"
CF = "tool_op:SCULPT_OT_color_filter"
SCULPT_TOOLS = (
    op_rows("PAINT_OT_mask_box_gesture", "builtin.box_mask", ["use_front_faces_only"])
    + op_rows("PAINT_OT_mask_lasso_gesture", "builtin.lasso_mask", ["use_front_faces_only"])
    + lasso_stroke("PAINT_OT_mask_lasso_gesture", "builtin.lasso_mask")
    + op_rows("PAINT_OT_mask_line_gesture", "builtin.line_mask", ["use_front_faces_only", "use_limit_to_segment"])
    + op_rows("PAINT_OT_mask_polyline_gesture", "builtin.polyline_mask", ["use_front_faces_only"])
    + op_rows("PAINT_OT_hide_show", "builtin.box_hide", ["area"])
    + op_rows("PAINT_OT_hide_show_lasso_gesture", "builtin.lasso_hide", ["area"])
    + lasso_stroke("PAINT_OT_hide_show_lasso_gesture", "builtin.lasso_hide")
    + op_rows("PAINT_OT_hide_show_line_gesture", "builtin.line_hide", ["use_limit_to_segment"])
    + op_rows("PAINT_OT_hide_show_polyline_gesture", "builtin.polyline_hide", ["area"])
    + op_rows("SCULPT_OT_face_set_box_gesture", "builtin.box_face_set", ["use_front_faces_only"])
    + op_rows("SCULPT_OT_face_set_lasso_gesture", "builtin.lasso_face_set", ["use_front_faces_only"])
    + lasso_stroke("SCULPT_OT_face_set_lasso_gesture", "builtin.lasso_face_set")
    + op_rows("SCULPT_OT_face_set_line_gesture", "builtin.line_face_set", ["use_front_faces_only", "use_limit_to_segment"])
    + op_rows("SCULPT_OT_face_set_polyline_gesture", "builtin.polyline_face_set", ["use_front_faces_only"])
    + op_rows("SCULPT_OT_trim_box_gesture", "builtin.box_trim", TRIM5)
    + op_rows("SCULPT_OT_trim_lasso_gesture", "builtin.lasso_trim", TRIM5)
    + lasso_stroke("SCULPT_OT_trim_lasso_gesture", "builtin.lasso_trim")
    + op_rows("SCULPT_OT_trim_line_gesture", "builtin.line_trim",
              ["trim_solver", "trim_orientation", "trim_extrude_mode", "use_cursor_depth", "use_limit_to_segment"])
    + op_rows("SCULPT_OT_trim_polyline_gesture", "builtin.polyline_trim", TRIM5)
    + op_rows("SCULPT_OT_project_line_gesture", "builtin.line_project", ["use_limit_to_segment"])
    + [
        {"prop": MF + ".type", "when": "tool == 'builtin.mesh_filter'"},
        {"prop": MF + ".strength", "when": "tool == 'builtin.mesh_filter'"},
        {"prop": MF + ".deform_axis", "expand": True, "when": "tool == 'builtin.mesh_filter'"},
        {"prop": MF + ".orientation", "when": "tool == 'builtin.mesh_filter'"},
        {"prop": MF + ".surface_smooth_shape_preservation", "when": "tool == 'builtin.mesh_filter' and " + MF + ".type == 'SURFACE_SMOOTH'"},
        {"prop": MF + ".surface_smooth_current_vertex", "when": "tool == 'builtin.mesh_filter' and " + MF + ".type == 'SURFACE_SMOOTH'"},
        {"prop": MF + ".sharpen_smooth_ratio", "when": "tool == 'builtin.mesh_filter' and " + MF + ".type == 'SHARPEN'"},
        {"prop": MF + ".sharpen_intensify_detail_strength", "when": "tool == 'builtin.mesh_filter' and " + MF + ".type == 'SHARPEN'"},
        {"prop": MF + ".sharpen_curvature_smooth_iterations", "when": "tool == 'builtin.mesh_filter' and " + MF + ".type == 'SHARPEN'"},
    ]
    + [
        {"prop": "tool_op:SCULPT_OT_cloth_filter.type", "when": "tool == 'builtin.cloth_filter'"},
        {"prop": "tool_op:SCULPT_OT_cloth_filter.strength", "when": "tool == 'builtin.cloth_filter'"},
        {"prop": "tool_op:SCULPT_OT_cloth_filter.force_axis", "expand": True, "when": "tool == 'builtin.cloth_filter'"},
    ]
    + op_rows("SCULPT_OT_cloth_filter", "builtin.cloth_filter",
              ["orientation", "cloth_mass", "cloth_damping", "use_face_sets", "use_collisions"])
    + [
        {"prop": CF + ".type", "when": "tool == 'builtin.color_filter'"},
        {"prop": "sculpt.unified_paint_settings.color", "text": "-", "when": "tool == 'builtin.color_filter' and " + CF + ".type == 'FILL' and sculpt"},
        {"prop": "sculpt.unified_paint_settings.secondary_color", "text": "-", "when": "tool == 'builtin.color_filter' and " + CF + ".type == 'FILL' and sculpt"},
        {"operator": "paint.brush_colors_flip", "icon": "FILE_REFRESH", "when": "tool == 'builtin.color_filter' and " + CF + ".type == 'FILL' and sculpt"},
        {"prop": CF + ".strength", "when": "tool == 'builtin.color_filter'"},
    ]
    + op_rows("SCULPT_OT_face_set_edit", "builtin.face_set_edit", ["mode", "modify_hidden"])
    + op_rows("SCULPT_OT_mask_by_color", "builtin.mask_by_color", ["threshold", "contiguous", "invert", "preserve_previous_mask"])
)

SC = "scene.tool_settings.sculpt"
SCULPT_SECTIONS = [
    # toolbar.py:914 (poll: sculpt_object, sculpt settings, paint settings)
    {"id": "VIEW3D_PT_sculpt_dyntopo", "title": "Dyntopo", "closed": True, "data": SC,
     "when": "object.mode == 'SCULPT' and " + SC, "header_prop": "object.use_dynamic_topology_sculpting",
     "header_operator": "sculpt.dynamic_topology_toggle",
     "rows": [
         {"prop": "constant_detail_resolution", "when": "detail_type_method in {'CONSTANT', 'MANUAL'}", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"operator": "sculpt.sample_detail_size", "icon": "EYEDROPPER", "props": {"mode": "DYNTOPO"}, "when": "detail_type_method in {'CONSTANT', 'MANUAL'}", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"prop": "detail_percent", "when": "detail_type_method == 'BRUSH'", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"prop": "detail_size", "when": "detail_type_method not in {'CONSTANT', 'MANUAL', 'BRUSH'}", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"prop": "detail_refine_method", "text": "Refine Method", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"prop": "detail_type_method", "text": "Detailing", "active": "object.use_dynamic_topology_sculpting and ((brush and brush.sculpt_capabilities.has_dyntopo) or detail_type_method == 'MANUAL')"},
         {"operator": "sculpt.detail_flood_fill", "when": "detail_type_method in {'CONSTANT', 'MANUAL'}", "active": "object.use_dynamic_topology_sculpting"},
     ]},
    # toolbar.py:966
    {"id": "VIEW3D_PT_sculpt_voxel_remesh", "title": "Remesh", "closed": True, "data": "object.data",
     "when": "object.mode == 'SCULPT' and " + SC,
     "rows": [
         {"prop": "remesh_voxel_size"},
         {"operator": "sculpt.sample_detail_size", "icon": "EYEDROPPER", "props": {"mode": "VOXEL"}},
         {"prop": "remesh_voxel_adaptivity"},
         {"prop": "use_remesh_fix_poles"},
         {"prop": "use_remesh_preserve_volume", "text": "Volume", "heading": "Preserve"},
         {"prop": "use_remesh_preserve_attributes", "text": "Attributes"},
         {"operator": "object.voxel_remesh", "text": "Remesh"},
     ]},
    # toolbar.py:1050
    {"id": "VIEW3D_PT_sculpt_symmetry", "title": "Symmetry", "closed": True, "data": SC,
     "when": "object.mode == 'SCULPT' and " + SC,
     "rows": [
         {"prop": "object.data.use_mirror_x", "with": ["object.data.use_mirror_y", "object.data.use_mirror_z"], "labels": ["X", "Y", "Z"], "text": "Mirror"},
         {"prop": "lock_x", "with": ["lock_y", "lock_z"], "labels": ["X", "Y", "Z"], "text": "Lock"},
         {"prop": "tile_x", "with": ["tile_y", "tile_z"], "labels": ["X", "Y", "Z"], "text": "Tiling"},
         {"prop": "use_symmetry_feather", "text": "Feather"},
         {"prop": "object.data.radial_symmetry", "text": "Radial"},
         {"prop": "tile_offset", "text": "Tile Offset"},
         {"separator": True},
         {"label": "Symmetrize"},
         {"prop": "symmetrize_direction"},
         {"operator": "sculpt.symmetrize"},
     ]},
    # toolbar.py:997, 1026
    {"id": "VIEW3D_PT_sculpt_options", "title": "Options", "closed": True, "data": SC,
     "when": "object.mode == 'SCULPT' and " + SC,
     "rows": [
         {"prop": "scene.tool_settings.use_transform_data_pivot", "text": "Pivot", "heading": "Transform Only"},
         {"separator": True},
         {"prop": "show_low_resolution", "heading": "Display"},
         {"prop": "use_sculpt_delay_updates"},
         {"prop": "use_deform_only"},
     ],
     "children": [
         {"id": "VIEW3D_PT_sculpt_options_gravity", "title": "Gravity", "closed": False,
          "when": "object.mode == 'SCULPT' and " + SC + " and " + SC + ".brush",
          "rows": [
              {"prop": "gravity", "text": "Factor", "slider": True, "active": "brush.sculpt_capabilities.has_gravity"},
              {"prop": "gravity_object", "active": "brush.sculpt_capabilities.has_gravity"},
          ]},
     ]},
]

SCULPT_DOC = doc([active_tool(SCULPT_TOOLS + transform(scale_ids=("builtin.scale",), sculpt=True) + ADD + ANNOTATE)]
                 + SCULPT_SECTIONS + [WORKSPACE])

# Vertex Paint: non-brush tools = the select group (with a paint mask) and annotate.
VERTEX_DOC = doc([
    active_tool(SELECT + ANNOTATE + DRAG),
    # toolbar.py:1229 (Options, toolbar.py:1213, polls False)
    {"id": "VIEW3D_PT_tools_vertexpaint_symmetry", "title": "Symmetry", "closed": True,
     "rows": [
         {"prop": "use_mesh_mirror_x", "with": ["use_mesh_mirror_y", "use_mesh_mirror_z"], "labels": ["X", "Y", "Z"], "text": "Mirror"},
         {"prop": "data.radial_symmetry", "text": "Radial"},
     ]},
    WORKSPACE,
])

# Weight Paint: Gradient, Sample Weight, Sample Vertex Group, (with an armature in Pose Mode)
# Cursor and the transform tools, the select group, annotate.
WP = "weight_paint"
GR = "tool == 'builtin.gradient'"
WEIGHT_TOOLS = [
    {"prop": WP + ".brush.weight", "slider": True, "when": GR + " and " + WP + ".brush and not " + WP + ".brush.use_unified_weight"},
    {"prop": WP + ".unified_paint_settings.weight", "slider": True, "when": GR + " and " + WP + ".brush and " + WP + ".brush.use_unified_weight"},
    {"prop": WP + ".brush.strength", "when": GR + " and " + WP + ".brush and not " + WP + ".brush.use_unified_strength"},
    {"prop": WP + ".unified_paint_settings.strength", "when": GR + " and " + WP + ".brush and " + WP + ".brush.use_unified_strength"},
    {"prop": "tool_op:PAINT_OT_weight_gradient.type", "expand": True, "when": GR},
    # The "Falloff" popover (VIEW3D_PT_tools_weight_gradient, toolbar.py:816; poll: a brush),
    # its content inline.
    {"prop": WP + ".brush.curve_distance_falloff_preset", "text": "Falloff", "expand": True, "when": GR + " and " + WP + ".brush"},
    {"curve": WP + ".brush.curve_distance_falloff", "when": GR + " and " + WP + ".brush and " + WP + ".brush.curve_distance_falloff_preset == 'CUSTOM'"},
]
WEIGHT_DOC = doc([
    active_tool(WEIGHT_TOOLS + CURSOR + transform() + SELECT + ANNOTATE + DRAG),
    # toolbar.py:1144
    {"id": "VIEW3D_PT_tools_weightpaint_symmetry", "title": "Symmetry", "closed": True,
     "rows": [
         {"prop": "data.use_mirror_vertex_groups"},
         {"prop": "use_mesh_mirror_x", "with": ["use_mesh_mirror_y", "use_mesh_mirror_z"], "labels": ["X", "Y", "Z"], "text": "Mirror"},
         {"prop": "data.radial_symmetry", "text": "Radial", "active": "not data.use_mirror_vertex_groups"},
         {"prop": "data.use_mirror_topology", "active": "data.use_mirror_vertex_groups"},
     ]},
    # toolbar.py:1187 (no poll)
    {"id": "VIEW3D_PT_tools_weightpaint_options", "title": "Options", "closed": True, "data": "scene.tool_settings",
     "rows": [
         {"prop": "use_auto_normalize", "text": "Auto Normalize"},
         {"prop": "use_lock_relative", "text": "Lock-Relative"},
         {"prop": "use_multipaint", "text": "Multi-Paint"},
         {"prop": "weight_paint.use_group_restrict"},
     ]},
    WORKSPACE,
])

# Texture Paint: non-brush tools = the select group (with a face mask) and annotate.
IP = "scene.tool_settings.image_paint"
EXP = "preferences.experimental.use_3d_texture_paint and %s.brush and %s.brush.image_brush_type in {'DRAW', 'MASK'}" % (IP, IP)
TEXTURE_DOC = doc([
    active_tool(SELECT + ANNOTATE + DRAG),
    # toolbar.py:1293 (`show_experimental_texture_paint`, properties_paint_common.py:214)
    {"id": "VIEW3D_PT_tools_imagepaint_symmetry", "title": "Symmetry", "closed": True,
     "rows": [
         {"prop": "data.use_mirror_x", "with": ["data.use_mirror_y", "data.use_mirror_z"], "labels": ["X", "Y", "Z"], "text": "Mirror"},
         {"prop": IP + ".tile_x", "with": [IP + ".tile_y", IP + ".tile_z"], "labels": ["X", "Y", "Z"], "text": "Tiling", "when": EXP},
         {"prop": IP + ".use_symmetry_feather", "text": "Feather", "when": EXP},
         {"prop": "data.radial_symmetry", "text": "Radial", "when": EXP},
         {"prop": IP + ".tile_offset", "text": "Tile Offset", "when": EXP},
     ]},
    # toolbar.py:1339 (poll: a brush), 1268
    {"id": "VIEW3D_PT_tools_imagepaint_options", "title": "Options", "closed": True, "data": IP,
     "when": IP + ".brush",
     "rows": [
         {"prop": "dither", "slider": True, "when": EXP, "active": "False"},
         {"prop": "seam_bleed", "when": "not (" + EXP + ")"},
         {"prop": "dither", "slider": True, "when": "not (" + EXP + ")"},
         {"prop": "use_occlude", "when": "not (" + EXP + ")"},
         {"prop": "use_backface_culling", "text": "Backface Culling", "when": "not (" + EXP + ")"},
     ],
     "children": [
         {"id": "VIEW3D_PT_tools_imagepaint_options_external", "title": "External", "closed": True,
          "rows": [
              {"prop": "screen_grab_size", "text": "Image Size"},
              {"separator": True},
              {"operator": "image.project_edit", "text": "Quick Edit..."},
              {"operator": "image.project_apply", "text": "Apply"},
              {"operator": "paint.project_image", "text": "Apply Camera Image"},
          ]},
     ]},
    WORKSPACE,
])


# The active annotation layer (`gpl = context.active_annotation_layer`, tsys.py:188): Blender's
# own Python finds it (`py:` data; AnnotationLayer has a path, `layers["Note"]`). Its colour row
# and the layer pull-down (the TOPBAR_PT_annotation_layers popover's stand-in) show only with an
# active layer, as in Blender. The rows after it go into a header-less child of their own, so
# Blender's order holds (as tool_drafts/gen_curves_gp.py does).
ANNOTATION_NOTE = "scene.annotation.layers.active_note"


def split_annotation(sec):
    rows = sec.get("rows", [])
    at = [i for i, r in enumerate(rows) if r.get("prop") == ANNOTATION_NOTE]
    if not at:
        for c in sec.get("children", []):
            split_annotation(c)
        return
    i = at[0]
    gate = rows[i]["when"]
    if gate.endswith(" and scene.annotation"):
        gate = gate[:-len(" and scene.annotation")]
    layer = {"id": sec["id"] + "_annotation", "title": "", "hide_header": True,
             "data": "py:C.active_annotation_layer", "data_type": "AnnotationLayer",
             "from": "space_toolsystem_toolbar.py:188", "when": gate,
             "rows": [{"prop": "color", "text": "Annotation"},
                      {"prop": ANNOTATION_NOTE, "text": "-"}]}
    rest = {"id": sec["id"] + "_rest", "title": "", "hide_header": True, "rows": rows[i + 1:]}
    sec["rows"] = rows[:i]
    sec["children"] = [layer, rest] + sec.get("children", [])


def write(out_dir, name, d):
    path = os.path.join(out_dir, name + ".json")
    with open(path, "w") as f:
        json.dump(d, f, indent=2)
        f.write("\n")
    return path


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
    sets = {
        "properties_tool_edit_curve": edit_default(CURVE_TOOLS),
        "properties_tool_edit_surface": edit_default(),
        "properties_tool_edit_text": TEXT,
        "properties_tool_edit_metaball": edit_default(),
        "properties_tool_edit_lattice": edit_default(),
        "properties_tool_edit_pointcloud": POINTCLOUD,
        "properties_tool_particle": particle_doc(),
        "properties_tool_sculpt_tools": SCULPT_DOC,
        "properties_tool_vertex_paint_tools": VERTEX_DOC,
        "properties_tool_weight_paint_tools": WEIGHT_DOC,
        "properties_tool_texture_paint_tools": TEXTURE_DOC,
    }
    for name, d in sets.items():
        for sec in d["sections"]:
            split_annotation(sec)
        print(write(out_dir, name, d))


if __name__ == "__main__":
    main()

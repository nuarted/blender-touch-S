"""Generates the Properties > Tool tab panel sets for Curves Sculpt and the five Grease Pencil
modes (SHARiT JSON panel descriptions). Source: Blender 5.3 bl_ui (space_view3d_toolbar.py,
properties_paint_common.py, properties_grease_pencil_common.py, space_toolsystem_toolbar.py,
space_toolsystem_common.py, properties_workspace.py). Writes into the folder given as argv[1]."""
import json
import os
import sys

OUT = sys.argv[1]

# ------------------------------------------------------------------------------------------------
# Helpers


def top_level_or(c):
    depth = 0
    for i, ch in enumerate(c):
        if ch in "({[":
            depth += 1
        elif ch in ")}]":
            depth -= 1
        elif depth == 0 and c.startswith(" or ", i):
            return True
    return False


def both(*conds):
    """Join conditions with `and`, parenthesising ones that hold a top-level `or`."""
    parts = []
    for c in conds:
        if not c:
            continue
        parts.append("(%s)" % c if top_level_or(c) else c)
    return " and ".join(parts)


def tgl(prop, on, off=None):
    return {"prop": prop, "icon_on": on, "icon_off": off or on}


def unified(prop, unified_name, pressure, show, text, slider, ups, when="", ups_prop=None,
            header=False, brush_prefix=""):
    """`UnifiedPaintPanel.prop_unified` (+ the `prop_custom_pressure` arrow): two rows, the
    brush's value while its `use_unified_*` is off, the paint's unified settings' while on."""
    trailing = []
    if unified_name and not header:
        trailing.append(tgl(brush_prefix + unified_name, "BRUSHES_ALL"))
    if pressure:
        trailing.append(tgl(brush_prefix + pressure, "STYLUS_PRESSURE"))
    if show:
        trailing.append(tgl(show, "DOWNARROW_HLT", "RIGHTARROW"))
    rows = []
    for on in (False, True):
        r = {"prop": (ups + "." + (ups_prop or prop)) if on else brush_prefix + prop}
        if text:
            r["text"] = text
        if slider:
            r["slider"] = True
        u = brush_prefix + unified_name
        r["when"] = both(when, u if on else "not " + u)
        if trailing:
            r["trailing"] = trailing
        rows.append(r)
    return rows


SEP = {"separator": True}


def sep(when=""):
    return {"separator": True, "when": when} if when else dict(SEP)


def set_lit(items):
    return "{" + ", ".join("'%s'" % i for i in items) + "}"


def asset_rows(shelf):
    return [
        {"operator": "wm.call_asset_shelf_popover", "text": "Brush", "icon": "BRUSH_DATA",
         "props": {"name": shelf}},
        {"prop": "brush.name", "text": "-", "when": "brush"},
        {"operator": "wm.call_menu", "text": "Brush Specials", "icon": "DOWNARROW_HLT",
         "props": {"name": "VIEW3D_MT_brush_context_menu"}, "when": "brush"},
    ]


WORKSPACE = {
    "id": "WORKSPACE_PT_main", "title": "Workspace", "closed": True, "data": "workspace",
    "rows": [
        {"prop": "use_pin_scene"},
        {"prop": "object_mode", "text": "Mode"},
        {"prop": "sequencer_scene"},
        {"prop": "use_scene_time_sync"},
    ],
    "children": [
        {"id": "WORKSPACE_PT_addons", "title": "Filter Add-ons", "closed": False,
         "header_prop": "use_filter_by_owner", "rows": []},
        {"id": "WORKSPACE_PT_custom_props", "title": "Custom Properties", "closed": True,
         "when": "workspace",
         "rows": [
             {"operator": "wm.properties_add", "text": "New", "icon": "ADD",
              "props": {"data_path": "workspace"}},
             {"auto": "custom"},
         ]},
    ],
}

TOOL_HEADER = [{"label": "@tool", "tool_icon": True}, dict(SEP)]

# --- Shared tool settings (space_toolsystem_toolbar.py) -----------------------------------------

ANNOTATE3 = set_lit(["builtin.annotate", "builtin.annotate_line", "builtin.annotate_polygon"])


def annotate_rows():
    """`_defs_annotate.draw_settings_common` (tsys.py:175), Properties branch, + Eraser (:296)."""
    a = "tool in %s" % ANNOTATE3
    surf = a + " and scene.tool_settings.annotation_stroke_placement_view3d == 'SURFACE'"
    op = "tool_op:GPENCIL_OT_annotate"
    return [
        # gpl.color "Annotation" + TOPBAR_PT_annotation_layers popover: moved into a `py:`
        # section by split_annotation (below).
        {"prop": "scene.annotation.layers.active_note", "text": "Annotation",
         "when": a + " and scene.annotation"},
        {"prop": "scene.tool_settings.annotation_stroke_placement_view3d", "text": "Placement",
         "when": a},
        {"prop": "scene.tool_settings.use_annotation_stroke_endpoints", "when": surf},
        {"prop": "scene.tool_settings.use_annotation_project_only_selected", "when": surf},
        {"prop": op + ".arrowstyle_start", "text": "Style Start",
         "when": "tool == 'builtin.annotate_line'"},
        {"prop": op + ".arrowstyle_end", "text": "End", "when": "tool == 'builtin.annotate_line'"},
        {"prop": op + ".use_stabilizer", "text": "Stabilize Stroke",
         "when": "tool == 'builtin.annotate'"},
        {"prop": op + ".stabilizer_radius", "text": "Radius", "slider": True,
         "when": "tool == 'builtin.annotate'", "active": op + ".use_stabilizer"},
        {"prop": op + ".stabilizer_factor", "text": "Factor", "slider": True,
         "when": "tool == 'builtin.annotate'", "active": op + ".use_stabilizer"},
        {"prop": "preferences.edit.grease_pencil_eraser_radius", "text": "Radius",
         "when": "tool == 'builtin.annotate_eraser'"},
    ]


def select_rows(extra=""):
    """Select Box / Lasso / Circle (tsys.py:449-495 and the GP copies :2283-2334): the mode as
    icon segments, the circle's radius. Same operators in every 3D View mode."""
    def w(t):
        return both("tool == '%s'" % t, extra)
    return [
        {"prop": "tool_op:VIEW3D_OT_select_box.mode", "text": "-", "expand": True,
         "when": w("builtin.select_box")},
        {"prop": "tool_op:VIEW3D_OT_select_lasso.mode", "text": "-", "expand": True,
         "when": w("builtin.select_lasso")},
        {"prop": "tool_op:VIEW3D_OT_select_circle.mode", "text": "-", "expand": True,
         "when": w("builtin.select_circle")},
        {"prop": "tool_op:VIEW3D_OT_select_circle.radius", "when": w("builtin.select_circle")},
    ]


def cursor_rows():
    return [
        {"prop": "tool_op:VIEW3D_OT_cursor3d.use_depth", "when": "tool == 'builtin.cursor'"},
        {"prop": "tool_op:VIEW3D_OT_cursor3d.orientation", "when": "tool == 'builtin.cursor'"},
    ]


SELECT_GROUP_VIEW3D = [("builtin.select", "Tweak"), ("builtin.select_box", "Select Box"),
                       ("builtin.select_circle", "Select Circle"),
                       ("builtin.select_lasso", "Select Lasso")]
SELECT_GROUP_GP_PAINT = [("builtin.select", "Tweak"), ("builtin.select_lasso", "Select Lasso"),
                         ("builtin.select_box", "Select Box"),
                         ("builtin.select_circle", "Select Circle")]


def drag_rows(group):
    """`draw_active_tool_header`'s Drag row (tcommon.py:845) with its popover
    (`TOPBAR_PT_tool_fallback` → `draw_fallback_tool_items` + `draw_active_tool_fallback`)."""
    d = "tool_fallback and tool != tool_fallback"
    rows = [{"prop": "scene.tool_settings.workspace_tool_type", "text": "-", "expand": True,
             "heading": "Drag", "when": d}]
    for idname, label in group:
        rows.append({"operator": "wm.tool_set_by_id", "text": label,
                     "props": {"name": idname, "as_fallback": True, "space_type": "VIEW_3D"},
                     "when": d})
    f = d + " and scene.tool_settings.workspace_tool_type == 'FALLBACK'"
    rows.append(sep(f + " and tool_fallback in " + set_lit(
        ["builtin.select_box", "builtin.select_lasso", "builtin.select_circle"])))
    for op, tid in (("VIEW3D_OT_select_box", "builtin.select_box"),
                    ("VIEW3D_OT_select_lasso", "builtin.select_lasso"),
                    ("VIEW3D_OT_select_circle", "builtin.select_circle")):
        rows.append({"prop": "tool_op:%s.mode" % op, "text": "-", "expand": True,
                     "when": f + " and tool_fallback == '%s'" % tid})
    rows.append({"prop": "tool_op:VIEW3D_OT_select_circle.radius",
                 "when": f + " and tool_fallback == 'builtin.select_circle'"})
    return rows


def transform_rows():
    """Move / Rotate / Scale / Scale Cage / Transform (tsys.py:320-420)."""
    def slot(i, tools):
        return {"prop": "scene.transform_orientation_slots[%d].type" % i,
                "when": "tool in %s" % set_lit(tools) if len(tools) > 1 else "tool == '%s'" % tools[0]}
    return [
        slot(1, ["builtin.move"]),
        slot(2, ["builtin.rotate"]),
        slot(3, ["builtin.scale", "builtin.scale_cage"]),
        {"label": "Gizmos:", "when": "tool == 'builtin.transform'"},
        {"prop": "tool_gizmo:VIEW3D_GGT_xform_gizmo.drag_action",
         "when": "tool == 'builtin.transform' and scene.tool_settings.workspace_tool_type != 'FALLBACK'"},
        slot(1, ["builtin.transform"]),
    ]


def falloff_rows(when=""):
    """`FalloffPanel.draw` / `GreasePencilBrushFalloff.draw` (no split)."""
    return [
        {"prop": "curve_distance_falloff_preset", "text": "-", **({"when": when} if when else {})},
        {"curve": "curve_distance_falloff",
         "when": both(when, "curve_distance_falloff_preset == 'CUSTOM'")},
    ]


def colour_rows(ups, when="", enabled=""):
    """`prop_unified_color_picker` + the row of colour, secondary colour, flip, unified toggle."""
    extra = {"enabled": enabled} if enabled else {}
    return [
        # (`template_color_picker` with the value slider: the kit's wheel above the colour's row.)
        {"prop": "color", "text": "-", "wheel": True, "when": both(when, "not use_unified_color"),
         "trailing": [tgl("use_unified_color", "BRUSHES_ALL")], **extra},
        {"prop": ups + ".color", "text": "-", "wheel": True, "when": both(when, "use_unified_color"),
         "trailing": [tgl("use_unified_color", "BRUSHES_ALL")], **extra},
        {"prop": "secondary_color", "text": "-", "when": both(when, "not use_unified_color"),
         **extra},
        {"prop": ups + ".secondary_color", "text": "-", "when": both(when, "use_unified_color"),
         **extra},
        {"operator": "paint.brush_colors_flip", "text": "-", "icon": "FILE_REFRESH",
         **({"when": when} if when else {}), **extra},
    ]


def clean(rows):
    out = []
    for r in rows:
        r = dict(r)
        if r.get("when") == "":
            del r["when"]
        out.append(r)
    return out


# ------------------------------------------------------------------------------------------------
# Curves Sculpt (inventory section 9)


def sculpt_curves():
    P = "scene.tool_settings.curves_sculpt"
    U = P + ".unified_paint_settings"
    BRUSH_TOOLS = set_lit(["builtin.brush", "builtin_brush.selection_paint",
                           "builtin_brush.density", "builtin_brush.add", "builtin_brush.delete"])
    uses_brushes = "tool in " + BRUSH_TOOLS
    t = "curves_sculpt_brush_type"
    cs = "curves_sculpt_settings."
    interp = "%s in {'ADD', 'DENSITY'}" % t

    settings_rows = []
    settings_rows += unified("size", "use_unified_size", "use_pressure_size", P + ".show_size_curve",
                             "Size", True, U)
    settings_rows.append({"curve": "curve_size", "when": P + ".show_size_curve",
                          "active": "use_pressure_size"})
    # Strength: not for Add / Delete; pressure (and its curve) not for Slide.
    settings_rows += unified("strength", "use_unified_strength", "use_pressure_strength",
                             P + ".show_strength_curve", None, True, U,
                             when="%s not in {'SLIDE', 'ADD', 'DELETE'}" % t)
    settings_rows += unified("strength", "use_unified_strength", None, None, None, True, U,
                             when="%s == 'SLIDE'" % t)
    settings_rows.append({"curve": "curve_strength",
                          "when": "%s not in {'SLIDE', 'ADD', 'DELETE'} and %s.show_strength_curve" % (t, P),
                          "active": "use_pressure_strength"})
    settings_rows.append(sep("%s not in {'ADD', 'DELETE'}" % t))
    settings_rows.append({"prop": "direction", "expand": True,
                          "when": "%s in {'GROW_SHRINK', 'SELECTION_PAINT'}" % t})
    settings_rows += [
        {"prop": cs + "add_amount", "when": "%s == 'ADD'" % t},
        {"prop": cs + "density_add_attempts", "text": "Count Max", "when": "%s == 'DENSITY'" % t},
        {"prop": cs + "use_length_interpolate", "text": "Length", "heading": "Interpolate",
         "when": interp},
        {"prop": cs + "use_radius_interpolate", "text": "Radius", "when": interp},
        {"prop": cs + "use_shape_interpolate", "text": "Shape", "when": interp},
        {"prop": cs + "use_point_count_interpolate", "text": "Point Count", "when": interp},
        {"prop": cs + "curve_length", "text": "Length", "when": interp,
         "active": "not " + cs + "use_length_interpolate"},
        {"prop": cs + "curve_radius", "text": "Radius", "when": interp,
         "active": "not " + cs + "use_radius_interpolate"},
        {"prop": cs + "points_per_curve", "text": "Points", "when": interp,
         "active": "not " + cs + "use_point_count_interpolate"},
        {"prop": cs + "use_uniform_scale", "when": "%s == 'GROW_SHRINK'" % t},
        {"prop": cs + "minimum_length", "when": "%s == 'GROW_SHRINK'" % t},
    ]

    stroke_rows = [
        {"prop": "stroke_method"},
        dict(SEP),
        {"prop": "use_edge_to_edge", "text": "Edge to Edge", "when": "stroke_method == 'ANCHORED'"},
        {"prop": "rate", "text": "Rate", "slider": True, "when": "stroke_method == 'AIRBRUSH'"},
        {"prop": "spacing", "text": "Spacing", "when": "stroke_method == 'SPACE'",
         "trailing": [tgl("use_pressure_spacing", "STYLUS_PRESSURE"),
                      tgl(P + ".show_spacing_curve", "DOWNARROW_HLT", "RIGHTARROW")]},
        {"curve": "curve_spacing", "when": "stroke_method == 'SPACE' and %s.show_spacing_curve" % P,
         "active": "use_pressure_spacing"},
        {"prop": "spacing", "text": "Spacing", "when": "stroke_method in {'LINE', 'CURVE'}"},
        sep("stroke_method == 'CURVE'"),
        {"id_picker": "paint_curve", "text": "-", "new": "paintcurve.new",
         "when": "stroke_method == 'CURVE'"},
        {"operator": "paintcurve.draw", "when": "stroke_method == 'CURVE'"},
        sep("stroke_method == 'CURVE'"),
        sep("stroke_method in {'SPACE', 'LINE', 'CURVE'}"),
        {"prop": "dash_ratio", "text": "Dash Ratio", "when": "stroke_method in {'SPACE', 'LINE', 'CURVE'}"},
        {"prop": "dash_samples", "text": "Dash Length", "when": "stroke_method in {'SPACE', 'LINE', 'CURVE'}"},
        dict(SEP),
        {"prop": "jitter", "slider": True, "when": "jitter_unit == 'BRUSH'",
         "trailing": [tgl("use_pressure_jitter", "STYLUS_PRESSURE"),
                      tgl(P + ".show_jitter_curve", "DOWNARROW_HLT", "RIGHTARROW")]},
        {"prop": "jitter_absolute", "when": "jitter_unit != 'BRUSH'",
         "trailing": [tgl("use_pressure_jitter", "STYLUS_PRESSURE"),
                      tgl(P + ".show_jitter_curve", "DOWNARROW_HLT", "RIGHTARROW")]},
        {"curve": "curve_jitter", "when": P + ".show_jitter_curve", "active": "use_pressure_jitter"},
        {"prop": "jitter_unit", "expand": True},
        dict(SEP),
    ] + unified("input_samples", "use_unified_input_samples", None, None, None, True, U)

    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "data": P,
             "rows": TOOL_HEADER + annotate_rows()},
            {"id": "VIEW3D_PT_tools_brush_select", "title": "Brush Asset", "closed": False,
             "data": P, "when": uses_brushes,
             "rows": asset_rows("VIEW3D_AST_brush_sculpt_curves")},
            {"id": "VIEW3D_PT_tools_brush_settings", "title": "Brush Settings", "closed": False,
             "data": P + ".brush", "when": both(uses_brushes, P + ".brush"),
             "rows": settings_rows,
             "children": [
                 {"id": "VIEW3D_PT_tools_brush_stroke", "title": "Stroke", "closed": True,
                  "when": uses_brushes, "rows": stroke_rows,
                  "children": [
                      {"id": "VIEW3D_PT_tools_brush_stroke_smooth_stroke",
                       "title": "Stabilize Stroke", "closed": True,
                       "when": both(uses_brushes, P + ".brush.brush_capabilities.has_smooth_stroke"),
                       "header_prop": "use_smooth_stroke",
                       "rows": [
                           {"prop": "smooth_stroke_radius", "text": "Radius", "slider": True,
                            "active": "use_smooth_stroke"},
                           {"prop": "smooth_stroke_factor", "text": "Factor", "slider": True,
                            "active": "use_smooth_stroke"},
                       ]},
                  ]},
                 {"id": "VIEW3D_PT_tools_brush_falloff", "title": "Falloff", "closed": True,
                  "when": both(uses_brushes, P + ".brush.curve_distance_falloff",
                               P + ".brush.curves_sculpt_brush_type not in {'ADD', 'DELETE', 'CUT'}"),
                  "rows": falloff_rows()},
                 {"id": "VIEW3D_PT_tools_brush_display", "title": "Cursor", "closed": True,
                  "header_prop": P + ".show_brush",
                  "rows": [
                      {"prop": "cursor_color_add", "text": "Cursor Color", "active": P + ".show_brush"},
                      dict(SEP),
                      {"prop": "cursor_overlay_alpha", "text": "Falloff Opacity",
                       "active": P + ".show_brush",
                       "trailing": [tgl("use_cursor_overlay_override", "BRUSH_DATA"),
                                    tgl("use_cursor_overlay", "HIDE_OFF", "HIDE_ON")]},
                  ]},
             ]},
            {"id": "VIEW3D_PT_curves_sculpt_symmetry", "title": "Symmetry", "closed": True,
             "when": "object.type == 'CURVES'",
             "rows": [
                 {"prop": "object.data.use_mirror_x",
                  "with": ["object.data.use_mirror_y", "object.data.use_mirror_z"],
                  "labels": ["X", "Y", "Z"], "toggle": True, "text": "Mirror"},
             ]},
            WORKSPACE,
        ],
    }


# ------------------------------------------------------------------------------------------------
# Grease Pencil Edit (section 10)


def edit_grease_pencil():
    pen = "tool == 'builtin.pen'"
    interp = "tool == 'builtin.interpolate'"
    op = "tool_op:GREASE_PENCIL_OT_interpolate"
    rows = TOOL_HEADER + select_rows() + cursor_rows() + transform_rows() + [
        {"prop": "tool_op:GREASE_PENCIL_OT_pen.size", "when": pen},
        sep(pen),
        # prop_with_popover(..., panel="VIEW3D_PT_grease_pencil_origin"): the popover is a gap.
        {"prop": "scene.tool_settings.gpencil_stroke_placement_view3d", "text": "-", "when": pen},
        # prop_with_popover(..., panel="VIEW3D_PT_grease_pencil_lock"): the popover is a gap.
        {"prop": "scene.tool_settings.gpencil_sculpt.lock_axis", "text": "-", "when": pen,
         "active": "scene.tool_settings.gpencil_stroke_placement_view3d != 'SURFACE'"},
        # Shear (GP, tsys.py:2586): orientation slot 2.
        {"prop": "scene.transform_orientation_slots[2].type", "when": "tool == 'builtin.shear'"},
        {"prop": op + ".layers", "when": interp},
        {"prop": op + ".exclude_breakdowns", "when": interp},
        {"prop": op + ".flip", "when": interp},
        {"prop": op + ".smooth_factor", "when": interp},
        {"prop": op + ".smooth_steps", "when": interp},
    ] + annotate_rows() + drag_rows(SELECT_GROUP_VIEW3D)
    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "rows": rows},
            WORKSPACE,
        ],
    }


# ------------------------------------------------------------------------------------------------
# Grease Pencil Draw (section 11)

PRIMS = set_lit(["builtin.arc", "builtin.curve", "builtin.line", "builtin.box", "builtin.circle",
                 "builtin.polyline"])


def paint_grease_pencil():
    P = "scene.tool_settings.gpencil_paint"
    U = P + ".unified_paint_settings"
    BRUSH_TOOLS = set_lit(["builtin.brush", "builtin_brush.Erase", "builtin_brush.Fill",
                           "builtin.box", "builtin.circle", "builtin.line", "builtin.polyline",
                           "builtin.arc", "builtin.curve"])
    uses_brushes = "tool in " + BRUSH_TOOLS
    prim = "tool in " + PRIMS
    gps = "gpencil_settings."
    btype = "gpencil_brush_type"

    # --- Active Tool: the tools' own settings (data: the paint settings) ---
    pr = both(prim, "brush")
    df = "brush.gpencil_brush_type in {'DRAW', 'FILL'}"
    vc = ("(not brush.gpencil_settings.pin_draw_mode and color_mode == 'VERTEXCOLOR') or "
          "(brush.gpencil_settings.pin_draw_mode and brush.gpencil_settings.brush_draw_mode == 'VERTEXCOLOR')")
    locked = "brush.use_locked_size == 'SCENE'"
    prim_rows = [
        # BrushAssetShelf.draw_popup_selector (shows the brush name, "* " when unsaved).
        {"operator": "wm.call_asset_shelf_popover", "text": "Brush", "icon": "BRUSH_DATA",
         "props": {"name": "VIEW3D_AST_brush_gpencil_paint"}, "when": pr},
        # brush_basic__draw_color_selector: TOPBAR_PT_grease_pencil_materials popover (a gap):
        # the material it names, read-only.
        {"id_picker": "brush.gpencil_settings.material", "text": "-", "enabled": "False",
         "when": both(pr, "brush.gpencil_settings.use_material_pin")},
        {"id_picker": "object.active_material", "text": "-", "enabled": "False",
         "when": both(pr, "not brush.gpencil_settings.use_material_pin")},
        {"prop": "brush.gpencil_settings.use_material_pin", "text": "-", "icon": "UNPINNED",
         "toggle": True, "when": pr},
        {"prop": "color_mode", "text": "-", "expand": True,
         "when": both(pr, df, "not brush.gpencil_settings.pin_draw_mode")},
        {"prop": "brush.gpencil_settings.brush_draw_mode", "text": "-", "expand": True,
         "enabled": "not brush.gpencil_settings.pin_draw_mode",
         "when": both(pr, df, "brush.gpencil_settings.pin_draw_mode")},
        # prop_with_popover(owner, "color", panel="TOPBAR_PT_grease_pencil_vertex_color"): the
        # popover holds only Blender's wheel, so the row is the kit's wheel inline.
        {"prop": "brush.color", "text": "-", "wheel": True,
         "when": both(pr, df, vc, "not brush.use_unified_color")},
        {"prop": "unified_paint_settings.color", "text": "-", "wheel": True,
         "when": both(pr, df, vc, "brush.use_unified_color")},
        {"prop": "brush.gpencil_settings.pin_draw_mode", "text": "-", "icon": "UNPINNED",
         "toggle": True, "when": both(pr, df)},
    ]
    # brush_basic_grease_pencil_paint_settings(compact=True): no unified toggle, no curves.
    for prop, lk in (("size", "brush.use_locked_size != 'SCENE'"), ("unprojected_size", locked)):
        prim_rows += unified(prop, "use_unified_size", "use_pressure_size", None, "Size", True,
                             "unified_paint_settings", when=both(pr, lk), header=True,
                             brush_prefix="brush.")
    prim_rows += unified("strength", "use_unified_strength", "use_pressure_strength", None,
                         "Strength", False, "unified_paint_settings", when=pr, header=True,
                         brush_prefix="brush.")
    for tid, opn in (("builtin.box", "box"), ("builtin.circle", "circle"),
                     ("builtin.line", "line"), ("builtin.polyline", "polyline"),
                     ("builtin.arc", "arc"), ("builtin.curve", "curve")):
        prim_rows.append({"prop": "tool_op:GREASE_PENCIL_OT_primitive_%s.subdivision" % opn,
                          "when": "tool == '%s' and brush" % tid})
    prim_rows += [
        {"prop": "brush.gpencil_settings.stroke_type", "when": pr},
        {"prop": "brush.gpencil_settings.caps_type", "text": "Caps Type", "when": pr},
        # use_thickness_curve (icon only) + TOPBAR_PT_gpencil_primitive popover: a gap.
        {"prop": "scene.tool_settings.gpencil_sculpt.use_thickness_curve",
         "text": "Thickness Profile", "icon": "SPHERECURVE", "toggle": True, "when": pr},
    ]
    trim = "tool in {'builtin.trim', 'builtin.carver'} and brush"
    eye = "tool == 'builtin.eyedropper'"
    eop = "tool_op:UI_OT_eyedropper_grease_pencil_color"
    iop = "tool_op:GREASE_PENCIL_OT_interpolate"
    interp = "tool == 'builtin.interpolate'"
    tool_rows = TOOL_HEADER + select_rows() + cursor_rows() + prim_rows + [
        {"prop": "brush.gpencil_settings.use_active_layer_only", "when": trim},
        {"prop": "brush.gpencil_settings.use_keep_caps_eraser", "when": trim},
        {"prop": eop + ".mode", "text": "-", "expand": True, "when": eye},
        {"prop": eop + ".material_mode", "when": eye + " and " + eop + ".mode == 'MATERIAL'"},
        {"id_picker": "palette", "text": "-", "new": "palette.new",
         "when": eye + " and " + eop + ".mode == 'PALETTE'"},
        {"palette": "palette", "when": eye + " and " + eop + ".mode == 'PALETTE' and palette"},
        {"prop": iop + ".layers", "when": interp},
        {"prop": iop + ".flip", "when": interp},
        {"prop": iop + ".smooth_factor", "when": interp},
        {"prop": iop + ".smooth_steps", "when": interp},
        {"prop": iop + ".exclude_breakdowns", "when": interp},
    ] + drag_rows(SELECT_GROUP_GP_PAINT)

    # --- Brush Settings (data: the brush) ---
    a = "%s in {'DRAW', 'ERASE', 'TINT'} or %s" % (btype, prim)
    lk = "use_locked_size == 'SCENE' and (%s == 'DRAW' or %s)" % (btype, prim)
    not_lk = "(use_locked_size != 'SCENE' or not (%s == 'DRAW' or %s))" % (btype, prim)
    s_rows = [
        {"id_picker": gps + "material", "text": "-",
         "when": "%s in {'DRAW', 'FILL'} and %suse_material_pin" % (btype, gps)},
        {"id_picker": "object.active_material", "text": "-", "enabled": "False",
         "when": "%s in {'DRAW', 'FILL'} and not %suse_material_pin" % (btype, gps)},
        {"prop": gps + "use_material_pin", "text": "-", "icon": "UNPINNED", "toggle": True,
         "when": "%s in {'DRAW', 'FILL'}" % btype},
    ]
    s_rows += unified("size", "use_unified_size", "use_pressure_size", P + ".show_size_curve",
                      "Size", True, U, when=both(a, not_lk))
    s_rows += unified("unprojected_size", "use_unified_size", "use_pressure_size",
                      P + ".show_size_curve", "Size", True, U, when=both(a, lk))
    s_rows.append({"curve": gps + "curve_sensitivity", "when": both(a, P + ".show_size_curve"),
                   "active": "use_pressure_size"})
    s_rows += unified("strength", "use_unified_strength", "use_pressure_strength",
                      P + ".show_strength_curve", "Strength", False, U, when=a)
    s_rows.append({"curve": gps + "curve_strength", "when": both(a, P + ".show_strength_curve"),
                   "active": "use_pressure_strength"})
    not_prim = "tool not in " + PRIMS
    draw = "%s and %s == 'DRAW'" % (not_prim, btype)
    fill = "%s and %s == 'FILL'" % (not_prim, btype)
    erase = "%s and %s == 'ERASE'" % (not_prim, btype)
    tint = "%s and %s == 'TINT'" % (not_prim, btype)
    pixel = fill + " and %sfill_solver == 'PIXEL'" % gps
    nopixel = fill + " and %sfill_solver != 'PIXEL'" % gps
    s_rows += [
        {"prop": gps + "stroke_type", "when": prim},
        {"prop": gps + "caps_type", "text": "Caps Type", "when": prim},
        {"prop": "scene.tool_settings.gpencil_sculpt.use_thickness_curve",
         "text": "Use Thickness Profile", "when": prim},
        {"curve": "scene.tool_settings.gpencil_sculpt.thickness_primitive_curve",
         "when": prim + " and scene.tool_settings.gpencil_sculpt.use_thickness_curve"},
        {"prop": gps + "stroke_type", "when": draw},
        {"prop": gps + "use_cyclic_stroke", "text": "Cyclic", "when": draw},
        {"prop": gps + "caps_type", "text": "Caps Type", "when": draw},
        # FILL: Blender turns the split off here (and leaves it off without the Pixel solver).
        {"prop": gps + "fill_direction", "text": "-", "expand": True, "when": fill},
        {"prop": gps + "fill_factor", "when": pixel},
        {"prop": gps + "dilate", "when": pixel},
        {"prop": "size", "text": "Thickness", "when": pixel},
        {"prop": "size", "text": "Size", "slider": True,
         "when": nopixel + " and use_locked_size != 'SCENE'"},
        {"prop": "unprojected_size", "text": "Size", "slider": True,
         "when": nopixel + " and use_locked_size == 'SCENE'"},
        {"prop": gps + "eraser_mode", "expand": True, "when": erase},
        {"prop": gps + "use_active_layer_only", "when": erase},
        {"prop": gps + "use_keep_caps_eraser",
         "when": erase + " and %seraser_mode in {'HARD', 'SOFT'}" % gps},
        {"prop": gps + "vertex_mode", "text": "Stroke Mode", "when": tint},
        # popover("VIEW3D_PT_tools_brush_falloff"): a gap; its preset (+ custom curve) here.
        {"prop": "curve_distance_falloff_preset", "text": "Falloff", "when": tint},
        {"curve": "curve_distance_falloff",
         "when": tint + " and curve_distance_falloff_preset == 'CUSTOM'"},
        {"prop": gps + "use_active_layer_only", "when": tint},
    ]

    brush = P + ".brush"
    is_gp = "object.type == 'GREASEPENCIL'"
    mat_line = ("not (%s.gpencil_settings.use_material_pin and %s.gpencil_settings.material.grease_pencil.mode == 'LINE') "
                "and not (not %s.gpencil_settings.use_material_pin and object.active_material.grease_pencil.mode == 'LINE')"
                % (brush, brush, brush))
    advanced = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_advanced", "title": "Advanced",
        "closed": True,
        "when": both(is_gp, brush, brush + ".gpencil_brush_type not in {'ERASE', 'TINT', 'FILL'}"),
        "rows": [
            {"prop": "use_locked_size", "expand": True},
            dict(SEP),
            {"prop": "spacing", "slider": True},
            dict(SEP),
            {"prop": gps + "active_smooth_factor"},
            dict(SEP),
            {"prop": gps + "angle", "slider": True},
            {"prop": gps + "angle_factor", "text": "Factor", "slider": True},
            dict(SEP),
            {"prop": gps + "hardness", "slider": True},
            {"prop": gps + "aspect", "enabled": mat_line},
        ],
    }
    solver = gps + "fill_solver"
    fill_adv = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_fill_advanced", "title": "Advanced",
        "closed": True, "when": both(is_gp, brush, brush + ".gpencil_brush_type == 'FILL'"),
        "rows": [
            {"prop": solver},
            dict(SEP),
            {"prop": "use_locked_size", "expand": True, "when": solver + " == 'DELAUNAY'"},
            sep(solver + " == 'DELAUNAY'"),
            {"prop": gps + "fill_draw_mode", "text": "Boundary",
             "trailing": [tgl(gps + "show_fill_boundary", "HIDE_OFF", "HIDE_ON")]},
            dict(SEP),
            {"prop": gps + "fill_layer_mode", "text": "Layers"},
            sep(solver + " == 'PIXEL'"),
            {"prop": gps + "fill_simplify_level", "text": "Simplify", "when": solver + " == 'PIXEL'"},
            {"prop": gps + "fill_threshold", "text": "Ignore Transparent",
             "leading": gps + "show_fill", "when": gps + "fill_draw_mode != 'STROKE'"},
            dict(SEP),
            {"prop": gps + "use_fill_limit", "when": solver + " == 'PIXEL'"},
            {"prop": gps + "use_auto_remove_fill_guides"},
        ],
        "children": [
            {"id": "VIEW3D_PT_tools_grease_pencil_v3_brush_gap_closure", "title": "Gap Closure",
             "closed": False, "when": both(brush, brush + ".gpencil_brush_type == 'FILL'"),
             "rows": [
                 {"prop": gps + "extend_stroke_factor", "text": "Size", "when": solver + " == 'PIXEL'"},
                 {"prop": gps + "fill_extend_mode", "text": "Mode", "when": solver + " == 'PIXEL'"},
                 {"prop": gps + "show_fill_extend", "text": "Visual Aids", "when": solver + " == 'PIXEL'"},
                 {"prop": gps + "use_collide_strokes",
                  "when": solver + " == 'PIXEL' and %sfill_extend_mode == 'EXTEND'" % gps},
                 {"prop": gps + "fill_internal_gaps", "when": solver + " != 'PIXEL'"},
                 {"prop": gps + "fill_gap_factor", "text": "Detection Factor",
                  "when": solver + " != 'PIXEL' and %sfill_internal_gaps" % gps},
             ]},
        ],
    }
    pp = gps + "use_settings_postprocess"
    post = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_post_processing", "title": "Post-Processing",
        "closed": True,
        "when": both(is_gp, brush, brush + ".gpencil_brush_type not in {'ERASE', 'FILL', 'TINT'}"),
        "header_prop": pp,
        "rows": [
            {"prop": gps + "pen_smooth_factor", "active": pp},
            {"prop": gps + "pen_smooth_steps", "active": pp},
            {"prop": gps + "pen_subdivision_steps", "text": "Subdivisions",
             "active": pp + " and %ssimplify_pixel_threshold == 0" % gps},
            {"prop": gps + "simplify_pixel_threshold", "slider": True, "active": pp},
            {"prop": gps + "use_trim", "active": pp},
            dict(SEP),
            # row(heading="Outline"): use_settings_outline (no text) + material_alt (enabled).
            {"prop": gps + "material_alt", "text": "Outline", "leading": gps + "use_settings_outline",
             "active": pp},
            {"prop": gps + "outline_thickness_factor", "active": pp,
             "enabled": gps + "use_settings_outline"},
            dict(SEP),
            {"prop": gps + "curve_type", "active": pp},
            {"prop": gps + "conversion_threshold", "active": pp,
             "enabled": gps + "curve_type != 'POLY'"},
        ],
    }
    rnd = gps + "use_settings_random"
    jit_active = "not %s.show_jitter_curve or %suse_jitter_pressure" % (P, gps)
    vcol = "%s.color_mode == 'VERTEXCOLOR' and %s" % (P, rnd)

    def rnd_row(prop, text, stroke, press, curve, owner=gps, en=rnd):
        r1 = {"prop": owner + prop, "slider": True, "enabled": en, "active": jit_active,
              "trailing": [tgl(owner + stroke, "GP_SELECT_STROKES"),
                           tgl(owner + press, "STYLUS_PRESSURE")]}
        if text:
            r1 = {"prop": owner + prop, "text": text, **{k: v for k, v in r1.items() if k != "prop"}}
        r2 = {"curve": gps + curve if owner == gps else curve, "when": owner + press,
              "enabled": en, "active": jit_active}
        return [r1, r2]

    random = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_random", "title": "Randomize",
        "closed": True,
        "when": both(is_gp, brush, brush + ".gpencil_brush_type not in {'ERASE', 'FILL', 'TINT'}"),
        "header_prop": rnd,
        "rows": rnd_row("random_pressure", "Radius", "use_stroke_random_radius",
                        "use_random_press_radius", "curve_random_pressure")
        + rnd_row("random_strength", "Strength", "use_stroke_random_strength",
                  "use_random_press_strength", "curve_random_strength")
        + rnd_row("uv_random", "Rotation", "use_stroke_random_uv", "use_random_press_uv",
                  "curve_random_uv")
        + [dict(SEP)]
        + rnd_row("hue_jitter", None, "use_stroke_random_hue", "use_random_press_hue",
                  "curve_random_hue", owner="", en=vcol)
        + rnd_row("saturation_jitter", None, "use_stroke_random_sat", "use_random_press_sat",
                  "curve_random_saturation", owner="", en=vcol)
        + rnd_row("value_jitter", None, "use_stroke_random_val", "use_random_press_val",
                  "curve_random_value", owner="", en=vcol)
        + [dict(SEP),
           {"prop": gps + "pen_jitter", "slider": True, "enabled": rnd, "active": jit_active,
            "trailing": [tgl(gps + "use_jitter_pressure", "STYLUS_PRESSURE"),
                         tgl(P + ".show_jitter_curve", "DOWNARROW_HLT", "RIGHTARROW")]},
           {"curve": gps + "curve_jitter", "when": P + ".show_jitter_curve", "enabled": rnd,
            "active": jit_active}],
    }
    stabilizer = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_stabilizer", "title": "Stabilize Stroke",
        "closed": True, "when": both(is_gp, brush, brush + ".gpencil_brush_type == 'DRAW'"),
        "header_prop": "use_smooth_stroke",
        "rows": [
            {"prop": "smooth_stroke_radius", "text": "Radius", "slider": True,
             "active": "use_smooth_stroke"},
            {"prop": "smooth_stroke_factor", "text": "Factor", "slider": True,
             "active": "use_smooth_stroke"},
        ],
    }
    stroke = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_stroke", "title": "Stroke", "closed": True,
        "when": both(is_gp, brush, brush + ".gpencil_brush_type == 'DRAW'"),
        "rows": [], "children": [post, random, stabilizer],
    }
    cursor = {
        "id": "VIEW3D_PT_tools_grease_pencil_paint_appearance", "title": "Cursor", "closed": True,
        "when": both(is_gp, brush), "header_prop": P + ".show_brush",
        "rows": [
            {"prop": gps + "show_lasso", "text": "Show Fill Color While Drawing",
             "when": btype + " == 'DRAW'", "active": P + ".show_brush"},
        ],
    }
    vcolor = P + ".color_mode == 'VERTEXCOLOR'"
    no_tools = "tool not in {'builtin.trim', 'builtin.carver', 'builtin.eyedropper', 'builtin.interpolate'}"
    mix_when = both("object", brush, no_tools, brush + ".gpencil_brush_type in {'DRAW', 'FILL', 'TINT'}")
    mixcolor = {
        "id": "VIEW3D_PT_tools_grease_pencil_v3_brush_mixcolor", "title": "Color", "closed": False,
        "data": brush, "when": mix_when,
        "rows": [{"prop": P + ".color_mode", "text": "-", "expand": True}]
        + colour_rows(U, enabled=vcolor)
        + [{"prop": gps + "vertex_color_factor", "text": "Mix Factor", "slider": True,
            "when": btype + " in {'DRAW', 'FILL'}", "enabled": vcolor}],
        "children": [
            {"id": "VIEW3D_PT_tools_grease_pencil_v3_brush_mix_palette", "title": "Palette",
             "closed": False, "data": P, "when": mix_when,
             "rows": [
                 {"id_picker": "palette", "text": "-", "new": "palette.new",
                  "enabled": "color_mode == 'VERTEXCOLOR'"},
                 {"palette": "palette", "when": "palette", "enabled": "color_mode == 'VERTEXCOLOR'"},
             ]},
        ],
    }
    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "data": P, "rows": tool_rows},
            {"id": "VIEW3D_PT_tools_grease_pencil_v3_brush_select", "title": "Brush Asset",
             "closed": False, "data": P, "when": uses_brushes,
             "rows": asset_rows("VIEW3D_AST_brush_gpencil_paint")},
            {"id": "VIEW3D_PT_tools_grease_pencil_v3_brush_settings", "title": "Brush Settings",
             "closed": True, "data": brush, "when": both(uses_brushes, brush),
             "header_preset": {"subdir": "gpencil_brush", "menu": "VIEW3D_PT_gpencil_brush_presets",
                               "add": "scene.gpencil_brush_preset_add"},
             "rows": s_rows,
             "children": [advanced, fill_adv, stroke, cursor]},
            mixcolor,
            WORKSPACE,
        ],
    }


# ------------------------------------------------------------------------------------------------
# Grease Pencil Sculpt / Weight / Vertex (sections 12-14)

SELECT_MASK_SCULPT = ("(scene.tool_settings.use_gpencil_select_mask_point or "
                      "scene.tool_settings.use_gpencil_select_mask_stroke or "
                      "scene.tool_settings.use_gpencil_select_mask_segment)")


def gp_size_strength(P, U, curve_owner, strength=True, strength_when="", show_sz=True):
    rows = unified("size", "use_unified_size", "use_pressure_size", P + ".show_size_curve", "Size",
                   True, U)
    rows.append({"curve": curve_owner + "curve_sensitivity" if curve_owner else "curve_size",
                 "when": P + ".show_size_curve", "active": "use_pressure_size"})
    if strength:
        rows += unified("strength", "use_unified_strength", "use_pressure_strength",
                        P + ".show_strength_curve", "Strength", False, U, when=strength_when)
        rows.append({"curve": curve_owner + "curve_strength" if curve_owner else "curve_strength",
                     "when": both(strength_when, P + ".show_strength_curve"),
                     "active": "use_pressure_strength"})
    return rows


def sculpt_grease_pencil():
    P = "scene.tool_settings.gpencil_sculpt_paint"
    U = P + ".unified_paint_settings"
    brush = P + ".brush"
    uses_brushes = "tool in {'builtin.brush', 'builtin_brush.clone'}"
    gps = "gpencil_settings."
    aff = "gpencil_sculpt_brush_type in {'SMOOTH', 'RANDOMIZE'}"
    s_rows = gp_size_strength(P, U, gps) + [
        {"prop": gps + "use_edit_position", "text": "Position", "heading": "Affect", "when": aff},
        {"prop": gps + "use_edit_strength", "text": "Strength", "when": aff},
        {"prop": gps + "use_edit_thickness", "text": "Thickness", "when": aff},
        {"prop": gps + "use_edit_uv", "text": "UV", "when": aff},
    ]
    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "data": P,
             "rows": TOOL_HEADER + annotate_rows() + select_rows() + drag_rows(SELECT_GROUP_VIEW3D)},
            {"id": "VIEW3D_PT_tools_grease_pencil_sculpt_select", "title": "Brush Asset",
             "closed": False, "data": P, "when": uses_brushes,
             "rows": asset_rows("VIEW3D_AST_brush_gpencil_sculpt")},
            {"id": "VIEW3D_PT_tools_grease_pencil_sculpt_settings", "title": "Brush Settings",
             "closed": False, "data": brush, "when": brush,
             "rows": s_rows,
             "children": [
                 {"id": "VIEW3D_PT_tools_grease_pencil_brush_sculpt_falloff", "title": "Falloff",
                  "closed": True, "when": both(brush, brush + ".curve_distance_falloff"),
                  "rows": falloff_rows()},
                 {"id": "VIEW3D_PT_tools_grease_pencil_sculpt_appearance", "title": "Cursor",
                  "closed": True, "when": "object.mode == 'SCULPT_GREASE_PENCIL'",
                  "header_prop": P + ".show_brush",
                  "rows": [
                      {"prop": "cursor_color_add", "text": "Cursor Color", "active": P + ".show_brush"},
                      {"prop": "cursor_color_subtract", "text": "Inverse Color",
                       "when": "gpencil_sculpt_brush_type in {'THICKNESS', 'STRENGTH', 'PINCH', 'TWIST'}",
                       "active": P + ".show_brush"},
                  ]},
             ]},
            WORKSPACE,
        ],
    }


def weight_grease_pencil():
    P = "scene.tool_settings.gpencil_weight_paint"
    U = P + ".unified_paint_settings"
    brush = P + ".brush"
    uses_brushes = "tool in {'builtin.brush', 'builtin_brush.blur', 'builtin_brush.average', 'builtin_brush.smear'}"
    w = "gpencil_weight_brush_type == 'WEIGHT'"
    s_rows = gp_size_strength(P, U, None) + unified(
        "weight", "use_unified_weight", None, None, "Weight", True, U, when=w) + [
        {"prop": "direction", "text": "Direction", "expand": True, "when": w},
    ]
    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "data": P, "rows": TOOL_HEADER + annotate_rows()},
            {"id": "VIEW3D_PT_tools_grease_pencil_weight_paint_select", "title": "Brush Asset",
             "closed": False, "data": P, "when": uses_brushes,
             "rows": asset_rows("VIEW3D_AST_brush_gpencil_weight")},
            {"id": "VIEW3D_PT_tools_grease_pencil_weight_paint_settings", "title": "Brush Settings",
             "closed": False, "data": brush, "when": brush,
             "rows": s_rows,
             "children": [
                 {"id": "VIEW3D_PT_tools_grease_pencil_brush_weight_falloff", "title": "Falloff",
                  "closed": True, "when": both(brush, brush + ".curve_distance_falloff"),
                  "rows": falloff_rows()},
                 {"id": "VIEW3D_PT_tools_grease_pencil_weight_appearance", "title": "Cursor",
                  "closed": True, "when": both("object.type == 'GREASEPENCIL'", brush),
                  "header_prop": P + ".show_brush",
                  "rows": [
                      {"prop": "cursor_color_add", "text": "Cursor Color", "active": P + ".show_brush"},
                  ]},
             ]},
            {"id": "VIEW3D_PT_tools_grease_pencil_weight_options", "title": "Options", "closed": True,
             "rows": [{"prop": "scene.tool_settings.use_auto_normalize", "text": "Auto Normalize"}]},
            WORKSPACE,
        ],
    }


def vertex_grease_pencil():
    P = "scene.tool_settings.gpencil_vertex_paint"
    U = P + ".unified_paint_settings"
    brush = P + ".brush"
    uses_brushes = ("tool in {'builtin.brush', 'builtin_brush.blur', 'builtin_brush.average', "
                    "'builtin_brush.smear', 'builtin_brush.replace'}")
    gps = "gpencil_settings."
    t = "gpencil_vertex_brush_type"
    s_rows = [
        {"prop": "blend", "text": "Blend", "when": t + " == 'DRAW'"},
        sep(t + " == 'DRAW'"),
    ] + gp_size_strength(P, U, gps, strength_when=t + " in {'DRAW', 'BLUR', 'SMEAR'}") + [
        {"prop": gps + "vertex_mode", "text": "Stroke Mode", "when": t + " in {'DRAW', 'REPLACE'}"},
    ]
    col_when = both("object", brush, brush + ".gpencil_vertex_brush_type not in {'BLUR', 'AVERAGE', 'SMEAR'}")
    return {
        "root": "object",
        "sections": [
            {"id": "VIEW3D_PT_active_tool_duplicate", "title": "Active Tool", "closed": False,
             "hide_header": True, "data": P,
             "rows": TOOL_HEADER + annotate_rows() + select_rows() + drag_rows(SELECT_GROUP_VIEW3D)},
            {"id": "VIEW3D_PT_tools_grease_pencil_vertex_paint_select", "title": "Brush Asset",
             "closed": False, "data": P, "when": uses_brushes,
             "rows": asset_rows("VIEW3D_AST_brush_gpencil_vertex")},
            {"id": "VIEW3D_PT_tools_grease_pencil_vertex_paint_settings", "title": "Brush Settings",
             "closed": False, "data": brush, "when": brush,
             "rows": s_rows,
             "children": [
                 {"id": "VIEW3D_PT_tools_grease_pencil_vertex_appearance", "title": "Cursor",
                  "closed": True,
                  "when": both("object.type == 'GREASEPENCIL'", "scene.tool_settings.gpencil_paint.brush",
                               brush),
                  "header_prop": P + ".show_brush",
                  "rows": [{"prop": P + ".show_brush", "text": "Display Cursor"}]},
             ]},
            {"id": "VIEW3D_PT_tools_grease_pencil_brush_vertex_color", "title": "Color",
             "closed": False, "data": brush, "when": col_when,
             "rows": colour_rows(U),
             "children": [
                 {"id": "VIEW3D_PT_tools_grease_pencil_brush_vertex_palette", "title": "Palette",
                  "closed": False, "data": P, "when": col_when,
                  "rows": [
                      {"id_picker": "palette", "text": "-", "new": "palette.new"},
                      {"palette": "palette", "when": "palette"},
                  ]},
             ]},
            {"id": "VIEW3D_PT_tools_grease_pencil_brush_vertex_falloff", "title": "Falloff",
             "closed": True, "data": brush, "when": both(brush, brush + ".curve_distance_falloff"),
             "rows": falloff_rows()},
            WORKSPACE,
        ],
    }


# ------------------------------------------------------------------------------------------------
# Output: one section per block, one row per line (as the built-in descriptions).

SECTION_ORDER = ["id", "title", "closed", "hide_header", "data", "data_type", "from", "when",
                 "header_prop", "header_preset"]


def dump_section(sec, indent):
    pad = " " * indent
    head = []
    for k in SECTION_ORDER:
        if k in sec:
            head.append("%s: %s" % (json.dumps(k), json.dumps(sec[k], ensure_ascii=False)))
    lines = [pad + "{", pad + "  " + ", ".join(head) + ","]
    rows = clean(sec.get("rows", []))
    tail = []
    if rows:
        body = (",\n").join(pad + "    " + json.dumps(r, ensure_ascii=False) for r in rows)
        tail.append(pad + '  "rows": [\n' + body + "\n" + pad + "  ]")
    else:
        tail.append(pad + '  "rows": []')
    if sec.get("children"):
        kids = ",\n".join(dump_section(c, indent + 4) for c in sec["children"])
        tail.append(pad + '  "children": [\n' + kids + "\n" + pad + "  ]")
    lines.append(",\n".join(tail))
    lines.append(pad + "}")
    return "\n".join(lines)


def dump(doc):
    secs = ",\n".join(dump_section(s, 4) for s in doc["sections"])
    return '{\n  "root": %s,\n  "sections": [\n%s\n  ]\n}\n' % (json.dumps(doc["root"]), secs)


# The active annotation layer (`gpl = context.active_annotation_layer`, tsys.py:188): Blender's
# own Python finds it (`py:` data; AnnotationLayer has a path, `layers["Note"]`). Its colour row
# and the layer pull-down (the TOPBAR_PT_annotation_layers popover's stand-in) show only with an
# active layer, as in Blender. The rows after it go into a header-less child of their own, so
# Blender's order holds.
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


FILES = {
    "properties_tool_sculpt_curves.json": sculpt_curves,
    "properties_tool_edit_grease_pencil.json": edit_grease_pencil,
    "properties_tool_paint_grease_pencil.json": paint_grease_pencil,
    "properties_tool_sculpt_grease_pencil.json": sculpt_grease_pencil,
    "properties_tool_weight_grease_pencil.json": weight_grease_pencil,
    "properties_tool_vertex_grease_pencil.json": vertex_grease_pencil,
}


def count(secs):
    s = r = 0
    for sec in secs:
        s += 1
        r += len(sec.get("rows", []))
        cs, cr = count(sec.get("children", []))
        s += cs
        r += cr
    return s, r


for name, fn in FILES.items():
    doc = fn()
    for sec in doc["sections"]:
        split_annotation(sec)
    text = dump(doc)
    assert json.loads(text) is not None
    with open(os.path.join(OUT, name), "w") as f:
        f.write(text)
    s, r = count(doc["sections"])
    print("%s: %d sections, %d rows" % (name, s, r))

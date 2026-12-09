"""Generates props_drafts/properties_freestyle.json (Blender's properties_freestyle.py)."""
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from jdump import dump  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "properties_freestyle.json")

ENG = "engine in {'BLENDER_EEVEE', 'BLENDER_WORKBENCH', 'CYCLES'}"
# ViewLayerFreestyleButtonsPanel.poll (properties_freestyle.py:59)
VL_POLL = "scene.render.use_freestyle and " + ENG
# ViewLayerFreestyleEditorButtonsPanel.poll (:76)
EDITOR = VL_POLL + " and view_layer.use_freestyle and view_layer.freestyle_settings.mode == 'EDITOR'"
VL_ACTIVE = "view_layer.use_freestyle"
LINESET = "view_layer.freestyle_settings.linesets.active"
LINESTYLE = LINESET + ".linestyle"
SEP = {"separator": True}
# The line style panels' first row (:548-552 and the same in each): the line set's name, an arrow,
# the line style's name, as labels (a label's `{path}` parts are read from Blender).
CRUMB = {"label": "{%s.name} \u203a {name}" % LINESET, "icon": "LINE_DATA"}


def W(*conds):
    return " and ".join(c for c in conds if c)


def act(rows, cond):
    """Blender's `layout.active = ...` over a whole panel."""
    out = []
    for r in rows:
        r = dict(r)
        if "separator" not in r and "label" not in r:
            r["active"] = W(cond, r.get("active")) if r.get("active") and r.get("active") != cond else cond
        out.append(r)
    return out


def P(name, text=None, **kw):
    d = {"prop": name}
    if text is not None:
        d["text"] = text
    d.update(kw)
    return d


sections = []

# RENDER_PT_freestyle (:24), Render tab, bl_order 10
sections.append({
    "id": "RENDER_PT_freestyle", "title": "Freestyle", "data": "scene.render", "closed": True,
    "header_prop": "use_freestyle", "when": ENG,
    "rows": act([
        P("line_thickness_mode", "Line Thickness Mode", expand=True),
        P("line_thickness", when="line_thickness_mode == 'ABSOLUTE'"),
    ], "use_freestyle"),
})

# VIEWLAYER_PT_freestyle (:132) with Edge Detection (:165) and Style Modules (:199)
module_card = {
    "id": "SHARIT_PT_freestyle_module", "title": "Style Module", "each": "modules",
    "each_context": "freestyle_module",
    "rows": act([
        P("use", "-"),
        P("script", "-"),
        {"operator": "scene.freestyle_module_open", "icon": "FILEBROWSER"},
        {"operator": "scene.freestyle_module_remove", "icon": "X"},
        {"operator": "scene.freestyle_module_move", "icon": "TRIA_UP", "props": {"direction": "UP"}},
        {"operator": "scene.freestyle_module_move", "icon": "TRIA_DOWN", "props": {"direction": "DOWN"}},
    ], VL_ACTIVE),
}
sections.append({
    "id": "VIEWLAYER_PT_freestyle", "title": "Freestyle", "data": "view_layer.freestyle_settings",
    "header_prop": "view_layer.use_freestyle", "header_active": "scene.render.use_freestyle",
    "when": VL_POLL,
    "rows": act([
        P("mode", "Control Mode"),
        P("use_view_map_cache", "View Map Cache"),
        P("as_render_pass", "As Render Pass"),
    ], VL_ACTIVE),
    "children": [
        {"id": "VIEWLAYER_PT_freestyle_edge_detection", "title": "Edge Detection", "rows": act([
            P("crease_angle"),
            P("use_culling"),
            P("use_smoothness"),
            P("use_material_boundaries", when="mode == 'SCRIPT'"),
            P("use_ridges_and_valleys", when="mode == 'SCRIPT'"),
            P("use_suggestive_contours", when="mode == 'SCRIPT'"),
            P("sphere_radius"),
            P("kr_derivative_epsilon"),
        ], VL_ACTIVE)},
        {"id": "VIEWLAYER_PT_freestyle_style_modules", "title": "Style Modules", "when": "mode == 'SCRIPT'",
         "rows": act([{"operator": "scene.freestyle_module_add", "text": "Add"}], VL_ACTIVE),
         "children": [module_card]},
    ],
})

# VIEWLAYER_PT_freestyle_lineset (:240) and its sub-panels (:306-461)
EDGE_TYPES = ["silhouette", "crease", "border", "edge_mark", "contour", "external_contour",
              "material_boundary", "suggestive_contour", "ridge_valley"]
edge_rows = []
for i, e in enumerate(EDGE_TYPES):
    r = P("select_" + e)
    if i == 0:
        r["heading"] = "Type"
    r["trailing"] = [{"prop": "exclude_" + e, "icon_on": "X", "icon_off": "X", "name": "Exclude"}]
    edge_rows.append(r)

sections.append({
    "id": "VIEWLAYER_PT_freestyle_lineset", "title": "Freestyle Line Set", "data": "view_layer.freestyle_settings",
    "when": EDITOR,
    "rows": [
        {"list": "linesets", "text": "Line Sets", "active": "linesets.active_index",
         "toggles": [{"prop": "show_render", "icon_on": "RESTRICT_RENDER_OFF", "icon_off": "RESTRICT_RENDER_ON", "name": "Render"}],
         "add": "scene.freestyle_lineset_add", "remove": "scene.freestyle_lineset_remove",
         "menu": "RENDER_MT_lineset_context_menu", "move": "scene.freestyle_lineset_move", "move_prop": "direction"},
        {"id_picker": "linesets.active.linestyle", "text": "-", "new": "scene.freestyle_linestyle_new", "when": "linesets.active"},
        P("linesets.active.select_by_image_border", "Image Border", heading="Select by", when="linesets.active"),
    ],
    "children": [
        {"id": "VIEWLAYER_PT_freestyle_lineset_visibilty", "title": "Visibility", "data": LINESET,
         "header_prop": "select_by_visibility", "when": "linestyle",
         "rows": act([
             P("visibility", "Type"),
             P("qi_start", when="visibility == 'RANGE'"),
             P("qi_end", when="visibility == 'RANGE'"),
         ], "select_by_visibility")},
        {"id": "VIEWLAYER_PT_freestyle_lineset_edgetype", "title": "Edge Type", "data": LINESET,
         "header_prop": "select_by_edge_types", "when": "linestyle",
         "rows": act([
             P("edge_type_negation", "Negation", expand=True),
             P("edge_type_combination", "Combination", expand=True),
         ] + edge_rows, "select_by_edge_types")},
        {"id": "VIEWLAYER_PT_freestyle_lineset_facemarks", "title": "Face Marks", "data": LINESET, "closed": True,
         "header_prop": "select_by_face_marks", "when": "linestyle",
         "rows": act([
             P("face_mark_negation", "Negation", expand=True),
             P("face_mark_condition", "Condition", expand=True),
         ], "select_by_face_marks")},
        {"id": "VIEWLAYER_PT_freestyle_lineset_collection", "title": "Collection", "data": LINESET, "closed": True,
         "header_prop": "select_by_collection", "when": "linestyle",
         "rows": act([
             P("collection", "Line Set Collection"),
             P("collection_negation", "Negation", expand=True),
         ], "select_by_collection")},
    ],
})

# VIEWLAYER_PT_freestyle_linestyle_strokes (:527) and sub-panels (:558-760)
sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_strokes", "title": "Freestyle Strokes", "data": LINESTYLE,
    "closed": True, "when": EDITOR,
    "rows": [CRUMB] + act([P("caps")], VL_ACTIVE),
    "children": [
        {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_chaining", "title": "Chaining", "header_prop": "use_chaining",
         "rows": act([
             P("chaining", "Method", expand=True),
             P("rounds", when="chaining == 'SKETCHY'"),
             P("use_same_object"),
         ], "use_chaining")},
        {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_splitting", "title": "Splitting", "closed": True,
         "rows": [
             P("angle_min", "Min 2D Angle", leading="use_angle_min"),
             P("angle_max", "Max 2D Angle", leading="use_angle_max"),
             P("split_length", "2D Length", leading="use_split_length"),
             P("material_boundary"),
         ],
         "children": [
             {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_splitting_pattern", "title": "Split Pattern",
              "closed": True, "header_prop": "use_split_pattern",
              "rows": act([
                  P("split_dash1", "Dash 1"), P("split_dash2", "2"), P("split_dash3", "3"),
                  P("split_gap1", "Gap 1"), P("split_gap2", "2"), P("split_gap3", "3"),
              ], "use_split_pattern")},
         ]},
        {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_sorting", "title": "Sorting", "closed": True,
         "header_prop": "use_sorting",
         "rows": act([
             P("sort_key"),
             P("integration_type", active="sort_key in {'DISTANCE_FROM_CAMERA', 'PROJECTED_X', 'PROJECTED_Y'}"),
             P("sort_order", "Sort Order", expand=True),
         ], "use_sorting")},
        {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_selection", "title": "Selection", "closed": True,
         "rows": [
             P("length_min", "Min 2D Length", leading="use_length_min"),
             P("length_max", "Max 2D Length", leading="use_length_max"),
             P("chain_count", "Chain Count", leading="use_chain_count"),
         ]},
        {"id": "VIEWLAYER_PT_freestyle_linestyle_strokes_dashedline", "title": "Dashed Line", "closed": True,
         "header_prop": "use_dashed_line",
         "rows": act([
             P("dash1", "Dash 1"), P("dash2", "2"), P("dash3", "3"),
             P("gap1", "Gap 1"), P("gap2", "2"), P("gap3", "3"),
         ], "use_dashed_line")},
    ],
})


# Line style modifiers (draw_modifier_box_header :465, draw_modifier_common :496, ramp :502, curve :510)
def header_rows():
    return [
        P("name", "-"),
        P("use", icon="RESTRICT_RENDER_OFF"),
        {"operator": "scene.freestyle_modifier_copy", "icon": "DUPLICATE"},
        {"operator": "scene.freestyle_modifier_move", "icon": "TRIA_UP", "props": {"direction": "UP"}},
        {"operator": "scene.freestyle_modifier_move", "icon": "TRIA_DOWN", "props": {"direction": "DOWN"}},
        {"operator": "scene.freestyle_modifier_remove", "icon": "X"},
    ]


def common():
    return [P("blend", "Blend Mode"), P("influence", slider=True)]


def ramp(t, has_range):
    rows = [{"ramp": "color_ramp", "when": t}]
    if has_range:
        rows += [P("range_min", "Range Min", when=t), P("range_max", "Max", when=t)]
    return rows


def curve(t, has_range, has_value):
    rows = [P("mapping", "Mapping", when=t),
            P("invert", when=W(t, "mapping == 'LINEAR'"))]
    if has_range:
        rows += [P("range_min", "Range Min", when=t), P("range_max", "Max", when=t)]
    if has_value:
        rows += [P("value_min", "Value Min", when=t), P("value_max", "Max", when=t)]
    rows.append({"curve": "curve", "when": W(t, "mapping == 'CURVE'")})
    return rows


SMOOTH_ERR = {"label": "Enable Face Smoothness to use this modifier", "icon": "STATUS_ERROR"}


def smooth_err(t):
    return dict(SMOOTH_ERR, when=W(t, "not view_layer.freestyle_settings.use_smoothness"))


def T(name):
    return "type == '%s'" % name


# Color (:767)
color_rows = header_rows() + common()
color_rows += ramp(T("ALONG_STROKE"), False)
color_rows += [P("target", when=T("DISTANCE_FROM_OBJECT"))] + ramp(T("DISTANCE_FROM_OBJECT"), True)
color_rows += ramp(T("DISTANCE_FROM_CAMERA"), True)
mat_rgb = "material_attribute in {'LINE', 'DIFF', 'SPEC'}"
color_rows += [
    P("material_attribute", "Material Attribute", when=T("MATERIAL")),
    P("use_ramp", when=T("MATERIAL"), active=mat_rgb),
    {"ramp": "color_ramp", "when": W(T("MATERIAL"), "(not (%s) or use_ramp)" % mat_rgb)},
]
color_rows += ramp(T("TANGENT"), False)
color_rows += [P("amplitude", when=T("NOISE")), P("period", when=T("NOISE")), P("seed", when=T("NOISE"))] + ramp(T("NOISE"), False)
color_rows += [P("angle_min", "Angle Min", when=T("CREASE_ANGLE")), P("angle_max", "Max", when=T("CREASE_ANGLE"))] + ramp(T("CREASE_ANGLE"), False)
color_rows += [P("curvature_min", "Curvature Min", when=T("CURVATURE_3D")), P("curvature_max", "Max", when=T("CURVATURE_3D"))] + \
    ramp(T("CURVATURE_3D"), False) + [smooth_err(T("CURVATURE_3D"))]

# Alpha (:869)
alpha_rows = header_rows() + common()
alpha_rows += curve(T("ALONG_STROKE"), False, False)
alpha_rows += [P("target", when=T("DISTANCE_FROM_OBJECT"))] + curve(T("DISTANCE_FROM_OBJECT"), True, False)
alpha_rows += curve(T("DISTANCE_FROM_CAMERA"), True, False)
alpha_rows += [P("material_attribute", "Material Attribute", when=T("MATERIAL"))] + curve(T("MATERIAL"), False, False)
alpha_rows += curve(T("TANGENT"), False, False)
alpha_rows += [P("amplitude", when=T("NOISE")), P("period", when=T("NOISE")), P("seed", when=T("NOISE"))] + curve(T("NOISE"), False, False)
alpha_rows += [P("angle_min", "Angle Min", when=T("CREASE_ANGLE")), P("angle_max", "Max", when=T("CREASE_ANGLE"))] + curve(T("CREASE_ANGLE"), False, False)
alpha_rows += curve(T("CURVATURE_3D"), False, False) + \
    [P("curvature_min", "Curvature Min", when=T("CURVATURE_3D")), P("curvature_max", "Max", when=T("CURVATURE_3D")), smooth_err(T("CURVATURE_3D"))]

# Thickness (:961)
thick_rows = header_rows() + common()
thick_rows += curve(T("ALONG_STROKE"), False, True)
thick_rows += [P("target", when=T("DISTANCE_FROM_OBJECT"))] + curve(T("DISTANCE_FROM_OBJECT"), True, True)
thick_rows += curve(T("DISTANCE_FROM_CAMERA"), True, True)
thick_rows += [P("material_attribute", "Material Attribute", when=T("MATERIAL"))] + curve(T("MATERIAL"), False, True)
thick_rows += [P("orientation", when=T("CALLIGRAPHY")),
               P("thickness_min", "Thickness Min", when=T("CALLIGRAPHY")), P("thickness_max", "Max", when=T("CALLIGRAPHY"))]
thick_rows += [P("thickness_min", "Thickness Min", when=T("TANGENT")), P("thickness_max", "Max", when=T("TANGENT"))] + \
    curve(T("TANGENT"), False, False)
thick_rows += [P("amplitude", when=T("NOISE")), P("period", when=T("NOISE")),
               P("seed", when=T("NOISE")), P("use_asymmetric", when=T("NOISE"))]
thick_rows += [P("thickness_min", "Thickness Min", when=T("CREASE_ANGLE")), P("thickness_max", "Max", when=T("CREASE_ANGLE")),
               P("angle_min", "Angle Min", when=T("CREASE_ANGLE")), P("angle_max", "Max", when=T("CREASE_ANGLE"))] + \
    curve(T("CREASE_ANGLE"), False, False)
thick_rows += [P("thickness_min", "Thickness Min", when=T("CURVATURE_3D")), P("thickness_max", "Max", when=T("CURVATURE_3D")),
               P("curvature_min", when=T("CURVATURE_3D")), P("curvature_max", when=T("CURVATURE_3D"))] + \
    curve(T("CURVATURE_3D"), False, False) + [smooth_err(T("CURVATURE_3D"))]

# Geometry (:1085)
geo_rows = header_rows()
geo_rows += [P("sampling", when=T("SAMPLING"))]
geo_rows += [P("error", when=T("BEZIER_CURVE"))]
geo_rows += [P("wavelength", when=T("SINUS_DISPLACEMENT")), P("amplitude", when=T("SINUS_DISPLACEMENT")),
             P("phase", when=T("SINUS_DISPLACEMENT"))]
geo_rows += [P("amplitude", when=T("SPATIAL_NOISE")), P("scale", when=T("SPATIAL_NOISE")), P("octaves", when=T("SPATIAL_NOISE")),
             P("smooth", when=T("SPATIAL_NOISE")), P("use_pure_random", when=T("SPATIAL_NOISE"))]
for t in ("PERLIN_NOISE_1D", "PERLIN_NOISE_2D"):
    geo_rows += [P("frequency", when=T(t)), P("amplitude", when=T(t)), P("seed", when=T(t)),
                 P("octaves", when=T(t)), P("angle", when=T(t))]
geo_rows += [P("backbone_length", when=T("BACKBONE_STRETCHER"))]
geo_rows += [P("tip_length", when=T("TIP_REMOVER"))]
geo_rows += [P("error", when=T("POLYGONIZATION"))]
geo_rows += [P("offset", when=T("GUIDING_LINES"))]
circ = "shape in {'CIRCLES', 'ELLIPSES'}"
geo_rows += [P("shape", expand=True, when=T("BLUEPRINT")), P("rounds", when=T("BLUEPRINT")),
             P("random_radius", "Random Radius", when=W(T("BLUEPRINT"), circ)),
             P("random_center", "Center", when=W(T("BLUEPRINT"), circ)),
             P("backbone_length", "Backbone Length", when=W(T("BLUEPRINT"), "shape == 'SQUARES'")),
             P("random_backbone", "Randomness", when=W(T("BLUEPRINT"), "shape == 'SQUARES'"))]
geo_rows += [P("start", when=T("2D_OFFSET")), P("end", when=T("2D_OFFSET")),
             P("x", when=T("2D_OFFSET")), P("y", when=T("2D_OFFSET"))]
geo_rows += [P("pivot", when=T("2D_TRANSFORM")),
             P("pivot_u", slider=True, when=W(T("2D_TRANSFORM"), "pivot == 'PARAM'")),
             P("pivot_x", "Pivot X", when=W(T("2D_TRANSFORM"), "pivot == 'ABSOLUTE'")),
             P("pivot_y", "Y", when=W(T("2D_TRANSFORM"), "pivot == 'ABSOLUTE'")),
             P("scale_x", "Scale X", when=T("2D_TRANSFORM")), P("scale_y", "Y", when=T("2D_TRANSFORM")),
             P("angle", when=T("2D_TRANSFORM"))]
geo_rows += [P("tolerance", when=T("SIMPLIFICATION"))]


def mod_card(kind, title, rows):
    return {"id": "SHARIT_PT_freestyle_%s_modifier" % kind, "title": title,
            "each": "%s_modifiers" % kind, "each_context": "modifier", "rows": rows}


sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_color", "title": "Freestyle Color", "data": LINESTYLE, "closed": True,
    "when": EDITOR,
    "rows": [CRUMB] + act([
        P("color", "Base Color"),
        {"operator": "scene.freestyle_color_modifier_add", "enum_menu": "type", "text": "Add Modifier"},
    ], VL_ACTIVE),
    "children": [mod_card("color", "Color Modifier", act(color_rows, VL_ACTIVE))],
})
sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_alpha", "title": "Freestyle Alpha", "data": LINESTYLE, "closed": True,
    "when": EDITOR,
    "rows": [CRUMB] + act([
        P("alpha", "Base Transparency", slider=True),
        {"operator": "scene.freestyle_alpha_modifier_add", "enum_menu": "type", "text": "Add Modifier"},
    ], VL_ACTIVE),
    "children": [mod_card("alpha", "Alpha Modifier", act(alpha_rows, VL_ACTIVE))],
})
thick_pos = "chaining == 'PLAIN' and use_same_object"
sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_thickness", "title": "Freestyle Thickness", "data": LINESTYLE,
    "closed": True, "when": EDITOR,
    "rows": [CRUMB] + act([
        P("thickness", "Base Thickness"),
        P("thickness_position", active=thick_pos),
        P("thickness_ratio", slider=True, when="thickness_position == 'RELATIVE'", active=thick_pos),
        {"operator": "scene.freestyle_thickness_modifier_add", "enum_menu": "type", "text": "Add Modifier"},
    ], VL_ACTIVE),
    "children": [mod_card("thickness", "Thickness Modifier", act(thick_rows, VL_ACTIVE))],
})
sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_geometry", "title": "Freestyle Geometry", "data": LINESTYLE,
    "closed": True, "when": EDITOR,
    "rows": [CRUMB] + act([
        {"operator": "scene.freestyle_geometry_modifier_add", "enum_menu": "type", "text": "Add Modifier"},
    ], VL_ACTIVE),
    "children": [mod_card("geometry", "Geometry Modifier", act(geo_rows, VL_ACTIVE))],
})
# VIEWLAYER_PT_freestyle_linestyle_texture (:1215)
sections.append({
    "id": "VIEWLAYER_PT_freestyle_linestyle_texture", "title": "Freestyle Texture", "data": LINESTYLE,
    "closed": True, "when": EDITOR,
    "rows": [CRUMB] + act([
        P("use_nodes"),
        P("texture_spacing", "Spacing Along Stroke", slider=True),
        {"id_picker": "active_texture", "text": "-", "new": "texture.new"},
    ], VL_ACTIVE),
})
# VIEWLAYER_PT_freestyle_animation (:1253): ViewLayerFreestyleButtonsPanel's poll (no line style
# needed); PropertiesAnimationMixin's draw for the active line set's line style.
ad = "freestyle_settings.linesets.active.linestyle.animation_data"
sections.append({
    "id": "VIEWLAYER_PT_freestyle_animation", "title": "Freestyle Animation", "data": "view_layer",
    "closed": True, "when": VL_POLL,
    "rows": [
        {"prop": ad + ".action", "text": "Action", "when": ad},
        {"prop": ad + ".action_slot", "text": "Slot", "when": "%s and %s.action" % (ad, ad)},
        {"label": "No animation yet: insert a keyframe to make an Action.",
         "when": "freestyle_settings.linesets.active.linestyle and not " + ad},
        {"label": "No animatable data-block, please report as bug", "icon": "STATUS_ERROR",
         "when": "not freestyle_settings.linesets.active.linestyle"},
    ],
})
# MATERIAL_PT_freestyle_line (:1290), Material tab
sections.append({
    "id": "MATERIAL_PT_freestyle_line", "title": "Freestyle Line", "data": "object.active_material",
    "closed": True, "when": "scene.render.use_freestyle and " + ENG,
    "rows": [
        P("line_color"),
        P("line_priority", "Priority"),
    ],
})

doc = {"root": "view_layer", "sections": sections}
text = dump(doc)
with open(OUT, "w") as fh:
    fh.write(text)


def count(secs):
    return sum(1 + count(s.get("children", [])) for s in secs)


def nrows(secs):
    return sum(len(s.get("rows", [])) + nrows(s.get("children", [])) for s in secs)


print("wrote %s: %d bytes, %d sections, %d rows" % (OUT, len(text), count(sections), nrows(sections)))

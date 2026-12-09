"""Writes the Data tab drafts for the other object types (one row per line). Plain Python, no
Blender. Run: python3 gen_data_drafts.py <this folder>

Source: scripts/startup/bl_ui/properties_data_{empty,lattice,speaker,lightprobe,curves,
pointcloud,volume,metaball}.py (Blender 5.3). Panel order is Blender's: the `classes` tuple, the
Animation panel (bl_order 999) and Custom Properties (bl_order 1000) last, children under their
parents in registration order. Texts equal to the RNA name are left out.
"""
import json
import os
import sys

OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))

# COMPAT_ENGINES {'BLENDER_RENDER', 'BLENDER_EEVEE', 'BLENDER_WORKBENCH'}: Cycles adds itself to
# every panel naming BLENDER_RENDER (intern/cycles/blender/addon/ui.py, get_panels), as the
# camera and light sets have it.
E_ALL = "engine in {'BLENDER_EEVEE', 'BLENDER_WORKBENCH', 'CYCLES'}"
E_RENDER_EEVEE = "engine in {'BLENDER_EEVEE', 'CYCLES'}"  # {'BLENDER_RENDER', 'BLENDER_EEVEE'}
E_RENDER = "engine == 'CYCLES'"  # {'BLENDER_RENDER'}
E_EEVEE = "engine == 'BLENDER_EEVEE'"


def r(**kw):
    """A row; Python keywords spelled with a trailing _."""
    return {k.rstrip('_'): v for k, v in kw.items()}


def sep(**kw):
    return r(separator=True, **kw)


def both(a, b):
    """`a and b`, either may be empty."""
    if a and b:
        return f"{a} and {b}"
    return a or b


def with_cond(rows, key, cond):
    """Adds `cond` to each row's `key` (Blender's `layout.active` / `enabled` on a whole panel)."""
    out = []
    for row in rows:
        row = dict(row)
        if not row.get("separator") and "label" not in row:
            row[key] = f"({cond}) and ({row[key]})" if key in row else cond
        out.append(row)
    return out


def anim_rows(prefix="", when=""):
    """Blender's `draw_action_and_slot_selector_for_id`, as the camera, light and curve sets
    write it."""
    p = prefix + "animation_data"
    return [
        r(prop=p + ".action", text="Action", when=both(when, p)),
        r(prop=p + ".action_slot", text="Slot", when=both(when, f"{p} and {p}.action")),
        r(label="No animation yet: insert a keyframe to make an Action.",
          when=both(when, "not " + p)),
    ]


def context_section(sid, when):
    """`DATA_PT_context_*`: `template_ID(ob, "data")` (the pinned-ID branch, `template_ID(space,
    "pin_id")`, is left out as in the other sets)."""
    return {"id": sid, "hide_header": True, "when": when, "rows": [r(id_picker="data", text="-")]}


def anim_section(sid, when, rows=None):
    return {"id": sid, "title": "Animation", "closed": True, "data": "object.data", "when": when,
            "rows": rows if rows is not None else anim_rows()}


def custom_section(sid, when):
    return {"id": sid, "title": "Custom Properties", "closed": True, "data": "object.data",
            "when": when,
            "rows": [r(operator="wm.properties_add", text="New", icon="ADD",
                       props={"data_path": "object.data"}),
                     r(auto="custom")]}


def attributes_row(menu, detail):
    """`template_list(..., "attributes", ..., "active_index", rows=3)` and its column: the add
    menu (only its Custom... item, `geometry.attribute_add`), Remove, the specials menu. The UI
    list's `filter_items` hides internal attributes; its row shows the name and `detail`
    (Curves: domain and type; PointCloud: type)."""
    return r(list="attributes", text="Attributes", active="attributes.active_index", rows=3,
             detail=detail, item_when="not is_internal",
             add="geometry.attribute_add", remove="geometry.attribute_remove", menu=menu)


SETS = {}

# ---------------------------------------------------------------- properties_data_empty.py
T = "object.type == 'EMPTY'"
IMG = "empty_display_type == 'IMAGE'"
SETS["properties_data_empty"] = {
    "root": "object",
    # An empty has no data: the tab is the object's own (Blender's poll: `ob.type == 'EMPTY'`).
    "needs": "object",
    "sections": [
        {"id": "DATA_PT_empty", "title": "Empty", "when": T, "rows": [
            r(prop="empty_display_type", text="Display As"),
            r(prop="empty_display_size", text="Size"),
            r(prop="empty_image_offset", index=0, text="Offset X", when=IMG),
            r(prop="empty_image_offset", index=1, text="Y", when=IMG),
            r(prop="empty_image_depth", text="Depth", expand=True, when=IMG,
              enabled="not show_in_front"),
            r(prop="empty_image_side", text="Side", expand=True, when=IMG),
            r(prop="show_empty_image_orthographic", text="Orthographic", heading="Show In",
              when=IMG),
            r(prop="show_empty_image_perspective", text="Perspective", when=IMG),
            r(prop="show_empty_image_only_axis_aligned", text="Only Axis Aligned", when=IMG),
            r(prop="color", index=3, text="Opacity", leading="use_empty_image_alpha",
              slider=True, when=IMG),
        ]},
        {"id": "DATA_PT_empty_image", "title": "Image", "when": both(T, IMG), "rows": [
            r(id_picker="data", open="image.open", unlink="object.unlink_data"),
        ]},
    ],
}

# ---------------------------------------------------------------- properties_data_lattice.py
T = "object.type == 'LATTICE'"
SETS["properties_data_lattice"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_lattice", T),
        {"id": "DATA_PT_lattice", "title": "Lattice", "data": "object.data", "when": T, "rows": [
            r(prop="points_u", text="Resolution U"),
            r(prop="points_v", text="V"),
            r(prop="points_w", text="W"),
            sep(),
            r(prop="interpolation_type_u", text="Interpolation U"),
            r(prop="interpolation_type_v", text="V"),
            r(prop="interpolation_type_w", text="W"),
            sep(),
            r(prop="use_outside"),
            sep(),
            r(prop="vertex_group", search="object.vertex_groups"),
        ]},
        anim_section("DATA_PT_lattice_animation", T,
                     [r(label="Lattice")] + anim_rows()
                     + [r(label="Shape Keys", when="shape_keys")]
                     + anim_rows("shape_keys.", "shape_keys")),
        custom_section("DATA_PT_custom_props_lattice", T),
    ],
}

# ---------------------------------------------------------------- properties_data_speaker.py
T = both("object.type == 'SPEAKER'", E_ALL)
SETS["properties_data_speaker"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_speaker", T),
        {"id": "DATA_PT_speaker", "title": "Sound", "data": "object.data", "when": T, "rows": [
            r(id_picker="sound", open="sound.open_mono"),
            r(prop="muted"),
            r(prop="volume", slider=True, active="not muted"),
            r(prop="pitch", active="not muted"),
        ]},
        {"id": "DATA_PT_distance", "title": "Distance", "closed": True, "data": "object.data",
         "when": T, "rows": with_cond([
             r(prop="volume_min", slider=True, text="Volume Min"),
             r(prop="volume_max", slider=True, text="Max"),
             r(prop="attenuation"),
             sep(),
             r(prop="distance_max", text="Max Distance"),
             r(prop="distance_reference", text="Distance Reference"),
         ], "active", "not muted")},
        {"id": "DATA_PT_cone", "title": "Cone", "closed": True, "data": "object.data",
         "when": T, "rows": with_cond([
             r(prop="cone_angle_outer", text="Angle Outer"),
             r(prop="cone_angle_inner", text="Inner"),
             sep(),
             r(prop="cone_volume_outer", slider=True),
         ], "active", "not muted")},
        anim_section("DATA_PT_speaker_animation", T),
        custom_section("DATA_PT_custom_props_speaker", T),
    ],
}

# ---------------------------------------------------------------- properties_data_lightprobe.py
LP = "object.type == 'LIGHT_PROBE'"
SPH, PLA, VOL = "type == 'SPHERE'", "type == 'PLANE'", "type == 'VOLUME'"
SETS["properties_data_lightprobe"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_lightprobe", both(LP, E_RENDER_EEVEE)),
        {"id": "DATA_PT_lightprobe", "title": "Probe", "data": "object.data",
         "when": both(LP, E_RENDER), "rows": [
             # VOLUME
             r(prop="influence_distance", text="Distance", when=VOL),
             r(prop="falloff", when=VOL),
             r(prop="intensity", when=VOL),
             r(prop="resolution_x", text="Resolution X", when=VOL),
             r(prop="resolution_y", text="Y", when=VOL),
             r(prop="resolution_z", text="Z", when=VOL),
             # PLANE
             r(prop="influence_distance", text="Distance", when=PLA),
             r(prop="falloff", when=PLA),
             # else (SPHERE)
             r(prop="influence_type", when=SPH),
             r(prop="influence_distance", text="Radius",
               when=f"{SPH} and influence_type == 'ELIPSOID'"),
             r(prop="influence_distance", text="Size",
               when=f"{SPH} and influence_type != 'ELIPSOID'"),
             r(prop="falloff", when=SPH),
             r(prop="intensity", when=SPH),
             r(prop="clip_start", text="Clipping Offset", when=PLA),
             r(prop="clip_start", text="Clipping Start", when="type != 'PLANE'"),
             r(prop="clip_end", text="End", when="type != 'PLANE'"),
         ],
         "children": [
             {"id": "DATA_PT_lightprobe_visibility", "title": "Visibility", "rows": [
                 r(prop="visibility_buffer_bias", text="Bias", when=VOL),
                 r(prop="visibility_bleed_bias", text="Bleed Bias", when=VOL),
                 r(prop="visibility_blur", text="Blur", when=VOL),
                 r(prop="visibility_collection",
                   trailing=[{"prop": "invert_visibility_collection",
                              "icon_on": "ARROW_LEFTRIGHT", "icon_off": "ARROW_LEFTRIGHT",
                              "name": "Invert Collection"}]),
             ]},
         ]},
        {"id": "DATA_PT_lightprobe_eevee", "title": "Probe", "data": "object.data",
         "when": both(LP, E_EEVEE), "rows": [
             r(prop="intensity", when=VOL),
             sep(when=VOL),
             r(prop="normal_bias", when=VOL),
             r(prop="view_bias", when=VOL),
             r(prop="facing_bias", when=VOL),
             sep(when=VOL),
             r(prop="validity_threshold", when=VOL),
             r(prop="dilation_threshold", when=VOL),
             r(prop="dilation_radius", text="Radius", when=VOL),
             sep(when=VOL),
             r(prop="influence_type", when=SPH),
             r(prop="influence_distance", text="Radius",
               when=f"{SPH} and influence_type == 'ELIPSOID'"),
             r(prop="influence_distance", text="Size",
               when=f"{SPH} and influence_type != 'ELIPSOID'"),
             r(prop="falloff", when=SPH),
             r(prop="influence_distance", text="Distance", when=PLA),
             r(prop="parallax_distance", text="Parallax", when=PLA),
         ]},
        {"id": "DATA_PT_lightprobe_capture", "title": "Capture", "data": "object.data",
         "when": both(LP, E_EEVEE) + " and object.data.type in {'SPHERE', 'PLANE'}", "rows": [
             r(prop="clip_start", text="Clipping Start", when=SPH),
             r(prop="clip_end", text="End", when=SPH),
             r(prop="clip_start", text="Clipping Offset", when=PLA),
         ]},
        {"id": "DATA_PT_lightprobe_bake", "title": "Bake", "data": "object.data",
         "when": both(LP, E_EEVEE) + " and object.data.type == 'VOLUME'", "rows": [
             r(buttons=[
                 r(operator="object.lightprobe_cache_bake", props={"subset": "ACTIVE"}),
                 r(operator="object.lightprobe_cache_free", text="-", icon="TRASH",
                   props={"subset": "ACTIVE"}),
             ]),
         ],
         "children": [
             {"id": "DATA_PT_lightprobe_bake_resolution", "title": "Resolution", "rows": [
                 r(prop="resolution_x", text="Resolution X"),
                 r(prop="resolution_y", text="Y"),
                 r(prop="resolution_z", text="Z"),
                 r(prop="bake_samples"),
                 r(prop="surfel_density"),
             ]},
             {"id": "DATA_PT_lightprobe_bake_capture", "title": "Capture", "rows": [
                 r(prop="capture_distance", text="Distance"),
                 r(prop="capture_world", text="World", heading="Contributions"),
                 r(prop="capture_indirect", text="Indirect Light"),
                 r(prop="capture_emission", text="Emission"),
             ],
              "children": [
                  {"id": "DATA_PT_lightprobe_bake_clamping", "title": "Clamping", "closed": True,
                   "rows": [
                       r(prop="clamp_direct", text="Direct Light"),
                       r(prop="clamp_indirect", text="Indirect Light"),
                   ]},
                  {"id": "DATA_PT_lightprobe_bake_offset", "title": "Offset", "closed": True,
                   "rows": [
                       r(prop="surface_bias"),
                       r(prop="escape_bias"),
                   ]},
              ]},
         ]},
        {"id": "DATA_PT_lightprobe_parallax", "title": "Custom Parallax", "closed": True,
         "data": "object.data",
         "when": both(LP, E_RENDER_EEVEE) + " and object.data.type == 'SPHERE'",
         "header_prop": "use_custom_parallax", "rows": with_cond([
             r(prop="parallax_type"),
             r(prop="parallax_distance", text="Radius", when="parallax_type == 'ELIPSOID'"),
             r(prop="parallax_distance", text="Size", when="parallax_type != 'ELIPSOID'"),
         ], "active", "use_custom_parallax")},
        {"id": "DATA_PT_lightprobe_display", "title": "Viewport Display", "closed": True,
         "data": "object.data", "when": both(LP, E_RENDER), "rows": [
             r(prop="object.empty_display_size", text="Arrow Size", when=PLA),
             r(prop="show_influence", when=PLA),
             r(prop="show_influence", when="type in {'VOLUME', 'SPHERE'}"),
             r(prop="show_clip", when="type in {'VOLUME', 'SPHERE'}"),
             r(prop="show_parallax", when=SPH, active="use_custom_parallax"),
         ]},
        {"id": "DATA_PT_lightprobe_display_eevee", "title": "Viewport Display", "closed": True,
         "data": "object.data", "when": both(LP, E_EEVEE), "rows": [
             r(prop="data_display_size", text="Size", heading="Data", leading="use_data_display",
               slider=True, when="type in {'VOLUME', 'SPHERE'}"),
             r(prop="show_clip", when="type in {'VOLUME', 'SPHERE'}"),
             r(prop="show_influence", when="type in {'VOLUME', 'SPHERE'}"),
             r(prop="show_parallax", when=SPH, active="use_custom_parallax"),
             r(prop="object.empty_display_size", text="Arrow Size", when=PLA),
             r(prop="use_data_display", text="Capture", when=PLA),
             r(prop="show_influence", when=PLA),
         ]},
        anim_section("DATA_PT_lightprobe_animation", both(LP, E_EEVEE)),
    ],
}

# ---------------------------------------------------------------- properties_data_curves.py
T = both("object.type == 'CURVES'", E_ALL)
SETS["properties_data_curves"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_curves", T),
        {"id": "DATA_PT_CURVES_attributes", "title": "Attributes", "data": "object.data",
         "when": T, "rows": [attributes_row("CURVES_MT_attribute_context_menu", ["domain", "data_type"])]},
        {"id": "DATA_PT_curves_surface", "title": "Surface", "data": "object.data", "when": T,
         "rows": [
             r(prop="surface"),
             r(prop="surface_uv_map", text="UV Map", icon="GROUP_UVS",
               search="surface.data.uv_layers", when="surface"),
             r(prop="surface_uv_map", text="UV Map", when="not surface", active="surface"),
         ]},
        anim_section("DATA_PT_curves_animation", T),
        custom_section("DATA_PT_custom_props_curves", T),
    ],
}

# ---------------------------------------------------------------- properties_data_pointcloud.py
T = both("object.type == 'POINTCLOUD'", E_ALL)
SETS["properties_data_pointcloud"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_pointcloud", T),
        {"id": "DATA_PT_pointcloud_type", "title": "Type", "closed": True, "data": "object.data",
         "when": T, "rows": [r(prop="type")]},
        {"id": "DATA_PT_pointcloud_attributes", "title": "Attributes", "data": "object.data",
         "when": T, "rows": [attributes_row("POINTCLOUD_MT_attribute_context_menu", ["data_type"])]},
        custom_section("DATA_PT_custom_props_pointcloud", T),
    ],
}

# ---------------------------------------------------------------- properties_data_volume.py
T = both("object.type == 'VOLUME'", E_ALL)
CY = "engine == 'CYCLES'"
SETS["properties_data_volume"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_volume", T),
        {"id": "DATA_PT_volume_grids", "title": "Grids", "data": "object.data", "when": T,
         "rows": [
             r(list="grids", active="grids.active_index", rows=3, detail=["data_type"]),
         ]},
        {"id": "DATA_PT_volume_file", "title": "OpenVDB File", "data": "object.data", "when": T,
         "rows": [
             r(prop="filepath", text="-"),
             r(prop="is_sequence", when="filepath"),
             r(prop="frame_duration", text="Frames", when="filepath and is_sequence"),
             r(prop="frame_start", text="Start", when="filepath and is_sequence"),
             r(prop="frame_offset", text="Offset", when="filepath and is_sequence"),
             r(prop="sequence_mode", text="Mode", when="filepath and is_sequence"),
         ]},
        {"id": "DATA_PT_volume_viewport_display", "title": "Viewport Display",
         "data": "object.data", "when": T, "rows": [
             r(prop="display.wireframe_type"),
             r(prop="display.wireframe_detail", text="Detail",
               active="display.wireframe_type in {'BOXES', 'POINTS'}"),
             r(prop="display.density"),
             r(prop="display.interpolation_method"),
         ],
         "children": [
             # bl_label "": the header is the check box with its RNA name ("Slice").
             {"id": "DATA_PT_volume_viewport_display_slicing", "title": "Slice",
              "header_prop": "display.use_slice", "rows": with_cond([
                  r(prop="display.slice_axis"),
                  r(prop="display.slice_depth"),
              ], "active", "display.use_slice")},
         ]},
        {"id": "DATA_PT_volume_render", "title": "Render", "data": "object.data", "when": T,
         "rows": [
             r(prop="render.space"),
             r(prop="render.step_size", when=CY),
             r(prop="render.clipping", when=CY),
             r(prop="render.precision", when=CY),
             r(prop="velocity_grid", when=CY),
             r(prop="velocity_unit", when=CY),
             r(prop="velocity_scale", when=CY),
         ]},
        anim_section("DATA_PT_volume_animation", T),
        custom_section("DATA_PT_custom_props_volume", T),
    ],
}

# ---------------------------------------------------------------- properties_data_metaball.py
T = "object.type == 'META'"
SETS["properties_data_metaball"] = {
    "root": "object",
    "needs": "object.data",
    "sections": [
        context_section("DATA_PT_context_metaball", T),
        {"id": "DATA_PT_metaball", "title": "Metaball", "data": "object.data", "when": T, "rows": [
            r(prop="resolution", text="Resolution Viewport"),
            r(prop="render_resolution", text="Render"),
            sep(),
            r(prop="threshold", text="Influence Threshold"),
            sep(),
            r(prop="update_method", text="Update on Edit"),
        ]},
        {"id": "DATA_PT_mball_texture_space", "title": "Texture Space", "closed": True,
         "data": "object.data", "when": T, "rows": [
             r(prop="use_auto_texspace"),
             r(prop="texspace_location"),
             r(prop="texspace_size"),
         ]},
        # Poll: `context.meta_ball.elements.active`; a section whose data is None isn't shown.
        {"id": "DATA_PT_metaball_element", "title": "Active Element",
         "data": "object.data.elements.active", "when": T, "rows": [
             r(prop="type"),
             sep(),
             r(prop="stiffness", text="Stiffness"),
             r(prop="radius", text="Radius"),
             r(prop="use_negative", text="Negative"),
             r(prop="hide", text="Hide"),
             r(prop="size_x", text="Size X", when="type in {'CUBE', 'ELLIPSOID', 'CAPSULE', 'PLANE'}"),
             r(prop="size_y", text="Y", when="type in {'CUBE', 'ELLIPSOID', 'PLANE'}"),
             r(prop="size_z", text="Z", when="type in {'CUBE', 'ELLIPSOID'}"),
         ]},
        anim_section("DATA_PT_metaball_animation", T),
        custom_section("DATA_PT_custom_props_metaball", T),
    ],
}

# Texts equal to the RNA name (check_data_rna.py's notes): dropped, as the other sets do.
REDUNDANT = {
    ("points_v", "V"), ("points_w", "W"), ("resolution_x", "Resolution X"),
    ("frame_duration", "Frames"), ("frame_offset", "Offset"),
    ("animation_data.action", "Action"), ("shape_keys.animation_data.action", "Action"),
    ("stiffness", "Stiffness"), ("radius", "Radius"), ("use_negative", "Negative"),
    ("hide", "Hide"), ("size_x", "Size X"),
}


def drop_redundant(sec):
    for row in sec.get("rows", []):
        key = row.get("prop", row.get("id_picker"))
        if (key, row.get("text")) in REDUNDANT:
            del row["text"]
    for child in sec.get("children", []):
        drop_redundant(child)


def dump_section(s, indent):
    pad = " " * indent
    keys = [k for k in s if k not in ("rows", "children")]
    lines = [f'{pad}  {json.dumps(k)}: {json.dumps(s[k])}' for k in keys]
    if "rows" in s:
        rows = ",\n".join(f'{pad}    {json.dumps(row)}' for row in s["rows"])
        lines.append(f'{pad}  "rows": [\n{rows}\n{pad}  ]')
    if "children" in s:
        ch = ",\n".join(dump_section(c, indent + 4) for c in s["children"])
        lines.append(f'{pad}  "children": [\n{ch}\n{pad}  ]')
    return f'{pad}{{\n' + ",\n".join(lines) + f'\n{pad}}}'


def dump(obj):
    head = ",\n".join(f'  {json.dumps(k)}: {json.dumps(v)}' for k, v in obj.items()
                      if k != "sections")
    secs = ",\n".join(dump_section(s, 4) for s in obj["sections"])
    return f'{{\n{head},\n  "sections": [\n{secs}\n  ]\n}}\n'


for name, desc in SETS.items():
    for sec in desc["sections"]:
        drop_redundant(sec)
    text = dump(desc)
    json.loads(text)  # Stays valid JSON.
    with open(os.path.join(OUT, name + ".json"), "w") as f:
        f.write(text)
    print("wrote", name + ".json")

"""Generates props_drafts/properties_texture.json: Blender's Texture tab (properties_texture.py) as
one panel set, on the engine's `texture`, `texture_slot` and `texture_user` roots (Blender's
Properties context members of the same names). See NOTES_texture_freestyle.md."""
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from jdump import dump  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "properties_texture.json")

# COMPAT_ENGINES of the texture panels, with Cycles' get_panels (the dead BLENDER_RENDER left out)
ENG = "engine in {'BLENDER_EEVEE', 'BLENDER_WORKBENCH', 'CYCLES'}"
# TEXTURE_PT_context (:120): a texture pinned in the editor
PIN = "space.use_pin_id and space.pin_id.id_type == 'TEXTURE'"
# The user's texture property (`context.texture_user_property`, :132), told apart by the user's own
# properties: the Vertex Weight modifiers' `mask_texture`, a fluid flow's `noise_texture`, a Geometry
# Nodes socket's `default_value`, everyone else's `texture`.
U_MASK = "texture_user.type in {'VERTEX_WEIGHT_EDIT', 'VERTEX_WEIGHT_MIX', 'VERTEX_WEIGHT_PROXIMITY'}"
U_FLOW = "texture_user.flow_type"
U_SOCKET = "texture_user.node"
U_TEX = "texture_user and texture_user.type not in {'VERTEX_WEIGHT_EDIT', 'VERTEX_WEIGHT_MIX', " \
        "'VERTEX_WEIGHT_PROXIMITY'} and not texture_user.flow_type and not texture_user.node"
# context_tex_datablock (:47) is a Brush: the user is a brush's texture slot (only BrushTextureSlot
# has `map_mode`)
U_BRUSH = "texture_user.map_mode"
SEP = {"separator": True}


def W(*conds):
    return " and ".join(c for c in conds if c)


def r(name, text=None, **kw):
    d = {"prop": name}
    if text is not None:
        d["text"] = text
    d.update(kw)
    return d


def sec(id_, title, rows, when=None, closed=False, children=None, header_prop=None, data="texture",
        hide_header=False):
    s = {"id": id_}
    if not hide_header:
        s["title"] = title
    if data:
        s["data"] = data
    if closed:
        s["closed"] = True
    if hide_header:
        s["hide_header"] = True
    if header_prop:
        s["header_prop"] = header_prop
    if when:
        s["when"] = when
    s["rows"] = rows
    if children:
        s["children"] = children
    return s


def sub(id_, title, rows, closed=False, children=None, header_prop=None, when=None):
    return sec(id_, title, rows, when=when, closed=closed, children=children, header_prop=header_prop, data=None)


def typ(t):
    """TextureTypePanel.poll (:169)."""
    return W("type == '%s'" % t, "not use_nodes", ENG)


USED = "(type != 'NONE' or use_nodes)"  # TEXTURE_PT_preview / TextureColorsPoll
sections = []

# TEXTURE_PT_context (:99): the user menu (`template_texture_user`, :124: the engine's native row
# `auto: texture_user`, unless a texture is pinned); the picker of the pinned texture, or of the
# user's texture property; the texture's type.
not_pin = "not (%s)" % PIN
pick = {"text": "-", "new": "texture.new"}
sections.append(sec("TEXTURE_PT_context", "", [
    {"auto": "texture_user", "when": not_pin},
    {"id_picker": "space.pin_id", "text": "-", "when": PIN},
    dict({"id_picker": "texture_user.texture"}, **pick, when=W(not_pin, U_TEX)),
    dict({"id_picker": "texture_user.mask_texture"}, **pick, when=W(not_pin, U_MASK)),
    dict({"id_picker": "texture_user.noise_texture"}, **pick, when=W(not_pin, U_FLOW)),
    dict({"id_picker": "texture_user.default_value"}, **pick, when=W(not_pin, U_SOCKET)),
    {"prop": "texture.type", "text": "Type", "when": "texture and (texture_user or (%s))" % PIN},
], when=ENG, data=None, hide_header=True))

# TEXTURE_PT_preview (:68): the preview image is a gap; Show Alpha for brush textures (:94-96).
sections.append(sec("TEXTURE_PT_preview", "Preview", [
    r("use_preview_alpha"),
], when=W(U_BRUSH, USED, ENG)))

# TEXTURE_PT_clouds (:176)
sections.append(sec("TEXTURE_PT_clouds", "Clouds", [
    r("noise_basis", "Noise Basis"), SEP,
    r("noise_type", "Type"), SEP,
    r("cloud_type"), SEP,
    r("noise_scale", "Size"),
    r("noise_depth", "Depth"),
    r("nabla", "Nabla"),
], when=typ("CLOUDS")))

# TEXTURE_PT_wood (:212)
ring = "wood_type in {'RINGNOISE', 'BANDNOISE'}"
sections.append(sec("TEXTURE_PT_wood", "Wood", [
    r("noise_basis", "Noise Basis"), SEP,
    r("wood_type"), SEP,
    r("noise_basis_2", "Second Basis"),
    r("noise_type", "Type", active=ring), SEP,
    r("noise_scale", "Size", active=ring),
    r("turbulence", active=ring),
    r("nabla", active=ring),
], when=typ("WOOD")))

# TEXTURE_PT_marble (:253)
sections.append(sec("TEXTURE_PT_marble", "Marble", [
    r("noise_basis", "Noise Basis"), SEP,
    r("marble_type"), SEP,
    r("noise_basis_2", "Second Basis"),
    r("noise_type", "Type"), SEP,
    r("noise_scale", "Size"),
    r("noise_depth", "Depth"),
    r("turbulence"),
    r("nabla"),
], when=typ("MARBLE")))

# TEXTURE_PT_magic (:291)
sections.append(sec("TEXTURE_PT_magic", "Magic", [
    r("noise_depth", "Depth"),
    r("turbulence"),
], when=typ("MAGIC")))

# TEXTURE_PT_blend (:314)
sections.append(sec("TEXTURE_PT_blend", "Blend", [
    r("progression"), SEP,
    r("use_flip_axis", "Orientation", active="progression in {'LINEAR', 'QUADRATIC', 'EASING', 'RADIAL'}"),
], when=typ("BLEND")))

# TEXTURE_PT_stucci (:340)
sections.append(sec("TEXTURE_PT_stucci", "Stucci", [
    r("noise_basis", "Noise Basis"), SEP,
    r("stucci_type"), SEP,
    r("noise_type", "Type"), SEP,
    r("noise_scale", "Size"),
    r("turbulence"),
], when=typ("STUCCI")))

# TEXTURE_PT_image (:375) and its sub-panels; Settings is template_image (image_buttons.cc:722)
dirty = "not image.is_dirty"
gen = "image.source == 'GENERATED'"
anim = "image.source in {'MOVIE', 'SEQUENCE'}"
# template_image's operators act on the image through the `edit_image` context pointer
# (image_buttons.cc:760).
EDIT = "edit_image=image"
has_path = W("image", "not " + gen, "not (image.packed_file and not image.filepath)")
settings_rows = [
    {"id_picker": "image", "text": "-", "new": "image.new", "open": "image.open"},
    # A modified image (:811-816): Save and Discard; the rows below can't be edited meanwhile.
    {"operator": "image.save", "text": "Save", "op_context": EDIT, "when": "image and image.is_dirty"},
    {"operator": "image.reload", "text": "Discard", "op_context": EDIT, "when": "image and image.is_dirty"},
    {"prop": "image.source", "when": "image", "enabled": dirty},
    # The file path's row (:835-852): Pack or Unpack before it, Reload after it (Blender's file
    # browse button there waits for the native file picker, item 6's S8).
    {"operator": "image.unpack", "text": "Unpack", "icon": "PACKAGE", "op_context": EDIT,
     "when": W(has_path, "image.packed_file"), "enabled": dirty},
    {"operator": "image.pack", "text": "Pack", "icon": "UGLYPACKAGE", "op_context": EDIT,
     "when": W(has_path, "not image.packed_file"), "enabled": dirty},
    {"prop": "image.filepath", "text": "-",
     "when": has_path,
     "enabled": W(dirty, "not image.packed_file")},
    {"operator": "image.reload", "text": "Reload", "icon": "FILE_REFRESH", "op_context": EDIT,
     "when": has_path, "enabled": W(dirty, "not image.packed_file")},
    {"prop": "image.generated_width", "text": "X", "when": W("image", gen), "enabled": dirty},
    {"prop": "image.generated_height", "text": "Y", "when": W("image", gen), "enabled": dirty},
    {"prop": "image.use_generated_float", "when": W("image", gen), "enabled": dirty},
    {"prop": "image.generated_type", "text": "Type", "expand": True, "when": W("image", gen), "enabled": dirty},
    {"prop": "image.generated_color", "when": W("image", gen, "image.generated_type == 'BLANK'"), "enabled": dirty},
    {"prop": "image_user.frame_duration", "text": "Frames", "when": W("image", anim), "enabled": dirty},
    {"prop": "image_user.frame_start", "text": "Start", "when": W("image", anim), "enabled": dirty},
    {"prop": "image_user.frame_offset", "when": W("image", anim), "enabled": dirty},
    {"prop": "image_user.use_cyclic", "when": W("image", anim), "enabled": dirty},
    {"prop": "image_user.use_auto_refresh", "when": W("image", anim), "enabled": dirty},
    {"prop": "image.use_deinterlace", "text": "Deinterlace", "when": W("image", "image.source == 'MOVIE'"), "enabled": dirty},
    {"prop": "image.colorspace_settings.name", "text": "Color Space", "when": "image", "enabled": dirty},
    {"prop": "image.alpha_mode", "text": "Alpha", "when": W("image", "not " + gen), "enabled": dirty,
     "active": "not image.colorspace_settings.is_data"},
    {"prop": "image.use_half_precision", "when": W("image", "not " + gen, "image.is_float"), "enabled": dirty},
    {"prop": "image.use_view_as_render", "when": "image", "enabled": dirty},
    {"prop": "image.seam_margin", "when": "image", "enabled": dirty},
]
alpha_on = "image and image.alpha_mode != 'NONE'"
rep = "extension == 'REPEAT'"
chk = "extension == 'CHECKER'"
sections.append(sec("TEXTURE_PT_image", "Image", [], when=typ("IMAGE"), children=[
    sub("TEXTURE_PT_image_settings", "Settings", settings_rows),
    sub("TEXTURE_PT_image_alpha", "Alpha", [
        r("use_calculate_alpha", "Calculate", active=alpha_on),
        r("invert_alpha", "Invert", active=alpha_on),
    ], closed=True, header_prop="use_alpha"),
    sub("TEXTURE_PT_image_mapping", "Mapping", [
        r("use_flip_axis", "Flip Axes"), SEP,
        r("extension"),
        r("repeat_x", "Repeat X", when=rep),
        r("repeat_y", "Y", when=rep),
        r("use_mirror_x", "X", heading="Mirror", when=rep, active="repeat_x > 1"),
        r("use_mirror_y", "Y", when=rep, active="repeat_y > 1"),
        dict(SEP, when=chk),
        r("checker_distance", "Distance", when=chk),
        r("use_checker_even", "Even", heading="Tiles", when=chk),
        r("use_checker_odd", "Odd", when=chk),
    ], closed=True, children=[
        sub("TEXTURE_PT_image_mapping_crop", "Crop", [
            r("crop_min_x", "Minimum X"),
            r("crop_min_y", "Y"),
            r("crop_max_x", "Maximum X"),
            r("crop_max_y", "Y"),
        ], closed=True),
    ]),
    sub("TEXTURE_PT_image_sampling", "Sampling", [
        r("use_interpolation"),
        r("filter_size", "Size"),
    ], closed=True),
]))

# TEXTURE_PT_musgrave (:541)
sections.append(sec("TEXTURE_PT_musgrave", "Musgrave", [
    r("noise_basis", "Noise Basis"), SEP,
    r("musgrave_type"), SEP,
    r("noise_scale", "Size"),
    r("nabla"), SEP,
    r("dimension_max", "Dimension"),
    r("lacunarity"),
    r("octaves"), SEP,
    r("offset", when="musgrave_type in {'HETERO_TERRAIN', 'RIDGED_MULTIFRACTAL', 'HYBRID_MULTIFRACTAL'}"),
    r("noise_intensity", "Intensity"),
    r("gain", when="musgrave_type in {'RIDGED_MULTIFRACTAL', 'HYBRID_MULTIFRACTAL'}"),
], when=typ("MUSGRAVE")))

# TEXTURE_PT_voronoi (:590), Feature Weights (:626)
sections.append(sec("TEXTURE_PT_voronoi", "Voronoi", [
    r("distance_metric"),
    r("minkovsky_exponent", "Exponent", active="distance_metric == 'MINKOVSKY'"), SEP,
    r("color_mode"),
    r("noise_intensity", "Intensity"), SEP,
    r("noise_scale", "Size"),
    r("nabla"),
], when=typ("VORONOI"), children=[
    sub("TEXTURE_PT_voronoi_feature_weights", "Feature Weights", [
        r("weight_1", "First", slider=True),
        r("weight_2", "Second", slider=True),
        r("weight_3", "Third", slider=True),
        r("weight_4", "Fourth", slider=True),
    ]),
]))

# TEXTURE_PT_distortednoise (:652)
sections.append(sec("TEXTURE_PT_distortednoise", "Distorted Noise", [
    r("noise_basis", "Noise Basis"), SEP,
    r("noise_distortion", "Distortion"), SEP,
    r("distortion", "Amount"),
    r("noise_scale", "Size"),
    r("nabla"),
], when=typ("DISTORTED_NOISE")))


# TEXTURE_PT_influence (:769) and TEXTURE_PT_mapping (:698), on `texture_slot`: Blender's
# Properties context gives one only for a particle system's slot (buttons_context.cc:1142), so these
# are the ParticleSettings branches (factor_but :798, the else branch :730-766).
def fb(toggle, factor, name):
    return {"prop": factor, "text": name, "slider": True, "leading": toggle}


sections.append(sec("TEXTURE_PT_influence", "Influence", [
    fb("use_map_time", "time_factor", "General Time"),
    fb("use_map_life", "life_factor", "Lifetime"),
    fb("use_map_density", "density_factor", "Density"),
    fb("use_map_size", "size_factor", "Size"),
    SEP,
    fb("use_map_velocity", "velocity_factor", "Physics Velocity"),
    fb("use_map_damp", "damp_factor", "Damp"),
    fb("use_map_gravity", "gravity_factor", "Gravity"),
    fb("use_map_field", "field_factor", "Force Fields"),
    SEP,
    fb("use_map_length", "length_factor", "Hair Length"),
    fb("use_map_clump", "clump_factor", "Clump"),
    fb("use_map_twist", "twist_factor", "Twist"),
    fb("use_map_kink_amp", "kink_amp_factor", "Kink Amplitude"),
    fb("use_map_kink_freq", "kink_freq_factor", "Kink Frequency"),
    fb("use_map_rough", "rough_factor", "Rough"),
], when=ENG, closed=True, data="texture_slot"))
sections.append(sec("TEXTURE_PT_mapping", "Mapping", [
    {"prop": "texture_coords", "text": "Coordinates"},
    {"prop": "uv_layer", "text": "Map", "search": "object.data.uv_layers",
     "when": "texture_coords == 'UV' and object.type == 'MESH'"},
    {"prop": "uv_layer", "text": "Map", "when": "texture_coords == 'UV' and object.type != 'MESH'"},
    {"prop": "object", "text": "Object", "when": "texture_coords == 'OBJECT'"},
    SEP,
    {"prop": "offset"},
    {"prop": "scale"},
], when=ENG, data="texture_slot"))

# TEXTURE_PT_colors (:855), Color Ramp (:887)
sections.append(sec("TEXTURE_PT_colors", "Colors", [
    r("use_clamp", "Clamp"),
    r("factor_red", "Multiply R"),
    r("factor_green", "G"),
    r("factor_blue", "B"), SEP,
    r("intensity"),
    r("contrast"),
    r("saturation"),
], when=W(USED, ENG), closed=True, children=[
    sub("TEXTURE_PT_colors_ramp", "Color Ramp", [
        {"ramp": "color_ramp", "when": "use_color_ramp"},
        {"label": "Enable the Color Ramp first", "when": "not use_color_ramp"},
    ], closed=True, header_prop="use_color_ramp"),
]))


# TEXTURE_PT_animation (:915): poll `bool(context.texture)` (no engine test). Blender shows the
# user's data-block first when it can be animated (`texture_user.id_data`, :933-941; a Brush can't),
# labelled with its `bl_rna.name`; then the texture, then its node tree. `id_data.` reaches the
# user's data-block only from a section whose data is the user, so the panel comes twice: on
# `texture_user` while there is one, else on the texture. (`texture.name`, not a bare `texture`: on
# the user, a bare `texture` would be the user's own property.)
def anim(label, ad, when=None):
    rows = [
        {"label": label},
        {"prop": ad + ".action", "text": "Action", "when": ad},
        {"prop": ad + ".action_slot", "text": "Slot", "when": "%s and %s.action" % (ad, ad)},
        {"label": "No animation yet: insert a keyframe to make an Action.", "when": "not " + ad},
    ]
    if when:
        for row in rows:
            row["when"] = W(when, row.get("when"))
    return rows


USER_IDS = [("OBJECT", "Object"), ("PARTICLE", "Particle Settings"),
            ("LINESTYLE", "Freestyle Line Style"), ("NODETREE", "Geometry Node Tree")]
user_rows = []
user_anim = "id_data.id_type in {%s}" % ", ".join("'%s'" % t for t, _ in USER_IDS)
for t, label in USER_IDS:
    user_rows.append({"label": label, "when": "id_data.id_type == '%s'" % t})
user_rows += anim("", "id_data.animation_data", when=user_anim)[1:]
sections.append(sec("TEXTURE_PT_animation", "Animation",
                    user_rows + anim("Texture", "texture.animation_data")
                    + anim("Shader Node Tree", "texture.node_tree.animation_data", when="texture.node_tree"),
                    when="texture.name", closed=True, data="texture_user"))
sections.append(sec("TEXTURE_PT_animation", "Animation",
                    anim("Texture", "animation_data")
                    + anim("Shader Node Tree", "node_tree.animation_data", when="node_tree"),
                    when="not texture_user", closed=True))

# TEXTURE_PT_custom_props (:953): PropertyPanel with `_context_path = "texture"`
sections.append(sec("TEXTURE_PT_custom_props", "Custom Properties", [
    {"operator": "wm.properties_add", "text": "New", "icon": "ADD", "props": {"data_path": "texture"}},
    {"auto": "custom"},
], when=ENG, closed=True))

doc = {"root": "scene", "sections": sections}
text = dump(doc)
with open(OUT, "w") as fh:
    fh.write(text)


def count(secs):
    return sum(1 + count(s.get("children", [])) for s in secs)


def rows(secs):
    return sum(len(s.get("rows", [])) + rows(s.get("children", [])) for s in secs)


print("wrote %s: %d bytes, %d sections, %d rows" % (os.path.normpath(OUT), len(text), count(sections), rows(sections)))

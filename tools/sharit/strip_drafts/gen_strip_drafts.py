"""Writes the two strip drafts (one row per line). Plain Python, no Blender."""
import json, os, sys

OUT = sys.argv[1]
STRIP = "workspace.sequencer_scene.sequence_editor.active_strip"
SEQ_SCENE = "workspace.sequencer_scene"

EFFECTS = ['ADD', 'SUBTRACT', 'ALPHA_OVER', 'ALPHA_UNDER', 'CROSS', 'GAMMA_CROSS', 'COMPOSITOR',
           'MULTIPLY', 'WIPE', 'GLOW', 'COLOR', 'SPEED', 'MULTICAM', 'GAUSSIAN_BLUR', 'TEXT',
           'COLORMIX']
# isinstance(strip, bpy.types.EffectStrip): every effect type, Adjustment included.
EFFECT_CLASS = EFFECTS + ['ADJUSTMENT']
TRANSITIONS = ['CROSS', 'GAMMA_CROSS', 'WIPE', 'COMPOSITOR']
FADES = ['CROSS', 'GAMMA_CROSS', 'WIPE', 'ALPHA_OVER', 'ALPHA_UNDER', 'COMPOSITOR']
VIDEO = ['MOVIE', 'IMAGE', 'SCENE', 'MOVIECLIP', 'MASK', 'META']
COLOR = ['MOVIE', 'IMAGE', 'SCENE', 'MOVIECLIP', 'MASK', 'META', 'ADD', 'SUBTRACT', 'ALPHA_OVER',
         'ALPHA_UNDER', 'CROSS', 'GAMMA_CROSS', 'MULTIPLY', 'COMPOSITOR', 'WIPE', 'GLOW', 'COLOR',
         'MULTICAM', 'SPEED', 'ADJUSTMENT', 'COLORMIX']


def tset(types):
    return "{" + ", ".join("'%s'" % t for t in types) + "}"


def t_in(types):
    return "type in " + tset(types)


def t_is(t):
    return "type == '%s'" % t


def r(**kw):
    """A row; `active=` etc. pass through. Python keywords spelled with a trailing _."""
    return {k.rstrip('_'): v for k, v in kw.items()}


def vl(text, expr, line, **kw):
    """A value label: Blender's caption and the value Blender's own Python computes, the
    expression lifted from `properties_strip.py` at `line` (recorded as `from`, checked by
    `check_value_labels.py`). It sees C (bpy.context), D (the section's data: the strip) and
    smpte_from_frame; None hides the row, as Blender then draws no label."""
    return dict(value_label=expr, text=text, **{"from": "properties_strip.py:%d" % line}, **kw)


ELEM = ("(D.strip_elem_from_frame(C.sequencer_scene.frame_current) if D.type == 'IMAGE' "
        "else D.elements[0])")


def mut(rows, active="not mute"):
    """Blender's `layout.active = not strip.mute` on every row (rows with their own `active`
    get it joined)."""
    out = []
    for row in rows:
        row = dict(row)
        if active and "label" not in row and not row.get("separator"):
            row["active"] = f"({row['active']}) and ({active})" if "active" in row else active
        out.append(row)
    return out


def when(rows, cond):
    out = []
    for row in rows:
        row = dict(row)
        row["when"] = f"{cond} and ({row['when']})" if "when" in row else cond
        out.append(row)
    return out


# ---------------------------------------------------------------- Strip tab

strip_header = {
    "id": "STRIP_PT_strip", "title": "", "hide_header": True, "data": STRIP,
    "rows": [
        r(prop="name", text="-"),
        r(prop="color_tag", text="-"),
        r(prop="mute", text="-", toggle=True),
    ],
}

# Blender's `range(1, strip.channel)`: every camera below the strip, up to the sequencer's last
# channel (`MAX_CHANNELS`, 128), four to a row as Blender lays them (`BT_ROW`), a button row each.
MAX_CHANNELS = 128
BT_ROW = 4
multicam_cuts = []
for first in range(1, MAX_CHANNELS, BT_ROW):
    multicam_cuts.append(r(
        buttons=[r(operator="sequencer.split_multicam", text=str(i), props={"camera": i},
                   when=f"channel > {i}", enabled=f"multicam_source != {i}")
                 for i in range(first, min(first + BT_ROW, MAX_CHANNELS))],
        columns=BT_ROW, when=f"channel > 2 and channel > {first}"))

effect_rows = []
effect_rows += [
    r(id_picker="node_group", new="node.new_compositor_sequencer_node_group", when=t_is('COMPOSITOR')),
    r(prop="input_1", when="input_count > 0"),
    r(operator="sequencer.swap_inputs", text="-", icon="SORT_ASC",
      when=f"input_count > 1 and type not in {tset(TRANSITIONS)}"),
    r(prop="input_2", when="input_count > 1"),
    r(operator="sequencer.swap_inputs", text="-", icon="SORT_DESC",
      when=f"input_count > 1 and type not in {tset(TRANSITIONS)}"),
    # COLOR: template_color_picker (left out: no colour wheel row kind) and the colour field.
    # (`template_color_picker(strip, "color", value_slider=True, cubic=True)`, then the color's row:
    # one wheel row holds both.)
    r(prop="color", text="-", wheel=True, cubic=True, when=t_is('COLOR')),
    r(prop="transition_type", when=t_is('WIPE')),
    r(prop="direction", expand=True, when=t_is('WIPE')),
    r(prop="blur_width", slider=True, when=t_is('WIPE')),
    r(prop="angle", when="type == 'WIPE' and transition_type in {'SINGLE', 'DOUBLE'}"),
    r(prop="threshold", slider=True, when=t_is('GLOW')),
    r(prop="clamp", slider=True, when=t_is('GLOW')),
    r(prop="boost_factor", when=t_is('GLOW')),
    r(prop="blur_radius", when=t_is('GLOW')),
    r(prop="quality", slider=True, when=t_is('GLOW')),
    r(prop="use_only_boost", when=t_is('GLOW')),
    r(prop="speed_control", text="Speed Control", when=t_is('SPEED')),
    r(prop="speed_factor", text="-", when="type == 'SPEED' and speed_control == 'MULTIPLY'"),
    r(prop="speed_length", text="-", when="type == 'SPEED' and speed_control == 'LENGTH'"),
    r(prop="speed_frame_number", text="-", when="type == 'SPEED' and speed_control == 'FRAME_NUMBER'"),
    r(prop="use_frame_interpolate", heading="Interpolation", text="-", when=t_is('SPEED')),
    r(prop="multicam_source", text="Source Channel", when=t_is('MULTICAM')),
    r(label="Cut To", when="type == 'MULTICAM' and channel > 2"),
]
effect_rows += when(multicam_cuts, t_is('MULTICAM'))
effect_rows += [
    r(label="Two or more channels are needed below this strip", icon="STATUS_INFO",
      when="type == 'MULTICAM' and channel <= 2"),
    r(prop="text", text="-", when=t_is('TEXT')),
    r(prop="wrap_width", text="Wrap Width", when=t_is('TEXT')),
    r(prop="use_default_fade", text="Default Fade", when=t_in(FADES)),
    r(prop="effect_fader", text="Effect Fader", when=f"{t_in(FADES)} and not use_default_fade"),
    r(prop="size_x", text="Size X", when=t_is('GAUSSIAN_BLUR')),
    r(prop="size_y", text="Y", when=t_is('GAUSSIAN_BLUR')),
    r(prop="blend_effect", text="Blend Mode", when=t_is('COLORMIX')),
    r(prop="factor", slider=True, when=t_is('COLORMIX')),
    # `layout.template_compositor_strip_inputs(strip)` (properties_strip.py 337, drawn by
    # `draw_compositor_nodes_effect_ui`): the engine's rows for the group's inputs.
    r(auto="compositor_inputs", when=t_is('COMPOSITOR')),
]


def text_child(id_, title, rows, **extra):
    s = {"id": id_, "title": title, "when": t_is('TEXT')}
    s.update(extra)
    s["rows"] = rows
    return s


effect = {
    "id": "STRIP_PT_effect", "title": "Effect Strip", "data": STRIP, "when": t_in(EFFECTS),
    "header_preset": {"subdir": "sequencer/text_style", "menu": "STRIP_PT_effect_text_style_presets",
                      "add": "sequencer.text_strip_style_preset_add", "when": t_is('TEXT')},
    "rows": mut(effect_rows),
    "children": [
        text_child("STRIP_PT_effect_text_style", "Style", [
            r(id_picker="font", open="font.open", unlink="font.unlink"),
            r(prop="use_bold", **{"with": ["use_italic"]}, labels=["-", "-"], icons=["BOLD", "ITALIC"]),
            r(prop="font_size"),
            r(prop="abs_space_line", text="Line Spacing", when="use_absolute_line_spacing",
              trailing=[{"prop": "use_absolute_line_spacing", "icon_on": "FIXED_SIZE",
                         "icon_off": "FIXED_SIZE", "name": "Absolute Line Spacing"}]),
            r(prop="space_line", text="Line Spacing", when="not use_absolute_line_spacing",
              trailing=[{"prop": "use_absolute_line_spacing", "icon_on": "FIXED_SIZE",
                         "icon_off": "FIXED_SIZE", "name": "Absolute Line Spacing"}]),
            r(prop="color"),
        ], children=[
            text_child("STRIP_PT_effect_text_outline", "Outline", mut([
                r(prop="outline_color", text="Color"),
                r(prop="outline_width", text="Width"),
            ], "use_outline and not mute"), closed=True, header_prop="use_outline"),
            text_child("STRIP_PT_effect_text_shadow", "Shadow", mut([
                r(prop="shadow_color", text="Color"),
                r(prop="shadow_angle", text="Angle"),
                r(prop="shadow_offset", text="Offset"),
                r(prop="shadow_blur", text="Blur"),
            ], "use_shadow and not mute"), closed=True, header_prop="use_shadow"),
            text_child("STRIP_PT_effect_text_box", "Box", mut([
                r(prop="box_color", text="Color"),
                r(prop="box_margin", text="Margin"),
                r(prop="box_roundness", text="Roundness"),
            ], "use_box and not mute"), closed=True, header_prop="use_box"),
        ]),
        text_child("STRIP_PT_effect_text_layout", "Layout", [
            r(prop="location", text="Location"),
            r(prop="alignment_x", text="Alignment X"),
            r(prop="anchor_x", text="Anchor X"),
            r(prop="anchor_y", text="Y"),
        ]),
    ],
}

# STRIP_PT_scene: rows on `strip.scene` (View Layer's search, Film Transparent) can't be written
# relative to the strip (`scene.` is the engine's root name), so they sit in header-less child
# sections whose data is the strip's scene, with the strip's own values by rooted names.
scene = {
    "id": "STRIP_PT_scene", "title": "Scene", "data": STRIP, "when": t_is('SCENE'),
    "rows": mut([
        r(id_picker="scene", text="Scene", new="scene.new_sequencer"),
    ]),
    "children": [
        {"id": "STRIP_PT_scene_view_layer", "title": "", "hide_header": True, "data": STRIP + ".scene",
         "rows": [
             r(prop=STRIP + ".view_layer", text="View Layer", search="view_layers",
               enabled=STRIP + ".scene_input == 'CAMERA'", active="not " + STRIP + ".mute"),
         ]},
        {"id": "STRIP_PT_scene_input", "title": "", "hide_header": True, "data": STRIP,
         "rows": mut([
             r(prop="scene_input", text="Input"),
             r(id_picker="scene_camera", text="Camera", when="scene_input == 'CAMERA'"),
             r(prop="use_annotations", heading="Show", text="Annotations", when="scene_input == 'CAMERA'"),
         ])},
        {"id": "STRIP_PT_scene_film", "title": "", "hide_header": True, "data": STRIP + ".scene",
         "when": STRIP + ".scene_input == 'CAMERA'",
         "rows": [
             r(prop="render.film_transparent", active="not " + STRIP + ".mute"),
         ]},
    ],
}

scene_sound = {
    "id": "STRIP_PT_scene_sound", "title": "Sound", "data": STRIP, "when": t_is('SCENE'),
    "rows": mut([r(prop="volume", text="Strip Volume")]),
}

mask = {
    "id": "STRIP_PT_mask", "title": "Mask", "data": STRIP, "when": t_is('MASK'),
    "rows": mut([
        r(id_picker="mask"),
        vl("Original frame range", "'{:d}-{:d} ({:d})'.format(D.mask.frame_start, D.mask.frame_end, "
           "D.mask.frame_end - D.mask.frame_start + 1)", 738, when="mask"),
    ]),
}

movie_clip = {
    "id": "STRIP_PT_movie_clip", "title": "Movie Clip", "data": STRIP, "when": t_is('MOVIECLIP'),
    "rows": mut([
        r(id_picker="clip"),
        r(prop="stabilize2d", heading="Use", text="2D Stabilized Clip"),
        r(prop="undistort", text="Undistorted Clip"),
        vl("Original frame range", "'{:d}-{:d} ({:d})'.format(D.clip.frame_start, "
           "D.clip.frame_start + D.clip.frame_duration, D.clip.frame_duration + 1)", 636, when="clip"),
    ]),
}

comp = {
    "id": "STRIP_PT_adjust_comp", "title": "Compositing", "data": STRIP, "when": "type != 'SOUND'",
    "rows": mut([
        r(prop="blend_type", text="Blend"),
        r(prop="blend_alpha", text="Opacity", slider=True),
    ]),
}

transform = {
    "id": "STRIP_PT_adjust_transform", "title": "Transform", "data": STRIP, "when": "type != 'SOUND'",
    "rows": mut([
        r(prop="transform.filter", text="Filter"),
        r(prop="transform.offset_x", text="Position X"),
        r(prop="transform.offset_y", text="Y"),
        r(prop="width", text="Width", when=t_is('COLOR')),
        r(prop="height", text="Height", when=t_is('COLOR')),
        r(prop="transform.scale_x", text="Scale X"),
        r(prop="transform.scale_y", text="Y"),
        r(prop="transform.rotation", text="Rotation"),
        r(prop="transform.origin"),
        r(prop="use_flip_x", heading="Mirror", text="X", toggle=True),
        r(prop="use_flip_y", text="Y", toggle=True),
    ]),
}

crop = {
    "id": "STRIP_PT_adjust_crop", "title": "Crop", "closed": True, "data": STRIP, "when": "type != 'SOUND'",
    "rows": mut([
        r(prop="crop.min_x"),
        r(prop="crop.max_x"),
        r(prop="crop.max_y"),
        r(prop="crop.min_y"),
    ]),
}

video = {
    "id": "STRIP_PT_adjust_video", "title": "Video", "closed": True, "data": STRIP, "when": t_in(VIDEO),
    "rows": mut([
        r(prop="strobe"),
        r(prop="use_reverse_frames"),
    ]),
}

color = {
    "id": "STRIP_PT_adjust_color", "title": "Color", "closed": True, "data": STRIP, "when": t_in(COLOR),
    "rows": mut([
        r(prop="color_saturation", text="Saturation"),
        r(prop="color_multiply", text="Multiply"),
        r(prop="multiply_alpha"),
        r(prop="use_float", text="Convert to Float"),
    ]),
}

PAN_ENABLED = f"sound.use_mono and {SEQ_SCENE}.render.ffmpeg.audio_channels != 'MONO'"
adjust_sound = {
    "id": "STRIP_PT_adjust_sound", "title": "Sound", "data": STRIP, "when": "type in {'SOUND', 'META'}",
    "rows": mut([
        r(prop="volume", text="Volume", when="sound or type == 'META'"),
        r(prop="sound.use_mono", when="sound"),
        r(prop="pan", text="Pan", when="sound", enabled=PAN_ENABLED),
        vl("Pan Angle", "'{:.2f}\u00b0'.format(D.pan * 90.0)", 958, enabled=PAN_ENABLED,
           when=f"sound and {SEQ_SCENE}.render.ffmpeg.audio_channels not in {{'MONO', 'STEREO'}}"),
        r(prop="pitch_correction", when="sound"),
        r(prop="show_waveform", when="sound"),
    ]),
}

NOT_EFFECT = f"type not in {tset(EFFECT_CLASS)}"
time = {
    "id": "STRIP_PT_time", "title": "Time", "data": STRIP, "header_prop": "lock",
    "rows": [dict(row, enabled="not lock") for row in mut([
        r(prop="channel", text="Channel"),
        r(prop="left_handle", text="Left Handle"),
        r(prop="duration", text="Strip Duration"),
        r(prop="right_handle", text="Right Handle"),
        r(prop="content_start", text="Content Start", when=NOT_EFFECT),
        r(prop="content_duration", text="Duration", when=NOT_EFFECT),
        r(prop="content_end", text="End", when=NOT_EFFECT),
        r(prop="content_trim_start", text="Content Trim Start", when=NOT_EFFECT),
        r(prop="content_trim_end", text="End", when=NOT_EFFECT),
        r(prop="sound_offset", text="Sound Offset", when=t_is('SOUND')),
        vl("Playhead Offset", "'{}  {}'.format(smpte_from_frame(C.sequencer_scene.frame_current - "
           "D.left_handle).strip(), C.sequencer_scene.frame_current - D.left_handle)", 878),
        vl("Scene Frame Range", "'{:d}-{:d} ({:d})'.format(D.scene.frame_start, D.scene.frame_end, "
           "D.scene.frame_end - D.scene.frame_start + 1)", 892, when="type == 'SCENE' and scene"),
        r(prop="show_retiming_keys", when=NOT_EFFECT),
    ])],
}

MULTIVIEW = f"type in {{'MOVIE', 'IMAGE'}} and {SEQ_SCENE}.render.use_multiview"
source = {
    "id": "STRIP_PT_source", "title": "Source", "data": STRIP, "when": "type in {'MOVIE', 'IMAGE', 'SOUND'}",
    "rows": mut(
        when([
            r(id_picker="sound", open="sound.open"),
            r(prop="sound.filepath", text="-", when="sound"),
            r(operator="sound.unpack", text="Unpack", icon="PACKAGE", when="sound and sound.packed_file"),
            r(operator="sound.pack", text="Pack", icon="UGLYPACKAGE", when="sound and not sound.packed_file"),
            r(prop="sound.use_memory_cache", when="sound"),
            vl("Sample Rate", "'{:d} Hz'.format(D.sound.samplerate) if D.sound.samplerate > 0 else 'Unknown'",
               530, when="sound"),
            vl("Channels", "D.sound.bl_rna.properties['channels'].enum_items[D.sound.channels].name", 539,
               when="sound"),
        ], t_is('SOUND')) +
        when([
            r(prop="directory", text="-"),
        ], t_is('IMAGE'))
    ),
    # (Blender's order kept with header-less children: the current element's file name, through a
    # function, sits between the directory and the colour space.)
    "children": [
        # `elem = strip.strip_elem_from_frame(scene.frame_current)` (properties_strip.py 547):
        # Blender's own Python finds the element (`py:` data, `data_type` for the RNA checker).
        {"id": "STRIP_PT_source_element", "title": "", "hide_header": True,
         # (StripElement has no path of its own: given as the strip's `elements` item.)
         "data": "py:(lambda s, e: (s, 'elements', [x.as_pointer() for x in s.elements].index("
                 "e.as_pointer())) if e else None)(C.active_strip, "
                 "C.active_strip.strip_elem_from_frame(C.sequencer_scene.frame_current)) "
                 "if C.active_strip and C.active_strip.type == 'IMAGE' else None",
         "data_type": "StripElement", "from": "properties_strip.py:547",
         "when": STRIP + ".type == 'IMAGE'",
         "rows": [r(prop="filename", text="-", active="not " + STRIP + ".mute")]},
        {"id": "STRIP_PT_source_image", "title": "", "hide_header": True, "data": STRIP,
         "when": t_is('IMAGE'),
         "rows": mut([
             r(prop="colorspace_settings.name", text="Color Space"),
             r(prop="alpha_mode", text="Alpha"),
             r(operator="sequencer.change_path", text="Change Data/Files", icon="FILEBROWSER",
               props={"filter_image": True}),
         ])},
        {"id": "STRIP_PT_source_movie", "title": "", "hide_header": True, "data": STRIP,
         "when": t_is('MOVIE'),
         "rows": mut([
             r(prop="filepath", text="-"),
             r(prop="colorspace_settings.name", text="Color Space"),
             r(prop="stream_index"),
             r(prop="use_deinterlace"),
         ])},
        {"id": "STRIP_PT_source_multiview", "title": "", "hide_header": True, "data": STRIP,
         "when": MULTIVIEW,
         "rows": mut([
            r(prop="use_multiview"),
            r(prop="views_format", expand=True, active="use_multiview"),
            r(prop="stereo_3d_format.display_mode",
              active="use_multiview and views_format == 'STEREO_3D'"),
            r(prop="stereo_3d_format.anaglyph_type", when="stereo_3d_format.display_mode == 'ANAGLYPH'",
              active="use_multiview and views_format == 'STEREO_3D'"),
            r(prop="stereo_3d_format.interlace_type", when="stereo_3d_format.display_mode == 'INTERLACE'",
              active="use_multiview and views_format == 'STEREO_3D'"),
            r(prop="stereo_3d_format.use_interlace_swap",
              when="stereo_3d_format.display_mode == 'INTERLACE'",
              active="use_multiview and views_format == 'STEREO_3D'"),
            r(prop="stereo_3d_format.use_sidebyside_crosseyed",
              when="stereo_3d_format.display_mode == 'SIDEBYSIDE'",
              active="use_multiview and views_format == 'STEREO_3D'"),
            r(prop="stereo_3d_format.use_squeezed_frame",
              when="stereo_3d_format.display_mode in {'SIDEBYSIDE', 'TOPBOTTOM'}",
              active="use_multiview and views_format == 'STEREO_3D'"),
         ])},
        {"id": "STRIP_PT_source_size", "title": "", "hide_header": True, "data": STRIP,
         "when": "type in {'MOVIE', 'IMAGE'}",
         "rows": mut([
             vl("Resolution", "(lambda e: '{:d}x{:d}'.format(e.orig_width, e.orig_height) "
                "if e and e.orig_width and e.orig_height else 'None')(" + ELEM + ")", 594),
             vl("FPS", "(lambda e: '{:.2f}'.format(e.orig_fps) if e and e.orig_fps else None)(" + ELEM + ")", 603),
         ])},
    ],
}

custom = {
    "id": "STRIP_PT_custom_props", "title": "Custom Properties", "closed": True, "data": STRIP,
    "rows": [
        r(operator="wm.properties_add", text="New", icon="ADD", props={"data_path": "active_strip"}),
        r(auto="custom"),
    ],
}

strip_set = {
    "root": "workspace",
    "needs": STRIP,
    "sections": [strip_header, effect, scene, scene_sound, mask, movie_clip, comp, transform, crop,
                 video, color, adjust_sound, time, source, custom],
}

# ---------------------------------------------------------------- Strip Modifiers tab

MASKED = ['BRIGHT_CONTRAST', 'COLOR_BALANCE', 'COMPOSITOR', 'CURVES', 'HUE_CORRECT', 'TONEMAP',
          'WHITE_BALANCE']
mask_input = [
    r(prop="input_mask_type", text="Type", expand=True),
    r(prop="input_mask_strip", text="Mask", search=SEQ_SCENE + ".sequence_editor.strips_all",
      when="input_mask_type == 'STRIP'"),
    r(prop="input_mask_id", when="input_mask_type != 'STRIP'"),
    r(prop="mask_time", expand=True, when="input_mask_type != 'STRIP'"),
]


# Blender's `template_color_picker(..., value_slider, lock, lock_luminosity, cubic)` per color
# (`MOD_color_balance.cc` 302-363): luminosity locked for gamma and gain, cubic for all.
LOCK_LUMINOSITY = {"gamma", "gain"}


def cb(name, label):
    return [
        r(label=label),
        r(prop="color_balance." + name, text="-", wheel=True, cubic=True,
          lock_luminosity=name in LOCK_LUMINOSITY),
        r(prop="color_balance.invert_" + name, text="Invert", icon="ARROW_LEFTRIGHT"),
    ]


LGG = "type == 'COLOR_BALANCE' and color_balance.correction_method == 'LIFT_GAMMA_GAIN'"
OPS = "type == 'COLOR_BALANCE' and color_balance.correction_method == 'OFFSET_POWER_SLOPE'"
mod_rows = []
mod_rows += when([r(prop="bright"), r(prop="contrast")], t_is('BRIGHT_CONTRAST'))
mod_rows += when([r(prop="color_multiply"), r(prop="color_balance.correction_method")], t_is('COLOR_BALANCE'))
mod_rows += when(cb("lift", "Lift") + cb("gamma", "Gamma") + cb("gain", "Gain"), LGG)
mod_rows += when(cb("offset", "Offset") + cb("power", "Power") + cb("slope", "Slope"), OPS)
mod_rows += when([
    r(id_picker="node_group", new="node.new_compositor_sequencer_node_group",
      when="show_group_selector and not node_group"),
    r(id_picker="node_group", new="node.duplicate_compositing_modifier_node_group",
      when="show_group_selector and node_group"),
    # (`draw_compositor_nodes_modifier_ui`'s inputs: the engine's rows.)
    r(auto="compositor_inputs"),
], t_is('COMPOSITOR'))
mod_rows += when([r(curve="curve_mapping")], t_in(['CURVES', 'HUE_CORRECT']))
mod_rows += when(mask_input, t_is('MASK'))
mod_rows += when([
    r(prop="tonemap_type"),
    r(prop="intensity", when="tonemap_type == 'RD_PHOTORECEPTOR'"),
    r(prop="contrast", when="tonemap_type == 'RD_PHOTORECEPTOR'"),
    r(prop="adaptation", when="tonemap_type == 'RD_PHOTORECEPTOR'"),
    r(prop="correction", when="tonemap_type == 'RD_PHOTORECEPTOR'"),
    r(prop="key", when="tonemap_type == 'RH_SIMPLE'"),
    r(prop="offset", when="tonemap_type == 'RH_SIMPLE'"),
    r(prop="gamma", when="tonemap_type == 'RH_SIMPLE'"),
], t_is('TONEMAP'))
mod_rows += when([r(prop="white_value")], t_is('WHITE_BALANCE'))
mod_rows += when([
    r(prop="mode"),
    r(prop="semitones", when="mode == 'SEMITONES'"),
    r(prop="cents", when="mode == 'SEMITONES'"),
    r(prop="ratio", when="mode == 'RATIO'"),
    r(prop="preserve_formant"),
    r(prop="quality"),
], t_is('PITCH'))
mod_rows += when([r(prop="delay"), r(prop="feedback"), r(prop="mix")], t_is('ECHO'))

modifiers_set = {
    "root": "workspace",
    "needs": STRIP,
    "sections": [
        {"id": "STRIP_PT_modifiers", "title": "", "hide_header": True, "data": STRIP,
         "rows": [
             r(operator="wm.call_menu", text="Add Modifier", icon="ADD",
               props={"name": "SEQUENCER_MT_modifier_add"}),
         ]},
        {"id": "STRIP_PT_modifier", "title": "Modifier", "data": STRIP,
         "each": "modifiers", "each_context": "modifier", "header": "strip_modifier",
         "rows": mod_rows,
         "children": [
             {"id": "STRIP_PT_modifier_equalizer", "title": "", "hide_header": True,
              "each": "graphics",
              "rows": [
                  r(curve="curve_mapping"),
                  r(label="dB"),
              ]},
             {"id": "STRIP_PT_modifier_mask_input", "title": "Mask Input", "closed": True,
              "when": t_in(MASKED),
              "rows": mask_input},
         ]},
    ],
}

# ---------------------------------------------------------------- output


def dump(obj, indent=0):
    """Sections and their keys one per line; each row on one line."""
    pad = " " * indent
    if isinstance(obj, dict) and "sections" in obj:
        head = ",\n".join(f'{pad}  {json.dumps(k)}: {json.dumps(v)}' for k, v in obj.items() if k != "sections")
        secs = ",\n".join(dump_section(s, indent + 4) for s in obj["sections"])
        return f'{pad}{{\n{head},\n{pad}  "sections": [\n{secs}\n{pad}  ]\n{pad}}}\n'
    return json.dumps(obj)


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


# Texts equal to the RNA name (the checker's notes): dropped, as the other sets do.
REDUNDANT = {
    ("speed_control", "Speed Control"), ("wrap_width", "Wrap Width"), ("size_x", "Size X"),
    ("space_line", "Line Spacing"), ("location", "Location"), ("anchor_x", "Anchor X"),
    ("scene", "Scene"), (STRIP + ".view_layer", "View Layer"), ("scene_input", "Input"),
    ("transform.filter", "Filter"), ("width", "Width"), ("height", "Height"),
    ("transform.scale_x", "Scale X"), ("transform.rotation", "Rotation"),
    ("color_saturation", "Saturation"), ("volume", "Volume"), ("pan", "Pan"),
    ("channel", "Channel"), ("left_handle", "Left Handle"), ("duration", "Strip Duration"),
    ("content_start", "Content Start"), ("content_trim_start", "Content Trim Start"),
    ("sound_offset", "Sound Offset"), ("input_mask_type", "Type"),
}


def drop_redundant(sec):
    for row in sec.get("rows", []):
        key = row.get("prop", row.get("id_picker"))
        if (key, row.get("text")) in REDUNDANT:
            del row["text"]
    for c in sec.get("children", []):
        drop_redundant(c)


for _set in (strip_set, modifiers_set):
    for _sec in _set["sections"]:
        drop_redundant(_sec)

os.makedirs(OUT, exist_ok=True)
for name, obj in (("properties_strip", strip_set), ("properties_strip_modifier", modifiers_set)):
    text = dump(obj)
    json.loads(text)  # Valid JSON.
    with open(os.path.join(OUT, name + ".json"), "w") as f:
        f.write(text)
print("written")

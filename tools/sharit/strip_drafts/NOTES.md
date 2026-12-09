# SHARiT Strip and Strip Modifiers drafts: notes

The files: `properties_strip.json`, `properties_strip_modifier.json` (written by `gen_strip_drafts.py`,
which puts one row on each line; re-run it after an edit: `python3 gen_strip_drafts.py <this folder>`), and
`check_strip_rna.py` (reports 1045 paths, 0 bad; it also reports any `text` equal to the RNA name; those
texts are already dropped).

**Root.** `"root": "workspace"`. Every section has `"data": "workspace.sequencer_scene.sequence_editor.active_strip"`
(Blender's `context.active_strip` is the active strip of `context.sequencer_scene`).
`"needs"` is that path, so Blender's own tab shows while there is no active strip. Each panel's
`layout.active = not strip.mute` is written on each row as `"active": "not mute"`, because sections have no `active` key.
Panel order is Blender's (the `classes` tuple, with children under their parents).

**Checker limits.** A path is accepted if any refinement of the struct has it. The checker does not check that a
row's property exists on the subtype its `when` names. Every row is under a type `when`, and I
checked them against the subclass lists by hand.

**Value labels.** A computed label (`layout.label(text=<Python>)`) is a `value_label` row (`vl()` in
`gen_strip_drafts.py`): Blender's caption, and the expression lifted from the panel with its file and line
in `from`. The engine runs it with Blender's Python (`C`, `D` = the strip, `smpte_from_frame`). After a
Blender update, `check_value_labels.py` (run in Blender) checks each line is still that label and each
expression still gives a string; it reports "9 value labels and 1 py: sections, 0 bad" for 5.3.

**Data through a function.** An Image strip's current element (`strip.strip_elem_from_frame(frame)`,
L547) is a header-less child whose `data` is `py:<expression>`: Blender's Python finds the element, as a
`(strip, "elements", index)` triple because RNA gives a StripElement no path of its own, and the engine
binds the Filename row to it. `data_type` names the struct for `check_strip_rna.py`; `check_value_labels.py`
runs the expression through the engine's wrapper. To keep Blender's order, the Source panel's image, movie,
multiview and size rows are header-less children too.

## properties_strip.py (Blender 5.3; "L" = source line)

| Panel | L | Described | Left out |
|---|---|---|---|
| STRIP_PT_strip (hide header) | 58 | name, color_tag, mute (toggle) | The type icon. The colour-tag popover (`STRIP_PT_color_tag_picker`, L44: 10 `sequencer.strip_color_tag_set` buttons) is replaced by a `color_tag` enum row, which sets the same property. Flagged: this row is a substitute for the popover. |
| STRIP_PT_effect | 182 | node_group picker (with its New), input_1/2, swap_inputs ×2, Color's colour as Blender's wheel (`wheel`, cubic) with its colour row, Wipe, Glow, Speed (Interpolation heading), Multicam source plus "Cut To" buttons 1–16, the "two or more channels" info label, Text's text and wrap width, fades, Gaussian Blur, Color Mix. Text style preset header (`header_preset`) | Compositor node-group error labels (computed in Python). The group's inputs (`template_compositor_strip_inputs`) are the engine's `compositor_inputs` rows; an Object, Font or Matrix input leaves the tab Blender's. Multicam: Blender loops `range(1, channel)`. The draft covers every camera up to the sequencer's last channel, 1–127 (`when: channel > i`, `enabled: multicam_source != i`), four to a row as Blender lays them (`BT_ROW`), a `buttons` row each (each button keeps its own `when` and `enabled`; `columns: 4` keeps the columns when fewer show). `textbox_with_state` is a plain `text` prop. |
| STRIP_PT_effect_text_style | 360 | font picker, Bold/Italic (`with` toggles), font size, line spacing (abs/relative by `use_absolute_line_spacing`, FIXED_SIZE trailing toggle), colour | n/a (the picker's `open` and `unlink`: Blender's operators, run on the row's property as the template's button) |
| STRIP_PT_effect_text_outline / _shadow / _box | 392 / 419 / 448 | `header_prop` use_outline / use_shadow / use_box, closed; rows active only while the toggle is on and the strip is not muted | n/a |
| STRIP_PT_effect_text_layout | 340 | location, alignment, anchor X/Y | n/a |
| STRIP_PT_scene | 642 | scene picker (New: scene.new_sequencer), View Layer, Input, Camera, Annotations, Film Transparent | n/a. View Layer's `template_search` over `strip.scene.view_layers` and `strip.scene.render.film_transparent` can't be strip-relative: the engine reads `scene.` as its root, which is the window's scene. So they sit in header-less child sections with `data` = `…active_strip.scene`, and refer to the strip's own values by rooted names. Because of that they come after the parent's rows, so the order is Scene, View Layer, Input… as Blender has it, but split across 3 sections. |
| STRIP_PT_scene_sound | 683 | Strip Volume | n/a |
| STRIP_PT_mask | 712 | mask picker, "Original frame range" (a value label) | n/a |
| STRIP_PT_movie_clip | 606 | clip picker, Use: 2D Stabilized / Undistorted, "Original frame range" (a value label) | n/a |
| STRIP_PT_adjust_comp | 974 | Blend, Opacity (slider) | n/a |
| STRIP_PT_adjust_transform | 998 | filter, position, Color's width/height, scale, rotation, origin, Mirror X/Y toggles | n/a |
| STRIP_PT_adjust_crop | 116 | min/max X/Y (closed) | n/a |
| STRIP_PT_adjust_video | 1042 | strobe, reverse frames (closed) | n/a |
| STRIP_PT_adjust_color | 1071 | saturation, multiply, multiply alpha, Convert to Float (closed) | n/a |
| STRIP_PT_adjust_sound | 902 | volume (sound or meta), sound.use_mono, pan (enabled by mono and `sequencer_scene.render.ffmpeg.audio_channels`), pitch correction, waveform ; Pan Angle (a value label) | n/a |
| STRIP_PT_time | 744 | channel, handles, duration, content start/duration/end, trims, sound offset, retiming keys; `enabled: not lock`. The "not effect" condition is `type not in` the EffectStrip types (including ADJUSTMENT) ; Playhead Offset and Scene Frame Range (value labels) | The SMPTE timecodes Blender writes as the handle and duration fields' own text (`text=smpte_from_frame(...)`). The header's `lock` (Blender: an icon at the header's right, `draw_header_preset`) is a `header_prop` check box before the title instead. Flagged: different placement, same property. |
| STRIP_PT_source | 477 | Sound: picker, filepath, Pack/Unpack, memory cache. Image: directory, colour space, alpha, Change Data/Files. Movie: filepath, colour space, stream, deinterlace. Multiview: use_multiview, views format, the `template_image_stereo_3d` rows (from `image_buttons.cc`) | `prop_with_menu`'s menu (a plain enum/string row instead). Sample Rate, Channels, Resolution and FPS are value labels |
| STRIP_PT_custom_props | 1103 | New (`wm.properties_add`, data_path `active_strip`) and `auto: custom`, as OBJECT_PT_custom_props | n/a |
| STRIP_PT_effect_text_style_presets | 37 | used as the Effect panel's `header_preset` menu | n/a |
| STRIP_PT_color_tag_picker | 44 | (popover, see STRIP_PT_strip) | n/a |

## properties_strip_modifier.py (L22) and `template_strip_modifiers` (C, `sequencer/intern/modifiers/`)

- **STRIP_PT_modifiers** (hide header): the `wm.call_menu` row, "Add Modifier", ADD icon, `name: SEQUENCER_MT_modifier_add`.
- **STRIP_PT_modifier**: `each: modifiers`, `each_context: modifier` (the header does `panel_context_pointer_set "modifier"`), `header: strip_modifier`. There are no header rows. The body follows each type's draw function:
  - BRIGHT_CONTRAST (`MOD_brightness_contrast.cc` L92): bright, contrast.
  - COLOR_BALANCE (`MOD_color_balance.cc` L276): color_multiply, correction_method. Then for each of Lift/Gamma/Gain (or Offset/Power/Slope): a label, the colour field, and "Invert". Each colour is Blender's wheel (`wheel`, cubic; `lock_luminosity` for gamma and gain, as the C code passes) with its colour row.
  - COMPOSITOR (`MOD_compositor.cc` L318, `compositor_nodes_caller_ui.cc` L311): the node_group picker while `show_group_selector`, with New = `node.new_compositor_sequencer_node_group` when empty or `node.duplicate_compositing_modifier_node_group` when set. Then the group's inputs as the engine's `compositor_inputs` rows (`draw_interface_root_panel_content`: the image and mask the modifier supplies left out, Blender's own usage, the group's panels). An Object, Font or Matrix input leaves the tab Blender's. Left out: the error message (an information label).
  - CURVES / HUE_CORRECT (`MOD_curves.cc` L102, `MOD_hue_correct.cc` L129): `curve: curve_mapping`. Blender's template options (`'c'` / `'h'` levels, brush tools) are not expressible.
  - MASK (`MOD_mask.cc` L77): the mask-input rows directly in the body.
  - TONEMAP (`MOD_tonemap.cc` L325), WHITE_BALANCE (L87), PITCH (`MOD_sound_pitch.cc` L36), ECHO (`MOD_sound_echo.cc` L33): their props, with Blender's mode conditions.
  - SOUND_EQUALIZER (`MOD_sound_equalizer.cc` L30): a header-less child, `each: graphics`, `curve: curve_mapping` and a "dB" label. Left out: the computed `clip_min_x` / "Hz" / `clip_max_x` labels.
  - **Mask Input** sub-panel (`layout.panel_prop(..., "open_mask_input_panel")` in every masked type; `draw_mask_input_type_settings`, `modifier.cc` L209): a closed child section for the 7 types that have it. It shows Type (expand), Mask (`prop_search` over `sequencer_scene.sequence_editor.strips_all`) for STRIP, and else input_mask_id and mask_time (expand). The sub-panel's open state isn't bound to `open_mask_input_panel`.
- The header's extra menu (`modifier_ops_extra_draw`: Duplicate, Copy to Selected, Move to First/Last, Compositor's `show_group_selector`) is the engine's `strip_modifier` header. Drag reordering uses `sequencer.strip_modifier_move_to_index`.

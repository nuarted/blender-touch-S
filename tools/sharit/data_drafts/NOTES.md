# SHARiT Data tab drafts (other object types): notes

The files: `properties_data_{empty,lattice,speaker,lightprobe,curves,pointcloud,volume,metaball}.json`.
`gen_data_drafts.py` writes them, one row per line. After an edit, run it again: `python3 gen_data_drafts.py <this folder>`.
`check_data_rna.py` checks them. It is adapted from `strip_drafts/check_strip_rna.py`:

    Blender --background --factory-startup --python check_data_rna.py -- properties_data_*.json

Result for Blender 5.3.0: **607 paths, 0 bad**, and no notes. The checker reports any `text` equal to the RNA name. Those texts are already dropped.

**How the checker works.** For each file it makes a throwaway object of the file's type with `bpy.data.objects.new` (an empty gets None data). `object.data` resolves to that data's ID struct, together with its refinements. For example, a light probe resolves to LightProbe, Sphere, Plane and Volume, not to the generic ID. The checker also checks that the object's `type` is one the file's `object.type` conditions name. It follows a collection's own struct (`attributes.active_index`, `elements.active`), checks icons and menus, and checks the `new` / `open` / `unlink` operators. Every operator used exists in that Blender: `wm.properties_add`, `geometry.attribute_add`, `geometry.attribute_remove`, `image.open`, `object.unlink_data`, `sound.open_mono`, `object.lightprobe_cache_bake` and `object.lightprobe_cache_free` (with `subset`).

**Planted errors.** A temporary copy with 3 wrong paths (`points_uu`, search `object.vertex_grups`, `shape_keys.animation_data.action_slott`) gave "43 paths, 3 bad", one line for each. A second copy changed one probe-type literal (`'VOLUMEX'`, used by 19 rows), one operator (`object.lightprobe_cache_bakee`) and put a Camera property (`lens`) on the probe. That gave "245 paths, 21 bad": 19 literal errors, the operator, and `lens`. Both copies were deleted.

**Conventions (mirroring `k_properties_data_camera` / `_light` / `_curve`).**
- Each set has `"root": "object"` and `"needs": "object.data"`. The exception is the empty set, which has `"needs": "object"` because an empty has no data and Blender's Data tab still shows its Empty panel.
- Every section's `when` starts with `object.type == '<TYPE>'`, which is the type behind Blender's `context.<type>` poll.
- The engine is added as in the camera set. `COMPAT_ENGINES` holding `BLENDER_RENDER` gets `CYCLES` too, because Cycles adds itself in `intern/cycles/blender/addon/ui.py` `get_panels`. So `{'BLENDER_RENDER','BLENDER_EEVEE','BLENDER_WORKBENCH'}` becomes `engine in {'BLENDER_EEVEE', 'BLENDER_WORKBENCH', 'CYCLES'}`. Lattice, metaball and empty have no engine check, as in Blender.
- Panel-wide `layout.active = ...` is written on each row as `"active"`.
- The context panel is `{"id_picker": "data", "text": "-"}`, as the other sets have it.
- The Animation panel (`PropertiesAnimationMixin` / `draw_action_and_slot_selector_for_id`) uses the rows the camera, light and curve sets use: Action, Slot and the "No animation yet" label. That label is SHARiT's own text, not Blender's.
- Custom Properties uses `wm.properties_add` with `data_path: object.data`, plus `auto: custom`.
- Panel order follows the `classes` tuple. Animation (`bl_order` 999) and Custom Properties (1000) come last.

## What is left out, everywhere
- The context panels' pinned-ID branch, `template_ID(space, "pin_id")`. Like the other sets, these drafts follow only `object.data`.
- A `needs` that holds while no section shows. In the Workbench engine a light probe shows no panels, so the native tab would be empty where Blender's is also empty.

## properties_data_empty.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_empty | 20 | Display As, Size; for an image empty: Offset X/Y (index 0/1), Depth (expand, `enabled: not show_in_front`), Side (expand), Show In: Orthographic / Perspective / Only Axis Aligned, Opacity (`color[3]`, slider, `leading: use_empty_image_alpha`) | `prop_decorator(ob, "color", index=3)` (L57): the keyframe decorator of the alpha. |
| DATA_PT_empty_image | 60 | `id_picker: data` with `open: image.open`, `unlink: object.unlink_data` | `template_image(ob, "data", ob.image_user, compact=True)` (L73), a C template (source, file, colour space, alpha, frames...). The Texture tab draft spells `template_image` out as rows and could be reused. Risk: the picker is on `Object.data`, whose RNA type is the generic ID; on an empty it holds an Image. Check on the iPad that the picker lists images. |

## properties_data_lattice.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_lattice | 21 | data picker | pin_id branch (L35) |
| DATA_PT_lattice | 38 | Resolution U/V/W, Interpolation U/V/W, use_outside, vertex_group (`search: object.vertex_groups`) | n/a |
| DATA_PT_lattice_animation | 70 | "Lattice" label with its action rows; "Shape Keys" label with its rows while `shape_keys` | n/a (the action rows are the shared convention) |
| DATA_PT_custom_props_lattice | 90 | New, custom properties | n/a |

## properties_data_speaker.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_speaker | 23 | data picker | pin_id branch (L42) |
| DATA_PT_speaker (Sound) | 45 | `id_picker: sound` with `open: sound.open_mono`; muted; volume (slider) and pitch with `active: not muted` | n/a |
| DATA_PT_distance | 70 | Volume Min / Max (sliders), attenuation, Max Distance, Distance Reference; all `active: not muted`; closed | `text_ctxt=i18n_contexts.id_speaker` (L89): the format has no translation context. |
| DATA_PT_cone | 98 | Angle Outer / Inner, cone_volume_outer (slider); `active: not muted`; closed | n/a |
| DATA_PT_speaker_animation | 126 | action rows | n/a |
| DATA_PT_custom_props_speaker | 135 | New, custom properties | n/a |

## properties_data_lightprobe.py

5.3 light probes are refined structs: LightProbeSphere, LightProbePlane and LightProbeVolume. Each row that uses a subtype's property is under that subtype's `type` condition, as Blender's draw code has it. The checker accepts a property that exists on any refinement, so it does not prove that a row's property belongs to the subtype its `when` names. I checked them by hand against the draw code.

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_lightprobe | 21 | data picker (EEVEE, Cycles) | pin_id branch (L39) |
| DATA_PT_lightprobe (Cycles) | 42 | per type: Distance/Radius/Size (`influence_distance`, by type and `influence_type`), falloff, intensity, Resolution X/Y/Z; Clipping Offset or Clipping Start / End | `text_ctxt=i18n_contexts.id_camera` on End (L86). Blender's commented-out `type` row (L52). |
| DATA_PT_lightprobe_visibility | 142 | child of DATA_PT_lightprobe: Bias, Bleed Bias, Blur (volume); visibility_collection with an `invert_visibility_collection` trailing toggle (ARROW_LEFTRIGHT) | n/a |
| DATA_PT_lightprobe_eevee | 89 | volume: intensity, normal/view/facing bias, validity and dilation thresholds, Radius; sphere: influence_type, Radius/Size, falloff; plane: Distance, Parallax | n/a |
| DATA_PT_lightprobe_capture | 165 | sphere: Clipping Start / End; plane: Clipping Offset | `text_ctxt` (L185) |
| DATA_PT_lightprobe_bake | 190 | a `buttons` row: `object.lightprobe_cache_bake` and `object.lightprobe_cache_free` (TRASH, no text), both `subset: 'ACTIVE'` | n/a |
| DATA_PT_lightprobe_bake_resolution | 210 | Resolution X/Y/Z, bake_samples, surfel_density | n/a |
| DATA_PT_lightprobe_bake_capture | 233 | Distance; Contributions: World, Indirect Light, Emission | n/a |
| DATA_PT_lightprobe_bake_clamping | 273 | Direct / Indirect Light; closed. This child comes before Offset, as in `classes`. | n/a |
| DATA_PT_lightprobe_bake_offset | 255 | surface_bias, escape_bias; closed | n/a |
| DATA_PT_lightprobe_parallax | 291 | `header_prop: use_custom_parallax`; parallax_type, Radius/Size; `active: use_custom_parallax`; closed | n/a |
| DATA_PT_lightprobe_display (Cycles) | 325 | plane: Arrow Size (`object.empty_display_size`), show_influence; volume/sphere: show_influence, show_clip; sphere: show_parallax (`active: use_custom_parallax`) | n/a |
| DATA_PT_lightprobe_display_eevee | 354 | volume/sphere: Data (`leading: use_data_display`) with Size (slider), show_clip, show_influence; sphere: show_parallax; plane: Arrow Size, Capture (`use_data_display`), show_influence | n/a |
| DATA_PT_lightprobe_animation | 389 | action rows (EEVEE only, as its COMPAT_ENGINES) | n/a. Blender has no Custom Properties panel for probes. |

## properties_data_curves.py (hair Curves)

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_curves | 22 | data picker | pin_id branch (L41) |
| DATA_PT_CURVES_attributes | 152 | `list: attributes` (active `attributes.active_index`, 3 rows, detail domain + data_type, `item_when: not is_internal` as CURVES_UL_attributes' filter); remove; `menu: CURVES_MT_attribute_context_menu` | The add button is Blender's menu `CURVES_MT_add_attribute` (L84, L178). The list's `add` key takes an operator, so the draft uses `geometry.attribute_add`, which is that menu's "Custom..." item. The menu's standard items (radius, color, each disabled once it exists, L88–105) are left out. **Flagged: substitute.** The UI list's name filter and alphabetical sort (L114) are left out too. |
| DATA_PT_curves_surface | 44 | surface; with a surface: UV Map (`search: surface.data.uv_layers`, GROUP_UVS); without: UV Map as a plain field, `active: surface` (false) | n/a |
| DATA_PT_curves_animation | 186 | action rows | n/a |
| DATA_PT_custom_props_curves | 195 | New, custom properties | n/a |

## properties_data_pointcloud.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_pointcloud | 21 | data picker | pin_id branch (L39) |
| DATA_PT_pointcloud_type | 119 | type (POINTS / GAUSSIAN_SPLAT); closed | n/a |
| DATA_PT_pointcloud_attributes | 136 | the same list as Curves, `menu: POINTCLOUD_MT_attribute_context_menu` | The `POINTCLOUD_MT_add_attribute` menu (L52; radius, color, id, velocity) is replaced by `geometry.attribute_add`, as for Curves. **Flagged.** The row shows the name and data_type only, as POINTCLOUD_UL_attributes (L107); no domain. |
| DATA_PT_custom_props_pointcloud | 170 | New, custom properties | n/a. Blender has no Animation panel for point clouds. |

## properties_data_volume.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_volume | 22 | data picker | pin_id branch (L40) |
| DATA_PT_volume_grids | 93 | `list: grids` (active `grids.active_index`, 3 rows, detail data_type) | `volume.grids.load()` (L105), which Blender calls in draw so the grids exist. The engine doesn't call it, so the list can be empty until something else loads the grids. **Flagged.** VOLUME_UL_grids shows the name as a plain label (not editable); whether SKListView offers a rename there is not checked. |
| DATA_PT_volume_file | 44 | filepath (no label); is_sequence; Frames, Start, Offset, Mode while is_sequence | `volume.grids.load()` (L56). The error labels "Failed to load volume:" and `grids.error_message` (L72–77): a computed label. |
| DATA_PT_volume_viewport_display | 146 | wireframe_type, Detail (`active` by BOXES/POINTS), density, interpolation_method | n/a |
| DATA_PT_volume_viewport_display_slicing | 173 | `header_prop: display.use_slice`; slice_axis, slice_depth with `active: display.use_slice` | Blender's `bl_label` is "" and the header is the check box with its RNA name. The section's `title` is "Slice", the property's RNA name. **Flagged.** |
| DATA_PT_volume_render | 110 | render.space; under Cycles: step_size, clipping, precision, velocity_grid, velocity_unit, velocity_scale | n/a |
| DATA_PT_volume_animation | 205 | action rows | n/a |
| DATA_PT_custom_props_volume | 214 | New, custom properties | n/a |

## properties_data_metaball.py

| Panel | L | Described | Left out |
|---|---|---|---|
| DATA_PT_context_metaball | 21 | data picker | pin_id branch (L34) |
| DATA_PT_metaball | 38 | Resolution Viewport, Render, Influence Threshold, Update on Edit | n/a |
| DATA_PT_mball_texture_space | 60 | use_auto_texspace, texspace_location, texspace_size; closed | n/a |
| DATA_PT_metaball_element | 77 | `data: object.data.elements.active`: a section whose data is None isn't drawn (`collect_visible`), which matches Blender's poll. type, stiffness, radius, use_negative, hide; Size X (cube, ellipsoid, capsule, plane), Y (cube, ellipsoid, plane), Z (cube, ellipsoid) | n/a |
| DATA_PT_metaball_animation | 116 | action rows | n/a |
| DATA_PT_custom_props_metaball | 120 | New, custom properties | n/a |

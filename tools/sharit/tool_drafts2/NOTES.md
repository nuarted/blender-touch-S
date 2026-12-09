# Tool tab drafts 2: legacy Curve, Surface, Text, Metaball, Lattice, Point Cloud edit, Particle Edit, and the Sculpt / mesh paint non-brush sets

Abbreviations for Blender 5.3's `scripts/startup/bl_ui/` (this tree's copy): tsys =
`space_toolsystem_toolbar.py`, tcommon = `space_toolsystem_common.py`, toolbar =
`space_view3d_toolbar.py`, workspace = `properties_workspace.py`, paint_common =
`properties_paint_common.py`.

The JSON files come from `gen_drafts2.py` (`python3 gen_drafts2.py [OUT_DIR]`). It holds the shared
row groups, copied from `tool_drafts/properties_tool_edit_mesh.json`: Select, Cursor, Transform,
Annotate, Drag, Add Primitive and Workspace. If a decision changes, change the generator, not the
JSON.

| File | Mode (CTX_MODE_) | Sections | Rows |
|---|---|---|---|
| `properties_tool_edit_curve.json` | EDIT_CURVE | 4 | 65 |
| `properties_tool_edit_surface.json` | EDIT_SURFACE | 4 | 39 |
| `properties_tool_edit_text.json` | EDIT_TEXT | 4 | 20 |
| `properties_tool_edit_metaball.json` | EDIT_METABALL | 4 | 39 |
| `properties_tool_edit_lattice.json` | EDIT_LATTICE | 4 | 39 |
| `properties_tool_edit_pointcloud.json` | EDIT_POINTCLOUD | 4 | 39 |
| `properties_tool_particle.json` | PARTICLE | 8 | 52 |
| `properties_tool_sculpt_tools.json` | SCULPT, tool without brushes | 9 | 150 |
| `properties_tool_vertex_paint_tools.json` | PAINT_VERTEX, tool without brushes | 5 | 34 |
| `properties_tool_weight_paint_tools.json` | PAINT_WEIGHT, tool without brushes | 6 | 54 |
| `properties_tool_texture_paint_tools.json` | PAINT_TEXTURE, tool without brushes | 7 | 47 |

(Sections include the children: the Workspace section counts as 3.)

## Which panels Blender shows

The Properties Tool tab is `ED_view3d_buttons_region_layout_ex(C, region, "Tool")`
(space_buttons.cc:596). It shows the 3D View sidebar's panels whose category is "Tool" and whose
context is one of `ED_view3d_buttons_contexts` (space_view3d.cc:1199-1290). For example, Curve and
Surface edit mode both use `.curve_edit`, and Sculpt uses `.paint_common` plus `.sculpt_mode`. Panels
without a context show in every mode. The list below was made by asking Blender 5.3 on the Mac
which Panel classes qualify in each mode. They are shown in registration order: space_view3d, then
toolbar's `classes`, then workspace.

- **Curve, Surface, Text, Metaball, Lattice and Point Cloud edit**: Blender 5.3 has no panel with
  the context `.curve_edit`, `.text_edit`, `.mball_edit`, `.lattice_edit` or `.pointcloud_edit`.
  These modes show only Active Tool (`VIEW3D_PT_active_tool_duplicate`) and Workspace.
- **Particle Edit**: Active Tool; Particle Tool (toolbar:247); Options (toolbar:1422) with
  Cut Particles to Shape (:1484) and Viewport Display (:1503); Workspace. Brush Asset and Brush
  Settings are hidden here, because `get_brush_mode` returns None in PARTICLE (paint_common:242).
- **Sculpt, tool without brushes**: Active Tool; Dyntopo (toolbar:914); Remesh (:966);
  Symmetry (:1050); Options (:997) with Gravity (:1026); Workspace.
  - Brush Asset (:304) and Brush Settings (:313) poll on `active_tool_uses_brushes`, so they are
    hidden.
  - Particle Tool polls on `particle_edit_object`, so it is hidden.
- **Vertex Paint, tool without brushes**: Active Tool; Symmetry (:1229); Workspace. Options
  (:1213) always polls False.
- **Weight Paint, tool without brushes**: Active Tool; Symmetry (:1144); Options (:1187, no poll);
  Workspace.
- **Texture Paint, tool without brushes**: Active Tool; Symmetry (:1293); Options (:1339, polls a
  brush) with External (:1268); Workspace.

**Tools without brushes**, from tsys:3936-4275, the checker's tool lists minus USE_BRUSHES tools:
- **Sculpt**: the 16 mask, hide, face set and trim gesture tools; Line Project; Mesh, Cloth and
  Color Filter; Edit Face Set; Mask by Color; Move, Rotate, Scale and Transform; the six Add
  Primitive tools; the four annotate tools.
- **Vertex and Texture Paint**: the select group (only with a paint mask) and the annotate tools.
- **Weight Paint**: Gradient, Sample Weight and Sample Vertex Group. With an armature in Pose Mode
  it also has Cursor and the five transform tools. Then the select group (with a mask or a pose
  object) and the annotate tools.

**Point Cloud edit exists in 5.3** (tsys:4083), with the default tools minus Shear.

## Conventions (as in tool_drafts/)

- **Active Tool section**: `data: scene.tool_settings`. It starts with
  `{"label": "@tool", "tool_icon": true}` and a separator. Each tool's `draw_settings` rows follow,
  gated `tool == '...'`. The Drag rows come last (`tool_fallback and tool != tool_fallback`), as in
  `properties_tool_edit_mesh.json`.
- **Text edit has no Drag rows.** The mode has no `builtin.select` group, so `idname_fallback` is
  empty (tcommon:846-847). For the same reason Sculpt has none either.
- **Vertex, Weight and Texture Paint keep the generic Drag rows.** Their fallback exists only while
  the select group does.
- **Tools that draw no settings** get only the label row:
  - every mode: Tweak, Measure;
  - Curve: Extrude to Cursor, Radius, Tilt;
  - Text: Select Text;
  - Weight Paint: Sample Vertex Group (and Sample Weight; see its row in the Weight Paint table).
- **Labels** are given only where Blender's `text=` differs from the RNA name.
- **Panel ids, titles, closed state and order** are Blender's. Polls are written as `when`.

## Particle Edit: `tool` inside a ParticleEdit section

`RnaResolver::resolve` (sharit_panel_bind.cc:628) answers the condition name `tool` (the active
tool's idname) before it looks for any property. So `ParticleEdit.tool` is written with its full
path, `scene.tool_settings.particle_edit.tool`. The Particle Tool body is gated on the active tool
being one of the seven `builtin_brush.<Name>` tools (`generate_from_brushes`, tsys:1489), which is
the panel's `tool_context.use_brushes` test.

## Left out, per set

### Shared rows (in every set that has them)

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Select Box / Circle / Lasso `mode` | tsys:454, 470, 486 | `expand`, `text: "-"` | `icon_only=True`: the segments show names and icons |
| Annotate tools' layer row | tsys:205-209 | `scene.annotation.layers.active_note` as a pull-down titled "Annotation" | The active layer's `color`: `context.active_annotation_layer` has no RNA path. Also the `TOPBAR_PT_annotation_layers` popover's content (the layer list, add/remove, opacity) and the note's truncation (tsys:181-186) |
| Annotate placement `in {'SURFACE', 'STROKE'}` | tsys:222 | `== 'SURFACE'` | (`STROKE` is not an item in 5.3, so nothing is lost) |
| Drag popover (`TOPBAR_PT_tool_fallback`) | tcommon:846-865, 870-910 | `workspace_tool_type` expanded with the heading "Drag", one `wm.tool_set_by_id` button per select tool, and the fallback tool's own settings while FALLBACK | `depress=` on the current fallback tool's button (tcommon:906). Panel rows have no depress |
| Workspace > Filter Add-ons | workspace:53-90 | header toggle only | `template_list("WORKSPACE_UL_addons_items")` (workspace:71) and the unknown add-ons box (both inherited from tool_drafts/) |

### properties_tool_edit_curve.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Draw (`curve_draw_settings`) | tsys:1252-1311 | every row of the non-header branch, including `curves.draw`'s Curve 2D and As NURBS, which the legacy tool also draws (tsys:1308) | none |
| Curve Pen | tsys:1345-1348 | `close_spline`, `extrude_handle` | none |
| Extrude | tsys:1328-1336, 101-105 | `tool_gizmo:VIEW3D_GGT_xform_extrude.axis_type` expanded | none |
| Randomize | tsys:1388-1392 | uniform, normal, seed | none |
| Move / Rotate / Scale / Scale Cage / Transform / Shear | tsys:312-433 | orientation slots 1-3; Gizmos: + Drag Action | none |

### properties_tool_edit_surface.json, _edit_metaball.json, _edit_lattice.json, _edit_pointcloud.json

The shared rows only (Point Cloud has no Shear). Nothing else is left out.

### properties_tool_edit_text.json

Cursor and annotate rows only. Select Text draws nothing (tsys:1442-1450). Nothing else is left
out.

### properties_tool_particle.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Particle Tool | toolbar:247-301 | Radius; Count, Interpolate, Steps and Keys (Add); Strength; Length / Puff Mode; Puff Volume; Deflect Emitter (`leading` toggle) | none |
| Options: particle systems list | toolbar:1438-1443 | `list` of `object.particle_systems` with 2 rows, shown only when there are 2 or more (`particle_systems[1]`) | `maxrows=3`; the `UI_UL_list` filter options |
| Options: point cache list | toolbar:1445-1459 | the active particle system's `point_caches` list, while Editing Type is Particles and there are 2 or more caches | The Cloth and Soft Body caches (`for md in ob.modifiers: if md.type == pe.type`, toolbar:1452). No path reaches "the modifier whose type is Editing Type". Also `maxrows=3` |
| Options rows | toolbar:1461-1481 | the warning labels, Auto-Velocity, Mirror X / Topology (Add), Preserve | Blender reads `pe.object`. The draft uses the `object` root, which in Particle Edit is the same (active) object |
| Viewport Display | toolbar:1503-1531 | Path Steps, Children / Particles, Fade Time (`leading`) | none |

### properties_tool_sculpt_tools.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Mask, Hide and Face Set gestures (box / lasso / line / polyline), the Trim tools, Line Project | tsys:1576-1912 | each tool's operator properties; the lasso tools' Stabilize Stroke, Radius and Factor (the Properties branch, `extra = True`) | none |
| Mesh Filter / Cloth Filter | tsys:1917-1962 | all rows; `deform_axis` / `force_axis` are `expand` (an enum flag in a row draws expanded) | none |
| Color Filter | tsys:1966-1992 | Type; Color, Secondary Color and the flip button (icon); Strength | The three items share one aligned row in Blender. Here they are three rows |
| Edit Face Set, Mask by Color | tsys:1994-2031 | all rows | none |
| Move / Rotate / Scale / Transform | tsys:314-317, 409-421 | `sculpt.transform_mode` before the orientation slot | none |
| Add Primitive tools | tsys:546-583 | the same rows as Edit Mesh | `draw_settings_defaults_init` (tsys:590-606, 612...751): Blender writes the Sculpt defaults for Base / Height origin and aspect into the tool's stored properties while drawing. That is a write, not a row. Until those properties are set, the native rows show the operator's defaults instead of Sculpt's |
| Dyntopo | toolbar:914-963 | as the brush set (`k_properties_tool_sculpt`), header toggle by operator | The eyedropper shares a row with Resolution in Blender (toolbar:953); here it is its own row (icon) |
| Remesh | toolbar:966-994 | as the brush set | The eyedropper is its own row (toolbar:985) |
| Symmetry | toolbar:1050-1097 | Mirror, Lock and Tiling (`with` rows); Feather; Radial; Tile Offset; Symmetrize | **Merge Distance**: `WindowManager.operator_properties_last("sculpt.symmetrize").merge_tolerance` (toolbar:1096). The last-used operator properties have no root |
| Options > Gravity | toolbar:1026-1047 | Factor and Orientation, greyed by `has_gravity` | Blender's draw reads `sculpt.brush.sculpt_capabilities` and errors with no brush. The draft hides the sub-panel then (guard added) |

### properties_tool_vertex_paint_tools.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Symmetry | toolbar:1229-1254 | Mirror (`with`), Radial | none |
| (Options) | toolbar:1213 | not drawn: it polls False | none |

### properties_tool_weight_paint_tools.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Gradient | tsys:2227-2258 | Weight and Strength (brush or unified, per `use_unified_*`; `header=True`, so no unified or pressure toggles); Type expanded | none |
| Gradient's "Falloff" popover (`VIEW3D_PT_tools_weight_gradient`) | tsys:2258, toolbar:816-851 | drawn inline: the falloff preset expanded and titled "Falloff", and the custom curve | The popover button itself. Also `template_curve_mapping`'s `use_negative_slope` / `show_presets` options (toolbar:846-851): it is a plain `curve` row |
| Sample Weight | tsys:2194-2213 | label row only | The computed label `"Weight: {:.3f}"` (tsys:2204): the format's value labels run Python and are allowed only in SHARiT's built-in sets |
| Cursor / transform tools (with a pose object) | tsys:4212-4219 | the shared rows | none |
| Symmetry, Options | toolbar:1144-1210 | as the brush set | none |

### properties_tool_texture_paint_tools.json

| Panel / tool | L | Described | Left out |
|---|---|---|---|
| Symmetry | toolbar:1293-1327 | Mirror. With `show_experimental_texture_paint` (paint_common:214: `preferences.experimental.use_3d_texture_paint` and a Draw / Mask brush): Tiling, Feather, Radial, Tile Offset | none |
| Options > External | toolbar:1339-1369, 1268-1290 | both branches (in the experimental one only Dither, greyed); External's rows | Apply and Apply Camera Image share a row in Blender; here they are two rows |

## Validation (run)

`Blender --background --factory-startup --python tool_drafts2/rna_check_tooltab2.py -- --space
SpaceProperties --toolbar <this tree>/scripts/startup/bl_ui/space_toolsystem_toolbar.py
tool_drafts2/properties_tool_*.json` (Blender 5.3.0 on the Mac): **0 problems in each of the 11
files.**

The checker also prints a note for each file: the mode's tools that the file never names. Each one
listed is a tool that draws no settings in Blender:
- Curve: Extrude to Cursor, Measure, Radius, Tilt;
- Surface, Metaball, Lattice and Point Cloud: Measure;
- Text: Measure, Select Text;
- Weight Paint: Sample Weight, Sample Vertex Group (its computed label is left out).

The copy still gives 0 problems on the five original tool_drafts files it was written for (Object,
Edit Mesh, Edit Armature, Pose, Edit Curves).

`rna_check_tooltab2.py` is a copy of `reports/redesign/tools/rna_check_tooltab.py` (that file is
not in this tree). It adds:
- the new file names → modes;
- `object.data` typed per mode: Curve, SurfaceCurve, TextCurve, MetaBall, Lattice, PointCloud;
- tool lists that the original parser could not read: lambdas, static methods returning tool
  groups (`_defs_weight_paint.poll_select_tools`), `ToolDef.from_dict` entries (`_sculpt_tool`,
  `_brush_tool`), and `generate_from_enum_ex` (Particle brushes, from `ParticleEdit.tool`'s RNA
  items);
- the select group found by `builtin.select` where it is not the first entry;
- for the four `*_tools` files, a problem for any `tool` literal that names a USE_BRUSHES tool;
- the coverage note.

**Planted errors**: a temporary copy of the Sculpt set had six errors planted:
1. a brush tool literal (`builtin_brush.mask`);
2. a bad `tool_op:` property;
3. an unknown row key;
4. a bad enum literal behind `tool_op:`;
5. an unknown operator;
6. an unclosed parenthesis in a `when`.

The checker reported all 6. The copy was deleted.

Not checked by the checker: `auto` rows, `heading` text, whether a `list` row's `text: "-"` reads
well, and whether the native grammar accepts every expression. The checker parses expressions as
Python. The drafts use only `and`, `or`, `not`, `in`, `==`, `!=`, `( )`, `[N]` and `True`/`False`,
which the grammar in sharit_panel_desc.cc:126-135 lists.

## For wiring (not done here)

`sharit_panels.mm` `panel_set_for_tab` (case BCONTEXT_TOOL) needs these changes:
- the six edit modes and Particle Edit added to the `modes[]` table;
- in the brush modes, `mode_tool_uses_brush ? m.set : "<mode>_tools"` in place of `nullptr`;
- each set registered as a built-in description.

The `modes[]` loop runs before the `ob->type != OB_MESH` early return, so the non-mesh edit modes
fit there; the four `*_tools` sets go in the mesh-only brush-mode table.

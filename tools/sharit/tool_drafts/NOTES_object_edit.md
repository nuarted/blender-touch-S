# Tool tab drafts: Object, Edit Mesh, Edit Armature, Pose, Curves Edit

Files: `properties_tool_object.json`, `properties_tool_edit_mesh.json`,
`properties_tool_edit_armature.json`, `properties_tool_pose.json`, `properties_tool_edit_curves.json`.
Source: `tooltab_inventory.md` sections 2-8, checked against Blender 5.3's `scripts/startup/bl_ui`
(`space_toolsystem_toolbar.py` = tsys, `space_toolsystem_common.py` = tcommon,
`space_view3d_toolbar.py` = toolbar, `properties_workspace.py`).

Check: `tools/rna_check_tooltab.py` (Blender 5.3, background) reports 0 problems for each file.
No false positives were left over to explain. The checker was also run on a deliberately broken
file and caught every planted error: unknown keys, a bad `tool_op` / `tool_gizmo` property, an
unknown operator or gizmo group, a tool idname from another mode, a `tool_fallback` outside the
select group, a bad enum literal behind `tool_op:`, a syntax error, a non-boolean `leading`, and
`object.data` typed by mode.

## Gaps: what Blender draws that the format can't express, and what the drafts do instead

1. **Drag popover drawn inline** (tcommon.py:846-865, `TOPBAR_PT_tool_fallback` space_topbar.py:129,
   tcommon.py:870-910). Blender shows a popover button labelled "Active Tool" or the fallback
   tool's name.
   - The drafts draw `workspace_tool_type` expanded under the heading "Drag" (`text: "-"`, because
     the property's RNA name is also "Drag"), then one `wm.tool_set_by_id` row per select tool
     (`as_fallback`, `space_type='VIEW_3D'`).
   - **Missing: `depress=`** on the current fallback tool's button (tcommon.py:903-906). Panel
     operator rows have no depress (`depress` is parsed only for header items with `kind`). The
     current choice shows only as the "Select" segment plus that tool's settings below.
   - **Added: a "Select" (`FALLBACK`) segment.** Blender's popover shows only the `DEFAULT` item
     (`prop_enum`). The extra segment sets the same property, which a select button sets too
     (wm.py:2412).
   - While the Drag tool is Select, its settings follow, as in tcommon.py:793-803. Blender draws
     them with the *active* tool's stored operator properties, which is what `tool_op:` reads, so
     they are the same rows as the select tools' own.
2. **Select Box / Circle / Lasso `mode` with `icon_only=True`** (tsys.py:454, 470, 487). No key
   makes an expanded enum show icons only. The rows are `expand` + `text: "-"`, so the segments
   show each item's name and icon.
3. **Annotate tools' layer row** (tsys.py:198-205): `row.prop(gpl, "color", text="Annotation")`
   plus `popover("TOPBAR_PT_annotation_layers", text=active_note)`.
   - In 5.3 the active annotation layer (`context.active_annotation_layer`) has no RNA path.
     `AnnotationLayers` has only `active_index` and `active_note`, with no `active` pointer, and
     `layers[N]` needs a literal index.
   - Also, the inventory's `scene.grease_pencil` is **`scene.annotation`** in 5.3.
   - Did: one row, `scene.annotation.layers.active_note`, labelled "Annotation". It is a pull-down
     of the layers: it shows the active note as Blender's popover button does, each item carries
     the layer-colour icon, and a pick sets the active layer.
   - Missing: editing the layer colour, and the popover's own content (the layer list, add and
     remove, opacity).
   - Blender shows the row only with an active layer. The draft gates on `scene.annotation`,
     because conditions have no `>=` and `active_index` is unsigned.
   - Risk: `active_note`'s item function (`rna_annotation_active_layer_itemf`,
     rna_annotations.cc:237) returns no items when the context is null. The native pull-down must
     build its items with a `bContext`.
4. **Annotate placement `in {'SURFACE', 'STROKE'}`** (tsys.py:216). `STROKE` is no longer an item
   of `annotation_stroke_placement_view3d` in 5.3 (the items are CURSOR, VIEW and SURFACE), so the
   drafts use `== 'SURFACE'`, which is equivalent. The inventory's `use_annotate_stroke_endpoints`
   is `use_annotation_stroke_endpoints`.
5. **Bevel `template_curveprofile(tool_settings, "custom_bevel_profile_preset")`** (tsys.py:1022).
   Done as `{"curve": "custom_bevel_profile_preset"}` plus the template's own two toggles,
   `use_sample_straight_edges` and `use_sample_even_lengths`
   (interface_template_curve_profile.cc:521-522), as the Bevel modifier's description does.
6. **Workspace** is copied verbatim from `k_properties_tool_sculpt`. Its `WORKSPACE_PT_addons` body
   is empty there and here: the `template_list("WORKSPACE_UL_addons_items", ...)` with custom
   filtering and sorting, and the unknown add-ons box of `wm.owner_disable` buttons
   (workspace.py:43-90). This gap is inherited, not new.
7. **Panels without `use_property_split`**: Edit Armature "Options" (toolbar.py:188) and "Pose
   Options" (toolbar.py:201) draw check boxes with the label on the right. The format has no
   per-section split switch, so they render as ordinary rows. "Affect Only" stays a label row, as
   Blender draws it, followed by the "Locations" switch.
8. **Active tool label**: Blender's label is `"    " + label` with the tool's `.dat` icon
   (tcommon.py:831). The drafts use `{"label": "@tool", "tool_icon": true}` as specified.

## Decisions (faithful, but worth knowing)

- In every file, the active tool section has `data: scene.tool_settings`, so tool-setting names
  are relative. Every other path is rooted (`tool_op:`, `tool_gizmo:`, `scene.`, `preferences.`).
  Rows for different tools are mutually exclusive by `when`. Tools with identical rows share one
  row (`tool in {...}`): orientation slot 1 for Move and Transform, slot 2 for Rotate and Shear,
  slot 3 for Scale and Scale Cage, and the interactive add rows for the six Add tools.
- **Transform**'s "Gizmos:" label (tsys.py:409) shows only `if layout.use_property_split`. That is
  always true in the Tool tab, so the label is unconditional for that tool. Drag Action is hidden
  while `workspace_tool_type == 'FALLBACK'`, as in Blender.
- **Interactive add**: Blender's non-header path draws the "extra" rows inline (tsys.py:563-583),
  so there is no "..." popover. `draw_settings_defaults_init` acts only in Sculpt, so it does not
  matter here.
- **Object Mode can have no active object.** A section whose data resolves to null is skipped
  along with its children (sharit_panels.mm `collect_visible`, :1531-1534). So the "Options"
  parents (Object, Edit Mesh) take `data: scene.tool_settings` instead of the `object` root.
  Blender shows them without a poll.
- **Edit Mesh "Options" > "Transform"** has the same rows as `k_popover_mesh_options`
  (Mirror X / Y / Z as one `with` row).
- **Tools that draw no settings** get only the label row: Tweak, Measure, Breakdowner, Push,
  Relax, Extrude Manifold, Extrude Individual, Offset Edge Loop Cut, Push/Pull, To Sphere, Rip
  Edge, Roll, B-Bone Size, Bone Envelope, Extrude to Cursor (armature), Radius and Tilt. Add Cube
  gets only the shared add rows.
- **Not checked by the checker**: `auto` rows (the Workspace custom properties), `heading` text,
  and whether a mode's tools are all covered. Coverage was checked by hand against
  tsys.py:3942-4040.

# popovers5: the 3D View's last overlay popovers

Sets (in `source/blender/editors/sharit/sharit_panel_builtin.cc`, after `k_popover_overlay_bones`):

| Blender panel | set name | constant |
|---|---|---|
| `VIEW3D_PT_overlay_edit_curve` | `popover_overlay_edit_curve` | `k_popover_overlay_edit_curve` |
| `VIEW3D_PT_overlay_edit_curves` | `popover_overlay_edit_curves` | `k_popover_overlay_edit_curves` |
| `VIEW3D_PT_overlay_sculpt_curves` | `popover_overlay_sculpt_curves` | `k_popover_overlay_sculpt_curves` |
| `VIEW3D_PT_overlay_grease_pencil_options` + child `VIEW3D_PT_overlay_grease_pencil_canvas_options` | `popover_overlay_grease_pencil` | `k_popover_overlay_grease_pencil` |

Registered in `native_popover_set` (`sharit_touch_layout.mm`). Both the top row's Mode Overlays
button (`sk_modeOverlays` -> `open_popover`) and Blender-drawn popovers (`touch_popover_set`,
used by `sharit_popups.mm`) look sets up there. The Canvas child is a sibling section after
its parent, as the other overlay sets list their children.

Check: `Blender --background --factory-startup --python tools/sharit/popovers5/check_popovers5.py -- source/blender/editors/sharit/sharit_panel_builtin.cc`

## Left out or approximated

- Polls use `context.mode` (`scripts/startup/bl_ui/space_view3d.py:7648`, `:7678`, `:7741`).
  Conditions have no `context.mode`, so these are written as `object.mode` + `object.type`
  (`'EDIT'` + `'CURVE'`, `'EDIT'` + `'CURVES'`, `'SCULPT_CURVES'`), as the existing overlay sets do.
- Grease Pencil Options' heading is a dict keyed by `context.mode` (`space_view3d.py:8166-8176`):
  it is written as six label rows, each with a `when` on `object.mode`.
- Two-column `layout.split()` rows (`space_view3d.py:8178`, `:8200`, `:8209`) are one row per
  setting: the format has no split.
- Fade Inactive Objects' trailing toggle `use_gpencil_fade_gp_objects` (`space_view3d.py:8197`)
  sits in Blender's `sub` that greys with `use_gpencil_fade_objects`. A trailing toggle only
  follows the row's `enabled` (`sharit_panels.mm:5644`), so it does not grey with the leading
  switch.
- Canvas: `col.active = use_gpencil_grid` (`space_view3d.py:8241`) greys the X-Ray toggle
  (`:8246`) too. The trailing toggle does not follow `active` (`sharit_panels.mm:5644`), so it
  stays ungreyed. The value and its leading switch do grey.
- Vertex Paint Opacity's `enabled` uses `VIEW3D_PT_shading.get_shading(context)`
  (`space_view3d.py:8218`). In the 3D View that is `space.shading`, which the set uses.

## Seen in passing (not changed)

- The top row shows the Grease Pencil Mode Overlays button only in the `grease_pencil_*` modes
  (`sharit_touch_layout.mm:4063`). Blender's panel also polls true in Object Mode with a
  Grease Pencil object active. There, the set is reached only through Blender's own header popover.
- The existing Bones set's `when` names `pose_object` (`sharit_panel_builtin.cc:2865`), which is not
  a root that `split_root` in `sharit_panel_bind.cc` knows.

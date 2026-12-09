# SHARiT's Touch interface

SHARiT is Blender 5.3 for the iPad. This page describes the **Touch** interface style: what it
is made of, where the code lives, how each part hands its work back to Blender, the development
switches that turn each part off, and every hook it needs in Blender's own files.

Code: `source/blender/editors/sharit/` (the `edsharit` module, iOS only), the control kit in
`intern/sharit_kit/` (`SK*` classes), and SHARiT's window-manager files in
`source/blender/windowmanager/intern/` (`wm_ios_*`, `wm_sharit_*`). The project's decisions are
in `SHARiT_IOS_PLAN.md` ("Decisions"); comments that say "decision N" point there.

## 1. The interface styles

`Preferences > Interface > Interface Style` (`U.interface_style.style`, RNA
`PreferencesView.interface_style`, `rna_userdef.cc`):

| Identifier | Value | Shown as | What it is |
|---|---|---|---|
| `CLASSIC` | 0 | Desktop | Blender's own interface, one to one, for a mouse and keyboard. Touch-friendly behaviour (larger hit areas, finger edge moves, no tooltips under a finger) still applies through `WM_ios_touch_ux()`. |
| `TOUCH` | 1 | Touch | Blender's interface redesigned for touch: the main editor fills the screen; floating glass controls, a dock and a drawer; Blender's menus, popups, dialogs and file selector shown with native iPadOS controls. Called "Classic Touch" or "style 1" in older comments. This page. |
| `NATIVE_IOS` | 2 | SHARiT | SHARiT's own interface: native controls over the 3D Viewport (`wm_ios_native_ui.cc`). Not covered here. |

The rule for every part of Touch: **Blender keeps the logic, SHARiT only shows it.** A native
control reads Blender's data (RNA, a popup block, an operator's properties) and gives its answer
back through Blender's own path (an RNA set with its update and undo push, a button's own
function, `EVT_FILESELECT_EXEC`), so operators run in Blender's code and context, undo and
Adjust Last Operation work as on the desktop, and switching the style back shows Blender's own
interface with nothing lost. Nothing Touch does is written into a file: a file saved in Touch
opens the same in Desktop or desktop Blender.

Almost every Touch part checks `frame_active()` (`ED_sharit_frame.hh`): interface style 1 with
its frame on.

## 2. The frame and the layout

**The screen frame** (`ED_sharit_frame.hh`, `sharit_screen_frame.cc`). One editor, the *main
editor*, fills the window: the editor the user put full screen in this workspace, else the
largest 3D View, else the largest editor (`frame_main_area`). The workspace's other editors
live in:

- **the dock** (right): the Outliner above the Properties editor, each open or closed on its
  own (`frame_dock_part_set`), closed by default, drawn as rounded glass
  (`wm_sharit_dock_glass.cc`);
- **the drawer** (bottom): one more editor (the user's pick, else the first timeline-type one),
  with detents and a collapsed state (`frame_drawer_*`);
- everything else is kept off screen (`frame_area_hidden`).

Only the areas' run-time rectangles change (`area_calc_totrct` asks `frame_area_rect`); the
screen's verts, edges, areas and regions stay exactly as Blender keeps and saves them. There are
no area edges, corner action zones or edge drags in the frame. Touch has no status bar
(`frame_status_bar_hidden`): what it says appears natively only while there is something to
say (a report, a running job: the layout's capsules); a modal operator's header text
(`ED_area_status_text`) is kept for the native header (`frame_area_status_text`).

**The touch layout** (`sharit_touch_layout.mm`) over the main editor:

- the top row (40 pt, black fading to clear): the S menu; New, Open, Save, Import, Export; the
  File, Edit, Render, Window and Help menus; the workspace button and the file name; Scene,
  Render, Help and Preferences;
- the main editor's header as floating glass groups. The 3D View's (mode, View / Select / Add /
  Object; orientation, pivot, snapping, proportional editing; visibility, gizmos, overlays,
  X-ray, shading) is built in code. Other editors' headers (Image Editor, Movie Clip editor,
  node editors...) are *described headers* (`sharit_header.mm`, `sharit_header_builtin.cc`):
  panel sets whose sections are glass groups;
- the puck (`SKPuck`: Shift, Ctrl and Alt keys for a finger, and the Quick Menu; `SKPuckControls`:
  an on-screen stick and L1/L2, merged into the controller state every reader gets), the asset shelf
  (`sharit_asset_shelf.mm`) and the status capsules.

`region_visible_rect_calc` gives Blender the part of the main editor the native controls leave
visible, so View All, the navigation gizmo and region overlap respect them.

**Native editors.** The Outliner (`sharit_outliner.mm`: Blender builds the tree and keeps its
state; SHARiT draws a reusing list and handles gestures through `outliner_item_select` and
Blender's drop operators), the Image Editor (`sharit_image_editor.mm`) and the Movie Clip editor
(`sharit_clip_editor.mm`) draw their regions natively on a shared canvas host
(`sharit_editor_canvas.mm`, `sharit_frame_strip.mm`); the node editors are in
`editors/sharit/node/`.

## 3. The panel engine and described panels

**Descriptions** (`sharit_panel_desc.hh`, decision 15). A *panel set* is data (JSON): sections,
rows and buttons in Blender's order, naming properties by RNA path and operators by idname, with
small conditions in a subset of Python's expression syntax (`when`: `rotation_mode ==
'QUATERNION'`, `type in {'MESH', 'CURVE'}`, `engine == 'BLENDER_EEVEE'`). Each set is SHARiT's
re-description of Blender's Python panels (`scripts/startup/bl_ui/*.py`, Blender 5.3) with the
same names, order and conditions.

A label Blender computes in Python (`layout.label(text="{:d} Hz".format(sound.samplerate))`) is a
*value label* row (`value_label`): Blender's caption, and the expression lifted from the panel,
recorded with its file and line (`from`). Blender's own Python runs it on each refresh of the
host, never in a draw callback, with `C` (the context), `D` (the row's data) and
`smpte_from_frame`. None hides the row; a failure shows an empty value, traced once per label.
A section whose data Blender reaches through a function (an Image strip's current element) has
`"data": "py:<expression>"`: Blender's Python finds the struct, named by its ID and path (or as
`(owner, "collection", index)`), and the rows bind to it through RNA. Each runs once per refresh.
Expressions are taken only from the built-in sets: one in a file, a registered set or an add-on
is dropped with a warning. `tools/sharit/strip_drafts/check_value_labels.py` checks them
against a Blender update.

A colour Blender shows as a wheel (`template_color_picker`) is a colour row with `"wheel": true`
(and Blender's `lock_luminosity`, `cubic`): the kit's `SKInlineColorPicker`, the hue and
saturation wheel with a value strip beside it, the colour's row below (a tap opens the full
picker with its RGB, HSV and Hex values). It writes the same property, as the swatch does.

Built-in sets:

| File | Holds |
|---|---|
| `sharit_panel_builtin.cc` | the Properties tabs (Object, modifiers, data, material, render, output, view layer, scene, world, physics, particles...), the 3D View's popovers (overlays, shading, gizmos), the paint modes' Tool tab |
| `sharit_props_more_builtin.cc` | further Properties tabs (Bone first) |
| `sharit_header_builtin.cc` | the described headers of editors other than the 3D View (the Image and Movie Clip editors', the Timeline's: shown in the floating row for the main editor, and for the drawer's editor in a bar along the drawer's top, the drawer's area starting below it), and their popovers |
| `sharit_props_drafts_builtin.cc` | **generated**: the Texture tab, Freestyle's sections, the Image and Movie Clip editors' Tool tab sets |
| `sharit_tooltab_builtin.cc` | **generated**: the Tool tab of the other modes (`properties_tool_*`) |
| `sharit_tooltab2_builtin.cc` | **generated**: the Tool tab of the edit modes of legacy curves, surfaces, text, metaballs, lattices and point clouds, Particle Edit, and Sculpt and the paint modes with a tool that uses no brushes (`tool_drafts2`) |
| `sharit_data_builtin.cc` | **generated**: the Data tab of empties, lattices, speakers, light probes, hair curves, point clouds, volumes and metaballs (`data_drafts`) |
| `sharit_strip_builtin.cc` | **generated**: the Video Sequencer's Strip and Strip Modifiers tabs |

The two generated files are made by the generators in `tools/sharit/` (see that folder's
README): edit the drafts there and regenerate, never the `.cc`. A file
`Documents/sharit_panels/<name>.json` on the device replaces a built-in set at run time, so a
fix can be tried without a rebuild.

**Binding** (`sharit_panel_bind.cc`): resolves RNA paths, reads each property's metadata (name,
description, type, unit, ranges, step, enum items, icons) and animation state, and writes
through RNA as Blender's buttons do (update, auto-keying, the info report, an undo push at the
end of an edit). No UIKit there.

**Native rows** (`sharit_panels.mm`): for a Properties region showing a supported tab, a view
over the region holds the kit's sections built from the description. Blender lays out no panels
there (`buttons_main_region_layout` hands the region to `properties_region_layout`). Each
redraw refreshes the rows in place, or rebuilds them when a condition changed what shows.
Controls never touch Blender directly: edits go into a queue that `main_loop_tick` (called from
`WM_main_loop_body`) runs with a real context, once per main-loop iteration. The long-press menu
runs Blender's own property operators with the row standing in for the active button
(`active_property_override`, asked by `context_active_but_prop_get`). Pinch scales text and
icons per editor type. The same rows serve the dock's Tool tab, the described headers, the
settings sheet and the node inspector (`panel_rows_view`). Where a block has no description,
*auto rows* are made from the operator's or struct's own properties.

## 4. The popup hook

Every popup Blender builds goes through `popup_block_create`
(`interface_region_popup.cc`), which asks `popup_block_native` (`sharit_popups.mm`,
`ED_sharit_popups.hh`) whether SHARiT shows it. What it takes, by what the block holds:

| Block | Shown as | File |
|---|---|---|
| all menu items (operators, toggles, submenus, labels, separators) | the kit's menu | `sharit_popups.mm` |
| a pie menu | the kit's pie | `sharit_popups.mm` |
| an operator's settings dialog (`WM_operator_props_dialog_popup` and the like: its properties, a confirm button) | a form sheet with Cancel and the operator's own confirm name; the rows are the panel engine's on the operator's properties | `sharit_settings_sheet.mm` |
| a search (operator and menu search, enum search, a data-block picker, the node editor's link-drag and Find Node) | a native list in a popover near the top; Blender keeps searching (`searchbox_native_items`, `searchbox_native_set_active`) | `sharit_search_list.mm` |
| a search Blender lays out as a grid of previews (`template_ID_preview`, a picker with pictures) | a native grid in the same popover: each cell Blender's preview (a placeholder until Blender's preview job makes it) and the name; Blender's columns, fewer where narrow; the same typing, pick and cancel | `sharit_search_list.mm`, `sharit_popups.mm` (`touch_preview_grid_off_`: Blender's own) |
| an information dialog (About) | a text sheet with links | `sharit_info_sheet.mm` |
| a panel's popover (`wm.call_panel`, a popover button in a header or panel Blender draws) | the kit's popover beside what opened it, never over it: the panel's described rows (the top row's table, `touch_popover_set`), else rows made from Blender's block, each naming its setting by an address (`@id:<session_uid>/<path>`, `@prefs/<struct>.<property>`) and an operator's button as an operator row; a popover with anything those rows can't show stays Blender's own, its panel listed to be described | `sharit_popups.mm` |
| the asset shelf popover (`ASSETSHELF_PT_popover_panel`: every brush pick in Sculpt and the paint modes, the tool column's Brushes button included) | the native shelf grid (`sharit_asset_shelf.mm`, the drawer's view) in the kit's popover, on Blender's own shelf for the popup (its catalog and search its own, the drawer's left alone); a pick through the shelf type's activate operator, as Blender's | `sharit_popups.mm` |

Confirmations (`WM_operator_confirm_ex`) and the splash screen don't go through a popup block:
they are asked directly (`operator_confirm_native`, `splash_native`) as an action sheet or alert
(`sharit_dialogs.mm`) and the welcome sheet (`sharit_welcome.mm`).

How Blender's popup stays sound underneath: its region is hidden, not removed; its modal
handler keeps running with its context (events meant for it are held, `popup_event_held`); a
picked item runs through Blender's own button code (`ui::button_execute`) and Blender's handler
closes the popup on its normal return path (`menuretval`). A hardware key (Esc, Return) still
reaches Blender's handler; the native view follows when the region is gone. A dialog's answer
runs Blender's own popup callbacks in the window, area and region the operator asked in; when
those are gone (a file load, a style switch) only the cancel callback runs, exactly once on
every path. Anything not taken stays Blender's own popup, drawn with Liquid Glass behind it
(`wm_draw.cc`), and the native views step aside while it is open.

## 5. Files: the picker, the Save sheet, the options sheet, Link / Append

All in `sharit_files.mm`. Blender asks for a file through `WM_event_add_fileselect`; in Touch
the hook in `wm_handler_fileselect_do` asks `fileselect_native` first, which reads what the
operator wants from its own properties (as the File Browser does: `filemode`, the `filter_*`
flags, `check_existing`, `files` / `directory` / `filename` / `filepath`):

- **Open** (a file, several files or a folder): `UIDocumentPickerViewController` in place,
  limited to the operator's file types. A file or folder outside the app's container is
  security-scoped: its access is taken, kept for the session and remembered as a bookmark
  (`GHOST_SystemIOS.mm`).
- **Save** (Save, Save As, Save Copy, an exporter): the **Save sheet**
  (`sharit_settings_sheet.mm`): the name, the place (Choose Folder opens the folder picker), and
  below them the operator's own options as rows of the panel engine (*auto rows* on the
  operator's properties, the File Path, Directory and File Name left out as the File Browser
  leaves them out). Replacing an existing file asks first. Confirm writes `filepath` and sends
  `EVT_FILESELECT_EXEC`.

Cancel anywhere sends `EVT_FILESELECT_CANCEL`. A File Browser opened as an editor stays
Blender's. An unreadable file is asked about natively (`file_unreadable_ask`, from
`WM_file_read`).

- **Link / Append** (`WM_OT_link`, `WM_OT_append`, `FILE_LOADLIB`; while the options sheet is
  held, its options are flat rows in a sheet of their own): the picker for the `.blend`, then its contents as a native list: Blender's own
  listing (`BLO_blendhandle_get_linkable_groups`, `BLO_blendhandle_get_datablock_names`), kinds as
  sections, a search, checkmarks, one kind per run as in Blender (the footer under the kind with
  picks says so); then a sheet with the file and the picked names at the top and the
  operator's own options below, its button Link or Append. The answer is Blender's:
  `directory` "<file>.blend/<Kind>/", `filename`, `files`, then `EVT_FILESELECT_EXEC`.

**Held** (built and checked on the Mac; held until after the hand test, the user's decision):
the Save sheet's options stay flat rows until then.

- **The options sheet**: the Save sheet's options exactly as Blender's File Browser lays them
  out. Blender's own `uiTemplateOperatorPropertyButs` (the exporter's `draw`, with its layout
  panels) draws into a popup block with a stand-in File Browser in the context, so draws that
  check `space_data` see what they expect; the block goes through the popup hook as a settings
  sheet, its layout panels becoming the sheet's sections (a tap opens or closes Blender's own
  panel state).

## 6. Development switches

A switch is on when the newest file `Documents/<prefix><n>` on the device holds "on"
(`GPU_ios_dev_switch`, `gpu/metal/mtl_ios_shader_stats.mm`). Each turns a Touch part off,
giving Blender's own interface for it back:

| Switch | Read in | Turns off (or on) |
|---|---|---|
| `touch_timeline_header_off_` | `sharit_touch_layout.mm`, `sharit_header.mm` | the Timeline's native header (Blender's own header in the drawer and as the main editor) |
| `touch_view_text_off_` | `sharit_view_text.mm` | the main 3D view's native readouts (Blender's own text) |
| `touch_frame_off_` | `sharit_screen_frame.cc` `frame_active()` | the whole frame, and with it almost all of Touch (Blender's own screen) |
| `touch_statusbar_on_` | `sharit_screen_frame.cc` `frame_status_bar_hidden()` | brings Blender's status bar back |
| `touch_popovers_off_` | `sharit_popups.mm` `supported_popover()` | native popovers (Blender's own) |
| `touch_shelf_popover_off_` | `sharit_popups.mm` `supported_popover()` | the native asset shelf popover (Blender's own popup) |
| `touch_popups_off_` | `sharit_popups.mm` `popups_active()` | every native popup: menus, settings sheets, searches, info sheets |
| `touch_pies_off_` | `sharit_popups.mm` `supported_pie()` | native pie menus |
| `touch_files_off_` | `sharit_files.mm` `fileselect_native()`, `file_unreadable_ask()` | the picker and the Save sheet (Blender's File Browser) |
| `confirm_native_off_` | `sharit_dialogs.mm` | native confirmations |
| `welcome_native_off_` | `sharit_welcome.mm` `splash_native()` | the welcome sheet (Blender's splash) |
| `touch_glass_off_` | `wm_sharit_dock_glass.cc` | the dock's glass |
| `sharit_image_native_off_` (and `_paint_off_`, `_mask_off_`, `_udim_off_`, `_channels_off_`) | `sharit_image_editor.mm` | the native Image Editor, or one of its modes |
| `sharit_clip_native_off_` | `sharit_clip_editor.mm` | the native Movie Clip editor |
| `sharit_panels_` | `sharit_panels.mm` `switch_on()` | forces native panels outside the frame (on by default inside) |
| `sharit_outliner_` | `sharit_outliner.mm` | forces the native Outliner outside the frame (on by default inside) |
| `sharit_nodes_` | `node/sharit_node_canvas.mm` | turns the native node canvas **on** (off by default while in progress) |

Two others with their own readers: `Documents/sharit_header_<space>` holding "off" turns one
editor's described header off (`sharit_header.mm`); `Documents/sharit_panels/<name>.json`
replaces a panel set (section 3).

**Development requests.** The device checks drive the app through request files
`Documents/<name>_request` (one line, `tag|step`), answered by an appended line in
`Documents/run/`: `touch_files_request` (`sharit_files.mm`: the picker and the Save sheet), `touch_modifier_request` and the other dock requests (`sharit_dock_check.mm`),
`touch_header_request`, `touch_sidebar_request`, `touch_shelf_request`, `sharit_key_request`,
`sharit_screenshot_request` (`sharit_touch_layout.mm`), `touch_popups_check_request`
(`sharit_popups.mm`), `sharit_panels_selftest_request` (`sharit_panels.mm`),
`sharit_outliner_selftest_request` (`sharit_outliner.mm`), `number_pad_request`
(`sharit_number_pad.mm`). Every `.py` dropped in `Documents/run/` is run once and moved to
`run/done/`.

## 7. Hooks in Blender's own files

Every hook is small and under `#ifdef WITH_APPLE_CROSSPLATFORM` unless marked *no ifdef*. One
line each: file, function, what it does. Hooks for touch-friendly behaviour in every style
(`WM_ios_touch_ux()`) are marked *(touch UX)*; the rest are Touch's.

### Interface (`source/blender/editors/interface/`)

- `interface_handlers.cc` `context_active_but_prop_get()`: a native panel row stands in for the active button (`active_property_override`).
- `templates/interface_template_id.cc` `context_active_but_prop_get_templateID()`: a native data-block picker row stands in for the template's button, so Blender's Open and Unlink (`font.open`, `sound.open`, `font.unlink`) assign to the row's property (`active_property_override`).
- `interface_handlers.cc` `foreach_semi_modal_but_as_active()`: a native popup's search field waits for a tap, so the keyboard doesn't come up on open.
- `interface_handlers.cc` `region_handler()`: a finger move enters the button under it.
- `interface_handlers.cc` `popup_handler()`: holds events back from a popup shown natively.
- `interface_handlers.cc` `do_button()` via `button_ios_finger_drag_passes()`: a finger drag on a tap-only control passes on to scrolling *(touch UX)*.
- `interface_handlers.cc` `button_tooltip_timer_reset()`: no tooltips under a finger *(touch UX)*.
- `interface_handlers.cc` `textedit_begin()`, `textedit_end()`, `do_but_textedit()`: the on-screen keyboard and its text.
- `interface_handlers.cc` `apply_but_TOG()`, `apply_but_ROW()`, `apply_but_TAB()`: a haptic tick.
- `regions/interface_region_popover.cc` `popover_panel_type_get()` (new): which panel a popover shows, for its native rows.
- `regions/interface_region_popup.cc` `popup_block_create()`: SHARiT may present the built block natively (`popup_block_native`).
- `regions/interface_region_search.cc` `searchbox_native_items()`, `searchbox_native_set_active()` (new): a search box's rows for the native list, and the pick back.
- `regions/interface_region_search.cc` `searchbox_create_generic_ex()`: the box holds more rows when a native list shows it.
- `templates/interface_template_running_jobs.cc` `running_job_native()`, `running_job_native_cancel()` (new): the running job for the native progress capsule.
- `interface_query.cc` `button_find_touch_slop()` (new), in `button_contains_point_px()` and `button_find_mouse_over_ex()`: a finger's hit area grown toward 44 pt *(touch UX)*.
- `interface_widgets.cc` `widget_state()`, `widget_state_menu_item()` via `ios_hover_shown()`: no hover left after a finger lifts *(touch UX)*.
- `interface_widgets.cc` `widget_draw_icon()`: menu checkboxes as checkmarks; the S menu's mark.
- `interface_widgets.cc` `widget_optionbut()`: a checkbox drawn as a switch.
- `interface_icons.cc` `icons_init()`: Blender's icons as SF Symbols (`ios_symbol_for_icon`).
- `interface_style.cc` `style_init()`: the system font unless Preferences name one.
- `resources.cc` `init_default()`: the Liquid Glass default theme.

### Screen (`source/blender/editors/screen/`)

- `area.cc` `area_calc_totrct()`: an area's rectangle is the frame's (`frame_area_rect`).
- `area.cc` `region_visible_rect_calc()`: the part of the main editor the native controls leave visible.
- `area.cc` `region_rect_recursive()`, `region_overlap_fix()`: regions the native controls replace take no room.
- `area.cc` `region_azones_add()`, `area_azone_init()`: no reopen tabs or corner zones in the frame.
- `area.cc` `ED_area_status_text()`: a modal operator's header text kept for the native header.
- `screen_draw.cc` `ED_screen_draw_edges()`: no edges in the frame.
- `screen_edit.cc` `ED_screen_set_active_region()`: areas under the dock don't become active.
- `screen_geometry.cc` `screen_geom_find_active_scredge()`, `ED_screen_ios_finger_edge()` (new): no edge picking in the frame; a wider band for a finger elsewhere *(touch UX)*.
- `screen_ops.cc` `actionzone_area_poll()`, `actionzone_invoke()`: no action zones in the frame.
- `screen_ops.cc` `area_move_invoke()`, `region_scale_invoke()`, `area_join_invoke()`: finger edge moves, resizes and editor moves with haptics *(touch UX)*.
- `blenkernel/intern/screen.cc` `BKE_screen_area_map_find_area_xy()` *(no ifdef)*: asks the hook pointer `BKE_screen_area_frame_find_cb` (set by `sharit_screen_frame.cc`), so hit tests use the frame's rectangles.

### Editors (`source/blender/editors/space_*/`)

- `space_buttons/space_buttons.cc` `buttons_main_region_layout()`: native panels take the Properties region (`properties_region_layout`).
- `space_buttons/buttons_texture.cc` `ED_buttons_texture_user_select()` (new): the native Texture tab's user pick.
- `space_outliner/space_outliner.cc` `outliner_main_region_draw()`: the native Outliner draws the region.
- `space_image/space_image.cc` `image_main_region_draw()`: the native Image Editor draws the region.
- `space_clip/space_clip.cc` `clip_main_region_draw()`, `clip_preview_region_draw()`, `clip_channels_region_draw()`: the native Movie Clip editor draws them.
- `space_node/space_node.cc` `node_main_region_draw()`, `ED_spacetype_node()`: the native node canvas; the node editors' described headers registered.
- `space_node/node_draw.cc` `node_layout_only()` (new), `node_extra_info_texts()`: Blender's node layout without drawing, and nodes' info lines as text.
- `uvedit/uvedit_smart_stitch.cc` `ED_uvedit_stitch_preview_get()` (new): Stitch's preview as data for native drawing.
- `space_view3d/view3d_draw.cc` `view3d_draw_region_info()`: the main view's info text (name, selection, grid unit, engine info, statistics) read for the native readouts (`view3d_info_native_begin` / `_end`, `sharit_view_text.mm`).

### Window manager (`source/blender/windowmanager/`)

- `intern/wm.cc` `WM_main_loop_body()`: the native side's tick (`main_loop_tick`) once per loop.
- `intern/wm_event_system.cc` `wm_handler_fileselect_do()`: the native file selector first (`fileselect_native`).
- `intern/wm_event_system.cc` `area_event_inside()`, `wm_event_do_handlers()`: events over the dock are the dock's.
- `intern/wm_event_system.cc` `wm_event_add_ghostevent()`, `wm_tablet_data_from_ghost()`: notes whether a finger or the Pencil made an event *(touch UX)*.
- `intern/wm_operators.cc` `WM_operator_confirm_ex()`: confirmations asked natively (`operator_confirm_native`).
- `intern/wm_operators.cc` `wm_operatortypes_register()`: registers `WM_OT_ios_switch_interface`.
- `intern/wm_splash_screen.cc` `wm_splash_invoke()`: the welcome sheet in place of the splash (`splash_native`).
- `intern/wm_files.cc` `WM_file_read()`: an unreadable file asked about natively (`file_unreadable_ask`); security-scoped access around the read.
- `intern/wm_draw.cc` `wm_draw_window_onscreen()` with `glass_draw_region()` (new): Liquid Glass behind Blender's menus, popovers and tooltips; the dock and drawer drawn rounded.
- `gizmo/intern/wm_gizmo_map.cc` `WM_gizmomap_prepare()` (new): gizmos kept current for natively drawn regions.

### RNA and GHOST

- `blenfont/intern/blf_default.cc` `BLF_draw_default()` with `BLF_draw_default_capture_set()` (new): while set, the text is handed over instead of drawn (the 3D view's info text).

- `makesrna/intern/rna_userdef.cc` `rna_def_userdef_view()` *(no ifdef)*: the styles' names Desktop, Touch, SHARiT.
- `intern/ghost/intern/GHOST_WindowIOS.mm` (iOS only): `GHOST_iosSetNumberPad()` (the kit's number pad for Blender's number fields), `GHOST_iosCommitTextEntry()` (a native view ends a text entry), the panel chrome for temporary windows (Preferences with Done), `ghost_ios_forward_pointer()` (native canvases hand gestures to Blender).
- `intern/ghost/intern/GHOST_SystemIOS.mm` (iOS only): security-scoped access and bookmarks for files outside the app (`startSecurityScopedFileAccess()`, `file_bookmark_store()`).

Hooks for sculpting, drawing, the GPU and view navigation are other parts of SHARiT and are
not listed here.

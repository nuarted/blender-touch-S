# The native canvas host and its editors (SHARiT, Touch)

SHARiT's Touch interface (interface style 1) shows some of Blender's 2D editors through a native
canvas: a UIKit view with a Metal layer placed over the editor's region, into which the editor's
content is drawn through Blender's own GPU module. Blender keeps all logic (data, operators,
modal operators, keymaps, undo, notifiers); the canvas only draws, routes touches, and puts
native interface (Apple's kit) around the content. Classic Desktop (style 0) and the SHARiT
interface (style 2) never get a canvas: the host refuses any other style.

The rule for what is native: the content of an editor (an image, a clip with its tracks and
masks, curves, keyframes, node pictures) may be Blender's own drawing called into the canvas;
everything around it (frame strips, rulers, status text, lists, menus) is native.

## The host: `source/blender/editors/sharit/sharit_editor_canvas.{hh,mm}`

API v1 since 2026-11-23, extended without breaking it:

| Version | What it added |
|---|---|
| v1 | One host per region; `CanvasClient` = `SpaceAdapter` (the editor's 2D space and Blender's pan and zoom) + `GestureHandler` (taps, drags, long press, hand-over to Blender's tools) + `ContentDrawer` |
| v1.1 | Blender's viewport structure as a second kind of target (`ContentDrawer::wants_viewport`, `draw_viewport`) |
| v1.2 | The native frame strip (`frame_strip_set`, `sharit_frame_strip.{hh,mm}`) and status line (`status_text_set`) |
| v1.3 | A finger's reach for picking (`GestureHandler::finger_reach`) |
| v1.4 | Reach for drags that end on a target (`finger_reach_carries`, `finger_reach_end`); the status line clear of a client's own views |
| v1.5 | VoiceOver on a canvas's content (`AccessibilityItem`, `CanvasClient::accessibility_list`; the Clip view's tracks first) |
| v1.6 | Add-ons' and tools' draw callbacks (`ED_region_draw_cb_draw`): after the content the host calls a region's POST_VIEW list (in the View2D's space) and POST_PIXEL list (region pixels); PRE_VIEW is the client's (in a viewport region Blender's image engine covers it); `ContentDrawer::own_callbacks` makes a client take care of all of them itself (the Movie Clip editor, for now) |
| v1.7 | A client may draw its content with Blender's draw manager into the region's own GPUViewport and copy it into the viewport targets (`DrawInfo::color_tx`, `overlay_tx`); `DrawInfo::view_callbacks_drawn` then tells the host the draw manager called PRE_VIEW and POST_VIEW, and the host calls only POST_PIXEL |
| v1.7 (cont.) | Each host has its own target framebuffer, freed only with the host (a shared one left other canvases black); the module's `canvas_info` reports a canvas's drawable, frames and wrapper cache for checks of a black canvas; the validity pass also removes the canvas of a region that is hidden, too small, or has an empty visible rectangle |
| v1.8 | `call_in_region(region, fn)`: a client's native views run Blender code in the region's own context (window, area, region), e.g. the Dope Sheet's filter field setting `filter_text` through RNA; `dev_type` (module `canvas_type`) types into a client's `SKTextField` for checks |
| v1.8 (cont.) | A tap the client hands to Blender carries its Shift, Ctrl and Alt: the host holds them in GHOST for the tap (`setGamepadModifierKeys`, as the puck's keys) and puts the puck's own state back after, so Blender's Shift-click extends |
| v1.8 (cont.) | The plain target draws with Blender's own pixel-space offset (-0.01, `wmOrtho2_region_pixelspace`), the client's content and its POST_PIXEL callbacks, so 1 px lines and half-pixel edges land in Blender's columns |

The host lives in an overlay window above Blender's, places its view over the region's visible
rectangle, draws at most once a display frame from inside Blender's region draw, steps aside
(Blender draws the region) while one of Blender's own popups is over it, keeps its native views
clear of the Touch layout's views (`touch_layout_native_rects`, 10 pt between), and removes a
canvas within 0.2 s when its region is gone, hidden, or its area changed to another editor.

Touch routing: the client's own tap is asked first for every tap; a one-finger or Pencil gesture
the client hands to Blender (`forward_to_blender`) goes through GHOST's own touch-to-event path
(`GHOST_iosForwardPointer`), so Blender's tools and modal operators run as with a mouse; two
fingers pan and pinch natively; a long press opens the client's menu or runs its own action.

### Two kinds of target

- **The plain target** (default): the layer itself, display values, blended as display values,
  as Blender draws a region that is not a viewport region (Movie Clip editor, Graph, Dope Sheet,
  NLA), in region pixels with Blender's -0.01 pixel-space offset.
- **Blender's viewport structure** (opt-in): a float color target (scene linear) and an 8-bit
  sRGB overlay target, merged as Blender merges a viewport: with color management set
  (`ColorSource::managed`, the default: Image Editor, 3D view, sequencer preview) by the display
  shader, `(picture^2.2 * (1 - overlay.a) + overlay)^(1/2.2)`; without it (node editors) by the
  plain merge (the sRGB curve itself).

## The clients

| Client | File | Covers | Off switch (a file `Documents/<name><ms>` saying "on") |
|---|---|---|---|
| Image Editor and UV Editor | `sharit_image_editor.mm` | View, UV, Paint, Mask modes; the display channels Color and Alpha, Color, Alpha, R, G, B (Z is Blender's drawing for now); tiled images (UDIM); render results and the compositor's Viewer; metadata, sample line, render marks, frame strip; long press menus by mode | `sharit_image_native_off_` (all), `..._paint_off_`, `..._mask_off_`, `..._channels_off_`, `..._udim_off_`, `..._linear_off_` (the plain target in place of the viewport structure) |
| Movie Clip editor, Clip view | `sharit_clip_editor.mm` | The frame, tracks and markers, plane tracks, masks, stabilization, distortion grid, annotations, gizmos; frame strip and status line; VoiceOver for tracks | `sharit_clip_native_off_` |
| Movie Clip editor, Graph and Dopesheet | `sharit_clip_editor.mm` | The curves and keyframe rows by Blender's own functions, the native time ruler (the frame strip's ruler form) | `sharit_clip_native_off_` |
| Movie Clip editor, the Dopesheet's track list | `sharit_clip_editor.mm` | A native column over Blender's channels region: one row a track at Blender's own pitch, selection by Blender's operator, the lock through RNA | `sharit_clip_native_off_` |
| Dope Sheet and Timeline, main region | `sharit_action_editor.mm` | Blender's own `action_main_region_draw` run whole into the canvas (`action_main_region_draw_sharit`), the time scrub left out; the native ruler strip and the current frame's line | `sharit_timeline_native_off_` |
| Dope Sheet's channels (and the Timeline's) | `sharit_action_editor.mm` | A native list over Blender's channels region: rows from Blender's own filtered channels (`ANIM_animdata_filter`) at Blender's places and pitch; a tap on a name is Blender's `anim.channels_click`; the triangle and the toggles run Blender's own button for their setting (`ANIM_channel_draw_widgets` into an unshown block, the button picked by the setting's pointer and bit, `button_execute`, `button_undo_queue`, `button_funcs_after_apply`), so the callback, notifier and undo step are Blender's; the name filter as a native search field; the group colours under Blender's preference | `sharit_timeline_native_off_` |
| Graph Editor and Drivers, main region | `sharit_action_editor.mm` | Blender's own `graph_main_region_draw` and its overlay run whole (`graph_main_region_draw_sharit`), the interface left out (time scrub, scrub box, scrollers; the value scale kept); the ruler strip and current frame's line in the Graph Editor | `sharit_graph_native_off_` |
| NLA, main region and track list | `sharit_action_editor.mm` | Blender's own `nla_main_region_draw` (`nla_main_region_draw_sharit`), the ruler strip and current frame's line; the track list as the same native list (its own filter, `NLATRACK_FIRST_TOP` and step, solo), Push Down on the action line by Blender's `NLA_OT_action_pushdown` with the row's index | `sharit_nla_native_off_` |
| Node editors | `node/sharit_node_canvas.mm` (a separate client of the host) | | `sharit_nodes_off_` (the canvas is on by default) |

Since v1.7 the Image and UV Editor's content is Blender's draw manager's (`DRW_draw_view`, as `image_main_region_draw` runs it): the picture, the background and checker, the UV grid, UV faces and edges, UDIM marks, the clone source, the mask overlay, the 2D cursor, annotations and the tools' view callbacks. What Blender draws after it in its region draw is drawn after it here too (the compositor viewer's render region, mask splines, the UV custom region, the sample line, metadata, gizmos, the tools' and paint cursors); the interface stays native (status line with render marks and the viewer's Text Info, frame strip, menus). `sharit_image_drw_off_` brings the earlier native content back.

`sharit_canvas_count_` (on) makes the host write its drawn-frame count for checks.

## Hooks in Blender's files

One early return at the top of each region draw that a canvas covers; Blender draws as always
when the call returns false.

- `source/blender/editors/space_image/space_image.cc`, `image_main_region_draw`: `ed::sharit::image_editor_region_draw`.
- `source/blender/editors/space_clip/space_clip.cc`, `clip_main_region_draw`: `ed::sharit::clip_editor_region_draw`.
- `source/blender/editors/space_clip/space_clip.cc`, `clip_preview_region_draw`: `ed::sharit::clip_editor_preview_region_draw`.
- `source/blender/editors/space_clip/space_clip.cc`, `clip_channels_region_draw`: `ed::sharit::clip_editor_channels_region_draw`.
- `source/blender/editors/space_action/space_action.cc` (`action_intern.hh`): `ed::sharit::action_region_draw` at the top of `action_main_region_draw`, `action_main_region_draw_sharit` beside it (Blender's draw under a static flag that leaves the time scrub out), `action_channel_region_v2d_height_sharit` (the channels' View2D height by Blender's own code) and `ed::sharit::action_channels_region_draw` in `action_channel_region_draw`.
- `source/blender/editors/space_graph/space_graph.cc` (`graph_intern.hh`): `ed::sharit::graph_region_draw`, `graph_main_region_draw_sharit`, one-line guards in the overlay draw.
- `source/blender/editors/space_nla/space_nla.cc` (`nla_intern.hh`): `ed::sharit::nla_region_draw`, `nla_main_region_draw_sharit`; `ed::sharit::nla_tracks_region_draw` and `nla_track_region_height_sharit` for the track list.
- `source/blender/editors/interface/interface_handlers.cc`, `interface_intern.hh` (inside `WITH_APPLE_CROSSPLATFORM`): `button_funcs_after_apply` (a button's postponed functions now, as after an event) and `button_undo_queue` (the undo step a click would queue: `button_execute` queues none).
- `source/blender/gpu/GPU_matrix.hh`, `gpu_matrix.cc`: `GPU_matrix_sharit_flip_y_set/get` (the canvas's drawable rows run top to bottom).
- `source/blender/gpu/GPU_sharit_frame.hh`, `metal/mtl_sharit_frame.mm`: `GPU_sharit_canvas_wrap_drawable`, `GPU_sharit_canvas_present`.
- `intern/ghost/intern/GHOST_WindowIOS.mm`: `GHOST_iosForwardPointer` (the hand-over to Blender's events).
- `source/blender/gpu/metal/mtl_ios_shader_stats.mm`: `GPU_ios_dev_switch` (the development switches above).

## Checks

The device checks are kept outside the tree (`reports/viewport_data/tools/`); the development
hooks they use are in `source/blender/python/intern/bpy_sharit_frame.cc` (module `_sharit_frame`:
`canvas_state`, `canvas_tap`, `canvas_drag`, `canvas_long_press`, `canvas_text`, `canvas_layout`, `canvas_accessibility`, `canvas_type`, `canvas_info`, `image_pass_set`). The channel list writes the last toggle tap to the canvas text (`anim tap row N <channel> <setting>: button found|disabled|none, before -> after; undo steps a -> b, active '<step>' -> '<step>'`). Every land test starts with the front check (`front_check.sh`: SHARiT's own picture against the device's screenshot, 40 x 30 places; not in front aborts the run uncounted).

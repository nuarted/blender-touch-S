# Native node editors and the native Sequencer timeline (Touch)

In the Touch interface style, SHARiT draws the node editors (Shader, Geometry Nodes, Compositor,
Texture) and, behind a development switch, the Video Sequencer's timeline with a native canvas: the
shared canvas host (`source/blender/editors/sharit/sharit_editor_canvas.hh`, see
`canvas_host_and_editors.md`) owns the region's drawing, touches and gestures; Blender keeps the data,
the operators, undo and evaluation. Classic Desktop and SHARiT's own style draw Blender's editors
unchanged.

## The node canvas (`source/blender/editors/sharit/node/`)

| File | What it does |
|---|---|
| `sharit_node_canvas.mm` | Whether the canvas draws a region (`node_region_native`), the region draw (`node_region_draw`), the View2D adapter for pan and zoom, the status line (context path, compositor text info), the VoiceOver list of the nodes and frames in sight |
| `sharit_node_layout.cc/.hh` | Blender's node layout done natively (`layout_tree`): node sizes, socket places, panels, frames; rows measured in kit rows (44 pt) |
| `sharit_node_draw.cc` | Everything drawn: grid, zones, frames, links, nodes, sockets, panels, comments, reroutes, the lines over nodes, previews, annotations, the compositor's backdrop and render region |
| `sharit_node_gestures.cc` | Taps, drags, long press: selection, collapse arrow, header symbols, panel headers, resize by an edge, stroke tools (Cut Links, Mute Links, Add Reroute), lasso and circle select and annotating (Blender's `NODE_OT_select_lasso`, `NODE_OT_select_circle`, `GPENCIL_OT_annotate`), box select, link to viewer (a tap with Ctrl and Shift held), a socket's tooltip (a finger held on it), the backdrop's move, sample and viewer border, the finger's reach for sockets, the hand-over to Blender's operators |
| `sharit_node_body.cc` | Which panel set a node's body shows; heights of bodies and inputs' rows; custom (Python) node types described from their RNA properties |
| `sharit_node_body_descriptions.cc` | GENERATED: the node bodies' panel sets (see Sources below) |
| `sharit_node_descriptions.cc` | GENERATED: the Node Editor's header and its popovers for Touch's native header |
| `sharit_node_bodies.mm` | Live rows (the panel engine's views) on the nodes where a row is at least 44 pt on screen |
| `sharit_node_rows_image.mm` | Pictures of the same rows at medium zoom, made from the panel engine's views and cached |
| `sharit_node_inspector.mm` | The node inspector popover (a second tap on the active node): the Node section, the node's properties, its inputs, its layout items; the message popovers |
| `sharit_node_extra_info.cc` | The lines over a node (timings, named attributes, a type's own lines) and node previews |
| `sharit_node_backdrop_controls.mm` | The backdrop's glass buttons: Move, Sample (the pixel's place and values in a popover), Viewer Border (a box drawn by a drag), Zoom Out, Zoom In, Fit |
| `sharit_node_warnings.cc`, `sharit_node_zones.cc` | A node's warnings from the evaluation log; zone outlines |
| `sharit_node_text.mm`, `sharit_node_markdown.mm` | Label, symbol and text-block textures (Core Text); Markdown in comments |
| `sharit_node_tools.mm` | The glass tool control (Select, Cut Links, Mute Links, Add Reroute, Lasso, Circle, Annotate) |
| `sharit_node_dev.mm/.hh` | Development helpers for the device checks |

## The Sequencer timeline (`source/blender/editors/sharit/sequencer/`)

`sharit_seq_canvas.mm`: Blender's own timeline drawing (strips with Blender's strip shader, grid,
frame range, thumbnails, waveforms) into the canvas host's viewport targets; the strips' texts taken
from Blender's 2D view text cache and drawn natively; the ruler, playhead and markers native; pan
and pinch by the host; a tap or drag in the ruler sets the frame. S1 (read only); selecting and
editing strips come next.

## Switches (development files `Documents/<name><ms>`)

| Name | Effect |
|---|---|
| `sharit_nodes_off_` | Turns the native node editors off in Touch (they are on by default there) |
| `sharit_nodes_layout_native_off_`, `sharit_nodes_bodies_off_`, `sharit_nodes_input_rows_off_`, `sharit_nodes_inspector_off_` | Turn one part off, for comparison pictures |
| `sharit_nodes_viewport_` | Forces the canvas host's viewport targets for every tree (otherwise only while the backdrop shows) |
| `sharit_seq_` | Turns the native Sequencer timeline on (off by default) |
| `sharit_nodes_log_`, `sharit_seq_log_` | Development logs (`Documents/run/sharit_nodes.log`, `sharit_seq.txt`) |
| `sharit_nodes_timing_` | Each native node draw (and the main-queue passes) timed into `Documents/run/sharit_nodes_timing.txt` |
| `sharit_nodes_selfcheck_`, `sharit_nodes_inspector_check_`, `sharit_nodes_bodies_check_`, `sharit_nodes_layoutcheck_` | Development checks driven by the device scripts |

## Hooks in Blender's files (all inside `WITH_APPLE_CROSSPLATFORM`)

| File | Function | What |
|---|---|---|
| `space_node/space_node.cc` | `node_main_region_draw` | Asks the native canvas first (`node_region_native`, `node_region_draw`) |
| `space_node/space_node.cc` | `ED_spacetype_node` | Registers the Node Editor's header descriptions (`node_descriptions_register`) |
| `space_node/node_draw.cc`, `node_intern.hh` | `node_layout_only` | Blender's layout pass without drawing |
| `space_node/node_draw.cc`, `node_intern.hh` | `node_extra_info_texts`, `node_extra_info_tooltips` | Blender's lines over the nodes as text |
| `space_sequencer/space_sequencer.cc` | `sequencer_main_region_draw` | Asks the native timeline first (`seq_region_native`, `seq_region_draw`) |
| `space_sequencer/sequencer_timeline_draw.cc`, `sequencer_intern.hh` | `draw_timeline_seq_sharit` | Blender's timeline drawing into the host's overlay target, without the interface parts |
| `interface/view2d/view2d.cc`, `include/UI_view2d.hh` | `view2d_text_cache_sink_set` | Blender's cached 2D view texts handed to a native drawer |
| `interface/regions/interface_region_tooltip.cc`, `include/UI_interface_c.hh` | `ui::tooltip_text_get` | A button's tooltip as text, for a native popover |
| `space_node/node_socket_tooltip.cc`, `node_intern.hh` | `node_socket_tooltip_text` | A socket's tooltip as text |
| `editors/CMakeLists.txt` | | The two libraries `sharit/node`, `sharit/sequencer` |

## Sources of generated files (`tools/sharit/`)

| Generated file | Generator | Sources |
|---|---|---|
| `sharit/node/sharit_node_body_descriptions.cc` | `tools/sharit/node_bodies/gen_node_body_descriptions.py` | `tools/sharit/node_bodies/node_descriptions/*.json` |
| `sharit/node/sharit_node_descriptions.cc` | `tools/sharit/node_header/gen_node_descriptions.py` | `tools/sharit/node_header/descriptions/*.json` |

Run the generator with the output path; the file it writes is byte-identical to the one in the tree.

## Measuring the canvas against Blender's own drawing

The device scripts live outside the tree (the parallel sessions' reports). The measurement
(`measure_body.py`) builds a 200-node Geometry Nodes tree in 10 frames and a 41-node compositor tree
with its backdrop, and for the native canvas (Touch) and Blender's own drawing (Classic) runs pan,
pinch and a node drag for 3 seconds each, reporting frames a second, the median and longest wait,
the native draws' CPU time and the main-queue passes. The land gate for changes to the rows'
pictures runs the native 200-node drag alone and requires at least 36 frames a second with no wait
over 100 ms.

Measured on the iPad (200 nodes in 10 frames): the native canvas pans, pinches and drags at
78, 78 and 86 frames a second against Blender's own 83, 91 and 96, with no wait over 50 ms.

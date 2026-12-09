# SHARiT code guide

SHARiT is Blender 5.3 for the iPad. It keeps Blender's own code (data, operators, Python, add-ons)
and adds an iPad interface on top. This folder explains where SHARiT's own code lives and how it
connects to Blender's, so it can be read, changed and switched off later.

## Interface styles

| Style | Name | What draws the interface |
|---|---|---|
| 0 | Classic Desktop | Blender's own interface, as on the desktop, with touch fixes |
| 1 | Touch | Native iPad interface (Apple's controls), Blender drawing only content |
| 2 | SHARiT | SHARiT's own interface (the only style with performance budgets) |

The style is set in Preferences. Every native part checks the style and hands its region back to
Blender's own drawing outside the styles it belongs to.

## The guides

- [touch_interface.md](touch_interface.md): the Touch interface itself: the frame and layout, the
  panel engine and described panels, the popup hook (menus, pies, alerts, sheets, searches), the
  file picker, Save sheet and recent files, the development switches and every hook in Blender's
  files that it needs.
- [canvas_host_and_editors.md](canvas_host_and_editors.md): the native canvas host (a Metal view
  over an editor's region, drawn through Blender's GPU module) and its editors: the Image and UV
  editors, the Movie Clip editor, and the Dope Sheet, Timeline, Graph Editor, Drivers and NLA with
  their native channel lists, with VoiceOver on canvas content.
- [node_editors_and_sequencer.md](node_editors_and_sequencer.md): the native node editors
  (Shader, Geometry Nodes, Compositor, Texture) and the Video Sequencer's timeline, on the same
  canvas host; how their speed is measured.

## Where the code is

| Path | What |
|---|---|
| `source/blender/editors/sharit/` | The `edsharit` module (iOS only): frame, layout, panels, popups, files, canvas host, Image and Movie Clip editors, the animation editors (Dope Sheet, Timeline, Graph, Drivers, NLA) |
| `source/blender/editors/sharit/node/`, `.../sharit/sequencer/` | The native node editors and the Sequencer timeline (own libraries) |
| `intern/sharit_kit/` | The control kit (`SK*` classes): Apple-style buttons, fields, switches, panels, the puck |
| `intern/ghost/intern/*IOS*` | The iPad's windowing and input layer (GHOST), including file access and bookmarks |
| `source/blender/draw/engines/sharit_sculpt/` | SHARiT's sculpt renderer (style 2) |
| `tools/sharit/` | Generators for the `*_builtin.cc` files and their sources: edit these, not the generated files |
| `docs/sharit/` | This guide |

## Rules the code follows

- **Hooks in Blender's own files are small** and sit inside `WITH_APPLE_CROSSPLATFORM` blocks
  marked "SHARiT:". Search for `SHARiT:` to find them all; each guide lists the ones its part uses.
- **Blender stays the source of truth.** Native views read and write Blender's own data and run
  Blender's own operators, so undo, keymaps, Python and add-ons keep working.
- **Every native part can be switched off** with a development file (listed in each guide),
  which brings back Blender's own drawing for comparison.
- **Generated files say so in their header** and name their generator in `tools/sharit/`.

The project's plan and decisions are in `SHARiT_IOS_PLAN.md` at the top of the tree, and the
results log in `SHARiT_IOS_LOG.md`.

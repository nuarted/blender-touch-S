# What's different from Blender

-=S=- is Blender 5.3 running natively on the iPad. Under the surface it is Blender: the same
tools, the same data and the same `.blend` files. What changes is how you reach it: a **Touch**
interface built from native iPadOS controls, made for fingers and the Apple Pencil, plus the work
needed to run well on an iPad's Metal GPU.

This page lists what -=S=- changes compared with desktop Blender 5.3, what works differently or
isn't available yet, and what is planned. Items marked *(new in beta 1.02)* arrived with beta
1.02, the build on [TestFlight](https://testflight.apple.com/join/xrTsUMHr) and in the
[latest release](https://github.com/arshlevon/-S-/releases/latest); *(new in beta 1.01)* marks
the release before it.

## Running on the iPad

- **Native on iPadOS, Metal only.** Blender's drawing, viewport, sculpting and Cycles renders all
  run on the iPad's GPU through Metal. Blender's OpenGL and Vulkan backends are not part of the app.
- **Your `.blend` files move freely.** The file format and data are Blender's own, so a file
  saved on the iPad opens in Blender on a computer and the other way round.
- **The iPad's Files app.** Open, Save and the welcome screen use native iPadOS sheets and can
  reach files anywhere the Files app can. Recent files survive an app update. A `.blend` opened
  from another app is edited and saved back in place. *(new in beta 1.01)*
- **Add-ons and extensions.** Blender's add-ons and extensions install and run: from
  extensions.blender.org in Preferences > Get Extensions, or from a `.zip` or `.py` with
  Preferences > Add-ons > Install from Disk. numpy is included. An add-on's panels are reached
  from an Add-ons section at the end of a Properties tab and from buttons in the dock. See
  **[Add-ons and extensions](ADDONS.md)**. *(new in beta 1.02)*
- **Layouts stay intact.** Touch shows a workspace its own way (see below), but your file's own
  layout is kept: open it in the Desktop style, or on a computer, and it is as you left it.
- **Cycles warms up in the background.** The first Cycles render after an install needs its Metal
  kernels compiled; -=S=- starts that quietly shortly after launch, so the first render isn't a
  long wait.

## Three interface styles

Every launch starts in Touch *(new in beta 1.01)*; switch styles in Preferences > Interface:

- **Touch** (the default): Blender's engine and editors with native iPadOS controls in Liquid Glass.
- **Desktop**: Blender's own interface, drawn as on a computer, for when you want the familiar
  layout. It has a ≡ Menus button for File, Edit, Render, Window and Help. *(new in beta 1.01)*
- **A sculpting style (beta)**: a pared-down interface just for sculpting: every file opens in the Sculpting workspace,
  with three glass panels at the right: **Objects** (thumbnails, folders, drag a row to reorder,
  file or join objects), **Divide** (multiresolution levels) and **Brush**.

## The Touch interface

### Fingers and the Pencil

- **Fingers navigate, the Pencil works.** One finger orbits, two fingers pan and pinch to zoom.
  The Pencil selects, draws, sculpts and runs the active tool. The same rule holds in every
  editor: a finger drag on empty space pans, while a finger drag on an item (a node, a keyframe,
  a strip, a handle) moves it.
- **Taps for common actions.** A finger tap selects. A two-finger tap is Undo, a three-finger tap
  is Redo. A double tap on an editor's empty canvas frames everything. A long press opens
  Blender's context menu.
- **Pencil squeeze and double tap.** With a selection tool active, a squeeze opens the pie menu;
  a double tap brings back the previous tool. While a modeling or transform tool is in use (Knife,
  Loop Cut, Bevel, a move...), a squeeze confirms it and returns to your last selection tool (in the Knife, the first squeeze
  ends the cut line and the next one makes the cut).
  *(confirming: new in beta 1.01)* Both follow your Apple Pencil setting in iPadOS.
- **Context menus on menu rows.** Hover the Pencil over a menu item and squeeze, or rest a finger
  on it for a moment, to get Blender's right-click options such as Add to Quick Favorites.
  *(new in beta 1.01)*
- **Pies remember.** Each pie menu reopens on the page you last used in it, however you open it.
  *(new in beta 1.01)*
- **Extrude by dragging.** With an Extrude tool active and Tweak chosen as the select tool, a drag
  on a face selects it and extrudes it in one move. *(new in beta 1.01)*

### Controls

- **Native panels, menus and headers.** Properties, the Outliner, modifiers, menus, popovers,
  search, the color picker and the number pad are native iPadOS controls. Settings use Apple's
  layouts (for example, a switch's name on the left and the switch on the right).
- **A bar for every running tool.** While Move, Bevel, Loop Cut and the rest are running, a bar
  shows the tool's options with **Confirm** and **Cancel** always on it. A tap in the view never
  ends a tool by accident; you can also type exact values on the number pad.
- **Modifier cards.** Every mesh modifier can be added, set, applied and removed by touch.
  Delete sits at the end of a card's Options menu, and Undo brings it back.
- **The tool column folds away.** The toolbar folds into one Tools button (it starts folded) and
  unfolds when you tap it; the tool in use is lit in blue. Undo and Redo sit below it and move out
  of a drawer's way. *(new in beta 1.01)*
- **Header buttons: tap to toggle, hold for options.** Snap, Proportional Editing, Gizmos and
  Overlays turn on and off with a tap and show their options when held. Transform Orientation
  and Pivot Point show a list with Blender's names and icons. *(new in beta 1.01)*
- **Native Preferences.** Preferences open as a native sheet, and every section is native
  *(new in beta 1.01)*, Asset Libraries, Add-ons and Get Extensions included *(new in beta 1.02)*.
- **A clean start.** New files open without the navigation gizmo, the view's text, the 3D cursor
  or object origins; turn each on in Gizmos and Viewport Overlays. *(new in beta 1.01)*
- **Messages never block you.** Blender's reports and errors show in a capsule that fades by
  itself; a message never takes a touch meant for your work. *(new in beta 1.01)*
- **Accessibility.** Native controls carry VoiceOver names, and Reduce Motion and Reduce
  Transparency are respected.

### The puck

- **Modifier keys under your thumb.** The puck is a small floating control that holds Shift,
  Ctrl and Alt for touch, plus the Quick Menu key: tap it for Quick Favorites, hold it for the
  mode pie.
- **Laid out like a controller's D-pad:** Shift on top, Ctrl right, Alt bottom, Quick Menu left,
  with an on-screen analog stick and L1/L2 buttons above the expanded puck that work like a game
  controller's. Its controls light up as a connected controller is pressed. *(new in beta 1.01)*
- **Starts small.** The puck starts as a small dot beside Undo and Redo; tap it to open it, and
  drag it anywhere. *(new in beta 1.01)*
- **Can be hidden.** A Puck switch in the Gizmos popover hides it; the choice is saved.
  *(new in beta 1.01)*

### Workspaces and editors

- **One main editor, a drawer and a dock.** Each workspace opens with Blender's editors in
  Blender's places: the main editor fills the screen, a second editor sits in a drawer beside or
  below it (up to two thirds of the screen, with a fill-the-screen button), and the Outliner and
  Properties open from a dock. A control in the drawer's header switches between the workspace's
  other editors, and **Show in the Drawer** puts any other Blender editor there.
  *(any editor: new in beta 1.01)*
- **No free splitting.** Touch doesn't split areas freely. A file saved with splits opens with
  its largest area as the main editor.
- **Editors by touch.** The Image and UV editors, Timeline, Dope Sheet, Graph Editor, NLA, node
  editors, Sequencer and Movie Clip editor take touch input; their content is Blender's own
  drawing inside the native frame. Markers can be worked by touch in the frame strip.
- **Geometry Nodes.** An Add sheet, a node tool strip, and values set on a node by touch.
- **Menu Search** is in the Edit menu.

### Game controllers

- **Any controller iPadOS supports.** Switch 2 Joy-Con (through -=S=-'s own driver), and Xbox,
  PlayStation (DualShock 4, DualSense), Switch Pro and MFi controllers. The left stick orbits
  around the selection. The D-pad gives Shift (up), Ctrl (right), Alt (down) and the Quick Menu
  (left: tap for Quick Favorites, hold for the pie). L1 and L2 pick vertex, edge or face in Edit
  Mode and set brush Size, Falloff and Strength in Sculpt Mode. L3 confirms a modeling tool, and
  the controller can drive the pie menu. *(controllers other than Joy-Con: new in beta 1.01, and
  not yet tested on every model)*
- **Either hand.** The right side mirrors the left: R1, R2, R3, the right stick and the four face
  buttons do the same jobs. *(new in beta 1.01)*
- **See what's pressed.** With the puck open, its on-screen controls light up as you press the
  controller's, which helps in tutorials. *(new in beta 1.01)*
- **Battery at a glance.** A controller icon in Touch's top bar names the connected controller and
  shows its battery when it reports one; Preferences > Navigation > Gamepad shows it too.
  *(new in beta 1.01)*

## Sculpting and painting

- **Sculpting on the GPU.** Brushes and filters run on the iPad's GPU with Metal, with Blender's
  results kept as the reference. That includes the dense-mesh tools: Pose, Sharpen, Enhance
  Details, Draw Face Sets, Vector Displacement, Smooth Mask, the mesh filters, Expand and the
  voxel remesher. *(dense-mesh tools: new in beta 1.01)*
- **Multiresolution included.** Multires sculpting works on the GPU.
- **A fast sculpt view.** In Sculpt Mode the viewport draws with a fast clay matcap built for
  speed; your lighting comes back when you leave the mode. While the view moves, dense meshes are
  drawn more coarsely and return to full detail when you stop. Wireframes on dense meshes are
  drawn by the fast view too. *(wireframes: new in beta 1.01)*
- **Sculpt controls.** Radius, Strength and Hardness are native fields in the header. Symmetry
  (lit while a mirror is on) and Subdivision sit at the top of the right column: Symmetry opens
  the full symmetry options, and Subdivision opens Multiresolution: level, Subdivide, Rebuild
  Subdivisions, Delete Higher and Delete Lower. *(new in beta 1.01)*
- **Native brush picker** with catalogs and search.

## Files, sound and exchange

- **USD import and export** on Pixar's OpenUSD, checked kind by kind: meshes, materials,
  cameras, lights, curves, armatures and animation, instances and more. *(new in beta 1.01)*
- **USD from other apps.** Open a `.usd` or `.usdz` from the Files app, or drag one in from
  another app, and it is imported. **Share as USDZ** in the Export menu sends your scene to other
  apps, such as AR Quick Look. *(new in beta 1.01)*
- **Import options** appear in a native sheet. *(new in beta 1.01)*
- **Sound.** Audio plays with the timeline, scrubs, and follows a strip's volume, pan and mute;
  Render Audio, speakers and waveforms work. Opening -=S=- does not stop your music. Playback pauses for a
  call or Siri and when headphones disconnect, and stops when you leave the app.
  *(new in beta 1.01)*

## Works differently or not available yet

- **Keyboard and mouse.** A hardware keyboard types into text fields only; Blender's shortcuts
  don't reach it yet. A mouse or trackpad moves the pointer but doesn't yet click or scroll in
  Blender. Touch is the way in for now.
- **Some screens still look like Blender.** A few menus, popovers and dialogs, the 3D view's
  sidebar, tooltips, an add-on's panels, and the headers or sidebars of some editors placed in the
  drawer can still appear in Blender's own style inside Touch.
- **Add-ons with compiled code.** An add-on that brings compiled libraries for Windows, macOS or
  Linux, or that starts another program, cannot run: iPadOS only runs code that is part of the app.
- **The Keymap section of Preferences** is hidden in Touch until keyboard shortcuts work.
- **Landscape first.** Touch is laid out for landscape; portrait is not supported yet.
- **One window.** Blender's extra windows don't become separate iPadOS windows yet.
- **Not available on the iPad:** OSL shaders in Cycles (iPadOS doesn't allow the code generation
  they need; Cycles works without them), Hydra render delegates, VR (OpenXR), 3D mice, and
  complex text shaping for scripts that need it (right-to-left text, for example).
- **Meshes first.** Touch has been checked most thoroughly on meshes; curves, armatures, Grease
  Pencil and the other object types haven't had the same pass by touch yet.
- **Rough edges.** This is a beta: some editors are only partly converted to touch, and it can
  crash. Save often.

## Roadmap

Planned or in progress, **not done yet**. No dates and no promises: plans change as testing shows
what matters.

### Touch interface
- **Nothing Blender-styled in Touch:** the remaining menus, popovers, dialogs, the 3D view's
  sidebar (as a dock tab), every editor's header in the drawer, and an add-on's panels, all as
  native controls.
- **A new home for Menu Search.**
- **Tool handles sized for a finger and the Pencil,** checked tool by tool.
- **Every non-mesh object type made easy by touch,** and Geometry Nodes made easier still.
- **The editors finished one at a time:** every control inside each editor, single header rows.
- **Keyboard hints** shown only while a hardware keyboard is attached.

### Input and windows
- **Hardware keyboard and mouse** passed straight to Blender's own keymap, then a native Keymap
  section in Preferences.
- **Multiple windows:** each Blender window as its own iPadOS window.
- **Portrait orientation.**
- **3D mouse support** is under consideration.
- **More controllers checked on real hardware** (Xbox, PlayStation and others).

### Sound
- **Sound preferences** listing what the iPad has.

### Sculpting and viewport
- **Faster dense meshes:** the clipping region in the fast sculpt view, and more multiresolution
  brushes on the GPU.
- **A multiresolution system built for sculpting,** where every level follows what you sculpt on
  the others.
- **EEVEE tuned for the iPad's GPU.**

### Formats and text
- **Hydra** render delegates, later.
- **Complex text shaping** for every script.

---

-=S=- is an independent, unofficial port and is not made or supported by the Blender Foundation.
Please report -=S=- bugs on this repository's [issues page](https://github.com/arshlevon/-S-/issues).

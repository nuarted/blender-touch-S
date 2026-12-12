# What's different from Blender

-=S=- is Blender 5.3 running natively on the iPad. Under the surface it is Blender: the same
tools, the same data and the same `.blend` files. What changes is how you reach it: a **Touch**
interface built from native iPadOS controls, made for fingers and the Apple Pencil, plus the work
needed to run well on an iPad's Metal GPU.

This page lists what -=S=- changes compared with desktop Blender 5.3, what works differently or
isn't available yet, and what is planned. Items marked *(new in beta 1.04)* arrived with beta
1.04, the build on [TestFlight](https://testflight.apple.com/join/xrTsUMHr) and in the
[latest release](https://github.com/arshlevon/-S-/releases/latest); *(new in beta 1.02)* and
*(new in beta 1.01)* mark earlier releases.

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
  **[Add-ons and extensions](ADDONS.md)**. *(new in beta 1.02)* The panels, popovers and popups
  of an add-on that -=S=- can read whole show as native controls, and a `.zip` or `.py` opened
  with -=S=- from the Files app, or dropped on it, installs after a question.
- **A hardware keyboard.** A connected keyboard's keys reach Blender in both interface styles:
  its shortcuts work in every editor, the number pad and key repeat included, and Command works
  as on a Mac. In Touch a shortcut opens the native control a tap would open (Shift-A the native
  Add menu, for example). A text field, a menu or a sheet keeps the keys while it is open.
- **Layouts stay intact.** Touch shows a workspace its own way (see below), but your file's own
  layout is kept: open it in the Desktop style, or on a computer, and it is as you left it.
- **Cycles warms up in the background.** The first Cycles render after an install needs its Metal
  kernels compiled; -=S=- starts that quietly shortly after launch, so the first render isn't a
  long wait.

## Three interface styles

The first launch starts in Touch; switch styles in Preferences > Interface. **Startup Interface**
in the same section sets the style -=S=- starts in, Touch or Desktop, and the choice is kept
across launches and updates. *(Startup Interface: new in beta 1.04)*

- **Touch** (the default): Blender's engine and editors with native iPadOS controls in Liquid Glass.
- **Desktop**: Blender's own interface, drawn as on a computer, for when you want the familiar
  layout. It has a ≡ Menus button for File, Edit, Render, Window and Help. *(new in beta 1.01)*
  A crash when switching to Desktop right after launch, in a file that was never saved, is likely
  fixed. *(new in beta 1.04)*
- **A sculpting style (beta)**: a pared-down interface just for sculpting: every file opens in the Sculpting workspace,
  with three glass panels at the right: **Objects** (thumbnails, folders, drag a row to reorder,
  file or join objects), **Divide** (multiresolution levels) and **Brush**.

## The Touch interface

### Fingers and the Pencil

- **Touch mode and Pencil mode.** -=S=- starts in Touch mode, where fingers select, move and
  model in Object and Edit Mode, and two fingers navigate. The hand / Pencil button in the top
  row switches between the two; press it with the Apple Pencil to turn Pencil mode on.
  *(new in beta 1.04)*
- **In Pencil mode, fingers navigate and the Pencil works.** One finger orbits, two fingers pan
  and pinch to zoom. The Pencil selects, draws, sculpts and runs the active tool. The same rule
  holds in every editor: a finger drag on empty space pans, while a finger drag on an item (a
  node, a keyframe, a strip, a handle) moves it.
- **Navigation stays under your fingers.** A two-finger pan or pinch keeps the view under your
  fingers. A finger can press the navigation gizmo's buttons. In 2D files only the navigation
  gizmo turns the view. *(new in beta 1.04)*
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
- **A resting hand is ignored while you draw.** The Pencil has its own touch handling: a palm on
  the screen no longer blocks a stroke, joins it or leaves marks of its own. Fingers can paint
  until a Pencil is used; after that they navigate, and a finger held on the canvas opens the
  context menu.

### Controls

- **Native panels, menus and headers.** Properties, the Outliner, modifiers, menus, popovers,
  search, the color picker and the number pad are native iPadOS controls. Settings use Apple's
  layouts (for example, a switch's name on the left and the switch on the right). Text fields in
  headers are full touch size. *(text fields: new in beta 1.04)*
- **Pull-down menus open with a tap.** A tap on a pull-down opens its menu, and your pick stays.
  Pull-downs that showed nothing before now work, such as Grease Pencil's Stroke Placement and
  the operation of a Math or Vector Math node. *(new in beta 1.04)*
- **A bar for every running tool.** While Move, Bevel, Loop Cut and the rest are running, a bar
  shows the tool's options with **Confirm** and **Cancel** always on it. A tap in the view never
  ends a tool by accident; you can also type exact values on the number pad.
- **Modifier cards.** Every mesh modifier can be added, set, applied and removed by touch.
  Delete sits at the end of a card's Options menu, and Undo brings it back.
- **The tool column folds away.** The toolbar folds into one Tools button (it starts folded) and
  unfolds when you tap it; the tool in use is lit in blue. Undo and Redo sit below it and move out
  of a drawer's way. *(new in beta 1.01)* While you scroll the column a soft glow follows your
  finger; there is no scroll bar.
- **Undo and Redo start hidden.** The two arrows are hidden at first; an **Undo and Redo** switch
  under Puck in the Gizmos popover turns them on, and the choice is saved. A two-finger tap
  undoes and a three-finger tap redoes either way. *(hidden at first: new in beta 1.04)*
- **One look for what is lit.** The Tools button, the tool in use, a chosen tab, segment or list
  row, and the Radius and Strength bars are lit with the same quiet blue glass, with their icon
  or text in yellow. The 2D Animation workspace keeps the dark glass over its light canvas. A
  submenu's arrow points to the side the submenu opens on.
- **Header buttons: tap to toggle, hold for options.** Snap, Proportional Editing, Gizmos and
  Overlays turn on and off with a tap and show their options when held. Transform Orientation
  and Pivot Point show a list with Blender's names and icons. *(new in beta 1.01)*
- **Selectability & Visibility.** The 3D view's visibility popover has one row for each object
  type: its icon and name, a pointer for whether it can be selected and an eye for whether it
  shows.
- **Native Preferences.** Preferences open as a native sheet, and every section is native
  *(new in beta 1.01)*, Asset Libraries, Add-ons and Get Extensions included *(new in beta 1.02)*.
- **A clean start.** New files open without the navigation gizmo, the view's text, the 3D cursor
  or object origins; turn each on in Gizmos and Viewport Overlays. *(new in beta 1.01)*
- **Messages never block you.** Blender's reports and errors show in a capsule that fades by
  itself; a message never takes a touch meant for your work. *(new in beta 1.01)* A long report
  wraps onto more lines. *(new in beta 1.04)*
- **Accessibility.** Native controls carry VoiceOver names, and Reduce Motion and Reduce
  Transparency are respected.

### The puck

- **Modifier keys under your thumb.** The puck is a small floating control that holds Shift,
  Ctrl and Alt for touch, plus the Quick Menu key: tap it for Quick Favorites, hold it for the
  mode pie.
- **Laid out like a controller's D-pad:** Shift on top, Ctrl right, Alt bottom, Quick Menu left,
  with an on-screen analog stick and L1/L2 buttons above the expanded puck that work like a game
  controller's. Its controls light up as a connected controller is pressed. *(new in beta 1.01)*
- **An axis puck while you transform.** While a move, rotate or scale runs, the on-screen stick
  turns into an axis puck: up for Z, right for Y, down for X, like Blender's X, Y and Z keys. Its
  left button frames the selection, with room around it, without moving it, and the transform
  carries on from where your finger is. A tap on its center confirms. *(new in beta 1.04)*
- **Starts small.** Once shown, the puck is a small dot beside Undo and Redo; tap it to open it,
  and drag it anywhere. *(new in beta 1.01)*
- **Hidden at first.** The puck starts hidden; a Puck switch in the Gizmos popover shows it, and
  the choice is saved. *(hidden at first: new in beta 1.04)*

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
- **Animation channels.** The Dope Sheet, Graph Editor and NLA have a native search field for
  channels, with Invert. A long press on a channel or a Grease Pencil layer selects it and opens
  its menu.
- **Native headers in the drawer.** The File Browser, Asset Browser and Spreadsheet have native
  headers there, as the other editors do. The Dope Sheet, Spreadsheet, File Browser and Text
  Editor keep their controls in native bars. *(native bars: new in beta 1.04)*
- **The 3D view's sidebar** is a native glass panel with Blender's tabs. An add-on's sidebar
  tabs sit behind a **More** button and follow the mode they are made for. *(new in beta 1.04)*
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
  (lit while a mirror is on) and Subdivision sit at the top of the right column. Subdivision
  opens Multiresolution: level, Subdivide, Rebuild Subdivisions, Delete Higher and Delete Lower.
  *(new in beta 1.01)* A tap on Symmetry switches the mirror on or off, and a hold opens the full
  symmetry options. *(tap and hold: new in beta 1.04)*
- **Native brush picker** with catalogs and search.
- **Grease Pencil keeps up.** Drawing no longer falls behind the Pencil as a canvas fills with
  strokes. Material Preview and Rendered draw much faster while a file shows only strokes on a
  plain world: about 4 times faster on a canvas of 3,000 strokes. Draw Mode has its pie menu.
  *(Material Preview, Rendered and the pie: new in beta 1.04)*
- **The color wheel follows your finger.** A drag that begins on a color wheel or its value
  bar changes the color, with a finger or the Pencil, and no longer scrolls the panel; a drag
  that begins beside them still scrolls.
- **A new S mark.** The app's icon, the splash and the app menu show the rounded S in yellow.

## Files, sound and exchange

- **USD import and export** on Pixar's OpenUSD, checked kind by kind: meshes, materials,
  cameras, lights, curves, armatures and animation, instances and more. *(new in beta 1.01)*
- **USD from other apps.** Open a `.usd` or `.usdz` from the Files app, or drag one in from
  another app, and it is imported. **Share as USDZ** in the Export menu sends your scene to other
  apps, such as AR Quick Look. *(new in beta 1.01)*
- **Import in one step.** Import opens the file picker at once and picks the importer from the
  file you choose. *(new in beta 1.04)* Import options appear in a native sheet.
  *(new in beta 1.01)*
- **Sound.** Audio plays with the timeline, scrubs, and follows a strip's volume, pan and mute;
  Render Audio, speakers and waveforms work. Opening -=S=- does not stop your music. Playback pauses for a
  call or Siri and when headphones disconnect, and stops when you leave the app.
  *(new in beta 1.01)*

## Works differently or not available yet

- **Mouse and trackpad.** A click is a tap and a drag is a one-finger drag. Right and middle
  buttons and scrolling with a wheel or two fingers don't reach Blender yet.
- **Some screens still look like Blender.** A few menus and dialogs, tooltips, the add-on panels
  -=S=- can't read whole, and the sidebars of some editors placed in the drawer can still appear
  in Blender's own style inside Touch.
- **Controls inside nodes.** In the node editors, a tap on a control inside a node opens the
  node's settings panel, where you change it. A tap straight on the control comes in a later
  build. *(new in beta 1.04)*
- **Add-ons with compiled code.** An add-on that brings compiled libraries for Windows, macOS or
  Linux, or that starts another program, cannot run: iPadOS only runs code that is part of the app.
- **The Keymap section of Preferences** is not in Touch's Preferences yet; Blender's own
  Preferences, in the Desktop style, have it.
- **Landscape first.** Touch is laid out for landscape; portrait is not supported yet.
- **One window.** Blender's extra windows don't become separate iPadOS windows yet.
- **Not available on the iPad:** OSL shaders in Cycles (iPadOS doesn't allow the code generation
  they need; Cycles works without them), Hydra render delegates, VR (OpenXR), 3D mice, and
  complex text shaping for scripts that need it (right-to-left text, for example).
- **Meshes first.** Touch has been checked most thoroughly on meshes. Grease Pencil drawing had
  a first pass in beta 1.03; curves, armatures and the other object types haven't had theirs yet.
- **Rough edges.** This is a beta: some editors are only partly converted to touch, and it can
  crash. Save often.

## Roadmap

Planned or in progress, **not done yet**. No dates and no promises: plans change as testing shows
what matters.

### Touch interface
- **Nothing Blender-styled in Touch:** the remaining menus and dialogs, and the add-on panels
  that aren't read yet, all as native controls.
- **Playback and keying controls for the animation editors,** as a native bar.
- **A new home for Menu Search.**
- **Tool handles sized for a finger and the Pencil,** checked tool by tool.
- **Every non-mesh object type made easy by touch,** and Geometry Nodes made easier still.
- **The editors finished one at a time:** every control inside each editor, single header rows.
- **Keyboard hints** shown only while a hardware keyboard is attached.

### Input and windows
- **Mouse and trackpad in full:** right and middle buttons and scrolling. Then a native Keymap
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

# Add-ons and extensions in -=S=- (beta)

-=S=- runs Blender's add-ons and extensions on the iPad. Its Python is Blender 5.3's, with numpy
included, so most add-ons written in Python work as they are.

## Install one from the internet

1. Open **Preferences** (the gear at the top right) and choose **Get Extensions**.
2. Tap **Allow Online Access** if it asks. The list from
   [extensions.blender.org](https://extensions.blender.org) loads.
3. Search or scroll, tap an extension, then tap **Install**.

Extensions made only for Windows, macOS or Linux are left out of the list: they hold compiled
code that iPadOS will not load.

## Install one from a file

Use this for an add-on you downloaded as a `.zip`, or for one you wrote yourself.

1. Get the file onto the iPad: download it in Safari (it lands in **Files > Downloads**), or put
   it in iCloud Drive. Leave a `.zip` as it is; don't unzip it.
2. Open **Preferences > Add-ons** and tap **Install from Disk...**.
3. Pick the `.zip` (or a single `.py` file).
4. Find the add-on in the list (the search field helps) and switch it on.

Both kinds of add-on install this way: extensions (a `.zip` with a `blender_manifest.toml`) and
older add-ons (a `.py`, or a `.zip` of a folder with `bl_info` in its `__init__.py`).

To remove one, open it in **Preferences > Add-ons** and tap **Uninstall**.

## Where an add-on's controls appear

In the Touch style -=S=- draws its own panels, so an add-on's panels are reached like this:

- **Properties.** A tab that has add-on panels ends with an **Add-ons** section naming them. Tap
  **Show in Blender's Layout** to see that tab as Blender draws it, add-on panels included.
  **Back to Touch's Layout** at the top returns.
- **Sidebar tabs.** Each tab an add-on adds to the 3D view's sidebar is a button in the dock, with
  the tab's name. Tap it to open Blender's sidebar on that tab; tap it again to close it.
- **Menus.** Entries an add-on adds to menus (Add, File > Import and Export, the 3D view's menus,
  context menus) appear in those menus.
- **Its own settings.** Open the add-on in **Preferences > Add-ons**.

The Desktop style shows every add-on panel where Blender does.

In this beta these panels look like Blender, not like the rest of Touch. Native versions are in
the works.

## What works and what doesn't

- **Works:** add-ons written in Python, including ones that use numpy. The bundled FBX and glTF
  importers and exporters (with Draco and meshopt compression), Rigify, Node Wrangler and the
  other add-ons that ship with Blender.
- **Does not work:** add-ons that bring their own compiled libraries (Python wheels built for
  Windows, macOS or Linux), and add-ons that start another program (a compiler, `pip`, a command
  line tool). iPadOS only runs code that is part of the app.
- **Not yet:** online asset libraries.

## A tested example

[Fast64](https://github.com/Fast-64/fast64/releases) 2.6.1 installs from its release `.zip` with
**Install from Disk...**, switches on without errors, and shows its SM64 and Fast64 tabs in the
dock and its panels in Properties.

## If something goes wrong

Please [open an issue](https://github.com/arshlevon/-S-/issues/new) with the add-on's name and
version, where you got it, your iPad model and iPadOS version, and the message -=S=- showed.
A screenshot of the message is the most useful thing you can send.

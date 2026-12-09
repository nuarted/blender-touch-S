# Movie Clip editor: header and panels (2026-11-24)

The native Movie Clip editor's header (the described header engine) and its tool and properties
regions' panels, in the dock's Tool tab as for the Image Editor. SHARiT's files only, no hook in
Blender's.

## What is in it

| Piece | Where | Source in Blender |
|---|---|---|
| Header `header_clip_editor` (8 groups, 30 items) | `sharit_header_builtin.cc` | `CLIP_HT_header`, `space_clip.py:80` |
| Popovers: Clip Display, Proportional Editing (mask), Gizmos, Overlays (Marker Display, Mask Display, Guides) | `sharit_header_builtin.cc` | `CLIP_PT_display`, `CLIP_PT_proportional_edit`, `CLIP_PT_gizmo_display`, `CLIP_PT_overlay*` |
| Panels `tooltab_clip_editor` (33 sections, 199 rows) | generated: `clip_drafts/gen_clip_sidebar.py` → `tools/gen_props_drafts_builtin.py` → `sharit_props_drafts_builtin.cc` | the `CLIP_PT_*` panels of the TOOLS and UI regions, `properties_mask_common.py` |
| Blender's tool region of a main clip editor closed (its panels are in the dock) | `sharit_screen_frame.cc` | |

New in the engines:
- **Header item `label`**: text Blender's header writes itself, `{}` or `{:.2f}` standing for the
  value of `prop` ("Solve error: 0.52 px").
- **Panel row `categories`**: `{"categories": "<name>", "segments": [{"category": "TRACK", "text":
  "Track"}, ...]}`: Blender's tabs of an editor's sidebar and tool regions as one switch at the top
  of the set (segments, or a pop-up where the names don't fit: the kit's adaptive control). The
  pick is kept for the session; sections follow it by `category.<name>` in their `when` (`''`
  while nothing was picked: the first choice's sections say `category.x in {'', 'TRACK'}`).
- **Label format** `{path:.2f}` in a panel's label ("Average Error: 0.31 px").
- Dev steps: `touch_modifier_request` "category:<name>" (the choices and the pick) and
  "category:<name>:<choice>" (picked as a tap); the header's "read" says whether Blender's tool
  region and sidebar of a main editor that isn't a 3D view are shown.

## Decisions taken

1. **Blender's two regions become one list per category.** Blender shows tool panels on the left
   and properties on the right, each with tabs. The dock has one Tool tab, so a category holds the
   tool region's panels first and the sidebar's after, each in Blender's order. Categories in
   Tracking mode: Track, Solve, Stabilization, Footage, View; in Mask mode: Mask, Footage, View.
2. **Three titles differ from Blender's**, because a tool panel and a sidebar panel of the same tab
   share a name and would read the same in one list: the sidebar's Track is "Active Track", its
   Tracking Settings "Active Track Settings" (Marker would be "Active Marker"; it is not written
   yet). Blender's own mask panels are named this way ("Active Spline", "Active Point").
3. **One operator per row.** Blender puts two or four buttons side by side (Prefetch / Reload,
   the tracking arrows); here each is a full-width row with its name, 44 pt high.

## For the hand test

- **A deliberate difference from Blender's names (allowed; it can be undone).** In the Track category the sidebar's panels "Track" and "Tracking Settings" read
  **"Active Track"** and **"Active Track Settings"**. Reason: Blender shows them in another region
  than the tool panels "Track" and "Tracking Settings" of the same tab; in the dock both regions
  are one list, and two panels with one name there would be told apart only by their place.
  Blender's own mask panels are named this way ("Active Spline", "Active Point"). Nothing else is
  renamed. To undo it: both titles go back to Blender's in
  `clip_drafts/gen_clip_sidebar.py` (two strings), no other change.
- The categories: one list per category, tool panels first; one operator
  per row.
- To look at (landscape only: portrait is out of this phase by the user's decision): the panels' rows against
  Blender's own; tracking a marker forwards and backwards through the native buttons; Clip
  Display's channels; the lock.

## Checks

- RNA, on the Mac's Blender 5.3: `tools/rna_check_header.py --space SpaceClipEditor` (new: a
  described header's items against RNA): 0 problems, 7 planted errors all caught; the Image
  Editor's header as a control: 0 problems. Popover sets (`rna_check_popovers.py --space
  SpaceClipEditor`): 0 problems. The panel set (`SHARIT_MAIN_SPACE=SpaceClipEditor
  rna_check_props_more.py`, which now knows `categories` and `category.<name>`): 6 reports, all
  expected: the order (tools first, then the sidebar, per category), the two titles of decision 2,
  and the checker's known limit on `parent.id` in the mask's Active Point (as in the Image set).
- Compiled for the iPad: all 9 source files, no internal symbol left undefined.
- Device check `tests/clip_dock_check.sh` (+ `_body.py`), dry-run Mac-side
  (`tools/dryrun_clip_dock.py`): passes on 2 working models, fails on 8 broken ones, leaves
  everything as it was in all 10.

## Not written

1. **The marker's position rows** (`template_marker`: enabled, position, pattern offset and size,
   search area) and **the track's preview** (`template_track`: Blender's scope of the pattern,
   which wants a native view fed from `sc->scopes`): the sidebar's Marker panel and the top of
   Active Track.
2. **The clip's information lines** (`template_movieclip_information`: size, frame, file): C builds
   the text; wants a small template in the panel engine.
3. **Annotations** (the View tab's panel and the tool region's drawing tools): the 3D view's
   Annotation rows are the base.
4. **The track colour presets** menu beside Custom Color; the camera and tracking presets are in.
5. **Views that aren't the Clip view** (Graph, Dopesheet): Blender shows no panels there either;
   the Tool tab is empty but for nothing.
6. Open (`clip.open`) and the proxy directory's browse wait for the native file picker (S8).

# tools/sharit: generators of SHARiT's built-in panel sets

Two source files in `source/blender/editors/sharit/` are generated from the JSON drafts here.
Edit the drafts (or their generators) and regenerate; never edit the generated `.cc` by hand.
See `docs/sharit/touch_interface.md`, section 3, for what a panel set is.

| Generated file | Generator | Inputs |
|---|---|---|
| `sharit_props_drafts_builtin.cc` | `gen_props_drafts_builtin.py` | `props_drafts/properties_texture.json`, `props_drafts/properties_freestyle.json`, `image_drafts/tooltab_image_editor.json`, `clip_drafts/tooltab_clip_editor.json` |
| `sharit_tooltab_builtin.cc` | `gen_tooltab_builtin.py` | `tool_drafts/properties_tool_*.json` |

Run from the source tree's root (plain Python 3, no Blender needed):

```bash
python3 tools/sharit/gen_props_drafts_builtin.py tools/sharit/props_drafts source/blender/editors/sharit/sharit_props_drafts_builtin.cc
python3 tools/sharit/gen_tooltab_builtin.py tools/sharit/tool_drafts source/blender/editors/sharit/sharit_tooltab_builtin.cc
```

The drafts are made in turn by generators of their own, each a re-description of Blender 5.3's
Python panels (`scripts/startup/bl_ui/`), in plain Python 3:

| Draft | Generator |
|---|---|
| `props_drafts/properties_texture.json` | `props_drafts/generators/gen_properties_texture.py` |
| `props_drafts/properties_freestyle.json` | `props_drafts/generators/gen_properties_freestyle.py` |
| `image_drafts/image_sidebar_*.json`, `image_drafts/tooltab_image_editor.json` | `image_drafts/gen_image_sidebar.py` |
| `clip_drafts/tooltab_clip_editor.json` | `clip_drafts/gen_clip_sidebar.py` (reads `image_drafts/image_sidebar_mask.json`) |
| `tool_drafts/properties_tool_{sculpt_curves,*_grease_pencil}.json` | `tool_drafts/gen_curves_gp.py tool_drafts` |
| `tool_drafts/properties_tool_{object,edit_mesh,edit_armature,pose,edit_curves}.json` | none: written by hand |

Each generator writes next to itself (or into the folder it is given) and reproduces the file
here byte for byte; the `NOTES_*.md` beside each draft say where every row comes from in
Blender's Python. `rna_check_props_more.py` checks a draft against Blender's RNA (every path,
property and operator), run in Blender:

```bash
blender --background --factory-startup --python tools/sharit/rna_check_props_more.py -- tools/sharit/props_drafts/properties_texture.json
```

A changed set can be tried on the device without a rebuild: copy its JSON to
`Documents/sharit_panels/<name>.json` there.

# Image Editor sidebar: drafts (2026-11-23)

Drafts for SHARiT's panel engine from Blender 5.3's `space_image.py` and
`properties_mask_common.py`, one set per sidebar tab. They are **drafts in this folder only**: not
in a patch, not registered, not on the iPad. Generator: `gen_image_sidebar.py` (python3).

| Set | Tab | Sections | Rows | Checker |
|---|---|---|---|---|
| `image_sidebar_image.json` | Image | Image, Render Slots, UDIM Tiles | 28 | 0 problems |
| `image_sidebar_view.json` | View | Display, 2D Cursor | 4 | 0 problems |
| `image_sidebar_mask.json` | Mask | Mask Settings, Mask Layers, Active Spline, Active Point | 20 | 3, all the same known limit (below) |

- **Root.** `space`, the Image Editor's own space: the sets must be shown with the Image Editor's
  region as the context (`panel_popover_view_in`, or a dock host given that region), not the
  Properties editor's.
- **Checker.** `SHARIT_SPACE=SpaceImageEditor Blender --background --factory-startup --python
  tools/rna_check_props_more.py -- image_drafts/<set>.json`. Planted errors (two per file in the
  Image and View sets) were all caught.
- **Image panel.** Blender's `template_image`, written out with the Texture tab's rows
  (`props_drafts/properties_texture.json`, TEXTURE_PT_image_settings, with the Save, Discard, Pack,
  Unpack and Reload buttons of patch 58), here on the space's `image` and `image_user`.
- **The Mask tab** is Blender's shared mask panels; the Movie Clip Editor (the viewport's) can show
  the same set, its `space` being a SpaceClipEditor with the same `mask` and `mode`.

## Gaps

1. `template_image` in the Image Editor is called with `multiview=True`: the views format rows are
   not written. Open and file browse wait for the native file picker (item 6, S8).
2. Mask, Active Point: Blender lists the tracks of the tracking object `parent.parent` names when it
   names one; the draft lists the clip's own tracks (a description can't look an item up by another
   row's value).
3. The checker's 3 problems in the Mask set: `parent.id` is a pointer to any ID, and the checker
   can't narrow it by the row's `parent.id_type == 'MOVIECLIP'` condition. The rows are right for a
   movie clip and hidden for anything else.
4. Not drafted yet: Scopes (Histogram, Waveform, Vectorscope, Sample Line, Samples: they need the
   kit's `SKScopes` as row kinds), the Tool tab (the image paint brush panels: the 3D view's
   Texture Paint Tool tab sets are the base), Annotations (View tab), Metadata.
5. Where the tabs show in Touch (the dock's Tool tab, a tab rail of their own) is settled: the
   Image Editor's sidebar tabs go to the dock's Tool tab.

"""gen_image_sidebar.py : drafts of the Image Editor's sidebar tabs for SHARiT's panel engine, from
Blender 5.3's `scripts/startup/bl_ui/space_image.py` (line numbers are that file's). One set per
tab, shown with the Image Editor's own region as the context, so `space` is its SpaceImageEditor:
  image_sidebar_image.json  (the Image tab: Image, Render Slots, UDIM Tiles)
  image_sidebar_view.json   (the View tab: Display, 2D Cursor)
  image_sidebar_mask.json   (the Mask tab: Mask Settings, Mask Layers, Active Spline, Active Point)
  tooltab_image_editor.json (the three together on the root `main_space`, for the dock's Tool tab)
The Image panel is `template_image` (image_buttons.cc:722), written out as on the Texture tab
(`props_drafts/properties_texture.json`, TEXTURE_PT_image_settings): the same rows, here on the
space's `image` and `image_user`. Check: SHARIT_SPACE=SpaceImageEditor with
`tools/rna_check_props_more.py`. Run with python3; writes beside this file."""
import json, os

HERE = os.path.dirname(os.path.abspath(__file__))
tex = json.load(open(os.path.join(HERE, '..', 'props_drafts', 'properties_texture.json')))


def find(secs, id_):
    for s in secs:
        if s['id'] == id_:
            return s
        r = find(s.get('children', []), id_)
        if r:
            return r


image_rows = find(tex['sections'], 'TEXTURE_PT_image_settings')['rows']

image_tab = {"root": "space", "needs": "", "sections": [
    # IMAGE_PT_image_properties (:1002): poll `sima.image`
    {"id": "IMAGE_PT_image_properties", "title": "Image", "data": "space", "when": "image",
     "rows": image_rows},
    # IMAGE_PT_render_slots (:1053): poll `sima.image and sima.show_render`
    {"id": "IMAGE_PT_render_slots", "title": "Render Slots", "data": "space.image",
     "when": "space.image and space.show_render",
     "rows": [
         {"list": "render_slots", "text": "Render Slots", "active": "render_slots.active_index", "rows": 3,
          "add": "image.add_render_slot", "remove": "image.remove_render_slot"},
         {"operator": "image.clear_render_slot", "text": "Clear Render Slot", "icon": "X"},
     ]},
    # IMAGE_PT_udim_tiles (:1090): poll `sima.image.source == 'TILED'`
    {"id": "IMAGE_PT_udim_tiles", "title": "UDIM Tiles", "data": "space.image",
     "when": "space.image and space.image.source == 'TILED'",
     "rows": [
         {"list": "tiles", "text": "UDIM Tiles", "active": "tiles.active_index", "rows": 4,
          "add": "image.tile_add", "remove": "image.tile_remove"},
         {"operator": "image.tile_fill", "when": "tiles.active"},
     ]},
]}

view_tab = {"root": "space", "needs": "", "sections": [
    # IMAGE_PT_view_display (:1021): poll `sima.image or sima.show_uvedit`
    {"id": "IMAGE_PT_view_display", "title": "Display", "data": "space",
     "when": "image or show_uvedit",
     "rows": [
         {"prop": "image.display_aspect", "text": "Aspect Ratio", "when": "image"},
         {"prop": "show_repeat", "text": "Repeat Image", "when": "image",
          "active": "image.source != 'TILED'"},
         {"prop": "uv_editor.show_pixel_coords", "text": "Pixel Coordinates", "when": "show_uvedit"},
     ]},
    # IMAGE_PT_uv_cursor (:1572): poll `sima.show_uvedit or sima.show_maskedit`
    {"id": "IMAGE_PT_uv_cursor", "title": "2D Cursor", "data": "space",
     "when": "show_uvedit or show_maskedit",
     "rows": [
         {"prop": "cursor_location", "text": "Location"},
     ]},
]}

# The Mask tab (`properties_mask_common.py`, shared with the Movie Clip Editor: line numbers are
# that file's). Every panel polls `space.mask and space.mode == 'MASK'`.
MASK = "space.mask and space.mode == 'MASK'"
LAYER = "space.mask.layers.active"
POINT = LAYER + ".splines.active_point"
CLIP = "parent.id_type == 'MOVIECLIP' and parent.id"
mask_tab = {"root": "space", "needs": "", "sections": [
    # MASK_PT_mask (:83): Mask Settings, closed
    {"id": "IMAGE_PT_mask", "title": "Mask Settings", "closed": True, "data": "space.mask", "when": MASK,
     "rows": [{"prop": "frame_start"}, {"prop": "frame_end"}]},
    # MASK_PT_layers (:42): the list (name; hide, hide_select and hide_render toggles, MASK_UL_layers
    # :23), add / remove / move, then the active layer's blending and fill
    {"id": "IMAGE_PT_mask_layers", "title": "Mask Layers", "data": "space.mask", "when": MASK,
     "rows": [
         {"list": "layers", "text": "Mask Layers", "active": "active_layer_index", "rows": 4,
          "add": "mask.layer_new", "remove": "mask.layer_remove", "move": "mask.layer_move",
          "toggles": [
              {"prop": "hide", "icon_on": "HIDE_ON", "icon_off": "HIDE_OFF", "name": "Hide"},
              {"prop": "hide_select", "icon_on": "RESTRICT_SELECT_ON", "icon_off": "RESTRICT_SELECT_OFF",
               "name": "Restrict Select"},
              {"prop": "hide_render", "icon_on": "RESTRICT_RENDER_ON", "icon_off": "RESTRICT_RENDER_OFF",
               "name": "Restrict Render"}]},
         {"prop": "layers.active.alpha", "when": "layers.active",
          "trailing": [{"prop": "layers.active.invert", "icon_on": "IMAGE_ALPHA", "icon_off": "IMAGE_ALPHA",
                        "name": "Invert"}]},
         {"prop": "layers.active.blend", "when": "layers.active"},
         {"prop": "layers.active.falloff", "when": "layers.active"},
         {"prop": "layers.active.fill_solver", "when": "layers.active"},
         {"prop": "layers.active.use_fill_overlap", "text": "Overlap", "when": "layers.active",
          "active": "layers.active.fill_solver == 'SWEEP_LINE'"},
         {"prop": "layers.active.use_fill_holes", "text": "Holes", "when": "layers.active"},
     ]},
    # MASK_PT_spline (:105): poll adds an active layer with an active spline
    {"id": "IMAGE_PT_active_mask_spline", "title": "Active Spline", "data": LAYER + ".splines.active",
     "when": MASK + " and " + LAYER + " and " + LAYER + ".splines.active",
     "rows": [
         {"prop": "offset_mode"},
         {"prop": "weight_interpolation", "text": "Interpolation"},
         {"prop": "use_cyclic"},
         {"prop": "use_fill"},
         {"prop": "use_self_intersection_check"},
     ]},
    # MASK_PT_point (:139): the active point's parent (only a movie clip can be one)
    {"id": "IMAGE_PT_active_mask_point", "title": "Active Point", "data": POINT,
     "when": MASK + " and " + LAYER + " and " + POINT,
     "rows": [
         {"label": "Parent:"},
         {"id_picker": "parent.id", "text": "-"},
         {"prop": "parent.type", "expand": True, "when": CLIP},
         {"prop": "parent.parent", "text": "Object", "icon": "OBJECT_DATA",
          "search": "parent.id.tracking.objects", "when": CLIP},
         # (Blender lists the named object's tracks when `parent.parent` names one, :187; the
         # description can't look an item up by another row's value: the clip's own tracks.)
         {"prop": "parent.sub_parent", "text": "Track", "icon": "ANIM_DATA",
          "search": "parent.id.tracking.tracks", "when": CLIP + " and parent.type == 'POINT_TRACK'"},
         {"prop": "parent.sub_parent", "text": "Track", "icon": "ANIM_DATA",
          "search": "parent.id.tracking.plane_tracks", "when": CLIP + " and parent.type != 'POINT_TRACK'"},
     ]},
]}

# The dock's Tool tab while an Image Editor is the main editor (Classic Touch): the three tabs'
# panels in one set, in Blender's own order (Mask, Image, View), on the root `main_space` (the
# main editor's space: the dock's own `space` is the Properties editor's); its operators run in
# the main editor ("context": "main_editor").
def on_main(node):
    if isinstance(node, dict):
        return {k: on_main(v) for k, v in node.items()}
    if isinstance(node, list):
        return [on_main(v) for v in node]
    if isinstance(node, str):
        return re.sub(r"\bspace\b", "main_space", node)
    return node


import re
dock = {"root": "main_space", "context": "main_editor",
        # (Blender's own order of these panels, as it registers them: the Mask tab's first.)
        "sections": on_main(mask_tab["sections"] + image_tab["sections"] + view_tab["sections"])}

for name, data in (("image_sidebar_image", image_tab), ("image_sidebar_view", view_tab),
                   ("image_sidebar_mask", mask_tab), ("tooltab_image_editor", dock)):
    out = os.path.join(HERE, name + ".json")
    open(out, "w").write(json.dumps(data, indent=1) + "\n")
    print("wrote", os.path.basename(out), len(data["sections"]), "sections")

"""gen_clip_sidebar.py : the Movie Clip editor's tool and sidebar panels for SHARiT's panel engine,
from Blender 5.3's `scripts/startup/bl_ui/space_clip.py` (line numbers are that file's) and
`properties_mask_common.py`: one set, `tooltab_clip_editor.json`, for the dock's Tool tab while a
Movie Clip editor is the main editor (root `main_space`, operators in the main editor's context,
as `tooltab_image_editor`).

Blender spreads these panels over two regions and their tabs (tools: Track, Solve, Mask; sidebar:
Track, Stabilization, Footage, View, Mask). Here the tabs are the set's categories (a `categories`
row at the top: Track, Solve, Stabilization, Footage, View in Tracking mode; Mask, Footage, View in
Mask mode), and a category holds the tool region's panels first, then the sidebar's, in Blender's
order. Three sidebar panels share their name with a tool panel of the same tab (Track, Tracking
Settings, Marker): in one list they read "Active Track", "Active Track Settings" and "Active
Marker" (as Blender's own "Active Spline" and "Active Point").

Not written (see NOTES_clip_sidebar.md): the marker's position rows and the track's preview
(`template_marker`, `template_track`), the clip's information lines, Annotations, the track colour
presets. Run with python3; writes beside this file. Check: SHARIT_MAIN_SPACE=SpaceClipEditor with
`tools/rna_check_props_more.py`."""
import json, os, re

HERE = os.path.dirname(os.path.abspath(__file__))
M = "main_space"
CLIPV = "%s.clip and %s.view == 'CLIP'" % (M, M)            # CLIP_PT_clip_view_panel (:311)
TRK = CLIPV + " and %s.mode == 'TRACKING'" % M              # CLIP_PT_tracking_panel (:321)
MSK = "%s.mask and %s.mode == 'MASK'" % (M, M)              # the mask panels' poll
TRACKING = M + ".clip.tracking"
SETTINGS = TRACKING + ".settings"
ACT = TRACKING + ".tracks.active"
PLANE = TRACKING + ".plane_tracks.active"
OBJ = TRACKING + ".objects.active"
CAM = TRACKING + ".camera"
STAB = TRACKING + ".stabilization"


def cat_t(c):
    return ("category.clip_tracking in {'', 'TRACK'}" if c == 'TRACK' else "category.clip_tracking == '%s'" % c)


def cat_both(c):
    return ("((%s.mode == 'TRACKING' and category.clip_tracking == '%s') or "
            "(%s.mode == 'MASK' and category.clip_mask == '%s'))" % (M, c, M, c))


CAT_MASK = "category.clip_mask in {'', 'MASK'}"


def track(when=""):
    return TRK + " and " + cat_t('TRACK') + (" and " + when if when else "")


def solve(when=""):
    return TRK + " and " + cat_t('SOLVE') + (" and " + when if when else "")


def op(idname, text=None, icon=None, **props):
    row = {"operator": idname}
    if text:
        row["text"] = text
    if icon:
        row["icon"] = icon
    if props:
        row["props"] = props
    return row


sections = [
    # The categories: Blender's tabs of the two regions.
    {"id": "SHARIT_PT_clip_categories_tracking", "title": "", "hide_header": True, "data": M,
     "when": CLIPV + " and %s.mode == 'TRACKING'" % M,
     "rows": [{"categories": "clip_tracking", "segments": [
         {"category": "TRACK", "text": "Track"}, {"category": "SOLVE", "text": "Solve"},
         {"category": "STABILIZATION", "text": "Stabilization"}, {"category": "FOOTAGE", "text": "Footage"},
         {"category": "VIEW", "text": "View"}]}]},
    {"id": "SHARIT_PT_clip_categories_mask", "title": "", "hide_header": True, "data": M,
     "when": "%s.mode == 'MASK'" % M,
     "rows": [{"categories": "clip_mask", "segments": [
         {"category": "MASK", "text": "Mask"}, {"category": "FOOTAGE", "text": "Footage"},
         {"category": "VIEW", "text": "View"}]}]},

    # ---- Track: the tool region's panels
    # CLIP_PT_tools_clip (:341): poll `clip and view == 'CLIP' and mode != 'MASK'`
    {"id": "CLIP_PT_tools_clip", "title": "Clip", "data": M, "when": track(),
     "rows": [op("clip.set_scene_frames"), op("clip.prefetch", "Prefetch"), op("clip.reload", "Reload")]},
    # CLIP_PT_tools_marker (:365)
    {"id": "CLIP_PT_tools_marker", "title": "Marker", "data": M, "when": track(),
     "rows": [op("clip.add_marker_at_click", "Add"), op("clip.delete_track", "Delete"),
              op("clip.detect_features")]},
    # CLIP_PT_tracking_settings (:382): the defaults of new tracks; its presets in the header
    {"id": "CLIP_PT_tracking_settings", "title": "Tracking Settings", "data": SETTINGS, "when": track(),
     "header_preset": {"subdir": "tracking_settings", "menu": "CLIP_PT_tracking_settings_presets",
                       "add": "clip.tracking_settings_preset_add"},
     "rows": [
         {"prop": "default_pattern_size"}, {"prop": "default_search_size"},
         {"separator": True},
         {"prop": "default_motion_model"}, {"prop": "default_pattern_match", "text": "Match"},
         {"prop": "use_default_brute"}, {"prop": "use_default_normalization"},
         {"prop": "use_default_red_channel", "with": ["use_default_green_channel", "use_default_blue_channel"],
          "labels": ["R", "G", "B"], "text": "-"},
         {"separator": True},
         op("clip.track_settings_as_default", "Copy from Active Track"),
     ],
     "children": [
         # CLIP_PT_tracking_settings_extras (:424), closed
         {"id": "CLIP_PT_tracking_settings_extras", "title": "Tracking Settings Extra", "closed": True,
          "data": SETTINGS,
          "rows": [{"prop": "default_weight", "slider": True}, {"prop": "default_correlation_min"},
                   {"prop": "default_margin"}, {"prop": "use_default_mask"}]},
     ]},
    # CLIP_PT_tools_tracking (:449), closed: Track, Clear, Refine, Merge
    {"id": "CLIP_PT_tools_tracking", "title": "Track", "closed": True, "data": M, "when": track(),
     "rows": [
         {"label": "Track:"},
         op("clip.track_markers", "Backwards One Frame", "TRACKING_BACKWARDS_SINGLE", backwards=True, sequence=False),
         op("clip.track_markers", "Backwards", "TRACKING_BACKWARDS", backwards=True, sequence=True),
         op("clip.track_markers", "Forwards", "TRACKING_FORWARDS", backwards=False, sequence=True),
         op("clip.track_markers", "Forwards One Frame", "TRACKING_FORWARDS_SINGLE", backwards=False, sequence=False),
         {"label": "Clear:"},
         op("clip.clear_track_path", "Before", "TRACKING_CLEAR_BACKWARDS", action="UPTO"),
         op("clip.clear_track_path", "After", "TRACKING_CLEAR_FORWARDS", action="REMAINED"),
         {"label": "Refine:"},
         op("clip.refine_markers", "Backwards", "TRACKING_REFINE_BACKWARDS", backwards=True),
         op("clip.refine_markers", "Forwards", "TRACKING_REFINE_FORWARDS", backwards=False),
         {"label": "Merge:"},
         op("clip.join_tracks", "Join Tracks"), op("clip.average_tracks", "Average Tracks"),
     ]},

    # ---- Track: the sidebar's panels
    # CLIP_PT_track (:705): the active track
    {"id": "CLIP_PT_track", "title": "Active Track", "data": TRACKING, "when": track(),
     "rows": [
         {"label": "No active track", "when": "not tracks.active", "active": "False"},
         {"prop": "tracks.active.name", "text": "Name", "when": "tracks.active",
          "trailing": [{"prop": "tracks.active.lock", "icon_on": "LOCKED", "icon_off": "UNLOCKED", "name": "Lock"}]},
         {"prop": "tracks.active.use_red_channel",
          "with": ["tracks.active.use_green_channel", "tracks.active.use_blue_channel"],
          "labels": ["R", "G", "B"], "text": "-", "when": "tracks.active"},
         {"prop": "tracks.active.use_grayscale_preview", "text": "B/W", "when": "tracks.active"},
         {"prop": "tracks.active.use_alpha_preview", "when": "tracks.active"},
         {"prop": "tracks.active.weight", "slider": True, "when": "tracks.active"},
         {"prop": "tracks.active.weight_stab", "slider": True, "when": "tracks.active"},
         {"label": "Average Error: {tracks.active.average_error:.2f} px",
          "when": "tracks.active and tracks.active.has_bundle"},
         {"prop": "tracks.active.use_custom_color", "when": "tracks.active"},
         op("clip.track_copy_color", icon="COPY_ID"),
         {"prop": "tracks.active.color", "text": "-", "when": "tracks.active and tracks.active.use_custom_color"},
     ]},
    # CLIP_PT_objects (:683), closed: poll is the clip view's (any mode)
    {"id": "CLIP_PT_objects", "title": "Objects", "closed": True, "data": TRACKING, "when": track(),
     "rows": [{"list": "objects", "text": "Objects", "active": "active_object_index", "rows": 2,
               "add": "clip.tracking_object_new", "remove": "clip.tracking_object_remove"}]},
    # CLIP_PT_plane_track (:770), closed
    {"id": "CLIP_PT_plane_track", "title": "Plane Track", "closed": True, "data": TRACKING, "when": track(),
     "rows": [
         {"label": "No active plane track", "when": "not plane_tracks.active", "active": "False"},
         {"prop": "plane_tracks.active.name", "when": "plane_tracks.active"},
         {"prop": "plane_tracks.active.use_auto_keying", "when": "plane_tracks.active"},
         {"id_picker": "plane_tracks.active.image", "new": "image.new", "text": "Image", "when": "plane_tracks.active"},
         {"menu": "CLIP_MT_plane_track_image_context_menu", "text": "Image Specials", "when": "plane_tracks.active"},
         {"prop": "plane_tracks.active.image_opacity", "slider": True, "text": "Opacity", "when": "plane_tracks.active",
          "active": "plane_tracks.active.image"},
     ]},
    # CLIP_PT_track_settings (:801), closed: the active track's
    {"id": "CLIP_PT_track_settings", "title": "Active Track Settings", "closed": True, "data": TRACKING,
     "when": track(),
     "rows": [
         {"label": "No active track", "when": "not tracks.active", "active": "False"},
         {"prop": "tracks.active.motion_model", "when": "tracks.active"},
         {"prop": "tracks.active.pattern_match", "text": "Match", "when": "tracks.active"},
         {"prop": "tracks.active.use_brute", "when": "tracks.active"},
         {"prop": "tracks.active.use_normalization", "when": "tracks.active"},
     ],
     "children": [
         # CLIP_PT_track_settings_extras (:829), closed: poll `tracks.active`
         {"id": "CLIP_PT_track_settings_extras", "title": "Tracking Settings Extras", "closed": True,
          "data": TRACKING, "when": "tracks.active",
          "rows": [{"prop": "tracks.active.correlation_min"}, {"prop": "tracks.active.margin"},
                   {"prop": "tracks.active.use_mask"}, {"prop": "tracks.active.frames_limit"},
                   {"prop": "settings.speed"}]},
     ]},
    # CLIP_PT_tracking_camera (:862), closed; its presets in the header
    {"id": "CLIP_PT_tracking_camera", "title": "Camera", "closed": True, "data": CAM, "when": track(),
     "header_preset": {"subdir": "tracking_camera", "menu": "CLIP_PT_camera_presets",
                       "add": "clip.camera_preset_add"},
     "rows": [{"prop": "sensor_width", "text": "Sensor Width"}, {"prop": "pixel_aspect", "text": "Pixel Aspect"}],
     "children": [
         # CLIP_PT_tracking_lens (:894), closed
         {"id": "CLIP_PT_tracking_lens", "title": "Lens", "closed": True, "data": CAM,
          "rows": [
              {"prop": "focal_length", "when": "units == 'MILLIMETERS'"},
              {"prop": "focal_length_pixels", "when": "units != 'MILLIMETERS'"},
              {"prop": "units", "text": "Units"},
              {"prop": "principal_point", "text": "Optical Center"},
              {"prop": "distortion_model", "text": "Lens Distortion"},
          ] + [{"prop": p, "when": "distortion_model == '%s'" % model}
               for model, props in (("POLYNOMIAL", ["k1", "k2", "k3"]),
                                    ("DIVISION", ["division_k1", "division_k2"]),
                                    ("NUKE", ["nuke_k1", "nuke_k2", "nuke_p1", "nuke_p2"]),
                                    ("BROWN", ["brown_k1", "brown_k2", "brown_k3", "brown_k4", "brown_p1", "brown_p2"]))
               for p in props]},
     ]},

    # ---- Solve (the tool region's)
    # CLIP_PT_tools_plane_tracking (:506), closed
    {"id": "CLIP_PT_tools_plane_tracking", "title": "Plane Track", "closed": True, "data": M, "when": solve(),
     "rows": [op("clip.create_plane_track")]},
    # CLIP_PT_tools_solve (:518)
    {"id": "CLIP_PT_tools_solve", "title": "Solve", "data": TRACKING, "when": solve(),
     "rows": [
         {"prop": "settings.use_tripod_solver", "text": "Tripod"},
         {"prop": "settings.use_keyframe_selection", "text": "Keyframe", "active": "not settings.use_tripod_solver"},
         {"prop": "objects.active.keyframe_a",
          "active": "not settings.use_tripod_solver and not settings.use_keyframe_selection"},
         {"prop": "objects.active.keyframe_b",
          "active": "not settings.use_tripod_solver and not settings.use_keyframe_selection"},
         {"prop": "settings.refine_intrinsics_focal_length", "text": "Focal Length", "heading": "Refine",
          "active": "objects.active.is_camera"},
         {"prop": "settings.refine_intrinsics_principal_point", "text": "Optical Center", "heading": "Refine",
          "active": "objects.active.is_camera"},
         {"prop": "settings.refine_intrinsics_radial_distortion", "text": "Radial Distortion", "heading": "Refine",
          "active": "objects.active.is_camera"},
         {"prop": "settings.refine_intrinsics_tangential_distortion", "text": "Tangential Distortion",
          "heading": "Refine",
          "active": "objects.active.is_camera and camera.distortion_model in {'BROWN', 'NUKE'}"},
         {"operator": "clip.solve_camera", "text": "Solve Camera Motion", "when": "objects.active.is_camera"},
         {"operator": "clip.solve_camera", "text": "Solve Object Motion", "when": "not objects.active.is_camera"},
     ]},
    # CLIP_PT_tools_cleanup (:572), closed
    {"id": "CLIP_PT_tools_cleanup", "title": "Clean Up", "closed": True, "data": SETTINGS, "when": solve(),
     "rows": [{"prop": "clean_frames", "text": "Frames"}, {"prop": "clean_error", "text": "Error"},
              {"prop": "clean_action", "text": "Type"}, {"separator": True},
              op("clip.clean_tracks"), op("clip.filter_tracks")]},
    # CLIP_PT_tools_geometry (:596), closed
    {"id": "CLIP_PT_tools_geometry", "title": "Geometry", "closed": True, "data": M, "when": solve(),
     "rows": [op("clip.bundles_to_mesh"), op("clip.track_to_empty")]},
    # CLIP_PT_tools_orientation (:610)
    {"id": "CLIP_PT_tools_orientation", "title": "Orientation", "data": SETTINGS, "when": solve(),
     "rows": [
         op("clip.set_plane", "Floor", plane="FLOOR"), op("clip.set_plane", "Wall", plane="WALL"),
         op("clip.set_origin"),
         op("clip.set_axis", "Set X Axis", axis="X"), op("clip.set_axis", "Set Y Axis", axis="Y"),
         {"separator": True},
         op("clip.set_scale"), op("clip.apply_solution_scale", "Apply Scale"),
         {"prop": "distance"},
     ]},
    # CLIP_PT_tools_object (:647): poll adds `not objects.active.is_camera`
    {"id": "CLIP_PT_tools_object", "title": "Object", "data": TRACKING,
     "when": solve("not %s.is_camera" % OBJ),
     "rows": [{"prop": "objects.active.scale"}, {"separator": True},
              op("clip.set_solution_scale", "Set Scale"), {"prop": "settings.object_distance"}]},
    # CLIP_PT_tools_scenesetup (:1265): poll `clip and view == 'CLIP' and mode != 'MASK'`
    {"id": "CLIP_PT_tools_scenesetup", "title": "Scene Setup", "data": M, "when": solve(),
     "rows": [op("clip.set_viewport_background"), op("clip.setup_tracking_scene")]},

    # ---- Stabilization
    # CLIP_PT_stabilization (:985): the switch in its header; all greyed while it is off
    {"id": "CLIP_PT_stabilization", "title": "2D Stabilization", "data": STAB,
     "when": TRK + " and " + cat_t('STABILIZATION'), "header_prop": "use_2d_stabilization",
     "rows": [
         {"prop": "anchor_frame", "active": "use_2d_stabilization"},
         {"prop": "use_stabilize_rotation", "text": "Rotation", "active": "use_2d_stabilization"},
         {"prop": "use_stabilize_scale", "text": "Scale",
          "active": "use_2d_stabilization and use_stabilize_rotation"},
         {"label": "Tracks for Location"},
         {"list": "tracks", "text": "Tracks for Location", "active": "active_track_index", "rows": 2,
          "add": "clip.stabilize_2d_add", "remove": "clip.stabilize_2d_remove",
          "menu": "CLIP_MT_stabilize_2d_context_menu", "list_active": "use_2d_stabilization"},
         {"label": "Tracks for Rotation/Scale", "when": "use_stabilize_rotation"},
         {"list": "rotation_tracks", "text": "Tracks for Rotation/Scale", "active": "active_rotation_track_index",
          "rows": 2, "add": "clip.stabilize_2d_rotation_add", "remove": "clip.stabilize_2d_rotation_remove",
          "menu": "CLIP_MT_stabilize_2d_rotation_context_menu", "when": "use_stabilize_rotation",
          "list_active": "use_2d_stabilization"},
         {"prop": "use_autoscale", "active": "use_2d_stabilization"},
         {"prop": "scale_max", "slider": True, "text": "Max", "active": "use_2d_stabilization and use_autoscale"},
         {"prop": "target_position", "text": "Target", "active": "use_2d_stabilization"},
         {"prop": "target_rotation", "active": "use_2d_stabilization"},
         {"prop": "target_scale", "slider": True, "active": "use_2d_stabilization and not use_autoscale"},
         {"prop": "influence_location", "slider": True, "active": "use_2d_stabilization"},
         {"prop": "influence_rotation", "slider": True, "active": "use_2d_stabilization and use_stabilize_rotation"},
         {"prop": "influence_scale", "slider": True, "active": "use_2d_stabilization and use_stabilize_rotation"},
         {"prop": "filter_type", "active": "use_2d_stabilization"},
     ]},

    # ---- Footage (both modes)
    # CLIP_PT_proxy (:1109), closed: the switch in its header; `template_movieclip`'s rows below
    {"id": "CLIP_PT_proxy", "title": "Proxy", "closed": True, "data": M + ".clip",
     "when": CLIPV + " and " + cat_both('FOOTAGE'), "header_prop": "use_proxy",
     "rows": [
         {"label": "Build Original:", "active": "use_proxy"},
         {"prop": "proxy.build_25", "with": ["proxy.build_50", "proxy.build_75", "proxy.build_100"],
          "labels": ["25%", "50%", "75%", "100%"], "text": "-", "active": "use_proxy"},
         {"label": "Build Undistorted:", "active": "use_proxy"},
         {"prop": "proxy.build_undistorted_25",
          "with": ["proxy.build_undistorted_50", "proxy.build_undistorted_75", "proxy.build_undistorted_100"],
          "labels": ["25%", "50%", "75%", "100%"], "text": "-", "active": "use_proxy"},
         {"prop": "proxy.quality", "active": "use_proxy"},
         {"prop": "use_proxy_custom_directory", "active": "use_proxy"},
         {"prop": "proxy.directory", "when": "use_proxy_custom_directory", "active": "use_proxy"},
         {"operator": "clip.rebuild_proxy", "text": "Build Proxy", "active": "use_proxy"},
         {"separator": True},
         {"prop": M + ".clip_user.proxy_render_size", "text": "Proxy Size", "active": "use_proxy"},
     ]},
    # CLIP_PT_footage (:1221): poll `view == 'CLIP'`; `template_movieclip(compact=True)` written out
    # (clip_buttons.cc:94): the file path and Reload, the start frame and offset, the colour space
    {"id": "CLIP_PT_footage", "title": "Footage Settings", "data": M,
     "when": "%s.view == 'CLIP' and (not %s.clip or %s)" % (M, M, cat_both('FOOTAGE')),
     "rows": [
         {"label": "No active movie clip", "icon": "STATUS_INFO", "when": "not clip"},
         {"label": "File Path:", "when": "clip"},
         {"prop": "clip.filepath", "text": "-", "when": "clip"},
         {"operator": "clip.reload", "icon": "FILE_REFRESH", "when": "clip"},
         {"prop": "clip.frame_start", "text": "Start Frame", "when": "clip"},
         {"prop": "clip.frame_offset", "text": "Frame Offset", "when": "clip"},
         {"prop": "clip.colorspace_settings.name", "text": "Color Space", "when": "clip"},
     ]},
    # CLIP_PT_animation (:1247): the clip's action and its slot
    {"id": "CLIP_PT_animation", "title": "Animation", "data": M + ".clip",
     "when": CLIPV + " and " + cat_both('FOOTAGE'),
     "rows": [
         {"prop": "animation_data.action", "text": "Action", "when": "animation_data"},
         {"prop": "animation_data.action_slot", "text": "Slot", "when": "animation_data and animation_data.action"},
         {"label": "No animation yet: insert a keyframe to make an Action.", "when": "not animation_data"},
     ]},

    # ---- View (both modes)
    # CLIP_PT_2d_cursor (:1083): poll adds `pivot_point == 'CURSOR' or mode == 'MASK'`
    {"id": "CLIP_PT_2d_cursor", "title": "2D Cursor", "data": M,
     "when": CLIPV + " and " + cat_both('VIEW') + " and (%s.pivot_point == 'CURSOR' or %s.mode == 'MASK')" % (M, M),
     "rows": [{"prop": "cursor_location", "text": "Location"}]},
]

# ---- Mask (Mask mode): the tool region's two panels, then the sidebar's (the Image Editor's Mask
# tab, `image_sidebar_mask.json`, is the same shared panels: `properties_mask_common.py`).
MASKC = MSK + " and " + CAT_MASK
mask_tools = [
    # MASK_PT_transforms (:286)
    {"id": "CLIP_PT_tools_mask_transforms", "title": "Transforms", "data": M, "when": MASKC,
     "rows": [{"label": "Transform:"}, op("transform.translate"), op("transform.rotate"),
              op("transform.resize", "Scale"),
              op("transform.transform", "Scale Feather", mode="MASK_SHRINKFATTEN")]},
    # MASK_PT_tools (:309)
    {"id": "CLIP_PT_tools_mask_tools", "title": "Mask Tools", "data": M, "when": MASKC,
     "rows": [{"label": "Spline:"}, op("mask.delete"), op("mask.cyclic_toggle"), op("mask.switch_direction"),
              op("mask.handle_type_set", type="VECTOR"), op("mask.feather_weight_clear"),
              {"label": "Parenting:"}, op("mask.parent_set", "Parent"), op("mask.parent_clear", "Clear"),
              {"label": "Animation:"}, op("mask.shape_key_insert", "Insert Key"),
              op("mask.shape_key_clear", "Clear Key"),
              op("mask.shape_key_feather_reset", "Reset Feather Animation"),
              op("mask.shape_key_rekey", "Re-Key Shape Points")]},
]
image_mask = json.load(open(os.path.join(HERE, '..', 'image_drafts', 'image_sidebar_mask.json')))
IDS = {"IMAGE_PT_mask": "CLIP_PT_mask", "IMAGE_PT_mask_layers": "CLIP_PT_mask_layers",
       "IMAGE_PT_active_mask_spline": "CLIP_PT_active_mask_spline",
       "IMAGE_PT_active_mask_point": "CLIP_PT_active_mask_point"}


def on_main(node):
    if isinstance(node, dict):
        return {k: on_main(v) for k, v in node.items()}
    if isinstance(node, list):
        return [on_main(v) for v in node]
    if isinstance(node, str):
        return re.sub(r"\bspace\b", M, node)
    return node


mask_sidebar = {}
for s in on_main(image_mask["sections"]):
    s["id"] = IDS[s["id"]]
    s["when"] = s["when"] + " and " + CAT_MASK
    mask_sidebar[s["id"]] = s
# MASK_PT_animation (:230), closed: the mask's action and its slot
mask_animation = {"id": "CLIP_PT_mask_animation", "title": "Animation", "closed": True, "data": M + ".mask",
                  "when": MASKC,
                  "rows": [
                      {"prop": "animation_data.action", "text": "Action", "when": "animation_data"},
                      {"prop": "animation_data.action_slot", "text": "Slot",
                       "when": "animation_data and animation_data.action"},
                      {"label": "No animation yet: insert a keyframe to make an Action.",
                       "when": "not animation_data"}]}
# (Blender's order, as it registers them: mask settings, layers, spline, point, animation.)
sections += mask_tools + [mask_sidebar["CLIP_PT_mask"], mask_sidebar["CLIP_PT_mask_layers"],
                          mask_sidebar["CLIP_PT_active_mask_spline"], mask_sidebar["CLIP_PT_active_mask_point"],
                          mask_animation]

dock = {"root": M, "context": "main_editor", "sections": sections}
out = os.path.join(HERE, "tooltab_clip_editor.json")
open(out, "w").write(json.dumps(dock, indent=1) + "\n")


def count(ss):
    return sum(len(s.get("rows", [])) + count(s.get("children", [])) for s in ss)


def panels(ss):
    return sum(1 + panels(s.get("children", [])) for s in ss)


print("wrote", os.path.basename(out), panels(sections), "sections,", count(sections), "rows")

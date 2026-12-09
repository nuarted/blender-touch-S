"""Replaces stacked operator rows in sharit_panel_builtin.cc by Blender-style button rows
(`{"buttons": [...]}`). Each replacement must match exactly the expected number of times."""
import sys

path = sys.argv[1]
src = open(path).read()

def rep(old, new, count):
    global src
    n = src.count(old)
    if n != count:
        sys.exit(f"expected {count} of:\n{old}\nfound {n}")
    src = src.replace(old, new)

# Hook (MOD_hook.cc:469-475): two aligned rows of two, only in Edit Mode.
H = "\"when\": \"type == 'HOOK' and object.mode == 'EDIT'\""
rep(f"""        {{ "operator": "object.hook_reset", "text": "Reset", {H} }},
        {{ "operator": "object.hook_recenter", "text": "Recenter", {H} }},
        {{ "operator": "object.hook_select", "text": "Select", {H} }},
        {{ "operator": "object.hook_assign", "text": "Assign", {H} }},
""", f"""        {{ "buttons": [{{ "operator": "object.hook_reset", "text": "Reset" }}, {{ "operator": "object.hook_recenter", "text": "Recenter" }}], {H} }},
        {{ "buttons": [{{ "operator": "object.hook_select", "text": "Select" }}, {{ "operator": "object.hook_assign", "text": "Assign" }}], {H} }},
""", 1)

# Skin (MOD_skin.cc:2068-2083): Create Armature + Add Skin Data; Mark Loose + Clear Loose.
S = "\"when\": \"type == 'SKIN'\""
rep(f"""        {{ "operator": "object.skin_armature_create", "text": "Create Armature", {S} }},
        {{ "operator": "mesh.customdata_skin_add", "text": "Add Skin Data", {S} }},
        {{ "operator": "object.skin_loose_mark_clear", "text": "Mark Loose", "props": {{"action": "MARK"}}, {S} }},
        {{ "operator": "object.skin_loose_mark_clear", "text": "Clear Loose", "props": {{"action": "CLEAR"}}, {S} }},
""", f"""        {{ "buttons": [{{ "operator": "object.skin_armature_create", "text": "Create Armature" }}, {{ "operator": "mesh.customdata_skin_add", "text": "Add Skin Data" }}], {S} }},
        {{ "buttons": [{{ "operator": "object.skin_loose_mark_clear", "text": "Mark Loose", "props": {{"action": "MARK"}} }}, {{ "operator": "object.skin_loose_mark_clear", "text": "Clear Loose", "props": {{"action": "CLEAR"}} }}], {S} }},
""", 1)

# Texture Paint External (space_view3d_toolbar.py:1289-1291): Apply + Apply Camera Image.
# Two copies: the Tool tab's set and the Texture Paint Options popover.
rep("""            {"operator": "image.project_apply", "text": "Apply"},
            {"operator": "paint.project_image", "text": "Apply Camera Image"}
""", """            {"buttons": [{"operator": "image.project_apply", "text": "Apply"}, {"operator": "paint.project_image", "text": "Apply Camera Image"}]}
""", 2)

# Shutter curve presets (properties_render.py:300-305, Cycles ui.py:781-786): six icons on one row.
old = ""
new_buttons = []
for icon, shape in (("SMOOTHCURVE", "SMOOTH"), ("SPHERECURVE", "ROUND"), ("ROOTCURVE", "ROOT"),
                    ("SHARPCURVE", "SHARP"), ("LINCURVE", "LINE"), ("NOCURVE", "MAX")):
    line = ('{"operator": "render.shutter_curve_preset", "text": "-", "icon": "%s", '
            '"props": {"shape": "%s"}, "active": "use_motion_blur"}' % (icon, shape))
    old += "            " + line + (",\n" if shape != "MAX" else "\n")
    new_buttons.append(line)
rep(old, "            {\"buttons\": [" + ", ".join(new_buttons) + "]}\n", 2)

# Light Probes (properties_scene.py:447-449): Bake All + icon-only Delete Light Cache.
rep("""        {"operator": "object.lightprobe_cache_bake", "text": "Bake All Light Probe Volumes", "props": {"subset": "ALL"}},
        {"operator": "object.lightprobe_cache_free", "icon": "TRASH", "props": {"subset": "ALL"}}
""", """        {"buttons": [{"operator": "object.lightprobe_cache_bake", "text": "Bake All Light Probe Volumes", "props": {"subset": "ALL"}}, {"operator": "object.lightprobe_cache_free", "text": "-", "icon": "TRASH", "props": {"subset": "ALL"}}]}
""", 1)

# MatCap Preferences + Flip (space_view3d.py:6831-6832), icon-only as Blender draws them.
M = "\"when\": \"type == 'SOLID' and light == 'MATCAP'\""
rep(f"""            {{"operator": "screen.userpref_show", "text": "Open Preferences...", "icon": "PREFERENCES", "props": {{"section": "LIGHTS"}}, {M}}},
            {{"operator": "view3d.toggle_matcap_flip", "text": "Flip MatCap", "icon": "ARROW_LEFTRIGHT", {M}}},
""", f"""            {{"buttons": [{{"operator": "screen.userpref_show", "text": "-", "icon": "PREFERENCES", "props": {{"section": "LIGHTS"}}}}, {{"operator": "view3d.toggle_matcap_flip", "text": "-", "icon": "ARROW_LEFTRIGHT"}}], {M}}},
""", 1)
rep(f"""        {{"operator": "screen.userpref_show", "text": "-", "icon": "PREFERENCES", "props": {{"section": "LIGHTS"}}, {M}}},
        {{"operator": "view3d.toggle_matcap_flip", "text": "-", "icon": "ARROW_LEFTRIGHT", {M}}},
""", f"""        {{"buttons": [{{"operator": "screen.userpref_show", "text": "-", "icon": "PREFERENCES", "props": {{"section": "LIGHTS"}}}}, {{"operator": "view3d.toggle_matcap_flip", "text": "-", "icon": "ARROW_LEFTRIGHT"}}], {M}}},
""", 1)

open(path, "w").write(src)
print("applied")

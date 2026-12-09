# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Blender's eleven workspaces in Touch (the user, 11-28: "workspaces do not feel like blender ...
there are workspaces missing things i cant test").

For each workspace: what Blender puts in it is read from Blender itself in Desktop style (its
editors, their sub-types and the mode it sets). Then, in Touch, the workspace is chosen by touch
from the top row's workspace button, and every one of those editors has to be on screen or be
brought on screen by touch (the dock's buttons, the drawer's button, the Editors list), in the
mode Blender sets, and has to answer a touch.

Each run also writes what it saw, faults or not, to
`~/Developer/sharit_bench/results/workspaces_audit.json` (one entry per workspace): where each
editor shows, in how many taps, which of Blender's own regions still draw around it.
"""

import json
import os
import time

import bench
import workspace_steps as steps
from workspace_steps import MENU_ROW, READ_SCREEN

WORKSPACES = (
    "Layout", "Modeling", "Sculpting", "UV Editing", "Texture Paint", "Shading", "Animation",
    "Rendering", "Compositing", "Geometry Nodes", "Scripting",
)

# What an editor is called where a person looks for it (Blender's editor-type menu).
EDITOR_NAMES = {
    "VIEW_3D": "3D Viewport", "IMAGE_EDITOR": "Image Editor", "UV": "UV Editor",
    "ShaderNodeTree": "Shader Editor", "CompositorNodeTree": "Compositor",
    "GeometryNodeTree": "Geometry Node Editor", "TextureNodeTree": "Texture Node Editor",
    "SEQUENCE_EDITOR": "Video Sequencer", "CLIP_EDITOR": "Movie Clip Editor",
    "DOPESHEET": "Dope Sheet", "TIMELINE": "Timeline", "FCURVES": "Graph Editor",
    "DRIVERS": "Drivers", "NLA_EDITOR": "Nonlinear Animation", "TEXT_EDITOR": "Text Editor",
    "CONSOLE": "Python Console", "INFO": "Info", "OUTLINER": "Outliner",
    "PROPERTIES": "Properties", "FILES": "File Browser", "ASSETS": "Asset Browser",
    "SPREADSHEET": "Spreadsheet", "PREFERENCES": "Preferences",
}

AUDIT_FILE = os.path.join(bench.BENCH_DIR, "results", "workspaces_audit.json")

def _shown(area, window):
    """The editor is on screen with room to work in (as the frame's own check: 64 px)."""
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _blender_drawn(area):
    """Blender's own regions that draw around the editor's content (headers, toolbars,
    sidebars...), and whether the content itself is native."""
    regions = []
    content = "blender"
    for r in area["regions"]:
        if r["rect"][2] <= 1 or r["rect"][3] <= 1:
            continue
        if r["type"] == "WINDOW":
            content = "native" if r["canvas"] != "none" else "blender"
        else:
            regions.append(r["type"])
    return content, regions


def _area_now(b, index):
    state = b.py(READ_SCREEN)
    return state["areas"][index], state


def _pick_from_editors(b, heading, label, index):
    """Tries the Editors list's rows under `heading` named for the editor until the editor
    `index` shows. Returns the row's text, or None (the list closed again)."""
    tried = 0
    while True:
        rows = [r for r in steps.editors_list(b).get(heading, [])
                if r.text == label or r.text.startswith(label + " (")]
        if tried >= len(rows):
            # Nothing (more) to try: close the list.
            steps.close_list(b)
            return None
        row = rows[tried]
        tried += 1
        said = row.text
        b.tap(row)
        b.wait_gone(cls=MENU_ROW)
        time.sleep(0.6)
        area, state = _area_now(b, index)
        if _shown(area, state["window"]):
            return said
        # Not this one: put it back (a full-screen pick is undone by its checked row).
        if heading == "Full Screen":
            steps.full_screen_back(b)
        else:
            steps.toggle(b, "Drawer")


VIEW_STATE = r"""
_a = bpy.context.window.screen.areas[%d]
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
_s = _a.spaces.active
if _a.type == 'VIEW_3D':
    _v = _s.region_3d
    result = {'rect': [_r.x, _r.y, _r.width, _r.height], 'view': [_v.view_distance]}
elif _a.type == 'IMAGE_EDITOR':
    result = {'rect': [_r.x, _r.y, _r.width, _r.height], 'view': list(_s.zoom)}
else:
    _p, _q = _r.view2d.region_to_view(0, 0), _r.view2d.region_to_view(_r.width, _r.height)
    result = {'rect': [_r.x, _r.y, _r.width, _r.height], 'view': [_q[0] - _p[0], _q[1] - _p[1]]}
"""

# The editors whose content is a view that a pinch zooms, in Blender as on any touch screen.
ZOOMS = {"VIEW_3D", "IMAGE_EDITOR", "NODE_EDITOR", "DOPESHEET_EDITOR", "GRAPH_EDITOR", "NLA_EDITOR",
         "SEQUENCE_EDITOR", "CLIP_EDITOR"}


def _pinch_zooms(b, index):
    """A pinch in the middle of the editor's content changes its zoom."""
    before = b.py(VIEW_STATE % index)
    x, y, w, h = before["rect"]
    b.views(refresh=True)
    centre = b.region_point(x + w * 0.5, y + h * 0.45)
    b.pinch(centre, 70, min(240.0, w / b.scale * 0.6))
    after = b.py(VIEW_STATE % index)
    return any(abs(a - c) > 1e-4 * max(1.0, abs(a)) for a, c in zip(before["view"], after["view"]))


def _drawer_first(b):
    """The editor the drawer's button shows in a workspace just opened (its index), or None.
    The drawer is left as it was found (a workspace may open with it showing)."""
    button = b.one(text="Drawer", cls="SKToggleButton")
    if not button.get("en", 1):
        return None
    was_open = button.get("v") == "1"
    if was_open:
        steps.toggle(b, "Drawer")
    before = b.py(READ_SCREEN)
    steps.toggle(b, "Drawer")
    after = b.py(READ_SCREEN)
    if not was_open:
        steps.toggle(b, "Drawer")
    for was, now in zip(before["areas"], after["areas"]):
        if _shown(now, after["window"]) and not _shown(was, before["window"]):
            return now["i"]
    return None


def _bring(b, area, drawer_first):
    """Brings one of the workspace's editors on screen by touch. Returns (where, taps, undo) or
    None when no touch does it."""
    index, label = area["i"], EDITOR_NAMES.get(area["ui_type"], area["ui_type"])
    if area["type"] in ("OUTLINER", "PROPERTIES"):
        steps.toggle(b, label)
        now, state = _area_now(b, index)
        if _shown(now, state["window"]):
            return "dock (its button)", 1, lambda: steps.toggle(b, label)
        steps.toggle(b, label)
    if area["type"] != "VIEW_3D":
        if index == drawer_first:
            steps.toggle(b, "Drawer")
            now, state = _area_now(b, index)
            if _shown(now, state["window"]):
                return "drawer (its button)", 1, lambda: steps.toggle(b, "Drawer")
            steps.toggle(b, "Drawer")
        said = _pick_from_editors(b, "Drawer", label, index)
        if said:
            return "drawer (Editors list: %s)" % said, 2, lambda: steps.toggle(b, "Drawer")
    said = _pick_from_editors(b, "Full Screen", label, index)
    if said:
        return "full screen (Editors list: %s)" % said, 2, lambda: steps.full_screen_back(b)
    return None


def audit(b, name):
    """The workspace `name` in Touch against what Blender puts in it. Returns the entry written
    to the audit file; its "faults" are what the user could not do."""
    want = steps.blender_layouts(b)[name]
    steps.switch_workspace(b, name)
    state = b.py(READ_SCREEN)
    slug = name.lower().replace(" ", "_")
    b.shot("ws_%s" % slug)
    entry = {"workspace": name, "mode": state["mode"], "blender_mode": want["mode"],
             "editors": [], "faults": []}
    if state["mode"] != want["mode"]:
        entry["faults"].append("mode %s, Blender sets %s" % (state["mode"], want["mode"]))
    if len(state["areas"]) != len(want["areas"]):
        entry["faults"].append("%d editors, Blender has %d" % (len(state["areas"]), len(want["areas"])))
    drawer_first = _drawer_first(b)
    entry["drawer_first"] = None if drawer_first is None else EDITOR_NAMES.get(
        want["areas"][drawer_first]["ui_type"])
    win_w, win_h = want["window"]
    # (The drawer's first editor first: a pick from the Editors list stays the drawer's editor.)
    for area in sorted(want["areas"], key=lambda a: (a["i"] != drawer_first, a["i"])):
        index = area["i"]
        label = EDITOR_NAMES.get(area["ui_type"], area["ui_type"])
        x, y, w, h = area["rect"]
        row = {"editor": label, "blender": area["sub"], "where": None, "taps": None,
               # Where Blender has it: its share of the window, and its middle (0 to 1, from the
               # left and from the top).
               "blender_share": round(w * h / float(win_w * win_h), 2),
               "blender_at": [round((x + w / 2.0) / win_w, 2), round(1.0 - (y + h / 2.0) / win_h, 2)]}
        entry["editors"].append(row)
        now = state["areas"][index]
        if now["ui_type"] != area["ui_type"] or now["sub"] != area["sub"]:
            entry["faults"].append("%s: %s %s, Blender has %s %s" % (
                label, now["ui_type"], now["sub"], area["ui_type"], area["sub"]))
        undo = None
        if _shown(now, state["window"]):
            row["where"], row["taps"] = "on screen as the workspace opens", 0
        else:
            got = _bring(b, area, drawer_first)
            if got is None:
                row["where"] = "MISSING"
                entry["faults"].append("%s (%s): no touch brings it on screen" % (label, area["sub"]))
                continue
            row["where"], row["taps"], undo = got
            now, _ = _area_now(b, index)
            b.shot("ws_%s_%d_%s" % (slug, index, area["ui_type"]))
        row["content"], row["blender_regions"] = _blender_drawn(now)
        row["rect"] = now["rect"]
        if area["type"] in ZOOMS:
            row["pinch_zooms"] = _pinch_zooms(b, index)
            if not row["pinch_zooms"]:
                entry["faults"].append("%s: a pinch does not zoom it" % label)
        if undo:
            undo()
    _write_entry(entry)
    return entry


def _write_entry(entry):
    try:
        with open(AUDIT_FILE) as f:
            data = json.load(f)
    except (FileNotFoundError, ValueError):
        data = {}
    data[entry["workspace"]] = entry
    os.makedirs(os.path.dirname(AUDIT_FILE), exist_ok=True)
    with open(AUDIT_FILE, "w") as f:
        json.dump(data, f, indent=1)


# ---------------------------------------------------------------------- the tests

def test_the_file_has_blenders_eleven_workspaces(b):
    names = b.py("result = [w.name for w in bpy.data.workspaces]")
    assert sorted(names) == sorted(WORKSPACES), names


def _workspace_test(name):
    def test(b):
        entry = audit(b, name)
        assert not entry["faults"], "; ".join(entry["faults"])
    test.__name__ = "test_%s_has_every_editor_of_blenders" % name.lower().replace(" ", "_")
    test.__doc__ = "%s: every editor Blender puts in it is reached by touch and answers one." % name
    return test


for _name in WORKSPACES:
    _test = _workspace_test(_name)
    globals()[_test.__name__] = _test
del _name, _test

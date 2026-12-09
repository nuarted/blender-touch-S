# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The drawer's button in each workspace (Touch): it shows the editor Blender gives the most room
after the main editor and the dock's two, so a workspace's own editor is one tap away. Until
11-28 it showed the first timeline-type editor, else the first left: the Timeline in Geometry
Nodes (the node editor was two taps away in the Editors list), the Image Editor in Shading, Info
in Scripting, the Timeline in Compositing.
"""

import workspace_steps as steps
from workspace_steps import READ_SCREEN

# What the drawer's button shows (the editor's `ui_type`); None: the workspace has no editor
# for the drawer (the button is off, or shows the mode's asset shelf: Sculpting's brushes).
DRAWER = {
    "Layout": "TIMELINE",
    "Modeling": None,
    "Sculpting": None,
    "UV Editing": "UV",
    "Texture Paint": "IMAGE_EDITOR",
    "Shading": "ShaderNodeTree",
    "Animation": "DOPESHEET",
    "Rendering": "TIMELINE",
    "Compositing": "IMAGE_EDITOR",
    "Geometry Nodes": "GeometryNodeTree",
    "Scripting": "CONSOLE",
}


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _drawer_shows(b, name):
    steps.switch_workspace(b, name)
    button = b.one(text="Drawer", cls="SKToggleButton")
    if not button.get("en", 1):
        return None
    if button.get("v") == "1":
        # Open already (the drawer's state is kept per workspace for the session): closed first,
        # so that what the button brings up is seen.
        steps.toggle(b, "Drawer")
    before = b.py(READ_SCREEN)
    steps.toggle(b, "Drawer")
    after = b.py(READ_SCREEN)
    steps.toggle(b, "Drawer")
    shown = [now["ui_type"] for was, now in zip(before["areas"], after["areas"])
             if _on_screen(now, after["window"]) and not _on_screen(was, before["window"])]
    assert len(shown) <= 1, "the drawer's button brought up more than one editor: %r" % shown
    return shown[0] if shown else None


def test_the_table_is_blenders_own_weighting(b):
    """The expectations above are not taste: in Blender's own layout of each workspace, the
    drawer's editor is the largest one that is not a 3D view, the first Outliner or the first
    Properties (and not the main editor, where that is not a 3D view)."""
    for name, layout in steps.blender_layouts(b).items():
        areas = layout["areas"]
        size = lambda a: a["rect"][2] * a["rect"][3]
        views = [a for a in areas if a["type"] == "VIEW_3D"]
        main = max(views or areas, key=size)
        if size(main) * 2 < size(max(areas, key=size)):
            main = max(areas, key=size)  # (Scripting: the Text Editor, `test_workspace_main`.)
        dock = [next((a for a in areas if a["type"] == t and a is not main), None)
                for t in ("OUTLINER", "PROPERTIES")]
        left = [a for a in areas if a is not main and a not in dock and a["type"] != "VIEW_3D"]
        largest = max(left, key=size)["ui_type"] if left else None
        assert DRAWER[name] == largest, "%s: Blender's largest editor left is %s" % (name, largest)


def _drawer_test(name):
    def test(b):
        assert _drawer_shows(b, name) == DRAWER[name]
    test.__name__ = "test_%s_drawer_button_shows_its_editor" % name.lower().replace(" ", "_")
    return test


for _name in DRAWER:
    _test = _drawer_test(_name)
    globals()[_test.__name__] = _test
del _name, _test

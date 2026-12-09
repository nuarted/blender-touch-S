# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The editor that fills the screen in each workspace (Touch), and the way back to it.

It is the workspace's largest 3D view, unless Blender gives that view less than half the room of
the workspace's largest editor: then the largest editor fills the screen. That is Scripting alone
(the 3D view has a tenth of Blender's window, the Text Editor half; the user's decision 26:
"Scripting: the Text Editor fills the screen, the Python Console in the drawer, the 3D view in
the Editors list"). A workspace without a 3D view shows its largest editor (Rendering: the Image
Editor; Compositing: the Compositor).

After another editor was put full screen from the Editors list, the list's way back is named for
the workspace's own main editor (it read "3D Viewport" in every workspace, in Rendering and
Compositing too, which have none).
"""

import time

import workspace_steps as steps
from workspace_steps import READ_SCREEN

# The main editor (`ui_type`) and what the Editors list calls it.
MAIN = {
    "Layout": ("VIEW_3D", "3D Viewport"),
    "Modeling": ("VIEW_3D", "3D Viewport"),
    "Sculpting": ("VIEW_3D", "3D Viewport"),
    "UV Editing": ("VIEW_3D", "3D Viewport"),
    "Texture Paint": ("VIEW_3D", "3D Viewport"),
    "Shading": ("VIEW_3D", "3D Viewport"),
    "Animation": ("VIEW_3D", "3D Viewport"),
    "Rendering": ("IMAGE_EDITOR", "Image Editor"),
    "Compositing": ("CompositorNodeTree", "Compositor"),
    "Geometry Nodes": ("VIEW_3D", "3D Viewport"),
    "Scripting": ("TEXT_EDITOR", "Text Editor"),
}


def _on_screen(area, window):
    x, y, w, h = area["rect"]
    return x >= 0 and y >= 0 and x + w <= window[0] + 1 and y + h <= window[1] + 1 and \
        w >= 64 and h >= 64


def _shown(b):
    """The editors on screen: `ui_type` -> its share of the window (0 to 1)."""
    state = b.py(READ_SCREEN)
    win_w, win_h = state["window"]
    return {a["ui_type"]: a["rect"][2] * a["rect"][3] / float(win_w * win_h)
            for a in state["areas"] if _on_screen(a, state["window"])}


def _largest(b):
    shown = _shown(b)
    return max(shown, key=shown.get) if shown else None


def _full_screen_names(b):
    """What the Editors list's Full Screen rows read, top to bottom."""
    names = [r.text for r in steps.editors_list(b).get("Full Screen", [])]
    steps.close_list(b)
    return names


def test_the_table_is_blenders_own_weighting(b):
    """The table above by Blender's own layout: the largest 3D view, unless it has less than
    half the room of the largest editor."""
    for name, layout in steps.blender_layouts(b).items():
        size = lambda a: a["rect"][2] * a["rect"][3]
        largest = max(layout["areas"], key=size)
        views = [a for a in layout["areas"] if a["type"] == "VIEW_3D"]
        view = max(views, key=size) if views else None
        main = view if view and size(view) * 2 >= size(largest) else largest
        assert MAIN[name][0] == main["ui_type"], "%s: by Blender's layout the main editor is %s" % (
            name, main["ui_type"])


def _main_test(name):
    def test(b):
        steps.switch_workspace(b, name)
        if b.one(text="Drawer", cls="SKToggleButton").get("v") == "1":
            steps.toggle(b, "Drawer")
        shown = _shown(b)
        assert list(shown) == [MAIN[name][0]], shown
        # It fills the screen (under the native rows, beside the right column).
        assert shown[MAIN[name][0]] >= 0.7, shown
    test.__name__ = "test_%s_main_editor_fills_the_screen" % name.lower().replace(" ", "_")
    return test


for _name in MAIN:
    _test = _main_test(_name)
    globals()[_test.__name__] = _test
del _name, _test


def test_scripting_has_the_3d_view_in_the_editors_list(b):
    """Scripting: the 3D view is one of the Editors list's Full Screen rows; a tap puts it full
    screen, and the way back is named "Text Editor" and brings the Text Editor back."""
    steps.switch_workspace(b, "Scripting")
    assert _largest(b) == "TEXT_EDITOR"
    steps.full_screen(b, "3D Viewport")
    assert _largest(b) == "VIEW_3D", _shown(b)
    names = _full_screen_names(b)
    assert "Text Editor" in names and names.count("3D Viewport") == 1 and \
        not [n for n in names if n.startswith("3D Viewport (")], names
    steps.full_screen(b, "Text Editor")
    assert _largest(b) == "TEXT_EDITOR", _shown(b)


def test_scripting_drawer_button_shows_the_console(b):
    """Scripting: the drawer's button shows the Python Console, with the Text Editor still the
    larger part of the screen."""
    steps.switch_workspace(b, "Scripting")
    if b.one(text="Drawer", cls="SKToggleButton").get("v") == "1":
        steps.toggle(b, "Drawer")
    steps.toggle(b, "Drawer")
    shown = _shown(b)
    steps.toggle(b, "Drawer")
    assert sorted(shown) == ["CONSOLE", "TEXT_EDITOR"], shown
    assert shown["CONSOLE"] >= 0.15, shown


def _way_back_test(name, other):
    def test(b):
        kind, label = MAIN[name]
        steps.switch_workspace(b, name)
        if b.one(text="Drawer", cls="SKToggleButton").get("v") == "1":
            steps.toggle(b, "Drawer")
        steps.full_screen(b, other)
        assert _largest(b) != kind, _shown(b)
        names = _full_screen_names(b)
        assert label in names, "the way back to the %s is not named: %r" % (label, names)
        if kind != "VIEW_3D":
            assert "3D Viewport" not in names, "%s has no 3D view: %r" % (name, names)
        steps.full_screen(b, label)
        assert _largest(b) == kind, _shown(b)
        time.sleep(0.2)
    test.__name__ = "test_%s_way_back_is_named_for_its_main_editor" % name.lower()
    return test


for _name, _other in (("Rendering", "Timeline"), ("Compositing", "Timeline"), ("Layout", "Timeline")):
    _test = _way_back_test(_name, _other)
    globals()[_test.__name__] = _test
del _name, _other, _test

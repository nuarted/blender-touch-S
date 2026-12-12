# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The -=S=- style's workspace, as the user asked on 12-06 after a test on the iPad: "Let's just
have it default to sculpt, and let's not even have any other options that you can select right
now. For right now, only sculpting interface in S." A fresh start is in the Sculpting workspace
(and Sculpt Mode), and its name at the top centre is the name alone: no menu of other workspaces.
(Touch and Classic keep their workspace switchers.)"""

import time

import sculpt_steps as s

STATE = ("_w = bpy.context.window\n"
         "result = [_w.workspace.name, bpy.context.mode, len(bpy.context.window_manager.windows)]\n")

OTHER_WORKSPACES = ("Model", "Modeling", "Layout", "Animation", "Shading", "Compositing",
                    "Rendering", "Scripting", "UV Editing", "Texture Paint", "Geometry Nodes")


def test_a_fresh_start_is_in_sculpting_and_offers_no_other_workspace(b):
    b.wait_until(lambda: b.py(STATE)[:2] == ["Sculpting", "SCULPT"],
                 what="Sculpting and Sculpt Mode", timeout=10.0)
    # (The name is a menu button since the More buttons, 12-09.)
    name = b.one(text="Sculpt", cls="GHOSTMenuButton")
    assert name.frame[1] < 80, name
    # The name offers no menu (a pull-down's menu is UIKit's own, outside the app's views on the
    # Mac: `bench.system_menu` reads it; with none it says so).
    try:
        items = [i["title"] for i in b.system_menu(name)]
    except AssertionError as e:
        if "menu" not in str(e) and "cannot reach" not in str(e):
            raise
        items = []
    offered = [t for t in items if t in OTHER_WORKSPACES]
    assert not items, "the workspace name offers a menu: %r (other workspaces %r)" % (items, offered)
    # A person's tap on it changes nothing.
    b.tap(name)
    time.sleep(0.6)
    assert b.py(STATE)[:2] == ["Sculpting", "SCULPT"]



test_a_fresh_start_is_in_sculpting_and_offers_no_other_workspace.style = s.SHARIT

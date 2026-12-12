# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The mode row where the workspace's main editor is not a 3D view (-=S=- interface, 12-10, the
master's ruling on the user's "the snaps, the compositing, whatever, the nothing up there seems to
work").

The row's transform group (Transform Orientation, Pivot Point, Snap, Proportional Editing) is the
3D view's header's and acts on the main 3D view. In Compositing (the node editor), Rendering (the
Image Editor) and Scripting (the Text Editor) it has nothing to act on: it is gone there, and every
control the row still has does something when tapped. Nothing is lost: the node editor's own Snap,
on the right of its header as in Blender's (`NODE_HT_header`), switches the node editor's snapping.
And back in a 3D workspace the group is there again and its Snap works."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import workspace_steps as steps  # noqa: E402

GROUPS = ("mode-row.left", "mode-row.edit", "mode-row.gp-edit", "mode-row.paint",
          "mode-row.options", "mode-row.transform", "mode-row.view")
OTHER = ("Compositing", "Rendering", "Scripting")

MAIN = ("_a = max(bpy.context.window.screen.areas, key=lambda a: a.width * a.height)\n"
        "result = _a.type")

# What a control of the row could change: the 3D view's and the main editor's settings.
STATE = r"""
_ts = bpy.context.scene.tool_settings
_d = {}
for _k in ('use_snap', 'snap_elements', 'use_proportional_edit', 'use_proportional_edit_objects',
           'transform_pivot_point', 'use_snap_node', 'use_snap_uv'):
    if hasattr(_ts, _k):
        _v = getattr(_ts, _k)
        _d[_k] = sorted(_v) if isinstance(_v, set) else _v
_d['orientation'] = bpy.context.scene.transform_orientation_slots[0].type
for _a in bpy.context.window.screen.areas:
    _s = _a.spaces.active
    if _a.type == 'NODE_EDITOR':
        _d['node'] = (_s.overlay.show_overlays, _s.show_gizmo, getattr(_s, 'show_backdrop', None),
                      _s.pin)
    elif _a.type == 'IMAGE_EDITOR':
        _d['image'] = (_s.mode, _s.overlay.show_overlays, _s.show_gizmo)
    elif _a.type == 'TEXT_EDITOR':
        _d['text'] = (_s.show_line_numbers, _s.show_word_wrap, _s.show_syntax_highlight)
result = _d
"""


def _row_controls(b):
    """The controls a person can reach in the mode row's groups."""
    out = []
    for g in GROUPS:
        for grp in b.find(ident=g, shown=False):
            if grp.visible[2] <= 0:
                continue
            for v in b.find(cls="SK*", inside=grp, refresh=False):
                if v.cls in ("SKButton", "SKToggleButton", "SKPullDownButton") and v.reachable:
                    out.append((g, v))
    return out


def _views(b):
    """Every view's class and place now: what a tap opened shows as something new."""
    return {(v.cls, tuple(round(x) for x in v.frame)) for v in b.find(cls="*") if v.visible[2] > 0}


def _close(b):
    b.key("ESC")
    time.sleep(0.5)


def _transform_shown(b):
    return [v for v in b.find(ident="mode-row.transform", shown=False) if v.visible[2] > 0]


def test_no_transform_group_where_the_main_editor_is_not_a_3d_view(b):
    b.reset()
    try:
        for name in OTHER:
            steps.switch_workspace(b, name)
            main = b.py(MAIN)
            assert main != "VIEW_3D", "%s's main editor is a 3D view here" % name
            b.wait_until(lambda: not _transform_shown(b), timeout=4.0,
                         what="no transform group in %s (main editor %s)" % (name, main))
            assert not [v for g, v in _row_controls(b) if g == "mode-row.transform"]
            b.picture("mode_row_other_%s" % name)
            # Every control the row still has does something: a setting changes, or something
            # opens.
            for group, v in _row_controls(b):
                label = v.get("l") or v.get("t") or v.get("id") or ""
                before, views = b.py(STATE), _views(b)
                b.tap(v)
                time.sleep(0.8)
                changed = b.py(STATE) != before
                opened = bool(_views(b) - views)
                print("%s: %s %r: %s" % (name, group, label,
                                         "changes" if changed else "opens" if opened else
                                         "NOTHING"))
                assert changed or opened, "%s: the row's %r does nothing" % (name, label)
                if opened and not changed:
                    _close(b)
                elif changed:
                    b.tap(v)  # (A switch put back.)
                    time.sleep(0.5)
    finally:
        steps.switch_workspace(b, "Layout")


def test_the_node_editors_own_snap_switches_its_snapping(b):
    """Nothing lost: Compositing's node editor keeps Blender's Snap, on the right of its own
    header."""
    b.reset()
    try:
        steps.switch_workspace(b, "Compositing")
        b.wait_until(lambda: not _transform_shown(b), timeout=4.0, what="no group in Compositing")
        # (With the transform group gone, a Snap a touch reaches is the node editor's.)
        snaps = [v for v in b.find(text="Snap", cls="SKToggleButton") if v.reachable]
        assert snaps, "no Snap of the node editor's own in Compositing"
        before = b.py("result = bpy.context.scene.tool_settings.use_snap_node")
        b.tap(snaps[0])
        b.wait_until(lambda: b.py("result = bpy.context.scene.tool_settings.use_snap_node")
                     != before, timeout=4.0, what="the node editor's Snap switched")
        b.tap(snaps[0])
        b.wait_until(lambda: b.py("result = bpy.context.scene.tool_settings.use_snap_node")
                     == before, timeout=4.0, what="the node editor's Snap switched back")
    finally:
        steps.switch_workspace(b, "Layout")


def test_back_in_a_3d_workspace_the_group_is_there_and_its_snap_works(b):
    b.reset()
    steps.switch_workspace(b, "Compositing")
    b.wait_until(lambda: not _transform_shown(b), timeout=4.0, what="no group in Compositing")
    steps.switch_workspace(b, "Layout")
    b.wait_until(lambda: _transform_shown(b), timeout=4.0, what="the group back in Layout")
    snap = b.one(text="Snap", cls="SKToggleButton", inside=_transform_shown(b)[0])
    before = b.py("result = bpy.context.scene.tool_settings.use_snap")
    b.tap(snap)
    b.wait_until(lambda: b.py("result = bpy.context.scene.tool_settings.use_snap") != before,
                 timeout=4.0, what="Layout's Snap switched")
    b.tap(snap)
    time.sleep(0.5)

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's glass groups take the tool column section's shape, squared off with rounded corners,
not the full-round capsule (the user, 12-09, with a picture: the toolbox button's section
circled green, the top bar's and the mode row's groups red: "I want the look of the one that's
circled in green, where it's more squared off and just kind of with rounded corners").

One constant, `SKSectionCornerRadius` (15 pt, `SKGlass.h`), shape `SKGlassShapeSection`: the
tool column's sections, the top row's groups and the workspace button, the mode row's groups,
the right column, Undo and Redo's group, the editors' header groups and the drawer's bars, the
Adjust Last Operation, report and job capsules, the modal header text. What is lit inside a
group keeps corners concentric with it: the group's radius less the inset (15 - 3 = 12 in a
3 pt padded group). Every radius here is the kit's own read (`-[SKGlassView
effectiveCornerRadius]`, the system's `effectiveRadiusForCorner:`), the views dump's "cr".

Left as they are (Apple's own controls and patterns): the puck and its dot, Properties' scene
tab strip (Apple's capsule strip), the key hints capsule, switches, sliders, segmented controls,
search fields, menus and popovers."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import workspace_steps as steps  # noqa: E402

R = 15.0     # SKSectionCornerRadius
INNER = 12.0  # R less a 3 pt group's inset
EDIT = ("bpy.context.view_layer.objects.active = bpy.data.objects['Cube']\n"
        "bpy.ops.object.mode_set(mode='EDIT')\nresult = bpy.context.mode")
# (Glass that is not a group of the chrome: Apple's own patterns, kept as they are.)
LEFT_AS_THEY_ARE = ("SKPuck", "SHSceneStrip")
LEFT_IDS = ("key hints",)


def _chain(v, views):
    out, p = [], v["p"]
    while p >= 0:
        out.append(views[p])
        p = views[p]["p"]
    return out


def _groups(b):
    """The chrome's glass groups showing: SKGlassView not a button's own glass, not in a menu or
    popover, not one of Apple's patterns left as they are, at least 28 pt each way."""
    views = b.views()
    out = []
    for v in views:
        if v["c"] != "SKGlassView" or v["vis"][2] <= 0 or v["vis"][3] <= 0 or "cr" not in v:
            continue
        if min(v["f"][2], v["f"][3]) < 28.0 or v.get("id") in LEFT_IDS:
            continue
        up = _chain(v, views)
        names = [w["c"] for w in up]
        if up and up[0]["c"].startswith("SK") and up[0]["c"].endswith("Button"):
            continue
        if any(n in LEFT_AS_THEY_ARE for n in names) or any(
                n.startswith(("SKOverlay", "SKPopover", "SKMenu", "UIPopover", "_UI"))
                for n in names):
            continue
        out.append(v)
    return out


def _button_glass(b, button):
    """An SKButton's own glass's corners (the dump's "gcr")."""
    views = b.views()
    now = views[b._now(button, views)]
    assert "gcr" in now, "%r has no glass of its own" % (button,)
    return {"cr": now["gcr"], "f": now["f"]}


def _all_section(b, what, least):
    groups = _groups(b)
    assert len(groups) >= least, "%s: only %d glass groups showing: %r" % (what, len(groups), groups)
    off = [(g.get("id") or g.cls, [round(x) for x in g["f"]], g["cr"]) for g in groups
           if abs(g["cr"] - R) > 0.5]
    assert not off, "%s: glass groups not at the section's %.0f pt corners: %r" % (what, R, off)


def test_the_chromes_groups_have_the_sections_corners_in_object_mode(b):
    """The top row's groups, the mode row's groups, the tool column's sections, the right column
    and Undo and Redo's group: 15 pt, none a capsule."""
    b.reset()
    time.sleep(1.0)
    _all_section(b, "Object Mode", 6)
    ws = _button_glass(b, b.one(ident="workspace"))
    assert abs(ws["cr"] - R) <= 0.5, "the workspace button's glass: %.1f pt, not %.0f" % (ws["cr"], R)


def test_a_lit_button_in_a_group_is_concentric_with_it(b):
    """Edit Mode: the select-mode group's lit Vertex button and the column's lit tool: their
    glass's corners are the group's less its 3 pt inset, not round."""
    b.reset()
    assert b.py(EDIT) == "EDIT_MESH"
    time.sleep(1.0)
    _all_section(b, "Edit Mode", 6)
    views = b.views()
    lit = [v for v in views if v["c"] in ("SKButton", "SKToggleButton") and v["vis"][2] > 0
           and (v.get("v") == "1" or v.get("sel"))]
    in_groups = []
    for v in lit:
        group = next((w for w in _chain(v, views) if w["c"] == "SKGlassView"), None)
        if group is not None and abs(group.get("cr", 0) - R) <= 0.5:
            in_groups.append(v)
    names = [v.get("l") or v.get("t") for v in in_groups]
    assert "Vertex" in names and "Select Box" in names, (
        "the lit Vertex button and the lit Select Box tool are not inside groups: %r" % names)
    for v in in_groups:
        side = min(v["f"][2], v["f"][3])
        assert "gcr" in v, "%r: no glass of its own read" % (v,)
        assert abs(v["gcr"] - INNER) <= 0.6 and v["gcr"] < side / 2 - 2, (
            "%r: its lit glass's corners are %.1f pt (%.0f pt tall), not %.0f" % (
                v, v["gcr"], side, INNER))

def test_the_drawers_bars_and_header_groups_have_the_sections_corners(b):
    b.reset()
    try:
        steps.toggle(b, "Drawer")
        b.wait_for(ident="drawer.bar", timeout=8.0)
        time.sleep(1.0)
        _all_section(b, "drawer open", 6)
        headers = [v for v in b.find(cls="SKGlassView") if (v.get("id") or "").startswith("header:")]
        assert headers, "no header group in the drawer's bar"
        # The bar's own glass buttons (its name, its editor's button, the sidebar's): each is a
        # group of its own, at the section's corners.
        bar = b.one(ident="drawer.bar")
        views = b.views()
        own = [v for v in b.find(cls="SKButton", inside=bar)
               if not any(w["c"] == "SKGlassView" for w in _chain(v, views))]
        assert own, "no glass button of the drawer's bar's own"
        for v in own:
            g = _button_glass(b, v)
            assert abs(g["cr"] - R) <= 0.5, "the drawer bar's %r: %.1f pt corners, not %.0f" % (
                v, g["cr"], R)
    finally:
        if b.find(ident="drawer.bar"):
            steps.toggle(b, "Drawer")

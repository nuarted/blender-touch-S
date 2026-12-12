# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Grease Pencil keyframing in Touch: the channel list's rename field (editors, 12-09; the audit
`notes/editors-gp-keyframing-audit-1209.md`, item 4, from the user's tester: "it still looks
like it's using the Blender interface for some of it... He was setting up keyframes").

The 2D Animation template (Blender's `bl_app_templates_system/2D_Animation`): its Dope Sheet in
Grease Pencil mode is in the drawer, one row a layer ("Lines", "Fills" under the object
"Stroke"). The rename field (a double tap on a row's name, `anim.channels_rename`) is 44 pt high,
Apple's least touch target (it was 28 pt: the name's height and 2 pt)."""

import time

import layout_check

CHANNEL = "SHAnimChannelRowView"
TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\n"
FACTORY = "bpy.ops.wm.read_homefile(app_template='')\n"


def _template(b):
    """The 2D Animation template, its drawer open on its Dope Sheet (Grease Pencil mode)."""
    b.py(TEMPLATE, window=False, timeout=60.0)
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "PAINT_GREASE_PENCIL",
                 timeout=20.0, what="the 2D Animation template in Draw Mode")
    time.sleep(1.5)
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(text="Fills", cls=CHANNEL, timeout=8.0)
    time.sleep(0.8)


def _close_template(b):
    """Blender's general template again (the template chosen is kept for the next new file)."""
    b.py(FACTORY, window=False, timeout=60.0)
    time.sleep(1.0)


def _on_name(b, name):
    """A point on a row's name (left of its toggles)."""
    x, y, w, h = b.one(text=name, cls="SKLabel").frame
    return (x + min(w, 60.0) * 0.5, y + h * 0.5)


def test_the_layer_rename_field_is_44_points_high(b):
    """A double tap on a layer's name opens the native rename field over it, 44 pt high and
    centred on the row (no "small" finding); a tap on another row ends it, the name kept."""
    try:
        _template(b)
        row = b.one(text="Fills", cls=CHANNEL)
        b.double_tap(_on_name(b, "Fills"))
        field = b.wait_for(ident="anim channels rename")
        assert field.text == "Fills", field.text
        x, y, w, h = field.frame
        assert h >= 43.5, "the rename field is %.1f pt high" % h
        mid = row.frame[1] + row.frame[3] * 0.5
        assert abs((y + h * 0.5) - mid) <= 3.0, (field, row)
        small = [f for f in layout_check.findings(b.views())
                 if f[0] == "small" and "anim channels rename" in f[1]]
        assert not small, small
        b.tap(_on_name(b, "Stroke"))
        b.wait_gone(ident="anim channels rename")
        assert b.py("result = sorted(l.name for l in bpy.context.object.data.layers)") == [
            "Fills", "Lines"]
    finally:
        _close_template(b)

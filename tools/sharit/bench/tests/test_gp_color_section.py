# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Grease Pencil's brush Color in the Properties' Tool tab (Blender's
`VIEW3D_PT_tools_grease_pencil_brush_mixcolor` and its Palette sub-panel, and the Vertex Paint
mode's colour panels, `space_view3d_toolbar.py`): the wheel (`template_color_picker`) takes its
own height, so no other row lies over it, and the palette's swatches are whole at the panel's
width (the user, 12-08, on the iPad: "the color menus are all overlapping ... I can't navigate
anything"; the palette's last column was cut).
"""

import time

TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\nresult = 1"
VERTEX = ("bpy.context.tool_settings.gpencil_paint.color_mode = 'VERTEXCOLOR'\n"
          "result = 1")
MODE = "bpy.ops.object.mode_set(mode=%r)\nresult = bpy.context.mode"


def _tool_tab(b):
    if not b.dock_tabs():
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Tool", cls="SKTabButton"))
    time.sleep(0.8)


def _host(b):
    hosts = [h for h in b.find(cls="SHPanelHost") if h.visible[2] > 200]
    assert hosts, "no panel host in sight"
    return max(hosts, key=lambda h: h.visible[2] * h.visible[3])


def _picker(b):
    return b.scroll_to(_host(b), cls="SKInlineColorPicker")


def _inside(inner, outer, slack=0.5):
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return (ix >= ox - slack and iy >= oy - slack and ix + iw <= ox + ow + slack and
            iy + ih <= oy + oh + slack)


def _overlap(a, c):
    ax, ay, aw, ah = a
    cx, cy, cw, ch = c
    w = min(ax + aw, cx + cw) - max(ax, cx)
    h = min(ay + ah, cy + ch) - max(ay, cy)
    return w > 1.0 and h > 1.0


def _over_the_wheel(b):
    """Controls of the panel lying over the wheel (neither in it nor holding it), and the
    picker's own parts lying outside it; all read from one snapshot once the panel is still."""
    picker = _picker(b)
    host = _host(b)
    b.wait_still(host)
    views = b.views()
    hx, hy, hw, hh = [v for v in views if v["a"] == host["a"]][0].frame
    picker = [v for v in views if v["a"] == picker["a"]][0]
    p = picker.frame
    outside = [v for v in views if v.cls in ("SKColorWheel", "SKColorStrip") and
               v["vis"][2] > 0 and _overlap(v.frame, p) and not _inside(v.frame, p)]
    found = list(outside)
    for v in views:  # (shown ones in the panel: a hidden row keeps a frame)
        f = v.frame
        if (v["vis"][2] <= 0 or v["vis"][3] <= 0 or not _inside(f, (hx, hy, hw, hh), 2.0) or
                v in outside):
            continue
        if not v.cls.startswith("SK") or v["a"] == picker["a"]:
            continue
        if f[2] <= 0 or f[3] <= 0 or _inside(f, p) or _inside(p, f):
            continue
        if _overlap(f, p):
            found.append(v)
    return picker, found


def _cut_swatches(b, palette=True):
    """The palette's swatches (44 pt) in sight cut at the panel's side."""
    host = _host(b)
    if not palette:
        return []
    b.scroll_to(host, text="Palette", cls="SKSectionHeader")
    for _ in range(2):  # (on, so the grid's lines are in sight)
        x, y, w, h = host.visible
        b.drag((x + w / 2, y + h * 0.7), (x + w / 2, y + h * 0.4), ms=350, end_hold_ms=250)
        b.wait_still(host)
    swatches = [v for v in b.find(cls="SKColorSwatch", inside=_host(b))
                if abs(v.frame[2] - 44.0) < 1.0 and abs(v.frame[3] - 44.0) < 1.0]
    assert len(swatches) >= 6, "no palette in sight: %r" % swatches
    return [v for v in swatches if v.visible[3] > 40.0 and abs(v.frame[2] - v.visible[2]) > 0.6]


def _check(b, what, palette=True):
    picker, over = _over_the_wheel(b)
    b.picture("gp_color_" + what.replace(" ", "_"))
    faults = []
    if picker.frame[3] < 150.0:
        faults.append("the wheel's row is %.0f pt tall" % picker.frame[3])
    if over:
        faults.append("over the wheel: %r" % over)
    cut = _cut_swatches(b, palette)
    if cut:
        faults.append("swatches cut: %r" % cut)
    assert not faults, "%s: %s" % (what, "; ".join(faults))


def test_grease_pencil_draw_colors_wheel_has_its_room_and_the_palette_is_whole(b):
    b.reset()
    b.py(TEMPLATE, timeout=60.0)
    b.py(VERTEX)
    _tool_tab(b)
    _check(b, "draw mode")


def test_grease_pencil_vertex_paint_colors_wheel_has_its_room_and_the_palette_is_whole(b):
    b.reset()
    b.py(TEMPLATE, timeout=60.0)
    assert b.py(MODE % "VERTEX_GREASE_PENCIL") == "VERTEX_GREASE_PENCIL"
    _tool_tab(b)
    _check(b, "vertex paint")


def test_texture_paint_colors_wheel_has_its_room(b):
    """The same wheel in Texture Paint's brush Color (the default file's cube)."""
    b.reset()
    assert b.py(MODE % "TEXTURE_PAINT") == "PAINT_TEXTURE"
    _tool_tab(b)
    _check(b, "texture paint", palette=False)


def test_vertex_paint_colors_wheel_has_its_room(b):
    """And in the mesh's Vertex Paint."""
    b.reset()
    assert b.py(MODE % "VERTEX_PAINT") == "PAINT_VERTEX"
    _tool_tab(b)
    _check(b, "mesh vertex paint", palette=False)


SCULPT_PAINT = """
bpy.ops.object.mode_set(mode='SCULPT')
_w = bpy.context.window
_a = next(a for a in _w.screen.areas if a.type == 'VIEW_3D')
with bpy.context.temp_override(window=_w, area=_a,
                               region=next(r for r in _a.regions if r.type == 'WINDOW')):
    bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',
        relative_asset_identifier="brushes/essentials_brushes-mesh_sculpt.blend/Brush/Paint Hard")
result = [bpy.context.mode, bpy.context.tool_settings.sculpt.brush.name]
"""


def test_sculpt_paint_brush_colors_wheel_has_its_room(b):
    """And in Sculpt Mode with the Paint Hard brush (its Color: the same wheel)."""
    b.reset()
    assert b.py(SCULPT_PAINT, timeout=30.0) == ["SCULPT", "Paint Hard"]
    _tool_tab(b)
    _check(b, "sculpt paint", palette=False)


WIDE = "bpy.context.preferences.view.ui_scale = %r\nresult = 1"


def test_grease_pencil_draw_colors_wheel_fits_a_wider_panel(b):
    """A wider panel (as copy 1's, 12-09: the picker 270 pt wide): the wheel keeps its cap and
    the picker is as tall as what it holds (it ran 11 pt up over the row above)."""
    b.reset()
    b.py(TEMPLATE, timeout=60.0)
    b.py(VERTEX)
    b.py(WIDE % 0.85)
    try:
        time.sleep(1.0)
        _tool_tab(b)
        picker, over = _over_the_wheel(b)
        b.picture("gp_color_wide")
        assert picker.frame[2] > 262.0, "the panel is not wider than the cap needs: %r" % (
            picker.frame,)
        assert not over, "over the wheel, or the wheel outside its picker: %r" % over
    finally:
        b.py(WIDE % 1.0)

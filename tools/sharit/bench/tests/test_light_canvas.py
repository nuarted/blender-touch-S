# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Over a light canvas the controls' glass stays dark (the user, 12-08, with a picture of the
iPad: in the 2D Animation template, Grease Pencil's white canvas, the Liquid Glass controls turned
light and their white icons vanished), lit as in modeling: the blue and the yellow, no orange any
more (the user, 12-09: "exactly the way it does in modeling, but just with the darker interface
elements").

The state (`SKTheme.lightCanvas`, the trait `SKLightCanvasTrait` on every window) comes from what
the main editor draws behind the controls (`sharit_touch_layout.mm`, `main_canvas_luminance`): in
the template, Material Preview with the scene's world, a 0.95 white. The bench's view list gives
each window's trait (`lc`).

The look is read from the app's own picture of its window (`b.picture`): in the tool column, the
icon of a tool not in use against its glass, and the icon of the tool in use against its fill,
over the white canvas and over the default file's dark viewport. Icons need 3:1 (WCAG 1.4.11).
The bench's glass is the Mac's: it does not turn light over a white backdrop as the iPad's does,
so the picture shows the tint and the colours, not the system's adaptation."""

import time

TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\nresult = 1"


def _state(b):
    b.views()
    return {w["c"]: w.get("lc") for w in b.windows}


def _lum(rgb):
    def lin(c):
        c = c / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    r, g, bl = (lin(c) for c in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * bl


def _ratio(a, c):
    hi, lo = max(a, c), min(a, c)
    return (hi + 0.05) / (lo + 0.05)


def _contrast(b, pic, view, inset):
    """The icon's contrast with what is behind it in a tool button: the behind read in the
    middles of the button's edges `inset` pt in, the icon as the 10th most contrasting of the
    pixels in the button's middle half."""
    s = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    ox, oy = b.screen[0], b.screen[1]

    def px(px_, py_):
        return b.picture_rgb(pic, int((px_ - ox) * s), int((py_ - oy) * s))
    behind = sorted(_lum(px(*p)) for p in ((x + inset, y + h / 2), (x + w - inset, y + h / 2),
                                            (x + w / 2, y + inset), (x + w / 2, y + h - inset)))
    back = (behind[1] + behind[2]) / 2.0
    lums = []
    for i in range(24):
        for j in range(24):
            lums.append(_lum(px(x + w * (0.25 + 0.5 * i / 23.0), y + h * (0.25 + 0.5 * j / 23.0))))
    ratios = sorted((_ratio(l, back) for l in lums), reverse=True)
    return ratios[9], back


def _tools(b):
    used = b.one(ident="builtin.brush", cls="SKButton")
    other = b.one(ident="builtin.cursor", cls="SKButton")
    return used, other


def test_the_light_canvas_is_on_in_the_2d_template_and_off_in_the_default_file(b):
    b.reset()
    b.wait_until(lambda: set(_state(b).values()) == {0}, timeout=5.0,
                 what="no light canvas in the default file (%r)" % _state(b))
    b.py(TEMPLATE, timeout=60.0)
    b.wait_until(lambda: set(_state(b).values()) == {1}, timeout=8.0,
                 what="the light canvas on every window in the 2D template (%r)" % _state(b))
    b.reset()
    b.wait_until(lambda: set(_state(b).values()) == {0}, timeout=8.0,
                 what="the light canvas off again in the default file (%r)" % _state(b))


def test_tool_icons_read_on_their_glass_over_the_white_canvas_and_the_dark_viewport(b):
    found = {}
    for name, setup in (("white canvas", TEMPLATE), ("dark viewport", None)):
        b.reset()
        if setup:
            b.py(setup, timeout=60.0)
        else:
            # (The default file's 3D view, in Draw Mode's tools: a Grease Pencil object.)
            b.py("bpy.ops.object.grease_pencil_add(type='STROKE')\n"
                 "bpy.ops.object.mode_set(mode='PAINT_GREASE_PENCIL')\nresult = 1")
        time.sleep(2.0)
        b.wait_for(ident="builtin.brush", cls="SKButton", timeout=8.0)
        time.sleep(1.0)
        used, other = _tools(b)
        pic = _picture(b, "light_canvas_" + name.replace(" ", "_"))
        found[name] = {"in use": _contrast(b, pic, used, 6.0),
                       "not in use": _contrast(b, pic, other, 2.0)}
    bad = {(n, k): v for n, d in found.items() for k, v in d.items() if v[0] < 3.0}
    assert not bad, "icons under 3:1 against what is behind them: %r (all: %r)" % (bad, found)



def _picture(b, name):
    """A picture, asked again once if none came (a busy bench can miss one)."""
    try:
        return b.picture(name)
    except Exception:  # (bench.BenchError: "no picture came")
        time.sleep(1.0)
        return b.picture(name, timeout=20.0)


def _fill_rgb(b, pic, view, inset=6.0):
    """The tool button's fill: the middle colour of the middles of its edges, `inset` pt in."""
    s = b.picture_scale(pic, b.screen[2])
    x, y, w, h = view.frame
    ox, oy = b.screen[0], b.screen[1]
    pts = ((x + inset, y + h / 2), (x + w - inset, y + h / 2), (x + w / 2, y + inset),
           (x + w / 2, y + h - inset))
    px = sorted((b.picture_rgb(pic, int((u - ox) * s), int((v - oy) * s)) for u, v in pts),
                key=sum)
    return tuple((px[1][i] + px[2][i]) / 2.0 for i in range(3))


def test_the_tool_in_use_is_lit_blue_as_in_modeling_over_the_white_canvas(b):
    """Over a light canvas the tool in use is lit as in modeling (the user, 12-09: the 2D view
    "exactly the way it does in modeling, but just with the darker interface elements"): its key
    is the lit row's blue on the dark glass, no orange; its icon 3:1 at least."""
    found = {}
    for name, setup in (("white canvas", TEMPLATE), ("dark viewport", None)):
        b.reset()
        if setup:
            b.py(setup, timeout=60.0)
        else:
            b.py("bpy.ops.object.grease_pencil_add(type='STROKE')\n"
                 "bpy.ops.object.mode_set(mode='PAINT_GREASE_PENCIL')\nresult = 1")
        b.wait_for(ident="builtin.brush", cls="SKButton", timeout=8.0)
        time.sleep(1.5)
        used, _other = _tools(b)
        pic = _picture(b, "light_canvas_lit_" + name.replace(" ", "_"))
        found[name] = (_fill_rgb(b, pic, used), _contrast(b, pic, used, 6.0)[0])
    (r, g, bl), icon = found["white canvas"]
    assert bl > r + 15 and bl > g, "the tool in use's fill is not blue over the white canvas: %r" % (
        found,)
    assert r < 120, "the fill is light, not on dark glass: %r" % (found,)
    dark = found["dark viewport"][0]
    assert all(abs(c - d) < 30 for c, d in zip((r, g, bl), dark)), (
        "the fill over the white canvas differs from modeling's: %r" % (found,))
    assert icon >= 3.0, "the icon is %.1f:1 on its fill" % icon

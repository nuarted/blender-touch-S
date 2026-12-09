# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Viewport Shading's popover (Blender's `VIEW3D_PT_shading`, its Lighting panel's
`template_icon_view` of `studio_light`, `space_view3d.py`) shows each preview whole, fits what it
holds, and its switches' names whole, in each shading type.

The user's iPad, 12-06: the environment maps' spheres showed as thin strips, the popover was cut
at the bottom (Compositor), and "Scene Lights" was cut by its switch."""

import time

import test_header_hold as hold

SHADING = ("w = bpy.context.window\n"
           "a = max([a for a in w.screen.areas if a.type == 'VIEW_3D'], key=lambda a: a.width * a.height)\n"
           "s = a.spaces.active.shading\n")
MIN_PREVIEW = 64.0


def _open(b, setup, shows="Lighting"):
    b.reset()
    b.py(SHADING + setup)
    time.sleep(0.6)
    hold.open_options(b, "Shading")
    b.wait_for(text=shows, timeout=6.0)
    time.sleep(1.0)  # (The previews are made, and the popover follows its rows.)


def _label_whole(b, text):
    """The label's own width (its text's) fits its frame."""
    for v in b.find(text=text, cls="UILabel"):
        need = b.py(b._OBJC + "_s = _msg(ctypes.c_void_p(%d), b'intrinsicContentSize', restype=_Rect)\n"
                    "result = [_s.x, _s.y]" % int(v["a"], 16))
        # (`_Rect` read as a size: its first two fields.)
        return need[0] <= v.frame[2] + 0.5, need[0], v.frame[2]
    return None


def _check(b, what, previews):
    faults = []
    cells = [v for v in b.find(cls="SKPreviewTileCell") if v.visible[2] > 1]
    if previews and not cells:
        faults.append("%s: no previews shown" % what)
    for c in cells:
        x, y, w, h = c.frame
        if w < MIN_PREVIEW or h < w:
            faults.append("%s: a preview %.0f x %.0f (not a whole square of %d pt and its name)" % (what, w, h, MIN_PREVIEW))
        if c.visible[3] < h - 0.5:
            faults.append("%s: a preview cut to %.0f of its %.0f points" % (what, c.visible[3], h))
    try:
        hold._popover_fits(b, what)
    except AssertionError as e:
        faults.append(str(e))
    return faults


def test_material_preview_shows_whole_environment_previews_and_fits(b):
    _open(b, "s.type = 'MATERIAL'\ns.use_scene_world = False\n")
    faults = _check(b, "Material Preview", True)
    whole = _label_whole(b, "Scene Lights")
    if whole and not whole[0]:
        faults.append("Scene Lights needs %.0f points, has %.0f" % whole[1:])
    assert not faults, "; ".join(faults)


def test_rendered_fits_and_names_its_switches_whole(b):
    _open(b, "s.type = 'RENDERED'\n")
    faults = _check(b, "Rendered", False)
    whole = _label_whole(b, "Scene Lights")
    if whole and not whole[0]:
        faults.append("Scene Lights needs %.0f points, has %.0f" % whole[1:])
    assert not faults, "; ".join(faults)


def test_solid_studio_and_matcap_previews_are_whole(b):
    faults = []
    for light in ("STUDIO", "MATCAP"):
        _open(b, "s.type = 'SOLID'\ns.light = %r\n" % light)
        faults += _check(b, "Solid " + light, True)
    assert not faults, "; ".join(faults)


def test_wireframe_fits(b):
    _open(b, "s.type = 'WIREFRAME'\n", shows="Color")  # (No Lighting in Wireframe.)
    faults = _check(b, "Wireframe", False)
    assert not faults, "; ".join(faults)

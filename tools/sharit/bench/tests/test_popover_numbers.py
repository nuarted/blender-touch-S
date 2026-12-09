# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A number field in a header's popover takes a value typed on the number pad, by touch.

SHARiT shows one popover at a time, as Apple asks (SKPopover). The number pad was a popover of its
own: opened from a field in a header's popover it replaced that popover, the field went with it,
and Done wrote nothing (seen 11-30 in Adjust Last Operation, the same in every header popover).
The pad now takes the popover's place over its content and gives it back when it ends."""

import time

import test_header_hold as hold

TS = "result = bpy.context.scene.tool_settings."


def _popover(b, name, holds):
    hold.open_options(b, name)  # (A tap, or a hold on the popover's switch.)
    b.wait_for(text=holds)
    time.sleep(0.4)
    return b.first(cls="SKPopoverContainer")


def _typed(b, box, field_text, digits):
    """Scrolls the popover to the field, as a person does when it is below the fold, and types."""
    field = b.scroll_to(b.first(cls="SKScrollView", inside=box), text=field_text,
                        cls="SKNumberField", inside=box)
    b.type_number(field, digits)


def test_proportional_size_in_the_3d_views_proportional_popover(b):
    """The 3D view's Proportional Editing options (Blender: `VIEW3D_PT_proportional_edit`,
    `tool_settings.proportional_distance`, "Proportional Size")."""
    box = _popover(b, "Proportional Editing options", "Proportional Size")
    _typed(b, box, "Proportional Size", "3")
    b.wait_until(lambda: abs(b.py(TS + "proportional_distance") - 3.0) < 1e-4,
                 what="Proportional Size 3 (it is %r)" % b.py(TS + "proportional_distance"))
    # The popover is there again, with its field.
    b.wait_for(text="Proportional Size", cls="SKNumberField")


V3D = ("_a = max((a for a in bpy.context.screen.areas if a.type == 'VIEW_3D'), "
       "key=lambda a: a.width * a.height)\n_s = _a.spaces.active\n")


def test_wireframe_threshold_in_the_3d_views_overlays(b):
    """Viewport Overlays (Blender: `VIEW3D_PT_overlay_geometry`, `overlay.wireframe_threshold`,
    "Wireframe Threshold")."""
    box = _popover(b, "Overlays", "Viewport Overlays")
    _typed(b, box, "Wireframe Threshold", "0.5")
    b.wait_until(lambda: abs(b.py(V3D + "result = _s.overlay.wireframe_threshold") - 0.5) < 1e-4,
                 what="Wireframe Threshold 0.5 (it is %r)" % b.py(V3D + "result = _s.overlay.wireframe_threshold"))
    b.wait_for(text="Wireframe Threshold", cls="SKNumberField")


def test_xray_opacity_in_the_3d_views_shading_options(b):
    """Viewport Shading (Blender: `VIEW3D_PT_shading_options`, `shading.xray_alpha`,
    "X-Ray Opacity" in Solid)."""
    box = _popover(b, "Shading", "Lighting")
    _typed(b, box, "X-Ray Opacity", "0.25")
    b.wait_until(lambda: abs(b.py(V3D + "result = _s.shading.xray_alpha") - 0.25) < 1e-4,
                 what="X-Ray Opacity 0.25 (it is %r)" % b.py(V3D + "result = _s.shading.xray_alpha"))
    b.wait_for(text="X-Ray Opacity", cls="SKNumberField")


def test_rotation_increment_in_the_3d_views_snapping(b):
    """Snapping (Blender: `VIEW3D_PT_snapping`, `tool_settings.snap_angle_increment_3d`,
    "Rotation Increment", an angle in degrees)."""
    box = _popover(b, "Snapping", "Snap Target")
    _typed(b, box, "Rotation Increment", "10")
    want = 10.0 * 3.141592653589793 / 180.0
    b.wait_until(lambda: abs(b.py(TS + "snap_angle_increment_3d") - want) < 1e-4,
                 what="Rotation Increment 10 degrees (it is %r rad)" % b.py(TS + "snap_angle_increment_3d"))
    b.wait_for(text="Rotation Increment", cls="SKNumberField")

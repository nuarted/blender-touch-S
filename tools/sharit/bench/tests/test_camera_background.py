# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A camera's background image folds as Blender keeps it: each image's own `show_expanded`
(`properties_data_camera.py`, `DATA_PT_camera_background_image`: `row.prop(bg,
"show_expanded", ...)` and its rows only `if bg.show_expanded`). A new image is expanded
(`BKE_camera_background_image_new`: `CAM_BGIMG_FLAG_EXPANDED`).

In Touch the image's section ("Background Image") is a layout panel bound to that property
(`"open_prop": "show_expanded"`, the description's third kind of section state): its header
shows the property, a tap on it sets the property, and the
property set elsewhere shows at the section's next build. Before, the section kept a state of
its own, lost at every file load and blind to Blender's.
"""

import time

# The test's own camera: in the whole set the factory scene's 'Camera' was once not there (a
# KeyError), so the test does not depend on it.
CAM = "SHARiT bench camera"
SETUP = ("import bpy\n"
         "cam = bpy.data.objects.new(%r, bpy.data.cameras.new(%r))\n"
         "bpy.context.scene.collection.objects.link(cam)\n" % (CAM, CAM) +
         "bpy.ops.object.select_all(action='DESELECT')\n"
         "cam.select_set(True)\n"
         "bpy.context.view_layer.objects.active = cam\n"
         "cam.data.show_background_images = True\n"
         "cam.data.background_images.new()\n"
         "bpy.ops.ed.undo_push(message='a background image')\n")
EXPANDED = "result = bpy.data.objects[%r].data.background_images[0].show_expanded" % CAM


def _data_tab(b):
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(cls="SKTabButton")
    tabs = [t for t in b.find(cls="SKTabButton") if t.text in ("Data", "Camera", "Object Data")]
    assert tabs, "no camera data tab: %r" % [t.text for t in b.find(cls="SKTabButton")]
    b.tap(tabs[0])


def _panel(b):
    return [v for v in b.find(cls="SKScrollView")
            if b.find(text="Lens", cls="SKSectionHeader", inside=v)][0]


def _header(b, name):
    return b.scroll_to(_panel(b), text=name, cls="SKSectionHeader")


def _image_section(b):
    """The Background Images panel open (Blender's closed by default), and its image's header."""
    outer = _header(b, "Background Images")
    if outer.get("v") != "Expanded":
        b.tap(outer)
        b.wait_until(lambda: _header(b, "Background Images").get("v") == "Expanded",
                     what="Background Images opened")
    return _header(b, "Background Image")


def test_a_background_images_section_is_open_as_its_show_expanded_says(b):
    b.reset()
    b.py(SETUP)
    _data_tab(b)
    header = _image_section(b)
    assert b.py(EXPANDED) is True, "a new background image is expanded in Blender"
    assert header.get("v") == "Expanded", "the section does not show the image's show_expanded"
    # A tap folds it in Blender: the image's own property.
    b.tap(header)
    b.wait_until(lambda: b.py(EXPANDED) is False, what="show_expanded following the tap")
    assert _header(b, "Background Image").get("v") == "Collapsed"
    # Set in Blender: the section follows at its next build (another tab and back).
    b.py("bpy.data.objects[%r].data.background_images[0].show_expanded = True\n" % CAM)
    b.tap(b.one(text="Object", cls="SKTabButton"))
    time.sleep(0.6)
    _data_tab(b)
    b.wait_until(lambda: _image_section(b).get("v") == "Expanded",
                 what="the section following show_expanded")

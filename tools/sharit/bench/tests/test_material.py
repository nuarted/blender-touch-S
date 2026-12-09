# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Materials in the Properties dock: a new one by touch, and its colour from the native picker."""

import time

BASE = ("_m = bpy.context.object.active_material\n"
        "_n = next(n for n in _m.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')\n"
        "result = [round(c, 3) for c in _n.inputs['Base Color'].default_value]\n")


def _material_tab(b):
    b.py("bpy.context.object.data.materials.clear()\nbpy.ops.ed.undo_push(message='no material')")
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(cls="SKTabRail")
    tab = b.find(text="Material", cls="SKTabButton")
    if not tab or not tab[0].reachable:
        b.scroll_to(b.first(cls="UIScrollView", inside=b.one(cls="SKTabRail")), text="Material",
                    cls="SKTabButton")
    b.tap(b.one(text="Material", cls="SKTabButton"))
    return b.wait_for(ident="op:material.new")


def test_new_adds_a_material_and_undo_takes_it_back(b):
    b.tap(_material_tab(b))
    b.wait_until(lambda: b.py("result = len([m for m in bpy.context.object.data.materials if m])") == 1,
                 what="a material on the cube")
    assert b.py("result = bpy.context.object.active_material.use_nodes") is True
    b.wait_for(text="Base Color", cls="SKColorSwatch")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py("result = len([m for m in bpy.context.object.data.materials if m])") == 0,
                 what="Undo taking the material back")


def test_the_colour_picker_sets_the_base_colour(b):
    b.tap(_material_tab(b))
    b.tap(b.wait_for(text="Base Color", cls="SKColorSwatch"))
    b.wait_for(cls="SKColorPicker")
    b.type_number(b.one(text="Red", cls="SKNumberField"), "1")
    b.type_number(b.one(text="Green", cls="SKNumberField"), "0")
    b.type_number(b.one(text="Blue", cls="SKNumberField"), "0")
    b.wait_until(lambda: b.py(BASE)[:3] == [1.0, 0.0, 0.0], what="the base colour red")
    b.tap(b.view3d_point(0.3, 0.85))
    b.wait_gone(cls="SKColorPicker")
    time.sleep(0.5)
    assert b.py(BASE)[:3] == [1.0, 0.0, 0.0], "closing the picker changed the colour: %r" % b.py(BASE)


def test_a_drag_on_the_colour_wheel_changes_the_colour(b):
    b.tap(_material_tab(b))
    b.tap(b.wait_for(text="Base Color", cls="SKColorSwatch"))
    wheel = b.wait_for(cls="SKColorWheel")
    before = b.py(BASE)
    x, y, w, h = wheel.frame
    b.drag((x + w * 0.5, y + h * 0.5), (x + w * 0.85, y + h * 0.5))
    b.wait_until(lambda: b.py(BASE) != before, what="the colour following the wheel")
    after = b.py(BASE)
    assert max(after[:3]) - min(after[:3]) > 0.2, "a drag to the wheel's edge left the colour grey: %r" % after

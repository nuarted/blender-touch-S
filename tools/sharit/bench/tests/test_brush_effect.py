# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The header's Radius and Strength fields of the paint modes, judged by what a stroke then does,
not by which property was written (the user's iPad test, 11-30: "the brush size does not work":
the field wrote the brush's own size while the stroke read the unified one).

Written from Blender's sources: a stroke's radius is `BKE_brush_size_get` and its strength
`BKE_brush_alpha_get` (`source/blender/blenkernel/intern/brush.cc`), each the mode's unified value
while the brush's own `use_unified_size` / `use_unified_strength` is on, else the brush's; the
tool settings bar binds the same owner (`UnifiedPaintPanel.prop_unified`,
`scripts/startup/bl_ui/properties_paint_common.py`). Manual: `sculpt_paint/brush/brush_settings.rst`
(Radius, Strength, and the unified toggles beside them)."""

import time

DENSE = ("bpy.ops.object.modifier_add(type='SUBSURF')\n"
         "bpy.context.object.modifiers[0].levels = 5\n"
         "bpy.ops.object.modifier_apply(modifier=bpy.context.object.modifiers[0].name)\n")

# What a stroke changes in each mode, as one flat array per vertex (or corner).
READ = {
    "SCULPT": ("_me = bpy.context.object.data\n"
               "_a = np.empty(len(_me.vertices) * 3, dtype=np.float32)\n"
               "_me.vertices.foreach_get('co', _a)\n"
               "_a = _a.reshape(-1, 3)\n"),
    "PAINT_VERTEX": ("_me = bpy.context.object.data\n"
                     "_c = _me.color_attributes.active_color\n"
                     "_a = np.empty(len(_c.data) * 4, dtype=np.float32)\n"
                     "_c.data.foreach_get('color', _a)\n"
                     "_a = _a.reshape(-1, 4)\n"),
    "PAINT_WEIGHT": ("_ob = bpy.context.object\n"
                     "_a = np.zeros((len(_ob.data.vertices), 1), dtype=np.float32)\n"
                     "for _v in _ob.data.vertices:\n"
                     "    for _g in _v.groups:\n"
                     "        _a[_v.index, 0] = max(_a[_v.index, 0], _g.weight)\n"),
}
MODE_SET = {"SCULPT": "SCULPT", "PAINT_VERTEX": "VERTEX_PAINT", "PAINT_WEIGHT": "WEIGHT_PAINT"}
SETUP = {
    "SCULPT": "",
    # (A colour that differs from the attribute's white, on whichever owner the brush reads.)
    "PAINT_VERTEX": ("_p = bpy.context.tool_settings.vertex_paint\n"
                     "_p.brush.color = (1.0, 0.0, 0.0)\n"
                     "_p.unified_paint_settings.color = (1.0, 0.0, 0.0)\n"),
    "PAINT_WEIGHT": ("bpy.context.object.vertex_groups.new(name='Group')\n"
                     "_p = bpy.context.tool_settings.weight_paint\n"
                     "_p.brush.weight = 1.0\n"
                     "_p.unified_paint_settings.weight = 1.0\n"),
}
KEEP = "import numpy as np\n%sbpy.app.driver_namespace['sharit_before'] = _a.copy()\nresult = len(_a)\n"
# [how many elements the dab changed, the largest change]; then the dab is undone, so every dab
# meets the same surface.
CHANGED = ("import numpy as np\n%s"
           "_d = np.abs(_a - bpy.app.driver_namespace['sharit_before']).max(axis=1)\n"
           "result = [int((_d > 1e-6).sum()), float(_d.max())]\n")


def _enter(b, mode):
    b.py(DENSE + "bpy.ops.object.mode_set(mode=%r)\n" % MODE_SET[mode] + SETUP[mode] +
         "bpy.ops.ed.undo_push(message='ready to paint')")
    b.wait_until(lambda: b.py("result = bpy.context.mode") == mode, what=mode)
    b.wait_for(text="Radius", cls="SKNumberField")


def _dab(b, mode):
    """One Pencil dab at the middle of the cube: [elements changed, largest change]."""
    b.py(KEEP % READ[mode])
    cx, cy = b.world_point((0, 0, 0))
    b.pencil_path([(cx - 2, cy), (cx, cy), (cx + 2, cy)], ms=300)
    time.sleep(0.6)
    out = b.py(CHANGED % READ[mode])
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(CHANGED % READ[mode])[0] == 0, what="Undo taking the dab back")
    return out


def _radius_changes_the_dab(b, mode):
    _enter(b, mode)
    b.type_number(b.one(text="Radius", cls="SKNumberField"), "20")
    small = _dab(b, mode)[0]
    b.type_number(b.one(text="Radius", cls="SKNumberField"), "150")
    large = _dab(b, mode)[0]
    assert small > 0, "a dab with Radius 20 changed nothing"
    assert large > 4 * small, (
        "Radius 20 changed %d and Radius 150 changed %d: the stroke does not follow the field" % (
            small, large))


def _strength_changes_the_dab(b, mode):
    _enter(b, mode)
    b.type_number(b.one(text="Radius", cls="SKNumberField"), "100")
    b.type_number(b.one(text="Strength", cls="SKNumberField"), "0.1")
    weak = _dab(b, mode)[1]
    b.type_number(b.one(text="Strength", cls="SKNumberField"), "1")
    strong = _dab(b, mode)[1]
    assert weak > 0, "a dab with Strength 0.1 changed nothing"
    assert strong > 3 * weak, (
        "Strength 0.1 changed by %.4f and Strength 1 by %.4f: the stroke does not follow the "
        "field" % (weak, strong))


def test_sculpt_radius_field_sets_the_size_a_stroke_uses(b):
    _radius_changes_the_dab(b, "SCULPT")


def test_sculpt_strength_field_sets_the_strength_a_stroke_uses(b):
    _strength_changes_the_dab(b, "SCULPT")


def test_sculpt_a_drag_on_the_radius_field_changes_the_size_a_stroke_uses(b):
    _enter(b, "SCULPT")
    b.type_number(b.one(text="Radius", cls="SKNumberField"), "20")
    small = _dab(b, "SCULPT")[0]
    field = b.one(text="Radius", cls="SKNumberField")
    x, y = field.center
    b.drag((x - 30, y), (x + 50, y), ms=500)
    assert not b.find(cls="SKNumberPad"), "a drag must not open the number pad"
    large = _dab(b, "SCULPT")[0]
    assert small > 0 and large > 2 * small, (
        "before the drag a dab changed %d vertices, after it %d" % (small, large))


def test_vertex_paint_radius_field_sets_the_size_a_stroke_uses(b):
    _radius_changes_the_dab(b, "PAINT_VERTEX")


def test_vertex_paint_strength_field_sets_the_strength_a_stroke_uses(b):
    _strength_changes_the_dab(b, "PAINT_VERTEX")


def test_weight_paint_radius_field_sets_the_size_a_stroke_uses(b):
    _radius_changes_the_dab(b, "PAINT_WEIGHT")


def test_weight_paint_strength_field_sets_the_strength_a_stroke_uses(b):
    _strength_changes_the_dab(b, "PAINT_WEIGHT")

"""The header's transform group holds what Blender's own header draws in each mode (Touch).

Touch's first row has a group with Transform Orientation, Pivot Point, Snap and Proportional
Editing. Blender's own 3D view header draws each of them only in some modes
(`space_view3d.py`, `VIEW3D_HT_header.draw_xform_template`): none of them in Sculpt Mode, for
one. Until 12-03 Touch showed all of them in every mode. Its rule is now those conditions,
written again in native code (`sharit_touch_layout.mm`, `sk_refreshTransformGroupWithContext:`):
so this test asks Blender itself. For each mode, in the same file, Blender's header is read as
Blender lays it out in the Classic style (`b.blender_ui()`: the buttons of the 3D view's header
with the property each edits), and Touch's group must show exactly those controls, with
Proportional Editing bound to the property Blender binds there (the objects' in Object Mode,
the mode's own elsewhere).

The style is switched by the preference with no file load (to look at the same file): the road
`test_style_script_switch.py` is about."""

import time

# What Blender's header binds -> the control's name in Touch's group.
CONTROLS = (
    ("transform_orientation_slots[0].type", "Transform Orientation"),
    ("transform_pivot_point", "Pivot Point"),
    ("use_snap", "Snap"),
    ("use_proportional_edit", "Proportional Editing"),      # (also ..._objects)
)
# (Blender's header also draws `proportional_edit_falloff` as a button of its own; Touch's is in
# Proportional Editing's options, on its hold (-=S=- 12-05): not a control of the group.)
NAMES = [name for _, name in CONTROLS]

ARMATURE = ("import bpy\nbpy.ops.object.mode_set(mode='OBJECT')\n"
            "a = bpy.data.objects.new('Rig', bpy.data.armatures.new('Rig'))\n"
            "bpy.context.collection.objects.link(a)\n"
            "for o in bpy.context.view_layer.objects:\n    o.select_set(o == a)\n"
            "bpy.context.view_layer.objects.active = a\n"
            "bpy.ops.object.mode_set(mode='EDIT')\n"
            "b = a.data.edit_bones.new('Bone'); b.head = (0, 0, 0); b.tail = (0, 0, 1)\n"
            "bpy.ops.object.mode_set(mode=%r)\n")
PENCIL = ("import bpy\nbpy.ops.object.mode_set(mode='OBJECT')\n"
          "g = bpy.data.objects.new('Pencil', bpy.data.grease_pencils.new('Pencil'))\n"
          "bpy.context.collection.objects.link(g)\n"
          "g.data.layers.new('Layer')\n"
          "for o in bpy.context.view_layer.objects:\n    o.select_set(o == g)\n"
          "bpy.context.view_layer.objects.active = g\n"
          "bpy.ops.object.mode_set(mode=%r)\n")
MODE = "import bpy\nbpy.ops.object.mode_set(mode=%r)\n"
CASES = (
    ("Object Mode", MODE % "OBJECT"),
    ("Edit Mode", MODE % "EDIT"),
    ("Sculpt Mode", MODE % "SCULPT"),
    ("Vertex Paint", MODE % "VERTEX_PAINT"),
    ("Weight Paint", MODE % "WEIGHT_PAINT"),
    ("Texture Paint", MODE % "TEXTURE_PAINT"),
    ("Pose Mode", ARMATURE % "POSE"),
    ("an armature's Edit Mode", ARMATURE % "EDIT"),
    ("Grease Pencil's Edit Mode", PENCIL % "EDIT"),
    ("Grease Pencil's Draw Mode", PENCIL % "PAINT_GREASE_PENCIL"),
    ("Grease Pencil's Sculpt Mode", PENCIL % "SCULPT_GREASE_PENCIL"),
)
STYLE = "import bpy\nbpy.context.preferences.view.interface_style = %r\n"


def _blender_header(b):
    """The names of the transform controls Blender's own 3D view header draws now, and which
    Proportional Editing property it binds ('' when it draws none)."""
    last = None
    end = time.time() + 20.0
    while True:
        time.sleep(0.6)
        keys = [but.get("key") or "" for blk in b.blender_ui()
                if blk.get("area") == "VIEW_3D" and blk.get("region") in ("HEADER", "TOOL_HEADER")
                for but in blk.get("buttons", [])]
        names = [name for part, name in CONTROLS if any(k.endswith(part) or k.endswith(part + "_objects") for k in keys)]
        attr = ("use_proportional_edit_objects" if any(k.endswith("use_proportional_edit_objects") for k in keys) else
                "use_proportional_edit" if any(k.endswith("use_proportional_edit") for k in keys) else "")
        now = (names, attr, len(keys))
        if keys and now == last:
            return names, attr
        last = now
        assert time.time() < end, "Blender's own header did not come to rest"


def _touch_group(b):
    """The names of the transform controls Touch's first row shows now."""
    shown = set()
    for v in b.views():
        if v.text in NAMES and v.frame[1] < 100 and v["vis"][2] > 0 and v.cls.startswith("SK"):
            shown.add(v.text)
    return [name for name in NAMES if name in shown]


def _touch_proportional_attr(b):
    """Which property Touch's Proportional Editing switch shows: the two are set apart in the
    file and the switch read."""
    b.py("ts = bpy.context.tool_settings\nts.use_proportional_edit_objects = True\nts.use_proportional_edit = False")
    time.sleep(0.6)
    on = [v for v in b.find(text="Proportional Editing", cls="SKToggleButton") if v.frame[1] < 100][0].get("v") == "1"
    b.py("ts = bpy.context.tool_settings\nts.use_proportional_edit_objects = False\nts.use_proportional_edit = False")
    return "use_proportional_edit_objects" if on else "use_proportional_edit"


def _case(what, script):
    def test(b):
        b.reset()
        b.py(script)
        time.sleep(1.5)
        touch = _touch_group(b)
        attr = _touch_proportional_attr(b) if "Proportional Editing" in touch else ""
        try:
            b.py(STYLE % "CLASSIC")
            blender, blender_attr = _blender_header(b)
        finally:
            if b.alive():
                b.py(STYLE % "TOUCH")
                time.sleep(1.0)
        assert touch == blender, "%s: Touch's group shows %r, Blender's own header draws %r" % (what, touch, blender)
        assert attr == blender_attr, "%s: Touch's Proportional Editing is %r, Blender's header binds %r" % (what, attr, blender_attr)
        b.reset()
    name = what.lower().replace("'s", "s").replace(" ", "_")
    test.__name__ = "test_the_transform_group_in_" + name
    test.__doc__ = "%s: Touch's transform group against Blender's own header." % what
    return test


for _what, _script in CASES:
    _t = _case(_what, _script)
    globals()[_t.__name__] = _t
del _what, _script, _t

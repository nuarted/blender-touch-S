"""Does the object follow a setting set by touch? (The user's "the field dosent seem to do
anything": a control could show the new value, and even hand it to Blender, while the object in
the 3D view stays as it was.)

For each modifier type the scene is set up so that ONE chosen setting must change the result.
Python finds out what the object becomes when Blender itself is given the value (and puts the
old value back); then the same value is set by a real touch on the card's control, and the
object the 3D view has (nothing computed for the test) must be that same object, and the view
must have been drawn again.

`-k modifier_follow.generate` takes a submenu a bench turn (they are short).
"""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

# Things the set-ups share. `ob` is the cube, `m` the modifier under test (the last one).
WEIGHTS = ("g = ob.vertex_groups.get('Group') or ob.vertex_groups.new(name='Group')\n"
           "g.add([0, 1, 2, 3], 0.3, 'REPLACE')\n")
# (Stretched, a smoothing has work to do.)
STRETCH = "for v in ob.data.vertices:\n    v.co.z *= 2.0\nob.data.update()\n"
SMOOTH = ("for p in ob.data.polygons:\n    p.use_smooth = True\n"
          "for e in ob.data.edges:\n    e.use_edge_sharp = e.index % 2 == 0\n")
COPY = ("def copy(name, scale=1.0, at=(0, 0, 0)):\n"
        "    me = ob.data.copy()\n"
        "    for v in me.vertices:\n        v.co *= scale\n"
        "    o = bpy.data.objects.new(name, me)\n    o.location = at\n"
        "    bpy.context.scene.collection.objects.link(o)\n    return o\n")

# type: a reason (nothing in the card can change the result), or
#       {"pre": before the modifier is added, "setup": after, "prop": its setting, "value": what
#        it is set to (None: a switch, tapped)}.
FOLLOW = {
    # Edit
    "DATA_TRANSFER": {
        "setup": COPY + "src = copy('Source')\n"
                 "src.vertex_groups.new(name='Group').add([0, 1, 2, 3, 4], 0.8, 'REPLACE')\n" + WEIGHTS +
                 "m.object = src\nm.use_vert_data = True\nm.data_types_verts = {'VGROUP_WEIGHTS'}\n",
        "prop": "mix_factor", "value": 0.5},
    "MESH_CACHE": "it does nothing without a cache file",
    "MESH_SEQUENCE_CACHE": "it does nothing without a cache file",
    # (The scale is a camera projector's.)
    "UV_PROJECT": {"setup": "cam = bpy.data.objects.new('Cam', bpy.data.cameras.new('Cam'))\n"
                            "cam.location = (0, 0, 5)\n"
                            "bpy.context.scene.collection.objects.link(cam)\n"
                            "m.projectors[0].object = cam\n",
                   "prop": "scale_x", "value": 2.0},
    "UV_WARP": {"prop": "offset[0]", "value": 0.25},
    "VERTEX_WEIGHT_EDIT": {"setup": WEIGHTS + "m.vertex_group = 'Group'\n",
                           "prop": "invert_falloff", "value": None},
    "VERTEX_WEIGHT_MIX": {"setup": WEIGHTS + "m.vertex_group_a = 'Group'\nm.mix_set = 'A'\n",
                          "prop": "default_weight_b", "value": 0.75},
    "VERTEX_WEIGHT_PROXIMITY": {
        "setup": WEIGHTS + "m.vertex_group = 'Group'\nm.target = bpy.data.objects['Target']\n"
                 "m.min_dist = 0.0\nm.max_dist = 1.0\n",
        "prop": "max_dist", "value": 8.0},
    # Generate
    "ARRAY": {"prop": "count", "value": 3},
    "BEVEL": {"prop": "segments", "value": 3},
    "BOOLEAN": {"setup": COPY + "m.object = copy('Cutter', at=(0.5, 0.5, 0.5))\n",
                "prop": "operation", "value": "UNION"},
    "BUILD": {"prop": "frame_start", "value": -50},
    "DECIMATE": {"prop": "ratio", "value": 0.5},
    "EDGE_SPLIT": {"prop": "use_edge_angle", "value": None},
    "MASK": {"setup": WEIGHTS + "m.vertex_group = 'Group'\n",
             "prop": "invert_vertex_group", "value": None},
    "MIRROR": {"prop": "use_axis[1]", "value": None},
    "MULTIRES": {"setup": "for _ in range(2):\n"
                          "    bpy.ops.object.multires_subdivide(modifier=m.name)\n",
                 "prop": "levels", "value": 1},
    "REMESH": {"prop": "voxel_size", "value": 0.25},
    "SCREW": {"prop": "steps", "value": 8},
    "SKIN": {"prop": "branch_smoothing", "value": 1.0},
    "SOLIDIFY": {"prop": "thickness", "value": 0.5},
    "SUBSURF": {"prop": "levels", "value": 2},
    "TRIANGULATE": {"prop": "min_vertices", "value": 5},
    "VOLUME_TO_MESH": "it needs a volume with a grid, which the bench cannot make",
    "WELD": {"prop": "merge_threshold", "value": 3.0},
    "WIREFRAME": {"prop": "thickness", "value": 0.2},
    # Deform
    "ARMATURE": {
        "setup": "rig = bpy.data.objects['Rig']\nbpy.context.view_layer.objects.active = rig\n"
                 "bpy.ops.object.mode_set(mode='EDIT')\n"
                 "bone = rig.data.edit_bones.new('Bone')\nbone.head = (0, 0, 0)\nbone.tail = (0, 0, 1)\n"
                 "bpy.ops.object.mode_set(mode='OBJECT')\n"
                 "rig.pose.bones['Bone'].location = (0, 1.5, 0)\n"
                 "bpy.context.view_layer.objects.active = ob\n"
                 "ob.vertex_groups.new(name='Bone').add([0, 1, 2, 3], 1.0, 'REPLACE')\n"
                 "m.object = rig\n",
        "prop": "use_vertex_groups", "value": None},
    # (A box's corners are all as far from its middle: one is pulled out for the cast to move.)
    "CAST": {"setup": "ob.data.vertices[0].co *= 2.0\nob.data.update()\n",
             "prop": "factor", "value": 1.0},
    "CURVE": {"setup": "m.object = bpy.data.objects['Path']\n",
              "prop": "deform_axis", "value": "POS_Y"},
    "DISPLACE": {"prop": "strength", "value": 2.0},
    "HOOK": {"setup": "m.object = bpy.data.objects['Target']\nm.vertex_indices_set([0, 1, 2, 3])\n"
                      "bpy.data.objects['Target'].location = (5, 1, 0)\n",
             "prop": "strength", "value": 0.5},
    "LAPLACIANDEFORM": {
        "setup": "ob.vertex_groups.new(name='Anchors').add([0, 1, 2, 3], 1.0, 'REPLACE')\n"
                 "m.vertex_group = 'Anchors'\n"
                 "bpy.ops.object.laplaciandeform_bind(modifier=m.name)\n"
                 "ob.data.vertices[0].co.z += 1.0\nob.data.update()\n",
        "prop": "iterations", "value": 5},
    "LAPLACIANSMOOTH": {"setup": STRETCH + "m.use_volume_preserve = False\n",
                        "prop": "lambda_factor", "value": 1.0},
    "LATTICE": {
        "setup": "cage = bpy.data.objects['Cage']\ncage.location = (0, 0, 0)\ncage.scale = (3, 3, 3)\n"
                 "cage.data.points[0].co_deform.x -= 0.5\nm.object = cage\n",
        "prop": "strength", "value": 0.5},
    "MESH_DEFORM": {
        "setup": COPY + WEIGHTS + "cage = copy('MeshCage', scale=2.0)\nm.object = cage\n"
                 "m.vertex_group = 'Group'\n"
                 "bpy.ops.object.meshdeform_bind(modifier=m.name)\n"
                 "for v in cage.data.vertices:\n    v.co.z *= 1.5\ncage.data.update()\n",
        "prop": "invert_vertex_group", "value": None},
    "SHRINKWRAP": {"setup": "m.target = bpy.data.objects['Other']\n",
                   "prop": "offset", "value": 0.5},
    "SIMPLE_DEFORM": {"prop": "deform_method", "value": "TAPER"},
    "SMOOTH": {"prop": "factor", "value": 1.0},
    "CORRECTIVE_SMOOTH": {"prop": "use_only_smooth", "value": None},
    "SURFACE_DEFORM": {
        "setup": COPY + "target = copy('Surface', scale=2.0)\nm.target = target\n"
                 "bpy.ops.object.surfacedeform_bind(modifier=m.name)\n"
                 "for v in target.data.vertices:\n    v.co.z *= 1.5\ntarget.data.update()\n",
        "prop": "strength", "value": 0.5},
    "WARP": {
        "setup": "a = bpy.data.objects.new('From', None)\na.location = (1, 1, 1)\n"
                 "c = bpy.data.objects.new('To', None)\nc.location = (2, 2, 2)\n"
                 "bpy.context.scene.collection.objects.link(a)\n"
                 "bpy.context.scene.collection.objects.link(c)\n"
                 "m.object_from = a\nm.object_to = c\n",
        "prop": "strength", "value": 0.5},
    "WAVE": {"setup": "bpy.context.scene.frame_set(6)\n", "prop": "height", "value": 2.0},
    # Normals
    "NORMAL_EDIT": {"setup": SMOOTH, "prop": "mix_factor", "value": 0.5},
    "WEIGHTED_NORMAL": {"setup": SMOOTH, "prop": "keep_sharp", "value": None},
    # Physics
    "CLOTH": "its settings are in the Physics tab",
    "COLLISION": "its settings are in the Physics tab",
    "DYNAMIC_PAINT": "its settings are in the Physics tab",
    "EXPLODE": {
        "pre": "ob.modifiers.new('', 'PARTICLE_SYSTEM')\n",
        "setup": "for f in range(1, 31):\n    bpy.context.scene.frame_set(f)\n",
        "prop": "show_alive", "value": None},
    "FLUID": "its settings are in the Physics tab",
    "OCEAN": {"prop": "wave_scale", "value": 2.0},
    "PARTICLE_INSTANCE": {"setup": "m.object = bpy.data.objects['Other']\n",
                          "prop": "particle_amount", "value": 0.5},
    "PARTICLE_SYSTEM": "its settings are in the Particles tab",
    "SOFT_BODY": "its settings are in the Physics tab",
}


def follow(b, object_type, modifier_type):
    spec = FOLLOW[modifier_type]
    tm.make_object(b, object_type)
    b.py(tm.SETUP)
    b.py("ob = bpy.context.object\n" + spec.get("pre", "") +
         "m = ob.modifiers.new('', %r)\n" % modifier_type + spec.get("setup", ""))
    tm.open_modifiers_tab(b)
    name = b.py(tm.MODIFIERS)[-1][0]
    key = b.py(tm.MODIFIER_KEY % -1) + "." + spec["prop"]
    info = b.prop_info(key)
    get = "%s.%s%s" % (info["owner"], info["identifier"],
                       "[%d]" % info["index"] if info["index"] >= 0 else "")
    old = b.value(get)
    value = (not old) if spec["value"] is None else spec["value"]

    # What Blender makes of it when given the value itself.
    base = tm.computed(b)
    tm._put_back(b, info, value)
    held = b.value(get)
    expected = tm.computed(b)
    tm._put_back(b, info, old)
    back = tm.computed(b)
    assert back == base, "the set-up does not come back to where it was: %r, was %r" % (back, base)
    assert expected != base, "the set-up is wrong: %s = %r does not change the object (%r)" % (
        spec["prop"], value, base)

    tm.open_folded_sections(b, tm.card_of(b, name))
    view = tm.need(b, ident="prop:" + key)
    seen = tm.look(b)
    assert seen["shown"] == base, "before the touch the view has %r, the settings give %r" % (
        seen["shown"], base)
    if info["type"] == "BOOLEAN":
        b.tap(view, settle=0.05)
    elif info["type"] in ("INT", "FLOAT"):
        b.type_number(view, tm._number_text(value))
    else:
        fault = tm.pick_choice(b, view, dict(info["items"])[value])
        assert fault is None, fault
    time.sleep(0.4)  # (Blender's next turns of its loop.)
    now = tm.look(b)
    assert tm._same(b.value(get), held), "%s: Blender has %r, through Python it becomes %r" % (
        spec["prop"], b.value(get), held)
    assert now["shown"] == expected, (
        "%s set to %r by touch: the object in the view is %r; the same value through Python "
        "gives %r (before: %r)" % (spec["prop"], value, now["shown"], expected, base))
    assert now["draws"] > seen["draws"], "the object changed, the 3D view was not drawn again"


def _make(object_type, submenu, modifier_type):
    def test(b):
        follow(b, object_type, modifier_type)
    # (Not "mesh_generate...": `-k mesh_generate` stays the sweep's alone.)
    test.__name__ = "test_%s_%s_%s" % (submenu.lower(), modifier_type.lower(), object_type.lower())
    test.__doc__ = "%s: the object follows %s set by touch." % (
        modifier_type, FOLLOW[modifier_type]["prop"])
    return test


for _object_type, _menus in tm.MENU.items():
    for _submenu, _types in _menus.items():
        for _type in _types:
            if isinstance(FOLLOW[_type], str):
                continue  # (No test that could only pass.)
            _t = _make(_object_type, _submenu, _type)
            globals()[_t.__name__] = _t

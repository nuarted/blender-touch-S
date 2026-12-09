"""The buttons inside a modifier's card (Blender's operator buttons: Multires' Subdivide, the
deform modifiers' Bind, Skin's and Hook's tools, Data Transfer's Generate Data Layers): each is
tapped by a real touch and must do in Blender what the same button of Blender's panel does, and
the object in the 3D view must follow. Python only sets the scene up and reads the result.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

M = "m = bpy.context.object.modifiers[0]\n"


def _open_tab(b):
    """The Modifiers tab open (its list may rest scrolled: Add Modifier need not be in sight)."""
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Modifiers", cls="SKTabButton"))
    return b.wait_for(text="Add Modifier", cls="SKButton", shown=False)


def _card(b, *types, setup=""):
    """The cube with modifiers put on through Python and `setup` run (with `m`, the first, and
    `ob`), the Modifiers tab open: the first modifier's name."""
    b.py("ob = bpy.context.object\n" +
         # (Blender's own Add: it makes what a type needs besides, as Skin's vertex layer.)
         "".join("bpy.ops.object.modifier_add(type=%r)\n" % t for t in types) +
         "m = ob.modifiers[0]\n" + setup)
    _open_tab(b)
    return b.py(tm.MODIFIERS)[0][0]


def _button(b, name, text, operator=None):
    card = tm.card_of(b, name)
    tm.open_folded_sections(b, card)
    how = {"ident": "op:" + operator} if operator else {}
    return tm.need(b, text=text, inside=tm.card_of(b, name), **how)


def _press(b, name, text, operator=None, settle=0.5):
    """The card's button tapped. The fault of the object not following, or None."""
    button = _button(b, name, text, operator)
    assert button.get("en", True), "%s is greyed out" % text
    before = tm.look(b)
    b.tap(button, settle=settle)
    return tm.not_followed(b, before)


def _gone(b, name, text):
    assert not [v for v in b.find(text=text, inside=tm.card_of(b, name), shown=False)
                if v.frame[3] > 0], "%s is still in the card" % text


# ---------------------------------------------------------------------- Multires

LEVELS = M + "result = [m.total_levels, m.levels, m.sculpt_levels, m.render_levels]"


def test_button_multires_subdivides_three_ways(b):
    name = _card(b, "MULTIRES")
    assert b.py(LEVELS) == [0, 0, 0, 0]
    for count, text in enumerate(("Subdivide", "Simple", "Linear"), 1):
        fault = _press(b, name, text, "object.multires_subdivide")
        assert b.py(LEVELS) == [count] * 4, "%s: levels are %r" % (text, b.py(LEVELS))
        assert fault is None, "%s: %s" % (text, fault)
    # Catmull-Clark once (26), then twice more without smoothing (98, 386).
    assert tm.look(b)["shown"][0] == 386


def _shown(b, label):
    """What a card's number field shows (its text, as VoiceOver reads it), as a number."""
    field = tm.need(b, text=label, cls="SKNumberField")
    return float((field.get("v") or "nan").split()[0])


def test_multires_fields_show_the_levels_after_every_subdivide(b):
    """The user's iPad test, 11-30: "even with multiple subdivides it only says 1". The card's
    fields show what Blender holds after each tap of the card's own button (their range grows
    with every Subdivide: `rna_MultiresModifier_level_range`, `rna_modifier.cc`)."""
    name = _card(b, "MULTIRES")
    for count in (1, 2, 3):
        fault = _press(b, name, "Subdivide", "object.multires_subdivide")
        assert fault is None, fault
        total, viewport, sculpt, render = b.py(LEVELS)
        assert total == count, b.py(LEVELS)
        for label, holds in (("Levels Viewport", viewport), ("Sculpt", sculpt),
                             ("Render", render)):
            b.wait_until(lambda: _shown(b, label) == holds,
                         what="%s showing %d after %d Subdivide(s) (it shows %r)" % (
                             label, holds, count, _shown(b, label)))


def test_button_multires_deletes_higher_levels(b):
    name = _card(b, "MULTIRES", setup=(
        "for _ in range(3):\n    bpy.ops.object.multires_subdivide(modifier=m.name)\n"
        "m.levels = 1\n"))
    assert b.py(LEVELS)[:2] == [3, 1]
    fault = _press(b, name, "Delete Higher")
    assert b.py(LEVELS)[0] == 1, "levels are %r" % b.py(LEVELS)
    assert fault is None, fault


def test_button_multires_unsubdivides_and_rebuilds(b):
    # A base that is itself a subdivided cube (two levels, applied: 98 vertices).
    b.py("ob = bpy.context.object\ns = ob.modifiers.new('', 'SUBSURF')\ns.levels = 2\n"
         "bpy.ops.object.modifier_apply(modifier=s.name)\n")
    assert b.py(tm.VERTS) == 98
    name = _card(b, "MULTIRES")
    fault = _press(b, name, "Unsubdivide", settle=1.0)
    assert b.py(tm.VERTS) == 26 and b.py(LEVELS)[0] == 1, (b.py(tm.VERTS), b.py(LEVELS))
    assert fault is None, fault
    # Rebuild Subdivisions shows only while the modifier has no levels.
    b.py(M + "bpy.ops.object.multires_higher_levels_delete(modifier=m.name)\n"
             "m.levels = 0\nbpy.ops.object.multires_higher_levels_delete(modifier=m.name)\n")
    if b.py(LEVELS)[0] != 0:
        b.py("ob = bpy.context.object\nob.modifiers.clear()\nob.modifiers.new('', 'MULTIRES')\n")
        name = b.py(tm.MODIFIERS)[0][0]
    assert b.py(LEVELS)[0] == 0
    fault = _press(b, name, "Rebuild Subdivisions", settle=1.0)
    assert b.py(tm.VERTS) == 8 and b.py(LEVELS)[0] >= 1, (b.py(tm.VERTS), b.py(LEVELS))
    assert fault is None, fault


BASE = "result = [round(c, 4) for v in bpy.context.object.data.vertices for c in v.co]"


def test_button_multires_applies_and_conforms_the_base(b):
    for text in ("Apply Base", "Conform Base"):
        b.py("ob = bpy.context.object\nob.modifiers.clear()\n"
             "for v in ob.data.vertices:\n    v.co = [(-1, 1)[c > 0] for c in v.co]\n")
        name = _card(b, "MULTIRES", setup="bpy.ops.object.multires_subdivide(modifier=m.name)\n")
        before = b.py(BASE)
        _press(b, name, text, "object.multires_base_apply", settle=0.8)
        after = b.py(BASE)
        # The subdivided cube's corners lie inside the base's: the base is pulled in to them.
        assert after != before and max(abs(c) for c in after) < 1.0, "%s left the base %r" % (
            text, after[:6])


def test_button_multires_reshapes_from_the_other_selected_object(b):
    name = _card(b, "MULTIRES", setup=(
        "bpy.ops.object.multires_subdivide(modifier=m.name)\n"
        "dg = bpy.context.evaluated_depsgraph_get()\n"
        "me = bpy.data.meshes.new_from_object(ob.evaluated_get(dg))\n"
        "for v in me.vertices:\n    v.co *= 1.5\n"
        "shape = bpy.data.objects.new('Shape', me)\n"
        "bpy.context.scene.collection.objects.link(shape)\n"
        "shape.select_set(True)\nbpy.context.view_layer.objects.active = ob\n"))
    before = tm.computed(b)
    fault = _press(b, name, "Reshape", settle=0.8)
    after = tm.computed(b)
    # (The fingerprint's second sum is of squares: a shape 1.5 times larger gives 2.25 times it.)
    assert after[0] == before[0] and abs(after[2][1] - 2.25 * before[2][1]) < 0.05 * abs(before[2][1]) + 0.05, (
        "the shape was not taken: %r, before %r" % (after, before))
    assert fault is None, fault


# ---------------------------------------------------------------------- Bind and Unbind

def _binds(b, name, operator, flag):
    get = M + "result = m.%s" % flag
    assert b.py(get) is False
    fault = _press(b, name, "Bind", operator, settle=0.8)
    assert b.py(get) is True, "Bind did not bind (%s)" % flag
    assert fault is None, "Bind: %s" % fault
    _gone(b, name, "Bind")
    fault = _press(b, name, "Unbind", operator, settle=0.8)
    assert b.py(get) is False, "Unbind did not unbind (%s)" % flag
    assert fault is None, "Unbind: %s" % fault
    _button(b, name, "Bind", operator)


def test_button_corrective_smooth_binds_and_unbinds(b):
    name = _card(b, "CORRECTIVE_SMOOTH", setup="m.rest_source = 'BIND'\n")
    _binds(b, name, "object.correctivesmooth_bind", "is_bind")


def test_button_surface_deform_binds_and_unbinds(b):
    b.py(tm.SETUP)
    name = _card(b, "SURFACE_DEFORM", setup="m.target = bpy.data.objects['Other']\n")
    _binds(b, name, "object.surfacedeform_bind", "is_bound")


def test_button_mesh_deform_binds_and_unbinds(b):
    name = _card(b, "MESH_DEFORM", setup=(
        "me = ob.data.copy()\n"
        "for v in me.vertices:\n    v.co *= 2.0\n"
        "cage = bpy.data.objects.new('MeshCage', me)\n"
        "bpy.context.scene.collection.objects.link(cage)\nm.object = cage\n"))
    _binds(b, name, "object.meshdeform_bind", "is_bound")


def test_button_laplacian_deform_binds_and_unbinds(b):
    name = _card(b, "LAPLACIANDEFORM", setup=(
        "g = ob.vertex_groups.new(name='Anchors')\ng.add([0, 1, 2, 3], 1.0, 'REPLACE')\n"
        "m.vertex_group = 'Anchors'\n"))
    _binds(b, name, "object.laplaciandeform_bind", "is_bind")


# ---------------------------------------------------------------------- Data Transfer, Skin

def test_button_data_transfer_generates_the_data_layers(b):
    name = _card(b, "DATA_TRANSFER", setup=(
        "src = bpy.data.objects.new('Source', ob.data.copy())\n"
        "bpy.context.scene.collection.objects.link(src)\n"
        "src.vertex_groups.new(name='FromSource').add([0, 1], 1.0, 'REPLACE')\n"
        "m.object = src\nm.use_vert_data = True\nm.data_types_verts = {'VGROUP_WEIGHTS'}\n"))
    groups = "result = [g.name for g in bpy.context.object.vertex_groups]"
    assert "FromSource" not in b.py(groups)
    _press(b, name, "Generate Data Layers")
    assert "FromSource" in b.py(groups), "the cube's vertex groups are %r" % b.py(groups)


def test_button_skin_creates_an_armature(b):
    name = _card(b, "SKIN")
    _press(b, name, "Create Armature", settle=1.0)
    found = b.py("result = [[o.type for o in bpy.data.objects].count('ARMATURE'),\n"
                 "          [m.type for m in bpy.data.objects['Cube'].modifiers]]")
    assert found[0] == 1 and "ARMATURE" in found[1], found


def _skin(b, expression):
    """Reads the skin's vertex data (`d`) while the cube is in Edit Mode. (In 5.3 the mesh's skin
    layer reads empty in Edit Mode, so the read is made in Object Mode and Edit Mode is entered
    again; the selection stays.)"""
    return b.py("bpy.ops.object.mode_set(mode='OBJECT')\n"
                "d = bpy.context.object.data.skin_vertices[0].data\n"
                "result = " + expression + "\n"
                "bpy.ops.object.mode_set(mode='EDIT')\n")


def test_button_skin_marks_in_edit_mode(b):
    name = _card(b, "SKIN", setup=(
        "ob.data.skin_vertices[0].data[0].radius = (1.0, 0.2)\n"
        "bpy.ops.object.mode_set(mode='EDIT')\nbpy.ops.mesh.select_all(action='SELECT')\n"))
    loose = "[v.use_loose for v in d]"
    assert len(_skin(b, loose)) == 8 and not any(_skin(b, loose))
    _press(b, name, "Mark Loose")
    assert all(_skin(b, loose)), "Mark Loose: %r" % _skin(b, loose)
    _press(b, name, "Clear Loose")
    assert not any(_skin(b, loose)), "Clear Loose: %r" % _skin(b, loose)
    _press(b, name, "Equalize Radii")
    radius = _skin(b, "list(d[0].radius)")
    assert abs(radius[0] - radius[1]) < 1e-5, "Equalize Radii: %r" % radius
    b.py("bpy.ops.mesh.select_all(action='DESELECT')\nbpy.ops.object.mode_set(mode='OBJECT')\n"
         "ob = bpy.context.object\n"
         "for f in ob.data.polygons:\n    f.select = False\n"
         "for e in ob.data.edges:\n    e.select = False\n"
         "for v in ob.data.vertices:\n    v.select = v.index == 5\n"
         "bpy.ops.object.mode_set(mode='EDIT')\n")
    _press(b, name, "Mark Root")
    roots = _skin(b, "[i for i, v in enumerate(d) if v.use_root]")
    assert roots == [5], "Mark Root: the roots are %r" % roots


# ---------------------------------------------------------------------- Hook (Edit Mode)

def test_button_hook_tools_in_edit_mode(b):
    b.py(tm.SETUP)
    name = _card(b, "HOOK", setup=(
        "m.object = bpy.data.objects['Target']\nm.vertex_indices_set([0, 1])\n"
        "for f in ob.data.polygons:\n    f.select = False\n"
        "for e in ob.data.edges:\n    e.select = False\n"
        "for v in ob.data.vertices:\n    v.select = v.index in (4, 5, 6)\n"
        "bpy.context.scene.cursor.location = (0.5, 0.25, 0.125)\n"
        "bpy.ops.object.mode_set(mode='EDIT')\n"))
    chosen = ("ob = bpy.context.object\nob.update_from_editmode()\n"
              "result = [v.index for v in ob.data.vertices if v.select]")
    hooked = M + "bpy.context.object.update_from_editmode()\nresult = sorted(m.vertex_indices)"
    assert b.py(chosen) == [4, 5, 6] and b.py(hooked) == [0, 1]
    _press(b, name, "Select")
    assert b.py(chosen) == [0, 1, 4, 5, 6], "Select: selected %r" % b.py(chosen)
    _press(b, name, "Assign")
    assert b.py(hooked) == [0, 1, 4, 5, 6], "Assign: the hook has %r" % b.py(hooked)
    _press(b, name, "Recenter")
    center = b.py(M + "result = [round(c, 3) for c in m.center]")
    assert center == [0.5, 0.25, 0.125], "Recenter: the centre is %r" % center
    b.py("bpy.data.objects['Target'].location = (7, 0, 0)\n")
    inverse = M + "result = [round(c, 3) for row in m.matrix_inverse for c in row]"
    before = b.py(inverse)
    _press(b, name, "Reset")
    assert b.py(inverse) != before, "Reset left the hook's matrix as it was"


# ---------------------------------------------------------------------- the same buttons as Blender

# Blender's header buttons the card has in its own way: the Delete button, and a tap on the card.
HEADER_OPS = {"object.modifier_remove", "object.modifier_set_active"}


def _same_buttons(b, object_type, submenu):
    """Every operator button of Blender's own panel (default state) is in the card too."""
    faults = []
    for modifier_type in tm.MENU[object_type][submenu]:
        blender = tm.blender_panel(b, object_type, modifier_type)
        wanted = {o["op"]: o["text"] for o in blender["ops"] if o["op"] not in HEADER_OPS}
        if not wanted:
            continue
        if b.py("result = bpy.context.preferences.view.interface_style") != "TOUCH":
            b.reset()
        b.py("ob = bpy.context.object\nob.modifiers.clear()\nob.modifiers.new('', %r)\n" % modifier_type)
        _open_tab(b)
        name = b.py(tm.MODIFIERS)[0][0]
        card = tm.card_of(b, name)
        tm.open_folded_sections(b, card)
        card = tm.card_of(b, name)
        native = {v["id"][3:] for v in b.find(inside=card, shown=False)
                  if (v.get("id") or "").startswith("op:")}
        for op in sorted(set(wanted) - native):
            faults.append("%s: no %s (%r)" % (modifier_type, op, wanted[op]))
    assert not faults, "%d buttons of Blender's panels are not in the cards: %s" % (
        len(faults), "; ".join(faults))


def _make_same(object_type, submenu):
    def test(b):
        _same_buttons(b, object_type, submenu)
    test.__name__ = "test_same_buttons_as_blender_%s_%s" % (object_type.lower(), submenu.lower())
    return test


for _object_type, _menus in tm.MENU.items():
    for _submenu in _menus:
        _t = _make_same(_object_type, _submenu)
        globals()[_t.__name__] = _t

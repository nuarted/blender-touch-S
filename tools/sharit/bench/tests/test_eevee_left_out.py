# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""EEVEE is left out of a viewport frame in which it would draw nothing but a plain background
(12-09, `draw/intern/sharit_eevee_left_out.hh`): a scene of Grease Pencil alone under a world of
one colour, as the 2D Animation template is. The view is cleared to that colour instead.

The picture has to be the same pixel for pixel with EEVEE left out and with EEVEE running: as the
template opens, with another world colour and strength, with a transparent film, out of the
camera's view, with a light that the layers use, each in Material Preview and in Rendered. A mesh
brings EEVEE back with the next frame, and so does everything else the rule names."""

import contextlib
import os
import time

import bench

import test_gpencil_strokes as g
import test_gpencil_stroke_split as s

# The switch `gp_eevee_left_out` (True / False; None leaves it) and the rule's counts since the
# last reset: [frames that left EEVEE out, frames that ran it, why the last that ran it did].
OUT = ("import _sharit_frame\n_on = %s\n"
       "if _on is not None:\n    _sharit_frame.gp_switch('gp_eevee_left_out', _on)\n"
       "_c = _sharit_frame.gp_counters('gp_eevee_left_out.', %s)\n"
       "result = [_c.get('gp_eevee_left_out.left', 0), _c.get('gp_eevee_left_out.ran', 0),\n"
       "          _c.get('gp_eevee_left_out.why', '')]\n")
# The switch back to its default (on), the counts cleared.
DEFAULT = ("import _sharit_frame\n_sharit_frame.gp_switch('gp_eevee_left_out', None)\n"
           "_sharit_frame.gp_counters('gp_eevee_left_out.', True)\n")
SHADING = g.AREA + "_a.spaces.active.shading.type = %r\n"
VIEW = g.AREA + "result = [_a.spaces.active.shading.type, bpy.context.scene.render.engine]\n"

# Lines across the canvas on the active layer and a filled shape on the layer under it, so that
# the picture has edges, half-clear pixels and a fill over the background.
STROKES = s.HELPERS + r'''
_strokes(_gp.layers.active.current_frame().drawing, _columns(9, 40, -1.6, 1.6, -1.1, 1.1), 0.03, 0.6)
_strokes(_gp.layers.active.current_frame().drawing, _rows(5, 40, -1.5, 1.5, -0.9, 0.9), 0.015, 1.0)
_gp.update_tag()
result = len(_gp.layers.active.current_frame().drawing.strokes)
'''

WORLD = r'''
_bg = next(n for n in bpy.context.scene.world.node_tree.nodes if n.bl_idname == 'ShaderNodeBackground')
_bg.inputs["Color"].default_value = (%f, %f, %f, 1.0)
_bg.inputs["Strength"].default_value = %f
'''
FILM = "bpy.context.scene.render.film_transparent = %s\n"
PERSPECTIVE = g.AREA + "_rv.view_perspective = %r\n"
LIGHT = g.AREA + r'''
_l = bpy.data.lights.new("TestLight", 'POINT')
_l.energy = 400.0
_l.color = (1.0, 0.3, 0.1)
_o = bpy.data.objects.new("TestLight", _l)
_o.location = (0.6, -0.6, 0.4)
bpy.context.scene.collection.objects.link(_o)
_a.spaces.active.shading.use_scene_lights = True
_a.spaces.active.shading.use_scene_lights_render = True
for _layer in bpy.context.object.data.layers:
    _layer.use_lights = True
for _m in bpy.data.materials:
    if _m.is_grease_pencil:
        _m.grease_pencil.color = (0.5, 0.5, 0.5, 1.0)
result = [l.use_lights for l in bpy.context.object.data.layers]
'''
MESH = r'''
_me = bpy.data.meshes.new("TestMesh")
_me.from_pydata([(-.5, .5, -.5), (.5, .5, -.5), (.5, .5, .5), (-.5, .5, .5)], [], [(0, 3, 2, 1)])
_o = bpy.data.objects.new("TestMesh", _me)
bpy.context.scene.collection.objects.link(_o)
_o.hide_set(%s)
'''
NO_MESH = r'''
for _o in list(bpy.context.scene.objects):
    if _o.type == 'MESH':
        _me = _o.data
        bpy.data.objects.remove(_o)
        bpy.data.meshes.remove(_me)
'''


def _settle(b, seconds=2.5):
    """EEVEE's samples and anything it compiles are done."""
    time.sleep(seconds)
    s._frames(b, 4)


def _counts(b, n=4):
    b.py(OUT % ("None", "True"))
    s._frames(b, n)
    return b.py(OUT % ("None", "False"))


def _same_picture(b, tag, what):
    """The screen with EEVEE left out, with EEVEE running, and left out again: the same picture
    to the pixel. Returns the first picture."""
    pictures = []
    for i, on in enumerate((True, False, True)):
        b.py(OUT % (on, "True"))
        _settle(b)
        left, ran, why = _counts(b)
        if on:
            assert left > 0 and ran == 0, "%s: EEVEE was not left out (%d frames ran it: %s)" % (
                what, ran, why)
        else:
            assert ran > 0 and left == 0, "%s: switched off, EEVEE was still left out" % what
        pictures.append(b.picture("%s_%d_%s" % (tag, i, "out" if on else "eevee")))
    out, eevee, again = pictures
    noise = s._differ(b, out, again, tol=0)
    diff = s._differ(b, out, eevee, tol=0)
    assert noise == 0, "%s: two pictures of the same differ in %d pixels: %s" % (
        what, noise, b.last_picture)
    assert diff == 0, ("%s: the screen with EEVEE left out differs from EEVEE's in %d pixels: %s"
                       % (what, diff, b.last_picture))
    return out


def _case(b, tag, what, setup=None, both=("MATERIAL", "RENDERED")):
    g._open(b)
    pictures = {}
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        plain = None
        for shading in both:
            b.py(SHADING % shading)
            assert b.py(VIEW) == [shading, "BLENDER_EEVEE"], b.py(VIEW)
            if setup is not None and plain is None:
                _settle(b, 1.0)
                plain = b.picture("%s_before" % tag)
                setup(b)
            pictures[shading] = _same_picture(
                b, "%s_%s" % (tag, shading.lower()), "%s, %s" % (what, shading))
        return plain, pictures
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_the_template_as_it_opens_looks_the_same_without_eevee(b):
    _case(b, "leftout_template", "the 2D Animation template with strokes")


def test_the_switch_is_on_by_default_and_off_runs_eevee(b):
    """`gp_eevee_left_out` unset: EEVEE is left out; set off: EEVEE runs, as in Blender."""
    g._open(b)
    try:
        b.py(DEFAULT)
        assert b.py("import _sharit_frame\nresult = _sharit_frame.gp_switch('gp_eevee_left_out')\n") is None
        _settle(b, 1.0)
        left, ran, why = _counts(b)
        assert left > 0 and ran == 0, "unset, EEVEE ran (%s)" % why
        b.py(OUT % ("False", "True"))
        s._frames(b, 2)
        left, ran, why = _counts(b)
        assert ran > 0 and left == 0 and why == "switched off", (left, ran, why)
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_another_world_colour_looks_the_same_without_eevee(b):
    def setup(b):
        b.py(WORLD % (0.05, 0.4, 0.7, 1.0))
    plain, pictures = _case(b, "leftout_colour", "a blue world", setup)
    assert s._differ(b, plain, pictures["MATERIAL"]) > 10000, "the world's colour did not show"

    def dim(b):
        b.py(WORLD % (0.9, 0.5, 0.2, 0.35))
    plain, pictures = _case(b, "leftout_strength", "an orange world at strength 0.35", dim)
    assert s._differ(b, plain, pictures["MATERIAL"]) > 10000, "the world's strength did not show"

    def bright(b):
        b.py(WORLD % (0.3, 0.6, 0.2, 2.5))
    _case(b, "leftout_bright", "a green world at strength 2.5", bright)


def test_a_row_of_world_colours_looks_the_same_without_eevee(b):
    """Colours that sit anywhere between two of the viewport's half floats, some exactly on one,
    dark ones, bright ones, black: the clear has to land where EEVEE's own writes do."""
    colours = ((0.7, 0.7, 0.7, 1.0), (0.1, 0.2, 0.3, 1.0), (1.0, 0.5, 0.25, 1.0),
               (0.999, 0.333, 0.666, 1.0), (0.0031, 0.012, 0.045, 1.0), (0.0, 0.0, 0.0, 1.0),
               (0.8, 0.8, 0.8, 0.913), (0.37, 0.61, 0.83, 1.7), (1.0, 1.0, 1.0, 1.0),
               (0.55, 0.45, 0.35, 0.071), (0.2159, 0.5029, 0.9131, 1.0), (0.9, 0.1, 0.6, 3.3))
    g._open(b)
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        for i, colour in enumerate(_few(colours)):
            b.py(WORLD % colour)
            _same_picture(b, "leftout_row_%d" % i, "the world %r" % (colour,))
        b.py(SHADING % "RENDERED")
        for i in (0,) if FEW else (0, 3, 10):
            b.py(WORLD % colours[i])
            _same_picture(b, "leftout_row_rendered_%d" % i, "Rendered, the world %r" % (colours[i],))
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_a_transparent_film_looks_the_same_without_eevee(b):
    def setup(b):
        b.py(FILM % "True")
    plain, pictures = _case(b, "leftout_film", "a transparent film", setup)
    assert s._differ(b, plain, pictures["MATERIAL"]) > 10000, "the transparent film did not show"


def test_out_of_the_cameras_view_looks_the_same_without_eevee(b):
    def setup(b):
        b.py(PERSPECTIVE % "ORTHO")
    _case(b, "leftout_ortho", "out of the camera's view", setup)

    def persp(b):
        b.py(PERSPECTIVE % "PERSP")
    _case(b, "leftout_persp", "a perspective view", persp)


def test_a_light_the_layers_use_looks_the_same_without_eevee(b):
    def setup(b):
        assert all(b.py(LIGHT)), "a layer does not use lights"
    plain, pictures = _case(b, "leftout_light", "a light that the layers use", setup)
    assert s._differ(b, plain, pictures["MATERIAL"]) > 2000, (
        "the light did not change the strokes: %s" % b.last_picture)


def _runs(b, what, why, on, off):
    """After `on` EEVEE runs with the next frame, for the reason named; after `off` it is left
    out again."""
    b.py(OUT % ("None", "True"))
    b.py(on)
    left, ran, reason = _counts(b, 3)
    assert ran > 0 and left == 0, "%s: EEVEE left out of %d frames, ran in %d" % (what, left, ran)
    assert reason == why, "%s: the reason given is %r" % (what, reason)
    b.py(off)
    s._frames(b, 2)
    left, ran, reason = _counts(b, 3)
    assert left > 0 and ran == 0, "%s undone: EEVEE still ran (%s)" % (what, reason)


def test_a_mesh_brings_eevee_back_with_the_next_frame(b):
    g._open(b)
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        b.py(SHADING % "RENDERED")
        _settle(b, 1.5)
        left, ran, why = _counts(b)
        assert left > 0 and ran == 0, "EEVEE ran before the mesh came (%s)" % why
        before = b.picture("leftout_mesh_before")
        # The mesh: not one frame more without EEVEE.
        b.py(OUT % ("None", "True"))
        b.py(MESH % "False")
        left, ran, why = _counts(b, 3)
        assert ran > 0 and left == 0, "after the mesh came EEVEE was left out of %d frames" % left
        assert why == "something EEVEE draws is in the scene", why
        _settle(b)
        with_mesh = b.picture("leftout_mesh_with")
        assert s._differ(b, before, with_mesh) > 10000, "the mesh does not show: %s" % b.last_picture
        # Gone again: left out again, and the picture as before.
        b.py(NO_MESH)
        _settle(b, 1.0)
        left, ran, why = _counts(b)
        assert left > 0 and ran == 0, "the mesh is gone and EEVEE still runs (%s)" % why
        after = b.picture("leftout_mesh_after")
        assert s._differ(b, before, after, tol=0) == 0, (
            "the picture after the mesh went differs from before: %s" % b.last_picture)
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_everything_else_the_rule_names_brings_eevee_back(b):
    g._open(b)
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        _settle(b, 1.0)
        left, ran, why = _counts(b)
        assert left > 0 and ran == 0, "EEVEE ran in the template (%s)" % why
        _runs(b, "a hidden mesh", "something EEVEE draws is in the scene", MESH % "True", NO_MESH)
        _runs(b, "the studio light's world", "the studio light's world",
              g.AREA + "_a.spaces.active.shading.use_scene_world = False\n",
              g.AREA + "_a.spaces.active.shading.use_scene_world = True\n")
        _runs(b, "a texture in the world", "the world is more than one colour",
              "_t = bpy.context.scene.world.node_tree\n"
              "_n = _t.nodes.new('ShaderNodeTexSky')\n_n.name = 'TestSky'\n"
              "_bg = next(n for n in _t.nodes if n.bl_idname == 'ShaderNodeBackground')\n"
              "_t.links.new(_n.outputs[0], _bg.inputs['Color'])\n",
              "_t = bpy.context.scene.world.node_tree\n_t.nodes.remove(_t.nodes['TestSky'])\n")
        _runs(b, "a world volume", "the world is more than one colour",
              "_t = bpy.context.scene.world.node_tree\n"
              "_n = _t.nodes.new('ShaderNodeVolumeScatter')\n_n.name = 'TestVolume'\n"
              "_out = next(n for n in _t.nodes if n.bl_idname == 'ShaderNodeOutputWorld')\n"
              "_t.links.new(_n.outputs[0], _out.inputs['Volume'])\n",
              "_t = bpy.context.scene.world.node_tree\n_t.nodes.remove(_t.nodes['TestVolume'])\n")
        _runs(b, "a render pass", "a render pass is shown",
              g.AREA + "_a.spaces.active.shading.render_pass = 'EMISSION'\n",
              g.AREA + "_a.spaces.active.shading.render_pass = 'COMBINED'\n")
        _runs(b, "the HDRI preview", "the HDRI preview",
              g.AREA + "_a.spaces.active.overlay.show_look_dev = True\n",
              g.AREA + "_a.spaces.active.overlay.show_look_dev = False\n")
        _runs(b, "depth of field in the camera's view", "depth of field",
              "bpy.context.scene.camera.data.dof.use_dof = True\n",
              "bpy.context.scene.camera.data.dof.use_dof = False\n")
        _runs(b, "a render border", "a render border",
              "_r = bpy.context.scene.render\n_r.use_border = True\n"
              "_r.border_min_x, _r.border_max_x, _r.border_min_y, _r.border_max_y = 0.2, 0.8, 0.2, 0.8\n",
              "bpy.context.scene.render.use_border = False\n")
        _runs(b, "a Geometry Nodes modifier", "a Geometry Nodes modifier",
              "bpy.context.object.modifiers.new('TestNodes', 'NODES')\n",
              "bpy.context.object.modifiers.remove(bpy.context.object.modifiers['TestNodes'])\n")
        _runs(b, "a light probe", "something EEVEE draws is in the scene",
              "_p = bpy.data.lightprobes.new('TestProbe', 'SPHERE')\n"
              "_o = bpy.data.objects.new('TestProbe', _p)\n"
              "bpy.context.scene.collection.objects.link(_o)\n",
              "_o = bpy.data.objects['TestProbe']\n_p = _o.data\n"
              "bpy.data.objects.remove(_o)\nbpy.data.lightprobes.remove(_p)\n")
        # Solid shading never asked.
        b.py(SHADING % "SOLID")
        left, ran, why = _counts(b)
        assert left == 0 and ran == 0, "Solid shading asked about EEVEE: %d, %d" % (left, ran)
    finally:
        b.py(DEFAULT)
        g._close(b)


# What turns the view's image into the screen's: the scene's view transform, look, exposure and
# display. Each sets what this build offers and says what it set.
COLOR_MANAGEMENT = r'''
_scene = bpy.context.scene
_vs = _scene.view_settings
def _items(_owner, _prop):
    # These lists are made when asked for: a value that cannot be is refused with the list.
    import re
    try:
        setattr(_owner, _prop, "?")
    except TypeError as _e:
        return re.findall(r"'([^']+)'", str(_e).split("not found in", 1)[-1])
    return []
_which = %r
if _which == "agx":
    _vs.view_transform = 'AgX'
elif _which == "look":
    _vs.view_transform = 'Standard'
    _vs.exposure = 1.0
    _looks = [l for l in _items(_vs, "look") if l != 'None']
    if _looks:
        _vs.look = _looks[len(_looks) // 2]
elif _which == "display":
    _devices = [d for d in _items(_scene.display_settings, "display_device")
                if d != _scene.display_settings.display_device]
    if _devices:
        _scene.display_settings.display_device = _devices[0]
result = [_vs.view_transform, _vs.look, _vs.exposure, _scene.display_settings.display_device,
          _items(_scene.display_settings, "display_device")]
'''

ROW = ((0.7, 0.7, 0.7, 1.0), (0.1, 0.2, 0.3, 1.0), (1.0, 0.5, 0.25, 1.0),
       (0.999, 0.333, 0.666, 1.0), (0.0031, 0.012, 0.045, 1.0), (0.0, 0.0, 0.0, 1.0),
       (0.8, 0.8, 0.8, 0.913), (0.37, 0.61, 0.83, 1.7), (1.0, 1.0, 1.0, 1.0),
       (0.55, 0.45, 0.35, 0.071), (0.2159, 0.5029, 0.9131, 1.0), (0.9, 0.1, 0.6, 3.3))


# A repeat pass (`SHARIT_LEFTOUT_FEW=1`): the pixel tests are deterministic, so a repeat takes three
# colours of a row (a light grey, a dark one, a saturated one) instead of all of them.
FEW = os.environ.get("SHARIT_LEFTOUT_FEW") == "1"


def _few(colours):
    return [colours[i] for i in (0, 4, 3)] if FEW else list(colours)


def _row_under(b, which, expect):
    """The row of world colours under another way to the screen."""
    g._open(b)
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        _settle(b, 1.0)
        plain = b.picture("leftout_cm_%s_before" % which)
        # A colour that is not grey: a display or a look can leave grey as it is.
        b.py(WORLD % ROW[3])
        _settle(b, 1.0)
        first = b.picture("leftout_cm_%s_standard" % which)
        set_to = b.py(COLOR_MANAGEMENT % which)
        assert expect(set_to), "this build did not take the setting: %r" % (set_to,)
        for i in (0, 4, 3) if FEW else range(len(ROW)):
            colour = ROW[i]
            b.py(WORLD % colour)
            picture = _same_picture(b, "leftout_cm_%s_%d" % (which, i),
                                    "%r, the world %r" % (set_to[:4], colour))
            # (Not for another display: Blender shows any display on the window's extended sRGB
            # (`libocio_display_processor.cc`, `display_as_extended_srgb`), so a colour inside
            # sRGB looks the same on Display P3 as on sRGB, rightly.)
            if i == 3 and which != "display":
                assert s._differ(b, first, picture) > 10000, (
                    "%r did not change the picture: %s" % (set_to[:4], b.last_picture))
        return set_to
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_the_row_of_colours_under_agx_looks_the_same_without_eevee(b):
    _row_under(b, "agx", lambda v: v[0] != "Standard")


def test_the_row_of_colours_under_an_exposure_and_a_look_looks_the_same_without_eevee(b):
    _row_under(b, "look", lambda v: v[0] == "Standard" and v[1] != "None" and v[2] == 1.0)


def test_the_row_of_colours_on_another_display_looks_the_same_without_eevee(b):
    g._open(b)
    try:
        devices = b.py(COLOR_MANAGEMENT % "none")[4]
    finally:
        g._close(b)
    assert len(devices) > 1, "this build offers one display only: %r" % (devices,)
    _row_under(b, "display", lambda v: v[3] != "sRGB")


# The world's colour and strength keyed over nine frames, or the strength driven by the frame.
KEYED = r'''
_scene = bpy.context.scene
_scene.frame_start, _scene.frame_end = 1, 9
_bg = next(n for n in _scene.world.node_tree.nodes if n.bl_idname == 'ShaderNodeBackground')
for _f, _c, _s in ((1, (0.9, 0.25, 0.2, 1.0), 1.0), (9, (0.1, 0.3, 0.9, 1.0), 0.4)):
    _bg.inputs["Color"].default_value = _c
    _bg.inputs["Strength"].default_value = _s
    _bg.inputs["Color"].keyframe_insert("default_value", frame=_f)
    _bg.inputs["Strength"].keyframe_insert("default_value", frame=_f)
_scene.frame_set(1)
'''
DRIVEN = r'''
_scene = bpy.context.scene
_scene.frame_start, _scene.frame_end = 1, 9
_bg = next(n for n in _scene.world.node_tree.nodes if n.bl_idname == 'ShaderNodeBackground')
_bg.inputs["Color"].default_value = (0.3, 0.7, 0.5, 1.0)
_fc = _bg.inputs["Strength"].driver_add("default_value")
_fc.driver.type = 'SCRIPTED'
_fc.driver.expression = "0.2 + frame / 10"
_scene.frame_set(1)
'''
NO_TEXT = g.AREA + "_a.spaces.active.overlay.show_text = False\n"
FRAME_SET = "bpy.context.scene.frame_set(%d)\nresult = bpy.context.scene.frame_current\n"
FRAME = "result = bpy.context.scene.frame_current\n"
SLOW = "bpy.context.scene.render.fps = 1\nbpy.context.scene.render.fps_base = 6.0\n"
PLAY = g.AREA + ("with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                 "    bpy.ops.screen.animation_play()\n"
                 "result = bpy.context.screen.is_animation_playing\n")
STOP = g.AREA + ("with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
                 "    bpy.ops.screen.animation_cancel(restore_frame=False)\n"
                 "result = bpy.context.screen.is_animation_playing\n")


def _turn(b, what):
    """The bench copies' turn at the front for a look that must be quick, where the bench has
    one (`Bench.front`); else nothing."""
    front = getattr(b, "front", None)
    return front(what) if front else contextlib.nullcontext()


def _animated(b, tag, what, script):
    """A world that changes with the frame: the same picture without EEVEE at frames set by
    hand, and every frame of a playback shows that frame's own colour."""
    g._open(b)
    try:
        b.py(OUT % ("True", "True"))
        b.py(STROKES)
        b.py(NO_TEXT)
        b.py(script)
        at = {}
        for frame in (1, 5, 9):
            assert b.py(FRAME_SET % frame) == frame
            at[frame] = _same_picture(b, "%s_frame_%d" % (tag, frame), "%s, frame %d" % (what, frame))
        assert s._differ(b, at[1], at[9]) > 10000, "%s: frames 1 and 9 look the same" % what
        assert s._differ(b, at[1], at[5]) > 10000, "%s: frames 1 and 5 look the same" % what
        # What EEVEE shows at every frame, standing still.
        b.py(OUT % ("False", "True"))
        eevee = {}
        for frame in range(1, 10):
            b.py(FRAME_SET % frame)
            _settle(b, 1.5)
            eevee[frame] = b.picture("%s_eevee_%d" % (tag, frame))
        # Played without EEVEE, slowly enough to know which frame a picture is of.
        b.py(OUT % ("True", "True"))
        b.py(FRAME_SET % 1)
        b.py(SLOW)
        assert b.py(PLAY) is True, "the playback did not start"
        seen = {}
        end = time.time() + 60.0
        frames = []
        try:
            # (One turn at the front for the whole playback, where the bench has it: a picture
            # by itself asks the app where it is before and after, and with those two questions
            # no picture fitted inside one frame of six seconds, 12-09.)
            with _turn(b, "a playback"):
                while time.time() < end and len(seen) < 5:
                    first = b.py(FRAME)
                    time.sleep(0.35)
                    picture = b.picture("%s_played" % tag)
                    after = b.py(FRAME)
                    frames.append((first, after))
                    if after != first or first in seen:
                        continue
                    seen[first] = s._differ(b, eevee[first], picture, tol=0)
                if b.in_background() is True:
                    raise bench.BenchError("the app was in the background during the playback")
        finally:
            b.py(STOP)
        left, ran, why = b.py(OUT % ("None", "False"))
        assert ran == 0 and left > 0, "%s: EEVEE ran during the playback (%s)" % (what, why)
        assert len(seen) >= 4, "%s: pictures of only %d frames of the playback (%r)" % (
            what, len(seen), frames)
        wrong = {frame: n for frame, n in seen.items() if n}
        assert not wrong, ("%s: played frames differ from EEVEE's picture of that frame (frame: "
                           "pixels) %r" % (what, wrong))
    finally:
        b.py(DEFAULT)
        g._close(b)


def test_a_keyed_world_colour_and_strength_look_the_same_without_eevee(b):
    _animated(b, "leftout_keyed", "a keyed world colour and strength", KEYED)


def test_a_driven_world_strength_looks_the_same_without_eevee(b):
    _animated(b, "leftout_driven", "a driven world strength", DRIVEN)

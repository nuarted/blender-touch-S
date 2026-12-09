"""check_pydata4.py: the sections whose data Blender's own Python finds (`"data": "py:<expr>"`)
in the Properties, Physics and Tool tab sets, against Blender. Run in Blender:

  Blender --background --factory-startup --python tools/sharit/pydata4/check_pydata4.py -- \
      <source tree root> [<folder with the *_builtin.cc sets>]

The sets are the raw JSON strings of sharit_panel_builtin.cc, sharit_props_more_builtin.cc,
sharit_tooltab_builtin.cc and sharit_tooltab2_builtin.cc (each must parse with json.loads; the
Tool tab drafts under tools/sharit/tool_drafts*/ too). For every `py:` section:
(a) its `from` (file:line, in scripts/startup/bl_ui or Cycles' addon) holds the call or attribute
    the expression was lifted from, and the expression holds its rewritten form;
(b) the engine's wrapper (sharit_panel_bind.cc resolve_py_data, as check_value_labels.py's WRAP)
    run with C a stand-in on data made here gives "<ID type>\\x1f<ID name>\\x1f<path>" (or "" where
    None is expected), and the path resolves back (id.path_resolve) to a struct of `data_type`;
(c) every row path of the section (and its children) resolves on `data_type`, by
    tools/sharit/strip_drafts/check_strip_rna.py's resolver.
Prints one line per section and check, and last "N py: sections, M checks, K bad"."""
import glob
import importlib.util
import json
import os
import re
import sys
import types

import bpy

args = sys.argv[sys.argv.index("--") + 1:]
TREE = args[0]
SETS = args[1] if len(args) > 1 else os.path.join(TREE, "source/blender/editors/sharit")
SRC_DIRS = [os.path.join(TREE, "scripts/startup/bl_ui"), os.path.join(TREE, "intern/cycles/blender/addon")]
SET_FILES = ["sharit_panel_builtin.cc", "sharit_props_more_builtin.cc", "sharit_tooltab_builtin.cc",
             "sharit_tooltab2_builtin.cc"]

# The engine's wrapper, copied from check_value_labels.py (WRAP), EXPR substituted.
WRAP = ("(lambda name: (lambda r: '' if r is None else ((lambda o, c, i: name(o, o.path_from_id() + "
        "'.%s[%d]' % (c, i)))(*r) if isinstance(r, tuple) else name(r, '' if r == r.id_data else "
        "r.path_from_id()))))("
        "lambda o, p: '%s\x1f%s\x1f%s' % (o.id_data.bl_rna.identifier, o.id_data.name, p))("
        "(lambda C, smpte_from_frame: (EXPR))(C, bpy.utils.smpte_from_frame))")

checks = 0
bad = []


def result(where, problem=None, shown=""):
    global checks
    checks += 1
    if problem:
        bad.append("%s: %s" % (where, problem))
        print("BAD  %s: %s" % (where, problem))
    else:
        print("ok   %s %s" % (where, shown))


# ------------------------------------------------------------------ JSON

sets = []  # (set name, desc)
RAW = re.compile(r'static const char \*const (\w+) = R"JSON\(\n(.*?)\n\)JSON";', re.S)
for f in SET_FILES:
    text = open(os.path.join(SETS, f), encoding="utf-8").read()
    n = 0
    for var, body in RAW.findall(text):
        n += 1
        try:
            sets.append((var, json.loads(body)))
        except ValueError as e:
            result("%s %s" % (f, var), "does not parse: %s" % e)
    result("%s: %d raw strings parse" % (f, n))
for f in sorted(glob.glob(os.path.join(TREE, "tools/sharit/tool_drafts*/properties_tool_*.json"))):
    try:
        json.load(open(f, encoding="utf-8"))
    except ValueError as e:
        result(os.path.basename(f), "does not parse: %s" % e)
print("tool drafts parsed: %d files" % len(glob.glob(os.path.join(TREE, "tools/sharit/tool_drafts*/properties_tool_*.json"))))


def sections_of(secs, parent=None):
    for s in secs:
        yield s, parent
        yield from sections_of(s.get("children", []), s)


py_sections = [(name, s, parent) for name, d in sets for s, parent in sections_of(d["sections"])
               if str(s.get("data", "")).startswith("py:")]

# ------------------------------------------------------------------ real data

scene = bpy.data.scenes.new("PD4 Scene")
view_layer = scene.view_layers[0]


def mesh_object(name):
    me = bpy.data.meshes.new(name + " mesh")
    me.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])
    ob = bpy.data.objects.new(name, me)
    scene.collection.objects.link(ob)
    return ob


ob_nodes = mesh_object("PD4 Nodes")
ob_nodes.modifiers.new("GeometryNodes", 'NODES')
ob_plain = mesh_object("PD4 Plain")

ob_dp = mesh_object("PD4 Canvas")
dp = ob_dp.modifiers.new("Dynamic Paint", 'DYNAMIC_PAINT')
with bpy.context.temp_override(object=ob_dp, active_object=ob_dp, scene=scene):
    bpy.ops.dpaint.type_toggle(type='CANVAS')
surface = dp.canvas_settings.canvas_surfaces.active
surface.surface_format = 'VERTEX'
surface.surface_type = 'PAINT'

ob_fluid = mesh_object("PD4 Domain")
fluid = ob_fluid.modifiers.new("Fluid", 'FLUID')
fluid.fluid_type = 'DOMAIN'

world = bpy.data.worlds.new("PD4 World")
scene.world = world

cam = bpy.data.cameras.new("PD4 Camera")
cam.type = 'CUSTOM'

gpd = bpy.data.annotations.new("PD4 Annotations")
scene.annotation = gpd
layer = gpd.layers.new("Note")


def ctx(**kw):
    return types.SimpleNamespace(**kw)


def path_of(struct):
    return struct.path_from_id()


def expect(kind, idname, path):
    return "%s\x1f%s\x1f%s" % (kind, idname, path)


# Per section id (the Tool tab's annotate section has one id in every set): (a) the token the
# `from` line must hold and the token the expression must hold; (b) scenarios: (label, setup,
# C, expected answer).
def set_samples(n):
    view_layer.samples = n


def set_mist(on):
    view_layer.use_pass_mist = on


def set_debug(v):
    bpy.app.debug_value = v


def custom_keys(on):
    if on:
        cam.cycles_custom["focal_scale"] = 1.0
    elif "focal_scale" in cam.cycles_custom:
        del cam.cycles_custom["focal_scale"]


def output_a(on):
    attrs = ob_dp.data.color_attributes
    name = surface.output_name_a
    if on and name not in attrs:
        attrs.new(name, 'BYTE_COLOR', 'CORNER')
    elif not on and name in attrs:
        attrs.remove(attrs[name])


def output_b(on):
    attrs = ob_dp.data.color_attributes
    name = surface.output_name_b
    if on and name not in attrs:
        attrs.new(name, 'BYTE_COLOR', 'CORNER')
    elif not on and name in attrs:
        attrs.remove(attrs[name])


def nothing():
    pass


SURF_PATH = lambda: path_of(dp.canvas_settings.canvas_surfaces.active)
C_DP = lambda: ctx(dynamic_paint=dp, object=ob_dp)

SPECS = {
    "VIEW3D_PT_active_tool_duplicate_annotation": (
        "active_annotation_layer", "C.active_annotation_layer",
        [("active layer", nothing, lambda: ctx(active_annotation_layer=layer),
          lambda: expect("Annotation", gpd.name, 'layers["Note"]')),
         ("no layer", nothing, lambda: ctx(active_annotation_layer=None), lambda: "")]),
    "PHYSICS_PT_dp_canvas_output_a_remove": (
        "surface.output_exists(object=ob, index=0)", "output_exists(object=C.object, index=0)",
        [("paintmap exists", lambda: output_a(True), C_DP, lambda: expect("Object", ob_dp.name, SURF_PATH())),
         ("no paintmap", lambda: output_a(False), C_DP, lambda: "")]),
    "PHYSICS_PT_dp_canvas_output_a_add": (
        "surface.output_exists(object=ob, index=0)", "output_exists(object=C.object, index=0)",
        [("no paintmap", lambda: output_a(False), C_DP, lambda: expect("Object", ob_dp.name, SURF_PATH())),
         ("paintmap exists", lambda: output_a(True), C_DP, lambda: "")]),
    "PHYSICS_PT_dp_canvas_output_b_remove": (
        "surface.output_exists(object=ob, index=1)", "output_exists(object=C.object, index=1)",
        [("wetmap exists", lambda: output_b(True), C_DP, lambda: expect("Object", ob_dp.name, SURF_PATH())),
         ("no wetmap", lambda: output_b(False), C_DP, lambda: "")]),
    "PHYSICS_PT_dp_canvas_output_b_add": (
        "surface.output_exists(object=ob, index=1)", "output_exists(object=C.object, index=1)",
        [("no wetmap", lambda: output_b(False), C_DP, lambda: expect("Object", ob_dp.name, SURF_PATH())),
         ("wetmap exists", lambda: output_b(True), C_DP, lambda: "")]),
    "PHYSICS_PT_export_manta": (
        "bpy.app.debug_value == 3001", "bpy.app.debug_value == 3001",
        [("debug 3001", lambda: set_debug(3001), lambda: ctx(fluid=fluid),
          lambda: expect("Object", ob_fluid.name, 'modifiers["Fluid"].domain_settings')),
         ("debug 0", lambda: set_debug(0), lambda: ctx(fluid=fluid), lambda: "")]),
    "CYCLES_WORLD_PT_mist": (
        "view_layer.use_pass_mist", "view_layer.use_pass_mist",
        [("a layer with Mist", lambda: set_mist(True), lambda: ctx(world=world, scene=scene),
          lambda: expect("World", world.name, "mist_settings")),
         ("no layer with Mist", lambda: set_mist(False), lambda: ctx(world=world, scene=scene), lambda: ""),
         ("no world", lambda: set_mist(True), lambda: ctx(world=None, scene=scene), lambda: "")]),
    "CYCLES_CAMERA_PT_lens_custom_parameters": (
        "len(cam.cycles_custom.keys()) > 0", "len(C.camera.cycles_custom.keys()) > 0",
        [("custom keys", lambda: custom_keys(True), lambda: ctx(camera=cam),
          lambda: expect("Camera", cam.name, "cycles_custom")),
         ("no keys", lambda: custom_keys(False), lambda: ctx(camera=cam), lambda: ""),
         ("not a camera", nothing, lambda: ctx(camera=None), lambda: "")]),
    "CYCLES_RENDER_PT_sampling_advanced_layer_samples": (
        "view_layer.samples > 0", "view_layer.samples > 0",
        [("a layer with samples", lambda: set_samples(16), lambda: ctx(scene=scene),
          lambda: expect("Scene", scene.name, "cycles")),
         ("no layer samples", lambda: set_samples(0), lambda: ctx(scene=scene), lambda: "")]),
}

ID_COLLECTIONS = {"Object": "objects", "Scene": "scenes", "World": "worlds", "Camera": "cameras",
                  "Annotation": "annotations"}

# ------------------------------------------------------------------ (c): check_strip_rna's resolver

spec = importlib.util.spec_from_file_location(
    "check_strip_rna", os.path.join(TREE, "tools/sharit/strip_drafts/check_strip_rna.py"))
rna = importlib.util.module_from_spec(spec)
_argv = sys.argv
sys.argv = ["check_strip_rna.py"]  # (no files: only its functions are wanted)
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()):  # (its "0 paths, 0 bad" for no files)
    spec.loader.exec_module(rna)
sys.argv = _argv

# Its py: branch looks `data_type` up in bpy.types, which has no add-on property groups
# (CyclesRenderSettings, CyclesCustomCameraSettings): those are found as the fixed type of a
# property instead, and handed to it the same way.
FIXED_TYPES = {}
for _s in list(rna.ALL_STRUCTS.values()):
    for _p in _s.properties:
        if _p.type in {"POINTER", "COLLECTION"} and _p.fixed_type is not None:
            FIXED_TYPES.setdefault(_p.fixed_type.identifier, _p.fixed_type)


class _Types:
    def __getattr__(self, name):
        t = getattr(bpy.types, name, None)
        if t is None and name in FIXED_TYPES:
            return types.SimpleNamespace(bl_rna=FIXED_TYPES[name])
        if t is None:
            raise AttributeError(name)
        return t


rna.bpy = types.SimpleNamespace(types=_Types(), ops=bpy.ops)

# Enums whose items RNA gives by a function (`surface_type`: only PAINT without a surface): a
# literal the static items lack is checked by setting it on the real struct made here.
INSTANCES = {"DynamicPaintSurface": lambda: surface}
NOT_ITEM = re.compile(r"'(\w+)' is not an item of '(\w+)'$")


# A property of a collection's own struct (`layers.active_note` on AnnotationLayers): its walk
# follows the items' type only, so such a rooted path is resolved instead by Blender's
# RNA_path_resolve (`path_resolve`) on the real root made here.
ROOT_INSTANCES = {"scene": lambda: scene}
ROOTED = re.compile(r"(?:prop|name|search) '(\w+)\.([^']+)': '\w+' not on ")


def resolves_on_real_root(msg):
    m = ROOTED.search(msg)
    if not m or m.group(1) not in ROOT_INSTANCES:
        return False
    try:
        ROOT_INSTANCES[m.group(1)]().path_resolve(m.group(2))
        return True
    except ValueError:
        return False


def runtime_item(data_type, prop, literal):
    make = INSTANCES.get(data_type)
    if make is None:
        return False
    struct = make()
    old = getattr(struct, prop)
    try:
        setattr(struct, prop, literal)
        return getattr(struct, prop) == literal
    except TypeError:
        return False
    finally:
        setattr(struct, prop, old)

# ------------------------------------------------------------------ the checks

lines_cache = {}


def source_line(src):
    file, _, line = src.partition(":")
    for d in SRC_DIRS:
        path = os.path.join(d, file)
        if file and os.path.exists(path) and line.isdigit():
            text = lines_cache.setdefault(path, open(path, encoding="utf-8").read().split("\n"))
            n = int(line)
            return text[n - 1] if 0 < n <= len(text) else None
    return None


for set_name, sec, parent in py_sections:
    where = "%s:%s" % (set_name, sec["id"])
    expr = sec["data"][3:]
    found = SPECS.get(sec["id"])
    if found is None:
        result(where, "no check written for this py: section")
        continue
    src_token, expr_token, scenarios = found
    # (a)
    line = source_line(sec.get("from", ""))
    if line is None:
        result(where + " (a)", "no from (file:line) found: %r" % sec.get("from"))
    elif src_token not in line:
        result(where + " (a)", "from %s is not the lifted line (%r lacks %r)" % (sec["from"], line.strip()[:70], src_token))
    elif expr_token not in expr:
        result(where + " (a)", "the expression lacks %r" % expr_token)
    else:
        result(where + " (a)", shown="from %s: %s" % (sec["from"], line.strip()[:70]))
    # (b)
    data_type = sec.get("data_type", "")
    for label, setup, make_c, want in scenarios:
        setup()
        C = make_c()
        try:
            answer = eval(WRAP.replace("EXPR", expr), {"bpy": bpy, "C": C})
        except Exception as e:
            result("%s (b) %s" % (where, label), "fails: %r" % e)
            continue
        wanted = want()
        if answer != wanted:
            result("%s (b) %s" % (where, label), "gives %r, not %r" % (answer, wanted))
            continue
        if answer == "":
            result("%s (b) %s" % (where, label), shown="no data, as expected")
            continue
        kind, idname, path = answer.split("\x1f")
        try:
            owner = getattr(bpy.data, ID_COLLECTIONS[kind])[idname]
            struct = owner.path_resolve(path) if path else owner
        except Exception as e:
            result("%s (b) %s" % (where, label), "does not resolve back: %r" % e)
            continue
        if struct.bl_rna.identifier != data_type:
            result("%s (b) %s" % (where, label), "resolves to a %s, not %s" % (struct.bl_rna.identifier, data_type))
        else:
            result("%s (b) %s" % (where, label), shown="%s -> %s" % (answer.replace("\x1f", " | "), data_type))
    set_debug(0)
    # (c)
    before_total, before_bad = rna.total, len(rna.bad)
    rna.check_section(set_name, sec, [], [])
    new_bad = []
    for msg in rna.bad[before_bad:]:
        m = NOT_ITEM.search(msg)
        if m and runtime_item(data_type, m.group(2), m.group(1)):
            print("note %s: '%s' is a runtime item of '%s' (set on a real %s)" % (where, m.group(1), m.group(2), data_type))
            continue
        if resolves_on_real_root(msg):
            print("note %s: %s -- resolves by path_resolve on the real root" % (where, msg.split(": ", 1)[1]))
            continue
        new_bad.append(msg)
    if new_bad:
        result(where + " (c)", "; ".join(new_bad))
    else:
        result(where + " (c)", shown="%d paths resolve on %s" % (rna.total - before_total, data_type))

ids = sorted({s["id"] for _, s, _ in py_sections})
print("sections checked by id: " + ", ".join("%s x%d" % (i, sum(1 for _, s, _ in py_sections if s["id"] == i)) for i in ids))
print("%d py: sections, %d checks, %d bad" % (len(py_sections), checks, len(bad)))

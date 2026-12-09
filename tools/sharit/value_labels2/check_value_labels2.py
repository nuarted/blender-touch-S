"""check_value_labels2.py: the value labels of the built-in panel sets in
`sharit_panel_builtin.cc` (Tool tab Weight Paint, Render, Physics, Particles, Scene) against
Blender. Run in Blender:
`blender --background --factory-startup --python check_value_labels2.py -- <tree root>`.

First every raw JSON string (between R"JSON( and )JSON") in sharit_panel_builtin.cc and
sharit_props_more_builtin.cc is parsed with json.loads. Then, for each `value_label` row of the
sets this checker knows (by section id, below):
- its `from` (file:line) is a `label(` call (or the line just before one), or a call of a helper
  in the same file whose body draws a `label(` (Blender's `rigid_body_warning`); its caption is
  within the eight lines above (a label with no caption: one of the expression's string words or
  attribute names is);
- its expression runs as the engine runs it,
  "(lambda C, D, smpte_from_frame: (EXPR))(C, D, bpy.utils.smpte_from_frame)", with C a stand-in
  namespace (background Blender has no window) and D the section's data, on real data made here
  (particle systems, hair dynamics, a liquid domain, rigid bodies, a fluid modifier...), in every
  case listed for its section: each must give a str or None, never an exception. Some cases also
  name the value Blender would show.
Prints one line per label and case, then "N value labels, M cases, K bad"."""
import json, os, re, sys, types

import bpy

root = sys.argv[sys.argv.index("--") + 1:][0]
SH = os.path.join(root, "source", "blender", "editors", "sharit")
BL_UI = os.path.join(root, "scripts", "startup", "bl_ui")

# -- JSON of the edited files. --
json_bad = 0
json_count = 0
sets = {}
for name in ("sharit_panel_builtin.cc", "sharit_props_more_builtin.cc"):
    text = open(os.path.join(SH, name), encoding="utf-8").read()
    for m in re.finditer(r'static const char \*const (\w+) = R"JSON\((.*?)\)JSON"', text, re.S):
        json_count += 1
        try:
            sets[m.group(1)] = json.loads(m.group(2))
        except Exception as e:
            json_bad += 1
            print("JSON BAD %s %s: %s" % (name, m.group(1), e))
print("JSON: %d strings parsed, %d bad" % (json_count, json_bad))


def walk(sections, out):
    for s in sections:
        for r in s.get("rows", []):
            if "value_label" in r:
                out.append((s["id"], r))
        walk(s.get("children", []), out)


labels = []
for key in ("k_properties_tool_weight_paint", "k_properties_render", "k_properties_physics",
            "k_properties_particles", "k_properties_scene"):
    walk(sets[key]["sections"], labels)

# -- Real data. --
scene = bpy.context.scene
scene.render.engine = 'CYCLES'
ob = bpy.data.objects.get("Cube")
bpy.context.view_layer.objects.active = ob

# Weight paint (tool settings made by entering the mode; a brush if one can be made active).
bpy.ops.object.mode_set(mode='WEIGHT_PAINT')
wp = scene.tool_settings.weight_paint
bpy.ops.object.mode_set(mode='OBJECT')
wp_brush_note = "brush %r" % (wp.brush.name if wp and wp.brush else None)

# Hair particle system with hair dynamics.
hair_ob = bpy.data.objects.new("SHT hair", ob.data.copy())  # (faces to grow hair on)
scene.collection.objects.link(hair_ob)
hair_ob.modifiers.new("hair", 'PARTICLE_SYSTEM')
hair = hair_ob.particle_systems[0]
hair.settings.type = 'HAIR'
hair.use_hair_dynamics = True
bpy.context.view_layer.update()

# Emitter particle system with fluid physics (Classical and DDR).
emit_ob = bpy.data.objects.new("SHT emitter", bpy.data.meshes.new("SHT emitter"))
scene.collection.objects.link(emit_ob)
emit_ob.modifiers.new("emit", 'PARTICLE_SYSTEM')
emit = emit_ob.particle_systems[0]
emit.settings.physics_type = 'FLUID'

# A liquid domain: Blender makes its FLIP particle system (settings.is_fluid).
dom_ob = bpy.data.objects.new("SHT domain", bpy.data.meshes.new("SHT domain"))
scene.collection.objects.link(dom_ob)
fluid_md = dom_ob.modifiers.new("Fluid", 'FLUID')
fluid_md.fluid_type = 'DOMAIN'
fluid_md.domain_settings.domain_type = 'LIQUID'
bpy.context.view_layer.update()
fluid_psys = next((p for p in dom_ob.particle_systems if p.settings.is_fluid), None)

# Rigid bodies: a compound parent with children (one with a rigid body, one without).
bpy.ops.rigidbody.world_add()


def add_rigid_body(o):
    bpy.context.view_layer.objects.active = o
    with bpy.context.temp_override(object=o, active_object=o, selected_objects=[o]):
        bpy.ops.rigidbody.object_add()


rb_parent = bpy.data.objects.new("SHT rb parent", bpy.data.meshes.new("SHT rb parent"))
scene.collection.objects.link(rb_parent)
add_rigid_body(rb_parent)
rb_parent.rigid_body.collision_shape = 'COMPOUND'
rb_child_plain = bpy.data.objects.new("SHT rb child", bpy.data.meshes.new("SHT rb child"))
scene.collection.objects.link(rb_child_plain)
rb_child_plain.parent = rb_parent
rb_lonely = bpy.data.objects.new("SHT rb lonely", bpy.data.meshes.new("SHT rb lonely"))
scene.collection.objects.link(rb_lonely)
add_rigid_body(rb_lonely)
rb_lonely.rigid_body.collision_shape = 'COMPOUND'
rb_parent2 = bpy.data.objects.new("SHT rb parent2", bpy.data.meshes.new("SHT rb parent2"))
scene.collection.objects.link(rb_parent2)
add_rigid_body(rb_parent2)
rb_parent2.rigid_body.collision_shape = 'COMPOUND'
rb_child_body = bpy.data.objects.new("SHT rb child2", bpy.data.meshes.new("SHT rb child2"))
scene.collection.objects.link(rb_child_body)
add_rigid_body(rb_child_body)
rb_child_body.parent = rb_parent2
cache = scene.rigidbody_world.point_cache
# Step a few frames so the hair solver has a result and the caches have info.
for f in (1, 2, 3):
    scene.frame_set(f)
hair_eval = hair_ob.evaluated_get(bpy.context.evaluated_depsgraph_get()).particle_systems[0]


def ctx(**kw):
    base = dict(scene=scene, blend_data=bpy.data, tool_settings=scene.tool_settings, window=None,
                object=ob, particle_system=None)
    base.update(kw)
    return types.SimpleNamespace(**base)


def hires():
    scene.render.resolution_x, scene.render.resolution_y = 7680, 4320


def lores():
    scene.render.resolution_x, scene.render.resolution_y = 1920, 1080


NO_CHILD = "There are no child rigid bodies"
# Section id -> cases: (case name, C, D, setup or None, expected value or ...).
ANY = ...
cases = {
    "VIEW3D_PT_active_tool_duplicate": [("weight paint, " + wp_brush_note, ctx(), wp, None, ANY)],
    "CYCLES_RENDER_PT_sampling_path_guiding": [
        ("1920x1080", ctx(), scene.cycles, lores, None),
        ("7680x4320", ctx(), scene.cycles, hires, "May work poorly with render tiling"),
    ],
    "RENDER_PT_color_management_advanced": [("factory config", ctx(), scene, None, ANY)],
    "PHYSICS_PT_rigid_body_collisions": [
        ("compound, plain child", ctx(object=rb_parent), rb_parent.rigid_body, None, NO_CHILD),
        ("compound, no children", ctx(object=rb_lonely), rb_lonely.rigid_body, None, NO_CHILD),
        ("compound, rigid child", ctx(object=rb_parent2), rb_parent2.rigid_body, None, None),
    ],
    "PHYSICS_PT_fluid": [("domain", ctx(object=dom_ob), fluid_md, None,
                          None if bpy.app.build_options.fluid else "Built without Fluid modifier")],
    "PARTICLE_PT_context_particles": [
        ("liquid FLIP system", ctx(object=dom_ob, particle_system=fluid_psys), dom_ob, None, ANY),
        ("emitter system", ctx(object=emit_ob, particle_system=emit), emit_ob, None, ANY),
    ],
    "PARTICLE_PT_hair_dynamics": [
        ("hair dynamics on", ctx(object=hair_ob, particle_system=hair), hair, None, ANY),
        # (The solver's result is on the evaluated copy in background Blender.)
        ("evaluated", ctx(object=hair_ob, particle_system=hair_eval), hair_eval, None, ANY),
    ],
    "PARTICLE_PT_physics_fluid_advanced": [
        ("Classical", ctx(object=emit_ob, particle_system=emit), emit.settings.fluid,
         lambda: setattr(emit.settings.fluid, "solver", 'CLASSICAL'),
         "{:g}".format(pow(emit.settings.mass / emit.settings.fluid.rest_density, 1.0 / 3.0))),
        ("DDR", ctx(object=emit_ob, particle_system=emit), emit.settings.fluid,
         lambda: setattr(emit.settings.fluid, "solver", 'DDR'), ANY),
    ],
    "SCENE_PT_rigid_body_cache": [("rigid body world cache", ctx(), cache, None, ANY)],
}

lines_cache = {}


def source_lines(file):
    path = os.path.join(root, file) if "/" in file else os.path.join(BL_UI, file)
    if not os.path.exists(path):
        return None
    return lines_cache.setdefault(path, open(path, encoding="utf-8").read().split("\n"))


def check_from(caption, expr, src):
    problems = []
    file, _, line = src.partition(":")
    text = source_lines(file) if file else None
    if text is None or not line.isdigit():
        return ["no from (file:line): %r" % src]
    n = int(line)
    here = text[n - 1] if 0 < n <= len(text) else ""
    prev = text[n - 2] if n > 1 else ""
    near = "\n".join(text[max(0, n - 9):n + 1])
    is_label = "label(" in here or "label(" in prev
    if not is_label:
        # A helper that draws the label (`rigid_body_warning(layout, "...")`).
        m = re.match(r"\s*(\w+)\(", here)
        if m:
            src_text = "\n".join(text)
            d = re.search(r"^def %s\(.*?(?=^\S)" % re.escape(m.group(1)), src_text + "\nX", re.S | re.M)
            is_label = bool(d and "label(" in d.group(0))
    if not is_label:
        problems.append("line %d is not a label: %r" % (n, here.strip()[:60]))
    if caption:
        if caption.lower() not in near.lower():
            problems.append("caption %r not within the lines above %d" % (caption, n))
    else:
        words = [w for w in re.findall(r"'([^']{4,})'", expr) if re.search(r"[a-z]{3}", w) and "{" not in w]
        words += re.findall(r"\.([a-z_]{4,})", expr)
        if not any(w.lower() in near.lower() for w in words):
            problems.append("none of %r within the lines above %d" % (words[:4], n))
    return problems


total_bad = 0
total_cases = 0
for sec_id, row in labels:
    caption, expr, src = row["text"], row["value_label"], row.get("from", "")
    problems = check_from(caption, expr, src)
    sec_cases = cases.get(sec_id)
    if not sec_cases:
        problems.append("no data case for section %s" % sec_id)
        sec_cases = []
    results = []
    for name, C, D, setup, expected in sec_cases:
        if setup:
            setup()
        full = "(lambda C, D, smpte_from_frame: (%s))(C, D, bpy.utils.smpte_from_frame)" % expr
        try:
            value = eval(full, {"bpy": bpy, "C": C, "D": D})
        except Exception as e:
            value = e
        total_cases += 1
        ok = value is None or isinstance(value, str)
        if not ok:
            problems.append("%s: %r" % (name, value))
        # (The expected value applies to the label whose caption or words it matches.)
        if ok and expected is not ANY and len([r for s, r in labels if s == sec_id]) == 1 and value != expected:
            problems.append("%s: expected %r, got %r" % (name, expected, value))
        results.append("%s=%r" % (name, value))
    total_bad += 1 if problems else 0
    print("%-36s %-24s %-42s %s" % (sec_id[:36], repr(caption)[:24], src,
                                     ("ok " + "; ".join(results)) if not problems else
                                     "BAD " + "; ".join(problems)))

print("%d value labels, %d cases, %d bad; JSON %d/%d parsed" % (
    len(labels), total_cases, total_bad, json_count - json_bad, json_count))

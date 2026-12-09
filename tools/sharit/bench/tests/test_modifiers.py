# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
The Properties dock's Modifiers tab, modifier by modifier (the user, 11-28: "a lot of modifiers
dont work").

For every modifier type Blender's Add Modifier menu offers for the object, one test:

1. adds it by touch through the native Add Modifier menu and reads from Blender that it is there;
2. compares the settings its native card shows with the settings Blender's own panel shows for
   the same modifier (Blender's panel is read in Desktop style, `Bench.blender_ui()`);
3. sets every setting by touch (a switch, a number typed on the pad, a choice from its menu, a
   data-block or a name from its list) and reads the value back from Blender; what the value
   should be is what the same assignment gives through Python (Blender's own limits apply);
4. works the card's header: the show toggles (with the other settings), then Delete.

After the add and after every value set by touch the test also asks whether the object followed:
the mesh the 3D view shows must be the one Blender computes from the new settings, and the view
must have been drawn again (`look()`, `not_followed()`).

A test collects every fault of its modifier and fails with the list; each run also writes the
faults to `~/Developer/sharit_bench/results/modifier_sweep/<object>_<type>.json`, for the
breakdown by cause. The header's menu (Apply, Duplicate, Move) has tests of its own below.
"""

import glob
import json
import math
import os
import re
import time

import bench

# Blender's menu (`scripts/startup/bl_ui/properties_data_modifier.py`): what each submenu of
# Add Modifier offers, per object type, in Blender's order.
MENU = {
    "MESH": {
        "Edit": ["DATA_TRANSFER", "MESH_CACHE", "MESH_SEQUENCE_CACHE", "UV_PROJECT", "UV_WARP",
                 "VERTEX_WEIGHT_EDIT", "VERTEX_WEIGHT_MIX", "VERTEX_WEIGHT_PROXIMITY"],
        "Generate": ["ARRAY", "BEVEL", "BOOLEAN", "BUILD", "DECIMATE", "EDGE_SPLIT", "MASK",
                     "MIRROR", "MULTIRES", "REMESH", "SCREW", "SKIN", "SOLIDIFY", "SUBSURF",
                     "TRIANGULATE", "VOLUME_TO_MESH", "WELD", "WIREFRAME"],
        "Deform": ["ARMATURE", "CAST", "CURVE", "DISPLACE", "HOOK", "LAPLACIANDEFORM", "LATTICE",
                   "MESH_DEFORM", "SHRINKWRAP", "SIMPLE_DEFORM", "SMOOTH", "CORRECTIVE_SMOOTH",
                   "LAPLACIANSMOOTH", "SURFACE_DEFORM", "WARP", "WAVE"],
        "Normals": ["NORMAL_EDIT", "WEIGHTED_NORMAL"],
        "Physics": ["CLOTH", "COLLISION", "DYNAMIC_PAINT", "EXPLODE", "FLUID", "OCEAN",
                    "PARTICLE_INSTANCE", "PARTICLE_SYSTEM", "SOFT_BODY"],
    },
}
# The menu's own words where they are not the type's name.
MENU_TEXT = {"ARRAY": "Array (Legacy)"}

# (A folder per build: the master's runs and a worker's don't write over each other's reports.)
_WHO = os.path.basename(os.environ.get("SHARIT_BENCH_BUILD", "")).replace("build_ios_bench", "").strip("_")
RESULTS = os.path.join(bench.BENCH_DIR, "results", "modifier_sweep" + ("_" + _WHO if _WHO else ""))

# Things for the settings to point at: an empty, a second mesh (with a particle system), a
# curve, a lattice, an armature, a texture, a collection, and a vertex group on the object.
SETUP = r"""
import bpy
scene = bpy.context.scene
ob = bpy.context.view_layer.objects.active or bpy.data.objects[0]
def _add(name, data, at):
    o = bpy.data.objects.new(name, data)
    o.location = at
    scene.collection.objects.link(o)
    return o
_add("Target", None, (4, 0, 0))
_m = bpy.data.meshes.new("OtherMesh")
_m.from_pydata([(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)], [], [(0, 1, 2, 3)])
_other = _add("Other", _m, (0, 4, 0))
_other.modifiers.new("Particles", 'PARTICLE_SYSTEM')
_c = bpy.data.curves.new("PathCurve", 'CURVE')
_s = _c.splines.new('BEZIER')
_s.bezier_points.add(1)
_s.bezier_points[1].co = (2, 0, 0)
_add("Path", _c, (0, -4, 0))
_add("Cage", bpy.data.lattices.new("CageLattice"), (-4, 0, 0))
_a = bpy.data.armatures.new("RigArmature")
_add("Rig", _a, (0, 0, 4))
bpy.data.textures.new("Tex", 'CLOUDS')
_col = bpy.data.collections.new("Things")
scene.collection.children.link(_col)
if ob.type in {'MESH', 'LATTICE'}:
    ob.vertex_groups.new(name="Group")
if ob.type == 'MESH':
    ob.data.color_attributes.new("Col", 'BYTE_COLOR', 'CORNER')
for o in bpy.context.view_layer.objects:
    o.select_set(o == ob)
bpy.context.view_layer.objects.active = ob
result = ob.name
"""

MODIFIERS = "result = [[m.name, m.type] for m in bpy.context.object.modifiers]"
# A modifier's address as Blender's own buttons and the native controls give it.
MODIFIER_KEY = ("m = bpy.context.object.modifiers[%d]\n"
                "result = 'bpy.data.objects[\"%%s\"].%%s' %% (m.id_data.name, m.path_from_id())")


def type_names(b):
    return dict(b.py("result = [[i.identifier, i.name] for i in "
                     "bpy.types.Modifier.bl_rna.properties['type'].enum_items]"))


# ---------------------------------------------------------------------- Blender's own panel

def _build_stamp():
    """Changes when the bench app is built again (Blender's panels may have changed with it):
    the built program's time, not the packaged copy's (packaging signs it anew every turn)."""
    build = os.environ.get("SHARIT_BENCH_BUILD", os.path.expanduser("~/Developer/build_ios_bench"))
    program = os.path.join(build, "bin", "Release", "Blender.app", "Blender")
    return int(os.path.getmtime(program)) if os.path.isfile(program) else 0


def _relative(key, modifier):
    """A property's key without the modifier's own address (the modifier's name differs between
    two runs; a property of another data-block, a texture's, keeps its whole key)."""
    if key and modifier and key.startswith(modifier + "."):
        return key[len(modifier) + 1:]
    return key


def read_panel(b, modifier, what="Blender's own panel", timeout=20.0):
    """Blender's own panel of the modifier at the address `modifier`, as it is laid out now with
    every sub-panel open (Desktop style): `props` (key relative to the modifier: its button type,
    whether Blender greys it or locks it), `ops` (its operator buttons) and `panels`. Read until
    two readings agree."""
    b.blender_ui(expand=True)
    found = None
    end = time.time() + timeout
    while True:
        time.sleep(0.35)
        blocks = [k for k in b.blender_ui() if k.get("panel_data") == modifier]
        props, ops = {}, []
        for block in blocks:
            for but in block["buttons"]:
                if but["type"] in ("Decorator", "Separator", "Label", "Roundbox"):
                    continue
                if but.get("key"):
                    entry = props.setdefault(_relative(but["key"], modifier), {
                        "type": but["type"], "panel": block.get("panel", ""),
                        "text": but.get("text", "")})
                    if but.get("disabled"):
                        entry["disabled"] = 1
                    if but.get("inactive"):
                        entry["inactive"] = 1
                elif but.get("op"):
                    ops.append({"op": but["op"], "text": but.get("text", ""),
                                "panel": block.get("panel", "")})
        now = {"props": props, "ops": ops, "panels": [k.get("panel", "") for k in blocks]}
        if blocks and now == found:
            return found
        found = now
        if time.time() > end:
            raise AssertionError("%s did not settle" % what)


def desktop_with(b, object_type, modifier_type):
    """Desktop style, the tests' scene, the Properties editor on the Modifiers tab and one
    modifier of the type added: its address."""
    b.reset("CLASSIC")
    make_object(b, object_type)
    b.py(SETUP)
    b.py("for a in bpy.context.window.screen.areas:\n"
         "    if a.type == 'PROPERTIES':\n"
         "        a.spaces.active.context = 'MODIFIER'\n"
         "bpy.ops.object.modifier_add(type=%r)\n" % modifier_type)
    return b.py(MODIFIER_KEY % -1)


def cached(kind):
    """A file of results kept per build of the app: its path and what it holds."""
    path = os.path.join(RESULTS, "%s_%d.json" % (kind, _build_stamp()))
    cache = {}
    if os.path.exists(path):
        with open(path) as f:
            cache = json.load(f)
    return path, cache


def keep(path, cache):
    os.makedirs(RESULTS, exist_ok=True)
    with open(path, "w") as f:
        json.dump(cache, f, indent=1, sort_keys=True)


def blender_panel(b, object_type, modifier_type):
    """What Blender's own panel of the modifier shows in its default state (see `read_panel`).
    Read in Desktop style from a scene set up as the tests' own; kept in a file per build of the
    app. Leaves the app in Desktop style: `reset()` after it."""
    path, cache = cached("blender")
    name = "%s/%s" % (object_type, modifier_type)
    if name not in cache:
        modifier = desktop_with(b, object_type, modifier_type)
        cache[name] = read_panel(b, modifier, "Blender's own panel for %s" % name)
        keep(path, cache)
    return cache[name]


# ---------------------------------------------------------------------- the native tab

def make_object(b, object_type):
    """The object the modifiers go on: the factory file's cube for a mesh, else a new object of
    the type, active and alone selected."""
    if object_type == "MESH":
        return
    raise AssertionError("no object recipe for %s yet" % object_type)


def open_modifiers_tab(b):
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Modifiers", cls="SKTabButton"))
    return b.wait_for(text="Add Modifier", cls="SKButton")


def menu_item(b, text, timeout=5.0):
    return b.wait_for(text=text, cls="SKOverlayRowCell", timeout=timeout)


def add_by_touch(b, submenu, text):
    b.tap(b.wait_for(text="Add Modifier", cls="SKButton"))
    b.tap(menu_item(b, submenu))  # (Its submenu opens beside the menu.)
    b.tap(menu_item(b, text))


def card_of(b, name):
    """The native card of the modifier called `name` (it may be further down the list)."""
    return b.wait_for(ident="SHARIT_PT_modifier@" + name, cls="SKSection", shown=False)


def scroll_view_of(b, view, views):
    p = view["p"]
    while p >= 0:
        if "scroll" in views[p] and views[p]["vis"][3] > 0:
            return views[p]
        p = views[p]["p"]
    return None


def _scroll_towards(b, view):
    """One drag of the list the view is in, towards showing it (a finger on the rows' label
    side). False when there is nothing to scroll or it is where it should be."""
    scroll = scroll_view_of(b, view, b.views(refresh=False))
    if scroll is None:
        return False
    sx, sy, sw, sh = scroll.visible
    delta = (view.frame[1] + view.frame[3] / 2.0) - (sy + sh / 2.0)
    delta = max(-sh * 0.55, min(sh * 0.55, delta))
    if abs(delta) < 4.0:
        return False
    x = sx + sw * 0.18
    y = sy + sh / 2.0 + delta / 2.0
    b.drag((x, y), (x, y - delta), ms=260, end_hold_ms=180, settle=0.1)
    b.wait_still(scroll)  # (A tap on a list that still moves only stops it.)
    return True


def reach(b, tries=14, **how):
    """The first view that fits `how`, scrolled to where a touch reaches all of it: the dock's
    list is dragged as a finger drags it. None when it is not there or cannot be reached."""
    for _ in range(tries):
        found = b.find(shown=False, **how)
        if not found:
            return None
        v = found[0]
        if v.shown_fully and v.reachable:
            return v
        if v.frame[2] <= 0 or v.frame[3] <= 0:
            return None  # (In a folded section.)
        if not _scroll_towards(b, v):
            return v if v.reachable else None
    return None


def need(b, **how):
    """As `reach()`, and the test fails when a touch cannot reach the view."""
    view = reach(b, **how)
    if view is None:
        shown = b.find(shown=False, **how)
        raise AssertionError("a touch cannot reach %r (%s)" % (
            how.get("text") or how.get("ident"),
            "it is there: %r, hit %s" % (shown[0], shown[0].get("hit")) if shown else "it is not there"))
    return view


def open_folded_sections(b, card):
    """Every folded section of the card opened by a tap on its header (Blender's sub-panels)."""
    for _ in range(40):
        folded = [h for h in b.find(cls="SKSectionHeader", inside=card, shown=False)
                  if h.get("v") == "Collapsed"]
        if not folded:
            return
        header = folded[0]
        if header.shown_fully and header.reachable:
            b.tap(header)
        elif not _scroll_towards(b, header):
            raise AssertionError("the folded section %r cannot be reached" % header.text)
        card = b.one(ident=card["id"], cls="SKSection", shown=False)
    raise AssertionError("the card's sections would not all open")


def native_props(b, card):
    """The card's property controls by key (relative keys are made by the caller)."""
    out = {}
    for v in b.find(inside=card, shown=False):
        key = bench.Bench.prop_key(v)
        if key and key not in out:
            out[key] = v
    return out


# ---------------------------------------------------------------------- setting a value by touch

FLOATS = [0.25, 0.5, 0.75, 2.0, 3.0, 1.5, 10.0, 30.0, 45.0, 0.1, 0.05, 0.01, -0.5, -2.0, 100.0]
INTS = [2, 3, 5, 1, 4, 8, 12, 0, -1, 20, 100]
SET = (bench.Bench._JSON +
       "import math\n"
       "_o = eval(%r)\n"
       "_old = getattr(_o, %r)\n"
       "_i = %d\n"
       "def _get():\n"
       "    v = getattr(_o, %r)\n"
       "    return _j(v[_i] if _i >= 0 else v)\n"
       "def _set(v):\n"
       "    if _i >= 0:\n"
       "        getattr(_o, %r)[_i] = v\n"
       "    else:\n"
       "        setattr(_o, %r, v)\n")


def _trial(b, info, values):
    """What each value becomes when Blender itself is given it (through Python), the first that
    changes the property: (value, what Blender then holds), or None. The property is put back."""
    head = SET % (info["owner"], info["identifier"], info["index"], info["identifier"],
                  info["identifier"], info["identifier"])
    return b.py(head + (
        "_before = _get()\n"
        "result = None\n"
        "for _v in %r:\n"
        "    try:\n"
        "        _set(_v)\n"
        "    except Exception:\n"
        "        continue\n"
        "    _after = _get()\n"
        "    if _after != _before:\n"
        "        result = [_v, _after]\n"
        "        break\n"
        "if %r:\n"
        "    _set(_before)\n"
        "else:\n"
        "    setattr(_o, %r, _old)\n" % (values, info["type"] != "POINTER", info["identifier"])))


def _put_back(b, info, value):
    head = SET % (info["owner"], info["identifier"], info["index"], info["identifier"],
                  info["identifier"], info["identifier"])
    b.py(head + "_set(%r)\n" % (value,))


def _same(a, c):
    if isinstance(a, float) or isinstance(c, float):
        try:
            return abs(a - c) <= 1e-4 * max(1.0, abs(a), abs(c))
        except TypeError:
            return False
    return a == c


# What the 3D view shows of the object, without asking Blender to compute anything: the object's
# evaluated mesh as it stands in the view layer's own dependency graph, and how often the 3D view
# has been drawn (a draw callback counts, put in once per run of the app).
LOOK = r"""
import sys, types
_state = sys.modules.setdefault('sharit_bench_state', types.ModuleType('sharit_bench_state'))
if not hasattr(_state, 'draws'):
    _state.draws = 0
    def _drawn():
        _state.draws += 1
    _state.handle = bpy.types.SpaceView3D.draw_handler_add(_drawn, (), 'WINDOW', 'POST_VIEW')
def _stats(dg):
    ob = bpy.context.object
    me = ob.evaluated_get(dg).data if ob else None
    if me is None or not hasattr(me, 'vertices'):
        return None
    n = len(me.vertices)
    def _sum(data, name, width):
        v = [0.0] * (len(data) * width)
        data.foreach_get(name, v)
        # (Two sums: a centred shape scaled keeps the first at zero.)
        return [round(sum(c * (1 + i % 7) for i, c in enumerate(v)), 2),
                round(sum(c * c * (1 + i % 5) for i, c in enumerate(v)), 2)]
    out = [n, len(me.polygons), _sum(me.vertices, 'co', 3), _sum(me.loops, 'vertex_index', 1)]
    if n <= 50000:
        # What a modifier that moves nothing changes: normals, UVs, colours, weights.
        out.append(_sum(me.corner_normals, 'vector', 3))
        out.append([_sum(l.data, 'uv', 2) for l in me.uv_layers])
        out.append([_sum(a.data, 'color', 4) for a in me.color_attributes])
        out.append(round(sum(g.weight * (1 + g.group) * (1 + v.index % 7)
                             for v in me.vertices for g in v.groups), 3))
    return out
"""


def look(b):
    """The object as the 3D view has it now: {'shown': its mesh's vertex count, face count and a
    sum over its coordinates, 'draws': the 3D view's draw count}. Nothing is computed for it."""
    return b.py(LOOK + "result = {'shown': _stats(bpy.context.view_layer.depsgraph), "
                       "'draws': _state.draws}\n", timeout=60.0)


def computed(b):
    """The object as Blender computes it from its settings now (told that it changed)."""
    return b.py(LOOK + "bpy.context.object.update_tag()\n"
                       "if bpy.context.object.data:\n    bpy.context.object.data.update_tag()\n"
                       "result = _stats(bpy.context.evaluated_depsgraph_get())\n", timeout=60.0)


def not_followed(b, before, kinds=None):
    """After a touch changed something: did the object follow? `before` is `look()` from before
    the touch; call this as the first thing after it (a script of the test's own in between could
    hide a fault). The fault's text, or None:
    - the view still has the old mesh though the settings give another (the control set the
      value without telling Blender: the user's "the field dosent seem to do anything");
    - the mesh changed and the 3D view was not drawn again."""
    time.sleep(0.35)  # (Blender's next turns of its loop.)
    now = look(b)
    # An empty mesh is the view's data not evaluated yet (its copies not filled), not the old
    # mesh: Blender's loop has not come round, which a busy whole-set run can delay (12-04,
    # `mesh_deform_lattice`: the cube drawn whole, the read empty). Read again for a while
    # before `computed()`, which evaluates that very depsgraph and would hide the difference.
    # A control that never told Blender leaves the old mesh, never an empty one: still caught.
    deadline = time.time() + 2.0
    had = before["shown"] and before["shown"][0] > 0  # (A result empty before: no wait.)
    while had and now["shown"] and now["shown"][0] == 0 and time.time() < deadline:
        time.sleep(0.1)
        now = look(b)
    should = computed(b)
    if kinds is not None and should != before["shown"]:
        kinds["changed the result"] = kinds.get("changed the result", 0) + 1
    if now["shown"] != should:
        return "the object in the view did not follow (it shows %r, the settings give %r)" % (
            now["shown"], should)
    if should != before["shown"] and now["draws"] == before["draws"]:
        return "the object changed, the 3D view was not drawn again"
    return None


def _number_text(value):
    text = ("%.6f" % value).rstrip("0").rstrip(".") if isinstance(value, float) else str(value)
    return text


def drive(b, key, kinds):
    """Sets the property `key` by touch through its native control and reads it back. Returns a
    fault's text, or None. `kinds` counts what was done (for the report)."""
    try:
        info = b.prop_info(key)
    except bench.ScriptError as e:
        return "its key does not name a Blender property (%s)" % str(e).strip().splitlines()[-1]
    ident = "prop:" + key
    view = reach(b, ident=ident)
    if view is None:
        return "its control cannot be reached by a touch (covered, cut off or in a section that will not open)"
    cls = view.cls
    get = "%s.%s%s" % (info["owner"], info["identifier"],
                       "[%d]" % info["index"] if info["index"] >= 0 else "")
    before = b.value(get)
    if not info["editable"]:
        kinds["locked"] = kinds.get("locked", 0) + 1
        if view.get("ctl") and view.get("en", 1):
            return "Blender does not let it be edited now, the native control is enabled"
        return None

    if info["type"] == "BOOLEAN":
        kinds["switch"] = kinds.get("switch", 0) + 1
        seen = look(b)
        b.tap(view, settle=0.05)
        old_object = not_followed(b, seen, kinds)
        after = b.value(get)
        if after == before:
            return "a tap did not change it (%r)" % (before,)
        view = reach(b, ident=ident)
        if view is None:
            _put_back(b, info, before)
            return "after its tap its control is gone"
        b.tap(view, settle=0.3)
        if b.value(get) != before:
            _put_back(b, info, before)
            return "a second tap did not change it back"
        if old_object:
            return "the value arrived, " + old_object
        return None

    if info["type"] in ("INT", "FLOAT"):
        if cls != "SKNumberField":
            kinds["other:" + cls] = kinds.get("other:" + cls, 0) + 1
            return None  # (A colour, a direction's ball: their own tests.)
        kinds["number"] = kinds.get("number", 0) + 1
        degrees = info["unit"] == "ROTATION"
        values = INTS if info["type"] == "INT" else FLOATS
        trial = _trial(b, info, [math.radians(v) if degrees else v for v in values])
        if trial is None:
            kinds["fixed"] = kinds.get("fixed", 0) + 1
            return None  # (Blender itself keeps it where it is now.)
        typed = math.degrees(trial[0]) if degrees else trial[0]
        seen = look(b)
        try:
            b.type_number(view, _number_text(round(typed, 4) if degrees else typed))
        except AssertionError as e:
            return "typing a number: %s" % e
        old_object = not_followed(b, seen, kinds)
        after = b.value(get)
        _put_back(b, info, before)
        if not _same(after, trial[1]):
            return "typed %s: Blender has %r, through Python it becomes %r (was %r)" % (
                _number_text(typed), after, trial[1], before)
        if old_object:
            return "the value arrived, " + old_object
        return None

    if info["type"] == "ENUM" and not info.get("flag"):
        kinds["choice"] = kinds.get("choice", 0) + 1
        trial = _trial(b, info, [i[0] for i in info["items"]])
        if trial is None:
            kinds["fixed"] = kinds.get("fixed", 0) + 1
            return None
        name = dict(info["items"])[trial[0]]
        # The trial set the property through Python and back, and Blender may have rebuilt the
        # panel: the control is found again (a view held from before is gone).
        view = reach(b, ident=ident)
        if view is None:
            return "after Blender was given its values its control is gone"
        seen = look(b)
        fault = pick_choice(b, view, name)
        old_object = None if fault else not_followed(b, seen, kinds)
        after = b.value(get)
        _put_back(b, info, before)
        if fault:
            return fault
        if after != trial[1]:
            return "picked %r: Blender has %r, expected %r" % (name, after, trial[1])
        if old_object:
            return "the value arrived, " + old_object
        return None

    if info["type"] == "ENUM":
        kinds["flags"] = kinds.get("flags", 0) + 1
        toggles = b.find(cls="SKToggleButton", inside=view)
        if not toggles:
            return "a set of options with no toggle to tap"
        b.tap(toggles[0], settle=0.3)
        after = b.value(get)
        _put_back(b, info, set(before))
        if after == before:
            return "a tap on %r did not change the set (%r)" % (toggles[0].text, before)
        return None

    if info["type"] == "POINTER":
        kinds["data-block"] = kinds.get("data-block", 0) + 1
        names = ["Target", "Other", "Path", "Cage", "Rig", "Tex", "Things"]
        # (Which of the scene's things Blender lets the property hold, through Python.)
        fits = b.py(
            "_o = eval(%r)\n"
            "_old = _o.%s\n"
            "result = []\n"
            "for _n in %r:\n"
            "    for _c in (bpy.data.objects, bpy.data.textures, bpy.data.collections,\n"
            "               bpy.data.materials, bpy.data.images):\n"
            "        _v = _c.get(_n)\n"
            "        if _v is None:\n"
            "            continue\n"
            "        try:\n"
            "            _o.%s = _v\n"
            "        except Exception:\n"
            "            continue\n"
            "        if _o.%s == _v:\n"
            "            result.append(_n)\n"
            "_o.%s = _old\n" % (info["owner"], info["identifier"], names, info["identifier"],
                               info["identifier"], info["identifier"]))
        if not fits:
            kinds["fixed"] = kinds.get("fixed", 0) + 1
            return None  # (Nothing in the scene fits it.)
        fault, picked = pick_from_list(b, view, fits)
        after = b.value(get)
        b.py("_o = eval(%r)\n_o.%s = None\n" % (info["owner"], info["identifier"]))
        if fault:
            return fault
        if not after or after.get("name") != picked:
            return "picked %r from its list: Blender has %r" % (picked, after)
        return None

    if info["type"] == "STRING":
        if cls == "SKTextField":
            kinds["text (not typed: the bench has no keyboard)"] = kinds.get(
                "text (not typed: the bench has no keyboard)", 0) + 1
            return None
        kinds["name"] = kinds.get("name", 0) + 1
        fault, picked = pick_from_list(b, view, None)
        after = b.value(get)
        _put_back(b, info, before)
        if fault:
            return fault
        if after != picked:
            return "picked the name %r from its list: Blender has %r" % (picked, after)
        return None

    kinds["other:" + info["type"]] = kinds.get("other:" + info["type"], 0) + 1
    return None


def close_popups(b):
    """A tap on the 3D view's empty part closes whatever menu, list or pad is open."""
    views = b.views()
    if any(v["c"] in ("SKPopoverContainer", "SKNumberPad", "SKSearchList", "SKMenuPopover")
           and v["vis"][2] > 0 for v in views):
        b.tap(b.view3d_point(0.3, 0.5))


def pick_choice(b, view, name):
    """A choice's item picked: its segment by touch, or its row in the pull-down's system menu
    (`Bench.system_menu`)."""
    segments = [s for s in b.find(cls="SKSegmentView", inside=view) if s.text == name]
    if segments:
        if not segments[0].reachable:
            return "the segment %r cannot be reached" % name
        b.tap(segments[0], settle=0.3)
        return None
    target = view
    pulls = b.find(cls="SKPullDownButton", inside=view, refresh=False)
    if view.cls != "SKPullDownButton" and pulls:
        target = pulls[0]
    try:
        b.system_menu(target, pick=name)
    except AssertionError as e:
        return str(e)
    return None


def pick_from_list(b, view, names):
    """A data-block's or a name's list opened by a tap on its field, and the first of `names` it
    offers picked (None: its first row). Returns (the fault or None, the row picked)."""
    fields = b.find(cls="SKSearchField", inside=view, refresh=False)
    b.tap(fields[0] if (view.cls != "SKSearchField" and not view.cls.startswith("SH") and fields)
          else view)
    try:
        b.wait_for(cls="SKSearchList", timeout=3.0)
    except AssertionError:
        return "a tap on its field opened no list", None
    time.sleep(0.2)
    rows = [r for r in b.find(cls="SKOverlayRowCell") if r.reachable]
    offered = [r.text for r in rows]
    if names is not None:
        rows = [r for r in rows if r.text in names]
        rows.sort(key=lambda r: names.index(r.text))
    if not rows:
        close_popups(b)
        return "its list offers %s" % (("none of %r (it has %r)" % (names, offered[:8]))
                                       if offered else "nothing"), None
    b.tap(rows[0], settle=0.3)
    return None, rows[0].text


# ---------------------------------------------------------------------- one modifier's sweep

def sweep(b, object_type, submenu, modifier_type):
    faults = []
    kinds = {}
    names = type_names(b)
    text = MENU_TEXT.get(modifier_type, names[modifier_type])
    blender = blender_panel(b, object_type, modifier_type)
    b.reset()
    make_object(b, object_type)
    b.py(SETUP)
    report = {"type": modifier_type, "object": object_type, "faults": faults, "kinds": kinds}

    def picture(tag):
        """What the screen shows at a fault (for whoever reads the list)."""
        folder = os.path.join(RESULTS, "%s_%s" % (object_type, modifier_type))
        os.makedirs(folder, exist_ok=True)
        try:
            os.replace(b.shot("_sweep"), os.path.join(folder, re.sub(r"[^\w.]+", "_", tag) + ".png"))
        except Exception:
            pass

    def write():
        os.makedirs(RESULTS, exist_ok=True)
        with open(os.path.join(RESULTS, "%s_%s.json" % (object_type, modifier_type)), "w") as f:
            json.dump(report, f, indent=1, sort_keys=True)

    def done():
        write()
        assert not faults, "%d faults: %s" % (len(faults), "; ".join(faults))

    # 1. Added by touch.
    open_modifiers_tab(b)
    seen = look(b)
    try:
        add_by_touch(b, submenu, text)
    except AssertionError as e:
        close_popups(b)
        faults.append("ADD the menu: %s" % e)
        return done()
    fault = not_followed(b, seen, kinds)
    try:
        b.wait_until(lambda: b.py(MODIFIERS), timeout=3.0, what="a modifier in Blender")
    except AssertionError:
        faults.append("ADD picking %r > %r added nothing" % (submenu, text))
        return done()
    if fault:
        faults.append("ADD the modifier is there, " + fault)
    modifiers = b.py(MODIFIERS)
    if [m[1] for m in modifiers] != [modifier_type]:
        faults.append("ADD picking %r > %r gave %r" % (submenu, text, modifiers))
        return done()
    name = modifiers[0][0]
    modifier = b.py(MODIFIER_KEY % 0)
    try:
        card = card_of(b, name)
    except AssertionError:
        faults.append("CARD no native card for %r" % name)
        return done()

    # 2. The same settings as Blender's panel.
    try:
        open_folded_sections(b, card)
    except AssertionError as e:
        faults.append("CARD %s" % e)
    card = card_of(b, name)
    native = {_relative(k, modifier): k for k in native_props(b, card)}
    report["native"] = sorted(native)
    report["blender"] = sorted(blender["props"])
    for key in sorted(set(blender["props"]) - set(native)):
        faults.append("MISSING %s (Blender's %s, %r)" % (
            key, blender["props"][key]["type"], blender["props"][key]["text"]))
    # Blender draws a data-block as a template (its New, Open and browse buttons, no property
    # button) and a read-only count as a label: the card's field for either is not a fault.
    templates = any(o["op"].endswith((".new", ".open")) for o in blender["ops"])
    report["as_blender_draws_otherwise"] = []
    for key in sorted(set(native) - set(blender["props"])):
        if key == "name":
            continue  # (Blender's header drops the name in a narrow editor; the card keeps it.)
        try:
            info = b.prop_info(native[key])
        except bench.ScriptError:
            info = {}
        if info.get("readonly") or (info.get("type") == "POINTER" and templates):
            report["as_blender_draws_otherwise"].append(key)
            continue
        faults.append("EXTRA %s (not in Blender's panel now)" % key)
    native_ops = sorted({v["id"][3:] for v in b.find(inside=card, shown=False, refresh=False)
                         if (v.get("id") or "").startswith("op:")})
    blender_ops = sorted({o["op"] for o in blender["ops"]})
    report["native_ops"] = native_ops
    report["blender_ops"] = blender_ops

    # 3. Every setting set by touch.
    for rel in sorted(native):
        try:
            fault = drive(b, native[rel], kinds)
        except bench.AppCrashed:
            faults.append("CRASH setting %s" % rel)
            write()
            raise
        except (AssertionError, bench.ScriptError) as e:
            fault = "the test could not work it: %s" % str(e).strip().splitlines()[-1][:160]
            close_popups(b)
        if fault:
            faults.append("SET %s: %s" % (rel, fault))
            picture(rel)
            close_popups(b)

    # 4. Delete, the last item of the card's Options menu (plan decision 29).
    options = reach(b, text="Modifier Options", cls="SKPullDownButton")
    if options is None:
        faults.append("HEADER the Options button is not there or cannot be reached")
    else:
        try:
            b.system_menu(options, pick="Delete")
            time.sleep(0.4)
        except AssertionError as e:
            faults.append("HEADER the Options menu has no Delete: %s" % str(e)[:120])
        if b.py(MODIFIERS):
            faults.append("HEADER Delete did not remove the modifier")
            picture("delete")
    done()


def _make(object_type, submenu, modifier_type):
    def test(b):
        sweep(b, object_type, submenu, modifier_type)
    # (The submenu is in the name so a run can take one submenu: `-k mesh_generate`.)
    test.__name__ = "test_%s_%s_%s" % (object_type.lower(), submenu.lower(), modifier_type.lower())
    test.__doc__ = "%s > %s on a %s: added, shown and set by touch." % (
        submenu, modifier_type, object_type.lower())
    # (The sweep sets the scene up itself, after reading Blender's own panel.)
    test.keep_state = True
    return test


for _object_type, _menus in MENU.items():
    for _submenu, _types in _menus.items():
        for _type in _types:
            _t = _make(_object_type, _submenu, _type)
            globals()[_t.__name__] = _t


# ---------------------------------------------------------------------- the header's menu

VERTS = "result = len(bpy.context.object.data.vertices)"


def _with_modifiers(b, *types):
    """Modifiers put on the cube through Python (the set-up), the tab open on them."""
    b.py("".join("bpy.context.object.modifiers.new('', %r)\n" % t for t in types))
    open_modifiers_tab(b)
    return [m[0] for m in b.py(MODIFIERS)]


def _options(b, name, item):
    """The row `item` of the header menu ("Modifier Options") of the modifier `name`, tapped."""
    card = card_of(b, name)
    b.system_menu(need(b, text="Modifier Options", cls="SKPullDownButton", inside=card), pick=item)


def test_header_menu_duplicates(b):
    names = _with_modifiers(b, "SUBSURF")
    _options(b, names[0], "Duplicate")
    assert [m[1] for m in b.py(MODIFIERS)] == ["SUBSURF", "SUBSURF"]
    card_of(b, b.py(MODIFIERS)[1][0])


def test_header_menu_moves_to_last_and_to_first(b):
    names = _with_modifiers(b, "SUBSURF", "TRIANGULATE", "BEVEL")
    _options(b, names[0], "Move to Last")
    assert [m[1] for m in b.py(MODIFIERS)] == ["TRIANGULATE", "BEVEL", "SUBSURF"]
    _options(b, names[0], "Move to First")
    assert [m[1] for m in b.py(MODIFIERS)] == ["SUBSURF", "TRIANGULATE", "BEVEL"]


def test_header_menu_applies(b):
    names = _with_modifiers(b, "SUBSURF")
    assert b.py(VERTS) == 8
    _options(b, names[0], "Apply")
    assert b.py(MODIFIERS) == []
    assert b.py(VERTS) == 26
    b.wait_gone(ident="SHARIT_PT_modifier@" + names[0], cls="SKSection")


def test_header_delete_removes_only_its_modifier(b):
    names = _with_modifiers(b, "SUBSURF", "TRIANGULATE")
    card = card_of(b, names[1])
    _options(b, names[1], "Delete")
    b.wait_until(lambda: [m[1] for m in b.py(MODIFIERS)] == ["SUBSURF"], timeout=3.0,
                 what="only the Triangulate deleted")
    b.wait_gone(ident="SHARIT_PT_modifier@" + names[1], cls="SKSection")


def test_header_show_toggles_hide_and_show(b):
    names = _with_modifiers(b, "SUBSURF")
    card = card_of(b, names[0])
    for label, prop in (("Realtime", "show_viewport"), ("Render", "show_render"),
                        ("Edit Mode", "show_in_editmode")):
        get = "result = bpy.context.object.modifiers[0].%s" % prop
        for want in (False, True):
            assert b.py(get) is (not want)
            before = look(b)
            b.tap(need(b, text=label, cls="SKToggleButton", inside=card), settle=0.3)
            fault = not_followed(b, before)
            assert b.py(get) is want, "%s did not turn %s" % (label, "on again" if want else "off")
            assert fault is None, "%s turned %s: %s" % (label, "on" if want else "off", fault)
            card = card_of(b, names[0])
        if prop == "show_viewport":
            # Hidden in the view the cube has its own 8 vertices, shown the 26 of one level.
            assert look(b)["shown"][0] == 26


def test_header_menu_changes_are_followed_by_the_view(b):
    """Duplicate, Move and Apply from the header's menu, and Delete: the object in the view is
    what the modifiers left give, at once."""
    names = _with_modifiers(b, "SUBSURF", "TRIANGULATE")
    for item in ("Duplicate", "Move to Last", "Apply"):
        before = look(b)
        _options(b, names[0], item)
        fault = not_followed(b, before)
        assert fault is None, "%s: %s" % (item, fault)
        names = [m[0] for m in b.py(MODIFIERS)]
    before = look(b)
    _options(b, names[0], "Delete")
    time.sleep(0.4)
    fault = not_followed(b, before)
    assert fault is None, "Delete: %s" % fault

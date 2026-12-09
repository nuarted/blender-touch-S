"""Checks SHARiT Data tab drafts (properties_data_<type>.json) against Blender's RNA.

Adapted from tools/sharit/strip_drafts/check_strip_rna.py.

Run:
  Blender --background --factory-startup --python check_data_rna.py -- a.json b.json

For each file a throwaway object of the file's type is made (bpy.data.objects.new with new
lattice / speaker / light probe / hair curves / point cloud / volume / metaball data; an empty
has None), and `object.data` resolves to that data's ID struct (Lattice, Speaker, LightProbe...,
with its RNA refinements: LightProbeSphere, LightProbePlane, LightProbeVolume) instead of the
generic ID. The object's `type` must be the one the file's conditions compare `object.type` to.

Resolves every "prop" / "data" / "list" / "each" / "id_picker" / "curve" / "auto" / "search"
path and every name in "when" / "active" / "enabled" (and the other condition keys) against
bpy.types.<Struct>.bl_rna, following pointer and collection properties' fixed_type and trying
every RNA refinement of a struct. Checks operators (bpy.ops) and their property names (rows,
buttons, list add/remove, a picker's new/open/unlink), menus (`wm.call_menu`, a list's
`menu`), icons, and enum literals compared in conditions. Prints "N paths, M bad" and each bad
one; notes (texts equal to the RNA name) are listed separately and are not counted as bad.
"""

import json
import re
import sys

import bpy

ROOTS = {
    "object": "Object", "scene": "Scene", "view_layer": "ViewLayer", "space": "SpaceProperties",
    "workspace": "WorkSpace", "preferences": "Preferences", "window": "Window",
    "main_space": "Space", "bone": "Bone", "edit_bone": "EditBone", "armature": "Armature",
    "collection": "Collection", "texture": "Texture", "pose_bone": "PoseBone", "node": "Node",
    "tree": "NodeTree",
}
# Names the engine's resolver answers itself (sharit_panel_bind.cc, RnaResolver::resolve).
SPECIAL = {"engine", "has_collections", "is_saved", "collection_is_scene", "tool",
           "tool_fallback", "sequencer_scene_differs", "framerate_custom"}
KEYWORDS = {"and", "or", "not", "in", "True", "False", "None"}
COND_KEYS = ("when", "active", "enabled", "list_active", "item_when", "detail_when",
             "inactive_when", "header_active", "header_enabled", "depress")

# ------------------------------------------------------------------ RNA helpers

ALL_STRUCTS = {}
for _name in dir(bpy.types):
    _t = getattr(bpy.types, _name, None)
    _rna = getattr(_t, "bl_rna", None)
    if _rna is not None and isinstance(_rna, bpy.types.Struct):
        ALL_STRUCTS[_rna.identifier] = _rna


def refinements(rna):
    """The struct and every struct derived from it (RNA refinements)."""
    out = [rna]
    for s in ALL_STRUCTS.values():
        b = s.base
        while b is not None:
            if b.identifier == rna.identifier:
                out.append(s)
                break
            b = b.base
    return out


_REF_CACHE = {}


def candidates(identifier):
    if identifier not in _REF_CACHE:
        rna = ALL_STRUCTS.get(identifier)
        _REF_CACHE[identifier] = refinements(rna) if rna else []
    return _REF_CACHE[identifier]


def find_prop(structs, name):
    """(property, owning structs) over all candidate structs."""
    found = []
    for s in structs:
        p = s.properties.get(name)
        if p is not None:
            found.append((p, s))
    return found


def walk(structs, path):
    """Resolves a dotted path from candidate structs. Returns (last properties, error)."""
    parts = path.split(".")
    props = []
    for i, part in enumerate(parts):
        m = re.fullmatch(r"([A-Za-z_]\w*)(\[[^\]]*\])?", part)
        if not m:
            return None, f"bad path segment '{part}'"
        name, sub = m.group(1), m.group(2)
        hits = find_prop(structs, name)
        if not hits:
            names = sorted({s.identifier for s in structs})
            return None, f"'{name}' not on {', '.join(names[:6])}{'...' if len(names) > 6 else ''}"
        props = [p for p, _ in hits]
        if sub and sub.strip("[]") and not sub.strip("[]").lstrip("-").isdigit():
            # `[index_prop]`: an index property on the owner.
            idx = sub.strip("[]")
            if not find_prop([s for _, s in hits], idx):
                return None, f"index property '{idx}' not on the owner of '{name}'"
        if i < len(parts) - 1:
            nxt = []
            for p in props:
                if p.type in {"POINTER", "COLLECTION"} and p.fixed_type is not None:
                    nxt += candidates(p.fixed_type.identifier)
                # A collection's own struct (`attributes.active_index`, `elements.active`:
                # AttributeGroup..., MetaBallElements), as RNA resolves such a path.
                if p.type == "COLLECTION" and getattr(p, "srna", None) is not None:
                    nxt += candidates(p.srna.identifier)
            if not nxt:
                return None, f"'{name}' is not a pointer or collection"
            structs = list({s.identifier: s for s in nxt}.values())
    return props, None


def target_structs(props):
    out = []
    for p in props:
        if p.type in {"POINTER", "COLLECTION"} and p.fixed_type is not None:
            out += candidates(p.fixed_type.identifier)
    return list({s.identifier: s for s in out}.values())


# The ID struct `object.data` is for the file being checked (set per file; None: generic ID).
DATA_OVERRIDE = None


def split_root(path, data_structs):
    """Rooted path (as the engine's split_root): (structs, rest) or None. A bare root name the
    data has as its own property stays the data's (own_property). `object.data...` starts at
    the throwaway object's data struct."""
    head = path.split(".")[0]
    if head in ROOTS:
        if "." not in path and data_structs and find_prop(data_structs, path):
            return None
        rest = path[len(head) + 1:]
        if head == "object" and DATA_OVERRIDE is not None and (
                rest == "data" or rest.startswith("data.")):
            if rest == "data":
                # The pointer itself: resolve it on Object, as a property.
                return candidates("Object"), "data"
            return DATA_OVERRIDE, rest[len("data."):]
        return candidates(ROOTS[head]), rest
    return None


def resolve_data_override(path):
    """`data: "object.data"` is the throwaway object's data struct."""
    if DATA_OVERRIDE is not None and path == "object.data":
        return DATA_OVERRIDE
    return None


ICONS = set(bpy.types.UILayout.bl_rna.functions["prop"].parameters["icon"].enum_items.keys())


def check_icon(where, icon):
    if icon in ICONS:
        ok()
    else:
        fail(where, f"icon '{icon}' not found")


def check_menu(where, menu):
    t = getattr(bpy.types, menu, None)
    if t is not None and issubclass(t, bpy.types.Menu):
        ok()
    else:
        fail(where, f"menu '{menu}' not found")


# ------------------------------------------------------------------ the check

total = 0
bad = []
notes = []


def ok():
    global total
    total += 1


def fail(where, msg):
    global total
    total += 1
    bad.append(f"{where}: {msg}")


def resolve_prop_path(where, data_structs, path, what="prop"):
    """Resolves a row path against the data (or a root). Returns the properties or None."""
    rooted = split_root(path, data_structs)
    if rooted is not None:
        structs, rest = rooted
        if not rest:
            ok()
            return []
    else:
        structs, rest = data_structs, path
    if not structs:
        fail(where, f"{what} '{path}': no data to resolve against")
        return None
    props, err = walk(structs, rest)
    if err:
        fail(where, f"{what} '{path}': {err}")
        return None
    ok()
    return props


def resolve_data(where, path):
    override = resolve_data_override(path)
    if override is not None:
        ok()
        return override
    rooted = split_root(path, None)
    if rooted is None:
        fail(where, f"data '{path}' does not start with a root name")
        return []
    structs, rest = rooted
    if not rest:
        ok()
        return structs
    props, err = walk(structs, rest)
    if err:
        fail(where, f"data '{path}': {err}")
        return []
    ok()
    return target_structs(props)


TOKEN = re.compile(r"'[^']*'|\"[^\"]*\"|[A-Za-z_][\w]*(?:\[\d+\])?(?:\.[A-Za-z_]\w*(?:\[\d+\])?)*|\S")


def check_condition(where, data_structs, text):
    toks = TOKEN.findall(text)
    for i, tok in enumerate(toks):
        if tok[0] in "'\"" or tok in KEYWORDS or not re.match(r"[A-Za-z_]", tok):
            continue
        name = re.sub(r"\[\d+\]", "", tok)
        if name in SPECIAL or name.startswith("category."):
            ok()
            continue
        props = resolve_prop_path(f"{where} [{text}]", data_structs, name, "name")
        if not props:
            continue
        # Enum literals: `name == 'X'`, `name != 'X'`, `name in {'X', ...}`.
        enum_items = set()
        for p in props:
            if p.type == "ENUM":
                enum_items |= {it.identifier for it in p.enum_items}
        if not enum_items:
            continue
        literals = []
        if i + 2 < len(toks) and toks[i + 1] in {"=", "!"} and toks[i + 2] == "=":
            # (the tokenizer splits == into = =)
            j = i + 3
            if j < len(toks) and toks[j][0] == "'":
                literals.append(toks[j][1:-1])
        elif i + 1 < len(toks) and (toks[i + 1] == "in" or (toks[i + 1] == "not" and toks[i + 2] == "in")):
            j = i + (2 if toks[i + 1] == "in" else 3)
            if j < len(toks) and toks[j] == "{":
                j += 1
                while j < len(toks) and toks[j] != "}":
                    if toks[j][0] == "'":
                        literals.append(toks[j][1:-1])
                    j += 1
        for lit in literals:
            if lit in enum_items:
                ok()
            else:
                fail(f"{where} [{text}]", f"'{lit}' is not an item of '{name}'")


def check_operator(where, idname, props=None):
    mod, _, name = idname.partition(".")
    try:
        op = getattr(getattr(bpy.ops, mod), name)
        rna = op.get_rna_type()
    except (AttributeError, KeyError):
        fail(where, f"operator '{idname}' not found")
        return
    ok()
    for k in (props or {}):
        if k in rna.properties:
            ok()
        else:
            fail(where, f"operator '{idname}' has no property '{k}'")
    if idname == "wm.call_menu" and props and "name" in props:
        if hasattr(bpy.types, props["name"]):
            ok()
        else:
            fail(where, f"menu '{props['name']}' not found")


def check_text(where, props, row):
    text = row.get("text")
    if text and props and all(p.name == text for p in props):
        notes.append(f"{where}: text '{text}' equals the RNA name (omit it)")


def check_row(where, data_structs, row):
    # A button row: each of its buttons is a row of its own.
    for j, button in enumerate(row.get("buttons", [])):
        check_row(f"{where} button {j}", data_structs, button)
    for key in COND_KEYS:
        if key in ("item_when", "inactive_when", "detail_when"):
            continue  # The list's items' (checked below).
        if key in row and not (key == "active" and "list" in row):
            check_condition(where, data_structs, row[key])
    if "operator" in row:
        check_operator(where, row["operator"], row.get("props"))
    if "menu" in row and "list" not in row:
        check_menu(where, row["menu"])
    if row.get("icon"):
        check_icon(where, row["icon"])
    for key in ("new", "open", "unlink"):
        if row.get(key):
            check_operator(where, row[key])
    for key in ("prop", "id_picker", "curve", "ramp", "palette", "list", "auto"):
        if key in row:
            path = row[key]
            if key == "auto" and path in ("custom", "compositor_inputs"):
                ok()  # The engine's custom properties, or a compositor group's inputs.
                continue
            props = resolve_prop_path(where, data_structs, path, key)
            if key in ("prop", "id_picker"):
                check_text(where, props, row)
            if key == "search" or "search" in row:
                pass
    if "search" in row:
        resolve_prop_path(where, data_structs, row["search"], "search")
    for name in row.get("with", []):
        resolve_prop_path(where, data_structs, name, "with")
    for t in row.get("trailing", []):
        if "prop" in t:
            resolve_prop_path(where, data_structs, t["prop"], "trailing")
        if "operator" in t:
            check_operator(where, t["operator"], t.get("props"))
        for key in ("icon_on", "icon_off"):
            if t.get(key):
                check_icon(where, t[key])
    if "list" in row:
        lst = resolve_prop_path(where, data_structs, row["list"], "list") or []
        if row.get("active"):
            resolve_prop_path(where, data_structs, row["active"], "list active")
        items = target_structs(lst)
        for t in row.get("toggles", []):
            resolve_prop_path(where, items, t["prop"], "toggle")
        for key in ("add", "remove", "move"):
            if row.get(key):
                check_operator(where, row[key])
        if row.get("menu"):
            check_menu(where, row["menu"])
        # `item_when` / `inactive_when` / `detail_when` and `detail` are about the items.
        for key in ("item_when", "inactive_when", "detail_when"):
            if key in row:
                check_condition(f"{where} {key}", items, row[key])
        for name in row.get("detail", []) + row.get("detail_else", []):
            resolve_prop_path(where, items, name, "detail")


def check_section(set_name, sec, parent_structs, root_structs):
    where = f"{set_name}:{sec.get('id', '?')}"
    if "data" in sec and sec["data"].startswith("py:"):
        # Data Blender's own Python finds (a struct reached through a function): its rows are
        # checked against the struct the section names (`data_type`).
        t = getattr(bpy.types, sec.get("data_type", ""), None)
        if t is None:
            fail(where, "py: data without a known data_type (%r)" % sec.get("data_type"))
            structs = []
        else:
            ok()
            structs = [t.bl_rna]
    elif "data" in sec:
        structs = resolve_data(where, sec["data"])
    else:
        structs = parent_structs
    if sec.get("each"):
        props = resolve_prop_path(where, structs, sec["each"], "each") or []
        if props and any(p.type != "COLLECTION" for p in props):
            fail(where, f"each '{sec['each']}' is not a collection")
        structs = target_structs(props)
    for key in ("when", "header_active", "header_enabled"):
        if key in sec:
            check_condition(where, structs, sec[key])
    if sec.get("header_prop"):
        resolve_prop_path(where, structs, sec["header_prop"], "header_prop")
    if sec.get("header_operator"):
        check_operator(where, sec["header_operator"])
    preset = sec.get("header_preset")
    if preset:
        if preset.get("add"):
            check_operator(where, preset["add"])
        check_operator(where, preset.get("operator", "script.execute_preset"))
        if preset.get("menu"):
            if hasattr(bpy.types, preset["menu"]):
                ok()
            else:
                fail(where, f"preset panel '{preset['menu']}' not found")
        for key in ("when", "enabled"):
            if key in preset:
                check_condition(where, structs, preset[key])
    for i, row in enumerate(sec.get("rows", [])):
        check_row(f"{where} row {i}", structs, row)
    for child in sec.get("children", []):
        check_section(set_name, child, structs, root_structs)


# File name -> the data a throwaway object of that type gets (None: an empty).
DATA_MAKERS = {
    "properties_data_empty": lambda: None,
    "properties_data_lattice": lambda: bpy.data.lattices.new("check"),
    "properties_data_speaker": lambda: bpy.data.speakers.new("check"),
    "properties_data_lightprobe": lambda: bpy.data.lightprobes.new("check", 'SPHERE'),
    "properties_data_curves": lambda: bpy.data.hair_curves.new("check"),
    "properties_data_pointcloud": lambda: bpy.data.pointclouds.new("check"),
    "properties_data_volume": lambda: bpy.data.volumes.new("check"),
    "properties_data_metaball": lambda: bpy.data.metaballs.new("check"),
}


def id_struct(data):
    """The data's ID type struct (LightProbeSphere -> LightProbe), with its refinements."""
    rna = type(data).bl_rna
    while rna.base is not None and rna.base.identifier != "ID":
        rna = rna.base
    return candidates(rna.identifier)


def setup_object(where, stem, text):
    """Makes the throwaway object; sets DATA_OVERRIDE; checks the file's object.type."""
    global DATA_OVERRIDE
    DATA_OVERRIDE = None
    maker = DATA_MAKERS.get(stem)
    if maker is None:
        fail(where, f"no throwaway object for '{stem}'")
        return None
    data = maker()
    ob = bpy.data.objects.new("check_" + stem, data)
    if data is not None:
        DATA_OVERRIDE = id_struct(data)
    # Every `object.type` literal the file compares with: the object's type must be among them.
    types = set(re.findall(r"object\.type == '(\w+)'", text))
    for group in re.findall(r"object\.type in \{([^}]*)\}", text):
        types |= set(re.findall(r"'(\w+)'", group))
    if ob.type in types:
        ok()
    else:
        fail(where, f"the file's object.type conditions {sorted(types)} miss '{ob.type}'")
    return ob


def check_file(path):
    with open(path) as f:
        text = f.read()
    desc = json.loads(text)
    name = path.rsplit("/", 1)[-1]
    ob = setup_object(name, name.rsplit(".", 1)[0], text)
    if ob is not None:
        print(f"{name}: object '{ob.name}' type {ob.type}, data "
              f"{type(ob.data).__name__ if ob.data else None}")
    root = desc.get("root", "object")
    root_structs = candidates(ROOTS[root]) if root in ROOTS else []
    if not root_structs:
        fail(name, f"unknown root '{root}'")
    if desc.get("needs"):
        check_condition(f"{name}:needs", root_structs, desc["needs"])
    for sec in desc.get("sections", []):
        check_section(name, sec, root_structs, root_structs)


files = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
for p in files:
    check_file(p)

print(f"{total} paths, {len(bad)} bad")
for b in bad:
    print("BAD", b)
for n in notes:
    print("NOTE", n)

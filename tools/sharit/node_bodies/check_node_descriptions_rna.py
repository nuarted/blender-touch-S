# check_node_descriptions_rna.py: checks the node-body descriptions against Blender's
# own node RNA, headless on the Mac with the desktop Blender of the same version:
#   /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup --python check_node_descriptions_rna.py
# For every tools/sharit/node_bodies/node_descriptions/node_<IdName>.json:
#   - the node type exists and can be added to one of the four tree types;
#   - every property path a row names (prop, id_picker, curve, ramp, list, search, a list row's active index) exists on
#     the section's data (the node, or a path from it): on a real node first (a zone input paired with its output, one
#     item added to every item list so `active_item` has its own type), then through RNA types (so an empty pointer
#     still checks); the engine's context roots (object, scene, view_layer, space) are checked by type, with
#     `object.data` taken as a Mesh (the rows that read it are gated on `object.type == 'MESH'`);
#   - every name a "when" / "active" / "enabled" expression reads exists the same way, and the expression parses;
#   - every enum value an expression compares a property with is one of that property's items;
#   - every operator a row names exists, and "move_prop" is one of its properties.
# Writes node_descriptions/RNA_CHECK.txt; the last line is "TOTAL: <n> checked, <m> with problems".
import ast, glob, json, os, sys

import bpy

here = os.path.dirname(os.path.abspath(__file__))
src = os.environ.get("NODE_DESC_DIR") or os.path.join(here, "node_descriptions")   # (another folder: the checker's own test)
STORAGE = {}
TREES = ["ShaderNodeTree", "CompositorNodeTree", "GeometryNodeTree", "TextureNodeTree"]
trees = {t: bpy.data.node_groups.new("check_" + t, t) for t in TREES}


def add_items(node):
    """One item in every item list of the node, so `active_item` is a real item of the list's own type."""
    for prop in node.bl_rna.properties:
        if prop.type != "COLLECTION" or prop.identifier in {"inputs", "outputs", "internal_links", "panel_states"}:
            continue
        coll = getattr(node, prop.identifier)
        if len(coll) or not hasattr(coll, "new"):
            continue
        for args in (("FLOAT", "Item"), ("Item",), ()):
            try:
                coll.new(*args); break
            except Exception:
                pass


def make_node(idname):
    for t in TREES:
        try:
            node = trees[t].nodes.new(idname)
        except Exception:
            continue
        if idname.endswith("Input") and hasattr(node, "pair_with_output"):
            try:
                out = trees[t].nodes.new(idname[:-5] + "Output")
                node.pair_with_output(out); add_items(out)
            except Exception:
                pass
        add_items(node)
        return node
    return None


CONTEXT_ROOTS = {"object": bpy.types.Object.bl_rna, "scene": bpy.types.Scene.bl_rna,
                 "view_layer": bpy.types.ViewLayer.bl_rna, "space": bpy.types.SpaceNodeEditor.bl_rna}


def step(rna, name, tree_rna):
    """One path element from an RNA struct type: the property and the struct type it leads to (or None)."""
    if name == "id_data":
        return "id", tree_rna
    prop = rna.properties.get(name) if rna is not None else None
    if prop is None:
        return None, None
    if prop.type in {"POINTER", "COLLECTION"}:
        return prop, prop.fixed_type
    return prop, None


def walk_types(rna, path, tree_rna):
    prop = None
    for name in path.split("."):
        if rna is None:
            return None, name
        prop, rna_next = step(rna, name, tree_rna)
        if prop is None:
            return None, name
        if rna.identifier == "Object" and name == "data":
            rna_next = bpy.types.Mesh.bl_rna
        rna = rna_next
    return prop, None


def walk(data, path, tree_rna):
    """The last property of a dotted path from `data` (an instance and its RNA type), or None with the element that
    failed. Names the data doesn't have are tried as the engine's context roots."""
    obj, rna = data
    if obj is not None:
        try:
            head, _, last = path.rpartition(".")
            owner = obj.path_resolve(head) if head else obj
            if "[" not in last and hasattr(owner, "bl_rna") and last in owner.bl_rna.properties:
                return owner.bl_rna.properties[last], None
            obj.path_resolve(path, False)
            return "indexed", None
        except Exception:
            pass
    prop, bad = walk_types(rna, path, tree_rna)
    if prop is None:
        first, _, rest = path.partition(".")
        if first in CONTEXT_ROOTS and bad == first:
            return ("root", None) if not rest else walk_types(CONTEXT_ROOTS[first], rest, tree_rna)
    return prop, bad


def chain_of(node):
    names = []
    while isinstance(node, ast.Attribute):
        names.append(node.attr); node = node.value
    if isinstance(node, ast.Name):
        names.append(node.id)
        return ".".join(reversed(names))
    return None


def check_expr(text, rna, tree_rna, where, problems):
    try:
        tree = ast.parse(text, mode="eval")
    except SyntaxError as e:
        problems.append("%s: expression %r doesn't parse: %s" % (where, text, e)); return
    done = set()
    for n in ast.walk(tree):
        if isinstance(n, ast.Compare):
            path = chain_of(n.left)
            if path:
                prop, bad = walk(rna, path, tree_rna)
                if prop not in (None, "id", "root", "indexed") and prop.type == "ENUM":
                    items = {i.identifier for i in prop.enum_items}
                    # Items made at runtime (a callback) are empty here: nothing to compare with.
                    for c in n.comparators:
                        values = [c] if isinstance(c, ast.Constant) else getattr(c, "elts", [])
                        for v in values:
                            if items and isinstance(v, ast.Constant) and isinstance(v.value, str) and v.value not in items:
                                problems.append("%s: %r: %r is not an item of %s (%s)" %
                                                (where, text, v.value, path, ", ".join(sorted(items))))
        if isinstance(n, (ast.Attribute, ast.Name)):
            path = chain_of(n)
            if not path or any(path == d or d.startswith(path + ".") for d in done):
                continue
            done.add(path)
    # Only the longest chains: "image.source" covers "image".
    for path in sorted(done):
        if any(o != path and o.startswith(path + ".") for o in done):
            continue
        prop, bad = walk(rna, path, tree_rna)
        if prop is None:
            problems.append("%s: %r reads %r: no property %r" % (where, text, path, bad))


def operator_rna(idname):
    try:
        mod, name = idname.split(".", 1)
        return getattr(getattr(bpy.ops, mod), name).get_rna_type()
    except Exception:
        return None


def check_rows(rows, rna, tree_rna, where, problems):
    for i, row in enumerate(rows):
        w = "%s row %d" % (where, i)
        for key in ("prop", "id_picker", "curve", "ramp", "list", "search"):
            if isinstance(row.get(key), str):
                prop, bad = walk(rna, row[key], tree_rna)
                if prop is None:
                    problems.append("%s: %s %r: no property %r" % (w, key, row[key], bad))
        for key in ("when", "active", "enabled"):
            if isinstance(row.get(key), str):
                check_expr(row[key], rna, tree_rna, w, problems)
        for t, trailing in enumerate(row.get("trailing") or []):
            if isinstance(trailing.get("prop"), str):
                prop, bad = walk(rna, trailing["prop"], tree_rna)
                if prop is None:
                    problems.append("%s: trailing %d %r: no property %r" % (w, t, trailing["prop"], bad))
        for key in ("add", "remove", "move", "operator", "new"):
            if isinstance(row.get(key), str):
                op = operator_rna(row[key])
                if op is None:
                    problems.append("%s: %s %r: no such operator" % (w, key, row[key]))
                elif key == "move" and row.get("move_prop") and row["move_prop"] not in op.properties:
                    problems.append("%s: move_prop %r is not a property of %s" % (w, row["move_prop"], row[key]))
        for sub in ("rows", "detail", "detail_else"):
            if isinstance(row.get(sub), list):
                check_rows(row[sub], rna, tree_rna, w, problems)


def data_rna(data, node, tree_rna, where, problems):
    """What a section's "data" path leads to ("node", "tree", "node.<pointer path>"): the instance (None for an
    empty pointer) and its RNA type."""
    parts = (data or "node").split(".")
    obj = {"node": node, "tree": node.id_data}.get(parts[0])
    if obj is None:
        problems.append("%s: data %r: unknown root" % (where, data)); return None
    rna = obj.bl_rna
    if parts[0] == "node" and STORAGE.get("type"):
        # The set's root is the node's own texture (a draft's "storage": the node has no RNA path to it).
        tex = getattr(bpy.types, STORAGE["type"], None)
        if tex is None:
            problems.append("%s: storage %r: no such type" % (where, STORAGE["type"])); return None
        obj, rna = None, tex.bl_rna
    for name in parts[1:]:
        prop, rna_next = step(rna, name, tree_rna)
        if prop is None or rna_next is None:
            problems.append("%s: data %r: %r is not a pointer of the node" % (where, data, name)); return None
        obj = getattr(obj, name, None) if obj is not None else None
        rna = obj.bl_rna if obj is not None else rna_next
    return obj, rna


def check_section(sec, node, tree_rna, where, problems):
    w = "%s/%s" % (where, sec.get("id", "?"))
    rna = data_rna(sec.get("data"), node, tree_rna, w, problems)
    if rna is None:
        return
    if isinstance(sec.get("when"), str):
        check_expr(sec["when"], rna, tree_rna, w, problems)
    check_rows(sec.get("rows", []), rna, tree_rna, w, problems)
    for child in sec.get("children", []):
        check_section(child, node, tree_rna, w, problems)


lines = []; bad_files = 0; files = sorted(glob.glob(os.path.join(src, "node_*.json")))
for f in files:
    idname = os.path.basename(f)[5:-5]; problems = []
    try:
        desc = json.load(open(f))
    except Exception as e:
        desc = None; problems.append("doesn't parse: %s" % e)
    node = make_node(idname) if desc else None
    if desc and node is None:
        problems.append("no such node type in Blender %s (or it can't be added to any tree type)" % bpy.app.version_string)
    STORAGE["type"] = desc.get("storage") if desc else None
    if node is not None:
        for sec in desc.get("sections", []):
            check_section(sec, node, node.id_data.bl_rna, idname, problems)
    if problems:
        bad_files += 1
        lines += ["%s:" % idname] + ["  " + p for p in problems]
lines.append("TOTAL: %d checked, %d with problems (Blender %s)" % (len(files), bad_files, bpy.app.version_string))
open(os.path.join(src, "RNA_CHECK.txt"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))

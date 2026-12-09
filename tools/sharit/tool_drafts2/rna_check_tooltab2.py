"""Run inside Blender (background, factory startup): check every RNA path, enum literal, operator
(+ props), icon and type name used in the Tool tab drafts (`tool_drafts/properties_tool_*.json`).
Pure RNA introspection.

Adapted from rna_check_popovers.py, adding:
- JSON keys: every row and section key must be one the description parser knows (the sets of
  check_panel_json.py, plus `heading`, `tool_icon`, `with`, `labels`, `icons`, `leading`), and every
  condition must parse as a Python expression (the engine's grammar is a subset).
- `tool_op:<C operator idname>` roots (`tool_op:MESH_OT_bevel.offset_type`): the operator's RNA
  properties (`MESH_OT_bevel` -> `bpy.ops.mesh.bevel.get_rna_type()`); macro sub-operators are its
  pointer properties (`tool_op:MESH_OT_loopcut_slide.MESH_OT_loopcut.number_cuts`).
- `tool_gizmo:<gizmo group idname>` roots: the gizmo group's properties, read through a workspace
  tool's `gizmo_group_properties()` (an unknown group is a problem).
- the condition names `tool` and `tool_fallback` (strings): their literals are checked against the
  mode's tool idnames, and `wm.tool_set_by_id`'s `name` likewise. The idnames come from the SOURCE
  of `space_toolsystem_toolbar.py` (the fork's, `--toolbar`, default the redesign clone's), parsed
  with `ast`: `VIEW3D_PT_tools_active._tools[<mode>]` with its `_tools_*` tuples expanded and each
  `_defs_*.<fn>` mapped to its `idname=`. `tool_fallback` may only name the mode's select group
  (its first entry, from which Blender takes `idname_fallback`). The mode comes from the file name
  (`properties_tool_<mode>.json`); an unknown one checks against every idname in the file.
- the `window` root; per-mode `object.data` type (Mesh, Armature, Curves); `curve` rows may be a
  CurveMapping or a CurveProfile (`template_curveprofile`); `leading` must be a boolean;
  `with` toggles must be booleans.

This copy (tool_drafts2/rna_check_tooltab2.py) adds the tool_drafts2 modes (legacy Curve,
Surface, Text, Metaball, Lattice, Point Cloud edit, Particle Edit, and the Sculpt / mesh paint
non-brush sets), their `object.data` types, context-dependent tool groups, and for the
`*_tools` sets a problem for any `tool` literal naming a USE_BRUSHES tool.

  Blender --background --factory-startup --python rna_check_tooltab2.py -- \
      [--space SpaceProperties] [--toolbar .../space_toolsystem_toolbar.py] FILE...
"""
import ast
import bpy
import json
import os
import re
import sys

args = sys.argv[sys.argv.index("--") + 1:]
space_type = "SpaceProperties"
if "--space" in args:
    i = args.index("--space")
    space_type = args[i + 1]
    del args[i:i + 2]
toolbar_src = os.path.expanduser(
    "~/Developer/sharit_parallel/clones/redesign/scripts/startup/bl_ui/space_toolsystem_toolbar.py")
if "--toolbar" in args:
    i = args.index("--toolbar")
    toolbar_src = args[i + 1]
    del args[i:i + 2]
files = args

T = bpy.types
ROOTS = {
    "object": T.Object.bl_rna, "scene": T.Scene.bl_rna, "view_layer": T.ViewLayer.bl_rna,
    "space": getattr(T, space_type).bl_rna, "workspace": T.WorkSpace.bl_rna,
    "preferences": T.Preferences.bl_rna, "window": T.Window.bl_rna,
}
DYNAMIC_ROOT_PREFIXES = ("tool_op:", "tool_gizmo:")

# The description parser's keys (check_panel_json.py ROW_KEYS / SECTION_KEYS, which runs on import
# so is not imported), plus the Tool tab's.
ROW_KEYS = {'prop', 'operator', 'props', 'label', 'separator', 'curve', 'id_picker', 'auto', 'text',
            'index', 'icon', 'heading', 'search', 'invert', 'slider', 'expand', 'toggle',
            'trailing', 'when', 'active', 'with', 'labels', 'icons', 'icon_view', 'leading',
            'leading_dims', 'tool_icon', 'list_active', 'list', 'toggles', 'add', 'remove', 'menu',
            'move', 'move_prop', 'rows', 'add_props', 'remove_props', 'detail', 'item_when',
            'index_toggle', 'index_toggle_op', 'new', 'detail_from', 'detail_when',
            'detail_else', 'inactive_when', 'enabled', 'ramp', 'palette', 'enum_menu'}
SECTION_KEYS = {'id', 'title', 'data', 'closed', 'hide_header', 'header_prop', 'header', 'after',
                'each', 'each_context', 'when', 'rows', 'children', 'header_operator',
                'header_active', 'header_enabled', 'header_preset'}
EXPR_KEYS = ('when', 'active', 'enabled', 'item_when', 'detail_when', 'inactive_when', 'list_active')


def registered_engines():
    """The render engine enum is dynamic (its static list has only EEVEE): find the valid
    identifiers by assigning them, and restore the scene's engine."""
    scene = bpy.context.scene
    old = scene.render.engine
    try:
        scene.render.engine = "__none__"
    except TypeError as ex:
        names = re.findall(r"'([A-Z_0-9]+)'", str(ex).split("not found in", 1)[-1])
    scene.render.engine = old
    return set(names)


# ---- The modes' tool idnames, from the toolbar source ----

MODE_OF_FILE = {
    "properties_tool_object": "OBJECT", "properties_tool_edit_mesh": "EDIT_MESH",
    "properties_tool_edit_armature": "EDIT_ARMATURE", "properties_tool_pose": "POSE",
    "properties_tool_edit_curves": "EDIT_CURVES",
    # tool_drafts2 (this copy):
    "properties_tool_edit_curve": "EDIT_CURVE", "properties_tool_edit_surface": "EDIT_SURFACE",
    "properties_tool_edit_text": "EDIT_TEXT", "properties_tool_edit_metaball": "EDIT_METABALL",
    "properties_tool_edit_lattice": "EDIT_LATTICE", "properties_tool_edit_pointcloud": "EDIT_POINTCLOUD",
    "properties_tool_particle": "PARTICLE", "properties_tool_sculpt_tools": "SCULPT",
    "properties_tool_vertex_paint_tools": "PAINT_VERTEX",
    "properties_tool_weight_paint_tools": "PAINT_WEIGHT",
    "properties_tool_texture_paint_tools": "PAINT_TEXTURE",
}
# Sets shown only while the active tool does NOT use brushes (sharit_panels.mm
# `mode_tool_uses_brush`): a `tool` literal naming a USE_BRUSHES tool there is a problem.
NON_BRUSH_FILES = {"properties_tool_sculpt_tools", "properties_tool_vertex_paint_tools",
                   "properties_tool_weight_paint_tools", "properties_tool_texture_paint_tools"}
# Pointers whose fixed type is generic; the concrete type for the file's mode.
DATA_OF_MODE = {"EDIT_ARMATURE": T.Armature.bl_rna, "POSE": T.Armature.bl_rna,
                "EDIT_CURVES": T.Curves.bl_rna, "EDIT_CURVE": T.Curve.bl_rna,
                "EDIT_SURFACE": T.SurfaceCurve.bl_rna, "EDIT_TEXT": T.TextCurve.bl_rna,
                "EDIT_METABALL": T.MetaBall.bl_rna, "EDIT_LATTICE": T.Lattice.bl_rna,
                "EDIT_POINTCLOUD": T.PointCloud.bl_rna}


def _has_use_brushes(node):
    """A tool definition's dict sets options={'USE_BRUSHES'}."""
    for sub in ast.walk(node):
        if isinstance(sub, ast.keyword) and sub.arg == "options":
            for c in ast.walk(sub.value):
                if isinstance(c, ast.Constant) and c.value == "USE_BRUSHES":
                    return True
    return False


def _generated_ids(call):
    """`generate_from_enum_ex(..., idname_prefix=, type=bpy.types.X, attr=)`: the tools Blender
    makes from the enum's static UI items (separators and headings skipped), as the toolbar does."""
    kw = {k.arg: k.value for k in call.keywords}
    try:
        prefix = kw["idname_prefix"].value
        type_name = kw["type"].attr
        attr = kw["attr"].value
    except (KeyError, AttributeError):
        return []
    prop = getattr(T, type_name).bl_rna.properties[attr]
    return [prefix + e.name for e in prop.enum_items_static_ui if e.name and e.identifier]


def toolbar_tools(path):
    """{mode: (all idnames, select-group idnames, brush idnames)} and every idname in the file.

    Extended in this copy: context-dependent groups (lambdas) and static methods returning tool
    lists (`_defs_weight_paint.poll_select_tools`) contribute every tool they can return;
    `ToolDef.from_dict(dict(idname=...))` entries (`_sculpt_tool`, `_brush_tool`) and
    `generate_from_enum_ex` tools (Particle Edit's brushes) are resolved too; USE_BRUSHES tools are
    recorded."""
    tree = ast.parse(open(path).read())
    defs = {}
    funcs = {}
    brush_ids = set()
    for node in tree.body:
        if isinstance(node, ast.ClassDef) and node.name.startswith("_defs_"):
            for fn in node.body:
                if not isinstance(fn, ast.FunctionDef):
                    continue
                key = node.name + "." + fn.name
                for sub in ast.walk(fn):
                    if (isinstance(sub, ast.keyword) and sub.arg == "idname" and
                            isinstance(sub.value, ast.Constant)):
                        defs[key] = sub.value.value
                        if _has_use_brushes(fn):
                            brush_ids.add(sub.value.value)
                        break
                else:
                    funcs[key] = fn
    panel = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "VIEW3D_PT_tools_active")
    env = {}
    for st in panel.body:
        if isinstance(st, ast.Assign) and len(st.targets) == 1 and isinstance(st.targets[0], ast.Name):
            env[st.targets[0].id] = st.value

    def entries(node):
        """Top-level entries of a tool list (stars expanded, groups kept)."""
        out = []
        for elt in node.elts:
            if isinstance(elt, ast.Starred) and isinstance(elt.value, ast.Name) and elt.value.id in env:
                out += entries(env[elt.value.id])
            else:
                out.append(elt)
        return out

    def ids(node, seen=()):
        if isinstance(node, (ast.Tuple, ast.List)):
            return [i for e in node.elts for i in ids(e, seen)]
        if isinstance(node, ast.Starred):
            return ids(node.value, seen)
        if isinstance(node, ast.Name) and node.id in env:
            return ids(env[node.id], seen)
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            if node.value.id == "VIEW3D_PT_tools_active" and node.attr in env:
                return ids(env[node.attr], seen)
            key = node.value.id + "." + node.attr
            if key in defs:
                return [defs[key]]
            if key in funcs and key not in seen:
                return walk_body(funcs[key], seen + (key,))
            return []
        if isinstance(node, ast.Lambda):
            return walk_body(node.body, seen)
        if isinstance(node, ast.Call):
            fn = node.func
            if isinstance(fn, ast.Attribute) and fn.attr == "from_dict":
                for sub in ast.walk(node):
                    if isinstance(sub, ast.keyword) and sub.arg == "idname" and \
                            isinstance(sub.value, ast.Constant):
                        if _has_use_brushes(node):
                            brush_ids.add(sub.value.value)
                        return [sub.value.value]
            if isinstance(fn, ast.Name) and fn.id == "generate_from_enum_ex":
                out = _generated_ids(node)
                if _has_use_brushes(node):
                    brush_ids.update(out)
                return out
        return []  # None separators, other calls

    def walk_body(body, seen):
        """Every tool a lambda's or static method's body can return."""
        out = []
        for sub in ast.walk(body) if not isinstance(body, list) else [n for b in body for n in ast.walk(b)]:
            if isinstance(sub, (ast.Attribute, ast.Call)) and not (
                    isinstance(sub, ast.Attribute) and isinstance(sub.value, ast.Attribute)):
                for i in ids(sub, seen):
                    if i not in out:
                        out.append(i)
        return out

    modes = {}
    select_default = set(ids(env["_tools_select"]))
    for k, v in zip(env["_tools"].keys, env["_tools"].values):
        if isinstance(k, ast.Constant) and isinstance(k.value, str):
            top = [e for e in entries(v) if not (isinstance(e, ast.Constant) and e.value is None)]
            all_ids = set(i for e in top for i in ids(e))
            select = set(ids(top[0])) if top else set()
            if "builtin.select" not in select:
                # The fallback is the group holding `tool_fallback_id` ("builtin.select"), where
                # the mode has it (vertex / texture / weight paint: inside a lambda).
                select = select_default & all_ids
            modes[k.value] = (all_ids, select, all_ids & brush_ids)
    return modes, set(defs.values()) | set(i for m in modes.values() for i in m[0])


MODES, ALL_TOOL_IDS = toolbar_tools(toolbar_src)
ENGINES = registered_engines()
SPECIAL_NAMES = {"engine": ENGINES, "tool": ALL_TOOL_IDS, "tool_fallback": ALL_TOOL_IDS}
OVERRIDES = {("Object", "data"): T.Mesh.bl_rna}
ICONS = set(T.UILayout.bl_rna.functions["prop"].parameters["icon"].enum_items.keys())
KEYWORDS = {"and", "or", "not", "in", "True", "False", "None"}

# ---- The tool's stored settings ----

_dynamic = {}
_tool = bpy.data.workspaces[0].tools.from_space_view3d_mode("OBJECT", create=True)


def dynamic_root(name):
    """The RNA struct of `tool_op:<OT>` / `tool_gizmo:<GGT>`, or raise KeyError."""
    if name in _dynamic:
        if _dynamic[name] is None:
            raise KeyError("unknown " + name)
        return _dynamic[name]
    struct = None
    try:
        if name.startswith("tool_op:"):
            c_id = name[len("tool_op:"):]
            mod, sep, fn = c_id.partition("_OT_")
            if not sep:
                raise KeyError("not a C operator idname: " + c_id)
            struct = getattr(getattr(bpy.ops, mod.lower()), fn).get_rna_type()
            if struct.identifier != c_id:
                raise KeyError("operator %s is %s" % (c_id, struct.identifier))
        else:
            struct = _tool.gizmo_group_properties(name[len("tool_gizmo:"):]).bl_rna
    except KeyError:
        _dynamic[name] = None
        raise
    except Exception as ex:
        _dynamic[name] = None
        raise KeyError("unknown %s (%s)" % (name, str(ex).strip()))
    _dynamic[name] = struct
    return struct


problems = []


def walk(struct, path):
    """Return (struct_after, last_prop) or raise KeyError."""
    segs = re.findall(r"[A-Za-z_][A-Za-z_0-9]*|\[\d+\]", path)
    prop = None
    for seg in segs:
        if seg.startswith("["):
            if prop is None or prop.type != 'COLLECTION':
                raise KeyError("index on non-collection " + path)
            struct = prop.fixed_type
            prop = None
            continue
        if prop is not None:
            if prop.type == 'POINTER':
                struct = OVERRIDES.get((struct.identifier, prop.identifier), prop.fixed_type)
            elif prop.type == 'COLLECTION':
                # Collection property access (e.g. vertex_groups.active_index): the collection's srna.
                srna = getattr(prop, "srna", None)
                struct = srna if srna is not None else prop.fixed_type
            else:
                raise KeyError("dot after non-pointer in " + path)
        if seg not in struct.properties:
            raise KeyError("%s has no '%s' (path %s)" % (struct.identifier, seg, path))
        prop = struct.properties[seg]
    return struct, prop


def resolve(path, data_struct, where):
    root = path.split(".")[0].split("[")[0]
    try:
        if root.startswith(DYNAMIC_ROOT_PREFIXES):
            base = dynamic_root(root)
            rest = path[len(root) + 1:]
            return (base, None) if not rest else walk(base, rest)
        if root in ROOTS:
            rest = path[len(root) + 1:]
            if not rest:
                return ROOTS[root], None
            return walk(ROOTS[root], rest)
        if data_struct is None:
            raise KeyError("no data struct")
        return walk(data_struct, path)
    except KeyError as ex:
        problems.append("%s: %s" % (where, ex))
        return None, None


def struct_of(path, where):
    s, p = resolve(path, ROOTS["object"], where)
    if p is None:
        return s
    if p.type == 'POINTER':
        return OVERRIDES.get((s.identifier, p.identifier), p.fixed_type)
    problems.append("%s: data path is not a pointer: %s" % (where, path))
    return None


NAME = r"(?:tool_op:|tool_gizmo:)?[A-Za-z_]"


def check_expr(expr, data_struct, where):
    if not expr:
        return
    # syntax (as Python; `tool_op:X` names made identifiers first)
    try:
        ast.parse(re.sub(r"\b(tool_op|tool_gizmo):", r"\1__", expr), mode="eval")
    except SyntaxError as ex:
        problems.append("%s: expression %r: %s" % (where, expr, ex))
        return
    # names
    for tok in re.findall(r"'[^']*'|" + NAME + r"[A-Za-z_0-9.]*(?:\[\d+\][A-Za-z_0-9.]*)*", expr):
        if tok.startswith("'") or tok in KEYWORDS or tok in SPECIAL_NAMES:
            continue
        resolve(tok, data_struct, where + " expr")
    # enum literals: name == 'X', name != 'X', name in {...}, name not in {...}
    for name, lit in re.findall("(" + NAME + r"[\w.\[\]]*)\s*(?:==|!=)\s*'([^']*)'", expr):
        check_enum(name, [lit], data_struct, where)
    for name, items in re.findall("(" + NAME + r"[\w.\[\]]*)\s+(?:not\s+)?in\s+\{([^}]*)\}", expr):
        check_enum(name, re.findall(r"'([^']*)'", items), data_struct, where)


def check_enum(name, lits, data_struct, where):
    if name in SPECIAL_NAMES:
        for lit in lits:
            if lit not in SPECIAL_NAMES[name]:
                problems.append("%s: '%s' not a value of %s (%s)" % (where, lit, name, sorted(SPECIAL_NAMES[name])))
        return
    s, p = resolve(name, data_struct, where + " enum")
    if p is None:
        return
    if p.type != 'ENUM':
        problems.append("%s: %s is not an enum" % (where, name))
        return
    keys = set(p.enum_items.keys())
    if not keys:  # dynamic enum, static list empty
        return
    for lit in lits:
        if lit not in keys:
            problems.append("%s: '%s' not an item of %s (%s)" % (where, lit, name, sorted(keys)))


def check_icon(icon, where):
    if icon and icon not in ICONS:
        problems.append("%s: unknown icon %s" % (where, icon))


def check_operator(idname, props, where):
    mod, _, name = idname.partition(".")
    try:
        op = getattr(getattr(bpy.ops, mod), name)
        rna = op.get_rna_type()
    except Exception as ex:
        problems.append("%s: operator %s: %s" % (where, idname, ex))
        return
    for k, v in (props or {}).items():
        if k not in rna.properties:
            problems.append("%s: operator %s has no property %s" % (where, idname, k))
        elif rna.properties[k].type == 'ENUM' and isinstance(v, str):
            keys = set(rna.properties[k].enum_items.keys())
            if keys and v not in keys:
                problems.append("%s: %s.%s has no item %s" % (where, idname, k, v))


def check_boolean(path, data_struct, where, what):
    s, p = resolve(path, data_struct, where + " " + what)
    if p is not None and p.type != 'BOOLEAN':
        problems.append("%s: %s %s not boolean" % (where, what, path))


def check_section(sec, parent_struct, where):
    for k in sec:
        if k not in SECTION_KEYS:
            problems.append("%s/%s: unknown section key %r" % (where, sec.get("id", "?"), k))
    where = where + "/" + sec["id"]
    data_struct = parent_struct
    if "data" in sec:
        data_struct = struct_of(sec["data"], where + " data")
    check_expr(sec.get("when"), data_struct, where + " when")
    check_expr(sec.get("enabled"), data_struct, where + " enabled")
    if sec.get("header_prop"):
        s, p = resolve(sec["header_prop"], data_struct, where + " header_prop")
        if p is not None and p.type != 'BOOLEAN':
            problems.append("%s: header_prop not boolean" % where)
    for i, r in enumerate(sec.get("rows", [])):
        w = "%s row %d" % (where, i)
        for k in r:
            if k not in ROW_KEYS:
                problems.append("%s: unknown row key %r" % (w, k))
        for key in ("prop", "curve", "id_picker"):
            if key in r:
                s, p = resolve(r[key], data_struct, w + " " + key)
                if p is not None and key == "curve" and \
                        p.fixed_type.identifier not in {"CurveMapping", "CurveProfile"}:
                    problems.append("%s: curve is %s" % (w, p.fixed_type.identifier))
                if p is not None and key == "id_picker" and p.type != 'POINTER':
                    problems.append("%s: id_picker not a pointer" % w)
        for wp in r.get("with", []):
            check_boolean(wp, data_struct, w, "with")
        if r.get("with"):
            check_boolean(r["prop"], data_struct, w, "with-row prop")
        if r.get("leading"):
            check_boolean(r["leading"], data_struct, w, "leading")
        if "list" in r:
            s, p = resolve(r["list"], data_struct, w + " list")
            if p is not None and p.type != 'COLLECTION':
                problems.append("%s: list is not a collection" % w)
            s2, p2 = resolve(r["active"], data_struct, w + " list active")
            if p2 is not None and p2.type != 'INT':
                problems.append("%s: list active is not an int" % w)
        else:
            check_expr(r.get("active"), data_struct, w + " active")
        check_expr(r.get("enabled"), data_struct, w + " enabled")
        if "prop" in r:
            n_before = len(problems)
            s, p = resolve(r["prop"], data_struct, w + " prop")
            del problems[n_before:]  # already reported by the loop above
            if p is not None and "text" not in r and not p.name:
                problems.append("%s: %s has no RNA name and no text" % (w, r["prop"]))
            if p is not None and r.get("toggle") and p.type != 'BOOLEAN':
                problems.append("%s: toggle on non-boolean %s" % (w, r["prop"]))
        if "search" in r:
            resolve(r["search"], data_struct, w + " search")
        for t in r.get("trailing", []):
            s, p = resolve(t["prop"], data_struct, w + " trailing")
            if p is not None and p.type != 'BOOLEAN':
                problems.append("%s: trailing %s not boolean" % (w, t["prop"]))
            check_icon(t.get("icon_on"), w)
            check_icon(t.get("icon_off"), w)
        check_expr(r.get("when"), data_struct, w + " when")
        check_icon(r.get("icon"), w)
        if r.get("tool_icon") and r.get("label") != "@tool":
            problems.append("%s: tool_icon on a label other than @tool" % w)
        if "operator" in r:
            check_operator(r["operator"], r.get("props"), w)
            name = (r.get("props") or {}).get("name")
            if r["operator"] == "wm.tool_set_by_id":
                if name not in SPECIAL_NAMES["tool"]:
                    problems.append("%s: tool %s not in this mode" % (w, name))
            elif name and r["operator"] == "wm.call_asset_shelf_popover":
                if not hasattr(T, name):
                    problems.append("%s: no asset shelf %s" % (w, name))
            elif name and not hasattr(T, name):
                problems.append("%s: no type %s" % (w, name))
        if r.get("new"):
            check_operator(r["new"], None, w)
        if r.get("expand"):
            s, p = resolve(r["prop"], data_struct, w)
            if p is not None and p.type != 'ENUM':
                problems.append("%s: expand on non-enum %s" % (w, r["prop"]))
    for c in sec.get("children", []):
        check_section(c, data_struct, where)


for f in files:
    base = os.path.basename(f)
    n0 = len(problems)
    try:
        doc = json.load(open(f))
    except json.JSONDecodeError as ex:
        problems.append("%s: JSON: %s" % (base, ex))
        print("%s: %d problems" % (base, len(problems) - n0))
        continue
    mode = MODE_OF_FILE.get(base[:-5])
    if mode in MODES:
        mode_tools, mode_select, mode_brushes = MODES[mode]
        if base[:-5] in NON_BRUSH_FILES:
            mode_tools = mode_tools - mode_brushes
        SPECIAL_NAMES["tool"], SPECIAL_NAMES["tool_fallback"] = mode_tools, mode_select
    else:
        SPECIAL_NAMES["tool"] = SPECIAL_NAMES["tool_fallback"] = ALL_TOOL_IDS
    OVERRIDES[("Object", "data")] = DATA_OF_MODE.get(mode, T.Mesh.bl_rna)
    root = doc.get("root", "object")
    for k in doc:
        if k not in ("root", "sections"):
            problems.append("%s: unknown top-level key %r" % (base, k))
    for sec in doc["sections"]:
        check_section(sec, struct_of(root, "root") if root != "object" else ROOTS["object"], base)
    print("%s (%s, %d tools): %d problems" % (base, mode, len(SPECIAL_NAMES["tool"]), len(problems) - n0))
    if mode in MODES:
        text = open(f).read()
        unnamed = sorted(t for t in SPECIAL_NAMES["tool"] if "'%s'" % t not in text and '"%s"' % t not in text)
        print("   note: tools of the mode not named in the file (no settings drawn?): %s" % unnamed)

for p in problems:
    print("  ", p)

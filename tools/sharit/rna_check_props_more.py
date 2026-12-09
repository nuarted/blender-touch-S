"""Run inside Blender (background, factory startup): check the Texture tab and Freestyle panel sets
(`props_drafts/properties_texture.json`, `props_drafts/properties_freestyle.json`), or any panel set
written the same way. Pure RNA / class introspection; saves nothing.

Based on rna_check_tooltab.py (roots, operators, icons, enum literals), with what these files need:
- every key is one the description parser reads (`sharit_panel_desc.cc` parse_row / parse_section /
  toggle_desc); header-only row keys (`kind`, `popover`...) are problems in a panel set;
- conditions compile with a port of sharit_panel_desc.cc's grammar; every name resolves; enum
  literals are items of their enum; `engine` literals are registered engines;
- roots as the engine has them (`sharit_panel_bind.cc` split_root): object, scene, view_layer, space
  (SpaceProperties), workspace, window, preferences, pose_bone, bone, edit_bone, armature,
  collection, the physics modifiers; a bare root name the data has as its own property is the
  data's (`own_property`); a section's `data` must start with a root (`resolve_data`);
- polymorphic data (a Texture, a modifier, a line style modifier): a `when` with `X.type == 'L'` /
  `X.type in {...}` narrows the struct at path X to the matching subtypes (CloudsTexture,
  DisplaceModifier, LineStyleColorModifier_AlongStroke...), intersected down the section tree;
  a row's prop must exist in every candidate (unconstrained: in every subtype), a condition's name
  in at least one;
- the Texture tab's roots (Blender's Properties context members, `roots_from_context`):
  `texture` (Texture, narrowed to CloudsTexture... by `texture.type` / a section's `type`),
  `texture_slot` (read as ParticleSettingsTextureSlot: Blender's Properties editor gives a slot
  only for a particle system's, buttons_context.cc:1142) and `texture_user` (generic: whatever the
  tab's user menu picked, so its paths are only checked to exist in at least one of the users
  buttons_texture.cc can list); `id_data.` on a `texture_user` section reaches the user's
  data-block, narrowed by `id_data.id_type` literals;
- rows: props exist and are writable (read-only only with `enabled: "False"`), slider on numbers,
  FACTOR / PERCENTAGE numbers carry `slider` (Blender draws them as sliders), toggle on booleans,
  expand on enums, leading / trailing / header props are booleans, `id_picker` an ID pointer with
  its `new` operator, `ramp` a ColorRamp, `curve` curve data, `search` a collection, lists (item
  toggles, active int, operators, menu), operators and their props, `enum_menu`, `wm.call_menu`
  names, icons, `auto: custom` on an ID, `wm.properties_add`'s `data_path` resolves from Python's
  context;
- sections against Blender's panel types (SHARiT's own `SHARIT_PT_*` sections are skipped and
  transparent for nesting): title == bl_label, closed == DEFAULT_CLOSED, hide_header ==
  HIDE_HEADER, nesting == bl_parent_id, the `engine` test (own or inherited) == COMPAT_ENGINES
  (minus the dead 'BLENDER_RENDER'), sibling order == Blender's (bl_order, then registration);
  panels of the files' Properties contexts that no section covers are listed as info.

Usage:
  Blender --background --factory-startup --python rna_check_props_more.py -- FILE.json [...]
"""
import bpy
import json
import os
import re
import sys

files = sys.argv[sys.argv.index("--") + 1:]
T = bpy.types

ROOTS = {
    "object": T.Object.bl_rna, "scene": T.Scene.bl_rna, "view_layer": T.ViewLayer.bl_rna,
    # (SHARIT_SPACE=SpaceImageEditor: a set shown in another editor's context, its sidebar's.)
    "space": getattr(T, os.environ.get("SHARIT_SPACE", "SpaceProperties")).bl_rna,
    # (the frame's main editor's space; SHARIT_MAIN_SPACE names another editor's)
    "main_space": getattr(T, os.environ.get("SHARIT_MAIN_SPACE", "SpaceImageEditor")).bl_rna,
    "workspace": T.WorkSpace.bl_rna, "window": T.Window.bl_rna,
    "preferences": T.Preferences.bl_rna, "pose_bone": T.PoseBone.bl_rna, "bone": T.Bone.bl_rna,
    "edit_bone": T.EditBone.bl_rna, "armature": T.Armature.bl_rna, "collection": T.Collection.bl_rna,
    "cloth_modifier": T.ClothModifier.bl_rna, "soft_body_modifier": T.SoftBodyModifier.bl_rna,
    "collision_modifier": T.CollisionModifier.bl_rna, "fluid_modifier": T.FluidModifier.bl_rna,
    "dynamic_paint_modifier": T.DynamicPaintModifier.bl_rna, "nodes_modifier": T.NodesModifier.bl_rna,
    "texture": T.Texture.bl_rna, "texture_slot": T.ParticleSettingsTextureSlot.bl_rna,
}


class Generic(list):
    """Structs a generic pointer may be: paths need only exist in one of them."""


# `texture_user`: the users buttons_texture_users_from_context lists with an RNA pointer (node users
# have none): texture slots, the texture modifiers, a texture field, a fluid flow, a Geometry Nodes
# socket.
TEXTURE_USERS = Generic(getattr(T, n).bl_rna for n in (
    "BrushTextureSlot", "ParticleSettingsTextureSlot", "LineStyleTextureSlot", "TextureSlot",
    "FieldSettings", "FluidFlowSettings", "NodeSocketTexture", "DisplaceModifier", "WaveModifier",
    "WarpModifier", "VolumeDisplaceModifier", "VertexWeightEditModifier", "VertexWeightMixModifier",
    "VertexWeightProximityModifier"))
GENERIC_ROOTS = {"texture_user": TEXTURE_USERS}
# The data-blocks those users belong to (`id_data`), by `id_type`.
USER_OWNERS = {"OBJECT": T.Object.bl_rna, "PARTICLE": T.ParticleSettings.bl_rna,
               "LINESTYLE": T.FreestyleLineStyle.bl_rna, "NODETREE": T.NodeTree.bl_rna,
               "BRUSH": T.Brush.bl_rna}
# Python context members `wm.properties_add` may start its data_path with.
CONTEXT_ROOTS = {"object": T.Object.bl_rna, "scene": T.Scene.bl_rna, "view_layer": T.ViewLayer.bl_rna,
                 "space_data": T.SpaceProperties.bl_rna, "collection": T.Collection.bl_rna,
                 "texture": T.Texture.bl_rna}
OVERRIDES = {}
KEYWORDS = {"and", "or", "not", "in", "True", "False", "None"}
ICONS = set(T.UILayout.bl_rna.functions["prop"].parameters["icon"].enum_items.keys())
DEAD_ENGINES = {"BLENDER_RENDER"}

# ---- the description parser's keys (sharit_panel_desc.cc) ----
SECTION_KEYS = {"id", "title", "data", "closed", "hide_header", "header_prop", "header_operator",
                "header", "after", "side", "each", "each_context", "when", "header_active",
                "header_enabled", "header_preset", "rows", "children"}
ROW_KIND_KEYS = ("prop", "operator", "ramp", "palette", "list", "menu", "label", "separator",
                 "curve", "id_picker", "auto", "categories")
ROW_KEYS = set(ROW_KIND_KEYS) | {
    "props", "enum_menu", "op_context", "text", "index", "icon", "tool_icon", "heading", "search", "new",
    "invert", "slider", "expand", "toggle", "icon_view", "leading", "leading_dims", "with",
    "labels", "icons", "trailing", "when", "active", "list_active", "enabled",
    # list
    "add", "remove", "move", "move_prop", "rows", "children", "expanded", "icon_group",
    "active_ptr", "index_toggle_op", "add_props", "remove_props", "toggles", "index_toggle",
    "detail", "detail_else", "detail_from", "item_when", "detail_when", "inactive_when",
}
HEADER_ONLY_KEYS = {"kind", "show_text", "depress", "popover", "popover_prop", "popover_set",
                    "popover_height", "open", "template", "icon_when", "segments"}
TOGGLE_KEYS = {"prop", "index", "icon_on", "icon_off", "name", "enum_on", "enum_off", "operator", "props"}

problems = []
info = []


def registered_engines():
    scene = bpy.context.scene
    old = scene.render.engine
    names = set()
    try:
        scene.render.engine = "__none__"
    except TypeError as ex:
        names = set(re.findall(r"'([A-Z_0-9]+)'", str(ex).split("not found in", 1)[-1]))
    scene.render.engine = old
    return names


ENGINES = registered_engines()
# The choices of each `categories` row of the file being checked, by the row's name.
CATEGORIES = {}
SPECIAL = {"engine": ENGINES, "has_collections": None, "is_saved": None, "collection_is_scene": None,
           "tool": None, "tool_fallback": None, "sequencer_scene_differs": None, "framerate_custom": None}

# ---- structs and their subtypes ----
ALL_STRUCTS = []
for _name in dir(T):
    _rna = getattr(getattr(T, _name), "bl_rna", None)
    if _rna is not None and getattr(_rna, "identifier", None) == _name and hasattr(_rna, "properties"):
        ALL_STRUCTS.append(_rna)


def inherits(s, base_id):
    b = s.base
    while b is not None:
        if b.identifier == base_id:
            return True
        b = b.base
    return False


def is_id(s):
    return s is not None and (s.identifier == "ID" or inherits(s, "ID"))


_desc_cache = {}


def descendants(s):
    if s.identifier not in _desc_cache:
        _desc_cache[s.identifier] = [d for d in ALL_STRUCTS if inherits(d, s.identifier)]
    return _desc_cache[s.identifier]


def norm(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


# A `type` item whose subtype is named otherwise (rna_linestyle.cc: POLYGONIZATION's struct).
SUBTYPE_ALIASES = {("LineStyleGeometryModifier", "POLYGONIZATION"): "LineStyleGeometryModifier_Polygonalization"}
# Object.data's type for an `object.type` constraint (the tooltab checker's per-mode override).
OBJECT_DATA = {"MESH": "Mesh", "CURVE": "Curve", "SURFACE": "SurfaceCurve", "FONT": "TextCurve",
               "META": "MetaBall", "ARMATURE": "Armature", "LATTICE": "Lattice", "CAMERA": "Camera",
               "LIGHT": "Light", "GREASEPENCIL": "GreasePencil", "CURVES": "Curves",
               "POINTCLOUD": "PointCloud", "VOLUME": "Volume", "SPEAKER": "Speaker",
               "LIGHT_PROBE": "LightProbe"}


def subtypes_for(s, lits):
    """The subtypes of `s` a `type` literal names (CLOUDS -> CloudsTexture, DISPLACE ->
    DisplaceModifier, ALONG_STROKE -> LineStyleColorModifier_AlongStroke); `s` when none does."""
    desc = descendants(s)
    if not desc:
        return [s]
    bn = norm(s.identifier)
    out = []
    for lit in lits:
        ln = norm(lit)
        alias = SUBTYPE_ALIASES.get((s.identifier, lit))
        if alias:
            ln = norm(alias[len(s.identifier):])
        found = []
        for d in desc:
            dn = norm(d.identifier)
            if dn.startswith(bn):
                dn = dn[len(bn):]
            elif dn.endswith(bn):
                dn = dn[:-len(bn)]
            if dn == ln:
                found.append(d)
        for f in (found or [s]):
            if f not in out:
                out.append(f)
    return out


# ---- condition grammar (port of sharit_panel_desc.cc's parser, as rna_check_props_ols.py) ----

class _P:
    def __init__(self, text):
        self.t, self.i = text, 0

    def ws(self):
        while self.i < len(self.t) and self.t[self.i].isspace():
            self.i += 1

    def peek_word(self, w):
        self.ws()
        if not self.t.startswith(w, self.i):
            return False
        e = self.i + len(w)
        return e >= len(self.t) or not (self.t[e].isalnum() or self.t[e] == "_")

    def eat_word(self, w):
        if self.peek_word(w):
            self.i += len(w)
            return True
        return False

    def eat(self, s):
        self.ws()
        if self.t.startswith(s, self.i):
            self.i += len(s)
            return True
        return False

    def expr(self):
        self.and_()
        while self.eat_word("or"):
            self.and_()

    def and_(self):
        self.not_()
        while self.eat_word("and"):
            self.not_()

    def not_(self):
        if self.peek_word("not"):
            self.i += 3
            self.not_()
            return
        self.compare()

    def compare(self):
        self.primary()
        for op in ("==", "!=", "<=", ">=", "<", ">"):
            if self.eat(op):
                self.primary()
                return
        if self.eat_word("in"):
            self.primary()
            return
        save = self.i
        if self.eat_word("not") and self.eat_word("in"):
            self.primary()
            return
        self.i = save

    def primary(self):
        self.ws()
        if self.i >= len(self.t):
            raise SyntaxError("unexpected end")
        c = self.t[self.i]
        if c == "(":
            self.i += 1
            self.expr()
            if not self.eat(")"):
                raise SyntaxError("expected ')' at %d" % self.i)
            return
        if c in "{[":
            close = "}" if c == "{" else "]"
            self.i += 1
            self.ws()
            if self.i < len(self.t) and self.t[self.i] == close:
                self.i += 1
                return
            while True:
                self.primary()
                if self.eat(","):
                    continue
                if self.eat(close):
                    return
                raise SyntaxError("expected ',' or set end at %d" % self.i)
        if c in "'\"":
            j = self.t.find(c, self.i + 1)
            if j < 0:
                raise SyntaxError("unterminated string")
            self.i = j + 1
            return
        if c.isdigit() or c in "-.":
            self.i += 1
            while self.i < len(self.t) and (self.t[self.i].isdigit() or self.t[self.i] in ".e"):
                self.i += 1
            return
        if c.isalpha() or c == "_":
            while self.i < len(self.t) and (self.t[self.i].isalnum() or self.t[self.i] in "_."):
                self.i += 1
            if self.i < len(self.t) and self.t[self.i] == "[":
                e = self.i + 1
                while e < len(self.t) and self.t[e].isdigit():
                    e += 1
                if e > self.i + 1 and e < len(self.t) and self.t[e] == "]":
                    self.i = e + 1
            return
        raise SyntaxError("unexpected '%s' at %d" % (c, self.i))


def compile_error(text):
    p = _P(text)
    try:
        p.expr()
        if p.i < len(p.t) and p.t[p.i:].strip():
            return "trailing text at %d" % p.i
    except SyntaxError as ex:
        return str(ex)
    return None


# ---- type constraints ----

_CONS_RE = re.compile(r"(?<![\w.])((?:[A-Za-z_]\w*\.)*)type\s*(?:==\s*'([^']*)'|in\s*\{([^}]*)\})")


_ID_TYPE_RE = re.compile(r"(?<![\w.])id_data\.id_type\s*(?:==\s*'([^']*)'|in\s*\{([^}]*)\})")


def constraints_of(expr):
    """{path: set of type literals} a condition narrows (`X.type == 'L'`, `X.type in {...}`, and
    `id_data.id_type ...` as the path "id_data"); one condition's literals per path are united
    (its `or`s)."""
    out = {}
    if not expr:
        return out
    for prefix, lit, items in _CONS_RE.findall(expr):
        key = prefix[:-1]
        lits = {lit} if lit else set(re.findall(r"'([^']*)'", items))
        out.setdefault(key, set()).update(lits)
    for lit, items in _ID_TYPE_RE.findall(expr):
        lits = {lit} if lit else set(re.findall(r"'([^']*)'", items))
        out.setdefault("id_data", set()).update(lits)
    return out


def combine(a, b):
    """Constraints of nested conditions: intersected per path."""
    out = {k: set(v) for k, v in a.items()}
    for k, v in b.items():
        out[k] = (out[k] & v) if k in out else set(v)
    return out


def keep_rooted(cons):
    return {k: v for k, v in cons.items() if k.split(".")[0] in ROOTS or k.split(".")[0] in GENERIC_ROOTS}


# ---- RNA paths ----

class PathError(KeyError):
    pass


def candidates(struct, prefix, cons):
    lits = cons.get(prefix)
    return subtypes_for(struct, lits) if lits else [struct]


def lookup(structs, seg, mode, constrained, path):
    found = []
    for s in structs:
        if seg in s.properties:
            found.append((s, s.properties[seg]))
            continue
        if not constrained:
            desc = descendants(s)
            has = [d for d in desc if seg in d.properties]
            if has and (mode == "any" or len(has) == len(desc)):
                found.append((has[0], has[0].properties[seg]))
                continue
            if has and mode == "all":
                missing = sorted(d.identifier for d in desc if d not in has)
                raise PathError("'%s' is not in every %s (missing in %s; path %s)" % (
                    seg, s.identifier, ", ".join(missing[:6]) + ("..." if len(missing) > 6 else ""), path))
        if mode == "all":
            raise PathError("%s has no '%s' (path %s)" % (s.identifier, seg, path))
    if not found:
        raise PathError("%s has no '%s' (path %s)" % ("/".join(s.identifier for s in structs), seg, path))
    return found


def walk(structs, path, prefix, cons, mode):
    segs = re.findall(r'[A-Za-z_][A-Za-z_0-9]*|\[\d+\]|\["[^"]*"\]', path)
    found = None
    cur = structs
    for seg in segs:
        if seg.startswith("["):
            if found is None:
                raise PathError("index without a property in " + path)
            p = found[0][1]
            if p.type == 'COLLECTION':
                cur = [p.fixed_type]
                found = None
            elif not (p.type in {'BOOLEAN', 'INT', 'FLOAT'} and p.array_length):
                raise PathError("index on non-array in " + path)
            prefix += seg
            continue
        if found is not None:
            # (a generic lookup may find the name in several structs: follow every pointer)
            nxt_structs = []
            for owner, p in found:
                if p.type == 'POINTER':
                    nxt = OVERRIDES.get((owner.identifier, p.identifier), p.fixed_type)
                    step = candidates(nxt, prefix, cons)
                    obj_prefix = prefix.rsplit(".", 1)[0] if "." in prefix else ""
                    if owner.identifier == "Object" and p.identifier == "data" and cons.get(obj_prefix):
                        step = [getattr(T, OBJECT_DATA[t]).bl_rna for t in sorted(cons[obj_prefix]) if t in OBJECT_DATA] or step
                elif p.type == 'COLLECTION':
                    step = [p.srna if p.srna is not None else p.fixed_type]
                else:
                    continue
                nxt_structs += [x for x in step if x not in nxt_structs]
            if not nxt_structs:
                raise PathError("dot after non-pointer %s in %s" % (found[0][1].identifier, path))
            cur = nxt_structs
        found = lookup(cur, seg, mode, cons.get(prefix) is not None, path)
        prefix = (prefix + "." if prefix else "") + seg
    return found


ROOT_MARK = "root"


def narrow(bases, cons):
    out = []
    for b in bases or []:
        for c in candidates(b, "", cons):
            if c not in out:
                out.append(c)
    return out


def resolve(path, bases, cons, where, mode="all"):
    """[(struct, prop)...] for `path`, ROOT_MARK for a bare root, None for a special name or an
    error (reported). `bases`: the data's structs before narrowing by `type` constraints."""
    generic = isinstance(bases, Generic)
    data_structs = Generic(bases) if generic else narrow(bases, cons)
    if path in SPECIAL:
        return None
    if path.startswith("category."):
        if path[9:] not in CATEGORIES:
            problems.append("%s: no categories row named '%s'" % (where, path[9:]))
        return None
    root = re.split(r"[.\[]", path, maxsplit=1)[0]
    own = bool(data_structs) and "." not in path and "[" not in path and \
        any(root in s.properties for s in data_structs)
    try:
        if path.startswith("id_data."):
            if not generic:
                raise PathError("id_data. is only checked on a texture_user section: " + path)
            lits = cons.get("id_data")
            owners = [USER_OWNERS[t] for t in sorted(lits or ()) if t in USER_OWNERS]
            if not owners:  # no constraint, or literals of no user's data-block (the enum check says)
                return walk(list(USER_OWNERS.values()), path[len("id_data."):], "", {}, "any")
            return walk(owners, path[len("id_data."):], "", {}, mode)
        if root in GENERIC_ROOTS and not own:
            rest = path[len(root):].lstrip(".")
            if not rest:
                return ROOT_MARK
            return walk(GENERIC_ROOTS[root], rest, root, cons, "any")
        if root in ROOTS and not own:
            rest = path[len(root):].lstrip(".")
            structs = candidates(ROOTS[root], root, cons)
            if not rest:
                return ROOT_MARK
            return walk(structs, rest, root, cons, mode)
        if not data_structs:
            raise PathError("no data for relative path " + path)
        return walk(data_structs, path, "", cons, "any" if generic else mode)
    except PathError as ex:
        problems.append("%s: %s" % (where, ex.args[0]))
        return None


def last(found):
    return found[0][1] if isinstance(found, list) and found else None


def pointee(found):
    """The struct a pointer path points at (the first pointer among a generic lookup's finds)."""
    if not isinstance(found, list):
        return None
    for owner, p in found:
        if p.type == 'POINTER':
            return OVERRIDES.get((owner.identifier, p.identifier), p.fixed_type)
    return None


# ---- checks ----

def check_enum(name, lits, data_structs, cons, where):
    if name.startswith("category."):
        # ('' stands for "nothing picked yet": the first.)
        for lit in lits:
            if lit and lit not in CATEGORIES.get(name[9:], ()):
                problems.append("%s: '%s' is no choice of %s" % (where, lit, name))
        return
    if name in SPECIAL:
        allowed = SPECIAL[name]
        if allowed is None:
            problems.append("%s: %s is not an enum" % (where, name))
            return
        for lit in lits:
            if lit not in allowed:
                problems.append("%s: '%s' is not a value of %s (%s)" % (where, lit, name, sorted(allowed)))
        return
    found = resolve(name, data_structs, cons, where + " enum", "any")
    if not isinstance(found, list):
        return
    keys = set()
    for _, p in found:
        if p.type != 'ENUM':
            problems.append("%s: %s is not an enum" % (where, name))
            return
        keys |= set(p.enum_items.keys())
    if not keys or keys in ({"NONE"}, {"DEFAULT"}):
        return  # a dynamic enum: its items come from a function
    for lit in lits:
        if lit not in keys:
            problems.append("%s: '%s' is not an item of %s (%s)" % (where, lit, name, sorted(keys)))


def check_expr(expr, data_structs, cons, where):
    if expr is None:
        return
    if not isinstance(expr, str):
        problems.append("%s: condition is not a string" % where)
        return
    err = compile_error(expr)
    if err:
        problems.append("%s: condition %r does not compile: %s" % (where, expr, err))
        return
    cons = combine(cons, constraints_of(expr))
    for tok in re.findall(r"'[^']*'|\b\d[\d.e]*|[A-Za-z_][A-Za-z_0-9.]*(?:\[\d+\][A-Za-z_0-9.]*)*", expr):
        if tok.startswith("'") or tok[0].isdigit() or tok in KEYWORDS:
            continue
        name = re.sub(r"\[\d+\]$", "", tok)
        resolve(name, data_structs, cons, where + " name", "any")
    for name, lit in re.findall(r"([A-Za-z_][\w.]*)\s*(?:==|!=)\s*'([^']*)'", expr):
        check_enum(name, [lit], data_structs, cons, where)
    for name, items in re.findall(r"([A-Za-z_][\w.]*)\s+(?:not\s+)?in\s+\{([^}]*)\}", expr):
        check_enum(name, re.findall(r"'([^']*)'", items), data_structs, cons, where)


def check_icon(icon, where):
    if icon and icon not in ICONS:
        problems.append("%s: unknown icon %s" % (where, icon))


def op_rna(idname, where):
    mod, _, name = idname.partition(".")
    try:
        return getattr(getattr(bpy.ops, mod), name).get_rna_type()
    except Exception as ex:
        problems.append("%s: operator %s: %s" % (where, idname, str(ex).strip()))
        return None


def check_context_path(path, where):
    """`wm.properties_add`'s data_path, evaluated as `context.<path>` in the Properties editor."""
    root, _, rest = path.partition(".")
    base = CONTEXT_ROOTS.get(root)
    if base is None:
        problems.append("%s: data_path %r does not start with a context member %s" % (where, path, sorted(CONTEXT_ROOTS)))
        return
    if not rest:
        return
    try:
        found = walk([base], rest, "", {}, "all")
        p = found[0][1]
        target = pointee(found) if p.type == 'POINTER' else None
        if target is None or not is_id(target):
            problems.append("%s: data_path %r is not an ID" % (where, path))
    except PathError as ex:
        problems.append("%s: data_path: %s" % (where, ex.args[0]))


def check_operator(idname, props, where, enum_menu=None):
    rna = op_rna(idname, where)
    if rna is None:
        return
    for k, v in (props or {}).items():
        if k not in rna.properties:
            problems.append("%s: operator %s has no property %s" % (where, idname, k))
        elif rna.properties[k].type == 'ENUM' and isinstance(v, str):
            keys = set(rna.properties[k].enum_items.keys())
            if keys and v not in keys:
                problems.append("%s: %s.%s has no item %s" % (where, idname, k, v))
    if enum_menu:
        p = rna.properties.get(enum_menu)
        if p is None or p.type != 'ENUM':
            problems.append("%s: enum_menu %s is not an enum of %s" % (where, enum_menu, idname))
    if idname == "wm.call_menu":
        name = (props or {}).get("name", "")
        cls = getattr(T, name, None)
        if cls is None or not issubclass(cls, T.Menu):
            problems.append("%s: wm.call_menu name %r is not a Menu" % (where, name))
    if idname == "wm.properties_add":
        check_context_path((props or {}).get("data_path", ""), where)


def check_bool(path, data_structs, cons, where, what):
    found = resolve(path, data_structs, cons, "%s %s" % (where, what))
    if isinstance(found, list):
        for _, p in found:
            if p.type != 'BOOLEAN':
                problems.append("%s: %s %s is %s, not a boolean" % (where, what, path, p.type))
                return


def check_toggle(t, structs, cons, where):
    for k in t:
        if k not in TOGGLE_KEYS:
            problems.append("%s: unknown toggle key %r" % (where, k))
    if "operator" in t:
        # A list row's button: Blender's operator ("@item" / "@owner" stand for names).
        check_operator(t["operator"], t.get("props"), where + " toggle")
        check_icon(t.get("icon_off"), where)
        if "prop" in t:
            problems.append("%s: a toggle with an operator has no prop" % where)
        return
    found = resolve(t.get("prop", ""), structs, cons, where + " toggle")
    p = last(found)
    if p is not None:
        if "enum_on" in t:
            if p.type != 'ENUM':
                problems.append("%s: toggle %s with enum_on is not an enum" % (where, t["prop"]))
        elif p.type != 'BOOLEAN':
            problems.append("%s: toggle %s is not a boolean" % (where, t["prop"]))
    check_icon(t.get("icon_on"), where)
    check_icon(t.get("icon_off"), where)


def check_prop_row(r, structs, cons, w):
    found = resolve(r["prop"], structs, cons, w + " prop")
    if not isinstance(found, list):
        if found == ROOT_MARK:
            problems.append("%s: prop %s is a root, not a property" % (w, r["prop"]))
        return
    types = {p.type for _, p in found}
    if len(types) > 1:
        problems.append("%s: %s has different types in its subtypes: %s" % (w, r["prop"], sorted(types)))
    p = found[0][1]
    if p.is_readonly and p.type not in {'POINTER', 'COLLECTION'} and r.get("enabled") != "False":
        problems.append("%s: %s is read-only" % (w, r["prop"]))
    if r.get("slider") and p.type not in {'INT', 'FLOAT'}:
        problems.append("%s: slider on %s %s" % (w, p.type, r["prop"]))
    if r.get("toggle") and p.type != 'BOOLEAN':
        problems.append("%s: toggle on %s %s" % (w, p.type, r["prop"]))
    if r.get("expand") and p.type != 'ENUM':
        problems.append("%s: expand on non-enum %s" % (w, r["prop"]))
    if p.type in {'INT', 'FLOAT'} and p.subtype in {'FACTOR', 'PERCENTAGE'} and not r.get("slider"):
        problems.append("%s: %s is %s (Blender draws a slider) but has no slider" % (w, r["prop"], p.subtype))
    if "text" not in r and not p.name:
        problems.append("%s: %s has no RNA name and no text" % (w, r["prop"]))
    if "search" in r:
        s = resolve(r["search"], structs, cons, w + " search")
        if isinstance(s, list) and s[0][1].type != 'COLLECTION':
            problems.append("%s: search %s is not a collection" % (w, r["search"]))
    if r.get("leading"):
        check_bool(r["leading"], structs, cons, w, "leading")
    if "leading_dims" in r and not isinstance(r["leading_dims"], bool):
        problems.append("%s: leading_dims is not a bool" % w)
    for wp in r.get("with", []):
        check_bool(wp, structs, cons, w, "with")
    if r.get("with"):
        check_bool(r["prop"], structs, cons, w, "with-row prop")
    for key in ("labels", "icons"):
        if key in r and len(r[key]) != 1 + len(r.get("with", [])):
            problems.append("%s: %d %s for %d props" % (w, len(r[key]), key, 1 + len(r.get("with", []))))
    for icon in r.get("icons", []):
        check_icon(icon, w + " icons")


def check_list_row(r, structs, cons, w):
    found = resolve(r["list"], structs, cons, w + " list")
    item = None
    if isinstance(found, list):
        p = found[0][1]
        if p.type != 'COLLECTION':
            problems.append("%s: list %s is not a collection" % (w, r["list"]))
        else:
            item = [p.fixed_type]
    if r.get("active"):
        a = resolve(r["active"], structs, cons, w + " list active")
        if isinstance(a, list) and a[0][1].type != 'INT':
            problems.append("%s: list active %s is not an int" % (w, r["active"]))
    for t in r.get("toggles", []):
        if item:
            check_toggle(t, item, {}, w)
    for key in ("detail", "detail_else"):
        for d in r.get(key, []):
            if item:
                resolve(d, item, {}, w + " " + key)
    for key in ("item_when", "inactive_when", "detail_when"):
        if item:
            check_expr(r.get(key), item, {}, w + " " + key)
    check_expr(r.get("list_active"), structs, cons, w + " list_active")
    for key in ("add", "remove", "move", "index_toggle_op"):
        if r.get(key):
            check_operator(r[key], r.get(key + "_props"), w + " " + key)
    if r.get("move"):
        rna = op_rna(r["move"], w)
        if rna is not None and r.get("move_prop", "direction") not in rna.properties:
            problems.append("%s: move operator has no %s" % (w, r.get("move_prop", "direction")))
    if r.get("menu"):
        cls = getattr(T, r["menu"], None)
        if cls is None or not issubclass(cls, T.Menu):
            problems.append("%s: list menu %s is not a Menu" % (w, r["menu"]))


def check_row(r, structs, cons, w, section_structs):
    if "categories" in r:
        # A set's categories: a name and two or more choices, each with an identifier and a text;
        # conditions read the pick as `category.<name>` (CATEGORIES, filled before the checks).
        segs = r.get("segments", [])
        if set(r) - {"categories", "segments", "when"}:
            problems.append("%s: a categories row takes categories, segments and when only" % w)
        if not r["categories"] or len(segs) < 2:
            problems.append("%s: categories wants a name and two segments or more" % w)
        for seg in segs:
            if set(seg) != {"category", "text"} or not seg["category"] or not seg["text"]:
                problems.append("%s: a category wants `category` and `text` (%r)" % (w, seg))
        if len({seg.get("category") for seg in segs}) != len(segs):
            problems.append("%s: a category twice" % w)
        check_expr(r.get("when"), structs, cons, w + " when")
        return
    for k in r:
        if k in HEADER_ONLY_KEYS:
            problems.append("%s: header-only key %r in a panel row" % (w, k))
        elif k not in ROW_KEYS:
            problems.append("%s: unknown row key %r" % (w, k))
    kinds = [k for k in ROW_KIND_KEYS if k in r and not (k == "menu" and "list" in r)
             and not (k == "separator" and not r[k])]
    if len(kinds) != 1:
        problems.append("%s: row kinds %s" % (w, kinds))
    check_expr(r.get("when"), structs, cons, w + " when")
    rcons = combine(cons, constraints_of(r.get("when")))
    if "list" not in r:
        check_expr(r.get("active"), structs, rcons, w + " active")
    check_expr(r.get("enabled"), structs, rcons, w + " enabled")
    if "prop" in r:
        check_prop_row(r, structs, rcons, w)
    if "id_picker" in r:
        found = resolve(r["id_picker"], structs, rcons, w + " id_picker")
        target = pointee(found)
        if isinstance(found, list) and not is_id(target):
            problems.append("%s: id_picker %s is not an ID pointer" % (w, r["id_picker"]))
    if r.get("new"):
        check_operator(r["new"], None, w + " new")
    if "ramp" in r:
        found = resolve(r["ramp"], structs, rcons, w + " ramp")
        if isinstance(found, list) and (pointee(found) is None or pointee(found).identifier != "ColorRamp"):
            problems.append("%s: ramp %s is not a ColorRamp" % (w, r["ramp"]))
    if "curve" in r:
        found = resolve(r["curve"], structs, rcons, w + " curve")
        if isinstance(found, list) and (pointee(found) is None or
                                        pointee(found).identifier not in {"CurveMapping", "CurveProfile"}):
            problems.append("%s: curve %s is not curve data" % (w, r["curve"]))
    if "list" in r:
        check_list_row(r, structs, rcons, w)
    if "auto" in r:
        if r["auto"] == "custom":
            if not any(is_id(s) for s in section_structs):
                problems.append("%s: auto custom on non-ID data %s" % (w, [s.identifier for s in section_structs]))
        elif r["auto"] == "texture_user":
            pass  # the engine's native user menu (`template_texture_user`), no path
        elif r["auto"] and not r["auto"].startswith("node_view:"):
            resolve(r["auto"], structs, rcons, w + " auto")
    if "operator" in r:
        check_operator(r["operator"], r.get("props"), w, r.get("enum_menu"))
    if "op_context" in r:
        # `name=path`: the path must be a pointer from the row's data (the operator's context).
        name, _, path = r["op_context"].partition("=")
        if "operator" not in r or not name or not path:
            problems.append("%s: op_context %r needs an operator and name=path" % (w, r["op_context"]))
        else:
            p = last(resolve(path, structs, rcons, w + " op_context"))
            if p is not None and p.type != 'POINTER':
                problems.append("%s: op_context path %s is not a pointer" % (w, path))
    if "label" in r:
        # A label's `{path}` parts are read from Blender: each must resolve.
        for part in re.findall(r"\{([^}]*)\}", r["label"]):
            # (`{path:.2f}`: Python's fixed decimals, for a number.)
            part, _, spec = part.partition(":")
            if spec and not re.fullmatch(r"\.\df", spec):
                problems.append("%s: label format ':%s' (only ':.Nf')" % (w, spec))
            resolve(part, structs, rcons, w + " label part")
    for t in r.get("trailing", []):
        check_toggle(t, structs, rcons, w + " trailing")
    check_icon(r.get("icon"), w)
    if "label" in r and not isinstance(r["label"], str):
        problems.append("%s: label is not a string" % w)


# ---- Blender's panel types ----

def engines_of(expr):
    if not expr:
        return None
    m = re.search(r"\bengine\s+in\s+\{([^}]*)\}", expr)
    if m:
        return set(re.findall(r"'([^']*)'", m.group(1)))
    m = re.search(r"\bengine\s*==\s*'([^']*)'", expr)
    if m:
        return {m.group(1)}
    return None


def panel_type(idname):
    cls = getattr(T, idname, None)
    if isinstance(cls, type) and issubclass(cls, T.Panel):
        return cls
    return None


def reg_key(cls):
    import bl_ui
    mod = cls.__module__
    rank = 1000
    if mod.startswith("bl_ui."):
        short = mod[len("bl_ui."):]
        if short in bl_ui._modules:
            rank = bl_ui._modules.index(short)
    module = sys.modules.get(mod)
    classes = getattr(module, "classes", ()) if module else ()
    idx = classes.index(cls) if cls in classes else 9999
    return rank, idx


def order_key(cls, top):
    return (0 if (top and 'HIDE_HEADER' in getattr(cls, "bl_options", set())) else 1,
            getattr(cls, "bl_order", 0), reg_key(cls))


covered = set()
contexts = set()


def check_order(secs, parent_blender_id, where):
    """Sibling Blender panels in Blender's order, per Properties context; a repeated id starts a
    new run (variants of one panel for different data)."""
    runs, run, seen = [], [], set()
    for s in secs:
        cls = panel_type(s["id"])
        if cls is None:
            continue
        if s["id"] in seen:
            runs.append(run)
            run, seen = [], set()
        run.append(cls)
        seen.add(s["id"])
    runs.append(run)
    top = parent_blender_id is None
    for run in runs:
        by_ctx = {}
        for c in run:
            by_ctx.setdefault(getattr(c, "bl_context", ""), []).append(c)
        for ctx, lst in by_ctx.items():
            want = sorted(lst, key=lambda c: order_key(c, top))
            if lst != want:
                problems.append("%s: order %s, Blender's %s" % (
                    where, [c.__name__ for c in lst], [c.__name__ for c in want]))


def check_section(sec, parent_structs, parent_cons, parent_blender_id, parent_engines, where,
                  in_each_item=False):
    sid = sec.get("id", "?")
    where = where + "/" + sid
    for k in sec:
        if k not in SECTION_KEYS:
            problems.append("%s: unknown section key %r" % (where, k))
    cls = panel_type(sid)
    engines = engines_of(sec.get("when"))
    if cls is not None:
        covered.add(sid)
        contexts.add(getattr(cls, "bl_context", ""))
        want_title = cls.bl_label
        title = sec.get("title", "" if sec.get("hide_header") else None)
        if title != want_title:
            problems.append("%s: title %r != bl_label %r" % (where, sec.get("title"), want_title))
        opts = getattr(cls, "bl_options", set())
        if bool(sec.get("closed")) != ('DEFAULT_CLOSED' in opts):
            problems.append("%s: closed=%s, DEFAULT_CLOSED=%s" % (where, bool(sec.get("closed")), 'DEFAULT_CLOSED' in opts))
        if bool(sec.get("hide_header")) != ('HIDE_HEADER' in opts):
            problems.append("%s: hide_header=%s, HIDE_HEADER=%s" % (where, bool(sec.get("hide_header")), 'HIDE_HEADER' in opts))
        bl_parent = getattr(cls, "bl_parent_id", "")
        if (parent_blender_id or "") != bl_parent:
            problems.append("%s: nested under %r, bl_parent_id is %r" % (where, parent_blender_id, bl_parent))
        compat = getattr(cls, "COMPAT_ENGINES", None)
        have = engines if engines is not None else parent_engines
        if compat is not None:
            want = set(compat) - DEAD_ENGINES
            if have != want:
                problems.append("%s: engine test %s != COMPAT_ENGINES %s" % (
                    where, sorted(have) if have is not None else None, sorted(want)))
        elif engines is not None:
            problems.append("%s: engine test on a panel without COMPAT_ENGINES" % where)
        elif have is not None:
            info.append("%s: no COMPAT_ENGINES, inherits the engine test %s" % (where, sorted(have)))
    elif not sid.startswith("SHARIT_PT_"):
        problems.append("%s: no panel type %s (SHARiT's own sections are SHARIT_PT_*)" % (where, sid))
    if engines is None:
        engines = parent_engines

    # data
    structs, cons = parent_structs, parent_cons
    if "data" in sec:
        root = re.split(r"[.\[]", sec["data"], maxsplit=1)[0]
        if root not in ROOTS and root not in GENERIC_ROOTS:
            problems.append("%s: data %r does not start with a root (resolve_data needs one)" % (where, sec["data"]))
            structs = []
        else:
            cons = keep_rooted(parent_cons)
            found = resolve(sec["data"], None, cons, where + " data")
            if found == ROOT_MARK:
                structs = GENERIC_ROOTS[root] if root in GENERIC_ROOTS else [ROOTS[root]]
            elif isinstance(found, list):
                target = pointee(found)
                if target is None:
                    problems.append("%s: data %s is not a pointer" % (where, sec["data"]))
                    structs = []
                else:
                    structs = [target]
            else:
                structs = []
    if sec.get("each"):
        found = resolve(sec["each"], structs, cons, where + " each")
        if isinstance(found, list):
            p = found[0][1]
            if p.type != 'COLLECTION':
                problems.append("%s: each %s is not a collection" % (where, sec["each"]))
                structs = []
            else:
                structs = [p.fixed_type]
                cons = keep_rooted(cons)
        else:
            structs = []
    # the section's own condition is evaluated on its data (the item for `each`)
    check_expr(sec.get("when"), structs, cons, where + " when")
    cons = combine(cons, constraints_of(sec.get("when")))
    check_expr(sec.get("header_active"), structs, cons, where + " header_active")
    check_expr(sec.get("header_enabled"), structs, cons, where + " header_enabled")
    if sec.get("header_prop"):
        check_bool(sec["header_prop"], structs, cons, where, "header_prop")
    if sec.get("header_operator"):
        check_operator(sec["header_operator"], None, where + " header_operator")
    for i, r in enumerate(sec.get("rows", [])):
        check_row(r, structs, cons, "%s row %d" % (where, i), narrow(structs, cons))
    blender_id = sid if cls is not None else parent_blender_id
    check_order(sec.get("children", []), blender_id or "", where + " children")
    for c in sec.get("children", []):
        check_section(c, structs, cons, blender_id, engines, where)


def blender_panels(ctx):
    out = []
    for name in dir(T):
        cls = getattr(T, name)
        if isinstance(cls, type) and issubclass(cls, T.Panel) and getattr(cls, "bl_space_type", "") == 'PROPERTIES' \
                and getattr(cls, "bl_region_type", "") == 'WINDOW' and getattr(cls, "bl_context", "") == ctx:
            out.append(cls)
    return out


def count(secs):
    return sum(1 + count(s.get("children", [])) for s in secs)


def count_rows(secs):
    return sum(len(s.get("rows", [])) + count_rows(s.get("children", [])) for s in secs)


for f in files:
    name = os.path.basename(f)
    n0 = len(problems)
    try:
        with open(f) as fh:
            doc = json.load(fh)
    except (OSError, json.JSONDecodeError) as ex:
        problems.append("%s: %s" % (name, ex))
        print("%s: unreadable" % name)
        continue
    for k in doc:
        if k not in ("root", "sections", "needs", "context"):  # needs: when the set is native ("": always)
            problems.append("%s: unknown top-level key %r" % (name, k))
    CATEGORIES.clear()

    def collect_categories(secs):
        for sec in secs:
            for r in sec.get("rows", []):
                if "categories" in r:
                    CATEGORIES[r["categories"]] = {seg.get("category") for seg in r.get("segments", [])}
            collect_categories(sec.get("children", []))

    collect_categories(doc.get("sections", []))
    root = doc.get("root", "object")
    if root not in ROOTS:
        problems.append("%s: unknown root %s" % (name, root))
    covered.clear()
    contexts.clear()
    check_order(doc.get("sections", []), None, name + " top")
    for sec in doc.get("sections", []):
        check_section(sec, [ROOTS.get(root, T.Object.bl_rna)], {}, None, None, name)
    modules = {getattr(T, c).__module__ for c in covered}
    for ctx in sorted(contexts):
        for cls in blender_panels(ctx):
            if cls.__name__ not in covered and cls.__module__ in modules:
                info.append("%s: not covered: %s (%s, under %r)" % (
                    name, cls.__name__, ctx, getattr(cls, "bl_parent_id", "") or "(top)"))
    secs = doc.get("sections", [])
    print("%s: %d sections, %d rows, %d problems" % (name, count(secs), count_rows(secs), len(problems) - n0))

print("problems: %d" % len(problems))
for p in problems:
    print("  ", p)
print("info: %d" % len(info))
seen = set()
for i in info:
    if i not in seen:
        seen.add(i)
        print("  ", i)

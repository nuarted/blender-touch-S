"""Checks every button row (`{"buttons": [...]}`) in SHARiT's built-in panel-set files against
Blender's RNA.

Run:
  Blender --background --factory-startup --python check_buttons3.py -- a.cc [b.cc ...]

For each `static const char *const k_<name> = R"JSON( ... )JSON";` set in the files:
- the raw JSON string must parse with json.loads;
- every button row's buttons (and the row itself) are checked: the operator exists, every
  operator property exists and an enum property's value is one of its items, and every condition
  (`when`, `active`, `enabled`, ...) resolves against the section's data struct, with enum
  literals checked.

The path resolver is check_strip_rna.py's (strip_drafts), loaded from its source without its
command-line run. A `space` root is SpaceView3D in the 3D View popover sets (`k_popover_*`) and
SpaceProperties elsewhere. Prints "N sets parsed, M bad JSON; B button rows, P paths, K bad" last.
"""

import json
import os
import re
import sys

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
RESOLVER = os.path.join(HERE, "..", "strip_drafts", "check_strip_rna.py")

# check_strip_rna.py's helpers (everything before its command-line run).
_src = open(RESOLVER).read()
_src = _src[:_src.index("files = sys.argv")]
R = {"__name__": "check_strip_rna_helpers"}
exec(compile(_src, RESOLVER, "exec"), R)

SET_RE = re.compile(r'static const char \*const (k_\w+) = R"JSON\((.*?)\)JSON";', re.S)


def op_rna(idname):
    mod, _, name = idname.partition(".")
    try:
        return getattr(getattr(bpy.ops, mod), name).get_rna_type()
    except (AttributeError, KeyError):
        return None


def check_op_prop_values(where, idname, props):
    """Enum values (and simple types) of an operator's properties."""
    rna = op_rna(idname)
    if rna is None:
        return  # (check_operator reports the missing operator)
    for k, v in (props or {}).items():
        p = rna.properties.get(k)
        if p is None:
            continue  # (check_operator reports it)
        if p.type == "ENUM":
            items = {it.identifier for it in p.enum_items}
            # Dynamic enums report no static items; accept those but say so.
            if not items:
                R["notes"].append(f"{where}: '{idname}.{k}' is a dynamic enum; '{v}' not checked")
                R["ok"]()
            elif p.is_enum_flag:
                vals = v if isinstance(v, list) else [v]
                if all(x in items for x in vals):
                    R["ok"]()
                else:
                    R["fail"](where, f"'{idname}.{k}' = {v!r} is not in {sorted(items)}")
            elif v in items:
                R["ok"]()
            else:
                R["fail"](where, f"'{idname}.{k}' = {v!r} is not in {sorted(items)}")
        elif p.type == "BOOLEAN":
            (R["ok"]() if isinstance(v, bool) else R["fail"](where, f"'{idname}.{k}' wants a bool"))
        elif p.type in {"INT", "FLOAT"}:
            ok = isinstance(v, (int, float)) and not isinstance(v, bool)
            (R["ok"]() if ok else R["fail"](where, f"'{idname}.{k}' wants a number"))
        elif p.type == "STRING":
            (R["ok"]() if isinstance(v, str) else R["fail"](where, f"'{idname}.{k}' wants a string"))
        else:
            R["ok"]()


button_rows = 0


def check_buttons_row(where, structs, row):
    global button_rows
    button_rows += 1
    buttons = row["buttons"]
    if not buttons:
        R["fail"](where, "button row without buttons")
    for key in R["COND_KEYS"]:
        if key in row:
            R["check_condition"](where, structs, row[key])
    if "columns" in row and (not isinstance(row["columns"], int) or row["columns"] < len(buttons)):
        R["fail"](where, f"columns {row['columns']!r} is less than its {len(buttons)} buttons")
    for j, b in enumerate(buttons):
        bw = f"{where} button {j}"
        if "operator" not in b:
            R["fail"](bw, "a button is not an operator row")
            continue
        R["check_operator"](bw, b["operator"], b.get("props"))
        check_op_prop_values(bw, b["operator"], b.get("props"))
        for key in R["COND_KEYS"]:
            if key in b:
                R["check_condition"](bw, structs, b[key])


def walk_rows(where, structs, rows):
    for i, row in enumerate(rows):
        if "buttons" in row:
            check_buttons_row(f"{where} row {i}", structs, row)


def section_structs(where, sec, parent_structs):
    """The section's data struct(s), as check_strip_rna.check_section finds them."""
    if "data" in sec and sec["data"].startswith("py:"):
        t = getattr(bpy.types, sec.get("data_type", ""), None)
        structs = [t.bl_rna] if t is not None else []
    elif "data" in sec:
        structs = R["resolve_data"](where, sec["data"])
    else:
        structs = parent_structs
    if sec.get("each"):
        props = R["resolve_prop_path"](where, structs, sec["each"], "each") or []
        structs = R["target_structs"](props)
    return structs


def has_buttons(sec):
    return any("buttons" in r for r in sec.get("rows", [])) or any(
        has_buttons(c) for c in sec.get("children", []))


def check_section(set_name, sec, parent_structs):
    if not has_buttons(sec):
        return
    where = f"{set_name}:{sec.get('id', '?')}"
    structs = section_structs(where, sec, parent_structs)
    walk_rows(where, structs, sec.get("rows", []))
    for child in sec.get("children", []):
        check_section(set_name, child, structs)


sets_parsed = 0
json_bad = []

files = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
for path in files:
    text = open(path).read()
    for name, raw in SET_RE.findall(text):
        try:
            desc = json.loads(raw)
        except json.JSONDecodeError as e:
            json_bad.append(f"{os.path.basename(path)}:{name}: {e}")
            continue
        sets_parsed += 1
        root = desc.get("root", "object")
        if root == "space" and name.startswith("k_popover_"):
            R["ROOTS"]["space"] = "SpaceView3D"
        else:
            R["ROOTS"]["space"] = "SpaceProperties"
        root_structs = R["candidates"](R["ROOTS"][root]) if root in R["ROOTS"] else []
        for sec in desc.get("sections", []):
            check_section(name, sec, root_structs)

for b in json_bad:
    print("BAD JSON", b)
for b in R["bad"]:
    print("BAD", b)
for n in R["notes"]:
    print("NOTE", n)
print(f"{sets_parsed} sets parsed, {len(json_bad)} bad JSON; {button_rows} button rows, "
      f"{R['total']} paths, {len(R['bad'])} bad")

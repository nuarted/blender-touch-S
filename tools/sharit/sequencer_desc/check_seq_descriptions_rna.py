# check_seq_descriptions_rna.py: every property path in the Sequencer's descriptions (descriptions/*.json) checked
# against Blender's own RNA types, headless on the Mac with the desktop Blender of the same version:
#   Blender -b --factory-startup --python check_seq_descriptions_rna.py -- <descriptions folder>
# A path is "root.a.b.c": root "space" is SpaceSequenceEditor, "workspace" WorkSpace, "scene" Scene; a section's
# "data" path roots its rows' "prop" paths; "when"/"active" names are reported only when they look like paths.
import bpy, json, os, sys, re
folder = sys.argv[sys.argv.index("--") + 1]
ROOTS = {"space": bpy.types.SpaceSequenceEditor, "main_space": bpy.types.SpaceSequenceEditor, "workspace": bpy.types.WorkSpace, "scene": bpy.types.Scene, "preferences": bpy.types.Preferences}
def subtypes(t):
    out = []
    for name in dir(bpy.types):
        c = getattr(bpy.types, name)
        try:
            b = c.bl_rna.base
        except AttributeError:
            continue
        while b is not None:
            if b.identifier == t.bl_rna.identifier:
                out.append(c); break
            b = b.base
    return out
def resolve(path, base):
    t = base
    parts = path.split(".")
    if parts[0] in ROOTS and base is None:
        t = ROOTS[parts[0]]; parts = parts[1:]
    elif parts[0] in ROOTS and parts[0] in ("workspace", "scene", "main_space", "preferences"):
        t = ROOTS[parts[0]]; parts = parts[1:]
    for p in parts:
        p = re.sub(r"\[\d+\]$", "", p)
        p = re.sub(r"\[[a-z_]+\]$", "", p)  # "layers[active_index]": the collection's item type
        prop = t.bl_rna.properties.get(p)
        if prop is None:
            # A refined struct (the active strip is a Strip, its movie and image kinds have more): any subtype.
            for sub in subtypes(t):
                prop = sub.bl_rna.properties.get(p)
                if prop is not None:
                    break
        if prop is None:
            return None, "no %s on %s or its subtypes" % (p, t.bl_rna.identifier)
        if prop.type == 'POINTER' or prop.type == 'COLLECTION':
            t = getattr(bpy.types, prop.fixed_type.identifier)
        else:
            return prop, ""
    return t, ""
bad = 0; n = 0
for f in sorted(os.listdir(folder)):
    if not f.endswith(".json"): continue
    d = json.load(open(os.path.join(folder, f)))
    root = ROOTS[d.get("root", "space")]
    def rows_of(sec):
        for r in sec.get("rows", []):
            yield r
            for s in r.get("segments", []): yield s
    for sec in d["sections"]:
        base = root
        if "header_prop" in sec:
            hp = sec["header_prop"]; n += 1
            t, why = resolve(hp, None) if hp.split(".")[0] in ROOTS else (resolve(sec["data"], None)[0] and resolve(hp, resolve(sec["data"], None)[0]))
            if t is None: print("FAIL %s %s header_prop %s: %s" % (f, sec.get("id"), hp, why)); bad += 1
        if "data" in sec:
            t, why = resolve(sec["data"], None)
            n += 1
            if t is None: print("FAIL %s %s data %s: %s" % (f, sec.get("id"), sec["data"], why)); bad += 1; continue
            base = t
        for r in rows_of(sec):
            for key in ("prop", "leading", "list", "id_picker"):
                if key not in r: continue
                p = r[key]
                start = None if p.split(".")[0] in ("workspace", "scene", "main_space", "preferences") or ("data" not in sec and p.split(".")[0] in ROOTS) else base
                t, why = resolve(p, start if "data" in sec else root if p.split(".")[0] not in ROOTS else None)
                n += 1
                if t is None: print("FAIL %s %s %s %s: %s" % (f, sec.get("id"), key, p, why)); bad += 1
            for w in r.get("with", []):
                t, why = resolve(w, base); n += 1
                if t is None: print("FAIL %s with %s: %s" % (f, w, why)); bad += 1
            if "menu" in r:
                n += 1
                if not hasattr(bpy.types, r["menu"]): print("FAIL %s menu %s" % (f, r["menu"])); bad += 1
            if "popover" in r:
                n += 1
                if not hasattr(bpy.types, r["popover"]): print("FAIL %s popover %s" % (f, r["popover"])); bad += 1
print("RNA CHECK: %d paths, %d bad" % (n, bad))

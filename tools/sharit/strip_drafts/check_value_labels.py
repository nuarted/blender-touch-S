"""check_value_labels.py: the Strip tab's value labels against Blender. Run in Blender:
`blender --background --factory-startup --python check_value_labels.py -- <drafts dir> <bl_ui dir>`.
For each `value_label` row in the drafts:
- its `from` (file:line) is a `label(` call in Blender's panel file, with its caption (or, for a
  label with none, its words) within the eight lines above, so a Blender update that moves or
  changes it is caught;
- its expression runs in Blender as the engine runs it, `C` (a stand-in with `sequencer_scene`:
  background Blender has no window), `D` (a strip of each
  kind it applies to) and `smpte_from_frame`, giving a string, or None where the row hides.
Prints one line per label and "N value labels, M bad"."""
import json, os, sys, wave

import bpy

args = sys.argv[sys.argv.index("--") + 1:]
drafts, bl_ui = args[0], args[1]


def rows_of(sections):
    for s in sections:
        for r in s.get("rows", []):
            yield r
        yield from rows_of(s.get("children", []))


labels = []
for name in ("properties_strip.json", "properties_strip_modifier.json"):
    labels += [r for r in rows_of(json.load(open(os.path.join(drafts, name)))["sections"]) if "value_label" in r]

# Strips of each kind (a throwaway scene; files under the temp folder).
tmp = bpy.app.tempdir or "/tmp"
wav = os.path.join(tmp, "sht_value_labels.wav")
with wave.open(wav, "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(22050)
    w.writeframes(bytes(4410))
png = os.path.join(tmp, "sht_value_labels.png")
img = bpy.data.images.new("sht", 64, 32)
img.filepath_raw = png
img.file_format = 'PNG'
img.save()
scene = bpy.data.scenes.new("SHT value labels")
other = bpy.data.scenes.new("SHT other")
other.frame_start, other.frame_end = 5, 24
import types
C = types.SimpleNamespace(sequencer_scene=scene)  # (background Blender has no window: C stands in)
ed = scene.sequence_editor_create()
strips = {
    "SOUND": ed.strips.new_sound("snd", wav, 1, 1),
    "IMAGE": ed.strips.new_image("img", png, 2, 1),
    "SCENE": ed.strips.new_scene("scn", other, 3, 1),
    "COLOR": ed.strips.new_effect("col", 'COLOR', 4, 1, length=10),
}
mask = bpy.data.masks.new("sht mask")
mask.frame_start, mask.frame_end = 2, 11
strips["MASK"] = ed.strips.new_mask("msk", mask, 5, 1)
clip = bpy.data.movieclips.load(png)
strips["MOVIECLIP"] = ed.strips.new_clip("clp", clip, 6, 1)
scene.frame_current = 3
expect = {"Sample Rate": "22050 Hz", "Channels": "Mono", "Resolution": "64x32",
          "Scene Frame Range": "5-24 (20)", "Playhead Offset": "00:00:00:02  2"}

bad = 0
lines_cache = {}
for row in labels:
    caption, expr, src = row["text"], row["value_label"], row.get("from", "")
    problems = []
    file, _, line = src.partition(":")
    path = os.path.join(bl_ui, file)
    if not file or not line.isdigit() or not os.path.exists(path):
        problems.append("no from (file:line)")
    else:
        text = lines_cache.setdefault(path, open(path, encoding="utf-8").read().split("\n"))
        n = int(line)
        here = text[n - 1] if 0 < n <= len(text) else ""
        near = "\n".join(text[max(0, n - 9):n + 1])
        if "label(" not in here and not (n > 1 and "label(" in text[n - 2]):
            problems.append("line %d is not a label: %r" % (n, here.strip()[:60]))
        if caption.lower() not in near.lower():
            problems.append("caption %r not within the lines above %d" % (caption, n))
    results = []
    for kind, strip in strips.items():
        if kind == "COLOR" and caption not in ("Playhead Offset",):
            continue
        full = "(lambda C, D, smpte_from_frame: (%s))(C, D, bpy.utils.smpte_from_frame)" % expr
        try:
            value = eval(full, {"bpy": bpy, "C": C, "D": strip})
        except Exception as e:
            value = e
        results.append((kind, value))
    ok_results = [(k, v) for k, v in results if v is None or isinstance(v, str)]
    if not ok_results:
        problems.append("runs on no strip: " + "; ".join("%s: %r" % (k, v) for k, v in results)[:200])
    if caption in expect and not any(v == expect[caption] for k, v in ok_results):
        problems.append("expected %r, got %s" % (expect[caption], [v for k, v in ok_results]))
    bad += 1 if problems else 0
    print("%-22s %-26s %s" % (caption, src, "ok " + ", ".join("%s=%r" % kv for kv in ok_results)[:120]
                                if not problems else "BAD " + "; ".join(problems)))

# Sections whose data Blender's own Python finds (`py:`): the engine's wrapper (as
# sharit_panel_bind.cc runs it) on an Image strip, its answer resolved back to a struct of the
# section's `data_type`.
WRAP = ("(lambda name: (lambda r: '' if r is None else ((lambda o, c, i: name(o, o.path_from_id() + "
        "'.%s[%d]' % (c, i)))(*r) if isinstance(r, tuple) else name(r, '' if r == r.id_data else "
        "r.path_from_id()))))("
        "lambda o, p: '%s\x1f%s\x1f%s' % (o.id_data.bl_rna.identifier, o.id_data.name, p))("
        "(lambda C, smpte_from_frame: (EXPR))(C, bpy.utils.smpte_from_frame))")


def sections_of(sections):
    for s in sections:
        yield s
        yield from sections_of(s.get("children", []))


py_sections = []
for name in ("properties_strip.json", "properties_strip_modifier.json"):
    py_sections += [s for s in sections_of(json.load(open(os.path.join(drafts, name)))["sections"])
                    if str(s.get("data", "")).startswith("py:")]
for sec in py_sections:
    problems = []
    src = sec.get("from", "")
    file, _, line = src.partition(":")
    path = os.path.join(bl_ui, file)
    if not os.path.exists(path) or not line.isdigit():
        problems.append("no from (file:line)")
    elif "strip_elem_from_frame" not in open(path, encoding="utf-8").read().split("\n")[int(line) - 1]:
        problems.append("line %s is not the lifted call" % line)
    C.active_strip = strips["IMAGE"]
    try:
        answer = eval(WRAP.replace("EXPR", sec["data"][3:]), {"bpy": bpy, "C": C})
        kind, idname, rest = answer.split("\x1f")
        owner = getattr(bpy.data, {"Scene": "scenes"}[kind])[idname]
        found = owner.path_resolve(rest)
        if found.bl_rna.identifier != sec.get("data_type"):
            problems.append("gives a %s, not %s" % (found.bl_rna.identifier, sec.get("data_type")))
        shown = "%s -> %s (%s)" % (answer.replace("\x1f", " | "), found.bl_rna.identifier,
                                  getattr(found, "filename", ""))
    except Exception as e:
        problems.append("fails: %r" % e)
        shown = ""
    C.active_strip = strips["SOUND"]
    try:
        none = eval(WRAP.replace("EXPR", sec["data"][3:]), {"bpy": bpy, "C": C})
        if none != "":
            problems.append("a Sound strip gives %r, not no data" % none)
    except Exception as e:
        problems.append("a Sound strip fails: %r" % e)
    bad += 1 if problems else 0
    print("%-22s %-26s %s" % (sec["id"][:22], src, "BAD " + "; ".join(problems) if problems else "ok " + shown))
print("%d value labels and %d py: sections, %d bad" % (len(labels), len(py_sections), bad))
os.remove(wav)
os.remove(png)

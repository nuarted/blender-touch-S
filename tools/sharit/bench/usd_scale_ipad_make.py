# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Writes the iPad timing script for USD at production scale (SHARiT_USD_PLAN.md, U6 step 3).

    python3 usd_scale_ipad_make.py <out.py>

The script it writes is for the app's script runner (copy it into the app's `Documents/run/` on
the iPad; the runner runs it with `bpy` and leaves its log beside it). It is made from the bench
test's own scenes and memory reader (`tests/test_usd_scale.py`), so both measure the same thing.
For each scene it makes the file with Pixar's API (once, under `Documents/usd_scale/`), empties
the scene, imports it with the importer's defaults, and records the import's time, the memory
iPadOS counts (`phys_footprint`, and the process peak) before and after, and what came in. The
results go to `Documents/usd_scale_ipad.json`, one entry per scene, with the device and the time.

On the iPad the app starts small, so the process peak after each import is that import's high
point at most (the scenes run from the smallest, so a later peak is the larger one's). One run
per launch: quit the app before running it again.
"""

import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "tests"))
import test_usd_scale as scale  # noqa: E402

# Smallest first, so a later scene's process peak is its own.
ORDER = ["point_instances_10k", "payloads_100", "mesh_2m_triangles", "materials_1k",
         "scene_instances_10k"]

HEAD = '''# -=S=- USD at production scale on the iPad (made by usd_scale_ipad_make.py; do not edit).
import bpy, json, os, platform, time
_docs = os.path.expanduser("~/Documents")
_folder = os.path.join(_docs, "usd_scale")
os.makedirs(_folder, exist_ok=True)
_out = os.path.join(_docs, "usd_scale_ipad.json")
_results = {"_device": platform.machine(), "_when": time.strftime("%Y-%m-%d %H:%M:%S")}
'''

SCENE = '''
# ---- {name}
path = os.path.join(_folder, "{name}.usdc")
if not os.path.exists(path):
{body}
bpy.ops.wm.read_homefile(use_empty=True)
_before = _memory()
_t = time.perf_counter()
# (A script runner has no window in its context; the importer needs one.)
with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):
    _r = bpy.ops.wm.usd_import(filepath=path)
_seconds = time.perf_counter() - _t
_after = _memory()
_results["{name}"] = {{
    "op": sorted(_r), "seconds": round(_seconds, 3),
    "footprint_grew_mb": round((_after["footprint"] - _before["footprint"]) / 2**20, 1),
    "footprint_after_mb": round(_after["footprint"] / 2**20, 1),
    "peak_mb": round(_after["peak"] / 2**20, 1),
    "objects": len(bpy.data.objects), "meshes": len(bpy.data.meshes),
    "materials": len(bpy.data.materials),
    "polygons": sum(len(m.polygons) for m in bpy.data.meshes)}}
with open(_out, "w") as _f:
    json.dump(_results, _f, indent=1, sort_keys=True)
print("{name}:", _results["{name}"])
'''


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    text = HEAD + scale.MEMORY
    for name in ORDER:
        body = "\n".join("    " + line for line in scale.SCENES[name].strip("\n").split("\n"))
        text += SCENE.format(name=name, body=body)
    text += '\nbpy.ops.wm.read_homefile(use_empty=True)\nprint("done:", _out)\n'
    with open(sys.argv[1], "w") as f:
        f.write(text)
    print("wrote", sys.argv[1])
    return 0


if __name__ == "__main__":
    sys.exit(main())

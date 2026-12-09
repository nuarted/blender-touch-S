# SPDX-FileCopyrightText: 2026 SHARiT
# SPDX-License-Identifier: GPL-2.0-or-later
"""Writes the gallery's asset catalog from Blender's icon SVGs (template images, vector kept).

Usage: python3 -I make_assets.py <icons_svg dir> <output .xcassets dir> <source dir>...

Only icons named in the given source folders (string literals such as @"MESH_CUBE") are included:
the full set of 799 takes actool many minutes. Inside Blender the icons come from Blender itself.
"""
import json
import os
import re
import sys

src, out = sys.argv[1], sys.argv[2]
wanted = set()
for folder in sys.argv[3:]:
    for root, _dirs, files in os.walk(folder):
        for fn in files:
            if fn.endswith(('.m', '.mm', '.h')):
                text = open(os.path.join(root, fn), encoding='utf-8', errors='replace').read()
                wanted.update(m.lower() for m in re.findall(r'"([A-Z][A-Z0-9_]{1,40})"', text))
import shutil
shutil.rmtree(out, ignore_errors=True)
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, 'Contents.json'), 'w') as f:
    json.dump({'info': {'author': 'xcode', 'version': 1}}, f)
n = 0
for name in sorted(os.listdir(src)):
    if not name.endswith('.svg'):
        continue
    stem = name[:-4]
    if stem not in wanted:
        continue
    d = os.path.join(out, stem + '.imageset')
    os.makedirs(d, exist_ok=True)
    svg = open(os.path.join(src, name), encoding='utf-8').read()
    # Drop Inkscape's editor-only elements; actool only needs the drawing.
    svg = re.sub(r'<sodipodi:namedview.*?</sodipodi:namedview>', '', svg, flags=re.S)
    svg = re.sub(r'<sodipodi:namedview[^>]*/>', '', svg)
    open(os.path.join(d, name), 'w', encoding='utf-8').write(svg)
    with open(os.path.join(d, 'Contents.json'), 'w') as f:
        json.dump({
            'images': [{'filename': name, 'idiom': 'universal'}],
            'info': {'author': 'xcode', 'version': 1},
            'properties': {'preserves-vector-representation': True,
                           'template-rendering-intent': 'template'},
        }, f)
    n += 1
print('icons:', n)

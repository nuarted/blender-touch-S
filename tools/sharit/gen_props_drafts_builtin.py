"""gen_props_drafts_builtin.py <drafts dir> <out .cc> : the Texture tab and the Freestyle panels
(`props_drafts/`) as SHARiT's built-in sets: `properties_texture`, and Freestyle's sections for the
Render, View Layer and Material tabs (`freestyle_sections(tab)`, appended to those tabs' sets by
`panel_set_builtin`)."""
import json, os, sys

drafts, out = sys.argv[1], sys.argv[2]
tex = json.load(open(os.path.join(drafts, 'properties_texture.json')))
fs = json.load(open(os.path.join(drafts, 'properties_freestyle.json')))
tabs = {'render': [], 'view_layer': [], 'material': []}
for s in fs['sections']:
    tab = 'render' if s['id'].startswith('RENDER_') else 'material' if s['id'].startswith('MATERIAL_') else 'view_layer'
    tabs[tab].append(s)


def raw(text):
    assert ')JSON"' not in text
    return 'R"JSON(\n' + text + '\n)JSON"'


lines = ['/* SPDX-FileCopyrightText: 2026 SHARiT\n *\n * SPDX-License-Identifier: GPL-2.0-or-later */\n',
         '/** \\file\n * \\ingroup edsharit\n *\n * The Texture tab and the Freestyle panels (Render, View Layer and Material tabs), generated\n'
         ' * from `tools/sharit/props_drafts` by `tools/sharit/gen_props_drafts_builtin.py`: edit the\n'
         ' * drafts\' generators, not this file.\n */\n',
         '#include "sharit_panel_desc.hh"\n', 'namespace blender::ed::sharit {\n']
lines.append('static const char *const k_properties_texture = %s;\n' % raw(json.dumps(tex, indent=1)))
for tab, secs in tabs.items():
    body = ',\n'.join(json.dumps(s, indent=1) for s in secs)
    json.loads('[' + body + ']')
    lines.append('static const char *const k_freestyle_%s = %s;\n' % (tab, raw(body)))
img = json.load(open(os.path.join(drafts, '..', 'image_drafts', 'tooltab_image_editor.json')))
lines.append('/** The Image Editor\'s sidebar (Image, View and Mask tabs) for the dock\'s Tool tab while an\n * Image Editor is the main editor: from `tools/sharit/image_drafts`. */')
lines.append('static const char *const k_tooltab_image_editor = %s;\n' % raw(json.dumps(img, indent=1)))
clip = json.load(open(os.path.join(drafts, '..', 'clip_drafts', 'tooltab_clip_editor.json')))
lines.append('/** The Movie Clip editor\'s tool and sidebar panels (Track, Solve, Stabilization, Footage, View;\n * Mask) for the dock\'s Tool tab while a Movie Clip editor is the main editor: from\n * `tools/sharit/clip_drafts`. */')
lines.append('static const char *const k_tooltab_clip_editor = %s;\n' % raw(json.dumps(clip, indent=1)))
lines.append('StringRef props_drafts_set_builtin(StringRef name)\n{\n  if (name == "properties_texture") {\n    return k_properties_texture;\n  }\n  if (name == "tooltab_image_editor") {\n    return k_tooltab_image_editor;\n  }\n  if (name == "tooltab_clip_editor") {\n    return k_tooltab_clip_editor;\n  }\n  return "";\n}\n')
lines.append('StringRef freestyle_sections(StringRef tab)\n{')
for tab in tabs:
    lines.append('  if (tab == "%s") {\n    return k_freestyle_%s;\n  }' % (tab, tab))
lines.append('  return "";\n}\n')
lines.append('}  // namespace blender::ed::sharit\n')
open(out, 'w').write('\n'.join(lines))
print('wrote', out, {k: len(v) for k, v in tabs.items()})

"""gen_tooltab2_builtin.py <drafts dir> <out .cc> : the Tool tab of the modes the first tool
drafts don't cover (`tool_drafts2/properties_tool_*.json`: the edit modes of legacy curves,
surfaces, text, metaballs, lattices and point clouds, Particle Edit, and Sculpt and the mesh paint
modes while the active tool uses no brushes) as SHARiT's built-in sets: one raw string per file
and `tooltab2_set_builtin(name)`. Each file must parse; written as it is."""
import json, os, sys
drafts, out = sys.argv[1], sys.argv[2]
names = sorted(f[:-5] for f in os.listdir(drafts) if f.startswith('properties_tool_') and f.endswith('.json'))
def raw(text):
    assert ')JSON"' not in text
    return 'R"JSON(\n' + text.rstrip('\n') + '\n)JSON"'
lines = ['/* SPDX-FileCopyrightText: 2026 SHARiT\n *\n * SPDX-License-Identifier: GPL-2.0-or-later */\n',
         '/** \\file\n * \\ingroup edsharit\n *\n * The Tool tab of the edit modes of legacy curves, surfaces, text, metaballs, lattices and point\n'
         ' * clouds, Particle Edit, and Sculpt and the mesh paint modes with a tool that uses no brushes\n'
         ' * (Blender 5.3), generated from `tools/sharit/tool_drafts2` by `tools/sharit/gen_tooltab2_builtin.py`:\n'
         ' * edit the drafts\' generator, not this file.\n */\n',
         '#include "sharit_panel_desc.hh"\n', 'namespace blender::ed::sharit {\n']
for n in names:
    text = open(os.path.join(drafts, n + '.json')).read()
    json.loads(text)
    lines.append('static const char *const k_%s = %s;\n' % (n, raw(text)))
body = '\n'.join('  if (name == "%s") {\n    return k_%s;\n  }' % (n, n) for n in names)
lines.append('StringRef tooltab2_set_builtin(StringRef name)\n{\n' + body + '\n  return "";\n}\n')
lines.append('}  // namespace blender::ed::sharit\n')
open(out, 'w').write('\n'.join(lines))
print('wrote', out, names)

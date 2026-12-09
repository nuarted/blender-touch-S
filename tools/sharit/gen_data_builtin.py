"""gen_data_builtin.py <drafts dir> <out .cc> : the Data tab of the object types Blender's other
data panels cover (`data_drafts/properties_data_*.json`: empty, lattice, speaker, light probe,
hair curves, point cloud, volume, metaball) as SHARiT's built-in sets: one raw string per file and
`data_set_builtin(name)`. Each file must parse; written as it is."""
import json, os, sys
drafts, out = sys.argv[1], sys.argv[2]
names = ['properties_data_empty', 'properties_data_lattice', 'properties_data_speaker',
         'properties_data_lightprobe', 'properties_data_curves', 'properties_data_pointcloud',
         'properties_data_volume', 'properties_data_metaball']
names = [n for n in names if os.path.exists(os.path.join(drafts, n + '.json'))]
def raw(text):
    assert ')JSON"' not in text
    return 'R"JSON(\n' + text.rstrip('\n') + '\n)JSON"'
lines = ['/* SPDX-FileCopyrightText: 2026 SHARiT\n *\n * SPDX-License-Identifier: GPL-2.0-or-later */\n',
         '/** \\file\n * \\ingroup edsharit\n *\n * The Data tab of empties, lattices, speakers, light probes, hair curves, point clouds, volumes\n'
         ' * and metaballs (`properties_data_*.py`, Blender 5.3), generated from `tools/sharit/data_drafts`\n'
         ' * by `tools/sharit/gen_data_builtin.py`: edit the drafts, not this file.\n */\n',
         '#include "sharit_panel_desc.hh"\n', 'namespace blender::ed::sharit {\n']
for n in names:
    text = open(os.path.join(drafts, n + '.json')).read()
    json.loads(text)
    lines.append('static const char *const k_%s = %s;\n' % (n, raw(text)))
body = '\n'.join('  if (name == "%s") {\n    return k_%s;\n  }' % (n, n) for n in names)
lines.append('StringRef data_set_builtin(StringRef name)\n{\n' + body + '\n  return "";\n}\n')
lines.append('}  // namespace blender::ed::sharit\n')
open(out, 'w').write('\n'.join(lines))
print('wrote', out, names)

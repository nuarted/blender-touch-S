"""gen_strip_builtin.py <drafts dir> <out .cc> : the Strip and Strip Modifiers Properties tabs
(`strip_drafts/properties_strip.json`, `properties_strip_modifier.json`) as SHARiT's built-in sets:
one raw string per file and `strip_set_builtin(name)`. Each file must parse; written as it is."""
import json, os, sys
drafts, out = sys.argv[1], sys.argv[2]
names = ['properties_strip', 'properties_strip_modifier']
def raw(text):
    assert ')JSON"' not in text
    return 'R"JSON(\n' + text.rstrip('\n') + '\n)JSON"'
lines = ['/* SPDX-FileCopyrightText: 2026 SHARiT\n *\n * SPDX-License-Identifier: GPL-2.0-or-later */\n',
         '/** \\file\n * \\ingroup edsharit\n *\n * The Video Sequencer\'s Strip and Strip Modifiers Properties tabs (`properties_strip.py`,\n'
         ' * `properties_strip_modifier.py` and the strip modifiers\' C panels, Blender 5.3), generated from\n'
         ' * `tools/sharit/strip_drafts` by `tools/sharit/gen_strip_builtin.py`: edit the drafts, not this\n'
         ' * file.\n */\n',
         '#include "sharit_panel_desc.hh"\n', 'namespace blender::ed::sharit {\n']
for n in names:
    text = open(os.path.join(drafts, n + '.json')).read()
    json.loads(text)
    lines.append('static const char *const k_%s = %s;\n' % (n, raw(text)))
body = '\n'.join('  if (name == "%s") {\n    return k_%s;\n  }' % (n, n) for n in names)
lines.append('StringRef strip_set_builtin(StringRef name)\n{\n' + body + '\n  return "";\n}\n')
lines.append('}  // namespace blender::ed::sharit\n')
open(out, 'w').write('\n'.join(lines))
print('wrote', out, names)

"""gen_tooltab_builtin.py <drafts dir> <out .cc> : the Tool tab descriptions of the other modes
(`tool_drafts/properties_tool_*.json`) as SHARiT's built-in panel sets: one raw string per file
and `tooltab_set_builtin(name)`. Each file must parse; the JSON is written back compact per
section (one line per row) so the C++ stays readable and diffs stay small."""
import json, os, sys

drafts, out = sys.argv[1], sys.argv[2]
files = sorted(f for f in os.listdir(drafts) if f.startswith('properties_tool_') and f.endswith('.json'))
if not files:
    sys.exit('no drafts in ' + drafts)


def dump_section(sec, indent):
    pad = ' ' * indent
    head = {k: v for k, v in sec.items() if k not in ('rows', 'children')}
    lines = [pad + '{', pad + '  ' + json.dumps(head)[1:-1] + ',']
    rows = sec.get('rows', [])
    lines.append(pad + '  "rows": [')
    for i, r in enumerate(rows):
        lines.append(pad + '    ' + json.dumps(r) + (',' if i + 1 < len(rows) else ''))
    lines.append(pad + '  ]' + (',' if sec.get('children') else ''))
    if sec.get('children'):
        lines.append(pad + '  "children": [')
        kids = sec['children']
        for i, c in enumerate(kids):
            block = dump_section(c, indent + 4)
            if i + 1 < len(kids):
                block[-1] += ','
            lines += block
        lines.append(pad + '  ]')
    lines.append(pad + '}')
    return lines


parts = ['/* SPDX-FileCopyrightText: 2026 SHARiT\n *\n * SPDX-License-Identifier: GPL-2.0-or-later */\n',
         '/** \\file\n * \\ingroup edsharit\n *\n'
         ' * The Tool tab in the modes without one of their own so far (Object, Edit, Pose, Curves,\n'
         ' * Grease Pencil): Blender\'s 3D View sidebar panels of category "Tool" for the mode, the\n'
         ' * active tool\'s settings by `tool` (its stored operator and gizmo properties through the\n'
         ' * `tool_op:` / `tool_gizmo:` roots). Generated from `tools/sharit/tool_drafts` by\n'
         ' * `tools/sharit/gen_tooltab_builtin.py`; edit the drafts, not this file.\n */\n',
         '#include "sharit_panel_desc.hh"\n', 'namespace blender::ed::sharit {\n']
names = []
for f in files:
    name = f[:-5]
    d = json.load(open(os.path.join(drafts, f)))
    # The Tool tab needs no object (Object Mode with none active still has tools and Options).
    needs = d.get('needs', '' if name == 'properties_tool_object' else None)
    body = ['{', '  "root": %s,' % json.dumps(d.get('root', 'object'))] + \
           (['  "needs": %s,' % json.dumps(needs)] if needs is not None else []) + ['  "sections": [']
    secs = d['sections']
    for i, s in enumerate(secs):
        block = dump_section(s, 4)
        if i + 1 < len(secs):
            block[-1] += ','
        body += block
    body += ['  ]', '}']
    text = '\n'.join(body)
    json.loads(text)  # Still JSON.
    assert ')JSON"' not in text
    var = 'k_' + name
    parts.append('static const char *const %s = R"JSON(\n%s\n)JSON";\n' % (var, text))
    names.append((name, var))
parts.append('StringRef tooltab_set_builtin(StringRef name)\n{')
for name, var in names:
    parts.append('  if (name == "%s") {\n    return %s;\n  }' % (name, var))
parts.append('  return "";\n}\n')
parts.append('}  // namespace blender::ed::sharit\n')
open(out, 'w').write('\n'.join(parts))
print('wrote %s: %s' % (out, ', '.join(n for n, _ in names)))

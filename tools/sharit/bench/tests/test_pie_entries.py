# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Every entry of the three pies as they ship: Sculpt Mode's, Edit Mesh's (the modeling pie) and
Grease Pencil's Draw Mode's (12-09; the master's icon key found pictures that a word of another
entry gave, and a tool named by a name Blender does not have).

Read from the app as it runs, in each mode: the pie's palettes as the pie store holds them (each
entry's kind and, for a tool, the idname a pick sets) and the pie's state as the pie draws it
(each entry's label and picture). Checked against Blender in the same mode:
(a) every tool entry names a tool Blender's toolbar has in that mode, and every operator entry an
    operator Blender has;
(b) no entry falls back to the plain circle (a tool with no word of the table) but the Grease
    Pencil's Circle, whose picture it is;
(c) the pictures the key found wrong: the longest word of the table wins, so "clay strips" beats
    "rip", "draw sharp" beats "sharp", "box mask" beats "mask"; the Mask brush is the app's own
    mask (`app:mask`, `sharit_mask.svg`), the four mask tools their shapes."""

import json
import time

import sculpt_steps as s
import test_view_lock as vl

# The pictures (c), by entry label.
NAMED = {
    "Clay Strips": "line.3.horizontal",
    "Draw Sharp": "pencil.tip.crop.circle",
    "Crease Sharp": "chevron.down",
    "Sharpen": "chevron.up",
    "Relax Slide": "wind",
    "Relax Pinch": "wind",
    "Mask": "app:mask",
    "Box Mask": "rectangle.dashed",
    "Lasso Mask": "lasso",
    "Polyline Mask": "point.3.connected.trianglepath.dotted",
    "Line Mask": "line.diagonal",
}

_READ = r"""
_ui = _msg(_objc.objc_getClass(b'GHOSTNativeUI'), b'shared')
def _json(o):
    if not o:
        return None
    d = _msg(_objc.objc_getClass(b'NSJSONSerialization'), b'dataWithJSONObject:options:error:',
             o, 0, None, argtypes=(ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p))
    if not d:
        return None
    n = _msg(d, b'length', restype=ctypes.c_ulong)
    return json.loads(ctypes.string_at(_msg(d, b'bytes'), n).decode())
import json
_store = _msg(_ui, b'pieStore')
result = None if not _store else {'palettes': _json(_msg(_store, b'palettes')),
                                  'state': _json(_msg(_ui, b'pieState'))}
"""

TOOLS = ("_ctx = bpy.context.copy()\n"
         "from bl_ui.space_toolsystem_common import ToolSelectPanelHelper as _H\n"
         "from bl_ui.space_toolsystem_toolbar import VIEW3D_PT_tools_active as _T\n"
         "_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),\n"
         "         key=lambda a: a.width * a.height)\n"
         "with bpy.context.temp_override(area=_a, region=[r for r in _a.regions if r.type == 'WINDOW'][0]):\n"
         "    result = sorted({t.idname for t in _H._tools_flatten(_T.tools_from_context(bpy.context))\n"
         "                     if t is not None and hasattr(t, 'idname')})\n")

OPS = ("import bpy\n"
       "def _has(n):\n"
       "    m, _, f = n.partition('.')\n"
       "    try:\n"
       "        return getattr(getattr(bpy.ops, m), f).idname() is not None\n"
       "    except Exception:\n"
       "        return False\n"
       "result = [n for n in %r if not _has(n)]\n")


def _pie(b, first_palette):
    """The pie of the mode the app is in: (store palettes, drawn state), once the app's state
    has the pie whose first palette is `first_palette`."""
    got = {}

    def ready():
        r = b.py(b._OBJC + _READ)
        if r and r["palettes"] and r["state"] and r["palettes"][0].get("name") == first_palette:
            got.update(r)
            return True
        return False
    b.wait_until(ready, timeout=15.0, what="the %s pie in the app" % first_palette)
    return got["palettes"], got["state"]


def _check(b, what, palettes, state, faults):
    tools = set(b.py(TOOLS))
    ops = []
    for palette in palettes:
        for slot in palette["slots"]:
            for entry in slot:
                if entry.get("kind") == "tool" and entry.get("idname") not in tools:
                    faults.append("%s: %r names %r, not a tool of Blender's here" % (
                        what, entry.get("name"), entry.get("idname")))
                if entry.get("kind") == "op":
                    ops.append(entry.get("idname"))
    for missing in b.py(OPS % sorted(set(ops))):
        faults.append("%s: no operator %r" % (what, missing))
    for palette in state["palettes"]:
        for slot in palette["slots"]:
            for entry in slot:
                label, symbol = entry["label"], entry["symbol"]
                if symbol == "circle" and label != "Circle":
                    faults.append("%s / %s: %r has the plain circle" % (what, palette["name"], label))
                if label in NAMED and symbol != NAMED[label]:
                    faults.append("%s / %s: %r shows %r, not %r" % (
                        what, palette["name"], label, symbol, NAMED[label]))


def test_every_entry_of_the_three_pies_is_a_real_tool_with_its_own_picture(b):
    faults = []
    b.reset()
    s.ball(b)
    s.sculpt_mode(b)
    palettes, state = _pie(b, "Sculpt")
    _check(b, "Sculpt pie", palettes, state, faults)
    b.py("bpy.ops.object.mode_set(mode='EDIT')\nresult = 1\n")
    palettes, state = _pie(b, "Vertex")
    _check(b, "Modeling pie", palettes, state, faults)
    b.reset()
    vl._new(b, "2D_Animation")
    palettes, state = _pie(b, "Draw")
    _check(b, "Grease Pencil Draw pie", palettes, state, faults)
    vl._general(b)
    assert not faults, " | ".join(faults)

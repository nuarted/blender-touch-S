# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Blender's own check of its key maps, run in the app: `tests/python/bl_keymap_validate.py`.
For every key-map preset (Blender's in each of its configurations, Blender 2.7x, Industry
Compatible) it exports the key map, imports it again and compares, and it looks for identical
items. So an item whose arguments make no sense (Blender's docstring: "'repeat' for non keyboard
events"), an unknown key or a duplicate fails here as it fails in Blender's own test suite.

The check switches key configurations and turns add-ons off (its `disable_all`); the test puts the
active key configuration, its preferences and the add-ons back afterwards, whatever happened.

It runs on a newly started app, as Blender runs it on a fresh `--factory-startup`: Blender makes
some key maps only when their editor first opens. "Asset Browser Main" comes, empty, the first
time a File Browser's main region opens (`file_main_region_init`, `space_file.cc`), with the
pose_library add-on's item in the user key configuration. It is in no preset's data, but
the export (`all=True`) writes it, so after any earlier test had opened a File Browser
the check found the re-imported list one key map longer (12-04: failing after long sets, never
alone). That map is Blender's, not SHARiT's.
"""

import os

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.normpath(os.path.join(HERE, "..", "..", "..", "..", "tests", "python",
                                       "bl_keymap_validate.py"))

RUN = (
    "import io, contextlib, addon_utils\n"
    "_wm = bpy.context.window_manager\n"
    "_active = _wm.keyconfigs.active.name\n"
    "_prefs = _wm.keyconfigs.active.preferences\n"
    "_values = {p.identifier: getattr(_prefs, p.identifier) for p in _prefs.bl_rna.properties\n"
    "           if p.identifier != 'rna_type' and not p.is_readonly} if _prefs else {}\n"
    "_addons = [a.module for a in bpy.context.preferences.addons]\n"
    "_ns = {'__name__': 'bl_keymap_validate', 'bpy': bpy}\n"
    "_out = io.StringIO()\n"
    "_code = 0\n"
    "try:\n"
    "    exec(compile(%r, 'bl_keymap_validate', 'exec'), _ns)\n"
    "    with contextlib.redirect_stdout(_out):\n"
    "        try:\n"
    "            _ns['main']()\n"
    "        except SystemExit as _e:\n"
    "            _code = _e.code or 0\n"
    "finally:\n"
    "    _path = bpy.utils.preset_find(_active, 'keyconfig')\n"
    "    if _path:\n"
    "        bpy.ops.preferences.keyconfig_activate(filepath=_path)\n"
    "    _prefs = _wm.keyconfigs.active.preferences\n"
    "    for _k, _v in _values.items():\n"
    "        try:\n"
    "            setattr(_prefs, _k, _v)\n"
    "        except Exception:\n"
    "            pass\n"
    "    for _m in _addons:\n"
    "        if _m not in bpy.context.preferences.addons:\n"
    "            addon_utils.enable(_m, default_set=True)\n"
    "result = [_code, _out.getvalue()[-4000:], [_active, _wm.keyconfigs.active.name],\n"
    "          sorted(a.module for a in bpy.context.preferences.addons) == sorted(_addons)]")


def test_blenders_keymap_check_passes(b):
    """Every preset exports and imports again unchanged, with no identical items
    (`bl_keymap_validate.py`'s `main`, Blender's own, unchanged)."""
    with open(SCRIPT) as f:
        source = f.read()
    b.quit()
    b.launch()
    code, text, active, addons_back = b.py(RUN % source, timeout=600.0)
    assert active[0] == active[1], "the key configuration was %s, now %s" % tuple(active)
    assert addons_back, "the add-ons were not all turned on again"
    failed = [line for line in text.splitlines() if "FAILED" in line or "inconsistency" in line
              or "duplicate" in line.lower()]
    assert code == 0 and not failed, "Blender's keymap check failed:\n%s" % "\n".join(
        line[:300] for line in failed[:8])

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A recent file recorded under an earlier install of the app is found under this one.

iOS gives the app's data container a new path when the app is installed again
(`.../Containers/Data/Application/<UUID>/`), and Blender keeps its recent files as absolute paths
(`wm_history_file_read`, `wm_files.cc`: `BLENDER_HISTORY_FILE` in the user config folder). Seen
on the user's iPad 12-05: the welcome sheet listed "Untitled · File not found" after an install
over earlier builds.

The bench copies are iPad apps on the Mac, whose home is `~/Library/Containers/<bundle>/Data`: an
old container's path is made beside it, as the iPad's old container sits beside the new one.
Blender reads its history again with its own `wm.read_history`."""

import time

NAME = "zz_recent_rebase"

SETUP = (
    "import os\n"
    "home = os.environ['HOME'].rstrip('/')\n"
    "target = os.path.join(home, 'Documents', %r + '.blend')\n"
    "bpy.ops.wm.save_as_mainfile(filepath=target, copy=True)\n"
    "old = os.path.join(os.path.dirname(home), 'OLD-CONTAINER-0000', os.path.relpath(target, home))\n"
    "hist = os.path.join(bpy.utils.user_resource('CONFIG'), 'recent-files.txt')\n"
    "saved = open(hist).read() if os.path.exists(hist) else None\n"
    "with open(hist, 'w') as f:\n"
    "    f.write(old + '\\n' + (saved or ''))\n"
    "bpy.ops.wm.read_history()\n"
    "result = [old, target, hist, saved]\n" % NAME)

RESTORE = (
    "import os\n"
    "old, target, hist, saved = %r\n"
    "if saved is None:\n"
    "    os.remove(hist) if os.path.exists(hist) else None\n"
    "else:\n"
    "    open(hist, 'w').write(saved)\n"
    "bpy.ops.wm.read_history()\n"
    "os.remove(target) if os.path.exists(target) else None\n")


def _close_button(b):
    mark = b.one(ident="SHARiTWelcomeMark")
    close = [v for v in b.find(cls="_UIButtonBarButton") if abs(v.frame[1] - mark.frame[1]) < 40]
    return close[-1] if close and close[-1].reachable else None


def _close_sheet(b):
    # (The sheet still coming in: its close button is reachable once it has arrived.)
    b.wait_until(lambda: _close_button(b) is not None, timeout=5.0,
                 what="the welcome sheet's close button, reachable")
    b.tap(_close_button(b))
    b.wait_gone(ident="SHARiTWelcomeMark", timeout=6.0)


def test_a_recent_file_of_an_earlier_install_is_found_under_this_one(b):
    """A recent entry under an old container's path, its file in this install's Documents: after
    Blender reads its history, the entry names this install's file, the history file says so
    (written back), and the welcome sheet shows the file with its folder and date, not "File not
    found"."""
    b.reset()
    old, target, hist, saved = info = b.py(SETUP)
    try:
        first = b.py("result = open(%r).read().splitlines()[0]" % hist)
        assert first == target, "the history file still holds %r (the file is at %r)" % (first, target)
        b.py("bpy.ops.wm.splash('INVOKE_DEFAULT')\n")
        b.wait_for(ident="SHARiTWelcomeMark", timeout=8.0)
        time.sleep(0.6)  # (The sheet's arrival.)
        name = b.wait_for(text=NAME, cls="UILabel", timeout=6.0)
        below = [v for v in b.find(cls="UILabel")
                 if 0.0 < v.frame[1] - name.frame[1] < 40.0 and abs(v.frame[0] - name.frame[0]) < 4.0]
        assert below, "no line under %r in the welcome sheet" % NAME
        assert below[0].text != "File not found" and below[0].text.startswith("Documents"), (
            "the recent file reads %r" % below[0].text)
        _close_sheet(b)
    finally:
        b.py(RESTORE % (info,))

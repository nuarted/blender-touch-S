# SPDX-FileCopyrightText: 2026 SHARiT Authors
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Shared by the phase B checks (`check_door.py`, `check_pointers.py`): which files are Touch's
native code, and their text with comments and string contents blanked out.

The plan: `SHARiT_PLAN_REVIEW_2026-11-30.md`, section 4 (F1, F2).
"""

import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[3]

SUFFIXES = {".mm", ".m", ".cc", ".hh", ".h"}

# Touch's native code: the editors' SHARiT folder, the control kit, the frame's window-manager
# files and GHOST's iOS files.
FOLDERS = (
    "source/blender/editors/sharit",
    "intern/sharit_kit",
)
FILES = (
    "source/blender/windowmanager/intern/wm_ios_touch.cc",
    "source/blender/windowmanager/intern/wm_sharit_frame.cc",
    "source/blender/windowmanager/intern/wm_sharit_frame.hh",
    "source/blender/windowmanager/intern/wm_sharit_dock_glass.cc",
    "source/blender/windowmanager/intern/wm_sharit_dock_glass.hh",
    "intern/ghost/intern/GHOST_SystemIOS.mm",
    "intern/ghost/intern/GHOST_SystemIOS.hh",
    "intern/ghost/intern/GHOST_WindowIOS.mm",
    "intern/ghost/intern/GHOST_WindowIOS.hh",
    "intern/ghost/intern/GHOST_ContextIOS.mm",
    "intern/ghost/intern/GHOST_ContextIOS.hh",
    "intern/ghost/intern/GHOST_SharitFrameIOS.mm",
)

# Not Touch: the SHARiT style (interface style 2) and the kit's gallery app. Phase B leaves them.
OUT_OF_SCOPE = (
    "intern/ghost/intern/GHOST_NativeUIIOS.mm",
    "source/blender/windowmanager/intern/wm_ios_native_ui.cc",
    "source/blender/windowmanager/intern/wm_sharit_gallery.mm",
    "intern/sharit_kit/gallery/",
)

# Test and self-check code that F6 takes out of the iPad build. Listed, not counted for the gate.
BENCH_ONLY = re.compile(r"(_check\.(mm|cc)$|sharit_dev_bench\.mm$|sharit_bench\.mm$)")


def native_files():
    """Every file of Touch's native code, as paths relative to the tree's root, sorted."""
    found = set()
    for folder in FOLDERS:
        base = ROOT / folder
        if base.is_dir():
            for path in base.rglob("*"):
                if path.suffix in SUFFIXES and path.is_file():
                    found.add(path.relative_to(ROOT).as_posix())
    for name in FILES:
        if (ROOT / name).is_file():
            found.add(name)
    return sorted(f for f in found if not any(f.startswith(o) or f == o for o in OUT_OF_SCOPE))


def is_bench_only(rel):
    return bool(BENCH_ONLY.search(rel))


_TOKEN = re.compile(
    r"""
      //[^\n]*                      # line comment
    | /\*.*?\*/                     # block comment
    | R"(?P<d>[^()\s]{0,16})\(.*?\)(?P=d)"    # raw string
    | @?"(?:\\.|[^"\\\n])*"         # string
    | '(?:\\.|[^'\\\n])+'           # character
    """,
    re.S | re.X,
)


def blanked(text):
    """The text with comments and the insides of strings replaced by spaces (newlines kept), so
    line numbers stay and nothing inside a comment or a string is matched."""

    def blank(match):
        return re.sub(r"[^\n]", " ", match.group(0))

    return _TOKEN.sub(blank, text)


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8", errors="replace")

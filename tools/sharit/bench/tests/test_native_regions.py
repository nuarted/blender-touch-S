# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The frame's list of regions shown natively (`g_native_regions`, `sharit_screen_frame.cc`).

A region is known there by its address. Blender frees a region with its screen (a workspace
deleted, another file loaded) before the native view that showed it says "no longer native", so
that call comes for memory that is gone: the list must not read through the address, and must
not keep an entry for a region that no longer exists (a new region at the same address would be
taken for it).

What the bench can see is the list (`_sharit_frame.native_regions()`: entries, and how many of
them no longer exist) and that the app goes on. A read of freed memory itself is silent, also
with freed memory overwritten (MallocScribble): the old code read a region type there that was
no type, and did nothing. These tests hold the list's state; they could not fail for the read."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_input_table as rows  # noqa: E402

LIST = "import _sharit_frame\nresult = list(_sharit_frame.native_regions())"
WORKSPACES = "result = sorted(w.name for w in bpy.data.workspaces)"


def _settled(b, what):
    """The list a few turns later: no entry for a region that is gone."""
    b.wait_until(lambda: b.py(LIST)[1] == 0, what="no gone region in the list after %s (%r)" % (
        what, b.py(LIST)))
    return b.py(LIST)[0]


def test_a_deleted_workspace_leaves_no_region_in_the_list(b):
    """Animation has native regions (the Dope Sheet's canvases, the dock). Deleted
    (`workspace.delete`: its screen and every region of it are freed), then the same for UV
    Editing: nothing of them stays in the list, and the app answers."""
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    try:
        b.reset()
        _settled(b, "the start")
        for name in ("Animation", "UV Editing"):
            rows._workspace(b, name)
            shown = _settled(b, "opening %s" % name)
            assert shown > 0, "%s shows no native region" % name
            b.py("bpy.ops.workspace.delete()")
            b.wait_until(lambda: name not in b.py(WORKSPACES), what="%s deleted" % name)
            time.sleep(1.0)
            assert b.py("result = 1", timeout=20.0) == 1, "the app stopped answering"
            _settled(b, "deleting %s" % name)
        rows._workspace(b, "Layout")
        # (How many Layout shows is its own matter: every one of them exists.)
        _settled(b, "going back to Layout")
    finally:
        b.quit()
        b.launch()
        b.reset()


def test_another_file_leaves_no_region_in_the_list(b):
    """A file loaded over a workspace with native regions frees every region at once."""
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    try:
        b.reset()
        rows._workspace(b, "Animation")
        assert _settled(b, "opening Animation") > 0
        b.reset()
        time.sleep(1.0)
        assert b.py("result = 1", timeout=20.0) == 1, "the app stopped answering"
        _settled(b, "loading another file")
    finally:
        b.quit()
        b.launch()
        b.reset()

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""F2 (names, not pointers) in the Properties panels: a row's control open while Blender frees
what the row shows. The row's action finds its property again by name when it runs
(`HeldBinding` in `sharit_panels.mm`); when the property is gone, the action does nothing.

Each case: the number pad open on a row, then Blender's data changes under it (the modifier
removed, the object deleted, an undo, a new file), then the pad's keys typed and Done, as a
person would finish. The app runs with freed memory overwritten (`MallocScribble`), so a write
through a stale pointer shows. No crash; nothing written anywhere but where Blender's data still
is; and the pad closes on Done (its field went with the row: before, Done did nothing and the pad
stayed, a modal popover over the whole screen, `SKNumberPad.m`).
"""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

OBJECTS = "result = sorted(o.name for o in bpy.data.objects)"
LOCATIONS = "result = {o.name: [round(v, 4) for v in o.location] for o in bpy.data.objects}"


def _close_welcome(b, wait=0.0):
    """SHARiT's welcome sheet, asked for at the launch (`sharit_welcome.mm`), seen over the
    panels in this test's relaunched app: closed by its close button, as a person would."""
    end = time.time() + wait
    while True:
        new = b.find(ident="welcome.new")
        if new:
            top = new[0].frame[1]
            close = [v for v in b.find(cls="_UIButtonBarButton") if top - 160 < v.frame[1] < top]
            assert close, "the welcome sheet has no close button"
            b.tap(close[-1])
            b.wait_gone(ident="welcome.new")
            return
        if time.time() > end:
            return
        time.sleep(0.3)


def _scribbled(b):
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    _close_welcome(b, wait=15.0)
    b.reset()


def _pad_open(b, field):
    b.tap(field)
    b.wait_for(cls="SKNumberPad")


def _finish(b, keys=("5", "Done")):
    """The pad's keys, if it is still there (it may go with its row: also right)."""
    time.sleep(1.0)
    for key in keys:
        found = b.find(text=key, cls="SKPadKey")
        if not found:
            break
        b.tap(found[0], settle=0.12)
    time.sleep(1.0)
    assert b.alive(), "the app went away"
    _close_welcome(b, wait=1.5)


def _object_tab(b):
    _close_welcome(b)
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.tap(b.wait_for(text="Object", cls="SKTabButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")


def _still_works(b):
    """A row of the panels still edits Blender afterwards."""
    # (Made through the data, not an operator: an operator's redo panel would cover the panels.)
    b.py("_o = bpy.data.objects.new('Box', bpy.data.meshes.new('Box'))\n"
         "bpy.context.scene.collection.objects.link(_o)\n"
         "bpy.context.view_layer.objects.active = _o\n"
         "bpy.ops.ed.undo_push(message='a box')\n")
    _close_welcome(b, wait=2.0)
    if not b.find(text="Location Y", cls="SKNumberField"):
        _object_tab(b)
    _pad_open(b, b.wait_for(text="Location Y", cls="SKNumberField"))
    for key in ("3", "Done"):
        b.tap(b.one(text=key, cls="SKPadKey"), settle=0.12)
    b.wait_until(lambda: b.py("result = round(bpy.context.object.location[1], 4)") == 3.0,
                 what="a pad on a new row still sets its value")


def test_a_modifier_removed_while_its_pad_is_open_takes_nothing(b):
    try:
        _scribbled(b)
        b.py("bpy.ops.object.modifier_add(type='BEVEL')\n"
             "bpy.ops.ed.undo_push(message='a bevel')\n")
        _close_welcome(b)
        if not b.find(cls="SKTabButton"):
            b.tap(b.one(text="Properties", cls="SKToggleButton"))
        b.tap(b.wait_for(text="Modifiers", cls="SKTabButton"))
        card = tm.card_of(b, "Bevel")
        _pad_open(b, b.one(text="Amount", cls="SKNumberField", inside=card))
        before = b.py(LOCATIONS)
        b.py("ob = bpy.data.objects['Cube']\n"
             "ob.modifiers.remove(ob.modifiers['Bevel'])\n"
             "bpy.ops.ed.undo_push(message='removed')\n")
        _finish(b)
        assert b.py("result = len(bpy.data.objects['Cube'].modifiers)") == 0
        assert b.py(LOCATIONS) == before, "the pad's value landed somewhere else"
        _still_works(b)
    finally:
        b.quit()
        b.launch()


def test_an_object_deleted_while_its_pad_is_open_takes_nothing(b):
    try:
        _scribbled(b)
        _object_tab(b)
        _pad_open(b, b.one(text="Location X", cls="SKNumberField"))
        others = [n for n in b.py(OBJECTS) if n != "Cube"]
        b.py("bpy.data.objects.remove(bpy.data.objects['Cube'])\n"
             "bpy.ops.ed.undo_push(message='removed')\n")
        before = b.py(LOCATIONS)
        _finish(b)
        assert b.py(OBJECTS) == others
        assert b.py(LOCATIONS) == before, "the pad's value landed on another object"
        _still_works(b)
    finally:
        b.quit()
        b.launch()


def test_an_undo_while_a_pad_is_open_leaves_the_panels_working(b):
    try:
        _scribbled(b)
        b.py("bpy.context.object.location[0] = 1.0\n"
             "bpy.ops.ed.undo_push(message='moved')\n")
        _object_tab(b)
        _pad_open(b, b.one(text="Location X", cls="SKNumberField"))
        b.py("bpy.ops.ed.undo()\n")
        _finish(b)
        # (The undone value, or the pad's on the same object: either is Blender's own data.)
        assert b.py("result = round(bpy.data.objects['Cube'].location[0], 4)") in (0.0, 5.0)
        _still_works(b)
    finally:
        b.quit()
        b.launch()


def test_a_new_file_while_a_pad_is_open_leaves_the_panels_working(b):
    try:
        _scribbled(b)
        b.py("bpy.context.object.location[2] = 2.0\n"
             "bpy.ops.ed.undo_push(message='moved')\n")
        _object_tab(b)
        _pad_open(b, b.one(text="Location Z", cls="SKNumberField"))
        b.py("bpy.ops.wm.read_homefile()\n", timeout=60.0, window=False)
        _finish(b)
        assert "Cube" in b.py(OBJECTS)
        # The old file's row names the old cube: the new file's is another data-block (a new
        # session id) and takes nothing.
        assert b.py("result = round(bpy.data.objects['Cube'].location[2], 4)") == 0.0
        _still_works(b)
    finally:
        b.quit()
        b.launch()


PROPERTIES_AREA = ("result = [i for i, a in enumerate(bpy.context.screen.areas)\n"
                   "          if a.type == 'PROPERTIES']\n")


def test_the_properties_editor_made_another_editor_and_back_still_edits(b):
    """F2, the host's place (`keys::Place`, piece 2): the host names its window, editor and
    region, and its table is by those names, not by the region's address. The Properties editor
    turned into a 3D View frees its regions; turned back, it gets new ones, which Blender may
    put at the same addresses. The panels show again, on the editor as it is now, and edit."""
    try:
        _scribbled(b)
        _object_tab(b)
        areas = b.py(PROPERTIES_AREA)
        assert areas, "no Properties editor on the screen"
        for kind in ("VIEW_3D", "PROPERTIES"):
            b.py("a = bpy.context.screen.areas[%d]\na.ui_type = %r\n" % (areas[0], kind))
            time.sleep(1.0)
            assert b.alive(), "the app went away (%s)" % kind
        b.py("a = bpy.context.screen.areas[%d]\na.spaces.active.context = 'OBJECT'\n" % areas[0])
        b.wait_for(text="Transform", cls="SKSectionHeader", timeout=6.0)
        _still_works(b)
    finally:
        b.quit()
        b.launch()


def test_a_modifier_renamed_under_its_card_is_still_edited(b):
    """F2, the refresh (piece 2): each refresh finds the rows' properties again by name. A
    rename makes the old name find nothing: the card is built again under the new name, and its
    field edits the renamed modifier."""
    try:
        _scribbled(b)
        b.py("bpy.ops.object.modifier_add(type='BEVEL')\n"
             "bpy.ops.ed.undo_push(message='a bevel')\n")
        _close_welcome(b)
        if not b.find(cls="SKTabButton"):
            b.tap(b.one(text="Properties", cls="SKToggleButton"))
        b.tap(b.wait_for(text="Modifiers", cls="SKTabButton"))
        tm.card_of(b, "Bevel")
        b.py("bpy.data.objects['Cube'].modifiers['Bevel'].name = 'Edge'\n")
        card = tm.card_of(b, "Edge")
        _pad_open(b, b.one(text="Amount", cls="SKNumberField", inside=card))
        for key in ("2", "Done"):
            b.tap(b.one(text=key, cls="SKPadKey"), settle=0.12)
        b.wait_until(lambda: b.py("result = round(bpy.data.objects['Cube']"
                                  ".modifiers['Edge'].width, 4)") == 2.0,
                     what="the renamed modifier's Amount set by its field")
    finally:
        b.quit()
        b.launch()

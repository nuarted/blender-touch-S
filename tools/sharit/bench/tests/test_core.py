# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The core flows of Touch, each done by touch and read back from Blender."""

import time
import prefs_steps as prefs

LOCATION = "result = [round(v, 4) for v in bpy.context.object.location]"
MODE = "result = bpy.context.mode"
OBJECTS = "result = sorted(o.name for o in bpy.data.objects)"


def _open_properties(b):
    b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(text="Transform", cls="SKSectionHeader")


def _pad(b, keys):
    for key in keys:
        b.tap(b.one(text=key, cls="SKPadKey"), settle=0.12)


def _menu_row(b, text):
    return b.wait_for(text=text, cls="SKOverlayRowCell")


def test_number_pad_sets_a_value_and_undo_redo_follow(b):
    _open_properties(b)
    b.tap(b.one(text="Location X", cls="SKNumberField"))
    b.wait_for(cls="SKNumberPad")
    _pad(b, ["2", "Decimal point", "5", "Done"])
    b.wait_gone(cls="SKNumberPad")
    assert b.py(LOCATION) == [2.5, 0.0, 0.0]
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(LOCATION) == [0.0, 0.0, 0.0], what="Undo taking the value back")
    b.tap(b.one(text="Redo", cls="SKButton"))
    b.wait_until(lambda: b.py(LOCATION) == [2.5, 0.0, 0.0], what="Redo bringing the value back")


def test_number_pad_cancel_changes_nothing(b):
    _open_properties(b)
    b.tap(b.one(text="Location Z", cls="SKNumberField"))
    b.wait_for(cls="SKNumberPad")
    _pad(b, ["7", "Cancel"])
    b.wait_gone(cls="SKNumberPad")
    assert b.py(LOCATION) == [0.0, 0.0, 0.0]


def test_a_drag_on_a_number_field_changes_it(b):
    _open_properties(b)
    field = b.one(text="Location Y", cls="SKNumberField")
    x, y = field.center
    b.drag((x - 20, y), (x + 40, y), ms=500)
    value = b.py(LOCATION)
    assert value[1] > 0.01 and value[0] == 0.0 and value[2] == 0.0, value
    assert not b.find(cls="SKNumberPad"), "a drag must not open the number pad"


def test_a_toggle_in_a_panel_reaches_blender(b):
    _open_properties(b)
    lock = "result = list(bpy.context.object.lock_location)"
    assert b.py(lock) == [False, False, False]
    b.tap(b.one(text="Lock Location X", cls="SKToggleButton"))
    assert b.py(lock) == [True, False, False]
    b.tap(b.one(text="Lock Location X", cls="SKToggleButton"))
    assert b.py(lock) == [False, False, False]


def test_the_mode_list_switches_mode_and_tools(b):
    assert b.py(MODE) == "OBJECT"
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(_menu_row(b, "Edit Mode"))
    b.wait_until(lambda: b.py(MODE) == "EDIT_MESH", what="Edit Mode")
    b.wait_for(ident="builtin.extrude_region")
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(_menu_row(b, "Sculpt Mode"))
    b.wait_until(lambda: b.py(MODE) == "SCULPT", what="Sculpt Mode")
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(_menu_row(b, "Object Mode"))
    b.wait_until(lambda: b.py(MODE) == "OBJECT", what="Object Mode")
    b.wait_for(ident="builtin.move")


def test_a_popup_closes_on_a_tap_outside(b):
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.wait_for(cls="SKMenuPopover")
    b.tap(b.view3d_point(0.5, 0.85))
    b.wait_gone(cls="SKMenuPopover")
    assert b.py(MODE) == "OBJECT"


def test_the_add_menu_adds_a_mesh(b):
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(_menu_row(b, "Add"))
    b.tap(b.wait_for(contains="Mesh", cls="SKOverlayRowCell"))
    b.tap(b.wait_for(text="UV Sphere", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(OBJECTS) == ["Cube", "Sphere"], what="the sphere")
    assert b.py("result = bpy.context.object.name") == "Sphere"
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(OBJECTS) == ["Cube"], what="Undo removing the sphere")


def _header_step(b, step, timeout=10.0):
    """One step of the app's header request (`sharit_touch_layout_check.mm`): its answer."""
    import os
    answer = os.path.join(b.run, "touch_header.txt")
    b._remove(answer)
    b._write(os.path.join(b.docs, "touch_header_request"), "bench|" + step)
    b._wait_file(answer, timeout, "the answer to %r" % step)
    time.sleep(0.1)
    with open(answer) as f:
        line = f.read().strip().split("\n")[-1]
    return line.split(" " + step + ": ", 1)[-1]


def test_the_object_menu_deletes(b):
    b.tap(b.one(text="View, Select, Add, Object", cls="SKButton"))
    b.tap(_menu_row(b, "Object"))
    b.wait_for(text="Transform", cls="SKOverlayRowCell")
    # (Object's menu is shown beside the first: a long menu, Delete is further down.)
    menu = b.one(cls="UITableView", inside=b.one(ident="menu.submenu"))
    b.tap(b.scroll_to(menu, text="Delete", cls="SKOverlayRowCell"))
    # Blender's own header menu runs Delete with invoke, and `object.delete`'s invoke asks first
    # ("Delete selected objects?": its `confirm` is on by default, `object_add.cc`); since
    # 12-05 the window bar's menus run their rows as Blender's header does. The question is
    # Touch's native one (`sharit_dialogs.mm`, an action sheet; decision 40: nothing
    # Blender-looking). On the Mac UIKit shows an action sheet outside the app's views, where
    # the bench's touches cannot go (as a system menu, `bench.system_menu`): what it asks is read
    # and its Delete pressed through the app's own action (`dialog:read`, `dialog:ok`).
    b.wait_until(lambda: "Delete selected objects?" in _header_step(b, "dialog:read"), timeout=5.0,
                 what="the native question 'Delete selected objects?'")
    assert b.py(OBJECTS) == ["Cube"], "deleted before the question was answered"
    # (Its Delete is the question's OK, `WM_operator_confirm_ex`: `dialog:ok` presses it.)
    assert _header_step(b, "dialog:ok") == "pressed"
    b.wait_until(lambda: b.py(OBJECTS) == [], what="the cube going")
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(OBJECTS) == ["Cube"], what="Undo bringing the cube back")


def test_a_pencil_stroke_sculpts_and_a_finger_does_not(b):
    """The Pencil sculpts, paints, selects and moves; only fingers navigate (GHOST_WindowIOS)."""
    # Set up: a mesh dense enough that a stroke across its middle moves vertices.
    b.py("bpy.ops.object.modifier_add(type='SUBSURF')\n"
         "bpy.context.object.modifiers[0].levels = 4\n"
         "bpy.ops.object.modifier_apply(modifier=bpy.context.object.modifiers[0].name)")
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(_menu_row(b, "Sculpt Mode"))
    b.wait_until(lambda: b.py(MODE) == "SCULPT", what="Sculpt Mode")
    shape = "result = round(sum(abs(c) for v in bpy.context.object.data.vertices for c in v.co), 5)"
    before = b.py(shape)
    cx, cy = b.world_point((0, 0, 0))
    view = b.view3d()
    b.path([(cx - 30, cy - 10), (cx, cy), (cx + 30, cy + 10)], ms=500)
    assert b.py(shape) == before, "a finger's drag sculpted"
    assert b.view3d()["rotation"] != view["rotation"], "a finger's drag did not orbit"
    cx, cy = b.world_point((0, 0, 0))
    b.pencil_path([(cx - 30, cy - 10), (cx, cy), (cx + 30, cy + 10)], ms=500)
    time.sleep(0.5)
    assert b.py(shape) != before, "the Pencil's stroke left the mesh as it was"
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(shape) == before, what="Undo taking the stroke back")


def test_save_writes_the_file(b):
    path = b.py("import os\nresult = os.path.expanduser('~/Documents/Untitled.blend')")
    b.py("import os\nif os.path.exists(%r): os.remove(%r)" % (path, path))
    b.tap(b.one(text="Save", cls="SKButton"))
    b.wait_for(text="Name", cls="SKTextField")
    b.tap(b.one(text="Save", cls="UIButtonLabel"))
    b.wait_until(lambda: b.py("result = bpy.data.filepath") != "", what="the file getting its path")
    assert b.py("import os\nresult = os.path.exists(bpy.data.filepath)")
    assert not b.py("result = bpy.data.is_dirty")
    b.py("import os\nos.remove(bpy.data.filepath)")


def test_preferences_open_and_close(b):
    prefs.open_native(b)  # (Touch's native Preferences, -=S=- 12-06.)
    prefs.close_native(b)
    assert b.py("result = bpy.context.preferences.view.interface_style") == "TOUCH"


def test_preferences_close_while_the_main_view_is_paused(b):
    """The main window's Metal view paused (macOS does that to a window out of sight; the iPad to
    the window behind a full-screen one): Blender's loop then runs from the Preferences window's
    own frames. Done there closes it inside that loop, and the frame went on to present the freed
    window: a crash in `drawInMTKView` (11-30, the bench, twice). The app runs with freed memory
    overwritten (MallocScribble), so a use of the freed window crashes every time, not only when
    the memory was taken again."""
    import test_bench as tb
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    try:
        b.reset()
        assert b.py(tb._METAL_VIEW + "result = _paused()") is False
        b.py(tb._METAL_VIEW + "_paused(True)")
        for _ in range(6):
            prefs.open_blender(b, "Developer Tools")  # (Blender's own window: what this is about.)
            prefs.close_blender(b)
            time.sleep(0.5)
            assert b.py("result = 1", timeout=20.0) == 1, "the app stopped answering"
        b.py(tb._METAL_VIEW + "_paused(False)", timeout=30.0)
        assert b.py("result = len(bpy.context.window_manager.windows)") == 1
    finally:
        # The next tests: the app as usual.
        b.quit()
        b.launch()
        b.reset()


def test_a_tap_outside_search_cancels_it(b):
    """Search open, a tap on the empty 3D view: the list goes and nothing is run (in Blender a
    click outside a search cancels it). It ran the row Blender had active: an Armature was added."""
    # (Opened as its key opens it: no Search button in Touch since 12-06.)
    b.py("_w = bpy.context.window\n"
         "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
         "_r = [r for r in _a.regions if r.type == 'WINDOW'][0]\n"
         "with bpy.context.temp_override(window=_w, area=_a, region=_r):\n"
         "    bpy.ops.wm.search_menu('INVOKE_DEFAULT')\n")
    b.wait_for(cls="SHSearchListView")
    b.tap(b.view3d_point(0.3, 0.8))
    b.wait_gone(cls="SHSearchListView")
    time.sleep(1.0)  # (Blender's next turns: what it ran, if anything, is there by now.)
    assert b.py(OBJECTS) == ["Cube"], "a tap outside the search ran a result: %r" % b.py(OBJECTS)
    assert b.py("result = bpy.context.object.name") == "Cube"

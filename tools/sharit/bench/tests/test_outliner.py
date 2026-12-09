# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Outliner in the dock: its rows and their switches by touch, read back from Blender."""

import time

import workspace_steps as steps

SETUP = ("bpy.ops.mesh.primitive_uv_sphere_add(location=(3, 0, 0))\n"
         "bpy.ops.object.light_add(type='POINT', location=(0, 3, 3))\n"
         "bpy.ops.object.select_all(action='DESELECT')\n"
         "bpy.ops.ed.undo_push(message='set up')\n")
SELECTED = "result = sorted(o.name for o in bpy.context.view_layer.objects if o.select_get())"
ACTIVE = "result = bpy.context.view_layer.objects.active.name"


def _open(b):
    b.py(SETUP)
    b.tap(b.one(text="Outliner", cls="SKToggleButton"))
    b.wait_for(text="Sphere", cls="SHOutlinerRowView")


def _row(b, name):
    return b.one(text=name, cls="SHOutlinerRowView")


def _switch(b, name, label):
    row = _row(b, name)
    return b.one(text=label, cls="SKToggleButton", inside=row)


def test_the_outliner_lists_the_scene(b):
    _open(b)
    names = [v.text for v in b.find(cls="SHOutlinerRowView")]
    assert sorted(names) == ["Collection", "Cube", "Point", "Scene Collection", "Sphere"], names


def test_a_tap_on_a_row_selects_that_object(b):
    _open(b)
    b.tap(b.one(text="Sphere", cls="UILabel", inside=_row(b, "Sphere")))
    b.wait_until(lambda: b.py(SELECTED) == ["Sphere"], what="the sphere selected")
    assert b.py(ACTIVE) == "Sphere"
    b.tap(b.one(text="Point", cls="UILabel", inside=_row(b, "Point")))
    b.wait_until(lambda: b.py(SELECTED) == ["Point"], what="the light selected alone")
    assert b.py(ACTIVE) == "Point"


def test_the_eye_hides_an_object_and_undo_shows_it(b):
    _open(b)
    hidden = "result = bpy.data.objects['Sphere'].hide_get()"
    assert b.py(hidden) is False
    b.tap(_switch(b, "Sphere", "Temporarily hide in viewport"))
    b.wait_until(lambda: b.py(hidden) is True, what="the sphere hidden")
    time.sleep(1.5)  # (What the tap does besides, it has done by now: see the switch tests.)
    b.tap(b.one(text="Undo", cls="SKButton"))
    b.wait_until(lambda: b.py(hidden) is False, what="Undo showing the sphere again")
    assert b.py("result = sorted(o.name for o in bpy.data.objects)") == ["Cube", "Point", "Sphere"]



def test_a_rows_switch_does_not_select_its_object(b):
    """A tap on a row's switch works the switch and nothing else (in Blender a click on the
    camera or the eye leaves the selection alone). It also selected the row's object."""
    _open(b)
    b.tap(_switch(b, "Cube", "Globally disable in renders"))
    b.wait_until(lambda: b.py("result = bpy.data.objects['Cube'].hide_render") is True,
                 what="the cube out of renders")
    time.sleep(1.5)  # (The row's own tap comes about a second after the switch's.)
    assert b.py(SELECTED) == [], "the switch also selected: %r" % b.py(SELECTED)



def test_the_camera_switch_takes_an_object_out_of_renders(b):
    _open(b)
    off = "result = bpy.data.objects['Cube'].hide_render"
    b.tap(_switch(b, "Cube", "Globally disable in renders"))
    b.wait_until(lambda: b.py(off) is True, what="the cube out of renders")
    time.sleep(1.5)
    b.tap(_switch(b, "Cube", "Globally disable in renders"))
    b.wait_until(lambda: b.py(off) is False, what="the cube in renders again")


def test_the_check_excludes_a_collection_from_the_view_layer(b):
    _open(b)
    out = "result = bpy.context.view_layer.layer_collection.children['Collection'].exclude"
    b.tap(_switch(b, "Collection", "Exclude from view layer"))
    b.wait_until(lambda: b.py(out) is True, what="the collection excluded")
    time.sleep(1.5)
    b.tap(_switch(b, "Collection", "Exclude from view layer"))
    b.wait_until(lambda: b.py(out) is False, what="the collection included again")


def test_a_selection_shows_in_the_outliner(b):
    """The selected object's row says so (to the eye by its highlight, to VoiceOver and to this
    test by the selected trait): after a tap on the row, and after a selection made elsewhere."""
    _open(b)
    b.tap(b.one(text="Sphere", cls="UILabel", inside=_row(b, "Sphere")))
    b.wait_until(lambda: b.py(SELECTED) == ["Sphere"], what="the sphere selected")
    b.wait_until(lambda: _row(b, "Sphere").get("sel") == 1 and not _row(b, "Cube").get("sel"),
                 what="the sphere's row, and it alone, marked as selected")
    b.py("bpy.ops.object.select_all(action='DESELECT')\n"
         "bpy.data.objects['Point'].select_set(True)\n"
         "bpy.context.view_layer.objects.active = bpy.data.objects['Point']")
    b.wait_until(lambda: _row(b, "Point").get("sel") == 1 and not _row(b, "Sphere").get("sel"),
                 what="the light's row marked after a selection made elsewhere")


def _renaming(b):
    """The row's name is open for typing (the Outliner's own text field over the row)."""
    outliner = b.one(text="Outliner", cls="SKScrollView", shown=False)
    return bool(b.find(cls="UITextField", inside=outliner, shown=False))


def test_a_rows_switch_takes_taps_in_quick_succession(b):
    """Seen 11-29: two taps on a switch half a second apart were taken for a double tap on the
    row: the second was lost and the row's name opened for typing. Each tap on a switch is the
    switch's, however quick."""
    _open(b)
    off = "result = bpy.data.objects['Cube'].hide_render"
    try:
        b.tap(_switch(b, "Cube", "Globally disable in renders"))
        b.wait_until(lambda: b.py(off) is True, what="the cube out of renders")
        # Two taps 0.12 s apart (a double tap's rhythm): on, then off again.
        b.double_tap(_switch(b, "Cube", "Globally disable in renders"))
        time.sleep(1.0)
        assert not _renaming(b), "two quick taps on a switch opened the row's name for typing"
        assert b.py(off) is True, "two quick taps on the switch did not both count"
        # And the master's rhythm: about half a second apart.
        b.tap(_switch(b, "Cube", "Globally disable in renders"), settle=0.45)
        b.tap(_switch(b, "Cube", "Globally disable in renders"), settle=0.45)
        time.sleep(0.8)
        assert not _renaming(b), "two taps half a second apart opened the row's name for typing"
        assert b.py(off) is True, "two taps half a second apart did not both count"
    finally:
        if _renaming(b):
            b.tap(b.view3d_point(0.3, 0.8))
            time.sleep(0.8)


def test_a_rename_open_when_another_file_is_loaded_does_no_harm(b):
    """A row's name being edited when the file is loaded again (New, Open, Revert): ending the
    entry renamed an object of the file that is gone, and the app crashed two times in three
    (BKE_main_namemap_remove_id under -[SHOutlinerHost textFieldDidEndEditing:], 11-29). The
    entry ends with the file it belonged to, and nothing is renamed."""
    _open(b)
    b.double_tap(b.one(text="Sphere", cls="UILabel", inside=_row(b, "Sphere")))
    b.wait_until(lambda: _renaming(b), timeout=5.0, what="the sphere's name open for typing")
    b.py("bpy.ops.wm.read_homefile(use_factory_startup=True, use_empty=False)", timeout=60.0,
         window=False)
    b.wait_until(lambda: not _renaming(b), timeout=4.0, what="the entry ending with its file")
    time.sleep(1.0)
    assert b.alive(), "the app went away"
    assert b.py("result = sorted(o.name for o in bpy.data.objects)") == ["Cube"]
    # The Outliner works in the new file: a row selects its object.
    b.py("bpy.ops.object.select_all(action='DESELECT')\n")
    b.tap(b.one(text="Cube", cls="UILabel", inside=_row(b, "Cube")))
    b.wait_until(lambda: b.py(SELECTED) == ["Cube"], what="the cube selected by its row")


# Lifetime (F2, names not pointers): Blender's data goes or changes while the Outliner shows
# it, with freed memory overwritten (MallocScribble), so a use of it crashes every time. The
# app stays, the list shows the data as it is now, and its rows work.

OBJECTS = "result = sorted(o.name for o in bpy.data.objects)"


def _scribbled(b):
    """The app started again with freed memory overwritten, the Outliner open on the test's
    scene."""
    b.quit()
    b.launch(env={"MallocScribble": "1"})
    b.reset()
    _open(b)


def _row_names(b):
    return sorted(v.text for v in b.find(cls="SHOutlinerRowView"))


def _rows_work(b, name):
    """A row of the list as it is now selects its object."""
    b.py("bpy.ops.object.select_all(action='DESELECT')\n")
    b.tap(b.one(text=name, cls="UILabel", inside=_row(b, name)))
    b.wait_until(lambda: b.py(SELECTED) == [name], what="%s selected by its row" % name)


def _open_rename(b, name):
    b.double_tap(b.one(text=name, cls="UILabel", inside=_row(b, name)))
    b.wait_until(lambda: _renaming(b), timeout=5.0, what="%s's name open for typing" % name)


def test_an_object_deleted_while_its_row_shows_leaves_the_list_working(b):
    try:
        _scribbled(b)
        b.py("bpy.data.objects.remove(bpy.data.objects['Sphere'])\n"
             "bpy.ops.ed.undo_push(message='removed')\n")
        b.wait_until(lambda: "Sphere" not in _row_names(b), what="the sphere's row going")
        assert b.alive(), "the app went away"
        _rows_work(b, "Point")
        # And its switch: the row's item is found again by name.
        hidden = "result = bpy.data.objects['Point'].hide_get()"
        b.tap(_switch(b, "Point", "Temporarily hide in viewport"))
        b.wait_until(lambda: b.py(hidden) is True, what="the light hidden by its row's eye")
    finally:
        b.quit()
        b.launch()


def test_an_object_deleted_while_its_name_is_typed_renames_nothing(b):
    """The entry belongs to a row; its object goes while the entry is open. Ending the entry
    renames nothing (not the object that took the row's place either)."""
    from test_search import keys
    try:
        _scribbled(b)
        _open_rename(b, "Sphere")
        b.py("bpy.data.objects.remove(bpy.data.objects['Sphere'])\n"
             "bpy.ops.ed.undo_push(message='removed')\n")
        time.sleep(1.0)
        if _renaming(b):
            keys(b, "Ball\n")
        time.sleep(1.0)
        assert b.alive(), "the app went away"
        assert b.py(OBJECTS) == ["Cube", "Point"], "an object was renamed by the entry of a deleted one"
        b.wait_until(lambda: not _renaming(b), timeout=4.0, what="the entry ending")
        _rows_work(b, "Point")
    finally:
        b.quit()
        b.launch()


def test_undo_and_redo_while_the_list_shows_leave_it_working(b):
    try:
        _scribbled(b)
        b.py("bpy.ops.object.select_all(action='DESELECT')\n"
             "bpy.data.objects['Sphere'].select_set(True)\n"
             "bpy.context.view_layer.objects.active = bpy.data.objects['Sphere']\n"
             "bpy.ops.object.delete()\n"
             "bpy.ops.ed.undo_push(message='deleted')\n")
        b.wait_until(lambda: "Sphere" not in _row_names(b), what="the sphere's row going")
        b.tap(b.one(text="Undo", cls="SKButton"))
        b.wait_until(lambda: "Sphere" in _row_names(b), what="Undo bringing the sphere's row back")
        _rows_work(b, "Sphere")
        b.tap(b.one(text="Undo", cls="SKButton"))   # (the selection by the row)
        b.tap(b.one(text="Redo", cls="SKButton"))
        time.sleep(1.0)
        assert b.alive(), "the app went away"
        assert b.py(OBJECTS) == ["Cube", "Point", "Sphere"]
        _rows_work(b, "Point")
    finally:
        b.quit()
        b.launch()


def test_a_file_loaded_while_the_list_shows_leaves_it_working(b):
    try:
        _scribbled(b)
        b.py("bpy.ops.wm.read_homefile(use_factory_startup=True, use_empty=False)", timeout=60.0,
             window=False)
        b.wait_until(lambda: _row_names(b) == ["Collection", "Cube", "Scene Collection"],
                     timeout=20.0, what="the list showing the new file")
        assert b.alive(), "the app went away"
        _rows_work(b, "Cube")
    finally:
        b.quit()
        b.launch()


def test_another_workspace_and_back_leaves_the_list_working(b):
    """The Outliner's editor is another screen's while another workspace shows: its list goes
    with it and comes back with it."""
    try:
        _scribbled(b)
        steps.switch_workspace(b, "Modeling")
        b.py("bpy.data.objects.remove(bpy.data.objects['Sphere'])\n"
             "bpy.ops.ed.undo_push(message='removed')\n")
        steps.switch_workspace(b, "Layout")
        assert b.alive(), "the app went away"
        if not b.find(text="Point", cls="SHOutlinerRowView"):
            b.tap(b.one(text="Outliner", cls="SKToggleButton"))
        b.wait_for(text="Point", cls="SHOutlinerRowView")
        assert "Sphere" not in _row_names(b)
        _rows_work(b, "Point")
    finally:
        b.quit()
        b.launch()

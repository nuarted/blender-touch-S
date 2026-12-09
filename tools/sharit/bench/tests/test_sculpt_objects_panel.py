# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The SHARiT style's sculpting interface: the Objects panel, build 1 (`sharit_sculpt_objects.mm`),
opened by the rail's first button (`sculpt.rail.objects`). The rail shows in every mode of the
SHARiT style, so these start in Object Mode.

The behaviour is the brief's (`notes/master-sharit-sculpt-ui-1203.md`, section C):
- one row per mesh of the view layer; the scene's collections are folders, Blender's default
  "Collection" is none (its meshes show loose); a folder's rows are indented under it;
- a tap on a row makes that object the one being sculpted (Sculpt Mode leaves the last object
  and takes this one), from any mode;
- the eye hides or shows an object; the one being sculpted always shows;
- a tap on a folder closes or opens it;
- New Folder makes a folder above the row of the object being sculpted and asks its name (in
  place: the name open for typing).
Each test reads the result from Blender.
"""

import time

import sculpt_steps as s

SCENE = (
    "_parts = bpy.data.collections.new('Parts')\n"
    "bpy.context.scene.collection.children.link(_parts)\n"
    "_me = bpy.data.meshes.new('Ball')\n"
    "import bmesh\n"
    "_bm = bmesh.new()\n"
    "bmesh.ops.create_uvsphere(_bm, u_segments=16, v_segments=8, radius=0.8)\n"
    "_bm.to_mesh(_me)\n"
    "_bm.free()\n"
    "del _bm\n"
    "_ob = bpy.data.objects.new('Ball', _me)\n"
    "_ob.location = (2.5, 0.0, 0.0)\n"
    "_parts.objects.link(_ob)\n"
    "bpy.ops.ed.undo_push(message='Objects panel set-up')\n")
MODE = "result = [bpy.context.mode, bpy.context.view_layer.objects.active.name]"
HIDDEN = "result = [o.name for o in bpy.context.view_layer.objects if o.type == 'MESH' and o.hide_get()]"


def _open(b, fresh=False):
    """The factory file with a folder "Parts" holding the mesh "Ball", in Object Mode, the
    Objects panel open. `fresh`: in a new app (a drag test: a made touch's lift starts the
    system's drag session, which waits for a real finger to lift and so never ends; in the
    same app no second lift can begin)."""
    if fresh:
        b.quit()
        b.launch()
        b.reset(s.SHARIT)
    s.object_start(b)
    b.py(SCENE)
    assert b.py("result = bpy.context.mode") == "OBJECT"
    button = b.wait_for(ident="sculpt.rail.objects")
    if button.get("v") != "1":
        b.tap(button)
    card = b.wait_for(ident="sculpt.rail.panel.objects")
    # The rail finds the panel by its class name: a class the linker left out shows an empty
    # card. The class must be in the app.
    assert b.find(cls="SHSculptObjectsPanel", shown=False), "the Objects panel's class is not in the app"
    return card


def _row(b, name):
    return b.wait_for(ident="sculpt.objects.row." + name)


def _folder(b, name):
    return b.wait_for(ident="sculpt.objects.folder." + name)


def _eye(b, name):
    return b.wait_for(ident="sculpt.objects.eye." + name)


def test_the_objects_panel_lists_meshes_and_folders(b):
    """The cube (in Blender's default Collection) shows loose; the folder Parts shows with Ball
    indented under it; the camera and the light have no row."""
    _open(b)
    cube, parts, ball = _row(b, "Cube"), _folder(b, "Parts"), _row(b, "Ball")
    assert not b.find(ident="sculpt.objects.row.Camera"), "the camera has a row"
    assert not b.find(ident="sculpt.objects.row.Light"), "the light has a row"
    assert not b.find(ident="sculpt.objects.folder.Collection"), "the default collection is a folder"
    assert cube.frame[1] < parts.frame[1] < ball.frame[1], (cube.frame, parts.frame, ball.frame)
    assert ball.frame[0] > cube.frame[0] + 8.0, "Ball is not indented under its folder"


test_the_objects_panel_lists_meshes_and_folders.style = s.SHARIT


def test_a_tap_on_a_row_sculpts_that_object_from_object_mode(b):
    """From Object Mode a tap on Ball's row: Ball is active and in Sculpt Mode; then a tap on
    the cube's row: Sculpt Mode leaves Ball and takes the cube."""
    _open(b)
    b.tap(_row(b, "Ball"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted (%r)" % b.py(MODE))
    b.tap(_row(b, "Cube"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Cube"], what="the cube sculpted (%r)" % b.py(MODE))
    assert b.py("result = bpy.data.objects['Ball'].mode") == "OBJECT"


test_a_tap_on_a_row_sculpts_that_object_from_object_mode.style = s.SHARIT


def test_the_eye_hides_an_object_but_never_the_sculpted_one(b):
    """The cube's eye hides the cube and shows it again. Ball sculpted, its eye shut: Ball still
    shows; the cube sculpted then: Ball hides, as its eye says."""
    _open(b)
    b.tap(_eye(b, "Cube"))
    b.wait_until(lambda: b.py(HIDDEN) == ["Cube"], what="the cube hidden (%r)" % b.py(HIDDEN))
    b.tap(_eye(b, "Cube"))
    b.wait_until(lambda: b.py(HIDDEN) == [], what="the cube shown again (%r)" % b.py(HIDDEN))
    b.tap(_row(b, "Ball"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted")
    b.tap(_eye(b, "Ball"))
    b.wait_until(lambda: b.py("result = bpy.data.objects['Ball'].get('sharit_objects_eye_off')"),
                 what="Ball's eye shut")
    time.sleep(0.5)
    assert b.py(HIDDEN) == [], "the sculpted object was hidden by its eye (%r)" % b.py(HIDDEN)
    b.tap(_row(b, "Cube"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Cube"], what="the cube sculpted")
    b.wait_until(lambda: b.py(HIDDEN) == ["Ball"], what="Ball hidden by its eye (%r)" % b.py(HIDDEN))


test_the_eye_hides_an_object_but_never_the_sculpted_one.style = s.SHARIT


def test_a_tap_on_a_folder_closes_and_opens_it(b):
    _open(b)
    _row(b, "Ball")
    b.tap(_folder(b, "Parts"))
    b.wait_gone(ident="sculpt.objects.row.Ball")
    b.tap(_folder(b, "Parts"))
    _row(b, "Ball")


test_a_tap_on_a_folder_closes_and_opens_it.style = s.SHARIT


def test_new_folder_goes_above_the_sculpted_object_and_asks_its_name(b):
    """Ball sculpted (in Parts): New Folder makes a collection in the scene whose folder shows
    above Parts, with its name open for typing."""
    _open(b)
    b.tap(_row(b, "Ball"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted")
    before = b.py("result = sorted(c.name for c in bpy.data.collections)")
    b.tap(b.wait_for(ident="sculpt.objects.new_folder"))
    b.wait_until(lambda: len(b.py("result = sorted(c.name for c in bpy.data.collections)")) ==
                 len(before) + 1, what="a new collection")
    made = [n for n in b.py("result = sorted(c.name for c in bpy.data.collections)")
            if n not in before][0]
    assert b.py("result = %r in bpy.context.scene.collection.children" % made)
    # (Its name is open for typing: the field stands in for the row's name, which is hidden.)
    field = b.wait_for(ident="sculpt.objects.rename")
    assert field.frame[1] < _folder(b, "Parts").frame[1], "the new folder is not above Parts"


test_new_folder_goes_above_the_sculpted_object_and_asks_its_name.style = s.SHARIT


# ---------------------------------------------------------------------------- build 2
#
# A row is lifted by the system's touch and hold, then dragged (`_carry`, `drop`, `move`,
# `merge`, `duplicate` in the reference). Where it goes is read from Blender.

COLLECTIONS_OF = "result = sorted(c.name for c in bpy.data.objects[%r].users_collection)"
VERTS = "result = len(bpy.data.objects[%r].data.vertices)"


def _middle(view):
    x, y, w, h = view.frame
    return (x + w * 0.5, y + h * 0.5)


def _carry(b, name, to, shows=None):
    """The row `name` lifted by a touch and hold (UIKit's own lift: a made touch), then carried
    to `to` (screen points) and let go there by the bench's drop request: after the lift a drag
    session follows the system's own touches only, so no made touch can carry it. `shows`: what
    the panel must show there before the drop."""
    # (Tried twice: a made touch's lift depends on the run loop's timing on a busy Mac.)
    for hold in (900, 600):
        start = _middle(_row(b, name))
        b.drag(start, (start[0], start[1] + 12.0), ms=500, hold_ms=hold, end_hold_ms=200)
        if b.last_lifted:
            break
        b.tap((start[0] - 600.0, start[1] + 300.0))  # (A menu that came instead goes away.)
        time.sleep(0.6)
    assert b.last_lifted, "a touch and hold on the row did not lift it"
    time.sleep(0.6)
    if shows is not None:
        shown = b.objects_drop(name, to, drop=False)
        assert shown == shows, "the panel shows %r there, not %r" % (shown, shows)
    b.objects_drop(name, to, drop=True)
    time.sleep(0.8)


def test_a_row_let_go_between_rows_moves_into_that_folder(b):
    """The cube, lifted and let go just above Ball (between Parts and Ball): it goes into Parts,
    before Ball, and leaves Blender's default Collection."""
    _open(b, fresh=True)
    ball = _row(b, "Ball")
    x, y, w, h = ball.frame
    _carry(b, "Cube", (x + w * 0.5, y + 2.0), shows="line Ball")
    b.wait_until(lambda: b.py(COLLECTIONS_OF % "Cube") == ["Parts"],
                 what="the cube in Parts alone (%r)" % b.py(COLLECTIONS_OF % "Cube"))
    assert _row(b, "Cube").frame[1] < _row(b, "Ball").frame[1], "the cube is not before Ball"


test_a_row_let_go_between_rows_moves_into_that_folder.style = s.SHARIT


def test_an_object_let_go_on_a_folder_goes_into_it(b):
    _open(b, fresh=True)
    _carry(b, "Cube", _middle(_folder(b, "Parts")), shows="into Parts")
    b.wait_until(lambda: b.py(COLLECTIONS_OF % "Cube") == ["Parts"],
                 what="the cube in Parts (%r)" % b.py(COLLECTIONS_OF % "Cube"))


test_an_object_let_go_on_a_folder_goes_into_it.style = s.SHARIT


def test_an_object_let_go_on_another_is_combined_into_it(b):
    """The cube let go on Ball's middle: Blender's Join, one object named Ball with both meshes'
    vertices, sculpted; one undo step brings the cube back."""
    _open(b, fresh=True)
    verts = b.py(VERTS % "Ball") + b.py(VERTS % "Cube")
    _carry(b, "Cube", _middle(_row(b, "Ball")), shows="combine Ball")
    b.wait_until(lambda: "Cube" not in b.py("result = [o.name for o in bpy.data.objects]"),
                 what="the cube joined into Ball")
    assert b.py(VERTS % "Ball") == verts, (b.py(VERTS % "Ball"), verts)
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted")
    b.py("bpy.ops.ed.undo()")
    b.wait_until(lambda: "Cube" in b.py("result = [o.name for o in bpy.data.objects]"),
                 what="one undo bringing the cube back")


test_an_object_let_go_on_another_is_combined_into_it.style = s.SHARIT


def test_duplicate_copies_the_sculpted_object_under_its_row_and_sculpts_the_copy(b):
    """Ball sculpted, then Duplicate (the reference's Ctrl D over the editor: the object being
    sculpted): a copy with its own mesh in Parts, right under Ball, sculpted."""
    _open(b)
    b.tap(_row(b, "Ball"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted")
    before = b.py("result = sorted(o.name for o in bpy.data.objects)")
    b.tap(b.wait_for(ident="sculpt.objects.duplicate"))
    b.wait_until(lambda: len(b.py("result = sorted(o.name for o in bpy.data.objects)")) ==
                 len(before) + 1, what="a copy")
    made = [n for n in b.py("result = sorted(o.name for o in bpy.data.objects)") if n not in before][0]
    assert b.py(COLLECTIONS_OF % made) == ["Parts"], b.py(COLLECTIONS_OF % made)
    assert b.py("result = bpy.data.objects[%r].data != bpy.data.objects['Ball'].data" % made)
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", made], what="the copy sculpted")
    assert _row(b, "Ball").frame[1] < _row(b, made).frame[1], "the copy is not under Ball"


test_duplicate_copies_the_sculpted_object_under_its_row_and_sculpts_the_copy.style = s.SHARIT


def test_a_folders_eye_hides_and_shows_what_it_holds(b):
    _open(b)
    b.tap(b.wait_for(ident="sculpt.objects.folder_eye.Parts"))
    b.wait_until(lambda: b.py(HIDDEN) == ["Ball"], what="Ball hidden by its folder's eye")
    b.tap(b.wait_for(ident="sculpt.objects.folder_eye.Parts"))
    b.wait_until(lambda: b.py(HIDDEN) == [], what="Ball shown again")


test_a_folders_eye_hides_and_shows_what_it_holds.style = s.SHARIT


def test_a_second_tap_on_a_row_opens_its_name_for_typing(b):
    """(The bench types no text: the name opening is what it can see.)"""
    _open(b)
    b.double_tap(_row(b, "Cube"))
    b.wait_for(ident="sculpt.objects.rename")


test_a_second_tap_on_a_row_opens_its_name_for_typing.style = s.SHARIT


def _glyph(b, button):
    """The picture a kit button draws (its image view), by its frame."""
    images = [v for v in b.find(cls="UIImageView", inside=button) if v.frame[2] > 1 and v.frame[3] > 1]
    assert images, "no picture in %r" % (button,)
    return max(images, key=lambda v: v.frame[2] * v.frame[3])


def test_the_eye_is_large_and_still_hides_the_object(b):
    """The user, 12-06: "the visibility eye ... far too small ... double or triple the size ... it
    should be pretty big". The eye's picture is at least twice the panel's own buttons' (the kit's
    icon size, what the eye was), its column at least 44 pt (Apple's touch target), the row tall
    enough to hold it, and a tap on it still hides the object and shows it again."""
    card = _open(b)
    eye = _eye(b, "Cube")
    eye_glyph = _glyph(b, eye)
    others = [v for v in b.find(cls="SKButton", inside=card)
              if not (v.get("id") or "").startswith("sculpt.objects.eye") and
              b.find(cls="UIImageView", inside=v)]
    assert others, "no other button in the panel to compare the eye with"
    kit = min(_glyph(b, v).frame[3] for v in others)
    assert eye_glyph.frame[3] >= 2.0 * kit - 0.5, (
        "the eye's picture is %.1f pt high, the panel's buttons' %.1f" % (eye_glyph.frame[3], kit))
    assert eye.frame[2] >= 44.0 and eye.frame[3] >= 44.0, "the eye's column: %r" % (eye.frame,)
    row = _row(b, "Cube")
    assert eye_glyph.frame[3] <= row.frame[3] + 0.5, "the eye is taller than its row"
    b.tap(eye)
    b.wait_until(lambda: b.py(HIDDEN) == ["Cube"], what="the cube hidden (%r)" % b.py(HIDDEN))
    b.tap(_eye(b, "Cube"))
    b.wait_until(lambda: b.py(HIDDEN) == [], what="the cube shown again (%r)" % b.py(HIDDEN))


test_the_eye_is_large_and_still_hides_the_object.style = s.SHARIT

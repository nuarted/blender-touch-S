# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Objects panel after the user's hand test (the master, 12-03): the top row's four square
icon buttons (New Folder, Duplicate, Separate, Delete), the list growing a row at a time up to
seven rows, and Delete and Separate on the object being sculpted.

Delete and Separate are sculpt's actions (`ED_sharit_sculpt.hh`), each one undo step. Separate is
Blender's Separate by loose parts (`mesh.separate`, type `LOOSE`; the manual,
`modeling/meshes/editing/mesh/separate.rst`: "Splits the mesh into separate objects for each
loose part"). Undo: the SHARiT style's two-finger tap (`TOUCH_TWO_FINGER_TAP`, `ed.undo`).
Each test acts by touch and reads the result from Blender.
"""

import time

import sculpt_steps as s
import test_sculpt_objects_panel as p

MODE = p.MODE
OBJECTS = "result = sorted(o.name for o in bpy.data.objects if o.type == 'MESH')"


def _more(b, count, start=0):
    """`count` small cubes more in Blender's default Collection (loose rows)."""
    b.py("import bmesh\n"
         "for _i in range(%d):\n"
         "    _me = bpy.data.meshes.new('Rock')\n"
         "    _bm = bmesh.new()\n"
         "    bmesh.ops.create_cube(_bm, size=0.3)\n"
         "    _bm.to_mesh(_me)\n"
         "    _bm.free()\n"
         "    _ob = bpy.data.objects.new('Rock%%d' %% (%d + _i), _me)\n"
         "    _ob.location = (-2.0, _i * 0.5, 0.0)\n"
         "    bpy.data.collections['Collection'].objects.link(_ob)\n"
         "bpy.ops.ed.undo_push(message='more rows')\n" % (count, start))


def _list_height(b):
    return b.wait_for(ident="sculpt.objects.list").frame[3]


def _row_height(b):
    """A row's height as drawn (Touch's Outliner row: the kit's row height for the traits)."""
    return p._row(b, "Cube").frame[3]


def _shows_rows(b, n):
    row = _row_height(b)
    b.wait_until(lambda: abs(_list_height(b) - row * n) < 1.5,
                 what="the list %d rows high (%r, rows of %r)" % (n, _list_height(b), row))


def test_the_list_grows_a_row_at_a_time_up_to_seven(b):
    """No folder: the cube and Ball loose (Ball out of Parts). Two objects: two rows high; seven:
    seven rows; nine: still seven (the rest scroll)."""
    p._open(b)
    b.py("_ball = bpy.data.objects['Ball']\n"
         "bpy.data.collections['Collection'].objects.link(_ball)\n"
         "bpy.data.collections['Parts'].objects.unlink(_ball)\n"
         "bpy.data.collections.remove(bpy.data.collections['Parts'])\n")
    p._row(b, "Ball")
    _shows_rows(b, 2)
    _more(b, 5)
    p._row(b, "Rock4")
    _shows_rows(b, 7)
    _more(b, 2, start=5)
    b.wait_until(lambda: len(b.py(OBJECTS)) == 9, what="nine objects")
    _shows_rows(b, 7)


test_the_list_grows_a_row_at_a_time_up_to_seven.style = s.SHARIT


def test_the_top_row_is_four_square_icon_buttons(b):
    """New Folder, Duplicate, Separate and Delete, found by their accessibility names, in that
    order, each a 38-point square (the rail glass note, 3: Touch's icon buttons; the kit widens
    the hit area to 44), with no words shown."""
    card = p._open(b)
    names = ["New Folder", "Duplicate", "Separate", "Delete"]
    buttons = [b.one(text=n, inside=card) for n in names]
    xs = [v.frame[0] for v in buttons]
    assert xs == sorted(xs), "not in the order %r (%r)" % (names, xs)
    for n, v in zip(names, buttons):
        x, y, w, h = v.frame
        assert w >= 38.0 and abs(w - h) < 0.5, "%s is %r" % (n, v.frame)
        assert not b.find(text=n, cls="UILabel", inside=card), "%s shows its name" % n


test_the_top_row_is_four_square_icon_buttons.style = s.SHARIT


def test_delete_sculpts_the_next_row_and_one_undo_brings_it_back(b):
    """The cube sculpted, Delete: the cube is gone and Ball (the object row under it) is sculpted;
    one Undo: the cube is back."""
    p._open(b)
    b.tap(p._row(b, "Cube"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Cube"], what="the cube sculpted")
    b.tap(b.wait_for(ident="sculpt.objects.delete"))
    b.wait_until(lambda: b.py(OBJECTS) == ["Ball"], what="the cube deleted (%r)" % b.py(OBJECTS))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted (%r)" % b.py(MODE))
    b.wait_gone(ident="sculpt.objects.row.Cube")
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(OBJECTS) == ["Ball", "Cube"], what="one Undo bringing the cube back")
    p._row(b, "Cube")


test_delete_sculpts_the_next_row_and_one_undo_brings_it_back.style = s.SHARIT


PAIR = (
    "import bmesh\n"
    "_me = bpy.data.meshes.new('Pair')\n"
    "_bm = bmesh.new()\n"
    "bmesh.ops.create_cube(_bm, size=0.5)\n"
    "_r = bmesh.ops.create_cube(_bm, size=0.5)\n"
    "bmesh.ops.translate(_bm, verts=_r['verts'], vec=(1.5, 0.0, 0.0))\n"
    "_bm.to_mesh(_me)\n"
    "_bm.free()\n"
    "_ob = bpy.data.objects.new('Pair', _me)\n"
    "_ob.location = (0.0, 2.5, 0.0)\n"
    "bpy.data.collections['Parts'].objects.link(_ob)\n"
    "bpy.ops.ed.undo_push(message='a joined object')\n")
IN_PARTS = "result = sorted(o.name for o in bpy.data.collections['Parts'].objects)"


def test_separate_puts_the_parts_under_it_and_one_undo_joins_them(b):
    """Pair (two cubes in one mesh, in Parts) sculpted, Separate: two objects in Parts, the new
    part's row right under Pair's; one Undo: Pair alone again, in one piece."""
    p._open(b)
    b.py(PAIR)
    b.tap(p._row(b, "Pair"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Pair"], what="Pair sculpted")
    b.tap(b.wait_for(ident="sculpt.objects.separate"))
    b.wait_until(lambda: len(b.py(IN_PARTS)) == 3, what="Pair in two parts (%r)" % b.py(IN_PARTS))
    part = [n for n in b.py(IN_PARTS) if n not in ("Ball", "Pair")][0]
    assert b.py("result = len(bpy.data.objects['Pair'].data.vertices)") == 8
    pair_y, part_y = p._row(b, "Pair").frame[1], p._row(b, part).frame[1]
    assert abs(part_y - (pair_y + _row_height(b))) < 1.5, "the part's row is not under Pair's (%r, %r)" % (
        pair_y, part_y)
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(IN_PARTS) == ["Ball", "Pair"], what="one Undo joining the parts")
    assert b.py("result = len(bpy.data.objects['Pair'].data.vertices)") == 16


test_separate_puts_the_parts_under_it_and_one_undo_joins_them.style = s.SHARIT


def test_separate_on_one_piece_does_nothing(b):
    p._open(b)
    b.tap(p._row(b, "Ball"))
    b.wait_until(lambda: b.py(MODE) == ["SCULPT", "Ball"], what="Ball sculpted")
    before = b.py(OBJECTS)
    b.tap(b.wait_for(ident="sculpt.objects.separate"))
    import time
    time.sleep(1.0)
    assert b.py(OBJECTS) == before, b.py(OBJECTS)


test_separate_on_one_piece_does_nothing.style = s.SHARIT


# ---- The rows' pictures (the user, 12-03: "a little render of the actual object", "the folders
# look like big folders", the rows a little thicker) ----

PREVIEW_SUM = ("import numpy\n"
               "_p = bpy.data.objects[%r].preview\n"
               "if _p is None or not _p.image_size[0]:\n"
               "    result = None\n"
               "else:\n"
               "    _a = numpy.empty(_p.image_size[0] * _p.image_size[1] * 4, dtype=numpy.float32)\n"
               "    _p.image_pixels_float.foreach_get(_a)\n"
               "    result = round(float(_a.sum()), 2)")


def _picture_in(b, row):
    """The picture view on a row: a square image view of 38 points within the row's height."""
    x, y, w, h = row.frame
    found = [v for v in b.find(cls="UIImageView")
             if abs(v.frame[2] - 38.0) < 1.0 and abs(v.frame[3] - 38.0) < 1.0 and
             y <= v.frame[1] + 19.0 <= y + h]
    assert found, "no 38-point picture on the row at %r" % (row.frame,)
    return found[0]


def test_rows_show_each_objects_own_render_and_big_folders(b):
    """A mesh row shows Blender's own preview of the object (its render), a folder a big folder,
    each 38 points in a 64-point row (`k_row_height`, 12-06); the picture follows the object's
    shape: after the Cube's mesh changes Blender renders it again (the panel asks once nothing
    modal runs)."""
    p._open(b)
    cube = p._row(b, "Cube")
    assert abs(cube.frame[3] - 64.0) < 1.5, "a row is %r high, not 64" % cube.frame[3]
    _picture_in(b, cube)
    _picture_in(b, p._folder(b, "Parts"))
    b.wait_until(lambda: b.py(PREVIEW_SUM % "Cube") is not None, timeout=15.0,
                 what="Blender's preview of the Cube")
    time.sleep(1.0)
    before = b.py(PREVIEW_SUM % "Cube")
    b.py("_me = bpy.data.objects['Cube'].data\n"
         "for _v in _me.vertices:\n"
         "    _v.co.z *= 0.25\n"
         "_me.update()\n"
         "bpy.ops.ed.undo_push(message='flattened')")
    b.wait_until(lambda: b.py(PREVIEW_SUM % "Cube") not in (None, before), timeout=20.0,
                 what="the Cube's preview made again for its new shape")


test_rows_show_each_objects_own_render_and_big_folders.style = s.SHARIT

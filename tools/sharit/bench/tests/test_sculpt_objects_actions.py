"""The actions the SHARiT style's Objects panel calls (`ED_sharit_sculpt.hh`: sculpt this
object, duplicate and sculpt the copy, combine one object into another, the eyes' rule; sculpt's
half of the user's order of 12-03, `notes/master-sharit-sculpt-ui-1203.md`).

They are reached by the development command (`sculpt_steps.native_command`, NOT A TOUCH) until
the Objects panel (editors) calls them; what they do is judged in Blender, and undo by the
style's own two-finger tap."""

import time

import sculpt_steps as s

MODE = "result = bpy.context.mode\n"


def _sculpt(b):
    s.ball(b, level=3)
    s.sculpt_mode(b)


# ---------------------------------------------------------------------- the Objects actions

SECOND = ("bpy.ops.object.mode_set(mode='OBJECT')\n"
          "_c = bpy.context.object\n"
          "bpy.ops.mesh.primitive_uv_sphere_add(location=(3.0, 0.0, 0.0))\n"
          "bpy.context.object.name = 'Sphere'\n"
          "_c.select_set(True)\n"
          "bpy.context.view_layer.objects.active = _c\n"
          "bpy.ops.object.mode_set(mode='SCULPT')\n" + s.UNDO_STEP % "two objects")

STATE = r'''
_vl = bpy.context.view_layer
_a = _vl.objects.active
result = {
  "active": _a.name if _a else None,
  "mode": bpy.context.mode,
  "selected": sorted(o.name for o in bpy.context.selected_objects),
  "hidden": sorted(o.name for o in _vl.objects if o.hide_get()),
  "shut": sorted(o.name for o in bpy.data.objects if o.get("sharit_objects_eye_off")),
  "objects": sorted(o.name for o in _vl.objects if o.type == 'MESH'),
  "verts": {o.name: len(o.data.vertices) for o in _vl.objects if o.type == 'MESH'},
  "shared": {o.name: o.data.users for o in _vl.objects if o.type == 'MESH'},
}
'''


def _two_objects(b):
    """The ball ("Cube", in Sculpt Mode) and a UV sphere ("Sphere") beside it."""
    _sculpt(b)
    s.run(b, SECOND)
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st
    assert st["objects"] == ["Cube", "Sphere"], st
    return st


def _cmd(b, cmd, **args):
    args["cmd"] = cmd
    s.native_command(b, args)
    time.sleep(0.4)


def test_sculpt_this_object_takes_sculpt_mode_to_it_and_undo_gives_it_back_sharit(b):
    """Sculpt this object: Sculpt Mode leaves the Cube and takes the Sphere, selected alone; one
    Undo (two-finger tap) and the Cube is sculpted again."""
    _two_objects(b)
    _cmd(b, "object_sculpt", name="Sphere")
    b.wait_until(lambda: b.py(STATE)["active"] == "Sphere", what="the Sphere sculpted")
    st = b.py(STATE)
    assert st["mode"] == "SCULPT" and st["selected"] == ["Sphere"], st
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["active"] == "Cube", timeout=6.0,
                 what="one Undo to give Sculpt Mode back to the Cube (%r)" % (b.py(STATE),))
    assert b.py(MODE) == "SCULPT", b.py(STATE)


def test_the_eye_of_the_object_being_sculpted_never_hides_it_sharit(b):
    """The eyes' rule: an object is hidden as its eye says, except the one being sculpted, which
    always shows (its eye stays shut, and it is hidden when Sculpt Mode goes to another)."""
    _two_objects(b)
    _cmd(b, "object_eye", name="Cube", shown=0)
    st = b.py(STATE)
    assert st["hidden"] == [] and st["shut"] == ["Cube"], st
    _cmd(b, "object_sculpt", name="Sphere")
    b.wait_until(lambda: b.py(STATE)["active"] == "Sphere", what="the Sphere sculpted")
    st = b.py(STATE)
    assert st["hidden"] == ["Cube"] and st["shut"] == ["Cube"], st
    _cmd(b, "object_sculpt", name="Cube")
    b.wait_until(lambda: b.py(STATE)["active"] == "Cube", what="the Cube sculpted again")
    st = b.py(STATE)
    assert st["hidden"] == [] and st["shut"] == ["Cube"] and st["mode"] == "SCULPT", st
    _cmd(b, "object_eye", name="Sphere", shown=0)
    assert b.py(STATE)["hidden"] == ["Sphere"], b.py(STATE)
    _cmd(b, "object_eye", name="Sphere", shown=1)
    st = b.py(STATE)
    assert st["hidden"] == [] and st["shut"] == ["Cube"], st


def test_duplicate_makes_a_copy_and_sculpts_it_and_one_undo_takes_it_away_sharit(b):
    """Duplicate: a full copy (its own mesh) is made and sculpted; one Undo and it is gone, the
    original sculpted again."""
    _two_objects(b)
    _cmd(b, "object_duplicate_and_sculpt", name="Cube")
    b.wait_until(lambda: len(b.py(STATE)["objects"]) == 3, what="a copy")
    st = b.py(STATE)
    copy = [n for n in st["objects"] if n not in ("Cube", "Sphere")][0]
    assert st["active"] == copy and st["mode"] == "SCULPT", st
    assert st["selected"] == [copy] and st["shared"][copy] == 1, st
    assert st["verts"][copy] == st["verts"]["Cube"], st
    assert s.undo_steps(b)[-1] == "Duplicate Objects", s.undo_steps(b)[-3:]
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: len(b.py(STATE)["objects"]) == 2, timeout=6.0,
                 what="one Undo to take the copy away")
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st


def test_combine_joins_one_object_into_another_in_one_undo_step_sharit(b):
    """Combine: the Sphere goes into the Cube (Blender's Join; the Cube keeps its name), which is
    then sculpted; one Undo brings the Sphere back and the Cube as it was."""
    st = _two_objects(b)
    cube, sphere = st["verts"]["Cube"], st["verts"]["Sphere"]
    _cmd(b, "object_combine", name="Sphere", into="Cube")
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Cube"], what="the Sphere joined")
    st = b.py(STATE)
    assert st["verts"]["Cube"] == cube + sphere, st
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st
    assert s.undo_steps(b)[-1] == "Join", s.undo_steps(b)[-3:]
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Cube", "Sphere"], timeout=6.0,
                 what="one Undo to bring the Sphere back")
    st = b.py(STATE)
    assert st["verts"]["Cube"] == cube, st
    assert st["mode"] == "SCULPT", st


def test_delete_takes_the_object_away_sculpts_the_next_and_one_undo_brings_it_back_sharit(b):
    """Delete (Blender's Delete, no confirmation): the Cube is gone and the next row's object, the
    Sphere, is sculpted; one Undo brings the Cube back, sculpted."""
    _two_objects(b)
    _cmd(b, "object_delete", name="Cube", next="Sphere")
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Sphere"], what="the Cube deleted")
    st = b.py(STATE)
    assert st["active"] == "Sphere" and st["mode"] == "SCULPT", st
    assert s.undo_steps(b)[-1] == "Delete", s.undo_steps(b)[-3:]
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Cube", "Sphere"], timeout=6.0,
                 what="one Undo to bring the Cube back")
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st


def test_delete_of_the_last_mesh_leaves_object_mode_sharit(b):
    """With no mesh left to sculpt, Delete leaves Object Mode; one Undo: the Cube back, sculpted."""
    _sculpt(b)
    _cmd(b, "object_delete", name="Cube")
    b.wait_until(lambda: b.py(STATE)["objects"] == [], what="the Cube deleted")
    assert b.py(MODE) == "OBJECT", b.py(STATE)
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Cube"], timeout=6.0,
                 what="one Undo to bring the Cube back")
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st


# Two loose parts in one object, a Multires modifier (two levels) on it, and a stroke's detail:
# what the manual's Separate, By Loose Parts, takes apart. Read in world space, evaluated.
TWO_PARTS = ("if bpy.context.object and bpy.context.object.mode != 'OBJECT':\n"
             "    bpy.ops.object.mode_set(mode='OBJECT')\n"
             "for _o in list(bpy.data.objects):\n"
             "    bpy.data.objects.remove(_o)\n"
             "bpy.ops.mesh.primitive_cube_add(location=(-1.5, 0.0, 0.0))\n"
             "_a = bpy.context.object\n"
             "bpy.ops.mesh.primitive_cube_add(location=(1.5, 0.0, 0.0))\n"
             "_a.select_set(True)\n"
             "bpy.context.view_layer.objects.active = _a\n"
             "bpy.ops.object.join()\n"
             "_a.name = 'Cube'\n"
             "_m = _a.modifiers.new('Multires', 'MULTIRES')\n"
             "for _ in range(2):\n"
             "    bpy.ops.object.multires_subdivide(modifier=_m.name, mode='CATMULL_CLARK')\n"
             + s.FRONT_VIEW % 9.0 +
             "bpy.ops.object.mode_set(mode='SCULPT')\n" + s.UNDO_STEP % "two parts")

OBJECT_MODE = "bpy.ops.object.mode_set(mode='OBJECT')\n"

SHAPES = r'''
_dg = bpy.context.evaluated_depsgraph_get()
_out = {}
for _o in bpy.context.view_layer.objects:
    if _o.type != 'MESH':
        continue
    _e = _o.evaluated_get(_dg)
    _me = _e.to_mesh()
    _m = next((m for m in _o.modifiers if m.type == 'MULTIRES'), None)
    _out[_o.name] = {
        "levels": [_m.total_levels, _m.sculpt_levels] if _m else None,
        "base_verts": len(_o.data.vertices),
        "co": sorted(tuple(round(c, 3) for c in (_o.matrix_world @ v.co)) for v in _me.vertices),
    }
    _e.to_mesh_clear()
result = _out
'''


def _all_points(shapes):
    return sorted(p for part in shapes.values() for p in map(tuple, part["co"]))


def _moved(before, after):
    """How the points of `after` differ from those of `before` (both all parts, sorted)."""
    a, b = _all_points(before), _all_points(after)
    if len(a) != len(b):
        return {"points": (len(a), len(b))}
    far = [max(abs(x - y) for x, y in zip(p, q)) for p, q in zip(a, b)]
    return {"points": len(a), "differ": sum(1 for d in far if d > 0.0015), "max": max(far)}


def _two_parts_stroked(b):
    """The two-part Multires object with a stroke on its left cube; its shapes before."""
    s.object_start(b)
    s.run(b, TWO_PARTS)
    assert s.levels(b) == [2, 2, 2], s.levels(b)
    s.brush(b, "Draw")
    s.snap(b)
    s.stroke(b, (-2.0, 0.3), (-1.0, 0.3), pressure=1.0)  # (across the left cube's front)
    # (A few of the 196 points of level 2 move, by up to about 0.04: detail the points' check,
    # to a thousandth, would see lost.)
    assert s.diff(b)["moved"] > 0 and s.diff(b)["max"] > 0.01, s.diff(b)
    before = b.py(SHAPES)
    assert list(before) == ["Cube"], list(before)
    return before


def _separate(b):
    _cmd(b, "object_separate", name="Cube")
    b.wait_until(lambda: len(b.py(STATE)["objects"]) == 2, what="two objects")
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT" and st["selected"] == ["Cube"], st
    assert s.undo_steps(b)[-1] == "Separate", s.undo_steps(b)[-3:]
    return st


def test_separate_takes_a_joined_object_apart_and_one_undo_puts_it_back_sharit(b):
    """Separate, By Loose Parts (Blender's manual): two cubes joined into one Multires object
    come apart into two objects of 8 base vertices each; the Cube keeps its name and is
    sculpted; the other part can be sculpted. Back on the Cube, one Undo puts the one object
    back, sculpted, its surface where it was."""
    before = _two_parts_stroked(b)
    st = _separate(b)
    for name, part in b.py(SHAPES).items():
        assert part["base_verts"] == 8, (name, part["base_verts"])
    other = [n for n in st["objects"] if n != "Cube"][0]
    _cmd(b, "object_sculpt", name=other)
    b.wait_until(lambda: b.py(STATE)["active"] == other, what="the other part sculpted")
    assert b.py(MODE) == "SCULPT", b.py(STATE)
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["active"] == "Cube", timeout=6.0, what="back on the Cube")
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: b.py(STATE)["objects"] == ["Cube"], timeout=6.0,
                 what="one Undo to put the one object back")
    st = b.py(STATE)
    assert st["active"] == "Cube" and st["mode"] == "SCULPT", st
    assert _all_points(b.py(SHAPES)) == _all_points(before)


def test_separate_keeps_each_parts_levels_and_detail_sharit(b):
    """After Separate each part has the original's Multires levels (its count and the level
    sculpted), and the surface (every evaluated point, the stroke's detail with it) is where it
    was. (Blender's own Separate leaves the new parts at level 0: probe 12-03,
    `notes/sculpt-probe-separate-multires-1203.out`.)"""
    _two_parts_stroked(b)
    # (Read in Object Mode, where the Multires is evaluated at its level; in Sculpt Mode the
    # evaluated mesh read is the base one.)
    s.run(b, OBJECT_MODE)
    before = b.py(SHAPES)
    assert len(before["Cube"]["co"]) == 2 * 98, len(before["Cube"]["co"])
    s.run(b, "bpy.ops.object.mode_set(mode='SCULPT')\n" + s.UNDO_STEP % "read")
    _separate(b)
    s.run(b, OBJECT_MODE)
    after = b.py(SHAPES)
    for name, part in after.items():
        assert part["levels"] == before["Cube"]["levels"] == [2, 2], (name, part["levels"])
    assert _all_points(after) == _all_points(before), ("the surface moved in the Separate",
                                                       _moved(before, after))


def test_separate_of_an_object_in_one_piece_does_nothing_sharit(b):
    """An object in one piece: Separate changes nothing and pushes no undo step."""
    _sculpt(b)
    steps = s.undo_steps(b)
    _cmd(b, "object_separate", name="Cube")
    st = b.py(STATE)
    assert st["objects"] == ["Cube"] and st["mode"] == "SCULPT", st
    assert s.undo_steps(b) == steps, s.undo_steps(b)[-3:]


for _name, _fn in list(globals().items()):
    if _name.startswith("test_"):
        _fn.style = s.SHARIT


def test_a_folder_made_in_sculpt_mode_after_a_stroke_undoes_in_one_step_sharit(b):
    """`undo_push_scene_change` (the master's rule: one tap's change outside the sculpted mesh):
    in Sculpt Mode after a stroke, New Folder, then one Undo (two-finger tap): the folder is gone,
    the stroke stays, Sculpt Mode stays. (Pushed with Blender's plain push, that Undo did nothing:
    interface measured it, 12-03.)"""
    s.ball(b, level=5)
    s.sculpt_mode(b)
    s.brush(b, "Draw")
    s.snap(b)
    s.stroke(b, (-0.3, 0.0), (0.3, 0.0), pressure=1.0)
    stroke = s.diff(b)
    assert stroke["moved"] > 5, stroke
    has = "result = 'Folder' in bpy.data.collections\n"
    _cmd(b, "scene_change_new_collection", name="Folder")
    b.wait_until(lambda: b.py(has), what="the folder made")
    assert s.undo_steps(b)[-1] == "New Folder", s.undo_steps(b)[-3:]
    s.undo(b, s.SHARIT)
    b.wait_until(lambda: not b.py(has), timeout=6.0, what="one Undo to take the folder away")
    assert b.py(MODE) == "SCULPT", b.py(MODE)
    assert s.diff(b)["moved"] == stroke["moved"], (s.diff(b), stroke)


test_a_folder_made_in_sculpt_mode_after_a_stroke_undoes_in_one_step_sharit.style = s.SHARIT

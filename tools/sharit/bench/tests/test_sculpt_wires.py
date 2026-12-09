# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Wires (the wireframe overlay) on a dense mesh in Sculpt Mode, drawn in -=S=-'s own frame:
dense quads, and since 12-06 dense meshes with triangles or n-gons too (plan decision 39, the
user's answer to the 11-23 question: "for this lets always go with faster!").

Judged against Blender's own path (the control: `sharit_sculpt_wires_dense_off_` "on" leaves
dense meshes' wires to it) by the app's own picture of its window. A path's wires are the cells
(3 x 3 pixels) the overlay changes when it is turned on. A wire of one path with none of the
other's within a cell (3 pixels) is missing or wrong: those, both ways, as a share of Blender's
wires, at most 10% for quads and 12% for triangles and n-gons (the user's option (a), 12-06: their
lines come out a touch lighter than Blender's, no edge missing). A paler line still counts as a
line (a change of 16 in a channel); the frame must draw at least half as many wire cells."""

import os
import time

import sculpt_steps as s

AREA = ("_w = bpy.context.window\n"
        "_a = max((a for a in _w.screen.areas if a.type == 'VIEW_3D'), key=lambda a: a.width * a.height)\n"
        "_sp = _a.spaces.active\n")

WIRES = AREA + "_sp.overlay.show_overlays = True\n_sp.overlay.show_wireframes = %r\n"

# The ball's top triangulated and its bottom's faces merged in pairs into n-gons: a dense mesh
# with triangles, quads and n-gons.
MIXED = ("import bmesh\n"
         "_me = bpy.context.object.data\n"
         "_bm = bmesh.new()\n"
         "_bm.from_mesh(_me)\n"
         "bmesh.ops.triangulate(_bm, faces=[f for f in _bm.faces if f.calc_center_median().z > 0.45])\n"
         "_bm.edges.ensure_lookup_table()\n"
         "_low = [e for e in _bm.edges if e.calc_length() > 0 and len(e.link_faces) == 2 and\n"
         "        all(f.calc_center_median().z < -0.45 for f in e.link_faces) and\n"
         "        abs(e.verts[0].co.z - e.verts[1].co.z) > 1e-4]\n"
         "bmesh.ops.dissolve_edges(_bm, edges=_low[::4])\n"
         "_bm.to_mesh(_me)\n"
         "_bm.free()\n"
         "_me.update()\n"
         "result = [len([p for p in _me.polygons if p.loop_total == n]) for n in (3, 4)] + "
         "[len([p for p in _me.polygons if p.loop_total > 4])]\n")

NOTE = os.path.expanduser("~/Developer/sharit_parallel/notes/sculpt-wires-1207.txt")


def _switch(b, on):
    """The control: `sharit_sculpt_wires_dense_off_` "on": dense meshes' wires on Blender's
    path."""
    name = "sharit_sculpt_wires_dense_off_%d" % int(time.time() * 1000)
    b._write(os.path.join(b.docs, name), "on" if on else "off")
    time.sleep(2.6)  # The switches are read again within about 2.5 s.


def _frame(b):
    """The app's next frame after the view is tagged, once two in a row agree: (path, fallback)."""
    last = None
    for _ in range(8):
        b.py(AREA + "_a.tag_redraw()\n")
        time.sleep(0.3)
        f = b.py("import _sharit_frame\nresult = _sharit_frame.finish()\n")
        now = (f.get("path"), f.get("fallback"))
        if now == last:
            return now
        last = now
    return last


def _rgb(picture, x, y):
    w, h, rows, bpp, bpc = picture
    row = rows[y]
    return (row[x * bpp], row[x * bpp + bpc], row[x * bpp + 2 * bpc])


def _cells(p, q, step=3, tol=16):
    """The cells (step x step pixels) where two pictures differ by more than `tol` in a
    channel."""
    w, h = min(p[0], q[0]), min(p[1], q[1])
    out = set()
    for y in range(0, h, step):
        for x in range(0, w, step):
            a, c = _rgb(p, x, y), _rgb(q, x, y)
            if max(abs(a[i] - c[i]) for i in range(3)) > tol:
                out.add((x // step, y // step))
    return out


def _alone(cells, others):
    """The cells of `cells` with none of `others` within one cell."""
    return {c for c in cells if not any((c[0] + dx, c[1] + dy) in others
                                        for dx in (-1, 0, 1) for dy in (-1, 0, 1))}


def _pictures(b, name):
    """{control: (path with the wires on, picture off, picture on)}."""
    out = {}
    for control in (False, True):
        _switch(b, control)
        tag = "wires_%s_%s" % (name, "blender" if control else "frame")
        b.py(WIRES % False)
        _frame(b)
        off = b.picture(tag + "_off")
        b.py(WIRES % True)
        path = _frame(b)
        on = b.picture(tag + "_on")
        b.py(WIRES % False)
        out[control] = (path, off, on)
    _switch(b, False)
    return out


def _set_up(b, mixed):
    s.ball(b, level=6)
    counts = None
    if mixed:
        counts = s.run(b, MIXED + s.UNDO_STEP % "mixed faces")
        assert counts[0] > 1000 and counts[2] > 100, "not a mixed mesh: %r (tris, quads, n-gons)" % counts
    s.sculpt_mode(b)
    b.py("bpy.context.tool_settings.sculpt.show_brush = False\n")
    return counts


def _judge(b, name, mixed, limit):
    counts = _set_up(b, mixed)
    try:
        pics = _pictures(b, name)
    finally:
        b.py(WIRES % False + "bpy.context.tool_settings.sculpt.show_brush = True\n")
    path, f_off, f_on = pics[False]
    blender_path, b_off, b_on = pics[True]
    assert path[0] == "sharit", "%s: with the wires on the frame handed the view back (%r)" % (name, path)
    assert blender_path[0] != "sharit", "%s: the control didn't give Blender's path" % name
    wires = _cells(b_off, b_on)
    assert len(wires) > 500, "%s: Blender's wires changed only %d cells" % (name, len(wires))
    # Only around the mesh (the box of Blender's wires, four cells more): a change elsewhere on
    # the screen between the two pictures (once, 1,529 cells of something) is not the wires'.
    x0, x1 = min(c[0] for c in wires) - 4, max(c[0] for c in wires) + 4
    y0, y1 = min(c[1] for c in wires) - 4, max(c[1] for c in wires) + 4
    ours = {c for c in _cells(f_off, f_on) if x0 <= c[0] <= x1 and y0 <= c[1] <= y1}
    missing = _alone(wires, ours)
    extra = _alone(ours, wires)
    share = (len(missing) + len(extra)) / float(len(wires))
    line = ("%s %s: Blender's wires %d cells, the frame's %d; missing %d, extra %d: %.1f%% "
            "(limit %d%%)%s" % (
                time.strftime("%m-%d %H:%M"), name, len(wires), len(ours), len(missing), len(extra),
                share * 100.0, int(limit * 100),
                "" if counts is None else " (tris, quads, n-gons %r)" % (counts,)))
    with open(NOTE, "a") as f:
        f.write(line + "\n")
    assert share <= limit, line
    assert len(ours) >= 0.5 * len(wires), "the frame drew too few wires: " + line


def test_dense_quads_wires_are_drawn_in_the_frame_as_blenders(b):
    _judge(b, "quads", mixed=False, limit=0.10)


def test_dense_triangles_and_ngons_wires_are_drawn_in_the_frame_as_blenders(b):
    _judge(b, "mixed", mixed=True, limit=0.12)


def test_wires_orbit_times_on_a_mixed_dense_mesh(b):
    """The numbers (decision 39 asks for them): still and orbit with the wires on, -=S=-'s
    frame against Blender's path (the control), on the mixed mesh."""
    _set_up(b, mixed=True)
    out = {}
    try:
        b.py(WIRES % True)
        for control in (False, True):
            _switch(b, control)
            out["blender" if control else "frame"] = s.frame_times(b)
    finally:
        _switch(b, False)
        b.py(WIRES % False + "bpy.context.tool_settings.sculpt.show_brush = True\n")
    with open(NOTE, "a") as f:
        f.write("%s orbit with wires, mixed mesh: %r\n" % (time.strftime("%m-%d %H:%M"), out))
    orbit = out["frame"]["orbit"]
    assert orbit["paths"].get("sharit") == orbit["frames"], "the frame didn't draw the orbit: %r" % orbit
    assert "sharit" not in out["blender"]["orbit"]["paths"], "the control didn't give Blender's path"


for _fn in (test_dense_quads_wires_are_drawn_in_the_frame_as_blenders,
            test_dense_triangles_and_ngons_wires_are_drawn_in_the_frame_as_blenders,
            test_wires_orbit_times_on_a_mixed_dense_mesh):
    _fn.style = s.SHARIT

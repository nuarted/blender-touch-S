# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
How a node tree comes into view in Touch (the node canvas's framing).

- The canvas has views of its own along its top: the tool strip (Select, Cut Links...) and the
  path label ("Cube > Cube > Material"). A tree that comes up, and a tree framed (Frame All, the
  two-finger double tap), leaves their height free: no node starts under them. Seen 11-29:
  Shading opened with the strip over Principled BSDF's title and the label over Material
  Output's corner.
- A tree the editor has shown before comes back as the user left it, zoomed in too (the canvas
  keeps the tree's view as Blender's own draw does): it is framed again only when none of its
  nodes is in the view at all. (A tree shown for the first time is
  framed when none of its nodes is WHOLE in the view.)
"""

import time

import workspace_steps as steps

SEGMENT = "SKSegmentView"

NODE_AREA = """
_a = [a for a in bpy.context.window.screen.areas if a.type == 'NODE_EDITOR' and a.x >= 0][0]
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
_t = _a.spaces.active.edit_tree
"""

# The view: the tree's name, and the view rectangle's left, bottom, width and height.
VIEW = NODE_AREA + """
_x0, _y0 = _r.view2d.region_to_view(0, 0)
_x1, _y1 = _r.view2d.region_to_view(_r.width, _r.height)
result = [_t.name if _t else None, _x0, _y0, _x1 - _x0, _y1 - _y0]
"""

# Every node of the edited tree: (pixels of it outside the canvas on its worst side, whether any
# of it is inside the canvas).
NODES_IN_VIEW = NODE_AREA + """
_s = bpy.context.preferences.system.ui_scale
result = {}
for _n in _t.nodes:
    _x0, _y1 = _r.view2d.view_to_region(_n.location.x * _s, _n.location.y * _s, clip=False)
    _x1, _y0 = _r.view2d.view_to_region(_n.location.x * _s + _n.dimensions.x,
                                        _n.location.y * _s - _n.dimensions.y, clip=False)
    result[_n.name] = [max(0 - _x0, _x1 - _r.width, 0 - _y0, _y1 - _r.height, 0),
                       _x1 > 0 and _x0 < _r.width and _y1 > 0 and _y0 < _r.height]
"""

# Two cubes with a Geometry Nodes tree each (both pass the cube through, so both can be tapped in
# the 3D view): "Tall" has a node with many rows about the tree's origin and its Group Input and
# Output far to the sides; "Small" two small nodes.
TWO_TREES = """
import bpy
def _tree(name):
    g = bpy.data.node_groups.new(name, "GeometryNodeTree")
    g.interface.new_socket("Geometry", in_out='INPUT', socket_type='NodeSocketGeometry')
    g.interface.new_socket("Geometry", in_out='OUTPUT', socket_type='NodeSocketGeometry')
    return g
_a = bpy.context.object
_g = _tree("Tall")
_i = _g.nodes.new("NodeGroupInput"); _i.location = (-1400, 0)
_u = _g.nodes.new("NodeGroupOutput"); _u.location = (1400, 0)
_d = _g.nodes.new("GeometryNodeDistributePointsOnFaces"); _d.location = (-90, 160)
_g.links.new(_i.outputs[0], _d.inputs[0]); _g.links.new(_i.outputs[0], _u.inputs[0])
_m = _a.modifiers.new("GeometryNodes", "NODES"); _m.node_group = _g
bpy.ops.mesh.primitive_cube_add(location=(3.0, 0.0, 0.0))
_b = bpy.context.object
_b.name = "Other"
_h = _tree("Small")
_n = _h.nodes.new("NodeGroupInput"); _n.location = (-260, 40)
_o = _h.nodes.new("NodeGroupOutput"); _o.location = (-70, 40)
_h.links.new(_n.outputs[0], _o.inputs[0])
_m = _b.modifiers.new("GeometryNodes", "NODES"); _m.node_group = _h
bpy.context.view_layer.objects.active = _a
_b.select_set(False); _a.select_set(True)
"""


def _open_drawer(b):
    if b.one(text="Drawer", cls="SKToggleButton").get("v") != "1":
        steps.toggle(b, "Drawer")


def _meet(a, c):
    """Two frames (x, y, w, h) with a part in common."""
    return a[0] < c[0] + c[2] and c[0] < a[0] + a[2] and a[1] < c[1] + c[3] and c[1] < a[1] + a[3]


def _top_views(b):
    """The node canvas's own views along its top: the tool strip and the path label's capsule
    (the label's own frame, a little grown: its capsule is not a view of its own class)."""
    views = b.views()
    segment = b.one(text="Cut Links", cls=SEGMENT, refresh=False)
    strip = [v for v in b.find(cls="SKSegmentedControl", refresh=False)
             if b._is_inside(segment, v, views)][0]
    found = {"the tool strip": tuple(strip.frame)}
    canvas_top = strip.frame[1] - 16.0
    for v in b.find(cls="UILabel", refresh=False):
        if "›" in (v.text or "") and v.frame[1] < canvas_top + 80.0 and v.frame[1] >= canvas_top:
            x, y, w, h = v.frame
            found["the path label"] = (x - 12.0, y - 8.0, w + 24.0, h + 16.0)
    return found


def _covered(b):
    """The nodes whose header a view along the canvas's top lies over: [(node, view)]."""
    tops = _top_views(b)
    out = []
    for item in b.canvas_items("NODE_EDITOR"):
        if not item["label"].startswith("Node "):
            continue
        for name, frame in tops.items():
            if _meet(tuple(item["frame"]), frame):
                out.append((item["label"], name))
    return out


def test_shading_opens_with_no_node_under_the_strip_or_the_label(b):
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    time.sleep(1.2)
    assert "the path label" in _top_views(b), "no path label on the canvas"
    labels = [i["label"] for i in b.canvas_items("NODE_EDITOR")]
    assert "Node Principled BSDF" in labels and "Node Material Output" in labels, labels
    assert _covered(b) == [], "under the canvas's own views: %r" % _covered(b)


def test_a_new_geometry_nodes_tree_has_no_node_under_the_strip(b):
    """The tree New makes is framed (its saved view shows neither node whole): the framing
    leaves the strip's height free and still shows both nodes whole."""
    steps.switch_workspace(b, "Geometry Nodes")
    _open_drawer(b)
    b.tap(b.one(text="New Node Tree", cls="SKButton", inside=b.one(ident="drawer.bar")))
    b.tap(b.wait_at_rest(text="New", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py(VIEW)[0] == "Geometry Nodes", what="the new tree in the editor")
    time.sleep(1.2)
    assert _covered(b) == [], "under the canvas's own views: %r" % _covered(b)
    cut = b.py(NODES_IN_VIEW)
    assert all(v[0] == 0 for v in cut.values()), "cut off by the canvas's edge: %r" % cut


def test_frame_all_by_two_fingers_leaves_the_strip_and_the_label_free(b):
    """Shading: the canvas panned so the nodes lie under the strip, then a double tap with two
    fingers (Frame All): every node whole in the canvas, and none under the strip or label."""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    time.sleep(1.0)
    strip = _top_views(b)["the tool strip"]
    x = strip[0] + strip[2] + 420.0
    y = strip[1] + 220.0
    b.two_finger_drag((x, y), (x, y - 60.0))
    time.sleep(0.5)
    b.touch([(0, 1, "b", x - 30.0, y), (0, 2, "b", x + 30.0, y),
             (60, 1, "e", x - 30.0, y), (60, 2, "e", x + 30.0, y),
             (170, 1, "b", x - 30.0, y), (170, 2, "b", x + 30.0, y),
             (230, 1, "e", x - 30.0, y), (230, 2, "e", x + 30.0, y)])
    time.sleep(1.5)
    cut = b.py(NODES_IN_VIEW)
    assert all(v[0] == 0 for v in cut.values()), "Frame All left a node cut off: %r" % cut
    assert _covered(b) == [], "under the canvas's own views after Frame All: %r" % _covered(b)


def _select_by_touch(b, name, where):
    b.tap(b.world_point(where))
    b.wait_until(lambda: b.py("result = bpy.context.view_layer.objects.active.name") == name,
                 what="%s the active object" % name)
    time.sleep(0.8)


def test_a_tree_shown_before_comes_back_as_it_was_left_zoomed_in(b):
    """The tall node zoomed in on (none of the tree's nodes whole in the canvas, that one in it);
    another object selected in the 3D view (its tree shows), then the first again: its tree is
    back as it was left, not framed anew. (Until 11-29 it came back at the middle of its nodes: the
    native canvas did not keep the tree's view as Blender's draw does.)"""
    b.py(TWO_TREES)
    steps.switch_workspace(b, "Geometry Nodes")
    _open_drawer(b)
    b.wait_until(lambda: b.py(VIEW)[0] == "Tall", what="the first object's tree")
    time.sleep(1.2)
    tall = b.canvas_item("NODE_EDITOR", "Node Distribute Points on Faces")
    cx = tall["frame"][0] + tall["frame"][2] / 2.0
    cy = tall["center"][1] + 90.0
    for _ in range(3):
        b.pinch((cx, cy), 80.0, 300.0, ms=500)
        time.sleep(0.4)
        nodes = b.py(NODES_IN_VIEW)
        if all(v[0] > 0 for v in nodes.values()):
            break
    nodes = b.py(NODES_IN_VIEW)
    assert all(v[0] > 0 for v in nodes.values()), "a node is still whole in the view: %r" % nodes
    assert nodes["Distribute Points on Faces"][1], "the tall node left the view: %r" % nodes
    left = b.py(VIEW)
    _select_by_touch(b, "Other", (3.0, 0.0, 0.0))
    b.wait_until(lambda: b.py(VIEW)[0] == "Small", what="the other object's tree")
    time.sleep(1.0)
    _select_by_touch(b, "Cube", (0.0, 0.0, 0.0))
    b.wait_until(lambda: b.py(VIEW)[0] == "Tall", what="the first object's tree again")
    time.sleep(1.5)
    back = b.py(VIEW)
    nodes = b.py(NODES_IN_VIEW)
    assert nodes["Distribute Points on Faces"][1], "the tall node is out of the view: %r" % nodes
    # Blender keeps a tree's view (`view_center`, `view_width`; SHARiT's canvas keeps them as
    # Blender's draw does): back, the view is where it was left, at its zoom, not framed anew.
    centre = lambda v: (v[1] + v[3] / 2.0, v[2] + v[4] / 2.0)
    (lx, ly), (bx, by) = centre(left), centre(back)
    assert abs(bx - lx) <= 20.0 and abs(by - ly) <= 20.0 and abs(back[3] - left[3]) <= 20.0, \
        "the tree did not come back as left: the view was %r, is %r" % (left, back)


def test_a_tree_shown_before_is_framed_when_none_of_it_is_in_the_view(b):
    """The same, with the first tree's view panned off its nodes before the other object is
    selected: back, with nothing of it in the view, the tree is framed."""
    b.py(TWO_TREES)
    steps.switch_workspace(b, "Geometry Nodes")
    _open_drawer(b)
    b.wait_until(lambda: b.py(VIEW)[0] == "Tall", what="the first object's tree")
    time.sleep(1.2)
    strip = _top_views(b)["the tool strip"]
    x, y = strip[0] + strip[2] + 300.0, strip[1] + 200.0
    for _ in range(6):
        b.two_finger_drag((x, y + 100.0), (x, y - 160.0))
        if not any(v[1] for v in b.py(NODES_IN_VIEW).values()):
            break
    assert not any(v[1] for v in b.py(NODES_IN_VIEW).values()), b.py(NODES_IN_VIEW)
    _select_by_touch(b, "Other", (3.0, 0.0, 0.0))
    b.wait_until(lambda: b.py(VIEW)[0] == "Small", what="the other object's tree")
    time.sleep(1.0)
    _select_by_touch(b, "Cube", (0.0, 0.0, 0.0))
    b.wait_until(lambda: b.py(VIEW)[0] == "Tall", what="the first object's tree again")
    time.sleep(1.5)
    nodes = b.py(NODES_IN_VIEW)
    assert any(v[1] for v in nodes.values()), "the tree came back with nothing in the view: %r" % nodes


def _strip_shows(b):
    found = b.find(text="Cut Links", cls=SEGMENT)
    return bool(found) and found[0].frame[2] > 0


def test_the_tool_strip_shows_after_full_screen_the_drawer_and_another_workspace(b):
    """Shading: the strip shows on the Shader Editor put full screen from the Editors list, in the
    drawer after Exit Full Screen, after the drawer closed and opened, and after another workspace
    and back. (Until 11-30 the strip was placed once per region: a closed drawer's canvas host
    goes, the host made when it opens again started with no strip, and the strip never came back;
    this test failed at "the drawer closed and opened" on that build. Once in three it was also
    missing on opening Geometry Nodes: a freed region's address reused by a new one.)"""
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    b.wait_until(lambda: _strip_shows(b), what="the tool strip in the drawer")
    steps.full_screen(b, "Shader Editor")
    b.wait_until(lambda: _strip_shows(b), what="the tool strip on the editor full screen")
    steps.full_screen_back(b)
    _open_drawer(b)
    b.wait_until(lambda: _strip_shows(b), what="the tool strip in the drawer after full screen")
    steps.toggle(b, "Drawer")
    time.sleep(0.8)
    steps.toggle(b, "Drawer")
    b.wait_until(lambda: _strip_shows(b), what="the tool strip after the drawer closed and opened")
    steps.switch_workspace(b, "Layout")
    steps.switch_workspace(b, "Shading")
    _open_drawer(b)
    b.wait_until(lambda: _strip_shows(b), what="the tool strip after another workspace and back")

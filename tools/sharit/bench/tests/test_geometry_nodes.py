# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""
Geometry Nodes by touch (the user, 11-28: "geometry nodes are too hard to use").

Every step a person takes in the node editor, done with real touches in the Geometry Nodes
workspace and read back from Blender. The scene is set up through Python; nothing under test is.
The node editor is put full screen from the Editors list (where it has its native header).
"""

import time

import workspace_steps as steps

ROW = "SKOverlayRowCell"

# The cube with a Geometry Nodes modifier: Group Input -> Group Output, as Blender's New makes it.
TREE = """
_o = bpy.context.object
_g = bpy.data.node_groups.new("Geometry Nodes", "GeometryNodeTree")
_g.interface.new_socket("Geometry", in_out='INPUT', socket_type='NodeSocketGeometry')
_g.interface.new_socket("Geometry", in_out='OUTPUT', socket_type='NodeSocketGeometry')
_i = _g.nodes.new("NodeGroupInput"); _i.location = (-340, 0)
_u = _g.nodes.new("NodeGroupOutput"); _u.location = (200, 0)
_g.links.new(_i.outputs[0], _u.inputs[0])
_m = _o.modifiers.new("GeometryNodes", "NODES"); _m.node_group = _g
"""

NODE_AREA = """
_a = [a for a in bpy.context.window.screen.areas if a.type == 'NODE_EDITOR' and a.x >= 0][0]
_r = [r for r in _a.regions if r.type == 'WINDOW'][0]
_t = _a.spaces.active.edit_tree
"""

NODES = "result = [n.bl_idname for n in bpy.context.object.modifiers[0].node_group.nodes]"
TREES = "result = [m.node_group.name if m.node_group else None for m in bpy.context.object.modifiers]"

# Every node of the edited tree: how much of it is outside the canvas (region pixels, 0: whole).
NODES_CUT = NODE_AREA + """
_s = bpy.context.preferences.system.ui_scale
result = {}
for _n in _t.nodes:
    _x0, _y1 = _r.view2d.view_to_region(_n.location.x * _s, _n.location.y * _s, clip=False)
    _x1, _y0 = _r.view2d.view_to_region(_n.location.x * _s + _n.dimensions.x,
                                        _n.location.y * _s - _n.dimensions.y, clip=False)
    result[_n.name] = max(0 - _x0, _x1 - _r.width, 0 - _y0, _y1 - _r.height, 0)
"""


def open_node_editor(b, setup=TREE):
    """The Geometry Nodes workspace with its node editor full screen."""
    if setup:
        b.py(setup)
    steps.switch_workspace(b, "Geometry Nodes")
    # (The workspace opens with the node editor in the drawer; full screen it has its native
    # header, which these tests use. The drawer is closed so the editor has the whole canvas.)
    if b.one(text="Drawer", cls="SKToggleButton").get("v") == "1":
        steps.toggle(b, "Drawer")
    steps.full_screen(b, "Geometry Node Editor")
    b.wait_for(ident="header:tree")


def _sheet_row(b, text):
    """A row of the Add sheet (tables of Blender's Add menu, one pushed over the other): the
    row a finger can reach, once it has been at rest for half a second. (UIKit takes no touches
    while a sheet or a pushed list is still arriving, and nobody taps a row sooner than that.)"""
    end = time.time() + 8.0
    last, still = None, 0
    while True:
        rows = [v for v in b.find(text=text, cls="UILabel") if v.reachable and
                any(b._is_inside(v, t, b.views(refresh=False))
                    for t in b.find(cls="UITableView", refresh=False))]
        frame = rows[0]["f"] if rows else None
        still = still + 1 if (frame is not None and frame == last) else 0
        if still >= 3:
            return rows[0]
        last = frame
        assert time.time() < end, "no row %r in the Add sheet that a touch reaches" % text
        time.sleep(0.17)


def test_new_makes_a_tree_with_both_nodes_in_sight(b):
    """Seen 11-28: the new tree came up so large that Group Input and Group Output were both cut
    off at the canvas's edges (Blender's saved view meets SHARiT's interface scale)."""
    open_node_editor(b, setup=None)
    assert b.py(TREES) == []
    b.tap(b.one(text="New Node Tree", cls="SKButton", inside=b.one(ident="header:geometry")))
    b.tap(b.wait_at_rest(text="New", cls=ROW))
    b.wait_until(lambda: b.py(TREES) == ["Geometry Nodes"], what="the modifier with its new tree")
    assert b.py(NODES) == ["NodeGroupInput", "NodeGroupOutput"]
    time.sleep(1.0)
    cut = b.py(NODES_CUT)
    assert max(cut.values()) == 0, "cut off by the canvas's edge (pixels): %r" % cut
    labels = [i["label"] for i in b.canvas_items("NODE_EDITOR")]
    assert "Node Group Input" in labels and "Node Group Output" in labels, labels


def test_the_add_button_adds_a_node(b):
    """Seen 11-28: the Add sheet opened under the canvas, unseen and out of reach."""
    open_node_editor(b)
    b.tap(b.one(text="Add", cls="SKButton", inside=b.one(ident="header:tree")))
    b.tap(_sheet_row(b, "Mesh"))
    b.tap(_sheet_row(b, "Primitives"))
    b.tap(_sheet_row(b, "Cube"))
    b.wait_until(lambda: "GeometryNodeMeshCube" in b.py(NODES), what="the Cube node")
    b.wait_gone(cls="UITableView")
    # It is on the canvas, whole, and it stays where it was put (no move left running).
    time.sleep(0.6)
    cut = b.py(NODES_CUT)
    assert cut["Cube"] == 0, "the new node is cut off by the canvas's edge: %r" % cut
    where = b.py("result = list(bpy.context.object.modifiers[0].node_group.nodes['Cube'].location)")
    b.tap(b.canvas_item("NODE_EDITOR", "Node Group Output")["center"])
    assert b.py("result = list(bpy.context.object.modifiers[0].node_group.nodes['Cube'].location)") == where


def test_a_long_press_on_the_empty_canvas_opens_add(b):
    open_node_editor(b)
    inp = b.canvas_item("NODE_EDITOR", "Node Group Input")["center"]
    out = b.canvas_item("NODE_EDITOR", "Node Group Output")["center"]
    # Empty canvas: well under the middle of the two nodes.
    b.long_press(((inp[0] + out[0]) / 2.0, inp[1] + 260.0))
    b.tap(_sheet_row(b, "Mesh"))
    b.tap(_sheet_row(b, "Primitives"))
    b.tap(_sheet_row(b, "Grid"))
    b.wait_until(lambda: "GeometryNodeMeshGrid" in b.py(NODES), what="the Grid node")


def test_loading_a_file_with_the_add_sheet_open_does_not_crash(b):
    """A crash, 11-28: with the Add sheet open (it does not block the top row, so File > New is
    one tap away), loading a file freed the node editor's region while the canvas host still
    held it; the next change of the Touch layout's frames read the freed region."""
    open_node_editor(b)
    b.tap(b.one(text="Add", cls="SKButton", inside=b.one(ident="header:tree")))
    _sheet_row(b, "Mesh")
    b.reset()
    assert b.alive()
    # The sheet went with its editor, and the app works on.
    b.wait_gone(cls="UITableView")
    b.tap(b.one(ident="builtin.move"))
    assert b.py("_a = [a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'][0]\n"
                "with bpy.context.temp_override(area=_a):\n"
                "    result = bpy.context.workspace.tools.from_space_view3d_mode('OBJECT').idname\n"
                ) == "builtin.move"

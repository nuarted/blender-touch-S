"""-=S=- (interface, 12-10) A native pull-down (the current value and the up-down chevron) opens
its menu with every choice Blender has for it, and a pick sets Blender's value.

Reported from the iPad on 12-10 (build 5, testers and the user): Vector Math's Operation in the
node inspector ("I tried to touch Add with my finger, nothing happened ... it should have
multiply, divide") and Grease Pencil Draw Mode's Stroke Placement popover ("a menu appears to be
there, but there's just nothing to scroll to or select"; Surface, drawing on mesh surfaces,
could not be picked). The menu was asked for and ended within milliseconds, never shown: the
kit's overlay (every popover, sheet and the redo panel) sat straight on the window, outside every
view controller, and UIKit shows a menu from its control's view controller. The overlay is now
in the window's root view controller's view (`SKOverlayViewForWindow`, `SKPopover.m`).

From Blender's sources and manual: the Vector Math node's Operation (manual
`render/shader_nodes/converter/vector_math.rst`; `ShaderNodeVectorMath.operation`, its items
`rna_enum_node_vec_math_items`), and Draw Mode's header (`space_view3d.py`,
`VIEW3D_HT_header`: `prop_with_popover(tool_settings, "gpencil_stroke_placement_view3d",
panel="VIEW3D_PT_grease_pencil_origin")`; manual `grease_pencil/modes/draw/stroke_placement.rst`:
Origin, 3D Cursor, Surface, Stroke). The items are read from RNA here, never listed by hand.

A finger's tap opening the menu is read from the button (UIKit's own display and end of it); the
menu itself shows outside the app's views on the Mac, where the bench's touches cannot go, so its
items and a pick are read through `Bench.system_menu` (see there)."""

import time

import test_gpencil_strokes as gp
import test_node_walk as walk
from test_node_walk import GROUP, TREE

VECTOR_MATH = TREE + """
_m = _g.nodes.new("ShaderNodeVectorMath"); _m.location = (-60, 120)
for _n in _g.nodes:
    _n.select = False
"""

RNA_NAMES = "result = [i.name for i in bpy.types.%s.bl_rna.properties[%r].enum_items]"


def _titles(items):
    """The menu's choices in order: inline groups opened, their headings left out."""
    out = []
    for item in items:
        if item.get("children"):
            out += _titles(item["children"])
        elif item.get("title"):
            out.append(item["title"])
    return out


def _a_tap_opens_it(b, pull):
    """A finger's tap on the pull-down: UIKit shows its menu (the button's own state, `mo` in the
    view list). Until 12-10 the menu was asked for and ended within milliseconds: the popover's
    overlay sat straight on the window, outside every view controller, and UIKit shows a menu
    from its control's view controller (`SKOverlayViewForWindow`)."""
    b.tap(pull, settle=0.6)
    b.wait_until(lambda: [v.get("mo") for v in b.find(cls="SKPullDownButton", shown=False)
                          if v["a"] == pull["a"]] == [1],
                 what="the menu of %r shown after a tap" % (pull,), timeout=5.0)


def test_vector_math_operation_offers_every_operation_and_sets_one(b):
    """Vector Math in Geometry Nodes: a tap selects it, a tap on its rows opens the inspector;
    the inspector's Operation lists Blender's operations, and Multiply picked is the node's
    operation."""
    walk._open(b, VECTOR_MATH)
    item = walk._item(b, "Node Add")
    b.tap(item["center"])
    time.sleep(0.6)
    # Its operation's row, under the header (the node's first row of buttons).
    b.tap((item["center"][0] - 10, item["center"][1] + 42))
    pull = b.wait_at_rest(text="Operation", cls="SKPullDownButton")
    _a_tap_opens_it(b, pull)
    want = b.py(RNA_NAMES % ("ShaderNodeVectorMath", "operation"))
    got = _titles(b.system_menu(pull))
    assert got == want, "the menu %r, Blender's operations %r" % (got, want)
    b.system_menu(b.one(text="Operation", cls="SKPullDownButton"), pick="Multiply")
    b.wait_until(lambda: b.py("result = %s.nodes['Vector Math'].operation" % GROUP) == "MULTIPLY",
                 what="Vector Math's operation Multiply")
    b.wait_until(lambda: b.one(text="Operation", cls="SKPullDownButton").get("v") == "Multiply",
                 what="the pull-down showing Multiply")


def test_stroke_placement_offers_every_placement_and_sets_surface(b):
    """Grease Pencil Draw Mode: the header's Stroke Placement opens its popover; its pull-down
    lists Blender's placements (Origin, 3D Cursor, Surface, Stroke), and Surface picked is the
    tool settings' placement."""
    gp._open(b)
    try:
        b.py("bpy.context.scene.tool_settings.gpencil_stroke_placement_view3d = 'ORIGIN'")
        opener = [v for v in b.find(text="Stroke Placement") if v.reachable and v.get("ctl")]
        assert opener, "no Stroke Placement control in the header"
        b.tap(opener[0], settle=1.0)
        pulls = [v for v in b.find(cls="SKPullDownButton") if v.reachable and
                 v.get("v") == "Origin"]
        assert len(pulls) == 1, "the popover's placement pull-down: %r" % (pulls,)
        pull = pulls[0]
        _a_tap_opens_it(b, pull)
        want = b.py(RNA_NAMES % ("ToolSettings", "gpencil_stroke_placement_view3d"))
        got = _titles(b.system_menu(pull))
        assert got == want, "the menu %r, Blender's placements %r" % (got, want)
        b.system_menu(pull, pick="Surface")
        b.wait_until(lambda: b.py("result = bpy.context.scene.tool_settings."
                                  "gpencil_stroke_placement_view3d") == "SURFACE",
                     what="the stroke placement Surface")
    finally:
        b.py("bpy.context.scene.tool_settings.gpencil_stroke_placement_view3d = 'ORIGIN'")
        gp._close(b)

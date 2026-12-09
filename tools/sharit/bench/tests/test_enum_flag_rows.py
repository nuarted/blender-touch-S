# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A multi-select enum (Blender's `PROP_ENUM_FLAG`, drawn expanded) is a column of buttons, one
per item, each a whole touch target with its name inside it, one under the other.

From Blender's sources: `VIEW3D_PT_snapping.draw` (`space_view3d.py`) draws
`col.prop(tool_settings, "snap_elements_base", expand=True)` under "Snap Target" and
`col.prop(tool_settings, "snap_elements_individual", expand=True)` under "Snap Target for
Individual Elements"; both are `PROP_ENUM_FLAG` (`rna_scene.cc`), parts of `snap_elements`.

Seen on the user's iPad 12-05: every item of both rows piled into one line, without their
buttons' backgrounds, over the next row's label (the row took its height from a stack view, which
has no intrinsic height)."""

import time

import test_header_hold as hold
import test_modifiers as tm

ITEMS = ("result = [[i.name for i in bpy.types.ToolSettings.bl_rna.properties[p].enum_items]\n"
         "          for p in ('snap_elements_base', 'snap_elements_individual')]")
SNAP = "result = sorted(bpy.context.scene.tool_settings.snap_elements)"
MIN_TARGET = 44.0  # Apple's minimum touch target, in points.


def _open_snapping(b):
    b.reset()
    hold.open_options(b, "Snapping")  # (A hold on Snap.)
    b.wait_for(text="Snap Target for Individual Elements")
    time.sleep(0.4)


def _toggles(b, names):
    views = b.views()
    out = {}
    for name in names:
        found = [v for v in views if v.cls == "SKToggleButton" and v.text == name]
        assert len(found) == 1, "%r: %d toggle buttons" % (name, len(found))
        out[name] = found[0]
    return out, views


def _overlap(a, b):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    return ax < bx + bw - 0.5 and bx < ax + aw - 0.5 and ay < by + bh - 0.5 and by < ay + ah - 0.5


def _target(frame):
    """A control's touch target: its frame widened to 44 pt where it is smaller (`SKControl`'s
    `pointInside:`)."""
    x, y, w, h = frame
    dx = max(0.0, (MIN_TARGET - w) / 2.0)
    dy = max(0.0, (MIN_TARGET - h) / 2.0)
    return (x - dx, y - dy, w + 2 * dx, h + 2 * dy)


def test_snap_targets_are_a_column_of_whole_buttons(b):
    """Snapping's two target rows: each item a button as tall as the popover's other buttons
    (Affect's "Rotate"), whose touch target (the kit widens a control's hit area to 44 pt,
    Apple's minimum) is its own: no two buttons' targets overlap; its name inside it; the first
    row's buttons above the second row's label."""
    base, individual = b.py(ITEMS)
    _open_snapping(b)
    toggles, views = _toggles(b, base + individual)
    faults = []
    names = list(toggles)
    # (Affect's Rotate: `use_snap_rotate`, named by its property for VoiceOver.)
    other = [v for v in views if v.cls == "SKToggleButton" and v.text == "Use Snap for Rotation"]
    assert other, "no Affect > Rotate button to compare with"
    for name, v in toggles.items():
        if abs(v.frame[3] - other[0].frame[3]) > 0.5:
            faults.append("%s is %.0f pt tall, the other buttons %.0f" % (name, v.frame[3], other[0].frame[3]))
        labels = [l for l in views if l.cls == "UILabel" and l.text == name and _overlap(l.frame, v.frame)]
        if not labels:
            faults.append("%s's name is not on its button" % name)
        else:
            lx, ly, lw, lh = labels[0].frame
            x, y, w, h = v.frame
            if lx < x - 0.5 or ly < y - 0.5 or lx + lw > x + w + 0.5 or ly + lh > y + h + 0.5:
                faults.append("%s's name %r reaches outside its button %r" % (name, labels[0].frame, v.frame))
    for i, a in enumerate(names):
        for c in names[i + 1:]:
            if _overlap(_target(toggles[a].frame), _target(toggles[c].frame)):
                faults.append("%s's and %s's touch targets overlap: %r, %r" % (
                    a, c, toggles[a].frame, toggles[c].frame))
    # In Blender's order, top to bottom.
    tops = [toggles[n].frame[1] for n in names]
    if tops != sorted(tops):
        faults.append("not in Blender's order top to bottom: %r" % list(zip(names, tops)))
    second = [l for l in views if l.cls == "UILabel" and l.text == "Snap Target for Individual Elements"]
    if second:
        bottom = max(toggles[n].frame[1] + toggles[n].frame[3] for n in base)
        if bottom > second[0].frame[1] + 0.5:
            faults.append("the first row's buttons reach %.0f, over the next label at %.0f" % (
                bottom, second[0].frame[1]))
    assert not faults, "; ".join(faults)


def test_a_tap_on_a_snap_target_adds_it(b):
    """A tap on "Vertex" adds it to the snap targets (as Shift-click in Blender: the touch layout
    has no Shift); a second tap takes it out again."""
    before = b.py(SNAP)
    assert "VERTEX" not in before, before
    _open_snapping(b)
    toggles, _ = _toggles(b, ["Vertex"])
    b.tap(toggles["Vertex"], settle=0.5)
    b.wait_until(lambda: "VERTEX" in b.py(SNAP), what="Vertex among the snap targets")
    assert b.py(SNAP) == sorted(before + ["VERTEX"]), b.py(SNAP)
    toggles, _ = _toggles(b, ["Vertex"])
    b.tap(toggles["Vertex"], settle=0.5)
    b.wait_until(lambda: b.py(SNAP) == before, what="Vertex taken out again")


def _lists_hold_their_toggles(b):
    """Every enum-flag list on screen: its toggles inside it, one under the other, no two touch
    targets overlapping. The faults, as text."""
    views = b.views()
    faults = []
    lists = [v for v in views if v.cls == "SHEnumFlagList"]
    for lst in lists:
        toggles = [v for v in views if v.cls == "SKToggleButton" and v.get("p") == lst.get("i")]
        if not toggles:
            faults.append("%r holds no toggles" % lst.text)
            continue
        lx, ly, lw, lh = lst.frame
        for t in toggles:
            x, y, w, h = t.frame
            if h <= 0.5 or y < ly - 0.5 or y + h > ly + lh + 0.5:
                faults.append("%r: %s at %r is not inside the list %r" % (lst.text, t.text, t.frame, lst.frame))
        for i, a in enumerate(toggles):
            for c in toggles[i + 1:]:
                if _overlap(_target(a.frame), _target(c.frame)):
                    faults.append("%r: %s's and %s's touch targets overlap" % (lst.text, a.text, c.text))
    return lists, faults


def test_a_modifier_cards_enum_flag_row_holds_its_buttons(b):
    """Vertex Weight Proximity with Proximity Mode "Geometry": `MOD_weightvgproximity.cc`'s panel
    draws `proximity_geometry` (Vertex, Edge, Face: `PROP_ENUM_FLAG`) with `ITEM_R_EXPAND`. Its
    card's row holds its three buttons, and a tap on "Edge" adds Edge."""
    b.py("ob = bpy.context.object\n"
         "m = ob.modifiers.new('', 'VERTEX_WEIGHT_PROXIMITY')\n"
         "m.proximity_mode = 'GEOMETRY'\n"
         "m.proximity_geometry = {'FACE'}\n")
    tm.open_modifiers_tab(b)
    edge = tm.need(b, text="Edge", cls="SKToggleButton")
    lists, faults = _lists_hold_their_toggles(b)
    assert lists, "no enum-flag list on the card"
    assert not faults, "; ".join(faults)
    b.tap(edge, settle=0.5)
    got = "result = sorted(bpy.context.object.modifiers[0].proximity_geometry)"
    b.wait_until(lambda: b.py(got) == ["EDGE", "FACE"], what="Edge added: %r" % (b.py(got),))

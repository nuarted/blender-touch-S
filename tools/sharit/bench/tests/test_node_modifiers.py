# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Geometry Nodes in a modifier card (the master's order, 4): the node-group modifiers the Add
Modifier menu offers (in 5.3 many of its entries are node assets: Array, Scatter on Surface,
Smooth by Angle, the Hair and Simulation ones...) and the inputs of a Nodes modifier. Each is
added by touch, then every input the card shows is set by touch: the value arrives and the object
in the 3D view follows.

A Nodes modifier's inputs are keyed `<modifier>.properties.inputs.<Socket_N>.value` (probed
11-30)."""

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402

SUBMENU = "submenu"
INPUT = ".properties.inputs."
GROUP = ("m = bpy.context.object.modifiers[-1]\n"
         "result = [m.type, m.node_group.name if m.node_group else None]")

# The menu's node-asset entries on a mesh, as menu paths (probed 11-30 on the cube). A test below
# checks the menu offers no other, so one added in a later Blender is noticed.
ASSETS = [
    ("Simulation", "Hair Dynamics"),
    ("Simulation", "Collider"),
    ("Simulation", "Cloth Dynamics (Experimental)"),
    ("Instances", "Randomize Transforms"),
    ("Instances", "Instance on Elements"),
    ("Hair", "Write", "Set Hair Curve Profile"),
    ("Hair", "Utility", "Restore Curve Segment Length"),
    ("Hair", "Utility", "Redistribute Curve Points"),
    ("Hair", "Utility", "Attach Hair Curves to Surface"),
    ("Hair", "Guides", "Curl Hair Curves"),
    ("Hair", "Guides", "Create Guide Index Map"),
    ("Hair", "Guides", "Clump Hair Curves"),
    ("Hair", "Guides", "Braid Hair Curves"),
    ("Hair", "Generation", "Interpolate Hair Curves"),
    ("Hair", "Generation", "Generate Hair Curves"),
    ("Hair", "Generation", "Duplicate Hair Curves"),
    ("Hair", "Deformation", "Trim Hair Curves"),
    ("Hair", "Deformation", "Straighten Hair Curves"),
    ("Hair", "Deformation", "Smooth Hair Curves"),
    ("Hair", "Deformation", "Shrinkwrap Hair Curves"),
    ("Hair", "Deformation", "Rotate Hair Curves"),
    ("Hair", "Deformation", "Roll Hair Curves"),
    ("Hair", "Deformation", "Hair Curves Noise"),
    ("Hair", "Deformation", "Frizz Hair Curves"),
    ("Hair", "Deformation", "Displace Hair Curves"),
    ("Hair", "Deformation", "Blend Hair Curves"),
    ("Geometry", "Write", "Capture Rest Geometry"),
    ("Geometry", "Geometry Input"),
    ("Normals", "Smooth by Angle"),
    ("Generate", "Scatter on Surface"),
    ("Generate", "Curve to Tube"),
    ("Generate", "Array"),
]


def _rows(b):
    """The rows of the menu opened last (a submenu is shown beside its menu): (text, opens a
    submenu). A row that opens a submenu says so to VoiceOver ("submenu" in its value)."""
    time.sleep(0.4)
    subs = b.find(ident="menu.submenu")
    cells = b.find(cls="SKOverlayRowCell", inside=subs[-1] if subs else None)
    return [(v.text, SUBMENU in (v.get("v") or "")) for v in cells if v.text]


def _open_menu(b, path):
    """The Add Modifier menu opened down `path` (submenu names): its rows, less its title."""
    b.tap(b.wait_for(text="Add Modifier", cls="SKButton"))
    for step in path:
        subs = b.find(ident="menu.submenu")
        b.tap(b.wait_for(text=step, cls="SKOverlayRowCell", inside=subs[-1] if subs else None))
        time.sleep(0.5)
    title = path[-1] if path else "Add Modifier"
    return [r for r in _rows(b) if r[0] != title]


def _menu_assets(b):
    """Every leaf of the menu that is not one of Blender's built-in modifiers, as a path."""
    names = tm.type_names(b)
    built_in = {tm.MENU_TEXT.get(t, names[t]) for types in tm.MENU["MESH"].values() for t in types}
    tm.open_modifiers_tab(b)
    found = []

    def walk(path):
        rows = _open_menu(b, path)
        tm.close_popups(b)
        for row, opens in rows:
            if opens:
                walk(path + [row])
            elif path and row not in built_in:
                found.append(tuple(path) + (row,))

    walk([])
    return found


def _add(b, entry):
    tm.open_modifiers_tab(b)
    _open_menu(b, list(entry[:-1]))
    b.tap(tm.menu_item(b, entry[-1]))


def _drive_inputs(b, name):
    """Every input row of the card set by touch: (faults, what was done)."""
    card = tm.card_of(b, name)
    tm.open_folded_sections(b, card)
    keys = []
    for view in b.find(inside=tm.card_of(b, name), shown=False):
        key = b.prop_key(view)
        if key and INPUT in key and key.endswith(("value", "]")) and key not in keys:
            keys.append(key)
    kinds, faults = {}, []
    for key in keys:
        fault = tm.drive(b, key, kinds)
        tm.close_popups(b)
        if fault:
            faults.append("%s: %s" % (key.split(INPUT)[-1], fault))
    return faults, kinds, len(keys)


def check_asset(b, entry):
    """Adds the asset by touch, drives its inputs: (faults, what was done, how many inputs)."""
    where = " > ".join(entry)
    _add(b, entry)
    try:
        b.wait_until(lambda: b.py(tm.MODIFIERS), timeout=8.0, what="a modifier")
    except AssertionError:
        return ["%s: nothing was added" % where], {}, 0
    kind, group = b.py(GROUP)
    if kind != "NODES" or group is None:
        return ["%s: added %s with node group %r" % (where, kind, group)], {}, 0
    name = b.py(tm.MODIFIERS)[-1][0]
    faults, kinds, count = _drive_inputs(b, name)
    return ["%s: %s" % (where, f) for f in faults], kinds, count


REMOVE_LAST = "o = bpy.context.object\no.modifiers.remove(o.modifiers[-1])\nresult = len(o.modifiers)"


def test_the_menu_offers_these_node_assets(b):
    found = _menu_assets(b)
    assert sorted(found) == sorted(ASSETS), "new: %r; gone: %r" % (
        sorted(set(found) - set(ASSETS)), sorted(set(ASSETS) - set(found)))


def test_every_node_asset_is_added_by_touch(b):
    """Each entry, picked by touch, is a Nodes modifier with its node group and a card. (Taken
    off again by a script: the next one is added to a bare cube.)"""
    faults = []
    for entry in ASSETS:
        where = " > ".join(entry)
        _add(b, entry)
        try:
            b.wait_until(lambda: b.py(tm.MODIFIERS), timeout=8.0, what="a modifier")
        except AssertionError:
            faults.append("%s: nothing was added" % where)
            tm.close_popups(b)
            continue
        kind, group = b.py(GROUP)
        name = b.py(tm.MODIFIERS)[-1][0]
        if kind != "NODES" or group is None:
            faults.append("%s: added %s with node group %r" % (where, kind, group))
        else:
            try:
                tm.card_of(b, name)
            except AssertionError:
                faults.append("%s: no card" % where)
        b.py(REMOVE_LAST)
        b.wait_gone(cls="SKSection", ident="SHARIT_PT_modifier@" + name, shown=False, timeout=4.0)
    assert not faults, "%d faults: %s" % (len(faults), "; ".join(faults))


# Every input set by touch, for a few of them: the ones with the most kinds of input (menus,
# vectors, objects, collections) and one of each submenu. (All 32 were driven once, 11-30, 330
# inputs: no fault.)
DRIVEN = [
    ("Generate", "Array"),
    ("Generate", "Scatter on Surface"),
    ("Generate", "Curve to Tube"),
    ("Instances", "Instance on Elements"),
    ("Geometry", "Geometry Input"),
    ("Normals", "Smooth by Angle"),
    ("Simulation", "Cloth Dynamics (Experimental)"),
    ("Hair", "Generation", "Generate Hair Curves"),
    ("Hair", "Deformation", "Displace Hair Curves"),
]


# (And a material and an image: the hair assets' Material and Image inputs. Named as
# `tm.drive` looks for them.)
THINGS = ("import bpy\nbpy.data.materials.new('Other')\n"
          "bpy.data.images.new('Tex', 8, 8)\nresult = 1")


def _make(entry):
    def test(b):
        b.py(tm.SETUP)  # (Objects, a collection and a texture for its inputs to point at.)
        b.py(THINGS)
        faults, kinds, count = check_asset(b, entry)
        assert count > 0, "its card shows no input"
        assert not faults, "%d faults: %s" % (len(faults), "; ".join(faults))
        if kinds.get("data-block"):
            # (An object or collection input with nothing in the scene to hold counts as
            # "fixed"; the scene's things must fit at least one.)
            assert kinds["data-block"] > kinds.get("fixed", 0), \
                "none of its %d data-block inputs was set by touch: %r" % (kinds["data-block"], kinds)
    test.__name__ = "test_every_input_by_touch_" + "_".join(
        entry[-1].lower().replace("(", "").replace(")", "").split())
    return test


for _entry in DRIVEN:
    _t = _make(_entry)
    globals()[_t.__name__] = _t

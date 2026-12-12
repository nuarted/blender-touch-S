# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A long press on an animation editor's channel list (editors, 12-09; the Grease Pencil
keyframing audit `notes/editors-gp-keyframing-audit-1209.md`, item 3): Blender's right click
there, the channels' context menu (`DOPESHEET_MT_channel_context_menu` from the "Animation
Channels" keymap, `blender_default.py`; `NLA_MT_channel_context_menu` from "NLA Channels"),
natively. On a row that isn't selected, Blender's click on it first (`anim.channels_click`, the
NLA's `nla.channels_click`): the row alone selected (a Grease Pencil layer: the active one), as a
long press on iOS acts on what it is on, and as the canvas's long press on a key does. Until
12-09 it did nothing.

The 2D Animation template's Dope Sheet in Grease Pencil mode (in the drawer: "Lines", "Fills"
under the object "Stroke"), and the NLA's track list."""

import time

import test_drawer_headers_anim as anim

ROW = "SKOverlayRowCell"
CHANNEL = "SHAnimChannelRowView"
TEMPLATE = "bpy.ops.wm.read_homefile(app_template='2D_Animation')\n"
FACTORY = "bpy.ops.wm.read_homefile(app_template='')\n"
LAYERS = ("_d = bpy.context.object.data\n"
          "result = [_d.layers.active.name if _d.layers.active else None,\n"
          "          sorted(l.name for l in _d.layers if l.select),\n"
          "          sorted(l.name for l in _d.layers if l.lock)]")
# The cube keyed, with an NLA track for the NLA's list (as `test_channel_search.KEYS`).
KEYS = ("_o = bpy.data.objects['Cube']\n"
        "_o.keyframe_insert('location', frame=1)\n"
        "_o.location.x += 1.0\n_o.keyframe_insert('location', frame=20)\n"
        "_o.select_set(True)\nbpy.context.view_layer.objects.active = _o\n"
        "_t = _o.animation_data.nla_tracks.new()\n_t.name = 'Walk'\n"
        "_t.strips.new('Walk', 30, _o.animation_data.action)\nresult = 1\n")
TRACKS = ("_o = bpy.data.objects['Cube']\n"
          "result = sorted(t.name for t in _o.animation_data.nla_tracks if t.select)")


def _template(b):
    """The 2D Animation template, its drawer open on its Dope Sheet (Grease Pencil mode)."""
    b.py(TEMPLATE, window=False, timeout=60.0)
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "PAINT_GREASE_PENCIL",
                 timeout=20.0, what="the 2D Animation template in Draw Mode")
    time.sleep(1.5)
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(text="Fills", cls=CHANNEL, timeout=8.0)
    time.sleep(0.8)


def _close_template(b):
    """Blender's general template again (the template chosen is kept for the next new file)."""
    b.py(FACTORY, window=False, timeout=60.0)
    time.sleep(1.0)


def _on_name(b, name):
    """A point on a row's name (left of its toggles)."""
    x, y, w, h = b.one(text=name, cls="SKLabel").frame
    return (x + min(w, 60.0) * 0.5, y + h * 0.5)


def _menu(b, row):
    """The native menu shows that row; Blender draws no popup of its own."""
    b.wait_for(text=row, cls=ROW, timeout=5.0)
    popups = [r for r in b.blender_drawn() if r.get("popup")]
    assert not popups, "a menu of Blender's own shows: %r" % popups


def _close_menu(b):
    """A touch outside the open menu closes it (on the dock's Editors button's place)."""
    b.tap(b.one(text="Editors", cls="SKButton").center)
    b.wait_gone(cls=ROW)
    time.sleep(0.4)


def test_a_long_press_on_a_layer_selects_it_and_opens_the_channel_menu(b):
    """A long press on "Fills" (Lines is the active layer): Fills alone selected and active, and
    the channels' menu at the finger, natively ("Frame Selected Channels", "Toggle Channel
    Editability"...). Its Toggle Channel Editability locks Fills alone. A long press on Fills
    again (selected now) opens the menu and keeps the selection."""
    try:
        _template(b)
        assert b.py(LAYERS) == ["Lines", ["Lines"], []], b.py(LAYERS)
        b.long_press(_on_name(b, "Fills"), ms=900)
        _menu(b, "Frame Selected Channels")
        assert b.py(LAYERS)[:2] == ["Fills", ["Fills"]], b.py(LAYERS)
        b.tap(b.one(text="Toggle Channel Editability", cls=ROW))
        b.wait_until(lambda: b.py(LAYERS)[2] == ["Fills"],
                     what="Fills alone locked (%r)" % (b.py(LAYERS),))
        b.wait_gone(cls=ROW)
        time.sleep(0.4)
        b.long_press(_on_name(b, "Fills"), ms=900)
        _menu(b, "Frame Selected Channels")
        assert b.py(LAYERS)[:2] == ["Fills", ["Fills"]], b.py(LAYERS)
        _close_menu(b)
    finally:
        _close_template(b)


def test_a_long_press_on_an_nla_track_opens_the_nlas_track_menu(b):
    """The NLA's list: a long press on the track "Walk" selects it and opens its menu
    (`NLA_MT_channel_context_menu`: "Add Track Above Selected"...), natively."""
    b.reset()
    anim._layout_with(b, "Nonlinear Animation", "NLA_EDITOR")
    b.py(KEYS)
    b.py("_o = bpy.data.objects['Cube']\n"
         "for _t in _o.animation_data.nla_tracks:\n    _t.select = False\n")
    b.wait_for(text="Walk", cls=CHANNEL, timeout=5.0)
    time.sleep(0.8)
    b.long_press(_on_name(b, "Walk"), ms=900)
    _menu(b, "Add Track Above Selected")
    assert b.py(TRACKS) == ["Walk"], b.py(TRACKS)
    _close_menu(b)

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The 3D view's row: a switch switches on a tap and opens its options on a hold; a button with
no switch opens its options on a tap. No drop-down buttons and no falloff button.

The user, 12-05: "just tap it to toggle it on if it's like snap or proportional editing. And then
I hold it to change the options. So we don't need the drop downs and we don't need the curve.
I can just hold down proportional editing button to get to the curves."
The user, 12-06: Transform Orientation's choices as a list, "the same" as Pivot Point's, the
button showing the picked one's icon; Proportional Editing's hold "should just be a drop down of
the curves I want to use"; popovers as tall as what they hold.

What each opens is Blender's own header item (`space_view3d.py`, `VIEW3D_HT_header`):
`transform_orientation_slots[0].type` (Transform Orientation: its items, a list as Pivot Point's),
the `transform_pivot_point` menu, `VIEW3D_PT_snapping` (Snap: `use_snap`), Proportional
Editing (`use_proportional_edit_objects` in Object Mode): its hold lists
`proportional_edit_falloff`'s items, then `VIEW3D_PT_proportional_edit`'s switches and
Proportional Size, which opens that panel; `VIEW3D_PT_gizmo_display`
(`show_gizmo`) and `VIEW3D_PT_overlay` (`overlay.show_overlays`). The hold is the system's long
press (0.5 s); the bench holds 0.8 s."""

import time

TS = "bpy.context.scene.tool_settings"
ROW = "SKOverlayRowCell"  # A native menu's row.
V3D = ("next(a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D').spaces.active")

# (button's name, the property it switches, something its options show)
SWITCHES = [
    ("Snap", TS + ".use_snap", "Snap Target"),
    ("Proportional Editing", TS + ".use_proportional_edit_objects", "Proportional Size"),
    ("Show Gizmo", "_v3d().show_gizmo", "Viewport Gizmos"),
    ("Show Overlays", "_v3d().overlay.show_overlays", "Viewport Overlays"),
]

# Buttons the row no longer has (the drop-downs, and the falloff's own button).
GONE = ("Transform Orientations", "Snapping", "Proportional Editing options",
        "Proportional Editing Falloff", "Gizmos", "Overlays", "Shading")

HINT = "Touch and hold for options."


# The row's popovers by their panel's name -> (the button, how it opens them). -=S=- 12-05:
# Gizmos', Overlays', Snapping's and Proportional Editing's open on their switch's hold.
# -=S=- 12-06: Proportional Editing's whole panel opens from its hold's list (Proportional Size).
OPENS = {
    "Snapping": ("Snap", "hold"),
    "Proportional Editing options": ("Proportional Editing", "hold", "Proportional Size"),
    "Gizmos": ("Show Gizmo", "hold"),
    "Overlays": ("Show Overlays", "hold"),
    "Shading": ("Viewport Shading", "hold"),
}


def open_options(b, name):
    """Opens the row's popover `name` (a panel's name above, or any button of the row by its own
    name) as a person does: a tap, or a hold on its switch."""
    if name not in OPENS:
        b.tap(b.one(text=name, cls="SKButton"))
        return
    button, how = OPENS[name][:2]
    view = _button(b, button)
    if how == "hold":
        b.long_press(view, ms=800, settle=0.4)
    else:
        b.tap(view)
    if len(OPENS[name]) > 2:
        b.tap(b.wait_for(text=OPENS[name][2], cls=ROW, timeout=5.0), settle=0.6)


def _get(b, expr):
    return b.py("def _v3d():\n    return " + V3D + "\nresult = bool(" + expr + ")")


def _set(b, expr, value):
    owner, _, attr = expr.rpartition(".")
    b.py("def _v3d():\n    return " + V3D + "\nsetattr(" + owner + ", %r, %r)" % (attr, value))


def _popups(b):
    return [v for v in b.views() if v.cls in b.POPUP_CLASSES]


def _close(b):
    b.tap(b.view3d_point(0.4, 0.85))
    b.wait_until(lambda: not _popups(b), what="the popover closing on a tap outside")
    time.sleep(0.3)


def _button(b, name):
    found = [v for v in b.find(text=name) if v.cls in ("SKButton", "SKToggleButton") and v.frame[1] < 120]
    assert len(found) == 1, "%r: %d buttons in the row" % (name, len(found))
    return found[0]


def _make_tap(name, expr, _holds):
    def test(b):
        b.reset()
        before = _get(b, expr)
        try:
            b.tap(_button(b, name), settle=0.6)
            b.wait_until(lambda: _get(b, expr) != before, what="%s switched by a tap" % name)
            time.sleep(0.4)
            assert not _popups(b), "a tap on %s also opened %r" % (name, [v.cls for v in _popups(b)])
            assert _button(b, name).get("v") == ("0" if before else "1"), _button(b, name)
        finally:
            _set(b, expr, before)
    test.__name__ = "test_a_tap_on_%s_switches_it" % name.lower().replace(" ", "_")
    test.__doc__ = "%s: a tap switches %s and opens nothing." % (name, expr)
    return test


def _make_hold(name, expr, holds):
    def test(b):
        b.reset()
        before = _get(b, expr)
        b.long_press(_button(b, name), ms=800, settle=0.6)
        b.wait_for(text=holds, timeout=6.0)
        assert _popups(b), "%s's hold opened something that is not a native popup" % name
        assert _get(b, expr) == before, "the hold on %s also switched it" % name
        _close(b)
        assert _get(b, expr) == before, "closing %s's options switched it" % name
    test.__name__ = "test_a_hold_on_%s_opens_its_options" % name.lower().replace(" ", "_")
    test.__doc__ = "%s: a hold opens its options (%r), and leaves %s as it was." % (name, holds, expr)
    return test


for _name, _expr, _holds in SWITCHES:
    for _make in (_make_tap, _make_hold):
        _t = _make(_name, _expr, _holds)
        globals()[_t.__name__] = _t


def _rows(b, title=None):
    """The open menu's rows, top to bottom, without its title and its sections' gaps."""
    return [v.text for v in sorted(b.find(cls=ROW), key=lambda v: v.frame[1])
            if v.text and v.text != title]


def test_orientation_opens_its_list_and_a_pick_sets_it(b):
    """Transform Orientation: a tap opens the orientations as a list (as Pivot Point's), each by
    Blender's name, a custom orientation too (`transform.create_orientation`); a pick of Local sets
    `transform_orientation_slots[0].type` and the button shows Local; a hold opens the same list."""
    b.reset()
    b.py("w = bpy.context.window\n"
         "a = max([a for a in w.screen.areas if a.type == 'VIEW_3D'], key=lambda a: a.width * a.height)\n"
         "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
         "with bpy.context.temp_override(window=w, area=a, region=r):\n"
         "    bpy.ops.transform.create_orientation(name='Bench Custom', use=False)\n")
    try:
        b.tap(_button(b, "Transform Orientation"), settle=0.6)
        b.wait_for(text="Gimbal", cls=ROW, timeout=6.0)
        rows = _rows(b)
        for name in ("Global", "Local", "Normal", "Gimbal", "View", "Cursor", "Parent", "Bench Custom"):
            assert name in rows, "%r is not in the list: %r" % (name, rows)
        assert not b.find(text="Create Orientation"), "Blender's orientations panel opened, not the list"
        b.tap(b.one(text="Local", cls=ROW), settle=0.6)
        b.wait_until(lambda: b.py("result = bpy.context.scene.transform_orientation_slots[0].type") == "LOCAL",
                     what="the orientation set to Local")
        b.wait_until(lambda: _button(b, "Transform Orientation").get("v") == "Local",
                     what="the button showing Local (its icon and name)")
        b.long_press(_button(b, "Transform Orientation"), ms=800, settle=0.6)
        b.wait_for(text="Gimbal", cls=ROW, timeout=6.0)
        _close(b)
    finally:
        b.py("bpy.context.scene.transform_orientation_slots[0].type = 'GLOBAL'")


def test_pivot_opens_on_a_tap(b):
    """Pivot Point (no switch): a tap opens its choices (Median Point), as before."""
    b.reset()
    b.tap(_button(b, "Pivot Point"), settle=0.6)
    b.wait_for(text="Median Point", timeout=6.0)
    assert _popups(b), "Pivot Point opened something that is not a native popup"
    _close(b)


FALLOFFS = ("result = [i.name for i in bpy.types.ToolSettings.bl_rna.properties"
            "['proportional_edit_falloff'].enum_items]")


def test_a_hold_on_proportional_lists_the_falloff_curves(b):
    """Proportional Editing's hold: the falloff curves as a list, each by Blender's name, the
    current one checked; a pick of Sharp sets `proportional_edit_falloff`; the switch stays as it
    was."""
    b.reset()
    before = b.py("result = " + TS + ".proportional_edit_falloff")
    switch = _get(b, TS + ".use_proportional_edit_objects")
    try:
        b.long_press(_button(b, "Proportional Editing"), ms=800, settle=0.6)
        b.wait_for(text="Sharp", cls=ROW, timeout=6.0)
        rows = _rows(b, "Proportional Editing Falloff")
        falloffs = b.py(FALLOFFS)
        assert rows[:len(falloffs)] == falloffs, "the list starts %r, the curves are %r" % (rows, falloffs)
        assert not b.find(text="Proportional Size", cls="SKNumberField"), "the whole panel opened, not the list"
        b.tap(b.one(text="Sharp", cls=ROW), settle=0.6)
        b.wait_until(lambda: b.py("result = " + TS + ".proportional_edit_falloff") == "SHARP",
                     what="the falloff set to Sharp")
        assert _get(b, TS + ".use_proportional_edit_objects") == switch, "the hold or the pick switched it"
    finally:
        b.py(TS + ".proportional_edit_falloff = %r" % before)


def test_in_edit_mode_the_falloff_list_ends_with_the_panels_switches(b):
    """Edit Mode: after the curves, Blender's panel's two switches (Connected Only, Projected from
    View, `VIEW3D_PT_proportional_edit`), and Proportional Size; a tap on Connected Only sets
    `use_proportional_connected`."""
    b.reset()
    b.py("bpy.ops.object.mode_set(mode='EDIT')")
    try:
        time.sleep(1.0)
        b.long_press(_button(b, "Proportional Editing"), ms=800, settle=0.6)
        b.wait_for(text="Sharp", cls=ROW, timeout=6.0)
        names = b.py("p = bpy.types.ToolSettings.bl_rna.properties\n"
                     "result = [p['use_proportional_connected'].name, p['use_proportional_projected'].name,"
                     " p['proportional_distance'].name]")
        rows = _rows(b, "Proportional Editing Falloff")
        assert rows[-3:] == names, "the list ends %r, Blender's panel has %r" % (rows[-3:], names)
        b.tap(b.one(text=names[0], cls=ROW), settle=0.6)
        b.wait_until(lambda: b.py("result = " + TS + ".use_proportional_connected"),
                     what="Connected Only set")
    finally:
        b.py(TS + ".use_proportional_connected = False\nbpy.ops.object.mode_set(mode='OBJECT')")


def _popover_fits(b, what):
    """The open popover's list holds all its rows without a scroll, and the popover is no taller
    than they are (a few points), unless the window is too short for them."""
    box = b.first(cls="SKPopoverContainer")
    lists = [v for v in b.find(cls="SKScrollView", inside=box) if "scroll" in v]
    assert lists, "%s: no list in the popover" % what
    lst = max(lists, key=lambda v: v.frame[3])
    content = lst["scroll"][3]
    shown = lst.frame[3]
    window_h = max(v.frame[3] for v in b.views() if v.cls == "GHOSTUIWindow")
    if content > shown + 1.0 and box.frame[1] + box.frame[3] >= window_h - 48.0:
        return  # (Taller than the window allows: the popover reaches its bottom and scrolls.)
    assert content <= shown + 1.0, "%s: %.0f points of rows in a %.0f point list (it scrolls)" % (what, content, shown)
    assert shown - content <= 4.0, "%s: the popover is %.0f points taller than its rows" % (what, shown - content)


def test_popovers_are_as_tall_as_what_they_hold(b):
    """Snapping's popover (long) and Proportional Editing's panel (short): each as tall as its rows."""
    b.reset()
    for name, shows in (("Snapping", "Snap Target"), ("Proportional Editing options", "Proportional Size")):
        open_options(b, name)
        b.wait_for(text=shows, timeout=6.0)
        time.sleep(0.8)  # (The popover follows its rows after their first refresh.)
        _popover_fits(b, name)
        _close(b)


def test_the_row_has_no_drop_downs_or_falloff_button(b):
    """No drop-down beside a button (Viewport Shading's too), and no falloff button: their options
    are the holds."""
    b.reset()
    # (The 3D view's row, under the window's bar.)
    gone = [v.text for v in b.views() if v.cls in ("SKButton", "SKToggleButton") and v.text in GONE
            and 40 < v.frame[1] < 110]
    assert not gone, "the row still has %r" % gone


def test_voiceover_reaches_the_options_without_a_hold(b):
    """Each switch with options: the hint "Touch and hold for options." and a custom action
    "Options" (VoiceOver's actions rotor), as Apple's HIG asks for a gesture-only action."""
    b.reset()
    faults = []
    for name, _expr, _holds in SWITCHES:
        v = _button(b, name)
        got = b.py(b._OBJC + (
            "_v = ctypes.c_void_p(%d)\n"
            "_s = lambda o: ctypes.string_at(_msg(o, b'UTF8String')).decode() if o else ''\n"
            "_acts = _msg(_v, b'accessibilityCustomActions')\n"
            "_n = _msg(_acts, b'count', restype=ctypes.c_ulong) if _acts else 0\n"
            "result = [_s(_msg(_v, b'accessibilityHint'))] + [_s(_msg(_msg(_acts, b'objectAtIndex:', i,"
            " argtypes=(ctypes.c_ulong,)), b'name')) for i in range(_n)]") % int(v["a"], 16))
        if got[0] != HINT:
            faults.append("%s's hint is %r" % (name, got[0]))
        if "Options" not in got[1:]:
            faults.append("%s has no Options action (%r)" % (name, got[1:]))
    assert not faults, "; ".join(faults)


def test_the_paint_modes_symmetry_popovers_fit_what_they_hold(b):
    """Sculpt Mode's and Texture Paint's Symmetry popovers (`VIEW3D_PT_sculpt_symmetry_for_topbar`,
    `VIEW3D_PT_tools_imagepaint_symmetry_for_topbar`): as tall as their rows; Sculpt's
    Symmetrize button whole, with no scroll (the user's iPad, 12-06: Texture Paint's stood far
    taller than its one row; Sculpt's clipped Symmetrize behind a small scroll)."""
    # (The native sections' ids: `sharit_panel_builtin.cc`'s popover sets.)
    for mode, panel, last in (("SCULPT", "VIEW3D_PT_sculpt_symmetry_for_topbar", "Symmetrize"),
                              ("TEXTURE_PAINT", "VIEW3D_PT_tools_imagepaint_symmetry", None)):
        b.reset()
        b.py("bpy.ops.object.mode_set(mode=%r)" % mode)
        time.sleep(1.5)
        try:
            # (Sculpt Mode's is its own button showing the mirrored axes, `SHSymmetryButton`,
            # editors 12-06, at the top of the right column since 12-06; Texture Paint's a plain
            # one in the row.)
            button = [v for v in b.find(text="Symmetry") if v.cls.endswith("Button") and
                      (v.cls == "SHSymmetryButton" or v.frame[1] < 120)]
            assert button, "%s: no Symmetry button in the row: %r" % (mode, [
                (v.cls, v.text, v.get("v"), v.frame[:2]) for v in b.views()
                if "ymm" in v.text or "irror" in (v.get("v") or "")])
            # (-=S=- 12-09: Sculpt Mode's opens on a hold, a tap switches the mirror; Texture
            # Paint's plain button opens on a tap.)
            if button[0].cls == "SHSymmetryButton":
                b.long_press(button[0], ms=800, settle=0.6)
            else:
                b.tap(button[0], settle=0.6)
            b.wait_for(ident=panel, cls="SKSection", timeout=6.0)
            time.sleep(0.8)
            _popover_fits(b, mode)
            if last:
                whole = [v for v in b.find(text=last, cls="SKButton") if v.shown_fully and v.reachable]
                assert whole, "%s: %s is cut off or out of reach" % (mode, last)
            _close(b)
        finally:
            b.py("bpy.ops.object.mode_set(mode='OBJECT')")

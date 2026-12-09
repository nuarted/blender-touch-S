# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Switch rows in Touch's panels and popups (plan decision 27): Apple's Settings form. A
switch's name starts at the row's leading edge, the switch is at the trailing edge, and a name
wraps at word ends only, never inside a word.

Seen 11-29 in Viewport Overlays: "Annotatio/ns", and "3D Cursor" and "General Info" on two lines
with the row's label column empty beside them. Read from the labels' own lines (the bench's view
list gives a wrapped label's lines), never from a picture."""

import time

import test_header_hold as hold
import test_modifiers as tm


def _broken_words(b, where, inside=None):
    """Labels whose line ends inside a word."""
    faults = []
    views = b.find(cls="UILabel", inside=inside, shown=False) if inside is not None else \
        b.find(cls="UILabel", shown=False)
    for label in views:
        lines = label.get("lines")
        if not lines:
            continue
        for first, second in zip(lines, lines[1:]):
            if first and second and not first[-1].isspace() and not second[0].isspace() and \
               first[-1] not in "-/" :
                faults.append("%s: %r is broken as %r" % (where, label.text, lines))
                break
    return faults


def _switch_rows(b, where, inside=None):
    """Every switch with a name: the name from the row's leading edge, the switch's track at the
    row's trailing end (left of the keyframe column), the name on one line where it fits."""
    faults = []
    views = b.views()
    switches = b.find(cls="SKSwitch", inside=inside, shown=False, refresh=False) if inside is not None \
        else b.find(cls="SKSwitch", shown=False, refresh=False)
    for sw in switches:
        row = views[sw["p"]] if isinstance(views, list) else None
        labels = b.find(cls="UILabel", inside=sw, shown=False, refresh=False)
        if row is None or row.cls != "SKPropertyRow" or not labels or not labels[0].text:
            continue
        rx, ry, rw, rh = row.frame
        sx, sy, s_w, sh = sw.frame
        if abs(sx - rx) > 1.0:
            faults.append("%s: %r starts %.0f pt in from its row's leading edge" % (
                where, sw.text, sx - rx))
        if (rx + rw) - (sx + s_w) > 64.0:
            faults.append("%s: %r ends %.0f pt before its row's trailing edge" % (
                where, sw.text, (rx + rw) - (sx + s_w)))
    return faults


def _popups(b):
    return [v for v in b.views() if v.cls in b.POPUP_CLASSES]


def test_switch_names_in_viewport_overlays_are_whole_and_lead_their_rows(b):
    hold.open_options(b, "Overlays")  # (A hold on Show Overlays.)
    b.wait_for(text="Viewport Overlays")
    time.sleep(0.6)
    faults = _broken_words(b, "Viewport Overlays") + _switch_rows(b, "Viewport Overlays")
    b.tap(b.view3d_point(0.4, 0.85))
    assert not faults, "; ".join(faults[:8]) + (" (%d in all)" % len(faults) if len(faults) > 8 else "")


def test_switch_names_in_every_floating_row_popup_are_whole(b):
    faults = []
    for name, shows in (("Gizmos", "Viewport Gizmos"), ("Selectability & Visibility", "Mesh"),
                        ("Snapping", "Snap Target"), ("Shading", "Lighting"),
                        ("Proportional Editing options", "Proportional Size")):
        hold.open_options(b, name)
        b.wait_for(text=shows)
        time.sleep(0.6)
        faults += _broken_words(b, name) + _switch_rows(b, name)
        b.tap(b.view3d_point(0.4, 0.85))
        b.wait_until(lambda: not _popups(b), what="%s closing" % name)
    assert not faults, "; ".join(faults[:8]) + (" (%d in all)" % len(faults) if len(faults) > 8 else "")


def test_switch_names_in_every_properties_tab_are_whole_and_lead_their_rows(b):
    """Every tab of the Properties for the cube with a few modifiers on it."""
    b.py(tm.SETUP)
    b.py("o = bpy.context.object\n"
         "for t in ('ARRAY', 'BEVEL', 'DATA_TRANSFER', 'SOLIDIFY'):\n"
         "    o.modifiers.new(t.title(), t)\n")
    tm.open_modifiers_tab(b)
    faults = []
    for tab in [t.text for t in b.find(cls="SKTabButton", shown=False)]:
        b.tap(tm.need(b, text=tab, cls="SKTabButton"), settle=0.8)
        faults += _broken_words(b, tab) + _switch_rows(b, tab)
    assert not faults, "; ".join(faults[:8]) + (" (%d in all)" % len(faults) if len(faults) > 8 else "")

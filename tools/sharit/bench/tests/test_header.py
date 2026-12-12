# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Every button of the window's bar and the 3D view's floating row that opens a menu or a popup:
a tap opens it, natively, with what it should hold; a tap on the empty 3D view closes it, and
that tap does nothing else (the selection, the mode and the scene's objects stay).

Import opens the system's file picker at once (-=S=- one Import, 12-09, `sharit_files.mm`): it
is checked as the picker it opens (the file request says one waits, for any file), closed by its
Cancel (the bench's stand-in for the picker's own, out of the app's process), and then the bar
answers a touch again."""

import time

import test_header_hold as hold
import test_modifier_reach as picker

# Import's "menu" is the system's file picker, for #SHARIT_OT_import_any, any file.
PICKER = "open files for SHARIT_OT_import_any"

# The button's name: something its menu or popup must show.
POPUPS = {
    "S": "About -=S=-",  # The app button: the S mark, VoiceOver "S".
    "New": "General",
    "Import": PICKER,
    "Export": "Wavefront OBJ (.obj)",
    "Menus": "Statistics...",
    "Layout": "Geometry Nodes",
    "Scene": "Scene",
    "Render": "Render Image",
    "Help": "Blender Manual",
    "View, Select, Add, Object": "Select",
    # (-=S=- 12-05: Snapping,
    # Proportional Editing (its falloff inside), Gizmos and Overlays open on their switches'
    # holds: `test_header_hold.open_options`.)
    "Transform Orientation": "Gimbal",  # (12-06: its list, as Pivot Point's.)
    "Pivot Point": "Median Point",
    "Snapping": "Snap Target",
    "Proportional Editing options": "Proportional Size",
    "Selectability & Visibility": "Mesh",
    "Gizmos": "Viewport Gizmos",
    "Overlays": "Viewport Overlays",
    # The shading types button is named by `View3DShading.type` ("Viewport Shading"), the popover
    # by `VIEW3D_PT_shading`'s label ("Shading"); the popover is known by its Lighting subpanel
    # (`VIEW3D_PT_shading_lighting`), since its own "Viewport Shading" line is also the button's name.
    "Viewport Shading": "Material Preview",
    "Shading": "Lighting",
    "Editors": "Timeline",
}

STATE = ("result = [bpy.context.mode, sorted(o.name for o in bpy.data.objects), "
         "sorted(o.name for o in bpy.context.selected_objects), "
         "bpy.context.window.workspace.name, bpy.data.filepath]")


def _popups(b):
    return [v for v in b.views() if v.cls in b.POPUP_CLASSES]


def _again(b):
    """The interface is there again: another popup opens, and goes."""
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.wait_for(cls="SKMenuPopover")
    b.tap(b.view3d_point(0.4, 0.85))
    b.wait_until(lambda: not _popups(b), what="the mode list closing")


def _picker_opens_and_closes(b, name):
    before = b.py(STATE)
    assert picker.files(b, "read").startswith("none"), "a selector waits before the tap"
    hold.open_options(b, name)
    shown = picker.wait_selector(b, "open files")
    assert shown.startswith(PICKER) and "extensions any" in shown, shown
    assert "; system picker shown" in shown, "no picker shows: %s" % shown
    assert picker.files(b, "cancel") == "cancelled"
    b.wait_until(lambda: picker.files(b, "read").startswith("none"), timeout=5.0, what="the picker gone")
    time.sleep(0.5)
    assert b.py(STATE) == before, "the picker's Cancel also changed: %r, was %r" % (
        b.py(STATE), before)
    _again(b)


def _make(name, holds):
    def test(b):
        if holds == PICKER:
            _picker_opens_and_closes(b, name)
            return
        before = b.py(STATE)
        hold.open_options(b, name)
        b.wait_for(text=holds)
        assert _popups(b), "%s opened something that is not a native popup" % name
        drawn = [blk for blk in b.blender_ui() if blk.get("buttons") and blk.get("region") != "TEMPORARY"]
        assert not drawn, "Blender-drawn buttons show with %s open: %r" % (name, drawn[:2])
        b.tap(b.view3d_point(0.4, 0.85))
        b.wait_until(lambda: not _popups(b), what="%s closing on a tap outside" % name)
        time.sleep(0.5)  # (Blender's next turns: what the tap did besides, if anything.)
        assert b.py(STATE) == before, "the tap that closed %s also changed: %r, was %r" % (
            name, b.py(STATE), before)
        # And the interface is there again: another popup opens.
        _again(b)
    test.__name__ = "test_%s_opens_and_closes" % (
        name.lower().replace(", ", "_").replace(" & ", "_").replace(" ", "_"))
    test.__doc__ = ("%s: opens the system's file picker for any file; its Cancel closes it and "
                    "does nothing else." % name if holds == PICKER else
                    "%s: opens natively with %r, a tap outside closes it and does nothing else."
                    % (name, holds))
    return test


for _name, _holds in POPUPS.items():
    _t = _make(_name, _holds)
    globals()[_t.__name__] = _t

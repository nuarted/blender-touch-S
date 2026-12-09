# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Steps for tests that use Preferences in Touch, as a person does (-=S=- 12-06: Touch's
Preferences is a native sheet, `sharit_preferences.mm`; a section not native yet opens Blender's
own Preferences at that section)."""

import time

SIDEBAR = "prefs.sidebar"
DETAIL = "prefs.detail"


def open_native(b):
    """The Preferences button: the native sheet, its sidebar shown and the sheet come to rest
    (UIKit takes no touch while a sheet is still presenting)."""
    b.tap(b.one(text="Preferences", cls="SKButton"))
    b.wait_for(ident=SIDEBAR, timeout=8.0)
    b.wait_still(b.one(ident=SIDEBAR))
    time.sleep(0.4)


def _done(b):
    """The sheet's Done (a bar button: its identifier, `sharit_preferences.mm`)."""
    found = [v for v in b.find(ident="prefs.done") if v.visible[2] > 0]
    if found:
        return found
    # (UIKit may keep a bar item's identifier off its button view: the bar's last button, at the
    # trailing end of the sheet's own bar.)
    bars = b.find(cls="UINavigationBar")
    if not bars:
        return []
    bar = max(bars, key=lambda v: v.frame[2])
    buttons = [v for v in b.find(cls="_UIButtonBarButton", inside=bar) if v.visible[2] > 0]
    return [max(buttons, key=lambda v: v.frame[0])] if buttons else []


def close_native(b):
    """Done in the sheet's bar."""
    b.wait_until(lambda: _done(b), timeout=5.0, what="the Preferences sheet's Done")
    b.tap(_done(b)[0])
    b.wait_gone(ident=SIDEBAR, timeout=6.0)


def section_cell(b, name):
    """The sidebar's row of a section, by Blender's name for it (scrolled to when below)."""
    sidebar = b.one(ident=SIDEBAR)
    return b.scroll_to(sidebar, text=name, inside=sidebar)


def show_section(b, name):
    """A tap on a section in the sidebar."""
    b.tap(section_cell(b, name), settle=0.8)


def sheet_back_closed(b, timeout=6.0):
    """The native sheet that comes back when Blender's window, opened from it, closed (-=S=-
    12-07, the fallback fix): closed too, as a person closes it. (It comes a moment after the
    window goes: the app looks four times a second, then presents it.)"""
    end = time.time() + timeout
    closed = False
    while time.time() < end:
        if b.find(ident=SIDEBAR):
            b.wait_still(b.one(ident=SIDEBAR))
            time.sleep(0.4)
            close_native(b)
            closed = True
            time.sleep(0.6)  # (Nothing else comes after it.)
            if not b.find(ident=SIDEBAR):
                return True
        time.sleep(0.2)
    return closed


def close_blender(b):
    """Blender's own Preferences (opened from the sheet) closed by its Done; then the sheet that
    comes back, closed too."""
    b.tap(b.wait_for(text="Done", cls="UIButton"))
    b.wait_gone(text="Done", cls="UIButton")
    sheet_back_closed(b)
    restore_developer_ui(b)


def open_blender_by_script(b, section):
    """Blender's own Preferences at `section` (an identifier), opened by script (set-up: since
    12-07 every section a test of Blender's own panel needs is native in the sheet), its whole
    list shown: Blender's window with its title bar's Done."""
    b.py("bpy.context.preferences.active_section = %r\n"
         "bpy.ops.screen.userpref_show()\nresult = 1" % section)
    b.wait_for(text="Done", cls="UIButton", timeout=8.0)


_DEV_UI_BEFORE = []


def restore_developer_ui(b):
    """Developer Extras as it was before #open_blender turned it on (once)."""
    while _DEV_UI_BEFORE:
        b.py("bpy.context.preferences.view.show_developer_ui = %r\nresult = 1" % _DEV_UI_BEFORE.pop())


def open_blender(b, section):
    """Blender's own Preferences at `section` (one not native yet), by its sidebar row: Blender's
    window with its title bar's Done. (Since 12-07 the sections not native are the developer
    ones, Developer Tools and Experimental: Developer Extras is turned on first, as a person
    does to see them; #close_blender or #restore_developer_ui turns it back.)"""
    if section in ("Developer Tools", "Experimental"):
        _DEV_UI_BEFORE.append(b.py("result = bpy.context.preferences.view.show_developer_ui"))
        b.py("bpy.context.preferences.view.show_developer_ui = True\nresult = 1")
    open_native(b)
    show_section(b, section)
    b.wait_for(text="Done", cls="UIButton", timeout=8.0)

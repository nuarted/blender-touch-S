# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A row of a menu that Touch's window bar opens runs its operator as Blender's header menu does:
with invoke.

Blender's header menu buttons open their menus from a button, and such a menu's rows run their
operators with invoke (`interface_region_menu_popup.cc`: "When the menu was opened from a button,
use invoke"). The window bar's buttons open the same menus by `wm.call_menu`, with no button, and
Blender gives such a menu's rows exec. Seen 12-05 (in main's build too): "About" and "Splash
Screen" in the app button's menu ran nothing (`WM_OT_splash_about` and `WM_OT_splash` have only an
invoke).
"""

import time


def _close_sheet(b, ident):
    mark = b.one(ident=ident)
    close = [v for v in b.find(cls="_UIButtonBarButton") if abs(v.frame[1] - mark.frame[1]) < 40]
    assert close, "the sheet has no close button beside its title"
    b.tap(close[-1])
    b.wait_gone(ident=ident, timeout=6.0)


def test_about_in_the_app_menu_shows_about(b):
    """The app button, then "About -=S=-": the About sheet shows (`WM_OT_splash_about`)."""
    b.reset()
    b.tap(b.one(text="S", cls="SKButton"))
    b.tap(b.wait_for(text="About -=S=-", cls="UILabel"))
    b.wait_for(ident="SHARiTInfoMark", timeout=8.0)
    time.sleep(0.5)
    _close_sheet(b, "SHARiTInfoMark")


def test_splash_screen_in_the_app_menu_shows_the_welcome_sheet(b):
    """The app button, then "Splash Screen": the welcome sheet shows (`WM_OT_splash`, which asks
    the native sheet in Touch)."""
    b.reset()
    b.tap(b.one(text="S", cls="SKButton"))
    b.tap(b.wait_for(text="Splash Screen", cls="UILabel"))
    b.wait_for(ident="SHARiTWelcomeMark", timeout=8.0)
    time.sleep(0.5)
    _close_sheet(b, "SHARiTWelcomeMark")


def test_a_row_of_a_key_called_menu_still_runs_with_exec(b):
    """A menu called without a native control (a script's `wm.call_menu`, as a key's) keeps
    Blender's exec: its "Splash Screen" row runs nothing, as on the desktop."""
    b.reset()
    b.py("w = bpy.context.window_manager.windows[0]\n"
         "a = max([a for a in w.screen.areas if a.type == 'VIEW_3D'], key=lambda a: a.width * a.height)\n"
         "r = [r for r in a.regions if r.type == 'WINDOW'][0]\n"
         "with bpy.context.temp_override(window=w, area=a, region=r):\n"
         "    bpy.ops.wm.call_menu(name='TOPBAR_MT_blender')\n")
    b.tap(b.wait_for(text="Splash Screen", cls="UILabel"))
    time.sleep(2.0)
    assert not b.find(ident="SHARiTWelcomeMark"), "a key-called menu's row ran with invoke"

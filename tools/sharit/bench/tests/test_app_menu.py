# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's app menu (the S button) and the website link (the user, 12-06).

The app menu holds only Splash Screen, About, Install Application Template and System; File, Edit,
Render, Window and Help are in the Menus button's menu, not here. "-=S=- Website" opens the maker's
website, and Source Code stays the GitHub repository.
"""

import time

APP_MENU = ("Splash Screen", "About -=S=-", "Install Application Template...", "System")
NOT_IN_APP_MENU = ("File", "Edit", "Render", "Window", "Help", "Interface")


def _close_popups(b):
    b.py("import bpy\nresult = None")
    b.reset()


def test_the_app_menu_holds_only_its_four_items(b):
    """Tap the S button: its menu shows the four items and none of the menus that live in the
    Menus button."""
    b.reset()
    b.tap(b.one(text="S", cls="SKButton"))
    b.wait_for(text="About -=S=-", cls="UILabel")
    time.sleep(0.3)
    shown = {v.text.replace("\u2026", "...") for v in b.find(cls="UILabel") if v.text}
    missing = [t for t in APP_MENU if t not in shown]
    assert not missing, "not in the app menu: %r (shown: %r)" % (missing, sorted(shown))
    extra = [t for t in NOT_IN_APP_MENU if t in shown]
    assert not extra, "still in the app menu: %r" % extra
    _close_popups(b)


def test_the_website_link_is_the_makers_site_and_source_stays_on_github(b):
    """`wm.url_open_preset`: the website preset opens https://www.arshlevon.com, the source
    preset the GitHub repository."""
    b.reset()
    got = b.py("import bpy\n"
               "from bl_operators.wm import WM_OT_url_open_preset as P\n"
               "result = [P.lookup_url_from_type('SHARIT'), P.lookup_url_from_type('SHARIT_SOURCE')]")
    assert got[0] == "https://www.arshlevon.com", got
    assert got[1].startswith("https://github.com/arshlevon/"), got

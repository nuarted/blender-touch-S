# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Preferences ends with a Donate section: a heading, a line of text and a Donate button that
opens SHARiT's one donation link in Safari.

Blender's sources: the section is an item of Preferences' `active_section`
(`rna_enum_preference_section_items`, `rna_userdef.cc`: "DONATE", last), and its panel
`USERPREF_PT_donate` (`space_userpref.py`, `bl_context = "donate"`) draws a row disabled while
`bl_operators.wm.SHARIT_DONATE_URL` is empty, holding `wm.url_open` with that link.
`wm.url_open` opens it with Python's `webbrowser`, which on iOS calls
`-[UIApplication openURL:options:completionHandler:]` (`webbrowser.IOSBrowser`).

The test has the app replace UIApplication's `openURL:options:completionHandler:` for its
duration with a recorder (`_sharit_frame.open_url_record`), so the tap reaches the system call without leaving the app. Its own hook empties the
link for the greyed-out case and puts the shipped one back. Both are restored at the end."""

import time
import prefs_steps as prefs

# The shipped link, read from where it is kept (`bl_operators.wm`).
SHIPPED = "import bl_operators.wm\nresult = bl_operators.wm.SHARIT_DONATE_URL"

# The app's recorder in place of UIApplication's openURL:options:completionHandler:
# (`sharit_dev_bench.mm`: a native block; a ctypes callback cannot be called in the app).
HOOK_ON = "import _sharit_frame\n_sharit_frame.open_url_record(True)\nresult = True\n"
HOOK_OFF = "import _sharit_frame\n_sharit_frame.open_url_record(False)\n"
OPENED = "import _sharit_frame\nresult = _sharit_frame.open_url_recorded()\n"
SET_URL = ("import bl_operators.wm\n"
           "bl_operators.wm.SHARIT_DONATE_URL = %r\n"
           "for w in bpy.context.window_manager.windows:\n"
           "    for a in w.screen.areas:\n"
           "        a.tag_redraw()\n")
SECTION = "result = bpy.context.preferences.active_section"


def _buttons(b):
    return [but for block in b.blender_ui() for but in block.get("buttons", [])]


def _nav_button(b):
    found = [but for but in _buttons(b)
             if but.get("prop") == "active_section" and but.get("text") == "Buy Me Coffee"]
    return found[0] if found else None


def _donate_button(b):
    found = [but for but in _buttons(b)
             if but.get("op") == "wm.url_open" and but.get("text") == "Buy Me Coffee"]
    return found[0] if found else None


def _tap(b, but):
    x, y, w, h = but["f"]
    b.tap((x + w / 2.0, y + h / 2.0), settle=0.6)


def _open_donate(b):
    # (Donate isn't native yet: Blender's own Preferences, by the native sheet's sidebar; then
    # Blender's own list's Donate, as before.)
    # (Buy Me Coffee is native in the sheet since 12-07: Blender's own panel, opened by script at
    # another section, then its own list's Buy Me Coffee, as before.)
    prefs.open_blender_by_script(b, "INTERFACE")
    b.wait_until(lambda: _nav_button(b), timeout=6.0, what="the Donate section in the list")
    _scroll_to_the_lists_end(b)
    _tap(b, _nav_button(b))
    b.wait_until(lambda: b.py(SECTION) == "DONATE", timeout=4.0, what="the Donate section shown")
    b.wait_until(lambda: _donate_button(b), timeout=4.0, what="the Donate button")


def _scroll_to_the_lists_end(b):
    """Donate is last in the sections' list, below what the sheet shows on a small window: the
    list is dragged up (from its last item seen to its first, twice; Blender stops it at its
    end), as a person scrolls it, then Donate's frame is read again."""
    for _ in range(2):
        names = [but for but in _buttons(b) if but.get("prop") == "active_section"]
        top = min(names, key=lambda but: but["f"][1])
        seen = [but for but in names if but["text"] in ("File Paths", "Save & Load", "System")]
        if not seen:
            break
        x, y, w, h = seen[0]["f"]
        tx, ty, tw, th = top["f"]
        b.drag((x + w / 2.0, y + h / 2.0), (x + w / 2.0, ty + th / 2.0))
        time.sleep(0.5)


def _close(b):
    prefs.close_blender(b)


def test_preferences_has_a_donate_section_whose_button_opens_the_link(b):
    b.reset()
    # Blender's own description: the section, last, and its panel.
    items = b.py("result = [i.identifier for i in "
                 "bpy.types.Preferences.bl_rna.properties['active_section'].enum_items]")
    assert items[-1] == "DONATE", items
    assert b.py("result = getattr(bpy.types, 'USERPREF_PT_donate', None) is not None and "
                "bpy.types.USERPREF_PT_donate.bl_context == 'donate'")
    shipped = b.py(SHIPPED)
    assert shipped.startswith("https://buy.stripe.com/"), \
        "the shipped link is not a Stripe Payment Link: %r" % shipped
    section = b.py(SECTION)
    b.py(HOOK_ON)
    try:
        _open_donate(b)
        # The shipped link: the button is live, and a tap gives that very link to
        # UIApplication's openURL (and nothing else: no address of the test's own).
        b.wait_until(lambda: not _donate_button(b).get("disabled"), timeout=4.0,
                     what="the Donate button live with the shipped link")
        _tap(b, _donate_button(b))
        b.wait_until(lambda: b.py(OPENED), timeout=4.0, what="openURL called")
        assert b.py(OPENED) == [shipped], b.py(OPENED)
        # No link (the test's own hook empties it): greyed out, and a tap opens nothing.
        b.py(SET_URL % "")
        b.wait_until(lambda: _donate_button(b).get("disabled"), timeout=4.0,
                     what="the Donate button greyed out without a link")
        b.py(HOOK_ON)  # (Clears what was recorded.)
        _tap(b, _donate_button(b))
        time.sleep(0.8)
        assert b.py(OPENED) == [], "a greyed-out Donate opened %r" % b.py(OPENED)
        _close(b)
    finally:
        b.py(SET_URL % shipped)
        b.py(HOOK_OFF)
        # (Read as "" when the section kept is one Blender hides now: Developer Tools without
        # Developer Extras, Experimental outside an alpha. Nothing to put back then.)
        if section:
            b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_in_classic_the_donate_section_is_in_blenders_own_preferences(b):
    """Classic: the same section in Blender's own Preferences window, its button live."""
    b.reset("CLASSIC")
    section = b.py(SECTION)
    try:
        b.py("bpy.ops.screen.userpref_show(section='DONATE')\n")
        b.wait_until(lambda: _nav_button(b) and _donate_button(b), timeout=8.0,
                     what="the Donate section and its button in Classic")
        assert b.py(SECTION) == "DONATE"
        assert not _donate_button(b).get("disabled"), _donate_button(b)
    finally:
        # (Read as "" when the section kept is one Blender hides now: Developer Tools without
        # Developer Extras, Experimental outside an alpha. Nothing to put back then.)
        if section:
            b.py("bpy.context.preferences.active_section = %r\n" % section)
        b.reset("TOUCH")

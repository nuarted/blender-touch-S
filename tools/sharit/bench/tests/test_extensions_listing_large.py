# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Get Extensions with a repository's full listing (the master's order, 12-08: once
extensions.blender.org had been synced, 1438 packages, opening Get Extensions got the app killed
for memory: the page made a native card for every package).

The listing is generated, no download: a remote repository whose synced listing
(`<repository>/.blender_ext/index.json`, the file `extensions.repo_sync` writes, in the same
format as extensions.blender.org's: `{"version": "v1", "blocklist": [], "data": [...]}`) holds
1500 add-ons. Blender's Get Extensions (`extensions_panel_draw`) lists them under Available; in
Touch the list makes only the rows on screen, and a package's details are made when it is
picked. The page is opened, the list scrolled to its last package, searched
(`extension_search`), a package picked; the app goes on, its peak memory and the time to open
the page are recorded (`results/extensions_listing.json`)."""

import json
import os
import time

import bench
import prefs_steps as prefs

COUNT = 1500
REPO = "sharit_bench_big"

LISTING = '''import os, json
_e = bpy.context.preferences.extensions
_s = bpy.context.preferences.system
_s.use_online_access = True
_e.use_online_access_handled = True
# (The bench's own listing only: another remote repository, extensions.blender.org, would be
# checked over the network when the page opens. Turned off while the test runs, back after.)
_off = []
for _o in _e.repos:
    if _o.use_remote_url and _o.module != %(repo)r and _o.enabled:
        _o.enabled = False
        _off.append(_o.module)
from bl_pkg.cli.blender_ext import path_to_url
_d = os.path.join(os.path.expanduser('~/Documents'), 'ext_bench', 'big_remote')
os.makedirs(_d, exist_ok=True)
if not any(r.module == %(repo)r for r in _e.repos):
    _e.repos.new(name='Bench Big', module=%(repo)r, remote_url=path_to_url(_d))
_r = [r for r in _e.repos if r.module == %(repo)r][0]
_cache = os.path.join(_r.directory, '.blender_ext')
os.makedirs(_cache, exist_ok=True)
_data = [{"id": "bench_pkg_%%04d" %% i, "schema_version": "1.0.0",
          "name": "Bench Package %%04d" %% i, "version": "1.0.%%d" %% (i %% 7),
          "tagline": "A generated package, number %%d" %% i,
          "archive_hash": "sha256:" + ("%%064x" %% i), "archive_size": 1000 + i,
          "archive_url": "./bench_pkg_%%04d-1.0.0.zip" %% i, "type": "add-on",
          "blender_version_min": "4.2.0", "website": "https://example.invalid/%%d" %% i,
          "maintainer": "SHARiT bench", "license": ["SPDX:GPL-3.0-or-later"],
          "tags": ["Development"]} for i in range(1, %(count)d + 1)]
with open(os.path.join(_cache, 'index.json'), 'w') as _f:
    json.dump({"version": "v1", "blocklist": [], "data": _data}, _f)
bpy.ops.extensions.repo_refresh_all()
import sharit_addons
_page = json.loads(sharit_addons.extensions_json())
result = [len(_page.get('available', [])), _off]
''' % {"repo": REPO, "count": COUNT}

CLEAN = '''import os, shutil
_e = bpy.context.preferences.extensions
for _r in list(_e.repos):
    if _r.module == %(repo)r:
        shutil.rmtree(os.path.join(_r.directory, '.blender_ext'), ignore_errors=True)
        _e.repos.remove(_r)
for _o in _e.repos:
    if _o.module in %(off)r:
        _o.enabled = True
bpy.context.preferences.system.use_online_access = %(online)r
_e.use_online_access_handled = %(handled)r
bpy.context.window_manager.extension_search = ''
# (Closing the native Preferences saves them: saved again now, without the bench's repository
# and with online access as it was, so a later launch doesn't read them back.)
bpy.ops.wm.save_userpref()
result = [r.module for r in _e.repos]
'''

ONLINE = ("_p = bpy.context.preferences\n"
          "result = [_p.system.use_online_access, _p.extensions.use_online_access_handled]")

CHECKING = ("import json, sharit_addons\n"
            "result = bool(json.loads(sharit_addons.extensions_json()).get('operation_in_progress'))")

PEAK = "import resource\nresult = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // (1024 * 1024)"


def _page_scroll_to(b, scroller, tries=8, **how):
    """The page scrolled (by a drag beside the list, which scrolls itself) until `how` shows."""
    for _ in range(tries):
        found = [v for v in b.find(**how) if v.reachable and v.shown_fully]
        if found:
            return found[0]
        x, y, w, h = scroller.visible
        px = x + 14.0
        b.drag((px, y + h * 0.8), (px, y + h * 0.3), ms=350, end_hold_ms=250, settle=0.2)
        b.wait_still(scroller)
    raise AssertionError("no view for %r after scrolling the page" % (how,))


def _rows(b):
    """The list's rows on screen; None while the page is being built again (the search does)."""
    try:
        return [v.text for v in b.find(cls="SKListRowCell", inside=_list(b))]
    except (AssertionError, IndexError) as e:
        if isinstance(e, AssertionError) and "is gone" not in str(e) and "no view" not in str(e):
            raise
        return None


def _settled(b, tries=5):
    """The list at rest (found again if the page was built again meanwhile)."""
    for _ in range(tries):
        try:
            b.wait_still(_list(b))
            return
        except AssertionError as e:
            if "is gone" not in str(e):
                raise
            time.sleep(0.5)
    b.wait_still(_list(b))


def _list(b):
    return b.one(cls="SKListView", inside=b.one(ident=prefs.DETAIL))


def _clean(b, online, off=()):
    left = b.py(CLEAN % {"repo": REPO, "online": online[0], "handled": online[1], "off": list(off)})
    assert REPO not in left, left


def test_get_extensions_with_a_full_listing_opens_scrolls_and_searches(b):
    online = b.py(ONLINE)
    off = []
    _clean(b, online)
    try:
        available, off = b.py(LISTING)
        assert available == COUNT, "the generated listing lists %r packages" % available
        peak_before = b.py(PEAK)
        prefs.open_native(b)
        t0 = time.time()
        prefs.show_section(b, "Get Extensions")
        b.wait_for(timeout=20.0, cls="SKListView", inside=b.one(ident=prefs.DETAIL))
        opened = time.time() - t0
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        # (Opening the page starts Blender's own "Checking for Extension Updates"; when it ends the
        # listing changes and the page is built again. Waited for first, so the list the test
        # flicks, searches and picks in is the one that stays.)
        b.wait_until(lambda: b.py(CHECKING) is False, timeout=30.0,
                     what="Blender's check for extension updates done")
        time.sleep(1.0)
        # Flicked through, top to bottom, as a finger does (each flick 60 ms: the table moves on
        # by itself, making only the rows that come on screen). (Found again at each flick: the
        # page is built again when Blender's listing changes, a repository's status.)
        for _ in range(30):
            x, y, w, h = _list(b).visible
            cx = x + w / 2.0
            b.drag((cx, y + h * 0.85), (cx, y + h * 0.1), ms=60, settle=0.05)
        _settled(b)
        assert b.py("result = 1") == 1, "the app died scrolling the list"
        # The last package, by the search (Blender's `extension_search`, which the page filters by).
        b.py("bpy.context.window_manager.extension_search = 'Package %04d'\nresult = 1" % COUNT)
        b.wait_until(lambda: _rows(b) ==
                     ["Bench Package %04d" % COUNT], timeout=8.0,
                     what="the search leaves the last package")
        b.tap(b.wait_at_rest(text="Bench Package %04d" % COUNT, cls="SKListRowCell"), settle=0.8)
        install = _page_scroll_to(b, scroller, cls="SKButton", text="Install")
        assert install, "no Install for the picked package"
        peak_after = b.py(PEAK)
        with open(os.path.join(bench.BENCH_DIR, "results", "extensions_listing.json"), "w") as f:
            json.dump({"packages": available, "open_seconds": round(opened, 2),
                       "peak_mb_before": peak_before, "peak_mb_after": peak_after}, f)
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _clean(b, online, off)

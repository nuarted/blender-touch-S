# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Extensions and add-ons installed in -=S=- (the master's task, 12-07: testers of the public beta
will try installing add-ons).

Blender's extensions system (`scripts/addons_core/bl_pkg`) runs its command line tool,
`cli/blender_ext.py`, as a subprocess for every install, update and removal. The iPad (and the
iPad app on a Mac) can't start one: the app sandbox refuses it (`PermissionError`, EPERM), so
Install from Disk failed, and the failure left the repository locked ("lock exists ... held by this
session") for every later try. In -=S=- the tool runs inside the app on a thread of its own
(`bl_extension_utils._command_output_from_json_0_in_process`).

Written from Blender's manual: Extensions > Getting Started (an extension is a `.zip` with a
`blender_manifest.toml` and, for an add-on, an `__init__.py`; the manifest's required values) and
Preferences > Get Extensions ("Install from Disk: install an extension from a .zip package. This
is installed to a Local Repository"; "Any installed extension can be removed"), and the legacy
add-on install (Preferences > Add-ons, `preferences.addon_install`). No network: the remote
repository is a `file://` one served from a local folder (with Allow Online Access set on for that
test and put back after).
"""

import os
import zipfile

import test_usd as usd

EXT_ID = "sharit_bench_ext"
MODULE = "bl_ext.user_default." + EXT_ID
MANIFEST = '''schema_version = "1.0.0"
id = "%s"
version = "%s"
name = "SHARiT Bench Extension"
tagline = "A tiny add-on for testing installs"
maintainer = "SHARiT bench"
type = "add-on"
blender_version_min = "4.2.0"
license = ["SPDX:GPL-3.0-or-later"]
'''
INIT = '''import bpy
VERSION = %r
class SHARIT_OT_bench_ext(bpy.types.Operator):
    bl_idname = "sharit_bench.ext"
    bl_label = "SHARiT Bench Extension"
    def execute(self, context):
        return {'FINISHED'}
def register():
    bpy.utils.register_class(SHARIT_OT_bench_ext)
def unregister():
    bpy.utils.unregister_class(SHARIT_OT_bench_ext)
'''
LEGACY = '''bl_info = {"name": "SHARiT Bench Legacy", "blender": (4, 2, 0), "category": "Development"}
import bpy
class SHARIT_OT_bench_legacy(bpy.types.Operator):
    bl_idname = "sharit_bench.legacy"
    bl_label = "SHARiT Bench Legacy"
    def execute(self, context):
        return {'FINISHED'}
def register():
    bpy.utils.register_class(SHARIT_OT_bench_legacy)
def unregister():
    bpy.utils.unregister_class(SHARIT_OT_bench_legacy)
'''

REPO = ("_repos = bpy.context.preferences.extensions.repos\n"
        "_index = [i for i, r in enumerate(_repos) if r.module == 'user_default'][0]\n"
        "_dir = _repos[_index].directory\n")
# What the app holds: the add-on enabled, its operator registered, its files in the repository,
# the repository's lock left.
STATE = REPO + (
    "import os\n"
    "result = {'enabled': '%s' in bpy.context.preferences.addons,\n"
    "          'operator': hasattr(bpy.types, 'SHARIT_BENCH_OT_ext'),\n"
    "          'files': os.path.isdir(os.path.join(_dir, '%s')),\n"
    "          'lock': os.path.exists(os.path.join(_dir, '.blender_ext', 'index.lock'))}\n" % (MODULE, EXT_ID))


def _dir(b):
    path = os.path.join(b.docs, "ext_bench")
    os.makedirs(path, exist_ok=True)
    return path


def _zip(b, version="1.0.0", manifest=True):
    name = "%s-%s.zip" % (EXT_ID, version)
    with zipfile.ZipFile(os.path.join(_dir(b), name), "w") as f:
        if manifest:
            f.writestr("blender_manifest.toml", MANIFEST % (EXT_ID, version))
        f.writestr("__init__.py", INIT % version)
    return name


def _zip_other(b, ext_id):
    """A second extension: its own id and its own operator (`<id>.run`)."""
    name = "%s-1.0.0.zip" % ext_id
    init = INIT.replace("SHARIT_OT_bench_ext", "SHARIT_OT_" + ext_id).replace('"sharit_bench.ext"', '"%s.run"' % ext_id)
    with zipfile.ZipFile(os.path.join(_dir(b), name), "w") as f:
        f.writestr("blender_manifest.toml", (MANIFEST % (ext_id, "1.0.0")).replace("SHARiT Bench Extension", "SHARiT Bench Two"))
        f.writestr("__init__.py", init % "1.0.0")
    return name


def _clean(b):
    """No bench extension or legacy add-on left from an earlier run, the repository unlocked."""
    b.py(REPO +
         "import os, shutil\n"
         "for m in ('%s', 'sharit_bench_legacy'):\n"
         "    if m in bpy.context.preferences.addons:\n"
         "        bpy.ops.preferences.addon_disable(module=m)\n"
         "_lock = os.path.join(_dir, '.blender_ext', 'index.lock')\n"
         "if os.path.exists(_lock):\n"
         "    os.remove(_lock)\n"
         "if os.path.isdir(os.path.join(_dir, '%s')):\n"
         "    bpy.ops.extensions.package_uninstall(repo_index=_index, pkg_id='%s')\n"
         "for _p in bpy.utils.script_paths_pref() + [bpy.utils.user_resource('SCRIPTS', path='addons')]:\n"
         "    _f = os.path.join(_p, 'sharit_bench_legacy.py')\n"
         "    if os.path.exists(_f):\n"
         "        os.remove(_f)\n"
         "result = None" % (MODULE, EXT_ID, EXT_ID))


def _install(b, name):
    """Install from Disk by its operator (as a script would)."""
    return b.py(
        "import os\n"
        "try:\n"
        "    result = sorted(bpy.ops.extensions.package_install_files(\n"
        "        filepath=os.path.join(os.path.expanduser('~/Documents'), 'ext_bench', %r),\n"
        "        repo='user_default', enable_on_install=True))\n"
        "except RuntimeError as ex:\n"
        "    result = 'ERROR ' + str(ex)\n" % name)


def test_install_from_disk_through_the_file_sheet_installs_and_enables_it(b):
    """Preferences > Get Extensions > Install from Disk... (the menu item's own operator, invoked
    as the item invokes it): the native file sheet comes up; the zip picked there is installed
    into the local repository and enabled, its operator registered, and no lock is left."""
    usd._selector_closed(b)
    _clean(b)
    name = _zip(b)
    try:
        b.py("bpy.ops.extensions.package_install_files('INVOKE_DEFAULT')\nresult = None")
        usd.picker.wait_selector(b, "open")
        assert usd.picker.files(b, "pick:ext_bench/" + name).startswith("picked")
        b.wait_until(lambda: b.py(STATE)["enabled"], timeout=20.0,
                     what="the extension installed and enabled (%r)" % b.py(STATE))
        state = b.py(STATE)
        assert state == {"enabled": True, "operator": True, "files": True, "lock": False}, state
    finally:
        _clean(b)


def test_an_installed_extension_is_disabled_enabled_updated_and_removed(b):
    """Its checkbox off and on (`preferences.addon_disable` / `addon_enable`), a newer zip
    installed over it, then removed (`extensions.package_uninstall`): its files go, and the
    repository is never left locked."""
    _clean(b)
    try:
        assert _install(b, _zip(b)) == ["FINISHED"]
        assert b.py(STATE) == {"enabled": True, "operator": True, "files": True, "lock": False}
        b.py("bpy.ops.preferences.addon_disable(module=%r)\nresult = None" % MODULE)
        state = b.py(STATE)
        assert not state["enabled"] and not state["operator"], state
        b.py("bpy.ops.preferences.addon_enable(module=%r)\nresult = None" % MODULE)
        assert b.py(STATE)["operator"], b.py(STATE)
        assert _install(b, _zip(b, version="1.1.0")) == ["FINISHED"]
        version = b.py("import sys\nresult = sys.modules[%r].VERSION" % MODULE)
        assert version == "1.1.0", version
        assert not b.py(STATE)["lock"]
        removed = b.py(REPO + "result = sorted(bpy.ops.extensions.package_uninstall("
                       "repo_index=_index, pkg_id=%r))" % EXT_ID)
        assert removed == ["FINISHED"], removed
        assert b.py(STATE) == {"enabled": False, "operator": False, "files": False, "lock": False}
    finally:
        _clean(b)


def test_a_zip_without_a_manifest_is_refused_and_leaves_the_repository_usable(b):
    """A zip that is no extension (no manifest) is refused with an error, and the repository is
    left unlocked: a good zip installs right after."""
    _clean(b)
    try:
        bad = _zip(b, version="9.9.9", manifest=False)
        result = _install(b, bad)
        assert result != ["FINISHED"] or not b.py(STATE)["files"], result
        assert not b.py(STATE)["lock"], "the repository left locked"
        assert _install(b, _zip(b)) == ["FINISHED"]
        assert b.py(STATE)["enabled"]
    finally:
        _clean(b)


def test_a_legacy_add_on_installs_and_enables(b):
    """Preferences > Add-ons, the legacy install of a single .py (`preferences.addon_install`),
    then enabled: its operator registers."""
    _clean(b)
    with open(os.path.join(_dir(b), "sharit_bench_legacy.py"), "w") as f:
        f.write(LEGACY)
    try:
        result = b.py(
            "import os\n"
            "r = bpy.ops.preferences.addon_install(filepath=os.path.join(os.path.expanduser('~/Documents'),"
            " 'ext_bench', 'sharit_bench_legacy.py'))\n"
            "bpy.ops.preferences.addon_enable(module='sharit_bench_legacy')\n"
            "result = [sorted(r), 'sharit_bench_legacy' in bpy.context.preferences.addons,"
            " hasattr(bpy.types, 'SHARIT_BENCH_OT_legacy')]")
        assert result == [["FINISHED"], True, True], result
    finally:
        _clean(b)


# --- More of what a tester will do (the master, 12-08) ----------------------------------------

import time  # noqa: E402

import test_reports as reports  # noqa: E402

TWO = "sharit_bench_two"
EXT_TWO = "sharit_bench_ext_two"
LOCK_TWO = ("import os\n"
            "_r = [r for r in bpy.context.preferences.extensions.repos if r.module == %r]\n"
            "result = bool(_r) and os.path.exists(os.path.join(_r[0].directory, '.blender_ext', 'index.lock'))" % TWO)
BUSY = STATE.replace("result = {", "_busy = {").replace("}\n", "}\nresult = _busy['lock']\n")


def _big_zip(b, megabytes=1200):
    """An extension zip with one large file in it (stored), so its install takes a second or more.
    (Not many small files: after an install Blender looks through the extension's folder on the
    app's own thread, and 30000 files held the app there, as they would on a desktop.)"""
    name = "%s-2.0.0.zip" % EXT_ID
    path = os.path.join(_dir(b), name)
    chunk = os.urandom(1024 * 1024)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_STORED) as f:
        f.writestr("blender_manifest.toml", MANIFEST % (EXT_ID, "2.0.0"))
        f.writestr("__init__.py", INIT % "2.0.0")
        with f.open("data.bin", "w", force_zip64=True) as data:
            for _ in range(megabytes):
                data.write(chunk)
    return name


def _install_by_sheet(b, name, repo=None):
    """Install from Disk through the native file sheet; returns when the zip is handed over (the
    install then runs as a modal operator, as from the menu)."""
    b.py("bpy.ops.extensions.package_install_files('INVOKE_DEFAULT'%s)\nresult = None"
         % (", repo=%r" % repo if repo else ""))
    usd.picker.wait_selector(b, "open")
    assert usd.picker.files(b, "pick:ext_bench/" + name).startswith("picked")


def _second_repo(b, make):
    """A second local repository (Preferences > Get Extensions > Repositories > Add Local), made or
    removed."""
    if make:
        b.py("import os\n"
             "_d = os.path.join(os.path.expanduser('~/Documents'), 'ext_bench', 'repo_two')\n"
             "os.makedirs(_d, exist_ok=True)\n"
             "if not any(r.module == %r for r in bpy.context.preferences.extensions.repos):\n"
             "    bpy.context.preferences.extensions.repos.new(name='Bench Two', module=%r,"
             " custom_directory=_d)\n"
             "result = None" % (TWO, TWO))
    else:
        b.py("_repos = bpy.context.preferences.extensions.repos\n"
             "for _r in list(_repos):\n"
             "    if _r.module == %r:\n"
             "        _i = list(_repos).index(_r)\n"
             "        if 'bl_ext.%s.%s' in bpy.context.preferences.addons:\n"
             "            bpy.ops.preferences.addon_disable(module='bl_ext.%s.%s')\n"
             "        if __import__('os').path.isdir(__import__('os').path.join(_r.directory, %r)):\n"
             "            bpy.ops.extensions.package_uninstall(repo_index=_i, pkg_id=%r)\n"
             "        _repos.remove(_r)\n"
             "result = None" % (TWO, TWO, EXT_TWO, TWO, EXT_TWO, EXT_TWO, EXT_TWO))


def test_the_app_keeps_running_during_a_long_install(b):
    """A large extension installs (seconds): meanwhile the timeline plays on (its frames advance)
    and a script answers, as the install runs on a thread of its own, not on the app's."""
    usd._selector_closed(b)
    _clean(b)
    big = _big_zip(b)
    try:
        b.py("s = bpy.context.scene\ns.frame_set(1)\ns.frame_end = 100000\n"
             "bpy.ops.screen.animation_play()\nresult = None")
        _install_by_sheet(b, big, repo="user_default")
        b.wait_until(lambda: b.py(BUSY), timeout=10.0, what="the install running")
        seen = []
        while b.py(BUSY):
            seen.append((time.monotonic(), b.py("result = bpy.context.scene.frame_current")))
            time.sleep(0.25)
        assert len(seen) >= 2, "the install was too short to tell (%d samples)" % len(seen)
        assert seen[-1][1] > seen[0][1], "the frames stood still during the install: %r" % seen
        b.wait_until(lambda: b.py(STATE)["enabled"], timeout=20.0, what="the extension installed")
        assert not b.py(STATE)["lock"]
    finally:
        b.py("if bpy.context.screen.is_animation_playing:\n    bpy.ops.screen.animation_play()\nresult = None")
        os.remove(os.path.join(_dir(b), big))
        _clean(b)


def test_two_installs_at_once_and_a_refresh_meanwhile_all_complete(b):
    """A large install into User Default and, while it runs, a small one into a second local
    repository (two commands at once, each on its thread) and Refresh Local: both extensions end up
    installed and enabled, and neither repository is left locked."""
    usd._selector_closed(b)
    _clean(b)
    _second_repo(b, True)
    big = _big_zip(b)
    small = _zip_other(b, EXT_TWO)
    try:
        _install_by_sheet(b, big, repo="user_default")
        b.wait_until(lambda: b.py(BUSY), timeout=10.0, what="the large install running")
        _install_by_sheet(b, small, repo=TWO)
        refreshed = b.py("result = sorted(bpy.ops.extensions.repo_refresh_all())")
        assert refreshed == ["FINISHED"], refreshed
        b.wait_until(lambda: not b.py(BUSY) and not b.py(LOCK_TWO), timeout=30.0,
                     what="both installs finished")
        both = b.py("result = sorted(m for m in bpy.context.preferences.addons.keys() if 'sharit_bench' in m)")
        assert both == ["bl_ext.%s.%s" % (TWO, EXT_TWO), MODULE], both
    finally:
        os.remove(os.path.join(_dir(b), big))
        _second_repo(b, False)
        _clean(b)


def test_a_broken_zip_gives_a_clean_error_and_no_lock(b):
    """A file named .zip that is no zip, picked in Install from Disk's sheet: the report capsule
    shows an error that says so (no Python traceback), and the repository is not left locked: a
    good zip installs right after."""
    usd._selector_closed(b)
    _clean(b)
    with open(os.path.join(_dir(b), "broken.zip"), "wb") as f:
        f.write(b"this is not a zip file\n" * 100)
    try:
        _install_by_sheet(b, "broken.zip", repo="user_default")
        b.wait_until(lambda: "rror" in reports._row(b), timeout=15.0,
                     what="an error on the report row (%r)" % reports._row(b))
        row = reports._row(b)
        assert "Traceback" not in row and "PermissionError" not in row, row
        assert not b.py(STATE)["lock"], "the repository left locked"
        assert not b.py(STATE)["files"]
        assert _install(b, _zip(b)) == ["FINISHED"]
    finally:
        _clean(b)


# --- A remote repository (the master, 12-08): what testers use most, Get Extensions > Install --

REMOTE = "sharit_bench_remote"
REMOTE_MODULE = "bl_ext.%s.%s" % (REMOTE, EXT_ID)
# The remote repository's index and its zips, made by the extensions tool's own `server-generate`
# (Extensions > Getting Started: "Creating a Static Extensions Repository"), run in the app.
SERVER_GENERATE = (
    "import os, sys\n"
    "from bl_pkg import bl_extension_utils as _u\n"
    "_d = os.path.join(os.path.expanduser('~/Documents'), 'ext_bench', 'remote')\n"
    "_m = [m for batch in _u._command_output_from_json_0_in_process(['server-generate', '--repo-dir', _d], False)"
    " for m in batch]\n"
    "result = [m for m in _m if m[0] in ('ERROR', 'FATAL_ERROR')]\n")
REMOTE_STATE = (
    "import os\n"
    "_r = [r for r in bpy.context.preferences.extensions.repos if r.module == %r]\n"
    "_dir = _r[0].directory if _r else ''\n"
    "result = {'enabled': %r in bpy.context.preferences.addons,\n"
    "          'files': bool(_dir) and os.path.isdir(os.path.join(_dir, %r)),\n"
    "          'lock': bool(_dir) and os.path.exists(os.path.join(_dir, '.blender_ext', 'index.lock'))}\n"
    % (REMOTE, REMOTE_MODULE, EXT_ID))
REMOTE_INDEX = ("_repos = bpy.context.preferences.extensions.repos\n"
                "_index = [i for i, r in enumerate(_repos) if r.module == %r][0]\n" % REMOTE)


def _publish(b, version):
    """The remote's folder holds this version of the extension only, and its index lists it."""
    remote = os.path.join(_dir(b), "remote")
    os.makedirs(remote, exist_ok=True)
    for f in os.listdir(remote):
        os.remove(os.path.join(remote, f))
    with zipfile.ZipFile(os.path.join(remote, "%s-%s.zip" % (EXT_ID, version)), "w") as f:
        f.writestr("blender_manifest.toml", MANIFEST % (EXT_ID, version))
        f.writestr("__init__.py", INIT % version)
    errors = b.py(SERVER_GENERATE)
    assert errors == [], errors
    assert os.path.exists(os.path.join(remote, "index.json")), os.listdir(remote)


def _remote_repo(b, make):
    """Preferences > Get Extensions > Repositories > Add Remote Repository, its URL a `file://` one
    (made, active), or removed with its extension. Installing from a remote repository needs Allow
    Online Access even for a `file://` URL (the Install operator's poll): it is set on while the
    repository exists and put back after."""
    if make:
        return b.py("import os, sys\n"
             "_e = bpy.context.preferences.extensions\n"
             "_s = bpy.context.preferences.system\n"
             "bpy.app.driver_namespace['sharit_bench_online'] = (_s.use_online_access, _e.use_online_access_handled)\n"
             "_s.use_online_access = True\n"
             "_d = os.path.join(os.path.expanduser('~/Documents'), 'ext_bench', 'remote')\n"
             "from bl_pkg.cli.blender_ext import path_to_url\n"
             "_url = path_to_url(_d)\n"
             "if not any(r.module == %r for r in _e.repos):\n"
             "    _e.repos.new(name='Bench Remote', module=%r, remote_url=_url)\n"
             "_e.active_repo = [i for i, r in enumerate(_e.repos) if r.module == %r][0]\n"
             "result = [bpy.app.online_access, _e.repos[_e.active_repo].use_remote_url]" % (REMOTE, REMOTE, REMOTE))
    else:
        b.py("import os\n"
             "_e = bpy.context.preferences.extensions\n"
             "for _r in list(_e.repos):\n"
             "    if _r.module == %r:\n"
             "        _i = list(_e.repos).index(_r)\n"
             "        if %r in bpy.context.preferences.addons:\n"
             "            bpy.ops.preferences.addon_disable(module=%r)\n"
             "        _lock = os.path.join(_r.directory, '.blender_ext', 'index.lock')\n"
             "        if os.path.exists(_lock):\n"
             "            os.remove(_lock)\n"
             "        if os.path.isdir(os.path.join(_r.directory, %r)):\n"
             "            bpy.ops.extensions.package_uninstall(repo_index=_i, pkg_id=%r)\n"
             "        _e.repos.remove(_r)\n"
             "_saved = bpy.app.driver_namespace.pop('sharit_bench_online', None)\n"
             "if _saved is not None:\n"
             "    bpy.context.preferences.system.use_online_access = _saved[0]\n"
             "    _e.use_online_access_handled = _saved[1]\n"
             "result = None" % (REMOTE, REMOTE_MODULE, REMOTE_MODULE, EXT_ID, EXT_ID))


def test_a_remote_repository_syncs_installs_updates_and_removes(b):
    """A remote repository served from a local folder (`file://`, its index made by
    `server-generate`): Check for Updates syncs its listing (`extensions.repo_sync`), Install
    (`extensions.package_install`, the button in Get Extensions) installs and enables 1.0.0; a newer
    version is published, synced again, and Install Available Updates
    (`extensions.package_upgrade_all`, the active repository) brings 1.1.0; then it is removed.
    No lock is left at any point."""
    _remote_repo(b, False)
    _publish(b, "1.0.0")
    try:
        made = _remote_repo(b, True)
        assert made == [True, True], made
        synced = b.py(REMOTE_INDEX + "result = sorted(bpy.ops.extensions.repo_sync(repo_index=_index))")
        assert synced == ["FINISHED"], synced
        listed = b.py(REMOTE_INDEX + "from bl_pkg import repo_cache_store_ensure\n"
                      "_c = list(repo_cache_store_ensure().pkg_manifest_from_remote_ensure(\n"
                      "    error_fn=print, directory_subset={_repos[_index].directory}))\n"
                      "result = [sorted(m or {}) for m in _c]")
        assert listed == [[EXT_ID]], listed
        state = b.py(REMOTE_STATE)
        assert state == {"enabled": False, "files": False, "lock": False}, state

        # The update check's sync (`bl_extension_notify`, as it calls it: `--force-exit-ok`) leaves
        # the app's `sys.unraisablehook` alone (in a process of its own it would silence it there).
        hook = b.py(REMOTE_INDEX + "import sys\n"
                    "from bl_pkg import bl_extension_utils as _u\n"
                    "_before = sys.unraisablehook\n"
                    "_m = [m for batch in _u.repo_sync(directory=_repos[_index].directory, remote_name='Bench Remote',"
                    " remote_url=_repos[_index].remote_url, online_user_agent='', access_token='', timeout=10.0,"
                    " use_idle=False, python_args=(), force_exit_ok=True) for m in batch]\n"
                    "result = [sys.unraisablehook is _before, [m for m in _m if m[0] in ('ERROR', 'FATAL_ERROR')]]")
        assert hook == [True, []], hook

        installed =b.py(REMOTE_INDEX + "result = sorted(bpy.ops.extensions.package_install("
                         "repo_index=_index, pkg_id=%r, enable_on_install=True))" % EXT_ID)
        assert installed == ["FINISHED"], installed
        state = b.py(REMOTE_STATE)
        assert state == {"enabled": True, "files": True, "lock": False}, state
        version = b.py("import sys\nresult = sys.modules[%r].VERSION" % REMOTE_MODULE)
        assert version == "1.0.0", version

        _publish(b, "1.1.0")
        synced = b.py(REMOTE_INDEX + "result = sorted(bpy.ops.extensions.repo_sync(repo_index=_index))")
        assert synced == ["FINISHED"], synced
        upgraded = b.py("result = sorted(bpy.ops.extensions.package_upgrade_all(use_active_only=True))")
        assert upgraded == ["FINISHED"], upgraded
        version = b.py("import sys\nresult = sys.modules[%r].VERSION" % REMOTE_MODULE)
        assert version == "1.1.0", version
        state = b.py(REMOTE_STATE)
        assert state == {"enabled": True, "files": True, "lock": False}, state

        removed = b.py(REMOTE_INDEX + "result = sorted(bpy.ops.extensions.package_uninstall("
                       "repo_index=_index, pkg_id=%r))" % EXT_ID)
        assert removed == ["FINISHED"], removed
        state = b.py(REMOTE_STATE)
        assert state == {"enabled": False, "files": False, "lock": False}, state
    finally:
        _remote_repo(b, False)


# --- The iPad's platform, a stale lock, remote asset libraries (the master, 12-08) -------------

PLATFORM_IDS = ("sharit_bench_ios", "sharit_bench_macos", "sharit_bench_wheel")
WHEEL = "sharit_bench_whl-1.0-py3-none-any.whl"


def _platform_zip(b, ext_id, platforms=None, wheel=False):
    """An extension that lists `platforms` (or none), and, with `wheel`, carries a pure-Python
    wheel (`py3-none-any`) its add-on imports when it is enabled (Extensions > Getting Started:
    "Python Wheels")."""
    manifest = (MANIFEST % (ext_id, "1.0.0")).replace("SHARiT Bench Extension", ext_id)
    if platforms is not None:
        manifest += "platforms = [%s]\n" % ", ".join('"%s"' % p for p in platforms)
    init = INIT.replace("SHARIT_OT_bench_ext", "SHARIT_OT_" + ext_id).replace(
        '"sharit_bench.ext"', '"%s.run"' % ext_id) % "1.0.0"
    name = "%s-1.0.0.zip" % ext_id
    with zipfile.ZipFile(os.path.join(_dir(b), name), "w") as f:
        if wheel:
            manifest += 'wheels = ["./wheels/%s"]\n' % WHEEL
            init = "from sharit_bench_whl import VALUE as WHEEL_VALUE\n" + init
            f.writestr("wheels/" + WHEEL, _pure_wheel())
        f.writestr("blender_manifest.toml", manifest)
        f.writestr("__init__.py", init)
    return name


def _pure_wheel():
    import io
    data = io.BytesIO()
    info = "sharit_bench_whl-1.0.dist-info/"
    with zipfile.ZipFile(data, "w") as w:
        w.writestr("sharit_bench_whl/__init__.py", "VALUE = 7\n")
        w.writestr(info + "METADATA", "Metadata-Version: 2.1\nName: sharit_bench_whl\nVersion: 1.0\n")
        w.writestr(info + "WHEEL", "Wheel-Version: 1.0\nGenerator: sharit-bench\nRoot-Is-Purelib: true\n"
                                   "Tag: py3-none-any\n")
        w.writestr(info + "RECORD", "sharit_bench_whl/__init__.py,,\n%sMETADATA,,\n%sWHEEL,,\n%sRECORD,,\n"
                   % (info, info, info))
    return data.getvalue()


def _platform_clean(b):
    b.py(REPO +
         "import os\n"
         "for _id in %r:\n"
         "    _m = 'bl_ext.user_default.' + _id\n"
         "    if _m in bpy.context.preferences.addons:\n"
         "        bpy.ops.preferences.addon_disable(module=_m)\n"
         "    if os.path.isdir(os.path.join(_dir, _id)):\n"
         "        bpy.ops.extensions.package_uninstall(repo_index=_index, pkg_id=_id)\n"
         "_lock = os.path.join(_dir, '.blender_ext', 'index.lock')\n"
         "if os.path.exists(_lock):\n"
         "    os.remove(_lock)\n"
         "result = None" % (PLATFORM_IDS,))


def _installed(b, ext_id):
    return b.py(REPO + "import os\nresult = [os.path.isdir(os.path.join(_dir, %r)), %r in bpy.context.preferences.addons,"
                " os.path.exists(os.path.join(_dir, '.blender_ext', 'index.lock'))]"
                % (ext_id, "bl_ext.user_default." + ext_id))


def test_the_ipad_is_its_own_platform_for_extensions(b):
    """-=S=- is the platform "ios-arm64" to the extensions system (the iPad app on a Mac too): in
    the query to the server, the check of an extension's `platforms` and the wheels' platforms.
    From the manual (Extensions > Getting Started, the manifest's optional `platforms`: "list of
    supported platforms. If omitted, the extension will be available in all operating systems"):
    an extension listing "ios-arm64" installs, one listing only "macos-arm64" is not installed
    ("This platform (ios-arm64) isn't one of (macos-arm64)") and leaves nothing (no files, no lock), and an extension with a pure-Python wheel
    (`py3-none-any`) installs and its add-on imports the wheel's module."""
    _platform_clean(b)
    try:
        sent = b.py("from bl_pkg import bl_extension_utils as _u\n"
                    "from bl_pkg.cli import blender_ext as _e\n"
                    "result = [_u.platform_from_this_system(), _e.platform_from_this_system(),"
                    " _u.url_append_query_for_blender(url='https://extensions.blender.org/api/v1/extensions/',"
                    " blender_version=(5, 3, 0), python_version=(3, 13, 0))]")
        assert sent[:2] == ["ios-arm64", "ios-arm64"], sent
        assert "platform=ios-arm64" in sent[2], sent

        assert _install(b, _platform_zip(b, "sharit_bench_ios", ["ios-arm64"])) == ["FINISHED"]
        assert _installed(b, "sharit_bench_ios") == [True, True, False]

        # Install from Disk checks the manifest against this system and skips it (Blender's
        # report, not an error: the operator finishes), leaving nothing.
        _install(b, _platform_zip(b, "sharit_bench_macos", ["macos-arm64"]))
        assert _installed(b, "sharit_bench_macos") == [False, False, False], _installed(b, "sharit_bench_macos")
        why = b.py("from bl_pkg.bl_extension_ops import pkg_manifest_params_compatible_or_error_for_this_system as _c\n"
                   "result = _c(blender_version_min='4.2.0', blender_version_max='', platforms=['macos-arm64'],"
                   " python_versions=[])")
        assert why == "This platform (ios-arm64) isn't one of (macos-arm64)", why

        assert _install(b, _platform_zip(b, "sharit_bench_wheel", wheel=True)) == ["FINISHED"]
        assert _installed(b, "sharit_bench_wheel") == [True, True, False]
        value = b.py("import sys\nresult = sys.modules['bl_ext.user_default.sharit_bench_wheel'].WHEEL_VALUE")
        assert value == 7, value
    finally:
        _platform_clean(b)


def test_a_remote_listing_offers_only_what_the_ipad_can_install(b):
    """Get Extensions with a remote repository (a `file://` one): its listing holds an extension
    for "ios-arm64", one for "macos-arm64" only and one for all platforms; after Check for Updates
    the app lists the first and the last, not the macOS one."""
    remote = os.path.join(_dir(b), "remote")
    _remote_repo(b, False)
    os.makedirs(remote, exist_ok=True)
    for f in os.listdir(remote):
        os.remove(os.path.join(remote, f))
    for ext_id, platforms in (("sharit_bench_ios", ["ios-arm64"]), ("sharit_bench_macos", ["macos-arm64"]),
                              (EXT_ID, None)):
        name = _platform_zip(b, ext_id, platforms)
        os.replace(os.path.join(_dir(b), name), os.path.join(remote, name))
    try:
        assert b.py(SERVER_GENERATE) == []
        assert _remote_repo(b, True) == [True, True]
        assert b.py(REMOTE_INDEX + "result = sorted(bpy.ops.extensions.repo_sync(repo_index=_index))") == ["FINISHED"]
        listed = b.py(REMOTE_INDEX + "from bl_pkg import repo_cache_store_ensure\n"
                      "_c = list(repo_cache_store_ensure().pkg_manifest_from_remote_ensure(\n"
                      "    error_fn=print, directory_subset={_repos[_index].directory}))\n"
                      "result = [sorted(m or {}) for m in _c]")
        assert listed == [sorted([EXT_ID, "sharit_bench_ios"])], listed
        assert not b.py(REMOTE_STATE)["lock"]
    finally:
        _remote_repo(b, False)


def test_a_lock_left_by_an_ended_session_is_taken_over(b):
    """A tester coming from beta 1.01: a failed install there left the repository locked, then
    the app was killed, so the lock names that session's temporary folder, which outlives the
    kill. The iPad runs one session at a time, so that lock is stale: Install from Disk takes it
    over and installs, and no lock is left after. (A lock of this session itself still counts.)"""
    _clean(b)
    try:
        held = b.py(REPO +
                    "import os\n"
                    "_old = os.path.join(os.path.dirname(bpy.app.tempdir.rstrip(os.sep)), 'blender_benchold')\n"
                    "os.makedirs(_old, exist_ok=True)\n"
                    "os.makedirs(os.path.join(_dir, '.blender_ext'), exist_ok=True)\n"
                    "with open(os.path.join(_dir, '.blender_ext', 'index.lock'), 'w') as _f:\n"
                    "    _f.write(_old)\n"
                    "from bl_pkg import bl_extension_utils as _u\n"
                    "result = [os.path.isdir(_old), _old != bpy.app.tempdir,"
                    " _u.repo_lock_directory_query(_dir, bpy.app.tempdir)[0]]")
        assert held == [True, True, False], held
        assert _install(b, _zip(b)) == ["FINISHED"]
        state = b.py(STATE)
        assert state == {"enabled": True, "operator": True, "files": True, "lock": False}, state

        # This session's own lock is still respected (another operation of this session holds it).
        own = b.py(REPO +
                   "import os\n"
                   "with open(os.path.join(_dir, '.blender_ext', 'index.lock'), 'w') as _f:\n"
                   "    _f.write(bpy.app.tempdir)\n"
                   "from bl_pkg import bl_extension_utils as _u\n"
                   "_lock = _u.RepoLock(repo_directories=[_dir], cookie=bpy.app.tempdir)\n"
                   "result = list(_lock.acquire().values())\n"
                   "_lock.release()  # (Its cookie is the file's: the lock goes.)\n")
        assert own and "held by this session" in (own[0] or ""), own
    finally:
        b.py("import os, shutil\n"
             "shutil.rmtree(os.path.join(os.path.dirname(bpy.app.tempdir.rstrip(os.sep)), 'blender_benchold'),"
             " ignore_errors=True)\nresult = None")
        _clean(b)


def test_online_access_alone_reaches_no_remote_asset_library_error(b):
    """Allow Online Access on, nothing else (Online Essentials and Remote Asset Libraries are on
    by default in 5.3): the start-up sync (`_remote_asset_library_sync_all_periodic`, run by
    `bl_pkg.register`) and an asset browser's request for Online Essentials
    (`remote_asset_library_sync`, from C++) raise nothing, start no downloader and hold no sync
    lock, twice in a row. Its downloader can't run in the app (a process of its own, and `cattrs`,
    which the app's Python lacks): the library is marked failed, with the reason."""
    result = b.py(
        "import importlib.util\n"
        "from pathlib import Path\n"
        "import bl_pkg\n"
        "from _bpy_internal.assets.remote_library import sync_mutex\n"
        "_p = bpy.context.preferences\n"
        "_saved = _p.system.use_online_access\n"
        "_p.system.use_online_access = True\n"
        "_errors = []\n"
        "try:\n"
        "    _url = bpy.types.AssetLibrary.online_assets_url()\n"
        "    _cache = Path(bpy.types.AssetLibrary.online_assets_cache_path())\n"
        "    for _call in (bl_pkg._remote_asset_library_sync_all_periodic,\n"
        "                  lambda: bl_pkg.remote_asset_library_sync(_url, '', _cache)):\n"
        "        for _ in range(2):\n"
        "            try:\n"
        "                _call()\n"
        "            except Exception as ex:\n"
        "                _errors.append('%s: %s' % (type(ex).__name__, ex))\n"
        "finally:\n"
        "    _p.system.use_online_access = _saved\n"
        "result = {'online': True, 'defaults': [_p.experimental.use_remote_asset_libraries,"
        " _p.asset_libraries.use_online_essentials],\n"
        "          'errors': _errors, 'downloaders': len(bl_pkg._downloaders),\n"
        "          'locks': len(sync_mutex._mutex_locks), 'cattrs': importlib.util.find_spec('cattrs') is not None}")
    assert result == {"online": True, "defaults": [True, True], "errors": [], "downloaders": 0, "locks": 0,
                      "cattrs": False}, result


# --- A legacy add-on uninstalled from the native Add-ons page (the master, 12-08: Fast64) -------

import prefs_steps as prefs  # noqa: E402

LEGACY_PRESENT = ("import os\n"
                  "result = [any(os.path.exists(os.path.join(_p, 'sharit_bench_legacy.py'))\n"
                  "              for _p in bpy.utils.script_paths_pref() + [bpy.utils.user_resource('SCRIPTS', path='addons')]),\n"
                  "          'sharit_bench_legacy' in bpy.context.preferences.addons]")


def test_uninstall_on_the_add_ons_page_removes_a_legacy_add_on(b):
    """Preferences > Add-ons (native), a legacy add-on installed by the user (Install from Disk,
    `preferences.addon_install`) and enabled: found by its name in the search, opened, its
    Uninstall (`preferences.addon_remove`, Blender's "Remove" of a user add-on) tapped and
    confirmed: its file is gone, it is no longer enabled or listed, and no error is reported."""
    import test_search as ts
    _clean(b)
    with open(os.path.join(_dir(b), "sharit_bench_legacy.py"), "w") as f:
        f.write(LEGACY)
    installed = b.py("import os\n"
                     "r = bpy.ops.preferences.addon_install(filepath=os.path.join(os.path.expanduser('~/Documents'),"
                     " 'ext_bench', 'sharit_bench_legacy.py'), enable_on_install=True)\n"
                     "result = sorted(r)")
    assert installed == ["FINISHED"], installed
    assert b.py(LEGACY_PRESENT) == [True, True]
    search = b.py("result = bpy.context.window_manager.addon_search")
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        detail = b.one(ident=prefs.DETAIL)
        b.tap(b.first(cls="SKTextField", inside=detail), settle=0.6)
        ts.keys(b, "SHARiT Bench Legacy{RETURN}")
        b.wait_until(lambda: "SHARiT Bench Legacy" in [v.text for v in b.find(
            cls="SKSectionHeader", inside=b.one(ident=prefs.DETAIL), shown=False)],
            timeout=5.0, what="the add-on listed")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        if not b.find(ident="op:preferences.addon_remove", shown=False):
            b.tap(b.scroll_to(scroller, text="SHARiT Bench Legacy", cls="SKSectionHeader"), settle=0.8)
        uninstall = b.scroll_to(scroller, ident="op:preferences.addon_remove")
        b.tap(uninstall, settle=1.0)
        # It asks first, natively (`invoke_confirm` in the app: `sharit_dialogs.mm`'s alert; on
        # a desktop Blender's own dialog). On the Mac UIKit draws the alert outside the app's
        # views, so what it asks is read and its Uninstall pressed through the app's own action
        # (`dialog:read`, `dialog:ok`), as `test_core` does for Delete.
        import test_core as core
        b.wait_until(lambda: "Uninstall \u201cSHARiT Bench Legacy\u201d?" in core._header_step(b, "dialog:read"),
                     timeout=5.0, what="the native question (%r)" % core._header_step(b, "dialog:read"))
        assert b.py(LEGACY_PRESENT) == [True, True], "removed before the question was answered"
        assert core._header_step(b, "dialog:ok") == "pressed"
        b.wait_until(lambda: b.py(LEGACY_PRESENT) == [False, False], timeout=6.0,
                     what="the add-on removed (%r)" % b.py(LEGACY_PRESENT))
        row = reports._row(b)
        assert "rror" not in row and "Traceback" not in row, row
        b.wait_until(lambda: "SHARiT Bench Legacy" not in [v.text for v in b.find(
            cls="SKSectionHeader", inside=b.one(ident=prefs.DETAIL), shown=False)],
            timeout=5.0, what="the add-on gone from the list")
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("bpy.context.window_manager.addon_search = %r\nresult = None" % search)
        _clean(b)


# --- "View Details" and the online-access buttons land in the native sheet (12-08, with interface)

WINDOWS = "result = len(bpy.context.window_manager.windows)"
# The blender.org repository off while Get Extensions shows (its synced listing got the page
# killed by jetsam, 12-08: interface's fault to fix), put back after.
ORG_OFF = ("_r = [r for r in bpy.context.preferences.extensions.repos if r.module == 'blender_org']\n"
           "bpy.app.driver_namespace['sharit_bench_org'] = [r.enabled for r in _r]\n"
           "for r in _r:\n"
           "    r.enabled = False\n"
           "result = None")
ORG_BACK = ("_s = bpy.app.driver_namespace.pop('sharit_bench_org', None)\n"
            "_r = [r for r in bpy.context.preferences.extensions.repos if r.module == 'blender_org']\n"
            "if _s is not None:\n"
            "    for r, e in zip(_r, _s):\n"
            "        r.enabled = e\n"
            "result = None")


def _no_blender_window(b, windows):
    """Blender's own Preferences window did not open over the sheet: no new window, and the sheet
    (its sidebar) still up."""
    assert b.py(WINDOWS) == windows, "Blender's Preferences window opened"
    assert not b.find(text="Done", cls="UIButton"), "Blender's Preferences window opened"
    assert b.find(ident=prefs.SIDEBAR), "the native sheet went"


def test_view_details_shows_the_add_on_in_the_native_sheet(b):
    """Get Extensions > an installed add-on > View Details (`preferences.addon_show`, the item
    menu's entry in Blender): the native sheet goes to Add-ons, narrowed to that add-on (its name
    as the search) with its row open, and Blender's own Preferences window does not open over it
    (it did: the operator opens it when no Preferences editor is in the screen, and -=S=- has
    none)."""
    _clean(b)
    b.py(ORG_OFF)
    windows = b.py(WINDOWS)
    try:
        assert _install(b, _zip(b)) == ["FINISHED"]
        b.py("bpy.context.window_manager.extension_search = ''\nresult = None")
        prefs.open_native(b)
        prefs.show_section(b, "Get Extensions")
        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        b.wait_until(lambda: b.find(text="SHARiT Bench Extension", cls="SKSectionHeader", shown=False),
                     timeout=6.0, what="the extension listed under Installed")
        b.tap(b.scroll_to(scroller, text="SHARiT Bench Extension", cls="SKSectionHeader"), settle=0.8)
        b.tap(b.scroll_to(scroller, text="View Details", cls="SKButton"), settle=1.0)
        b.wait_until(lambda: b.py("result = bpy.context.preferences.active_section") == "ADDONS",
                     timeout=4.0, what="Add-ons")
        _no_blender_window(b, windows)
        assert b.py("result = bpy.context.window_manager.addon_search") == "SHARiT Bench Extension"
        # The native Add-ons page, narrowed to it, its row open (its switch and the row's lines).
        b.wait_for(ident="addon.enable:" + MODULE, shown=False, timeout=5.0)
        headers = [v.text for v in b.find(cls="SKSectionHeader", inside=b.one(ident=prefs.DETAIL), shown=False)]
        assert "SHARiT Bench Extension" in headers and "Rigify" not in headers, headers
        b.wait_for(text="SHARiT bench", shown=False, timeout=4.0)   # (its maintainer: the row is open)
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("bpy.context.window_manager.addon_search = ''\n"
             "bpy.context.window_manager.extension_search = ''\nresult = None")
        b.py(ORG_BACK)
        _clean(b)


def test_the_online_access_buttons_show_system_in_the_native_sheet(b):
    """`extensions.userpref_show_online` and `extensions.userpref_allow_online_popup` (Blender's
    buttons that take you to System > Network to allow online access), run with the native sheet
    up: the sheet shows System, and Blender's own Preferences window does not open."""
    section = b.py("result = bpy.context.preferences.active_section")
    windows = b.py(WINDOWS)
    prefs.open_native(b)
    try:
        for op in ("userpref_show_online", "userpref_allow_online_popup"):
            prefs.show_section(b, "Interface")
            b.py("bpy.ops.extensions.%s()\nresult = None" % op)
            b.wait_until(lambda: b.py("result = bpy.context.preferences.active_section") == "SYSTEM",
                         timeout=4.0, what="System (%s)" % op)
            _no_blender_window(b, windows)
            b.wait_until(lambda: b.find(text="Network", cls="SKSectionHeader", shown=False), timeout=5.0,
                         what="the native System page (its Network panel) after %s" % op)
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        b.py("bpy.context.preferences.active_section = %r\nresult = None" % section)


# --- A legacy add-on package zip, as a tester installs Fast64 (the master, 12-08) ---------------

PKG = "sharit_bench_pkg"
PKG_NAME = "SHARiT Bench Package"
PKG_INIT = '''bl_info = {"name": "%s", "author": "SHARiT bench", "version": (1, 0, 0),
           "blender": (4, 2, 0), "location": "View3D > Sidebar > Bench Pkg", "category": "Development"}
from . import ops
def register():
    ops.register()
def unregister():
    ops.unregister()
''' % PKG_NAME
PKG_OPS = '''import bpy
import numpy as np
VALUE = int(np.arange(4).sum())
class SHARIT_OT_bench_pkg(bpy.types.Operator):
    bl_idname = "sharit_bench_pkg.run"
    bl_label = "Bench Package"
    def execute(self, context):
        return {'FINISHED'}
class VIEW3D_PT_sharit_bench_pkg(bpy.types.Panel):
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'UI'
    bl_category = "Bench Pkg"
    bl_label = "Bench Package"
    def draw(self, context):
        self.layout.operator("sharit_bench_pkg.run")
classes = (SHARIT_OT_bench_pkg, VIEW3D_PT_sharit_bench_pkg)
def register():
    for c in classes:
        bpy.utils.register_class(c)
def unregister():
    for c in reversed(classes):
        bpy.utils.unregister_class(c)
'''
# What the app holds: the package's folder among the user's add-ons, enabled, its sub-module's numpy
# value, its operator and panel registered.
PKG_STATE = ("import os, sys\n"
             "_d = [os.path.join(p, %r) for p in bpy.utils.script_paths_pref() +"
             " [bpy.utils.user_resource('SCRIPTS', path='addons')]]\n"
             "_m = sys.modules.get(%r)\n"
             "result = {'files': any(os.path.isdir(d) for d in _d),\n"
             "          'enabled': %r in bpy.context.preferences.addons,\n"
             "          'numpy': getattr(_m, 'VALUE', None) if %r in bpy.context.preferences.addons else None,\n"
             "          'operator': hasattr(bpy.types, 'SHARIT_BENCH_PKG_OT_run'),\n"
             "          'panel': hasattr(bpy.types, 'VIEW3D_PT_sharit_bench_pkg')}"
             % (PKG, PKG + ".ops", PKG, PKG))


def _pkg_zip(b):
    """A legacy add-on as GitHub releases ship them (Fast64): a zip holding one folder, a package
    with `bl_info` in its `__init__.py` and no manifest, whose sub-module imports numpy and
    registers an operator and a panel."""
    name = "%s-v1.0.0.zip" % PKG
    with zipfile.ZipFile(os.path.join(_dir(b), name), "w", zipfile.ZIP_DEFLATED) as f:
        f.writestr(PKG + "/__init__.py", PKG_INIT)
        f.writestr(PKG + "/ops.py", PKG_OPS)
        f.writestr(PKG + "/README.md", "A bench add-on.\n")
    return name


def _pkg_clean(b):
    b.py("import os, shutil, addon_utils\n"
         "if %r in bpy.context.preferences.addons:\n"
         "    addon_utils.disable(%r, default_set=True)\n"
         "for _p in bpy.utils.script_paths_pref() + [bpy.utils.user_resource('SCRIPTS', path='addons')]:\n"
         "    shutil.rmtree(os.path.join(_p, %r), ignore_errors=True)\n"
         "addon_utils.modules_refresh()\n"
         "bpy.context.window_manager.addon_search = ''\n"
         "result = None" % (PKG, PKG, PKG))


def _pkg_headers(b):
    return [v.text for v in b.find(cls="SKSectionHeader", inside=b.one(ident=prefs.DETAIL), shown=False)]


def test_a_legacy_package_zip_installs_from_the_add_ons_page_and_is_removed_there(b):
    """Fast64's way, end to end in the native sheet: Preferences > Add-ons > Install from Disk...
    (the page's own button), the zip of a legacy package (a folder with `bl_info`, no manifest;
    Blender's manual, Add-ons > Installing: "Install from Disk... a .zip or .py file") picked in the
    native file sheet; the add-on is then listed under its own name (search), its toggle switches
    it on (its sub-module's numpy import works, its operator and its Sidebar panel register) and
    off (both gone), and Uninstall with the native question removes its folder."""
    import test_core as core
    import test_search as ts
    usd._selector_closed(b)
    _pkg_clean(b)
    name = _pkg_zip(b)
    prefs.open_native(b)
    try:
        prefs.show_section(b, "Add-ons")
        detail = b.one(ident=prefs.DETAIL)
        b.tap(b.scroll_to(b.first(cls="SKScrollView", inside=detail), ident="op:extensions.package_install_files"),
              settle=0.8)
        usd.picker.wait_selector(b, "open")
        assert usd.picker.files(b, "pick:ext_bench/" + name).startswith("picked")
        b.wait_until(lambda: b.py(PKG_STATE)["files"], timeout=15.0,
                     what="the package installed (%r)" % b.py(PKG_STATE))
        installed = b.py(PKG_STATE)

        b.tap(b.first(cls="SKTextField", inside=b.one(ident=prefs.DETAIL)), settle=0.6)
        ts.keys(b, PKG_NAME + "{RETURN}")
        b.wait_until(lambda: PKG_NAME in _pkg_headers(b), timeout=6.0,
                     what="the add-on listed by its name (%r)" % _pkg_headers(b))
        toggle = lambda: b.one(ident="addon.enable:" + PKG)
        if installed["enabled"]:
            # (Install from Disk enabled it, as its "Enable on Install" asks.)
            b.tap(toggle(), settle=0.8)
            b.wait_until(lambda: not b.py(PKG_STATE)["enabled"], timeout=5.0, what="switched off")
        b.tap(toggle(), settle=0.8)
        b.wait_until(lambda: b.py(PKG_STATE)["enabled"], timeout=8.0, what="switched on by its toggle")
        state = b.py(PKG_STATE)
        assert state == {"files": True, "enabled": True, "numpy": 6, "operator": True, "panel": True}, state
        b.tap(toggle(), settle=0.8)
        b.wait_until(lambda: not b.py(PKG_STATE)["enabled"], timeout=5.0, what="switched off by its toggle")
        state = b.py(PKG_STATE)
        assert not state["operator"] and not state["panel"], state

        scroller = b.first(cls="SKScrollView", inside=b.one(ident=prefs.DETAIL))
        if not b.find(ident="op:preferences.addon_remove", shown=False):
            b.tap(b.scroll_to(scroller, text=PKG_NAME, cls="SKSectionHeader"), settle=0.8)
        b.tap(b.scroll_to(scroller, ident="op:preferences.addon_remove"), settle=1.0)
        b.wait_until(lambda: "Uninstall “%s”?" % PKG_NAME in core._header_step(b, "dialog:read"),
                     timeout=5.0, what="the native question (%r)" % core._header_step(b, "dialog:read"))
        assert core._header_step(b, "dialog:ok") == "pressed"
        b.wait_until(lambda: not b.py(PKG_STATE)["files"], timeout=6.0, what="its folder removed")
        b.wait_until(lambda: PKG_NAME not in _pkg_headers(b), timeout=5.0, what="gone from the list")
        row = reports._row(b)
        assert "rror" not in row and "Traceback" not in row, row
    finally:
        if b.find(ident=prefs.SIDEBAR):
            prefs.close_native(b)
        _pkg_clean(b)


# --- An add-on opened from the Files app (or dropped): asked first, then installed (12-08) ------
#
# Handed over as Launch Services hands a document (`open -b`, the scene delegate's
# `openURLContexts`, the iPad's path; `test_usd`'s U3 tests), from a folder outside the app's
# container, so only the access the document lends reaches it. The native question is read and
# answered through the app's own action (`dialog:read`, `dialog:ok` / `dialog:cancel`): on the Mac
# UIKit draws the alert outside the app's views. A drag from another app can't be made on the
# bench (a drop session comes only from a real drag); a drop takes the same path once the file is
# in hand (`GHOST_DropIOS.mm` hands it to `handleOpenDocumentRequest`).

def _question(b):
    import test_core as core
    return core._header_step(b, "dialog:read")


def _answer(b, ok):
    import test_core as core
    assert core._header_step(b, "dialog:ok" if ok else "dialog:cancel") == "pressed"


def _hand_over_asked(b, path):
    """`path` handed over; the native question it brings, once shown."""
    usd._hand_over(path)
    name = os.path.basename(path)
    b.wait_until(lambda: name in _question(b), timeout=10.0, what="the question about %s (%r)" % (name, _question(b)))
    return _question(b)


def _outside_file(name, data):
    path = usd._outside(name)
    mode = "wb" if isinstance(data, bytes) else "w"
    with open(path, mode) as f:
        f.write(data)
    return path


def _outside_zip(name, files):
    path = usd._outside(name)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as f:
        for arc, text in files.items():
            f.writestr(arc, text)
    return path


def _asked_then(b, path, check_none, check_installed, installed_report):
    """Handed over twice: Cancel installs nothing; Install installs, and the report says so."""
    asked = _hand_over_asked(b, path)
    title = "Install “%s”?" % os.path.basename(path)
    assert asked == "alert '%s | Install', top, key, default 'Install'" % title, asked
    _answer(b, False)
    time.sleep(1.0)
    assert check_none(), "installed although Cancel was pressed"
    assert _question(b) == "no alert", _question(b)
    _hand_over_asked(b, path)
    _answer(b, True)
    b.wait_until(check_installed, timeout=15.0, what="installed after Install")
    b.wait_until(lambda: installed_report in reports._row(b), timeout=5.0,
                 what="the report %r (%r)" % (installed_report, reports._row(b)))


def test_a_legacy_py_opened_from_files_asks_then_installs(b):
    """A single-file legacy add-on (`.py`) opened in -=S=- from the Files app: Install "<file>"?,
    Cancel installs nothing, Install installs and enables it (Install from Disk's way)."""
    _clean(b)
    path = _outside_file("sharit_bench_legacy.py", LEGACY)
    try:
        _asked_then(b, path, lambda: b.py(LEGACY_PRESENT) == [False, False],
                    lambda: b.py(LEGACY_PRESENT) == [True, True], "Installed sharit_bench_legacy.py")
        assert b.py("result = hasattr(bpy.types, 'SHARIT_BENCH_OT_legacy')")
    finally:
        _clean(b)


def test_a_legacy_package_zip_opened_from_files_asks_then_installs(b):
    """Fast64's kind (a package folder with `bl_info`, no manifest) opened from the Files app:
    asked, Cancel installs nothing, Install installs and enables it; its sub-module's numpy works."""
    _pkg_clean(b)
    path = _outside_zip("%s-v1.0.0.zip" % PKG, {PKG + "/__init__.py": PKG_INIT, PKG + "/ops.py": PKG_OPS})
    try:
        _asked_then(b, path, lambda: not b.py(PKG_STATE)["files"],
                    lambda: b.py(PKG_STATE)["enabled"], "Installed %s-v1.0.0.zip" % PKG)
        state = b.py(PKG_STATE)
        assert state == {"files": True, "enabled": True, "numpy": 6, "operator": True, "panel": True}, state
    finally:
        _pkg_clean(b)


def test_an_extension_zip_opened_from_files_asks_then_installs(b):
    """An extension (its manifest) opened from the Files app: asked, Cancel installs nothing,
    Install puts it in User Default and enables it; the report names it by its manifest's name; no
    lock is left."""
    _clean(b)
    path = _outside_zip("%s-1.0.0.zip" % EXT_ID, {"blender_manifest.toml": MANIFEST % (EXT_ID, "1.0.0"),
                                                   "__init__.py": INIT % "1.0.0"})
    try:
        _asked_then(b, path, lambda: not b.py(STATE)["files"], lambda: b.py(STATE)["enabled"],
                    "Installed SHARiT Bench Extension")
        assert b.py(STATE) == {"enabled": True, "operator": True, "files": True, "lock": False}
    finally:
        _clean(b)


def test_a_zip_that_is_no_add_on_and_an_unknown_file_say_so_by_name(b):
    """A zip of something else opened from the Files app: no question, nothing installed, one
    sentence naming the file. A file of a format nothing reads: refused by its name, never the
    app's container path (Blender's own message named the whole path)."""
    _clean(b)
    path = _outside_zip("holiday_photos.zip", {"photo.txt": "not an add-on\n", "notes/a.txt": "x\n"})
    usd._hand_over(path)
    b.wait_until(lambda: "holiday_photos.zip" in reports._row(b), timeout=10.0,
                 what="the refusal (%r)" % reports._row(b))
    row = reports._row(b)
    assert "“holiday_photos.zip” is not an add-on or an extension." in row, row
    assert "Traceback" not in row and "/Users" not in row and "Containers" not in row, row
    assert _question(b) == "no alert", _question(b)
    assert b.py(STATE)["lock"] is False and not b.py(STATE)["files"]

    other = _outside_file("drawing.xyz", "neither\n")
    usd._hand_over(other)
    b.wait_until(lambda: "drawing.xyz" in reports._row(b), timeout=10.0, what="the refusal (%r)" % reports._row(b))
    row = reports._row(b)
    assert "“drawing.xyz” can't be opened: its format isn't supported" in row, row
    assert "/Users" not in row and "Containers" not in row, row

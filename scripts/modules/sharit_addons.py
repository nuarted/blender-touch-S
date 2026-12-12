# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""-=S=- (12-07, decision 40): Preferences > Add-ons for Touch's native page.

The add-ons Blender's Add-ons section lists, as data: the same items, filters and lines as the
extensions add-on draws them (`bl_pkg.bl_extension_ui`, `addons_panel_draw` with
`addons_panel_draw_impl`, `addons_panel_draw_items` and `addon_draw_item_expanded`), read once
per refresh of the native page (`sharit_panels.mm`, the "addons" and "addon_tags" auto rows).
Every line an item shows is given whether or not Blender's row is expanded: the native page
folds them itself."""

__all__ = (
    "display_name",
    "preferences_show_native",
    "extensions_json",
    "listing_json",
    "show_one",
    "tags_json",
)


def _ui():
    from bl_pkg import bl_extension_ui
    return bl_extension_ui


def tags_json(tags_attr="addon_tags"):
    """The tags Blender's Tags popovers list (`tags_panel_draw` with "addon_tags" or
    "extension_tags": the collection made current first, as its draw does), sorted."""
    import bpy
    import json
    ui = _ui()
    return json.dumps(ui.tags_refresh(bpy.context.window_manager, tags_attr, default_value=True))


def _extension_maps(ui):
    """`addons_panel_draw_impl`'s manifest and block maps, by module name."""
    from bl_pkg import repo_cache_store_ensure
    from bl_pkg.bl_extension_ops import (
        extension_repos_read,
        repo_cache_store_refresh_from_prefs,
    )
    repo_cache_store = repo_cache_store_ensure()
    if not repo_cache_store.is_init():
        repo_cache_store_refresh_from_prefs(repo_cache_store)
    repos_all = extension_repos_read()
    manifest_map = {}
    block_map = {}

    def error_fn(_ex):
        pass

    for repo_index, (pkg_manifest_local, pkg_manifest_remote) in enumerate(zip(
            repo_cache_store.pkg_manifest_from_local_ensure(error_fn=error_fn),
            repo_cache_store.pkg_manifest_from_remote_ensure(error_fn=error_fn),
            strict=True,
    )):
        if pkg_manifest_local is None:
            continue
        repo_module_prefix = ui.pkg_repo_module_prefix(repos_all[repo_index])
        for pkg_id, item_local in pkg_manifest_local.items():
            if item_local.type != "add-on":
                continue
            module_name = repo_module_prefix + pkg_id
            manifest_map[module_name] = item_local
            if pkg_manifest_remote is not None:
                if (item_remote := pkg_manifest_remote.get(pkg_id)) is not None:
                    if (pkg_block := item_remote.block) is not None:
                        block_map[module_name] = pkg_block
    return manifest_map, block_map


_TYPE_KEYS = {}


def listing_json():
    """The add-ons as `addons_panel_draw` lists them now: the search (`addon_search`), the tags
    hidden in the Tags popover (`addon_tags`) and Enabled Only (`show_addons_enabled_only`)
    applied, in Blender's order. Each: its module, name, enabled, type ("extension", "core",
    "user", "other"), description, maintainer, version, website, feedback, warnings, file, and
    whether it has preferences of its own (drawn by the add-on: Blender's page shows them)."""
    import bpy
    import json
    import addon_utils
    from bl_pkg.bl_extension_ops import pkg_info_check_exclude_filter_ex
    from bl_ui.space_userpref import USERPREF_PT_addons

    ui = _ui()
    context = bpy.context
    prefs = context.preferences
    wm = context.window_manager

    search_casefold = wm.addon_search.casefold()
    ui.tags_refresh(wm, "addon_tags", default_value=True)
    tags_exclude = ui.tags_exclude_get(wm, "addon_tags")
    enabled_only = prefs.view.show_addons_enabled_only
    show_development = prefs.experimental.use_extensions_debug

    manifest_map, block_map = _extension_maps(ui)
    used = {addon.module: addon for addon in prefs.addons}
    # pylint: disable-next=protected-access
    extensions_warnings = addon_utils._extensions_warnings_get()
    user_addon_paths = []

    items = []
    for mod in addon_utils.modules(refresh=False):
        module_name = mod.__name__
        is_enabled = module_name in used
        if enabled_only and not is_enabled:
            continue
        is_extension = addon_utils.check_extension(module_name)
        bl_info = addon_utils.module_bl_info(mod)

        if is_extension:
            warnings = []
            if pkg_block := block_map.get(module_name):
                warnings.append("Blocked: {:s}".format(pkg_block.reason))
            if value := extensions_warnings.get(module_name):
                warnings.extend(value)
            if (item_local := manifest_map.get(module_name)) is not None:
                name = item_local.name
                description = item_local.tagline
                tags = item_local.tags
                maintainer = item_local.maintainer
                version = item_local.version
                doc_url = item_local.website
                tracker_url = ""
                if ui.USE_ADDON_IGNORE_EXTENSION_MANIFEST_HACK:
                    doc_url = ui.addon_ignore_manifest_website_hack_remote_or_default(module_name, doc_url)
            else:
                name = bl_info.get("name") or module_name
                description = ""
                tags = ()
                warnings.append("Unable to parse the manifest")
                maintainer = ""
                version = "0.0.0"
                doc_url = ""
                tracker_url = ""
        else:
            # pylint: disable-next=protected-access
            if (module_name in addon_utils._addons_hidden_core) and is_enabled and (show_development is False):
                continue
            warnings = [bl_info["warning"]] if bl_info["warning"] else []
            name = bl_info["name"]
            description = bl_info["description"].rstrip(".")
            tags = (bl_info["category"],)
            maintainer = bl_info["author"] or ""
            version = ".".join(str(x) for x in bl_info["version"]) if bl_info["version"] else ""
            doc_url = bl_info["doc_url"]
            tracker_url = bl_info.get("tracker_url") or ""

        if search_casefold and not pkg_info_check_exclude_filter_ex(name, description, search_casefold):
            continue
        if tags_exclude and ui.tags_exclude_match(tags, tags_exclude):
            continue

        if is_extension:
            kind = ui.ADDON_TYPE_EXTENSION
        elif ui.module_parent_dirname(mod.__file__) == "addons_core":
            kind = ui.ADDON_TYPE_LEGACY_CORE
        elif USERPREF_PT_addons.is_user_addon(mod, user_addon_paths):
            kind = ui.ADDON_TYPE_LEGACY_USER
        else:
            kind = ui.ADDON_TYPE_LEGACY_OTHER

        has_preferences = bool(
            is_enabled and
            (addon_preferences := used[module_name].preferences) is not None and
            getattr(addon_preferences, "draw", None) is not None
        )

        items.append({
            "module": module_name,
            "name": name,
            "enabled": is_enabled,
            "type": {
                ui.ADDON_TYPE_EXTENSION: "extension",
                ui.ADDON_TYPE_LEGACY_CORE: "core",
                ui.ADDON_TYPE_LEGACY_USER: "user",
            }.get(kind, "other"),
            "type_name": ui.addon_type_name[kind],
            "description": "{:s}.".format(description) if description else "",
            "maintainer": maintainer or "",
            "version": version or "",
            "website": doc_url or "",
            "website_text": ui.domain_extract_from_url(doc_url) if doc_url else "",
            "feedback": tracker_url or "",
            "feedback_text": ui.domain_extract_from_url(tracker_url) if tracker_url else "",
            "warnings": [str(w) for w in warnings],
            "file": "" if kind == ui.ADDON_TYPE_LEGACY_CORE else (mod.__file__ or ""),
            "has_preferences": has_preferences,
            # -=S=- (12-08): Blender's own open state of the row (`show_expanded`, set by
            # `preferences.addon_show`, View Details): the native row opens with it.
            "expanded": bool(bl_info.get("show_expanded", False)),
        })
    return json.dumps(items)


def display_name(module_name):
    """-=S=- (12-08): an add-on's name as its row in the Add-ons list shows it (an extension's
    manifest name, else `bl_info["name"]`), for the native Properties' row naming an add-on's
    panels ("Fast64: 14 panels"); the module's own name when it is not found."""
    import addon_utils
    for mod in addon_utils.modules(refresh=False):
        if mod.__name__ == module_name:
            name = addon_utils.module_bl_info(mod).get("name") or module_name
            if addon_utils.check_extension(module_name):
                manifest_map, _block_map = _extension_maps(_ui())
                if (item_local := manifest_map.get(module_name)) is not None:
                    name = item_local.name
            return name
    return module_name.rpartition(".")[2]


def preferences_show_native():
    """-=S=- (12-08): the native Preferences sheet at Blender's current section
    (`preferences.active_section`), for the operators that open Blender's Preferences at a section
    (View Details, a package's details, Online Extensions): shown there, or switched to it when it
    is up. False when there is no native sheet in this build or that section isn't native: the
    caller then opens Blender's own window, as before."""
    try:
        import _sharit_frame
    except ImportError:
        return False
    show = getattr(_sharit_frame, "preferences_show", None)
    return bool(show and show())


def show_one(module_name):
    """Blender's Add-ons list narrowed to one add-on, expanded, for its own Preferences (drawn by
    the add-on, so in Blender's page): its name as the search (as Blender's install does,
    `bl_operators/userpref.py`) and its row open (`preferences.addon_expand`'s flag)."""
    import bpy
    import addon_utils
    for mod in addon_utils.modules(refresh=False):
        if mod.__name__ == module_name:
            bl_info = addon_utils.module_bl_info(mod)
            bl_info["show_expanded"] = True
            name = bl_info.get("name") or module_name
            if addon_utils.check_extension(module_name):
                manifest_map, _block_map = _extension_maps(_ui())
                if (item_local := manifest_map.get(module_name)) is not None:
                    name = item_local.name
            bpy.context.window_manager.addon_search = name
            return True
    return False


def extensions_json():
    """Preferences > Get Extensions as `bl_pkg` draws it (`extensions_panel_draw`,
    `extensions_panel_draw_impl`, `extension_draw_item`, `USERPREF_MT_extensions_item`): the
    status box, whether the online access request shows, the errors, the updates count and
    the items of Installed (Blender's four installed groups in its order) and Available, each
    with the lines Blender shows when it is expanded (the native page folds them itself)."""
    import bpy
    import json
    import os
    import addon_utils
    from bpy.app.translations import pgettext_iface as iface_
    from bl_pkg import repo_cache_store_ensure, repo_status_text
    from bl_pkg.bl_extension_ops import repo_cache_store_refresh_from_prefs
    from bl_pkg.bl_extension_notify import update_in_progress

    ui = _ui()
    context = bpy.context
    wm = context.window_manager
    prefs = context.preferences
    show_development = prefs.experimental.use_extensions_debug

    result = {
        "status": None,
        "online_request": False,
        "errors": [],
        "update_text": "",
        "updates": int(getattr(wm, "extensions_updates", 0)),
        "operation_in_progress": False,
        "installed": [],
        "available": [],
        "show_type": wm.extension_type == 'ALL',
        "online_docs_url": (
            "https://docs.blender.org/manual/"
            "{:s}/{:d}.{:d}/editors/preferences/extensions.html#installing-extensions"
        ).format(bpy.utils.manual_language_code(), *bpy.app.version[:2]),
    }

    operation_in_progress = bool(update_in_progress()) or any(
        win.modal_operators.get("EXTENSIONS_OT_repo_sync_all") is not None for win in wm.windows)
    result["operation_in_progress"] = operation_in_progress

    # The status box (`extensions_panel_draw`).
    if show_development:
        show_status = bool(repo_status_text.log)
    else:
        show_status = bool(repo_status_text.log) and repo_status_text.running and any(
            ty == 'PROGRESS' for ty, _msg in repo_status_text.log)
    if show_status:
        lines = []
        for ty, msg in repo_status_text.log:
            if ty == 'STATUS':
                lines.append({"text": str(msg)})
            elif ty == 'PROGRESS':
                msg_str, progress_unit, progress, progress_range = msg
                if progress <= progress_range:
                    lines.append({"progress": progress / progress_range if progress_range else 0.0,
                                  "text": "{:s}, {:s}".format(
                                      ui.sizes_as_percentage_string(progress, progress_range), iface_(msg_str))})
                elif progress_unit == 'BYTE':
                    lines.append({"progress": 0.0,
                                  "text": "{:s}, {:s}".format(iface_(msg_str), ui.size_as_fmt_string(progress))})
                else:
                    lines.append({"progress": 0.0, "text": "{:s}, {:d}".format(iface_(msg_str), progress)})
            else:
                lines.append({"text": "{:s}: {:s}".format(iface_(ty), iface_(msg))})
        title = repo_status_text.title
        result["status"] = {
            "title": (iface_(title) + "...") if repo_status_text.running else title,
            "running": bool(repo_status_text.running),
            "lines": lines,
        }
        if repo_status_text.running:
            return json.dumps(result)

    result["online_request"] = bool(
        (not prefs.extensions.use_online_access_handled) and
        (not bpy.app.online_access) and
        any(repo for repo in prefs.extensions.repos if repo.enabled and repo.use_remote_url)
    )

    store = repo_cache_store_ensure()
    if not store.is_init():
        repo_cache_store_refresh_from_prefs(store)

    params = ui.ExtensionUI_FilterParams.default_from_context(context)
    # Every visible item, whether Blender's Installed and Available panels are open or not (the
    # native page folds its own sections).
    for attr in ("show_installed_enabled", "show_installed_disabled", "show_available"):
        if hasattr(params, attr):
            setattr(params, attr, True)

    if bpy.app.online_access:
        if ui.notify_info.update_ensure(params.repos_all):
            from bl_pkg.bl_extension_notify import update_ui_text
            text, _icon = update_ui_text()
            result["update_text"] = text or ""

    # pylint: disable-next=protected-access
    extensions_warnings = addon_utils._extensions_warnings_get()
    errors = []
    local_ex = None
    remote_ex = None

    def error_fn_local(ex):
        nonlocal local_ex
        local_ex = ex

    def error_fn_remote(ex):
        nonlocal remote_ex
        remote_ex = ex

    groups = {(True, True): [], (True, False): [], (False, True): [], (False, False): []}
    blocked = []
    available = []
    for repo_index, (pkg_manifest_local, pkg_manifest_remote) in enumerate(zip(
            store.pkg_manifest_from_local_ensure(error_fn=error_fn_local),
            store.pkg_manifest_from_remote_ensure(error_fn=error_fn_remote),
            strict=True,
    )):
        repo = params.repos_all[repo_index]
        if (remote_ex is not None) or (local_ex is not None):
            if remote_ex is not None:
                if not (isinstance(remote_ex, FileNotFoundError) and (remote_ex.filename == repo.directory)):
                    errors.append("Remote of \"{:s}\": {:s}".format(repo.name, str(remote_ex)))
                remote_ex = None
            if local_ex is not None:
                if not (isinstance(local_ex, FileNotFoundError) and (local_ex.filename == repo.directory)):
                    errors.append("Local of \"{:s}\": {:s}".format(repo.name, str(local_ex)))
                local_ex = None
            continue
        has_remote = repo.remote_url != ""
        if pkg_manifest_remote is None and has_remote:
            if bpy.app.online_access:
                errors.append(
                    "Repository: \"{:s}\" remote data unavailable, "
                    "sync with the remote repository.".format(repo.name))
            elif prefs.extensions.use_online_access_handled is False:
                pass
            else:
                errors.append(
                    "Repository: \"{:s}\" remote data unavailable, "
                    "either allow \"Online Access\" or disable the repository to suppress this message".format(repo.name))
            continue

        for ext_ui in params.extension_ui_visible(repo_index, pkg_manifest_local, pkg_manifest_remote):
            item_local = ext_ui.item_local
            item_remote = ext_ui.item_remote
            item = item_local or item_remote
            pkg_id = ext_ui.pkg_id
            is_installed = item_local is not None
            is_enabled = ext_ui.is_enabled
            is_outdated = ext_ui.is_outdated
            pkg_block = item_remote.block if item_remote is not None else None
            warnings = extensions_warnings.get(ui.pkg_repo_module_prefix(repo) + pkg_id, []) if is_enabled else []
            website = (item_remote or item_local).website or ""
            if item.type in {"add-on", "asset-library"}:
                permissions = (", ".join([iface_(x).title() for x in item.permissions])
                               if item.permissions else "No permissions specified")
            else:
                permissions = ""
            if has_remote and item_remote is not None:
                state = ("blocked" if pkg_block is not None else
                         "update" if (is_installed and is_outdated) else
                         "installed" if is_installed else "install")
            else:
                state = "orphan" if (has_remote and item_remote is None) else "local"
            theme_active = False
            if item.type == "theme" and is_installed:
                theme_active = bool(is_enabled)
            entry = {
                "pkg_id": pkg_id,
                "repo_index": repo_index,
                "name": item.name,
                "type": item.type,
                "type_label": ui.extension_type_labels.get(item.type, item.type),
                "installed": is_installed,
                "enabled": bool(is_enabled),
                "outdated": bool(is_outdated),
                "state": state,
                "version_change": ("{:s} \u2192 {:s}".format(item_local.version, item_remote.version)
                                   if state == "update" else ""),
                "blocked": pkg_block.reason if pkg_block is not None else "",
                "warnings": [str(w) for w in warnings],
                "tagline": "{:s}.".format(item.tagline) if item.tagline else "",
                "website": website,
                "website_text": ui.domain_extract_from_url(website) if website else "",
                "permissions": permissions,
                "maintainer": item.maintainer or "",
                "version": (iface_("{:s} ({:s} available)").format(item.version, item_remote.version)
                            if is_outdated else item.version) or "",
                "size": (ui.size_as_fmt_string(item_remote.archive_size)
                         if (item.type == "add-on" and has_remote and item_remote is not None) else ""),
                "license": item.license or "",
                "repository": repo.name,
                "path": os.path.join(repo.directory, pkg_id) if is_installed else "",
                "module": ui.pkg_repo_module_prefix(repo) + pkg_id,
                "system": (repo.source == 'SYSTEM'),
                "theme_active": theme_active,
            }
            if not is_installed:
                available.append(entry)
            elif pkg_block is not None:
                blocked.append(entry)
            else:
                groups[bool(is_outdated), bool(is_enabled)].append(entry)

    def by_name(e):
        return e["name"].casefold()

    # Blender's first group: the blocked ones first, then the outdated enabled ones, by name.
    installed = sorted(blocked + groups[True, True], key=lambda e: (e["blocked"] == "", by_name(e)))
    for key in ((True, False), (False, True), (False, False)):
        installed += sorted(groups[key], key=by_name)
    result["installed"] = installed
    result["available"] = available

    if getattr(wm, "extensions_blocked", 0):
        errors.append((
            "Found {:d} extension(s) blocked by the remote repository!\n"
            "Expand the extension to see the reason for blocking.\n"
            "Uninstall these extensions to remove the warning."
        ).format(wm.extensions_blocked))
    if not operation_in_progress and errors != ui.display_errors.errors_prev:
        result["errors"] = errors
    ui.display_errors.errors_curr = errors
    return json.dumps(result)

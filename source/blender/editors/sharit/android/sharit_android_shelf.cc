/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the 3D view's asset shelf as a native view (`SharitShelf.java`), as
 * the iPad's `sharit_asset_shelf.mm`. Blender's shelf region stays hidden; this reads the same
 * data Blender's grid does (`AssetView::build_items`):
 *
 * - the shelf instance of the main 3D view for its mode (Sculpt's and the paint modes' brushes,
 *   Pose mode's poses), its asset library, the assets the shelf type accepts, in the active
 *   catalog, matching the search;
 * - the tabs: All and the catalogs the shelf shows (changed from the catalogs menu as Blender's
 *   catalog selector changes them);
 * - a tap runs the shelf type's activate operator (`BRUSH_OT_asset_activate`), as a click in
 *   Blender's grid does; the active asset (the paint's brush) is ringed.
 *
 * - Blender -> Java: `shelf\t<type>\t<search>\t<loading 0|1>`, then `T\t<path>\t<name>\t<active>`
 *   a tab, `A\t<index>\t<name>\t<active>\t<preview png>` an asset,
 *   `C\t<path>\t<name>\t<depth>\t<enabled>` a catalog of the menu; `shelf_hide` when the main
 *   view has no shelf.
 * - Java -> Blender: `shelf\tpick\t<index>`, `shelf\ttab\t<path>`, `shelf\tsearch\t<text>`,
 *   `shelf\tcatalog\t<path>`.
 */

#include <algorithm>
#include <chrono>
#include <cstring>
#include <fnmatch.h>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "AS_asset_catalog.hh"
#include "AS_asset_catalog_path.hh"
#include "AS_asset_catalog_tree.hh"
#include "AS_asset_library.hh"
#include "AS_asset_representation.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_preview_image.hh"
#include "BKE_screen.hh"

#include "BLI_string.hh"

#include "DNA_asset_types.h"
#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_asset_list.hh"
#include "ED_asset_menu_utils.hh"
#include "ED_asset_shelf.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "intern/asset_shelf.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* `sharit_android_panels.cc`. */
std::string icons_dir_path();
bool png_save(ImBuf *ibuf, const std::string &path);

namespace shelf_ns = blender::ed::asset::shelf;

namespace {

struct MainShelfView {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  AssetShelf *shelf = nullptr;
};

MainShelfView main_shelf_view(bContext *C)
{
  MainShelfView v;
  wmWindowManager *wm = CTX_wm_manager(C);
  v.win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = v.win ? WM_window_get_active_screen(v.win) : nullptr;
  v.area = screen ? frame_main_area(screen) : nullptr;
  if (v.area == nullptr || v.area->spacetype != SPACE_VIEW3D) {
    v.area = nullptr;
    return v;
  }
  v.region = BKE_area_find_region_type(v.area, RGN_TYPE_WINDOW);
  v.shelf = shelf_ns::active_shelf_from_area(v.area);
  return v;
}

template<typename Fn> void in_main_view(bContext *C, const MainShelfView &v, Fn fn)
{
  const door::Scope scope(C, door::Where::given(v.win, v.area, v.region));
  fn();
}

bool matches_search(const std::string &search, StringRefNull name)
{
  if (search.empty()) {
    return true;
  }
  const std::string pattern = "*" + search + "*";
  return fnmatch(pattern.c_str(), name.c_str(), FNM_CASEFOLD) == 0;
}

std::optional<asset_system::AssetCatalogFilter> catalog_filter(
    const AssetShelf &shelf, const asset_system::AssetLibrary &library)
{
  if (shelf_ns::settings_is_all_catalog_active(shelf.settings) ||
      !shelf.settings.active_catalog_path)
  {
    return std::nullopt;
  }
  const asset_system::AssetCatalog *catalog = library.catalog_service().find_catalog_by_path(
      shelf.settings.active_catalog_path);
  if (catalog == nullptr) {
    return std::nullopt;
  }
  return library.catalog_service().create_catalog_filter(catalog->catalog_id);
}

asset_system::AssetRepresentation *find_asset(const AssetShelf &shelf, const std::string &id)
{
  asset_system::AssetRepresentation *found = nullptr;
  ed::asset::list::iterate(shelf.settings.asset_library_reference,
                           [&](asset_system::AssetRepresentation &asset) {
                             if (asset.library_relative_identifier() == id) {
                               found = &asset;
                               return false;
                             }
                             return true;
                           });
  return found;
}

std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

/** The asset's preview as a PNG in the cache ("" while it's being made or when it has none;
 * `r_done` false while it's being made). */
std::string preview_png(bContext *C, asset_system::AssetRepresentation &asset, bool *r_done)
{
  static std::map<std::string, std::string> written;
  const std::string key = asset.library_relative_identifier();
  if (auto it = written.find(key); it != written.end()) {
    *r_done = true;
    return it->second;
  }
  *r_done = false;
  asset.ensure_previewable(*C);
  PreviewImage *prv = asset.get_preview();
  if (prv == nullptr) {
    *r_done = true;
    written[key] = "";
    return "";
  }
  BKE_previewimg_ensure(prv, ICON_SIZE_PREVIEW);
  const uint w = prv->w[ICON_SIZE_PREVIEW], h = prv->h[ICON_SIZE_PREVIEW];
  const uint *rect = prv->rect[ICON_SIZE_PREVIEW];
  if (rect == nullptr || w == 0 || h == 0) {
    return ""; /* Still loading. */
  }
  *r_done = true;
  const std::string dir = icons_dir_path();
  std::string path;
  if (!dir.empty()) {
    if (ImBuf *ibuf = IMB_allocImBuf(w, h, ImBufFlags::ByteData)) {
      memcpy(ibuf->byte_data_for_write(), rect, size_t(w) * h * 4);
      const std::string file = dir + "asset_" +
                               std::to_string(std::hash<std::string>()(key)) + ".png";
      if (png_save(ibuf, file)) {
        path = file;
      }
      IMB_freeImBuf(ibuf);
    }
  }
  written[key] = path;
  return path;
}

/** The asset identifiers of the last message, by the index Java picks with. */
std::vector<std::string> g_ids;
std::string g_sent;
std::chrono::steady_clock::time_point g_last;

std::string build_message(bContext *C)
{
  const MainShelfView v = main_shelf_view(C);
  AssetShelf *shelf = v.shelf;
  if (shelf == nullptr || shelf->type == nullptr) {
    return "shelf_hide";
  }
  AssetLibraryReference &library_ref = shelf_ns::settings_ensure_valid_library_ref(
      shelf->settings);
  ed::asset::list::storage_fetch(&library_ref, C);
  bool loading = !ed::asset::list::is_loaded(&library_ref);
  std::string msg = std::string("shelf\t") + clean(shelf->idname) + "\t" +
                    clean(shelf->settings.search_string) + "\t";
  std::string body;

  body += "\nT\t\tAll\t" +
          std::string(shelf_ns::settings_is_all_catalog_active(shelf->settings) ? "1" : "0");
  std::set<std::string> tab_paths;
  shelf_ns::settings_foreach_enabled_catalog_path(
      *shelf, [&](const asset_system::AssetCatalogPath &path) {
        if (tab_paths.insert(path.str()).second) {
          body += "\nT\t" + clean(path.str()) + "\t" + clean(path.name()) + "\t" +
                  (shelf_ns::settings_is_active_catalog(shelf->settings, path) ? "1" : "0");
        }
      });

  g_ids.clear();
  const asset_system::AssetLibrary *library = ed::asset::list::library_get_once_available(
      library_ref);
  if (library != nullptr) {
    std::optional<AssetWeakReference> active;
    if (shelf->type->get_active_asset) {
      in_main_view(C, v, [&]() {
        if (const AssetWeakReference *ref = shelf->type->get_active_asset(shelf->type)) {
          active = *ref;
        }
      });
    }
    const std::optional<asset_system::AssetCatalogFilter> filter = catalog_filter(*shelf,
                                                                                  *library);
    const std::string search = shelf->settings.search_string;
    ed::asset::list::iterate(library_ref, [&](asset_system::AssetRepresentation &asset) {
      if (!shelf_ns::type_asset_poll(*shelf->type, asset)) {
        return true;
      }
      if (filter && !filter->contains(asset.get_metadata().catalog_id)) {
        return true;
      }
      if (!matches_search(search, asset.get_name())) {
        return true;
      }
      bool done = true;
      const std::string png = preview_png(C, asset, &done);
      loading = loading || !done;
      const bool is_active = active && *active == asset.make_weak_reference();
      body += "\nA\t" + std::to_string(g_ids.size()) + "\t" + clean(asset.get_name()) + "\t" +
              (is_active ? "1" : "0") + "\t" + png;
      g_ids.push_back(asset.library_relative_identifier());
      return true;
    });

    if (std::shared_ptr<const asset_system::AssetCatalogTree> tree =
            library->catalog_service().catalog_tree())
    {
      std::set<std::string> menu_paths;
      tree->foreach_item([&](const asset_system::AssetCatalogTreeItem &item) {
        const asset_system::AssetCatalogPath path = item.catalog_path();
        if (!menu_paths.insert(path.str()).second) {
          return;
        }
        const std::string p = path.str();
        body += "\nC\t" + clean(p) + "\t" + clean(item.get_name()) + "\t" +
                std::to_string(std::count(p.begin(), p.end(), '/')) + "\t" +
                (shelf_ns::settings_is_catalog_path_enabled(*shelf, path) ? "1" : "0");
      });
    }
  }
  return msg + (loading ? "1" : "0") + body;
}

void activate_asset(bContext *C, const std::string &id)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr || v.shelf->type == nullptr || v.region == nullptr) {
    return;
  }
  asset_system::AssetRepresentation *asset = find_asset(*v.shelf, id);
  if (asset == nullptr || asset->is_online_only()) {
    return;
  }
  wmOperatorType *ot = WM_operatortype_find(v.shelf->type->activate_operator.c_str(), true);
  if (ot == nullptr) {
    return;
  }
  in_main_view(C, v, [&]() {
    door::operator_call(C, ot, wm::OpCallContext::InvokeRegionWin, [&](PointerRNA &props) {
      ed::asset::operator_asset_reference_props_set(*asset, props);
    });
  });
  WM_main_add_notifier(NC_SPACE | ND_REGIONS_ASSET_SHELF, nullptr);
}

void set_tab(bContext *C, const std::string &path)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr) {
    return;
  }
  if (path.empty()) {
    shelf_ns::settings_set_all_catalog_active(v.shelf->settings);
  }
  else {
    shelf_ns::settings_set_active_catalog(v.shelf->settings, asset_system::AssetCatalogPath(path));
  }
}

void set_search(bContext *C, const std::string &text)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf) {
    STRNCPY(v.shelf->settings.search_string, text.c_str());
  }
}

void toggle_catalog(bContext *C, const std::string &path)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr) {
    return;
  }
  std::vector<std::string> enabled;
  shelf_ns::settings_foreach_enabled_catalog_path(
      *v.shelf, [&](const asset_system::AssetCatalogPath &p) { enabled.push_back(p.str()); });
  auto it = std::find(enabled.begin(), enabled.end(), path);
  if (it != enabled.end()) {
    enabled.erase(std::remove(enabled.begin(), enabled.end(), path), enabled.end());
  }
  else {
    enabled.push_back(path);
  }
  shelf_ns::settings_clear_enabled_catalogs(*v.shelf);
  for (const std::string &p : enabled) {
    shelf_ns::settings_set_catalog_path_enabled(*v.shelf, asset_system::AssetCatalogPath(p));
  }
  U.runtime.is_dirty = true; /* (Brush shelves keep their catalogs in the Preferences.) */
}

}  // namespace

void shelf_tick(bContext *C)
{
  if (!frame_active()) {
    if (!g_sent.empty() && g_sent != "shelf_hide") {
      g_sent = "shelf_hide";
      GHOST_android_sharit_ui("shelf_hide");
    }
    return;
  }
  const auto now = std::chrono::steady_clock::now();
  if (now - g_last < std::chrono::milliseconds(250)) {
    return;
  }
  g_last = now;
  door::read(door::Where::window(), [](bContext *C) {
    const std::string msg = build_message(C);
    if (msg != g_sent) {
      g_sent = msg;
      GHOST_android_sharit_ui(msg.c_str());
    }
  });
}

bool shelf_command(bContext * /*C*/, const std::string &command)
{
  if (command.rfind("shelf\t", 0) != 0) {
    return false;
  }
  const size_t tab = command.find('\t', 6);
  const std::string verb = command.substr(6, tab == std::string::npos ? std::string::npos :
                                                                        tab - 6);
  const std::string arg = tab == std::string::npos ? std::string() : command.substr(tab + 1);
  if (verb == "pick") {
    const size_t index = size_t(std::max(0, atoi(arg.c_str())));
    if (index < g_ids.size()) {
      const std::string id = g_ids[index];
      door::run(door::Where::window(), [id](bContext *C) { activate_asset(C, id); });
    }
  }
  else if (verb == "tab") {
    door::run(door::Where::window(), [arg](bContext *C) { set_tab(C, arg); });
  }
  else if (verb == "search") {
    door::run(door::Where::window(), [arg](bContext *C) { set_search(C, arg); });
  }
  else if (verb == "catalog") {
    door::run(door::Where::window(), [arg](bContext *C) { toggle_catalog(C, arg); });
  }
  g_last = {};
  return true;
}

}  // namespace blender::ed::sharit::android

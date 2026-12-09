/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * (editors, 12-08: add-ons) The add-ons' sidebar categories (see `sharit_addon_sidebar.hh`).
 */

#include <algorithm>
#include <set>

#include "BKE_context.hh"
#include "BKE_screen.hh"
#include "BKE_workspace.hh"

#include "BLI_listbase.hh"
#include "BLI_time.hh"

#include "DNA_screen_types.h"

#include "ED_screen.hh"

#include "UI_interface_c.hh"

#include "sharit_addon_sidebar.hh"
#include "sharit_door.hh"

namespace blender::ed::sharit {

namespace {

/** The last answer, and what it was read for. */
struct Cache {
  const ScrArea *area = nullptr;
  short spacetype = 0;
  int paneltypes = -1;
  double at = -1.0;
  std::vector<std::string> categories;
};
Cache g_cache;

}  // namespace

std::vector<std::string> addon_sidebar_categories(bContext *C, ScrArea *area)
{
  if (area == nullptr || area->type == nullptr ||
      BKE_area_find_region_type(area, RGN_TYPE_UI) == nullptr)
  {
    return {};
  }
  ARegionType *art = BKE_regiontype_from_id(area->type, RGN_TYPE_UI);
  if (art == nullptr) {
    return {};
  }
  const int paneltypes = BLI_listbase_count(&art->paneltypes);
  const double now = BLI_time_now_seconds();
  if (g_cache.area == area && g_cache.spacetype == area->spacetype &&
      g_cache.paneltypes == paneltypes && now - g_cache.at < 0.5)
  {
    return g_cache.categories;
  }
  g_cache.area = area;
  g_cache.spacetype = area->spacetype;
  g_cache.paneltypes = paneltypes;
  g_cache.at = now;
  g_cache.categories.clear();

  /* Blender's own categories: a panel without an owner (registered at startup, not by an
   * add-on). An add-on's panel in one of them is left to that category. */
  std::set<std::string> blenders;
  bool any_addon = false;
  for (const PanelType &type : art->paneltypes) {
    const PanelType *pt = &type;
    if (pt->category[0] == '\0') {
      continue;
    }
    if (pt->owner_id[0] == '\0') {
      blenders.insert(pt->category);
    }
    else {
      any_addon = true;
    }
  }
  if (!any_addon) {
    return {};
  }
  /* The polls ask in the sidebar's own context, as Blender's drawing of it does. */
  const door::Scope scope(C, door::Where::editor(area->spacetype, door::Role::Main, RGN_TYPE_UI));
  if (!scope.ok() || CTX_wm_area(C) != area) {
    return {};
  }
  const WorkSpace *workspace = CTX_wm_workspace(C);
  for (PanelType &type : art->paneltypes) {
    PanelType *pt = &type;
    if (pt->parent != nullptr || pt->owner_id[0] == '\0' || pt->category[0] == '\0' ||
        (pt->flag & PANEL_TYPE_INSTANCED) || blenders.count(pt->category))
    {
      continue;
    }
    const std::string category = pt->category;
    if (std::find(g_cache.categories.begin(), g_cache.categories.end(), category) !=
        g_cache.categories.end())
    {
      continue;
    }
    if (workspace && !BKE_workspace_owner_id_check(workspace, pt->owner_id)) {
      continue;
    }
    if (pt->poll && !pt->poll(C, pt)) {
      continue;
    }
    g_cache.categories.push_back(category);
  }
  return g_cache.categories;
}

std::string addon_sidebar_open(const ScrArea *area)
{
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_UI) : nullptr;
  if (region == nullptr || !region->runtime->visible) {
    return {};
  }
  const char *category = ui::panel_category_active_get(region, false);
  return category ? category : "";
}

void addon_sidebar_category_set(ScrArea *area, const std::string &category)
{
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_UI) : nullptr;
  if (region == nullptr) {
    return;
  }
  ui::panel_category_active_set(region, category.c_str());
  ED_region_tag_redraw(region);
}

}  // namespace blender::ed::sharit

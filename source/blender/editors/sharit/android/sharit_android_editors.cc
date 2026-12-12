/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the right column's Editors list, as the iPad's
 * (`sharit_touch_layout.mm`, `sk_editorsMenuFrom:`): which of the workspace's other editors the
 * drawer shows, any editor Blender's editor-type menu lists (by its groups) for the drawer,
 * Blender's own sidebar and toolbar of the main editor, and which editor fills the window.
 *
 * `editors` asks for the list; Java gets `editors` and one line per entry:
 *   `S\t<heading>`                                   a heading,
 *   `I\t<id>\t<name>\t<icon png>\t<1 checked>`        an entry,
 *   `A\t<group>\t<id>\t<name>\t<icon png>\t<1>`       an editor of "Show in the Drawer"'s groups.
 * `editors_pick <id>` picks one (the iPad's identifiers: `d:<i>`, `t:<type>`, `r:sidebar`,
 * `r:shelf`, `r:toolbar`, `m:home`, `m:now`, `m:<i>`).
 */

#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"
#include "BLI_vector.hh"

#include "BKE_context.hh"
#include "BKE_screen.hh"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "MEM_guardedalloc.h"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

std::string icon_png_id(int icon);

namespace {

struct View {
  wmWindow *win = nullptr;
  bScreen *screen = nullptr;
  ScrArea *area = nullptr; /* The main editor (the frame's). */
  bool v3d = false;
};

View main_view(bContext *C)
{
  View mv;
  mv.win = CTX_wm_window(C);
  if (mv.win == nullptr) {
    wmWindowManager *wm = CTX_wm_manager(C);
    mv.win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  }
  mv.screen = mv.win ? WM_window_get_active_screen(mv.win) : nullptr;
  mv.area = mv.screen ? frame_main_area(mv.screen) : nullptr;
  mv.v3d = mv.area && mv.area->spacetype == SPACE_VIEW3D;
  return mv;
}

std::string clean(std::string s)
{
  for (char &c : s) {
    if (c == '\t' || c == '\n') {
      c = ' ';
    }
  }
  return s;
}

std::string quoted(const std::string &s)
{
  return "'" + s + "'";
}

struct OtherEditor {
  std::string name;
  int icon = 0;
  bool in_drawer = false;
  bool drawer_ok = true;
};

OtherEditor editor_of(bContext *C, bScreen *screen, ScrArea *area)
{
  OtherEditor e;
  PointerRNA ptr = RNA_pointer_create_discrete(&screen->id, RNA_Area, area);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "ui_type");
  if (prop == nullptr) {
    return e;
  }
  const int value = RNA_property_enum_get(&ptr, prop);
  const EnumPropertyItem *items = nullptr;
  int count = 0;
  bool free_items = false;
  RNA_property_enum_items(C, &ptr, prop, &items, &count, &free_items);
  for (int i = 0; i < count; i++) {
    if (items[i].identifier && items[i].identifier[0] && items[i].value == value) {
      e.name = items[i].name ? items[i].name : "";
      e.icon = items[i].icon;
      break;
    }
  }
  if (free_items) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  if (e.name.empty()) {
    e.name = "Editor";
  }
  return e;
}

struct EditorType {
  std::string id, name, heading;
  int icon = 0;
};

std::vector<EditorType> editor_types(bContext *C, bScreen *screen, ScrArea *area)
{
  std::vector<EditorType> out;
  if (screen == nullptr || area == nullptr) {
    return out;
  }
  PointerRNA ptr = RNA_pointer_create_discrete(&screen->id, RNA_Area, area);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "ui_type");
  if (prop == nullptr) {
    return out;
  }
  const EnumPropertyItem *items = nullptr;
  int count = 0;
  bool free_items = false;
  RNA_property_enum_items_gettexted(C, &ptr, prop, &items, &count, &free_items);
  std::string heading;
  for (int i = 0; i < count; i++) {
    const EnumPropertyItem &it = items[i];
    if (it.identifier == nullptr || it.identifier[0] == '\0') {
      if (it.name) {
        heading = it.name;
      }
      continue;
    }
    EditorType t;
    t.id = it.identifier;
    t.name = it.name ? it.name : it.identifier;
    t.icon = it.icon;
    t.heading = heading;
    out.push_back(std::move(t));
  }
  if (free_items) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  return out;
}

std::string editor_type_of(bContext *C, bScreen *screen, ScrArea *area)
{
  if (screen == nullptr || area == nullptr) {
    return "";
  }
  PointerRNA ptr = RNA_pointer_create_discrete(&screen->id, RNA_Area, area);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "ui_type");
  const char *id = nullptr;
  if (prop && RNA_property_enum_identifier(C, &ptr, prop, RNA_property_enum_get(&ptr, prop), &id))
  {
    return id ? id : "";
  }
  return "";
}

constexpr int k_other_editors_max = 24;

std::string area_qualifier(const ScrArea *area)
{
  if (area == nullptr || area->spacetype != SPACE_VIEW3D) {
    return "";
  }
  const ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
  const RegionView3D *rv3d = region ? static_cast<const RegionView3D *>(region->regiondata) :
                                      nullptr;
  return (rv3d && rv3d->persp == RV3D_CAMOB) ? " (Camera)" : "";
}

struct FullScreenEntry {
  std::string id, name;
  int icon = 0;
  bool checked = false;
};

std::vector<OtherEditor> other_editors(bContext *C, const View &mv)
{
  std::vector<OtherEditor> list;
  if (mv.screen == nullptr) {
    return list;
  }
  ScrArea *areas[k_other_editors_max];
  const int n = frame_other_areas(mv.screen, areas, k_other_editors_max);
  const ScrArea *drawer = frame_drawer_area(mv.screen, nullptr);
  for (int i = 0; i < n; i++) {
    OtherEditor e = editor_of(C, mv.screen, areas[i]);
    e.in_drawer = areas[i] == drawer;
    e.drawer_ok = areas[i]->spacetype != SPACE_VIEW3D;
    list.push_back(e);
  }
  return list;
}

std::vector<FullScreenEntry> full_screen_entries(bContext *C,
                                                 const View &mv,
                                                 const std::vector<OtherEditor> &editors)
{
  std::vector<FullScreenEntry> entries;
  const bool picked = mv.screen && frame_main_area_picked(mv.screen);
  ScrArea *home_area = mv.screen ? frame_default_main_area(mv.screen) : nullptr;
  if (home_area) {
    const OtherEditor own = editor_of(C, mv.screen, home_area);
    entries.push_back({"m:home", own.name, own.icon, !picked});
  }
  if (picked && mv.area) {
    const OtherEditor now = editor_of(C, mv.screen, mv.area);
    entries.push_back({"m:now", now.name + area_qualifier(mv.area), now.icon, true});
  }
  ScrArea *others[k_other_editors_max];
  const int n = mv.screen ? frame_other_areas(mv.screen, others, k_other_editors_max) : 0;
  for (size_t i = 0; i < editors.size(); i++) {
    const ScrArea *area = int(i) < n ? others[i] : nullptr;
    if (home_area && area == home_area) {
      continue;
    }
    entries.push_back(
        {"m:" + std::to_string(i), editors[i].name + area_qualifier(area), editors[i].icon, false});
  }
  std::map<std::string, int> seen;
  for (FullScreenEntry &e : entries) {
    const int count = ++seen[e.name];
    if (count > 1) {
      e.name += " (" + std::to_string(count) + ")";
    }
  }
  return entries;
}

bool toolbar_entry_wanted(const View &mv)
{
  if (mv.area == nullptr || !ELEM(mv.area->spacetype, SPACE_CLIP, SPACE_SEQ, SPACE_NODE, SPACE_IMAGE))
  {
    return false;
  }
  const ARegion *tools = BKE_area_find_region_type(mv.area, RGN_TYPE_TOOLS);
  return tools != nullptr &&
         (frame_region_hidden(mv.area, tools) || frame_blender_region_shown(RGN_TYPE_TOOLS));
}

void editors_send(bContext *C)
{
  const View mv = main_view(C);
  std::string msg = "editors";
  auto entry = [&](const std::string &id, const std::string &name, const int icon, bool checked) {
    msg += "\nI\t" + id + "\t" + clean(name) + "\t" + (icon ? icon_png_id(icon) : std::string()) +
           "\t" + (checked ? "1" : "0");
  };
  auto heading = [&](const char *name) { msg += std::string("\nS\t") + name; };

  const std::vector<OtherEditor> editors = other_editors(C, mv);
  bool any_drawer = false;
  for (const OtherEditor &e : editors) {
    any_drawer |= e.drawer_ok;
  }
  if (any_drawer) {
    heading("Drawer");
    for (size_t i = 0; i < editors.size(); i++) {
      if (!editors[i].drawer_ok) {
        continue;
      }
      entry("d:" + std::to_string(i),
            editors[i].name,
            editors[i].icon,
            editors[i].in_drawer && frame_drawer_open() && !frame_shelf_shown());
    }
  }
  /* Any editor an area can be, by Blender's groups: "Show in the Drawer". */
  {
    ScrArea *drawer = mv.screen ? frame_drawer_area(mv.screen, nullptr) : nullptr;
    const std::string now = (drawer && frame_drawer_open() && !frame_shelf_shown()) ?
                                editor_type_of(C, mv.screen, drawer) :
                                std::string();
    std::string any;
    for (const EditorType &t : editor_types(C, mv.screen, drawer ? drawer : mv.area)) {
      if (t.id == "VIEW_3D") {
        continue;
      }
      any += "\nA\t" + clean(t.heading.empty() ? "Editors" : t.heading) + "\tt:" + t.id + "\t" +
             clean(t.name) + "\t" + (t.icon ? icon_png_id(t.icon) : std::string()) + "\t" +
             (t.id == now ? "1" : "0");
    }
    if (!any.empty()) {
      heading("Any Editor");
      msg += any;
    }
  }
  bool own = false;
  if (mv.area != nullptr && BKE_area_find_region_type(mv.area, RGN_TYPE_UI) != nullptr) {
    heading("Blender's Own");
    own = true;
    const ARegion *region = BKE_area_find_region_type(mv.area, RGN_TYPE_UI);
    entry("r:sidebar", "Blender's Sidebar", 0, region && region->runtime->visible);
    if (!mv.v3d && BKE_area_find_region_type(mv.area, RGN_TYPE_ASSET_SHELF) != nullptr) {
      const ARegion *r = BKE_area_find_region_type(mv.area, RGN_TYPE_ASSET_SHELF);
      entry("r:shelf", "Blender's Asset Shelf", 0, r && r->runtime->visible);
    }
  }
  if (toolbar_entry_wanted(mv)) {
    if (!own) {
      heading("Blender's Own");
    }
    const ARegion *tools = BKE_area_find_region_type(mv.area, RGN_TYPE_TOOLS);
    entry("r:toolbar", "Blender's Toolbar", 0, tools && tools->runtime->visible);
  }
  heading("Full Screen");
  for (const FullScreenEntry &e : full_screen_entries(C, mv, editors)) {
    entry(e.id, e.name, e.icon, e.checked);
  }
  GHOST_android_sharit_ui(msg.c_str());
}

void drawer_editor_set(bContext *C, const View &mv, const std::string &type)
{
  if (mv.screen == nullptr || mv.win == nullptr) {
    return;
  }
  ScrArea *areas[k_other_editors_max];
  const int n = frame_other_areas(mv.screen, areas, k_other_editors_max);
  for (int i = 0; i < n; i++) {
    if (areas[i]->spacetype != SPACE_VIEW3D && editor_type_of(C, mv.screen, areas[i]) == type) {
      frame_drawer_shelf_set(false);
      frame_drawer_area_set(areas[i]);
      frame_drawer_set(true);
      return;
    }
  }
  ScrArea *drawer = frame_drawer_area(mv.screen, nullptr);
  if (drawer == nullptr) {
    ScrArea *main = frame_main_area(mv.screen);
    ARegion *region = main ? BKE_area_find_region_type(main, RGN_TYPE_WINDOW) : nullptr;
    wmOperatorType *split = WM_operatortype_find("SCREEN_OT_area_split", false);
    if (main == nullptr || region == nullptr || split == nullptr) {
      return;
    }
    Vector<ScrArea *> before;
    for (ScrArea &a : mv.screen->areabase) {
      before.append(&a);
    }
    {
      door::Scope scope(C, door::Where::region_of(mv.win, main, region));
      door::operator_call(C, split, false, {{"direction", "'HORIZONTAL'"}, {"factor", "0.25"}});
    }
    for (ScrArea &a : mv.screen->areabase) {
      if (!before.contains(&a)) {
        drawer = &a;
      }
    }
    if (drawer == nullptr) {
      return;
    }
  }
  if (editor_type_of(C, mv.screen, drawer) != type) {
    ARegion *region = BKE_area_find_region_type(drawer, RGN_TYPE_WINDOW);
    wmOperatorType *set = WM_operatortype_find("WM_OT_context_set_enum", false);
    if (set == nullptr) {
      return;
    }
    door::Scope scope(C, door::Where::region_of(mv.win, drawer, region));
    door::operator_call(C, set, false, {{"data_path", "'area.ui_type'"}, {"value", quoted(type)}});
  }
  frame_drawer_shelf_set(false);
  frame_drawer_area_set(drawer);
  frame_drawer_set(true);
}

void editors_pick(bContext *C, const std::string &id)
{
  const View mv = main_view(C);
  if (mv.screen == nullptr || id.size() < 3) {
    return;
  }
  if (id == "m:home" || id == "m:now") {
    frame_main_area_set(nullptr);
    return;
  }
  if (id[0] == 'r') {
    const int type = id == "r:shelf"   ? RGN_TYPE_ASSET_SHELF :
                     id == "r:toolbar" ? RGN_TYPE_TOOLS :
                                         RGN_TYPE_UI;
    ARegion *region = mv.area ? BKE_area_find_region_type(mv.area, type) : nullptr;
    const bool show = !(region && region->runtime->visible);
    frame_blender_region_set(type, show);
    if (show && region && (region->flag & RGN_FLAG_HIDDEN)) {
      /* Blender's own switch for it too (as View > Sidebar sets it). */
      region->flag &= ~RGN_FLAG_HIDDEN;
      ED_area_tag_region_size_update(mv.area, region);
    }
    if (mv.area) {
      ED_area_tag_redraw(mv.area);
    }
    return;
  }
  ScrArea *areas[k_other_editors_max];
  const int n = frame_other_areas(mv.screen, areas, k_other_editors_max);
  if (id.compare(0, 2, "t:") == 0) {
    drawer_editor_set(C, mv, id.substr(2));
    return;
  }
  const int index = atoi(id.c_str() + 2);
  if (index < 0 || index >= n) {
    return;
  }
  if (id[0] == 'd') {
    if (areas[index]->spacetype == SPACE_VIEW3D) {
      return;
    }
    frame_drawer_shelf_set(false);
    frame_drawer_area_set(areas[index]);
    frame_drawer_set(true);
  }
  else if (id[0] == 'm') {
    frame_main_area_set(areas[index]);
  }
}

}  // namespace

/* -------------------------------------------------------------------- */
/** \name The pane bar (the iPad's `sharit_pane_bar.mm`)
 *
 * The native bar along the drawer's top: the editor's name, or the workspace's drawer editors as
 * tabs; its described header where it has one (Blender's own hidden); Fill Screen. And along the
 * top of an editor the user put full screen: its name and Exit Full Screen (a 3D view has the
 * button in its own row).
 * \{ */

/** The bar's height in dp (the iPad's `k_drawer_header_pt`). */
static constexpr float k_pane_bar_dp = 46.0f;

void pane_bar_tick(bContext *C)
{
  static std::string sent_drawer, sent_main;
  const View mv = main_view(C);
  if (mv.win == nullptr || mv.screen == nullptr) {
    return;
  }
  const int win_h = WM_window_native_pixel_y(mv.win);
  ScrArea *drawer = frame_drawer_area(mv.screen, nullptr);
  rcti rect;
  const bool shown = drawer && frame_drawer_rect(&rect) && !frame_shelf_shown() &&
                     !frame_drawer_filled();
  const bool native = drawer_header_set(shown ? drawer->spacetype : short(0));
  frame_set_drawer_header(shown ? k_pane_bar_dp : 0.0f, native);
  std::string msg = "panebar\t0";
  if (shown) {
    const OtherEditor e = editor_of(C, mv.screen, drawer);
    std::string tabs;
    int count = 0;
    const std::vector<OtherEditor> editors = other_editors(C, mv);
    for (size_t i = 0; i < editors.size(); i++) {
      if (!editors[i].drawer_ok) {
        continue;
      }
      if (count++) {
        tabs += '\x1e';
      }
      tabs += "d:" + std::to_string(i) + '\x1f' + clean(editors[i].name) + '\x1f' +
              (editors[i].icon ? icon_png_id(editors[i].icon) : std::string()) + '\x1f' +
              (editors[i].in_drawer ? "1" : "0");
    }
    std::ostringstream o;
    o << "panebar\t1\t" << rect.xmin << '\t' << (win_h - rect.ymax - 1) << '\t'
      << (BLI_rcti_size_x(&rect) + 1) << '\t' << clean(e.name) << '\t'
      << (e.icon ? icon_png_id(e.icon) : std::string()) << '\t' << (native ? 1 : 0) << '\t'
      << tabs;
    msg = o.str();
  }
  if (msg != sent_drawer) {
    sent_drawer = msg;
    GHOST_android_sharit_ui(msg.c_str());
  }

  const bool picked = mv.area && frame_main_area_picked(mv.screen);
  const bool main_bar = picked && !mv.v3d;
  frame_set_main_bar(main_bar ? k_pane_bar_dp : 0.0f);
  std::string m = std::string("mainbar\t0\t") + (picked && mv.v3d ? "1" : "0");
  if (main_bar) {
    const OtherEditor e = editor_of(C, mv.screen, mv.area);
    const rcti &r = mv.area->totrct;
    std::ostringstream o;
    o << "mainbar\t1\t0\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
      << (BLI_rcti_size_x(&r) + 1) << '\t' << clean(e.name) << '\t'
      << (e.icon ? icon_png_id(e.icon) : std::string());
    m = o.str();
  }
  if (m != sent_main) {
    sent_main = m;
    GHOST_android_sharit_ui(m.c_str());
  }
}

/** \} */

bool editors_command(bContext *C, const std::string &command)
{
  std::istringstream in(command);
  std::string verb;
  in >> verb;
  if (verb == "editors") {
    editors_send(C);
    return true;
  }
  if (verb == "pane_fill" || verb == "pane_exit") {
    /* The pane bar's button: the drawer's editor fills the screen (Blender's Ctrl Space), or
     * the editor put full screen gives way again. */
    const View mv = main_view(C);
    frame_drawer_fill_set(mv.screen, verb == "pane_fill");
  }
  else if (verb == "editors_pick") {
    std::string id;
    in >> id;
    editors_pick(C, id);
  }
  else {
    return false;
  }
  const View mv = main_view(C);
  if (mv.screen) {
    mv.screen->do_refresh = true;
  }
  if (mv.win) {
    WM_event_add_notifier_ex(CTX_wm_manager(C), mv.win, NC_SCREEN | NA_EDITED, nullptr);
  }
  GHOST_android_sharit_ui(frame_drawer_open() ? "drawerstate\t1" : "drawerstate\t0");
  return true;
}

/** The dock's Outliner (or Properties) is one of Blender's own editors the frame lays out in the
 * dock: a screen without one (a startup file saved with the 3D View alone) gets one, Blender's
 * split of the main editor along its side, made that type (as the drawer's editor is made).
 * Its rows come from that editor's drawing, so without it the dock's Outliner stayed empty. */
void dock_editor_ensure(bContext *C, const int spacetype)
{
  const View mv = main_view(C);
  if (mv.screen == nullptr || mv.win == nullptr) {
    return;
  }
  for (ScrArea &a : mv.screen->areabase) {
    if (a.spacetype == spacetype) {
      return;
    }
  }
  ScrArea *main = frame_main_area(mv.screen);
  ARegion *region = main ? BKE_area_find_region_type(main, RGN_TYPE_WINDOW) : nullptr;
  wmOperatorType *split = WM_operatortype_find("SCREEN_OT_area_split", false);
  wmOperatorType *set = WM_operatortype_find("WM_OT_context_set_enum", false);
  if (main == nullptr || region == nullptr || split == nullptr || set == nullptr) {
    return;
  }
  Vector<ScrArea *> before;
  for (ScrArea &a : mv.screen->areabase) {
    before.append(&a);
  }
  {
    door::Scope scope(C, door::Where::region_of(mv.win, main, region));
    door::operator_call(C, split, false, {{"direction", "'VERTICAL'"}, {"factor", "0.8"}});
  }
  ScrArea *made = nullptr;
  for (ScrArea &a : mv.screen->areabase) {
    if (!before.contains(&a)) {
      made = &a;
    }
  }
  if (made == nullptr) {
    return;
  }
  ARegion *made_region = BKE_area_find_region_type(made, RGN_TYPE_WINDOW);
  door::Scope scope(C, door::Where::region_of(mv.win, made, made_region));
  door::operator_call(C,
                      set,
                      false,
                      {{"data_path", "'area.ui_type'"},
                       {"value", spacetype == SPACE_OUTLINER ? "'OUTLINER'" : "'PROPERTIES'"}});
}

/** The drawer opened on a screen with no editor for it (a startup file with the 3D View alone):
 * the Timeline made along the main editor's foot first, as the Editors menu's pick makes one. */
void drawer_ensure(bContext *C)
{
  const View mv = main_view(C);
  if (mv.screen == nullptr || frame_drawer_area(mv.screen, nullptr) != nullptr) {
    return;
  }
  drawer_editor_set(C, mv, "TIMELINE");
}

}  // namespace blender::ed::sharit::android

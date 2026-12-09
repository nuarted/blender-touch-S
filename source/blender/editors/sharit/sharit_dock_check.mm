/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of the "add" buttons in the dock's Properties tabs in Classic Touch (development:
 * `Documents/touch_dock_buttons_check_request` holding "<tag>", "<tag>|<name part>" or
 * "<tag>|<name part>|deep" (or "full"), report `Documents/run/touch_dock_buttons_check.txt`, ending in
 * "[dock] done <tag>").
 *
 * Hand test: "the Modifiers tab's Add Modifier button does nothing when pressed". For every tab
 * of the Properties editor in the dock, every button that adds something or opens a list (the
 * native tabs' "Add ..." / "New" buttons; in the tabs Blender draws, its add and new operators,
 * "+" list buttons, menus, popovers and data-block pickers that are on screen) is pressed, and
 * within a moment either a popup has opened (one of Blender's, or a native menu standing in for
 * it) or something was added (an undo step was written or a count changed). Popups are closed
 * and what was added is undone before the next press.
 *
 * Collapsed panels (Blender's and the native tabs' sections) are opened for the tab and closed
 * again after it, and a tab Blender draws is scrolled a page at a time to its end and back, so
 * buttons below the fold are pressed too. Four drop-downs a tab stand for the rest, unless the
 * request says "full" (every drop-down: a long run). Opening panels and scrolling happen only
 * when the request says "deep" or "full"; otherwise the buttons on screen are pressed.
 */

#import <UIKit/UIKit.h>
#import <objc/message.h>

#include <functional>
#include <set>
#include <map>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BKE_context.hh"
#include "BKE_curveprofile.h"
#include "BKE_layer.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_undo_system.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"

#include "DEG_depsgraph.hh"

#include "DNA_anim_types.h"
#include "DNA_curve_enums.h"
#include "DNA_curveprofile_types.h"
#include "DNA_modifier_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_sharit_frame.hh"
#include "ED_screen.hh"
#include "ED_undo.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_path.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#import "SKColorViews.h"
#import "SKCurveView.h"
#import "SKButton.h"
#import "SKLabel.h"
#import "SKImageViews.h"
#import "SKItems.h"
#import "SKNormalSphere.h"
#import "SKListView.h"

#include "sharit_asset_shelf.hh"
#import "SKPanel.h"
#import "SKPopover.h"
#import "SKSearchList.h"
#import "SKSegmented.h"
#import "SKSwitch.h"
#import "SKTextField.h"
#import "SKPullDown.h"
#import "SKNumberField.h"
#import "SKPanel.h"
#import "SKPopover.h"

#include "sharit_internal.hh"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

namespace blender::ed::sharit {

namespace {

struct Candidate {
  std::string name;
  /** Tells one button from another across redraws and scrolling. */
  std::string key;
  bool native = false;
  SKButton *button = nil; /* Native. */
  int xy[2] = {0, 0};     /* Blender-drawn: the middle of the button, window pixels. */
};

struct Signature {
  int keying_sets = 0;
  int keying_paths = 0;
  const void *undo_step = nullptr;
  int undo_steps = 0;
  int ids = 0;
  int counts = 0;
};

FILE *g_out = nullptr;
std::string g_tag;
std::string g_only;
std::vector<std::pair<int, std::string>> g_tabs;
size_t g_tab = 0;
int g_start_tab = 0;
bool g_start_dock = false;
int g_fail = 0;
int g_pressed = 0;
int g_shots = 0;
Signature g_before;
std::string g_name;
bool g_native = false;
bool g_second = false;
bool g_modifier_done = false;
/** Every drop-down, not four a tab. */
bool g_full = false;
/** Collapsed panels opened and the tabs scrolled (the request's "deep" or "full"). */
bool g_deep = false;
/** This tab: the buttons done, the one being pressed, drop-downs pressed, pages scrolled. */
std::set<std::string> g_done;
std::string g_key;
int g_menus_tab = 0;
int g_tab_pressed = 0;
int g_pages = 0;
/** This tab: what the check opened (closed again after it) and where the region was scrolled. */
std::set<const Panel *> g_panels_opened;
std::set<const LayoutPanelState *> g_states_opened;
NSHashTable<SKSection *> *g_sections_opened = nil;
bool g_scroll_saved = false;
float g_scroll = 0.0f;
int g_opened_total = 0;

void after(const double seconds, std::function<void(bContext *)> fn)
{
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, fn);
                 });
}

wmWindow *main_win(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  return wm ? wm->windows.first() : nullptr;
}

/** The dock's Properties editor: the one on screen in the main window. */
ScrArea *properties_area(bContext *C)
{
  wmWindow *win = main_win(C);
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return nullptr;
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype == SPACE_PROPERTIES && area.winx > 8 && area.winy > 8) {
      return &area;
    }
  }
  return nullptr;
}

ARegion *properties_region(ScrArea *area)
{
  if (area) {
    for (ARegion &region : area->regionbase) {
      if (region.regiontype == RGN_TYPE_WINDOW) {
        return &region;
      }
    }
  }
  return nullptr;
}

bool tab_set(bContext *C, const int value)
{
  ScrArea *area = properties_area(C);
  wmWindow *win = main_win(C);
  if (area == nullptr || win == nullptr) {
    return false;
  }
  bScreen *screen = WM_window_get_active_screen(win);
  PointerRNA ptr = RNA_pointer_create_discrete(
      &screen->id, RNA_SpaceProperties, static_cast<SpaceLink *>(area->spacedata.first()));
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "context");
  if (prop == nullptr) {
    return false;
  }
  RNA_property_enum_set(&ptr, prop, value);
  RNA_property_update(C, &ptr, prop);
  ED_area_tag_redraw(area);
  return true;
}

void tabs_read(bContext *C)
{
  g_tabs.clear();
  ScrArea *area = properties_area(C);
  wmWindow *win = main_win(C);
  if (area == nullptr || win == nullptr) {
    return;
  }
  bScreen *screen = WM_window_get_active_screen(win);
  PointerRNA ptr = RNA_pointer_create_discrete(
      &screen->id, RNA_SpaceProperties, static_cast<SpaceLink *>(area->spacedata.first()));
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "context");
  if (prop == nullptr) {
    return;
  }
  g_start_tab = RNA_property_enum_get(&ptr, prop);
  const EnumPropertyItem *items = nullptr;
  int items_num = 0;
  bool free_items = false;
  RNA_property_enum_items(C, &ptr, prop, &items, &items_num, &free_items);
  for (int i = 0; i < items_num; i++) {
    if (items[i].identifier && items[i].identifier[0]) {
      g_tabs.push_back({items[i].value, items[i].identifier});
    }
  }
  if (free_items) {
    MEM_delete_void(const_cast<void *>(static_cast<const void *>(items)));
  }
}

int collection_length(PointerRNA &owner, const char *path)
{
  PointerRNA ptr;
  PropertyRNA *prop = nullptr;
  if (!RNA_path_resolve(&owner, path, &ptr, &prop) || prop == nullptr ||
      RNA_property_type(prop) != PROP_COLLECTION)
  {
    return 0;
  }
  return RNA_property_collection_length(&ptr, prop);
}

Signature signature(bContext *C)
{
  Signature s;
  if (wmWindowManager *wm = CTX_wm_manager(C)) {
    if (UndoStack *stack = wm->runtime->undo_stack) {
      s.undo_step = stack->step_active;
      s.undo_steps = BLI_listbase_count(&stack->steps);
    }
  }
  Main *bmain = CTX_data_main(C);
  ID *id;
  FOREACH_MAIN_ID_BEGIN (bmain, id) {
    s.ids++;
  }
  FOREACH_MAIN_ID_END;
  wmWindow *win = main_win(C);
  if (win) {
    Scene *scene = WM_window_get_active_scene(win);
    ViewLayer *view_layer = WM_window_get_active_view_layer(win);
    BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
    /* Keying sets and their paths: their add operators write no undo step. */
    for (KeyingSet &ks : scene->keyingsets) {
      s.keying_sets++;
      s.keying_paths += BLI_listbase_count(&ks.paths);
    }
    if (Object *ob = BKE_view_layer_active_object_get(view_layer)) {
      PointerRNA ptr = RNA_id_pointer_create(&ob->id);
      for (const char *path :
           {"modifiers", "constraints", "material_slots", "vertex_groups", "particle_systems",
            "data.shape_keys.key_blocks", "data.uv_layers", "data.color_attributes",
            "data.attributes", "data.materials", "shader_effects", "grease_pencil_modifiers"})
      {
        s.counts += collection_length(ptr, path);
      }
      PointerRNA bones_ptr;
      PropertyRNA *bones = nullptr;
      if (RNA_path_resolve(&ptr, "pose.bones", &bones_ptr, &bones) && bones) {
        RNA_PROP_BEGIN (&bones_ptr, bone, bones) {
          PointerRNA bone_ptr = bone;
          s.counts += collection_length(bone_ptr, "constraints");
        }
        RNA_PROP_END;
      }
      s.counts += ob->rigidbody_object ? 1 : 0;
      s.counts += ob->rigidbody_constraint ? 1 : 0;
    }
  }
  return s;
}

bool view_shown(UIView *view)
{
  for (UIView *v = view; v != nil; v = v.superview) {
    if (v.hidden || v.alpha < 0.05) {
      return false;
    }
  }
  return view.window != nil;
}

void native_candidates(UIView *view, bool in_host, std::vector<Candidate> &r)
{
  if (view.hidden) {
    return;
  }
  if (!in_host && [NSStringFromClass(view.class) isEqualToString:@"SHPanelHost"]) {
    in_host = true;
  }
  if (in_host && [view isKindOfClass:SKButton.class]) {
    SKButton *button = (SKButton *)view;
    NSString *title = button.title ?: @"";
    const bool adds = [title hasPrefix:@"Add"] || [title hasPrefix:@"New"] ||
                      [button.icon isEqualToString:@"ADD"] ||
                      [button.symbol isEqualToString:@"plus"];
    if (adds && button.enabled && view_shown(button)) {
      Candidate c;
      c.native = true;
      c.button = button;
      c.name = std::string("native \"") + (title.length ? title.UTF8String : "+") + "\"";
      int same = 0;
      for (const Candidate &other : r) {
        same += other.native && other.name == c.name;
      }
      c.key = c.name + "#" + std::to_string(same);
      r.push_back(c);
    }
    return;
  }
  for (UIView *sub in view.subviews) {
    native_candidates(sub, in_host, r);
  }
}

bool operator_adds(const wmOperatorType *ot)
{
  if (ot == nullptr) {
    return false;
  }
  const std::string idname = ot->idname;
  for (const char *part : {"_add", "_new", "_OT_new", "WM_OT_call_menu", "WM_OT_call_panel"}) {
    if (idname.find(part) != std::string::npos) {
      return true;
    }
  }
  return false;
}

void blender_candidates(bContext *C, std::vector<Candidate> &r)
{
  ScrArea *area = properties_area(C);
  ARegion *region = properties_region(area);
  if (region == nullptr || frame_region_native(region)) {
    return; /* A native tab stands over this region. */
  }
  for (ui::Block &block : region->runtime->uiblocks) {
    for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
      if (but->flag & (ui::BUT_DISABLED | ui::UI_HIDDEN)) {
        continue;
      }
      const bool opens = ELEM(
          but->type, ui::ButtonType::Block, ui::ButtonType::Pulldown, ui::ButtonType::Popover);
      const bool menu = but->type == ui::ButtonType::Menu;
      const bool adds = but->type == ui::ButtonType::But && operator_adds(but->optype);
      if (!(opens || menu || adds)) {
        continue;
      }
      rctf rect;
      ui::block_to_window_rctf(region, &block, &rect, &but->rect);
      rcti inside = region->winrct;
      BLI_rcti_pad(&inside, -4, -4);
      const int x = int(BLI_rctf_cent_x(&rect)), y = int(BLI_rctf_cent_y(&rect));
      if (!BLI_rcti_isect_pt(&inside, x, y) || rect.ymin < inside.ymin || rect.ymax > inside.ymax)
      {
        continue; /* Scrolled out of the region. */
      }
      Candidate c;
      c.xy[0] = x;
      c.xy[1] = y;
      /* Where it is in the region's content, whatever the scroll. */
      const float view_y = region->v2d.cur.ymin +
                           float(y - region->winrct.ymin) * BLI_rctf_size_y(&region->v2d.cur) /
                               float(std::max(1, BLI_rcti_size_y(&region->winrct) + 1));
      const char *kind = adds ? "operator" : menu ? "drop-down" : opens ? "popup button" : "";
      c.name = std::string("Blender ") + kind + " \"" +
               (but->drawstr.empty() ? but->str : but->drawstr) + "\"" +
               (but->optype ? std::string(" (") + but->optype->idname + ")" : std::string()) +
               (but->icon ? " icon " + std::to_string(int(but->icon)) : std::string());
      c.key = c.name + "@" + std::to_string(x / 8) + "," + std::to_string(int(view_y / 6.0f));
      if (menu && !g_full && g_menus_tab >= 4 && c.key != g_key) {
        continue; /* A few drop-downs per tab stand for the rest. */
      }
      r.push_back(c);
    }
  }
}

std::vector<Candidate> candidates(bContext *C)
{
  std::vector<Candidate> all;
  if (UIView *container = native_container()) {
    native_candidates(container, false, all);
  }
  blender_candidates(C, all);
  if (g_only.empty()) {
    return all;
  }
  std::vector<Candidate> some;
  for (const Candidate &c : all) {
    if (c.name.find(g_only) != std::string::npos) {
      some.push_back(c);
    }
  }
  return some;
}

/** Popups closed as a finger closes them: a native menu by its own dismissal (a tap outside it
 * lands on the native views, not on Blender), one of Blender's by a tap outside it, on the
 * status bar. What is left after that is closed the hard way before the next press. */
void close_popups(bContext *C)
{
  rcti rects[1];
  bool other_window = false;
  wmWindow *win = main_win(C);
  if (popups_native_count() > 0) {
    [SKPopover dismissCurrentAnimated:NO];
  }
  else if (win && popups_blender_rects(rects, 1, &other_window) > 0) {
    const int xy[2] = {WM_window_native_pixel_x(win) / 2, 8};
    check_tap(win, xy);
  }
}

void tab_begin(bContext *C);
void press_next(bContext *C);

/** A native tab's headerless cards: the first row's inset from the card's top equals the last
 * row's from its bottom (a hidden header once left its whole height above the first row). */
void headerless_walk(UIView *view, bool in_host, int &cards, int &uneven, std::string &worst)
{
  if (view.hidden) {
    return;
  }
  if (!in_host && [NSStringFromClass(view.class) isEqualToString:@"SHPanelHost"]) {
    in_host = true;
  }
  if (in_host && [view isKindOfClass:SKSection.class]) {
    SKSection *section = (SKSection *)view;
    if (section.headerHidden && section.expanded && section.window != nil) {
      [section layoutIfNeeded];
      UIView *first = nil, *last = nil;
      for (UIView *sub in section.subviews) {
        if (![sub isKindOfClass:UIStackView.class]) {
          continue;
        }
        for (UIView *row in ((UIStackView *)sub).arrangedSubviews) {
          if (row.hidden || CGRectIsEmpty(row.frame)) {
            continue;
          }
          first = first ?: row;
          last = row;
        }
      }
      if (first && last) {
        const CGRect top = [first convertRect:first.bounds toView:section];
        const CGRect bottom = [last convertRect:last.bounds toView:section];
        const CGFloat above = CGRectGetMinY(top);
        const CGFloat below = section.bounds.size.height - CGRectGetMaxY(bottom);
        cards++;
        if (fabs(above - below) > 1.0) {
          uneven++;
          char buf[160];
          snprintf(buf, sizeof(buf), " \"%s\" %.0f pt above, %.0f pt below;",
                   section.identifier.UTF8String ?: "", above, below);
          worst += buf;
        }
      }
    }
  }
  for (UIView *sub in view.subviews) {
    headerless_walk(sub, in_host, cards, uneven, worst);
  }
}

void headerless_measure()
{
  UIView *container = native_container();
  if (container == nil || g_tab >= g_tabs.size()) {
    return;
  }
  int cards = 0, uneven = 0;
  std::string worst;
  headerless_walk(container, false, cards, uneven, worst);
  if (cards > 0) {
    fprintf(g_out, "%s %s: %d headerless cards, the padding above the first row equals the "
                   "padding below the last in %d%s\n",
            uneven ? "[FAIL]" : "[ok]  ", g_tabs[g_tab].second.c_str(), cards, cards - uneven,
            worst.c_str());
    g_fail += uneven ? 1 : 0;
  }
}
void tab_open(bContext *C);

void panels_open(ListBaseT<Panel> &panels)
{
  for (Panel &panel : panels) {
    if (panel.flag & PNL_CLOSED) {
      panel.flag &= ~PNL_CLOSED;
      g_panels_opened.insert(&panel);
    }
    for (LayoutPanelState &state : panel.layout_panel_states) {
      if (!(state.flag & LAYOUT_PANEL_STATE_FLAG_OPEN)) {
        state.flag |= LAYOUT_PANEL_STATE_FLAG_OPEN;
        g_states_opened.insert(&state);
      }
    }
    panels_open(panel.children);
  }
}

void panels_close(ListBaseT<Panel> &panels)
{
  for (Panel &panel : panels) {
    if (g_panels_opened.count(&panel)) {
      panel.flag |= PNL_CLOSED;
    }
    for (LayoutPanelState &state : panel.layout_panel_states) {
      if (g_states_opened.count(&state)) {
        state.flag &= ~LAYOUT_PANEL_STATE_FLAG_OPEN;
      }
    }
    panels_close(panel.children);
  }
}

void sections_open(UIView *view, bool in_host)
{
  if (view.hidden) {
    return;
  }
  if (!in_host && [NSStringFromClass(view.class) isEqualToString:@"SHPanelHost"]) {
    in_host = true;
  }
  if (in_host && [view isKindOfClass:SKSection.class]) {
    SKSection *section = (SKSection *)view;
    if (!section.expanded) {
      [section setExpanded:YES animated:NO];
      [g_sections_opened addObject:section];
    }
  }
  for (UIView *sub in view.subviews) {
    sections_open(sub, in_host);
  }
}

/** The tab's collapsed panels open, so their buttons can be pressed. */
void tab_open(bContext *C)
{
  if (g_sections_opened == nil) {
    g_sections_opened = [NSHashTable weakObjectsHashTable];
  }
  if (!g_deep) {
    return;
  }
  ScrArea *area = properties_area(C);
  ARegion *region = properties_region(area);
  if (region == nullptr) {
    return;
  }
  g_scroll = region->v2d.cur.ymax;
  g_scroll_saved = true;
  if (frame_region_native(region)) {
    if (UIView *container = native_container()) {
      sections_open(container, false);
    }
  }
  else {
    panels_open(region->panels);
    /* Laid out again with the panels open (the buttons are found from that layout). */
    ED_region_tag_refresh_ui(region);
    ED_area_tag_redraw(area);
  }
  const int opened = int(g_panels_opened.size() + g_states_opened.size() +
                         g_sections_opened.count);
  g_opened_total += opened;
  if (opened) {
    fprintf(g_out, "[info] %s: %d collapsed panels opened for the check\n",
            g_tabs[g_tab].second.c_str(), opened);
  }
}

/** The tab as it was: its panels collapsed again, scrolled where it was. */
void tab_close(bContext *C)
{
  for (SKSection *section in g_sections_opened.allObjects) {
    [section setExpanded:NO animated:NO];
  }
  [g_sections_opened removeAllObjects];
  ScrArea *area = properties_area(C);
  if (ARegion *region = properties_region(area)) {
    panels_close(region->panels);
    if (g_scroll_saved) {
      const float dy = g_scroll - region->v2d.cur.ymax;
      region->v2d.cur.ymax += dy;
      region->v2d.cur.ymin += dy;
    }
    ED_area_tag_redraw(area);
  }
  g_panels_opened.clear();
  g_states_opened.clear();
  g_scroll_saved = false;
}

/** A tab Blender draws, a page further down. False at its end (or on a native tab, where every
 * button is reached without scrolling). */
bool scroll_more(bContext *C)
{
  ScrArea *area = properties_area(C);
  ARegion *region = properties_region(area);
  if (!g_deep || region == nullptr || frame_region_native(region) || g_pages >= 40) {
    return false;
  }
  View2D &v2d = region->v2d;
  if (v2d.cur.ymin <= v2d.tot.ymin + 2.0f) {
    return false;
  }
  const float dy = std::min(0.8f * BLI_rctf_size_y(&v2d.cur), v2d.cur.ymin - v2d.tot.ymin);
  v2d.cur.ymin -= dy;
  v2d.cur.ymax -= dy;
  g_pages++;
  ED_area_tag_redraw(area);
  return true;
}


/* -------------------------------------------------------------------- */
/* Finger drags that start on one control and end over another: the same with and without the
 * move-enters-a-button rule (#finger_move_enters_button). Run once, on the first tab Blender
 * draws that has two number fields and two panels on screen. */

struct DragOutcome {
  double a = 0.0, b = 0.0;
  std::vector<int> order;
  float scroll = 0.0f;
  bool operator==(const DragOutcome &o) const
  {
    return a == o.a && b == o.b && order == o.order && scroll == o.scroll;
  }
};

struct DragSpots {
  bool numbers = false, panels = false;
  int a[2] = {0, 0}, b[2] = {0, 0};   /* Two number fields. */
  int p[2] = {0, 0}, q[2] = {0, 0};   /* Two panel headers. */
};

bool g_drag_done = false;

void drag_read(bContext *C, DragSpots &spots, DragOutcome &out)
{
  ARegion *region = properties_region(properties_area(C));
  if (region == nullptr) {
    return;
  }
  rcti inside = region->winrct;
  BLI_rcti_pad(&inside, -6, -6);
  int numbers = 0, panels = 0;
  for (ui::Block &block : region->runtime->uiblocks) {
    if (block.panel && block.panel->type && block.panel->type->parent == nullptr && panels < 2) {
      float x = BLI_rctf_cent_x(&block.rect), y = block.rect.ymax + 0.5f * PNL_HEADER;
      ui::block_to_window_fl(region, &block, &x, &y);
      if (BLI_rcti_isect_pt(&inside, int(x), int(y))) {
        int *at = panels == 0 ? spots.p : spots.q;
        at[0] = int(x);
        at[1] = int(y);
        panels++;
      }
    }
    for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
      if (but->type != ui::ButtonType::Num || (but->flag & (ui::BUT_DISABLED | ui::UI_HIDDEN)) ||
          numbers >= 2)
      {
        continue;
      }
      rctf rect;
      ui::block_to_window_rctf(region, &block, &rect, &but->rect);
      const int x = int(BLI_rctf_cent_x(&rect)), y = int(BLI_rctf_cent_y(&rect));
      if (!BLI_rcti_isect_pt(&inside, x, y)) {
        continue;
      }
      int *at = numbers == 0 ? spots.a : spots.b;
      at[0] = x;
      at[1] = y;
      (numbers == 0 ? out.a : out.b) = ui::button_value_get(but.get());
      numbers++;
    }
  }
  spots.numbers = numbers == 2;
  spots.panels = panels == 2;
  for (Panel &panel : region->panels) {
    out.order.push_back(panel.sortorder);
  }
  out.scroll = region->v2d.cur.ymax;
}

/** A finger drag from `from` to `to`: the move and press a pan begins with, moves, a release. */
void drag_events(bContext *C, const int from[2], const int to[2], const int press_flags)
{
  wmWindow *win = main_win(C);
  check_event(win, MOUSEMOVE, KM_NOTHING, from, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
  check_event(win, LEFTMOUSE, KM_PRESS, from, WM_IOS_TOUCH_FINGER | press_flags);
  for (int i = 1; i <= 6; i++) {
    const int xy[2] = {from[0] + (to[0] - from[0]) * i / 6, from[1] + (to[1] - from[1]) * i / 6};
    check_event(win, MOUSEMOVE, KM_NOTHING, xy, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
  }
  check_event(win, LEFTMOUSE, KM_RELEASE, to, WM_IOS_TOUCH_FINGER);
}

void drag_restore(bContext *C, const Signature &before, const DragOutcome &start)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  for (int i = 0; i < 3; i++) {
    UndoStack *stack = wm->runtime->undo_stack;
    if (stack == nullptr || stack->step_active == before.undo_step) {
      break;
    }
    ED_undo_pop(C);
  }
  ScrArea *area = properties_area(C);
  if (ARegion *region = properties_region(area)) {
    size_t i = 0;
    for (Panel &panel : region->panels) {
      if (i < start.order.size()) {
        panel.sortorder = start.order[i++];
      }
    }
    const float dy = start.scroll - region->v2d.cur.ymax;
    region->v2d.cur.ymax += dy;
    region->v2d.cur.ymin += dy;
    ED_area_tag_redraw(area);
  }
}

/** Runs the drag `kind` (0 number fields, 1 panel headers) with the rule off, then on; `then`
 * gets the two outcomes. */
void drag_pair(const int kind, const bool rule_off, DragOutcome first,
               std::function<void(bContext *, DragOutcome, DragOutcome)> then)
{
  after(0.6, [kind, rule_off, first, then](bContext *C) {
    DragSpots spots;
    DragOutcome start;
    drag_read(C, spots, start);
    const Signature before = signature(C);
    finger_enter_dev_off(rule_off);
    if (kind == 0) {
      /* Sideways on the first number field, ending over the second. */
      const int to[2] = {spots.b[0] + 90, spots.b[1]};
      const int from[2] = {spots.a[0] - 30, spots.a[1]};
      drag_events(C, from, to, WM_IOS_TOUCH_DRAG);
    }
    else {
      /* Held, then down from the first panel's header past the second's. */
      const int to[2] = {spots.q[0], spots.q[1] - int(1.5f * PNL_HEADER)};
      drag_events(C, spots.p, to, WM_IOS_TOUCH_DRAG | WM_IOS_TOUCH_HELD | WM_IOS_TOUCH_VERTICAL);
    }
    after(0.8, [kind, rule_off, first, then, before, start](bContext *C2) {
      finger_enter_dev_off(false);
      DragSpots spots2;
      DragOutcome end;
      drag_read(C2, spots2, end);
      drag_restore(C2, before, start);
      if (rule_off) {
        drag_pair(kind, false, end, then);
      }
      else {
        then(C2, first, end);
      }
    });
  });
}

/** True when the drag test started here (it calls #press_next when done). */
bool drag_test_begin(bContext *C)
{
  if (g_drag_done || !g_only.empty()) {
    return false;
  }
  DragSpots spots;
  DragOutcome start;
  drag_read(C, spots, start);
  if (!spots.numbers || !spots.panels) {
    return false;
  }
  g_drag_done = true;
  const std::string tab = g_tabs[g_tab].second;
  drag_pair(0, true, DragOutcome(), [tab, start](bContext *, DragOutcome off, DragOutcome on) {
    const bool same = off == on;
    fprintf(g_out,
            "%s %s: a finger drag from one number field over another does the same with and "
            "without the rule (first field %g to %g, second %g to %g; without: %g, %g)\n",
            same ? "[ok]  " : "[FAIL]", tab.c_str(), start.a, on.a, start.b, on.b, off.a, off.b);
    g_fail += same ? 0 : 1;
    fprintf(g_out, "[info] %s: that drag %s the first field's value\n", tab.c_str(),
            on.a != start.a ? "changed" : "did not change");
    drag_pair(1, true, DragOutcome(), [tab, start](bContext *, DragOutcome off2, DragOutcome on2) {
      const bool same2 = off2 == on2;
      fprintf(g_out,
              "%s %s: a held finger drag from one panel's header past the next does the same with "
              "and without the rule (panels %s, scrolled %s)\n",
              same2 ? "[ok]  " : "[FAIL]", tab.c_str(),
              on2.order != start.order ? "reordered" : "not reordered",
              on2.scroll != start.scroll ? "yes" : "no");
      g_fail += same2 ? 0 : 1;
      fflush(g_out);
      after(0.8, [](bContext *C3) {
        tab_open(C3);
        after(g_deep ? 2.5 : 1.0, [](bContext *C4) { press_next(C4); });
      });
    });
  });
  UNUSED_VARS(C);
  return true;
}

void finish(bContext *C)
{
  popups_close_blender(C);
  tab_close(C);
  tab_set(C, g_start_tab);
  if (!g_start_dock) {
    frame_dock_part_set(SPACE_PROPERTIES, false);
  }
  fprintf(g_out, "%s %d buttons pressed, %d failures (%d collapsed panels opened and closed "
                 "again, %d pages scrolled%s)\n",
          g_fail ? "[FAIL]" : "[ok]  ", g_pressed, g_fail, g_opened_total, g_pages,
          g_full ? ", every drop-down" : g_deep ? ", four drop-downs a tab" :
                                                  ", on-screen buttons only");
  fprintf(g_out, "[dock] %s\n[dock] done %s\n", g_fail ? "FAIL" : "PASS", g_tag.c_str());
  fclose(g_out);
  g_out = nullptr;
}

void verdict(bContext *C)
{
  rcti rects[4];
  bool other_window = false;
  const int blender_popups = popups_blender_rects(rects, 4, &other_window);
  const int native_menus = popups_native_count();
  const Signature now = signature(C);
  const bool stepped = now.undo_step != g_before.undo_step || now.undo_steps != g_before.undo_steps;
  const bool keyed = now.keying_sets != g_before.keying_sets ||
                     now.keying_paths != g_before.keying_paths;
  const bool added = stepped || keyed || now.ids != g_before.ids ||
                     now.counts != g_before.counts;
  const bool ok = blender_popups > 0 || native_menus > 0 || other_window || added;
  std::string what;
  if (native_menus > 0) {
    what += " a native menu opened;";
  }
  if (blender_popups > 0) {
    what += " a Blender popup opened (" + std::to_string(rects[0].xmin) + ".." +
            std::to_string(rects[0].xmax) + " x " + std::to_string(rects[0].ymin) + ".." +
            std::to_string(rects[0].ymax) + ");";
  }
  if (other_window) {
    what += " a window opened;";
  }
  if (added) {
    what += " something was added (undo step " + std::string(stepped ? "new" : "same") +
            ", data-blocks " + std::to_string(g_before.ids) + " to " + std::to_string(now.ids) +
            ", counts " + std::to_string(g_before.counts) + " to " + std::to_string(now.counts) +
            ");";
  }
  if (!ok && !g_second) {
    /* Once more: tells a press that was swallowed from a button that does nothing. */
    g_second = true;
    fprintf(g_out, "[info] %s: %s: nothing on the first press, pressing again\n",
            g_tabs[g_tab].second.c_str(), g_name.c_str());
    after(0.8, [](bContext *C2) { press_next(C2); });
    return;
  }
  if (!ok) {
    what = " nothing opened and nothing was added";
    g_fail++;
  }
  else if (g_second) {
    /* A finger's first tap must do it: the second press working is still a failure. */
    what += " only on the second press";
    g_fail++;
  }
  const bool second = g_second;
  g_second = false;
  fprintf(g_out, "%s %s: %s:%s\n", ok && !second ? "[ok]  " : "[FAIL]", g_tabs[g_tab].second.c_str(),
          g_name.c_str(), what.c_str());
  fflush(g_out);
  const bool modifier = g_name.find("Add Modifier") != std::string::npos;
  if ((!ok && g_shots < 6) || modifier) {
    const std::string path = documents_dir() + "/run/dock_" +
                             (modifier ? std::string("add_modifier") :
                                         "fail_" + std::to_string(g_shots++)) +
                             ".png";
    write_screenshot_png(path.c_str());
  }
  if (modifier && native_menus > 0 && !g_modifier_done) {
    /* Once: a modifier added through the native menu (Generate, then Array). */
    g_modifier_done = true;
    const bool first = popups_dev_pick("Generate");
    fprintf(g_out, "%s MODIFIER: the menu has \"Generate\"\n", first ? "[ok]  " : "[FAIL]");
    g_fail += first ? 0 : 1;
    after(1.5, [](bContext *C2) {
      const bool second = popups_dev_pick("Array");
      fprintf(g_out, "%s MODIFIER: its submenu shows natively and has \"Array\"\n",
              second ? "[ok]  " : "[FAIL]");
      g_fail += second ? 0 : 1;
      after(1.5, [](bContext *C3) {
        const Signature now2 = signature(C3);
        const bool one = now2.counts == g_before.counts + 1;
        fprintf(g_out, "%s MODIFIER: picking Array added a modifier (counts %d to %d)\n",
                one ? "[ok]  " : "[FAIL]", g_before.counts, now2.counts);
        g_fail += one ? 0 : 1;
        after(0.8, [](bContext *C4) {
          write_screenshot_png((documents_dir() + "/run/dock_modifier_added.png").c_str());
          close_popups(C4);
          wmWindowManager *wm = CTX_wm_manager(C4);
          for (int i = 0; i < 3; i++) {
            UndoStack *stack = wm->runtime->undo_stack;
            if (stack == nullptr || stack->step_active == g_before.undo_step) {
              break;
            }
            ED_undo_pop(C4);
          }
          g_done.insert(g_key);
          after(0.9, [](bContext *C5) { press_next(C5); });
        });
      });
    });
    return;
  }
  close_popups(C);
  if (keyed) {
    /* No undo step to take these back with: Blender's own remove operators. */
    wmWindow *before_win = CTX_wm_window(C);
    CTX_wm_window_set(C, main_win(C));
    for (int i = 0; i < 4; i++) {
      const Signature s = signature(C);
      const char *remove = s.keying_sets > g_before.keying_sets ? "ANIM_OT_keying_set_remove" :
                           s.keying_paths > g_before.keying_paths ?
                                                                    "ANIM_OT_keying_set_path_remove" :
                                                                    nullptr;
      if (remove == nullptr) {
        break;
      }
      WM_operator_name_call(C, remove, wm::OpCallContext::ExecDefault, nullptr, nullptr);
    }
    CTX_wm_window_set(C, before_win);
  }
  if (added) {
    /* What was added goes again. */
    wmWindowManager *wm = CTX_wm_manager(C);
    for (int i = 0; i < 3; i++) {
      UndoStack *stack = wm->runtime->undo_stack;
      if (stack == nullptr || stack->step_active == g_before.undo_step) {
        break;
      }
      ED_undo_pop(C);
    }
  }
  g_done.insert(g_key);
  after(0.9, [](bContext *C2) { press_next(C2); });
}

void press_next(bContext *C)
{
  /* Found again each time: an undo or a redraw makes new buttons. */
  rcti rects[1];
  bool other_window = false;
  if (popups_blender_rects(rects, 1, &other_window) > 0 || popups_native_count() > 0) {
    fprintf(g_out, "[info] %s: a popup was still open after closing it as a finger does; closed\n",
            g_tabs[g_tab].second.c_str());
    popups_close_blender(C);
    after(0.6, [](bContext *C2) { press_next(C2); });
    return;
  }
  std::vector<Candidate> all = candidates(C);
  const Candidate *next = nullptr;
  for (const Candidate &candidate : all) {
    if (g_done.count(candidate.key) == 0 && (!g_second || candidate.key == g_key)) {
      next = &candidate;
      break;
    }
  }
  if (next == nullptr && g_second) {
    /* The button went away before its second press. */
    fprintf(g_out, "[FAIL] %s: %s: nothing on the first press, and it is gone\n",
            g_tabs[g_tab].second.c_str(), g_name.c_str());
    g_fail++;
    g_second = false;
    g_done.insert(g_key);
    after(0.3, [](bContext *C2) { press_next(C2); });
    return;
  }
  if (next == nullptr) {
    if (scroll_more(C)) {
      after(0.8, [](bContext *C2) { press_next(C2); });
      return;
    }
    if (g_tab_pressed == 0) {
      fprintf(g_out, "[info] %s: no button of this kind\n", g_tabs[g_tab].second.c_str());
    }
    tab_close(C);
    g_tab++;
    tab_begin(C);
    return;
  }
  const Candidate &c = *next;
  g_name = c.name;
  g_key = c.key;
  g_native = c.native;
  if (!g_second) {
    g_before = signature(C);
    g_pressed++;
    g_tab_pressed++;
    if (c.name.rfind("Blender drop-down", 0) == 0) {
      g_menus_tab++;
    }
  }
  if (g_deep) {
    /* So a run that stops says where. */
    fprintf(g_out, "[info] %s: pressing %s\n", g_tabs[g_tab].second.c_str(), c.name.c_str());
    fflush(g_out);
  }
  if (c.native) {
    popups_anchor_next(c.button);
    [c.button sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
  else {
    check_tap(main_win(C), c.xy);
  }
  after(1.3, [](bContext *C2) { verdict(C2); });
}

void tab_begin(bContext *C)
{
  if (g_tab >= g_tabs.size() || properties_area(C) == nullptr) {
    finish(C);
    return;
  }
  popups_close_blender(C);
  tab_set(C, g_tabs[g_tab].first);
  g_done.clear();
  g_key.clear();
  g_menus_tab = 0;
  g_tab_pressed = 0;
  after(1.2, [](bContext *C2) {
    if (g_only.empty()) {
      headerless_measure();
    }
    /* The drag comparison runs on the tab as the user has it, before panels are opened. */
    if (g_tab < g_tabs.size() && drag_test_begin(C2)) {
      return;
    }
    tab_open(C2);
    after(g_deep ? 2.5 : 1.0, [](bContext *C3) { press_next(C3); });
  });
}

/** The number fields a native Properties tab shows, top to bottom as built. */
void number_fields(UIView *view, bool in_host, NSMutableArray<SKNumberField *> *r)
{
  if (view.hidden) {
    return;
  }
  if (!in_host && [NSStringFromClass(view.class) isEqualToString:@"SHPanelHost"]) {
    in_host = true;
  }
  if (in_host && [view isKindOfClass:SKNumberField.class]) {
    if (view_shown(view) && ((SKNumberField *)view).enabled) {
      [r addObject:(SKNumberField *)view];
    }
    return;
  }
  for (UIView *sub in view.subviews) {
    number_fields(sub, in_host, r);
  }
}

/**
 * Development: `Documents/touch_field_drag_request` holding "<tag>|<index>|<points>" drags the
 * number field `index` of the dock's Modifiers tab by `points`, through the field's own drag
 * route (what a finger's drag runs). The answer, `Documents/run/touch_field_drag.txt`: how many
 * fields the tab shows, the field's label, whether it is drawn inactive, its value before and
 * after. The caller (a script) compares the evaluated mesh and undoes.
 */
void field_drag_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_field_drag_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:[NSString
                                                           stringWithUTF8String:request.c_str()]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  unlink(request.c_str());
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  const std::string tag = parts.count ? parts[0].UTF8String : "";
  const int index = parts.count > 1 ? parts[1].intValue : 0;
  const double points = parts.count > 2 ? parts[2].doubleValue : 40.0;
  frame_dock_part_set(SPACE_PROPERTIES, true);
  after(1.0, [](bContext *C2) {
    ScrArea *area = properties_area(C2);
    wmWindow *win = main_win(C2);
    if (area && win) {
      bScreen *screen = WM_window_get_active_screen(win);
      PointerRNA ptr = RNA_pointer_create_discrete(
          &screen->id, RNA_SpaceProperties, static_cast<SpaceLink *>(area->spacedata.first()));
      RNA_enum_set_identifier(C2, &ptr, "context", "MODIFIER");
      if (PropertyRNA *prop = RNA_struct_find_property(&ptr, "context")) {
        RNA_property_update(C2, &ptr, prop);
      }
      ED_area_tag_redraw(area);
    }
  });
  after(2.4, [tag, index, points](bContext *) {
    FILE *out = fopen((documents_dir() + "/run/touch_field_drag.txt").c_str(), "a");
    if (out == nullptr) {
      return;
    }
    NSMutableArray<SKNumberField *> *fields = [NSMutableArray array];
    if (UIView *container = native_container()) {
      number_fields(container, false, fields);
    }
    if (index < 0 || index >= int(fields.count)) {
      fprintf(out, "[drag] %s: field %d of %d: none\n[drag] done %s\n", tag.c_str(), index,
              int(fields.count), tag.c_str());
      fclose(out);
      return;
    }
    SKNumberField *field = fields[NSUInteger(index)];
    bool inactive = false;
    for (UIView *v = field; v != nil; v = v.superview) {
      inactive = inactive || v.alpha < 0.6;
    }
    const double before = field.value;
    const CGFloat x = CGRectGetMidX(field.bounds);
    [field sk_dragBeginAtX:x];
    for (int i = 1; i <= 4; i++) {
      [field sk_dragMoveToX:x + CGFloat(points) * i / 4.0 modifiers:0];
    }
    [field sk_dragEndCancelled:NO];
    const std::string label = (field.label ?: field.accessibilityLabel ?: @"").UTF8String;
    after(0.6, [out, tag, index, before, label, inactive, count = int(fields.count),
                field](bContext *) {
      fprintf(out, "[drag] %s: field %d of %d \"%s\"%s: %g -> %g\n[drag] done %s\n", tag.c_str(),
              index, count, label.c_str(), inactive ? " (drawn inactive)" : "", before,
              field.value, tag.c_str());
      fclose(out);
    });
  });
  UNUSED_VARS(C);
}

static void find_views(UIView *view, Class cls, NSMutableArray<UIView *> *r)
{
  if (view.hidden) {
    return;
  }
  if ([view isKindOfClass:cls]) {
    [r addObject:view];
  }
  for (UIView *sub in view.subviews) {
    find_views(sub, cls, r);
  }
}

/**
 * Development: `Documents/touch_curve_request` holding "<tag>|<step>" works the dock's first curve
 * widget (Bevel's Custom profile) the way a finger does, through the canvas's and the toolbar's
 * own events: "insert" adds a point at (0.5, 0.5) and moves it to (0.62, 0.7) (one gesture
 * each), "steps" picks the Steps preset and taps Apply Preset, "read" only reports. The answer,
 * `Documents/run/touch_curve.txt`: how many curve widgets show and the model's point count
 * before and after. The caller (a script) compares Blender's profile and the evaluated mesh.
 */
void curve_check_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_curve_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:[NSString
                                                           stringWithUTF8String:request.c_str()]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  unlink(request.c_str());
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  const std::string tag = parts.count ? parts[0].UTF8String : "";
  const std::string step = parts.count > 1 ? parts[1].UTF8String : "read";
  if (step == "mixed") {
    /* The test's point at (0.3, 0.25) of the active object's Bevel profile given two different
     * handle types, Free then Vector (Blender's own setter gives both handles one type: a point
     * like this only comes from data). */
    std::string answer = "no Bevel profile";
    /* The main window's active object (the tick's context has no view layer). */
    wmWindow *win = main_win(C);
    ViewLayer *view_layer = win ? WM_window_get_active_view_layer(win) : nullptr;
    Object *ob = nullptr;
    if (view_layer && view_layer->basact) {
      ob = view_layer->basact->object;
    }
    ModifierData *md = ob ? static_cast<ModifierData *>(ob->modifiers.first()) : nullptr;
    if (md && md->type == eModifierType_Bevel) {
      CurveProfile *profile = reinterpret_cast<BevelModifierData *>(md)->custom_profile;
      answer = "no point at (0.3, 0.25)";
      for (int i = 0; profile && i < profile->path_len; i++) {
        CurveProfilePoint &pt = profile->path[i];
        if (fabsf(pt.x - 0.3f) < 1e-4f && fabsf(pt.y - 0.25f) < 1e-4f) {
          pt.h1 = HD_FREE;
          pt.h2 = HD_VECT;
          BKE_curveprofile_update(profile, PROF_UPDATE_NONE);
          DEG_id_tag_update(&ob->id, ID_RECALC_GEOMETRY);
          WM_main_add_notifier(NC_OBJECT | ND_MODIFIER, ob);
          answer = "set";
        }
      }
    }
    if (FILE *out = fopen((documents_dir() + "/run/touch_curve.txt").c_str(), "a")) {
      fprintf(out, "[curve] %s %s: %s\n[curve] done %s\n", tag.c_str(), step.c_str(),
              answer.c_str(), tag.c_str());
      fclose(out);
    }
    return;
  }
  frame_dock_part_set(SPACE_PROPERTIES, true);
  after(1.0, [](bContext *C2) {
    ScrArea *area = properties_area(C2);
    wmWindow *win = main_win(C2);
    if (area && win) {
      bScreen *screen = WM_window_get_active_screen(win);
      PointerRNA ptr = RNA_pointer_create_discrete(
          &screen->id, RNA_SpaceProperties, static_cast<SpaceLink *>(area->spacedata.first()));
      RNA_enum_set_identifier(C2, &ptr, "context", "MODIFIER");
      if (PropertyRNA *prop = RNA_struct_find_property(&ptr, "context")) {
        RNA_property_update(C2, &ptr, prop);
      }
      ED_area_tag_redraw(area);
    }
  });
  after(2.4, [tag, step](bContext *) {
    FILE *out = fopen((documents_dir() + "/run/touch_curve.txt").c_str(), "a");
    if (out == nullptr) {
      return;
    }
    NSMutableArray<UIView *> *curves = [NSMutableArray array];
    if (UIView *container = native_container()) {
      find_views(container, SKCurveView.class, curves);
    }
    if (curves.count == 0) {
      fprintf(out, "[curve] %s %s: no curve widget\n[curve] done %s\n", tag.c_str(),
              step.c_str(), tag.c_str());
      fclose(out);
      return;
    }
    SKCurveView *view = (SKCurveView *)curves[0];
    SKCurveModel *model = view.model;
    const int before = int(model.points.count);
    auto gesture = [view]() {
      [view sendActionsForControlEvents:UIControlEventEditingDidBegin];
      [view sendActionsForControlEvents:UIControlEventValueChanged];
      [view sendActionsForControlEvents:UIControlEventEditingDidEnd];
    };
    if (step == "insert") {
      const NSInteger i = [model insertPointAt:CGPointMake(0.5, 0.5)];
      gesture();
      [model movePointAtIndex:i to:CGPointMake(0.62, 0.7)];
      gesture();
    }
    else if (step == "steps") {
      model.preset = SKCurveProfilePresetSteps;
      NSMutableArray<UIView *> *buttons = [NSMutableArray array];
      find_views(view.superview, SKButton.class, buttons);
      for (UIView *b in buttons) {
        if ([b.accessibilityLabel isEqualToString:@"Apply Preset"]) {
          [(SKButton *)b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
          break;
        }
      }
    }
    after(1.2, [out, tag, step, before, model, count = int(curves.count)](bContext *) {
      fprintf(out, "[curve] %s %s: %d curve widgets; the model's points %d -> %d\n[curve] done %s\n",
              tag.c_str(), step.c_str(), count, before, int(model.points.count), tag.c_str());
      fclose(out);
    });
  });
}

/**
 * Development: `Documents/touch_modifier_request` holding "<tag>|<step>" works the dock's first
 * modifier card the way a finger does: "subdivide" taps its Subdivide button (Multires), "apply"
 * picks Apply in its header's menu, "rows" lists the card's rows (label, sub-panel, active or
 * not: `[modrow]` lines). The answer, `Documents/run/touch_modifier.txt`: what was found and
 * pressed. The caller (a script) checks the object. A fourth field "quiet" runs the step on the
 * dock as it is (nothing opened, set or redrawn first).
 */
void modifier_check_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_modifier_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:[NSString
                                                           stringWithUTF8String:request.c_str()]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  unlink(request.c_str());
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  const std::string tag = parts.count ? parts[0].UTF8String : "";
  const std::string step = parts.count > 1 ? parts[1].UTF8String : "";
  /* The Properties tab: Modifiers unless the request names another ("CONSTRAINT"). */
  const std::string tab = parts.count > 2 ? parts[2].UTF8String : "MODIFIER";
  /* "<tag>|<step>|<tab>|quiet": the step alone, on the dock as it is: its part is not opened,
   * its tab not set and its area not asked to draw again, so a check sees whether the dock
   * followed something by itself (a category picked, the main editor's mode changed). */
  const bool quiet = parts.count > 3 && [parts[3] isEqualToString:@"quiet"];
  if (!quiet) {
    frame_dock_part_set(SPACE_PROPERTIES, true);
  }
  after(quiet ? 0.0 : 1.0, [tab, quiet](bContext *C2) {
    if (quiet) {
      return;
    }
    ScrArea *area = properties_area(C2);
    wmWindow *win = main_win(C2);
    if (area && win) {
      bScreen *screen = WM_window_get_active_screen(win);
      PointerRNA ptr = RNA_pointer_create_discrete(
          &screen->id, RNA_SpaceProperties, static_cast<SpaceLink *>(area->spacedata.first()));
      RNA_enum_set_identifier(C2, &ptr, "context", tab.c_str());
      if (PropertyRNA *prop = RNA_struct_find_property(&ptr, "context")) {
        RNA_property_update(C2, &ptr, prop);
      }
      ED_area_tag_redraw(area);
    }
  });
  after(quiet ? 1.2 : 2.4, [tag, step](bContext *C_steps) {
    FILE *out = fopen((documents_dir() + "/run/touch_modifier.txt").c_str(), "a");
    if (out == nullptr) {
      return;
    }
    UIView *container = native_container();
    std::string done = "nothing found";
    if (step.rfind("names:", 0) == 0) {
      /* The names the picker of the first card's row labelled so offers (or the picker field of
       * that name: a row without a label), as a tap opens it: "[modname] <name>" each; then the
       * picker is closed, or with "names:<label>~<name>" that name is picked as a tap does. */
      const std::string spec = step.substr(6);
      const size_t tilde = spec.find('~');
      const std::string label = spec.substr(0, tilde);
      const std::string pick = tilde == std::string::npos ? std::string() : spec.substr(tilde + 1);
      NSMutableArray<UIView *> *rows = [NSMutableArray array];
      if (container) {
        find_views(container, SKPropertyRow.class, rows);
      }
      bool opened = false;
      if (container) {
        NSMutableArray<UIView *> *fields = [NSMutableArray array];
        find_views(container, SKSearchField.class, fields);
        for (UIView *f in fields) {
          if ([f.accessibilityLabel isEqualToString:@(label.c_str())]) {
            [(SKSearchField *)f sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            opened = true;
            break;
          }
        }
      }
      for (UIView *v in opened ? @[] : rows) {
        SKPropertyRow *pr = (SKPropertyRow *)v;
        if (![pr.label isEqualToString:[NSString stringWithUTF8String:label.c_str()]]) {
          continue;
        }
        NSMutableArray<UIView *> *fields = [NSMutableArray array];
        find_views(pr.control, SKSearchField.class, fields);
        if (fields.count) {
          [(SKSearchField *)fields[0] sendActionsForControlEvents:
                                          UIControlEventPrimaryActionTriggered];
          opened = true;
        }
        break;
      }
      after(1.0, [out, tag, step, opened, pick](bContext *) {
        int count = 0;
        SKSearchList *picked_list = nil;
        SKSearchItem *picked_item = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
          if (![scene isKindOfClass:UIWindowScene.class]) {
            continue;
          }
          for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSMutableArray<UIView *> *lists = [NSMutableArray array];
            find_views(window, SKSearchList.class, lists);
            for (UIView *l in lists) {
              for (SKSearchItem *item in ((SKSearchList *)l).items) {
                fprintf(out, "[modname] %s\n", item.name.UTF8String ?: "");
                count++;
                if (!pick.empty() && [item.name isEqualToString:@(pick.c_str())]) {
                  picked_list = (SKSearchList *)l;
                  picked_item = item;
                }
              }
            }
          }
        }
        if (picked_list && picked_list.onPick) {
          picked_list.onPick(picked_item);
        }
        [SKPopover dismissCurrentAnimated:NO];
        fprintf(out, "[modifier] %s %s: %s%s, %d names\n", tag.c_str(), step.c_str(),
                opened ? "opened the picker" : "no picker with that label",
                picked_item ? ", picked" : "", count);
        fclose(out);
        /* "done" one pass of the edit queue later: the pick's own edit is queued, and a check
         * reading Blender's values on "done" read them before it ran (the view layer picker
         * seemed not to switch, on an app busy after its deploy). */
        after(0.0, [tag](bContext *) {
          if (FILE *done_out = fopen((documents_dir() + "/run/touch_modifier.txt").c_str(), "a")) {
            fprintf(done_out, "[modifier] done %s\n", tag.c_str());
            fclose(done_out);
          }
        });
      });
      return;
    }
    if (step == "lists" || step.rfind("list~", 0) == 0) {
      /* The lists on the tab (`template_list`, native), as a finger uses them. "lists": each
       * shown list, "[modlist] <list>\t<active item>\t<item>, <item>..." (an item with a toggle
       * on: "<name>[<toggle indices>]", its detail "(<detail>)", dimmed "~").
       * "list~<list>~<action>~<item>[~<arg>]": activate,
       * toggle (arg: the toggle's index), rename (arg: the new name), or button (item: the
       * button's name beside the list: Add, Remove, More, Move Up, Move Down). */
      NSMutableArray<UIView *> *lists = [NSMutableArray array];
      if (container) {
        find_views(container, SKListView.class, lists);
      }
      NSArray<NSString *> *args = [[NSString stringWithUTF8String:step.c_str()]
          componentsSeparatedByString:@"~"];
      int count = 0;
      for (UIView *v in lists) {
        SKListView *list = (SKListView *)v;
        NSString *label = list.accessibilityLabel ?: @"";
        /* A tree's items depth first ("lists" marks a child's depth with ">"; an open item with
         * "+"); the actions find an item by name at any depth. */
        NSMutableArray<SKListItem *> *flat = [NSMutableArray array];
        NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
        std::function<void(NSArray<SKListItem *> *, int)> flatten = [&](NSArray<SKListItem *> *items,
                                                                         int depth) {
          for (SKListItem *item in items) {
            [flat addObject:item];
            [depths addObject:@(depth)];
            if (item.children.count) {
              flatten(item.children, depth + 1);
            }
          }
        };
        flatten(list.items, 0);
        if (step == "lists") {
          SKListItem *active_item = nil;
          NSMutableArray<NSString *> *names = [NSMutableArray array];
          for (NSUInteger fi = 0; fi < flat.count; fi++) {
            SKListItem *item = flat[fi];
            NSMutableString *n = [NSMutableString string];
            for (int d = 0; d < depths[fi].intValue; d++) {
              [n appendString:@">"];
            }
            [n appendString:item.name];
            if (item.children.count && item.expanded) {
              [n appendString:@"+"];
            }
            NSMutableString *on = [NSMutableString string];
            for (NSUInteger k = 0; k < item.toggles.count; k++) {
              if (item.toggles[k].on) {
                [on appendFormat:@"%lu", (unsigned long)k];
              }
            }
            if (on.length) {
              [n appendFormat:@"[%@]", on];
            }
            if (item.detail.length) {
              [n appendFormat:@"(%@)", item.detail];
            }
            if (item.inactive) {
              [n appendString:@"~"];
            }
            [names addObject:n];
            if ([item.identifier isEqualToString:list.activeIdentifier ?: @""]) {
              active_item = item;
            }
          }
          fprintf(out, "[modlist] %s\t%s\t%s\n", label.UTF8String,
                  active_item ? active_item.name.UTF8String : "",
                  [names componentsJoinedByString:@", "].UTF8String);
          count++;
          continue;
        }
        if (args.count < 4 || ![label isEqualToString:args[1]]) {
          continue;
        }
        NSString *action = args[2], *target = args[3], *arg = args.count > 4 ? args[4] : @"";
        if ([action isEqualToString:@"button"]) {
          NSMutableArray<UIView *> *buttons = [NSMutableArray array];
          find_views(list.superview, SKButton.class, buttons);
          for (UIView *b in buttons) {
            if ([b.accessibilityLabel isEqualToString:target]) {
              [(SKButton *)b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
              count++;
              break;
            }
          }
          continue;
        }
        for (SKListItem *item in flat) {
          if (![item.name isEqualToString:target]) {
            continue;
          }
          if ([action isEqualToString:@"expand"] && list.onExpand) {
            list.onExpand(item, arg.boolValue);
            count++;
          }
          else if ([action isEqualToString:@"activate"] && list.onActivate) {
            list.onActivate(item);
            count++;
          }
          else if ([action isEqualToString:@"toggle"] && list.onToggle &&
                   NSUInteger(arg.integerValue) < item.toggles.count)
          {
            list.onToggle(item, item.toggles[NSUInteger(arg.integerValue)]);
            count++;
          }
          else if ([action isEqualToString:@"rename"] && list.onRename) {
            list.onRename(item, arg);
            count++;
          }
          break;
        }
      }
      done = (step == "lists" ? "listed " : "did ") + std::to_string(count);
    }
    else if (step.rfind("open:", 0) == 0 || step.rfind("close:", 0) == 0 ||
             step.rfind("wopen:", 0) == 0 || step.rfind("wclose:", 0) == 0)
    {
      /* A section (or sub-panel) by its title, opened or closed as a tap on its header does;
       * "wopen:" / "wclose:" in the open popover. */
      const bool in_popover = step[0] == 'w';
      const std::string what = in_popover ? step.substr(1) : step;
      const bool open = what.rfind("open:", 0) == 0;
      NSString *title = [NSString stringWithUTF8String:what.substr(open ? 5 : 6).c_str()];
      NSMutableArray<UIView *> *sections = [NSMutableArray array];
      if (UIView *root = in_popover ? SKPopover.currentContent : container) {
        find_views(root, SKSection.class, sections);
      }
      for (UIView *v in sections) {
        SKSection *section = (SKSection *)v;
        if ([section.title isEqualToString:title]) {
          [section setExpanded:open animated:NO];
          if (section.onToggle) {
            section.onToggle(section, open);
          }
          done = std::string(open ? "opened " : "closed ") + title.UTF8String;
          break;
        }
      }
    }
    else if (step == "fields" || step.rfind("field:", 0) == 0) {
      /* "fields": every shown text field of the panels, "[field] <name>\t<text>";
       * "field:<name>=<text>": that field's text as typed, then its Return (the edit's end). */
      NSMutableArray<UIView *> *fields = [NSMutableArray array];
      if (container) {
        find_views(container, SKTextField.class, fields);
      }
      if (step == "fields") {
        int count = 0;
        for (UIView *v in fields) {
          if (v.window == nil || v.hidden) {
            continue;
          }
          fprintf(out, "[field] %s\t%s\n", v.accessibilityLabel.UTF8String ?: "",
                  ((SKTextField *)v).text.UTF8String ?: "");
          count++;
        }
        done = "listed " + std::to_string(count) + " fields";
      }
      else {
        const std::string rest = step.substr(6);
        const size_t eq = rest.find('=');
        done = "no field " + rest;
        if (eq != std::string::npos) {
          NSString *name = [NSString stringWithUTF8String:rest.substr(0, eq).c_str()];
          for (UIView *v in fields) {
            if ([v.accessibilityLabel isEqualToString:name] && v.window && ((UIControl *)v).enabled) {
              ((SKTextField *)v).text = [NSString stringWithUTF8String:rest.substr(eq + 1).c_str()];
              [(UIControl *)v sendActionsForControlEvents:UIControlEventEditingDidEnd];
              done = "typed " + rest.substr(0, eq);
              break;
            }
          }
        }
      }
    }
    else if (step == "wheels" || step.rfind("wheel:", 0) == 0) {
      /* "wheels": every shown color wheel, "[wheel] <name>\t<r> <g> <b>"; "wheel:<name>=<h>,<s>,<v>"
       * (v negative: unchanged): that wheel edited as a finger drags it. */
      NSMutableArray<UIView *> *wheels = [NSMutableArray array];
      if (container) {
        find_views(container, SKInlineColorPicker.class, wheels);
      }
      if (step == "wheels") {
        int count = 0;
        for (UIView *v in wheels) {
          if (v.window == nil || v.hidden) {
            continue;
          }
          CGFloat r = 0, g = 0, b = 0;
          [(SKInlineColorPicker *)v getRed:&r green:&g blue:&b];
          fprintf(out, "[wheel] %s\t%.4f %.4f %.4f\n", v.accessibilityLabel.UTF8String ?: "",
                  double(r), double(g), double(b));
          count++;
        }
        done = "listed " + std::to_string(count) + " wheels";
      }
      else {
        const std::string rest = step.substr(6);
        const size_t eq = rest.rfind('=');
        double h = 0, s = 0, v = -1;
        done = "no wheel " + rest;
        if (eq != std::string::npos && sscanf(rest.c_str() + eq + 1, "%lf,%lf,%lf", &h, &s, &v) >= 2) {
          NSString *name = [NSString stringWithUTF8String:rest.substr(0, eq).c_str()];
          for (UIView *w in wheels) {
            if ([w.accessibilityLabel isEqualToString:name] && w.window && ((UIControl *)w).enabled) {
              [(SKInlineColorPicker *)w simulateEditHue:h saturation:s value:v];
              done = "edited " + rest.substr(0, eq);
              break;
            }
          }
        }
      }
    }
    else if (step.rfind("clear:", 0) == 0) {
      /* The first shown data-block picker with that name, cleared as its clear button does
       * under a finger (the button is drawn in the field, so "press:" can't reach it). */
      NSString *name = [NSString stringWithUTF8String:step.substr(6).c_str()];
      NSMutableArray<UIView *> *fields = [NSMutableArray array];
      if (container) {
        find_views(container, SKSearchField.class, fields);
      }
      done = "no picker " + step.substr(6);
      for (UIView *v in fields) {
        SKSearchField *field = (SKSearchField *)v;
        if ([field.accessibilityLabel isEqualToString:name] && field.window && field.enabled &&
            field.clearAction)
        {
          field.clearAction(field);
          done = "cleared " + step.substr(6);
          break;
        }
      }
    }
    else if (step.rfind("press:", 0) == 0) {
      /* The first shown button with that name or title (a data-block picker's New, an
       * operator row), tapped; a switch or toggle flips, as under a finger. Not a section's
       * header (sections open and close with "open:" / "close:"). */
      NSString *name = [NSString stringWithUTF8String:step.substr(6).c_str()];
      NSMutableArray<UIView *> *buttons = [NSMutableArray array];
      if (container) {
        /* (Any control: a button, a palette swatch.) */
        find_views(container, UIControl.class, buttons);
      }
      Class section_header = NSClassFromString(@"SKSectionHeader");
      /* Only the panels' own controls: the container also holds the top row, whose buttons can
       * share a row's name (Sculpt's Remesh popover beside the Tool tab's Remesh operator). */
      Class panel_host = NSClassFromString(@"SHPanelHost");
      for (UIView *b in buttons) {
        if (section_header && [b isKindOfClass:section_header]) {
          continue;
        }
        bool in_panel = panel_host == nil;
        for (UIView *up = b.superview; up && !in_panel; up = up.superview) {
          in_panel = [up isKindOfClass:panel_host];
        }
        if (!in_panel) {
          continue;
        }
        const bool titled = [b isKindOfClass:SKButton.class] &&
                            [((SKButton *)b).title isEqualToString:name];
        if (([b.accessibilityLabel isEqualToString:name] || titled) && b.window &&
            ((UIControl *)b).enabled)
        {
          if ([b isKindOfClass:SKSwitch.class]) {
            ((SKSwitch *)b).value = !((SKSwitch *)b).value;
            [(UIControl *)b sendActionsForControlEvents:UIControlEventValueChanged];
          }
          else if ([b isKindOfClass:SKToggleButton.class]) {
            ((SKToggleButton *)b).value = !((SKToggleButton *)b).value;
            [(UIControl *)b sendActionsForControlEvents:UIControlEventValueChanged];
          }
          else {
            [(UIControl *)b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
          }
          done = "pressed " + step.substr(6);
          break;
        }
      }
    }
    else if (step.rfind("category:", 0) == 0) {
      /* "category:<group>:<choice>": the set's categories row (`categories`: the Movie Clip
       * editor's Track, Solve...), the choice picked as a finger's tap on its segment does;
       * "category:<group>" says the choices and which is picked. */
      const std::string rest = step.substr(9);
      const size_t colon = rest.find(':');
      const std::string group = rest.substr(0, colon);
      NSString *identifier = [NSString stringWithUTF8String:("category." + group).c_str()];
      /* The row shows its choices as segments, or as a pop-up where the names don't fit; the one
       * not shown is hidden (and #find_views passes hidden views by): whichever shows is used,
       * as a finger would. */
      NSMutableArray<UIView *> *controls = [NSMutableArray array];
      if (container) {
        find_views(container, SKSegmentedControl.class, controls);
        find_views(container, SKPullDownButton.class, controls);
      }
      done = "no categories row '" + group + "' shown FAIL";
      for (UIView *v in controls) {
        if (![v.accessibilityIdentifier isEqualToString:identifier] || v.window == nil) {
          continue;
        }
        const bool popup = [v isKindOfClass:SKPullDownButton.class];
        SKSegmentedControl *seg = popup ? nil : (SKSegmentedControl *)v;
        SKPullDownButton *pull = popup ? (SKPullDownButton *)v : nil;
        NSArray<SKEnumItem *> *items = popup ? pull.items : seg.items;
        NSString *picked = popup ? pull.selectedIdentifier : seg.selectedIdentifier;
        if (colon == std::string::npos) {
          NSMutableArray<NSString *> *names = [NSMutableArray array];
          for (SKEnumItem *item in items) {
            [names addObject:item.identifier ?: @"?"];
          }
          done = std::string("categories ") + [names componentsJoinedByString:@","].UTF8String +
                 "; picked " + (picked.UTF8String ?: "none") + "; shown as " +
                 (popup ? "a pop-up" : "segments");
          break;
        }
        NSString *want = [NSString stringWithUTF8String:rest.substr(colon + 1).c_str()];
        if (popup) {
          pull.selectedIdentifier = want;
          picked = pull.selectedIdentifier;
        }
        else {
          seg.selectedIdentifier = want;
          picked = seg.selectedIdentifier;
        }
        if (![picked isEqualToString:want]) {
          done = "no choice '" + rest.substr(colon + 1) + "' in '" + group + "' FAIL";
          break;
        }
        [(UIControl *)v sendActionsForControlEvents:UIControlEventValueChanged];
        done = "picked " + rest.substr(colon + 1);
        break;
      }
    }
    else if (step.rfind("wshelf:", 0) == 0) {
      /* The brush popover's grid (the native shelf in a popover), in any window: "wshelf:state"
       * reports it ("[modshelf] <state>"), "wshelf:tap:<n>" taps tile n and "wshelf:tab:<n>"
       * catalog chip n, as a finger does. */
      SHAssetShelfView *shelf = nil;
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
          continue;
        }
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
          NSMutableArray<UIView *> *views = [NSMutableArray array];
          find_views(w, SHAssetShelfView.class, views);
          for (UIView *v in views) {
            if ([v.accessibilityLabel isEqualToString:@"Brushes"]) {
              shelf = (SHAssetShelfView *)v;
            }
          }
        }
      }
      if (shelf == nil) {
        done = "no brush popover";
      }
      else if (step == "wshelf:state") {
        fprintf(out, "[modshelf] %s\n", shelf.checkState.UTF8String);
        /* Where it sits against the tool column (window points): "[modshelfframe] popover
         * <x0>..<x1> x <y0>..<y1>, column <x0>..<x1>" (the column: the Brushes button's group
         * on the layout's view). */
        UIView *column = nil;
        Class root_class = NSClassFromString(@"SHTouchLayoutView");
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        find_views(shelf.window, SKButton.class, buttons);
        for (UIView *b in buttons) {
          if ([b.accessibilityIdentifier isEqualToString:@"brushes"]) {
            column = b;
            while (column.superview && ![column.superview isKindOfClass:root_class]) {
              column = column.superview;
            }
            break;
          }
        }
        const CGRect p = [shelf convertRect:shelf.bounds toView:nil];
        const CGRect c = column ? [column convertRect:column.bounds toView:nil] : CGRectZero;
        fprintf(out,
                "[modshelfframe] popover %.0f..%.0f x %.0f..%.0f, column %.0f..%.0f\n",
                CGRectGetMinX(p),
                CGRectGetMaxX(p),
                CGRectGetMinY(p),
                CGRectGetMaxY(p),
                CGRectGetMinX(c),
                CGRectGetMaxX(c));
        done = "reported the brush popover";
      }
      else if (step.rfind("wshelf:tap:", 0) == 0) {
        const NSInteger index = NSInteger(std::atoi(step.c_str() + 11));
        done = [shelf checkTapTile:index] ? "tapped tile " + std::to_string(index) : "no such tile";
      }
      else if (step.rfind("wshelf:tab:", 0) == 0) {
        /* "wshelf:tab:<n>": a tap on catalog chip n (0: All), as a finger does. */
        const NSInteger index = NSInteger(std::atoi(step.c_str() + 11));
        done = [shelf checkTapTab:index] ? "tapped tab " + std::to_string(index) : "no such tab";
      }
    }
    else if (step.rfind("wstrip:", 0) == 0) {
      /* A thumbnail strip (Viewport Shading's MatCaps, studio lights, HDRIs), the open popover's
       * first: "wstrip:<label>" lists its items ("[modstrip] <identifier>\t<name>\t<chosen>")
       * and how many shown tiles have their preview ("[modstrip] previews <k> of <n>");
       * "wstrip:<label>:tap:<i>" taps item i as a finger does. */
      std::string rest = step.substr(7), label = rest, tap;
      const size_t at = rest.find(":tap:");
      if (at != std::string::npos) {
        label = rest.substr(0, at);
        tap = rest.substr(at + 5);
      }
      Class strip_class = NSClassFromString(@"SHIconViewStrip");
      NSMutableArray<UIView *> *strips = [NSMutableArray array];
      if (UIView *content = SKPopover.currentContent) {
        find_views(content, strip_class, strips);
      }
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
          for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            find_views(w, strip_class, strips);
          }
        }
      }
      UIView *strip = nil;
      for (UIView *v in strips) {
        if ([v.accessibilityLabel isEqualToString:@(label.c_str())] && v.window && !v.hidden) {
          strip = v;
          break;
        }
      }
      if (strip == nil || strip_class == nil) {
        done = "no strip " + label;
      }
      else if (!tap.empty()) {
        const NSInteger index = NSInteger(std::atoi(tap.c_str()));
        const BOOL tapped = ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)(
            strip, NSSelectorFromString(@"checkTapItem:"), index);
        done = tapped ? "tapped item " + tap : "no such item";
      }
      else {
        NSArray<NSArray *> *items = [strip valueForKey:@"items"];
        NSString *chosen = [strip valueForKey:@"selectedIdentifier"];
        for (NSArray *item in items) {
          fprintf(out, "[modstrip] %s\t%s\t%d\n", [item[0] UTF8String], [item[1] UTF8String],
                  int([item[0] isEqualToString:chosen ?: @""]));
        }
        NSMutableArray<UIView *> *cells = [NSMutableArray array];
        find_views(strip, SKPreviewTileCell.class, cells);
        int shown = 0, made = 0;
        for (UIView *cell in cells) {
          if (!cell.hidden && cell.window) {
            shown++;
            made += ((SKPreviewTileCell *)cell).tile.image != nil;
          }
        }
        fprintf(out, "[modstrip] previews %d of %d\n", made, shown);
        done = "listed " + std::to_string(items.count) + " items";
      }
    }
    else if (step.rfind("wball:", 0) == 0) {
      /* A direction ball, the open popover's first: "wball:<label>" reports it ("[modball] x y
       * z"); "wball:<label>=<x>,<y>,<z>" turns it there as a finger does (begin, change, end). */
      std::string label = step.substr(6), to;
      const size_t eq = label.find('=');
      if (eq != std::string::npos) {
        to = label.substr(eq + 1);
        label = label.substr(0, eq);
      }
      NSMutableArray<UIView *> *balls = [NSMutableArray array];
      if (UIView *content = SKPopover.currentContent) {
        find_views(content, SKNormalSphere.class, balls);
      }
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
          for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            find_views(w, SKNormalSphere.class, balls);
          }
        }
      }
      SKNormalSphere *ball = nil;
      for (UIView *v in balls) {
        if ([v.accessibilityLabel isEqualToString:@(label.c_str())] && v.window) {
          ball = (SKNormalSphere *)v;
          break;
        }
      }
      if (ball == nil) {
        done = "no ball " + label;
      }
      else if (!to.empty()) {
        float x = 0, y = 0, z = 1;
        if (std::sscanf(to.c_str(), "%f,%f,%f", &x, &y, &z) == 3 && ball.enabled) {
          [ball sendActionsForControlEvents:UIControlEventEditingDidBegin];
          [ball setX:x y:y z:z];
          [ball sendActionsForControlEvents:UIControlEventValueChanged];
          [ball sendActionsForControlEvents:UIControlEventEditingDidEnd];
          done = "turned " + label;
        }
        else {
          done = "not turned";
        }
      }
      else {
        fprintf(out, "[modball] %.4f %.4f %.4f\n", ball.x, ball.y, ball.z);
        done = "reported " + label;
      }
    }
    else if (step.rfind("wstate:", 0) == 0) {
      /* A control's state, the open popover's first: "[modstate] <label>\tinactive <0|1>\t
       * enabled <0|1>" (greyed as Blender's `active`; editable). */
      NSString *name = @(step.substr(7).c_str());
      NSMutableArray<UIView *> *controls = [NSMutableArray array];
      if (UIView *content = SKPopover.currentContent) {
        find_views(content, SKControl.class, controls);
      }
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
          for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            find_views(w, SKControl.class, controls);
          }
        }
      }
      done = "no control " + step.substr(7);
      for (UIView *v in controls) {
        if ([v.accessibilityLabel isEqualToString:name] && v.window) {
          SKControl *c = (SKControl *)v;
          fprintf(out, "[modstate] %s\tinactive %d\tenabled %d\n", name.UTF8String,
                  int((c.propertyState & SKPropertyStateInactive) != 0), int(c.enabled));
          done = "reported " + step.substr(7);
          break;
        }
      }
    }
    else if (step.rfind("wpick:", 0) == 0) {
      /* "wpick:<label>~<name>": the pull-down of that label (the open popover's first, then any
       * window's) gets its choice of that name, as a finger picks it from the menu. */
      const std::string spec = step.substr(6);
      const size_t tilde = spec.find('~');
      NSString *label = @(spec.substr(0, tilde).c_str());
      NSString *want = tilde == std::string::npos ? @"" : @(spec.substr(tilde + 1).c_str());
      NSMutableArray<UIView *> *menus = [NSMutableArray array];
      if (UIView *content = SKPopover.currentContent) {
        find_views(content, SKPullDownButton.class, menus);
      }
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
          for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            find_views(w, SKPullDownButton.class, menus);
          }
        }
      }
      done = "no pull-down " + spec;
      for (UIView *v in menus) {
        SKPullDownButton *menu = (SKPullDownButton *)v;
        if (![menu.accessibilityLabel isEqualToString:label] || !menu.window || !menu.enabled) {
          continue;
        }
        done = "no choice " + spec;
        for (SKEnumItem *item in menu.items) {
          if (!item.separator && [item.name isEqualToString:want]) {
            menu.selectedIdentifier = item.identifier;
            [menu sendActionsForControlEvents:UIControlEventValueChanged];
            done = "picked " + spec;
            break;
          }
        }
        break;
      }
    }
    else if (step.rfind("witems:", 0) == 0) {
      /* A pull-down's choices, in any window: "[moditem] <identifier>\t<name>" each. */
      NSString *name = [NSString stringWithUTF8String:step.substr(7).c_str()];
      int count = 0;
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
          continue;
        }
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
          NSMutableArray<UIView *> *menus = [NSMutableArray array];
          find_views(w, SKPullDownButton.class, menus);
          for (UIView *v in menus) {
            if (![v.accessibilityLabel isEqualToString:name] || count > 0) {
              continue;
            }
            for (SKEnumItem *item in ((SKPullDownButton *)v).items) {
              fprintf(out, "[moditem] %s\t%s\n", item.identifier.UTF8String ?: "",
                      item.name.UTF8String ?: "");
              count++;
            }
          }
        }
      }
      done = "listed " + std::to_string(count) + " items";
    }
    else if (step.rfind("wpress:", 0) == 0 || step == "wtexts" || step == "dismiss") {
      /* The same in every window of the app (the top row's buttons, a popover): "wpress:<name>"
       * taps the first shown, enabled control of that name (a switch or toggle flips);
       * "wtexts" lists every shown text ("[modtext] window\t<text>"; the open popover's only,
       * when one is open); "dismiss" closes the kit's popover. */
      NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
      for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
          [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
      }
      if (step == "dismiss") {
        [SKPopover dismissCurrentAnimated:NO];
        done = "dismissed";
      }
      else if (step == "wtexts") {
        int count = 0;
        std::function<void(UIView *)> walk = [&](UIView *view) {
          if (view.hidden || view.alpha < 0.01) {
            return;
          }
          NSString *text = nil;
          if ([view isKindOfClass:SKPropertyRow.class]) {
            text = ((SKPropertyRow *)view).label;
          }
          else if ([view isKindOfClass:UILabel.class]) {
            text = ((UILabel *)view).text;
          }
          if (text.length) {
            fprintf(out, "[modtext] window\t%s\n", text.UTF8String);
            count++;
          }
          for (UIView *sub in view.subviews) {
            walk(sub);
          }
        };
        /* The open popover's texts only (what it shows, not the dock's rows behind it), else
         * every window's. */
        if (UIView *content = SKPopover.currentContent) {
          walk(content);
        }
        else {
          for (UIWindow *w in windows) {
            walk(w);
          }
        }
        done = "listed " + std::to_string(count) + " texts";
      }
      else {
        NSString *name = [NSString stringWithUTF8String:step.substr(7).c_str()];
        NSMutableArray<UIView *> *controls = [NSMutableArray array];
        /* The open popover's controls first (a finger reaches those, not the dock's rows of the
         * same name behind it), then every window's. */
        if (UIView *content = SKPopover.currentContent) {
          find_views(content, UIControl.class, controls);
        }
        for (UIWindow *w in windows) {
          find_views(w, UIControl.class, controls);
        }
        /* Not a section's header (the dock's Symmetry or Dyntopo beside the top row's buttons of
         * those names): sections open and close with "open:" / "close:". */
        Class section_header = NSClassFromString(@"SKSectionHeader");
        for (UIView *c in controls) {
          if (section_header && [c isKindOfClass:section_header]) {
            continue;
          }
          const bool titled = [c isKindOfClass:SKButton.class] &&
                              [((SKButton *)c).title isEqualToString:name];
          if (([c.accessibilityLabel isEqualToString:name] || titled) && c.window &&
              ((UIControl *)c).enabled)
          {
            /* A switch or a toggle flips, as under a finger; any other control is pressed. */
            if ([c isKindOfClass:SKSwitch.class]) {
              ((SKSwitch *)c).value = !((SKSwitch *)c).value;
              [(UIControl *)c sendActionsForControlEvents:UIControlEventValueChanged];
            }
            else if ([c isKindOfClass:SKToggleButton.class]) {
              ((SKToggleButton *)c).value = !((SKToggleButton *)c).value;
              [(UIControl *)c sendActionsForControlEvents:UIControlEventValueChanged];
            }
            else {
              [(UIControl *)c sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            }
            done = "pressed " + step.substr(7);
            break;
          }
        }
      }
    }
    else if (step == "hostset") {
      /* The tabs check: the native panels shown belong to the tab (or none are shown). */
      fprintf(out, "[hostset] %s\n", properties_host_report(C_steps).c_str());
      done = "reported";
    }
    else if (step == "texts") {
      /* Every shown row's label and every text on the tab, with its section and sub-panel:
       * "[modtext] <section > sub-panel>\t<text>". */
      int count = 0;
      std::function<void(UIView *, const std::string &)> walk = [&](UIView *view,
                                                                    const std::string &path) {
        if (view.hidden) {
          return;
        }
        std::string here = path;
        if ([view isKindOfClass:SKSection.class]) {
          NSString *title = ((SKSection *)view).title;
          here = path.empty() ? std::string(title.UTF8String ?: "") :
                                path + " > " + (title.UTF8String ?: "");
        }
        NSString *text = nil;
        if ([view isKindOfClass:SKPropertyRow.class]) {
          text = ((SKPropertyRow *)view).label;
        }
        else if ([view isKindOfClass:UILabel.class]) {
          text = ((UILabel *)view).text;
        }
        if (text.length) {
          fprintf(out, "[modtext] %s\t%s\n", here.c_str(), text.UTF8String);
          count++;
        }
        for (UIView *sub in view.subviews) {
          walk(sub, here);
        }
      };
      if (container) {
        walk(container, "");
      }
      done = "listed " + std::to_string(count) + " texts";
    }
    else if (step == "buttons") {
      /* Every shown button of the panels: "[modbutton] <name>\t<icon>" (an icon-only operator
       * row is named by its operator). */
      int count = 0;
      NSMutableArray<UIView *> *buttons = [NSMutableArray array];
      if (container) {
        find_views(container, SKButton.class, buttons);
      }
      for (UIView *v in buttons) {
        SKButton *b = (SKButton *)v;
        if (b.window == nil || b.hidden) {
          continue;
        }
        fprintf(out, "[modbutton] %s\t%s\n",
                (b.accessibilityLabel ?: b.title).UTF8String ?: "", b.icon.UTF8String ?: "");
        count++;
      }
      done = "listed " + std::to_string(count) + " buttons";
    }
    else if (step == "labelicons") {
      /* Every shown label with an icon: "[modicon] <text>\t<icon name>" (the Tool tab's active
       * tool header shows the tool's own toolbar icon, "tool:<id>"). */
      int count = 0;
      NSMutableArray<UIView *> *labels = [NSMutableArray array];
      if (container) {
        find_views(container, SKLabel.class, labels);
      }
      for (UIView *v in labels) {
        SKLabel *label = (SKLabel *)v;
        if (label.window == nil || label.hidden || label.icon.length == 0) {
          continue;
        }
        fprintf(out, "[modicon] %s\t%s\n", label.text.UTF8String ?: "", label.icon.UTF8String);
        count++;
      }
      done = "listed " + std::to_string(count) + " label icons";
    }
    else if (step == "headers") {
      /* Every shown, titled section header with a control before its title (a header switch):
       * the chevron's and the control's frames and the control's own width:
       * "[modheader] <title>\tchevron <x0>..<x1>\tcontrol <x0>..<x1>\tneeds <w>". */
      Class header_class = NSClassFromString(@"SKSectionHeader");
      int count = 0;
      NSMutableArray<UIView *> *headers = [NSMutableArray array];
      if (container && header_class) {
        find_views(container, header_class, headers);
      }
      for (UIView *h in headers) {
        if (h.window == nil || h.hidden) {
          continue;
        }
        UIView *leading = [h valueForKey:@"leading"];
        UIView *chevron = [h valueForKey:@"chevron"];
        UILabel *title = [h valueForKey:@"titleLabel"];
        if (leading == nil || chevron == nil || title.text.length == 0) {
          continue;
        }
        fprintf(out,
                "[modheader] %s\tchevron %.1f..%.1f\tcontrol %.1f..%.1f\tneeds %.1f\n",
                title.text.UTF8String,
                CGRectGetMinX(chevron.frame),
                CGRectGetMaxX(chevron.frame),
                CGRectGetMinX(leading.frame),
                CGRectGetMaxX(leading.frame),
                leading.intrinsicContentSize.width);
        count++;
      }
      done = "listed " + std::to_string(count) + " headers";
    }
    else if (step == "subdivide") {
      NSMutableArray<UIView *> *buttons = [NSMutableArray array];
      if (container) {
        find_views(container, SKButton.class, buttons);
      }
      for (UIView *v in buttons) {
        SKButton *b = (SKButton *)v;
        if ([b.title isEqualToString:@"Subdivide"]) {
          /* As a finger: a disabled button takes no tap. */
          if (b.enabled) {
            [b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            done = "tapped Subdivide";
          }
          else {
            done = "Subdivide is disabled: not tapped";
          }
          break;
        }
      }
      if (done == "nothing found") {
        /* What there is instead (a failed run says why). */
        done += ", buttons:";
        int shown = 0;
        for (UIView *v in buttons) {
          SKButton *b = (SKButton *)v;
          if (b.title.length && shown++ < 25) {
            done += std::string(" '") + b.title.UTF8String + "'" + (b.window ? "" : " (off window)");
          }
        }
      }
    }
    else if (step == "apply") {
      NSMutableArray<UIView *> *menus = [NSMutableArray array];
      if (container) {
        find_views(container, SKPullDownButton.class, menus);
      }
      for (UIView *v in menus) {
        SKPullDownButton *m = (SKPullDownButton *)v;
        if ([m.accessibilityLabel isEqualToString:@"Modifier Options"]) {
          m.selectedIdentifier = @"apply";
          [m sendActionsForControlEvents:UIControlEventValueChanged];
          done = "picked Apply in the header's menu";
          break;
        }
      }
    }
    else if (step.rfind("menu:", 0) == 0) {
      /* An item of the first card's header menu (a modifier's or a constraint's), by its
       * identifier: "menu:duplicate". */
      const std::string pick = step.substr(5);
      NSMutableArray<UIView *> *menus = [NSMutableArray array];
      if (container) {
        find_views(container, SKPullDownButton.class, menus);
      }
      for (UIView *v in menus) {
        SKPullDownButton *m = (SKPullDownButton *)v;
        if ([m.accessibilityLabel isEqualToString:@"Modifier Options"] ||
            [m.accessibilityLabel isEqualToString:@"Constraint Options"])
        {
          m.selectedIdentifier = [NSString stringWithUTF8String:pick.c_str()];
          [m sendActionsForControlEvents:UIControlEventValueChanged];
          done = "picked " + pick + " in the header's menu";
          break;
        }
      }
    }
    else if (step == "rows") {
      /* The first modifier card's rows as they are laid out, one line each:
       * "[modrow] <card > sub-panel>\t<label>\t<a|i>" (i: dimmed or disabled, as Blender's
       * inactive rows); rows in a folded sub-panel too. */
      NSMutableArray<UIView *> *sections = [NSMutableArray array];
      if (container) {
        find_views(container, SKSection.class, sections);
      }
      SKSection *card = nil;
      for (UIView *v in sections) {
        SKSection *s = (SKSection *)v;
        if (!s.subsection && s.showsReorderGrip) {
          card = s;
          break;
        }
      }
      int count = 0;
      std::function<void(SKSection *, const std::string &)> walk = [&](SKSection *s,
                                                                         const std::string &path) {
        for (UIView *r in s.rows) {
          if ([r isKindOfClass:SKSection.class]) {
            SKSection *sub = (SKSection *)r;
            walk(sub, path + " > " + (sub.title.UTF8String ?: ""));
            continue;
          }
          if ([r isKindOfClass:SKPropertyRow.class]) {
            SKPropertyRow *pr = (SKPropertyRow *)r;
            NSString *label = pr.label;
            if (label.length == 0 && [pr.control isKindOfClass:SKSwitch.class]) {
              label = ((SKSwitch *)pr.control).label;
            }
            if (label.length == 0) {
              label = pr.control.accessibilityLabel;
            }
            if (label.length == 0) {
              /* A full-width row ("-"): its inner control's name (an enum's segments). */
              NSMutableArray<UIView *> *inner = [NSMutableArray array];
              find_views(pr.control, UIControl.class, inner);
              for (UIView *c in inner) {
                if (c.accessibilityLabel.length) {
                  label = c.accessibilityLabel;
                  break;
                }
              }
            }
            bool active = pr.contentAlpha > 0.75 && r.alpha > 0.75;
            if ([pr.control isKindOfClass:UIControl.class]) {
              active = active && ((UIControl *)pr.control).enabled;
            }
            fprintf(out, "[modrow] %s\t%s\t%s\n", path.c_str(), label.UTF8String ?: "",
                    active ? "a" : "i");
            count++;
            continue;
          }
          /* An operator row: its button(s). */
          NSMutableArray<UIView *> *buttons = [NSMutableArray array];
          if ([r isKindOfClass:SKButton.class]) {
            [buttons addObject:r];
          }
          else {
            find_views(r, SKButton.class, buttons);
          }
          for (UIView *v in buttons) {
            SKButton *b = (SKButton *)v;
            if (b.title.length == 0) {
              continue;
            }
            fprintf(out, "[modrow] %s\t%s\t%s\n", path.c_str(), b.title.UTF8String,
                    (b.enabled && r.alpha > 0.75) ? "a" : "i");
            count++;
          }
        }
      };
      if (card) {
        walk(card, "card");
        done = "listed " + std::to_string(count) + " rows";
      }
    }
    fprintf(out, "[modifier] %s %s: %s\n", tag.c_str(), step.c_str(), done.c_str());
    fclose(out);
    /* "done" one pass of the edit queue later: the step runs from the queue, and a press's own
     * edit joins it for the next pass, so a check reading Blender's values on "done" could read
     * them before the tap's edit ran (11-22: switches that seemed to ignore a tap, then put the
     * value back correctly on the next one). */
    after(0.0, [tag](bContext *) {
      if (FILE *done_out = fopen((documents_dir() + "/run/touch_modifier.txt").c_str(), "a")) {
        fprintf(done_out, "[modifier] done %s\n", tag.c_str());
        fclose(done_out);
      }
    });
  });
  UNUSED_VARS(C);
}

}  // namespace

/**
 * Development: the dock as a check found it, and put back at its end (a check
 * leaves the interface as it found it, as it does the scene). `Documents/touch_dock_state_request`
 * holding "<tag>|keep:<key>" remembers the dock's two parts (open or closed) and the Properties
 * editor's tab under `<key>`; "<tag>|back:<key>" sets them as remembered and says whether they
 * are so now; "<tag>|read" says how they are. Nothing of the dock is opened to read it. Answers
 * in `run/touch_dock_state.txt`: "[dockstate] <tag> <step>: <answer>".
 */
struct DockState {
  bool outliner = false, properties = false;
  std::string tab;
};

static DockState dock_state_now(bContext *C)
{
  DockState st;
  st.outliner = frame_dock_part_open(SPACE_OUTLINER);
  st.properties = frame_dock_part_open(SPACE_PROPERTIES);
  if (ScrArea *area = properties_area(C)) {
    SpaceLink *sbuts = static_cast<SpaceLink *>(area->spacedata.first());
    const char *id = nullptr;
    wmWindow *win = main_win(C);
    bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
    if (sbuts && screen) {
      PointerRNA ptr = RNA_pointer_create_discrete(
          &screen->id, RNA_SpaceProperties, sbuts);
      PropertyRNA *prop = RNA_struct_find_property(&ptr, "context");
      if (prop && RNA_property_enum_identifier(
                      C, &ptr, prop, RNA_property_enum_get(&ptr, prop), &id) && id)
      {
        st.tab = id;
      }
    }
  }
  return st;
}

static std::string dock_state_text(const DockState &st)
{
  return std::string("outliner ") + (st.outliner ? "open" : "closed") + ", properties " +
         (st.properties ? "open" : "closed") + ", tab " + (st.tab.empty() ? "-" : st.tab);
}

static void dock_state_tick(bContext *C)
{
  static std::map<std::string, DockState> kept;
  static double last = 0.0;
  static std::string pending_tag, pending_key; /* (a put back read a turn later) */
  static double pending_at = 0.0;
  const double now = CACurrentMediaTime();
  const std::string out_path = documents_dir() + "/run/touch_dock_state.txt";
  if (!pending_tag.empty() && now - pending_at > 0.8) {
    const DockState want = kept[pending_key];
    const DockState is = dock_state_now(C);
    const bool same = want.outliner == is.outliner && want.properties == is.properties &&
                      (want.tab.empty() || want.tab == is.tab);
    if (FILE *out = fopen(out_path.c_str(), "a")) {
      fprintf(out, "[dockstate] %s back:%s: %s (%s; was %s)\n", pending_tag.c_str(),
              pending_key.c_str(), same ? "as found" : "NOT as found FAIL",
              dock_state_text(is).c_str(), dock_state_text(want).c_str());
      fclose(out);
    }
    kept.erase(pending_key);
    pending_tag.clear();
    return;
  }
  if (now - last < 0.5) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_dock_state_request";
  FILE *f = fopen(request.c_str(), "r");
  if (f == nullptr) {
    return;
  }
  char buf[512] = {0};
  fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  remove(request.c_str());
  std::string text = buf;
  while (!text.empty() && (text.back() == '\n' || text.back() == ' ')) {
    text.pop_back();
  }
  const size_t bar = text.find('|');
  const std::string tag = text.substr(0, bar);
  const std::string step = bar == std::string::npos ? "read" : text.substr(bar + 1);
  std::string answer;
  if (step.rfind("keep:", 0) == 0) {
    kept[step.substr(5)] = dock_state_now(C);
    answer = "kept (" + dock_state_text(kept[step.substr(5)]) + ")";
  }
  else if (step.rfind("back:", 0) == 0) {
    const std::string key = step.substr(5);
    auto it = kept.find(key);
    if (it == kept.end()) {
      answer = "nothing kept under '" + key + "' FAIL";
    }
    else {
      const DockState want = it->second;
      frame_dock_part_set(SPACE_OUTLINER, want.outliner);
      frame_dock_part_set(SPACE_PROPERTIES, want.properties);
      if (ScrArea *area = properties_area(C); area && !want.tab.empty()) {
        wmWindow *win = main_win(C);
        bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
        if (screen) {
          PointerRNA ptr = RNA_pointer_create_discrete(
              &screen->id, RNA_SpaceProperties, area->spacedata.first());
          RNA_enum_set_identifier(C, &ptr, "context", want.tab.c_str());
          if (PropertyRNA *prop = RNA_struct_find_property(&ptr, "context")) {
            RNA_property_update(C, &ptr, prop);
          }
          ED_area_tag_redraw(area);
        }
      }
      /* (Read again once the screen is laid out anew: the answer comes then.) */
      pending_tag = tag;
      pending_key = key;
      pending_at = now;
      return;
    }
  }
  else if (step == "read") {
    answer = dock_state_text(dock_state_now(C));
  }
  else {
    answer = "unknown step '" + step + "' FAIL";
  }
  if (FILE *out = fopen(out_path.c_str(), "a")) {
    fprintf(out, "[dockstate] %s %s: %s\n", tag.c_str(), step.c_str(), answer.c_str());
    fclose(out);
  }
}

void dock_check_tick(bContext *C)
{
  field_drag_tick(C);
  curve_check_tick(C);
  modifier_check_tick(C);
  dock_state_tick(C);
  files_check_tick(C);
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_out) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_dock_buttons_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:[NSString
                                                           stringWithUTF8String:request.c_str()]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  unlink(request.c_str());
  g_out = fopen((documents_dir() + "/run/touch_dock_buttons_check.txt").c_str(), "a");
  if (g_out == nullptr) {
    return;
  }
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  g_tag = parts.count && parts[0].length ? parts[0].UTF8String : "dock";
  g_only = parts.count > 1 ? parts[1].UTF8String : "";
  g_full = parts.count > 2 && [parts[2] isEqualToString:@"full"];
  g_deep = g_full || (parts.count > 2 && [parts[2] isEqualToString:@"deep"]);
  g_pages = 0;
  g_opened_total = 0;
  g_fail = 0;
  g_pressed = 0;
  g_shots = 0;
  g_modifier_done = false;
  g_drag_done = g_tag != "mesh";
  g_tab = 0;
  fprintf(g_out, "[dock] add buttons of the dock's Properties tabs (style %d, frame %s, %s)\n",
          int(U.interface_style.style), frame_active() ? "on" : "off", g_tag.c_str());
  g_start_dock = frame_dock_part_open(SPACE_PROPERTIES);
  if (frame_active() && !g_start_dock) {
    frame_dock_part_set(SPACE_PROPERTIES, true);
  }
  after(1.5, [](bContext *C2) {
    tabs_read(C2);
    if (g_tabs.empty()) {
      fprintf(g_out, "[FAIL] no Properties editor on screen\n");
      g_fail++;
    }
    else {
      std::string names;
      for (const auto &tab : g_tabs) {
        names += " " + tab.second;
      }
      fprintf(g_out, "[info] tabs:%s\n", names.c_str());
    }
    tab_begin(C2);
  });
  UNUSED_VARS(C);
}

}  // namespace blender::ed::sharit

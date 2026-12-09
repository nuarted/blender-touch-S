/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of Classic Touch's native popups (development only, bench-only: not part of the
 * product's code). Serves `Documents/touch_popups_check_request`, report
 * `Documents/run/touch_popups_check.txt`, ending in "[popups] done". The main loop's tick calls
 * #popups_check_tick here (declared in `sharit_internal.hh`, as before). What it reads and does
 * of the popups' own state it asks of `sharit_popups.mm` through `sharit_popups_private.hh`: the
 * records of the popups shown natively hold Blender's pointers and stay in that file.
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <cstring>
#include <functional>
#include <map>
#include <set>
#include <memory>
#include <sys/stat.h>
#include <unistd.h>
#include <string>
#include <vector>

#include "BLT_translation.hh"

#include "BKE_context.hh"
#include "BKE_callbacks.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "BKE_icons.hh"
#include "BKE_lib_id.hh"
#include "BKE_preview_image.hh"

#include "BLI_string.hh"

#include "DNA_ID.h"

#include "ED_screen.hh"
#include "UI_interface_icons.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_popups.hh"

#include "interface_intern.hh"
#include "regions/interface_regions_intern.hh"
#include "templates/interface_templates_intern.hh"

#include "RNA_prototypes.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_desc.hh"
#include "sharit_panel_bind.hh"
#include "sharit_popups_private.hh"

#import "SKItems.h"
#import "SKMenus.h"
#import "SKPanel.h"
#import "SKPieMenu.h"
#import "SKPopover.h"
#import "sharit_asset_shelf.hh"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::popups_private;

namespace blender::ed::sharit {

/* -------------------------------------------------------------------- */
/** \name Self-test (development: `Documents/touch_popups_check_request`)
 *
 * One of each kind from the main 3D view: a menu (shown natively; an item picked runs Blender's
 * operator and becomes Adjust Last Operation; undo takes it back), the same menu cancelled, and a
 * popover, a confirmation, an operator dialog and an enum search (each still Blender's: the
 * native views step aside, and Blender's own close path closes it with nothing done).
 * \{ */

static FILE *g_check_out = nullptr;
static int g_check_fail = 0;

static void ck(const bool ok, const char *what)
{
  if (g_check_out) {
    fprintf(g_check_out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what);
    fflush(g_check_out);
  }
  g_check_fail += ok ? 0 : 1;
}

static void ck(const bool ok, const std::string &what)
{
  ck(ok, what.c_str());
}

static int popup_regions(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  return screen ? int(BLI_listbase_count(&screen->regionbase)) : 0;
}

static int object_count(bContext *C)
{
  return int(BLI_listbase_count(&CTX_data_main(C)->objects));
}

/** Steps run one after another, 0.8 s apart (Blender's loop handles the events between). */
static void check_steps(std::vector<std::function<void(bContext *)>> steps, const size_t i)
{
  if (i >= steps.size()) {
    /* No native question may outlive the check (11-23: one left up refused every later
     * confirmation until the next launch). */
    ck(!dialog_dev_cancel_stranded(), "no native question was left up by the check");
    ck(!settings_sheet_showing(), "no settings sheet was left up by the check");
    settings_sheet_close();
    ck(!search_list_showing(), "no search list was left up by the check");
    search_list_close();
    if (g_check_out) {
      fprintf(g_check_out, "[popups] %s\n[popups] done\n", g_check_fail ? "FAIL" : "PASS");
      fclose(g_check_out);
      g_check_out = nullptr;
    }
    return;
  }
  enqueue_edit(nullptr, [steps, i](bContext *C) {
    steps[i](C);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     check_steps(steps, i + 1);
                   });
  });
}

/** A Blender popup that is not native: the native views step aside; Blender closes it. */
static void fallback_steps(std::vector<std::function<void(bContext *)>> &steps,
                           const char *what,
                           std::function<void(bContext *)> open,
                           const int require_flag = 0)
{
  const std::string label = what;
  auto before = std::make_shared<int>(0);
  steps.push_back([open, before](bContext *C) {
    *before = object_count(C);
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) { open(C); });
  });
  steps.push_back([label, before, require_flag](bContext *C) {
    const int regions = popup_regions(C);
    bool any_native = false, has_flag = false;
    wmWindowManager *wm = CTX_wm_manager(C);
    bScreen *screen = WM_window_get_active_screen(wm->windows.first());
    for (ARegion &region : screen->regionbase) {
      any_native = any_native || popup_is_native(&region);
      const ui::Block *block = region.runtime->uiblocks.first();
      has_flag = has_flag || (block && (block->flag & require_flag) == require_flag);
    }
    ck(regions > 0 && !any_native,
       (label + ": opens as Blender's own (not native), the native views step aside").c_str());
    if (require_flag) {
      ck(has_flag, (label + ": it is Blender's (the block's flag is there)").c_str());
    }
    close_all_blender_popups(C);
  });
  steps.push_back([label, before](bContext *C) {
    ck(popup_regions(C) == 0 && object_count(C) == *before,
       (label + ": Blender's close path closes it, and nothing was done").c_str());
  });
}

/** A pie: the kit's pie over Blender's own (unseen) where every button is in one of the eight
 * directions, else Blender's own; either way it opens, and the cancel (the native pie's, or
 * Blender's close path) closes it with nothing done. */
static void pie_steps(std::vector<std::function<void(bContext *)>> &steps, const char *menu)
{
  const std::string name = menu;
  const std::string label = "pie (" + name + ")";
  auto before = std::make_shared<int>(0);
  auto native = std::make_shared<bool>(false);
  steps.push_back([name, before](bContext *C) {
    *before = object_count(C);
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
      wmOperatorType *ot = WM_operatortype_find("WM_OT_call_menu_pie", true);
      PointerRNA ptr = WM_operator_properties_create_ptr(ot);
      RNA_string_set(&ptr, "name", name.c_str());
      WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
      WM_operator_properties_free(&ptr);
    });
  });
  steps.push_back([label, native](bContext *C) {
    const int regions = popup_regions(C);
    bool has_flag = false;
    wmWindowManager *wm = CTX_wm_manager(C);
    bScreen *screen = WM_window_get_active_screen(wm->windows.first());
    for (ARegion &region : screen->regionbase) {
      const ui::Block *block = region.runtime->uiblocks.first();
      has_flag = has_flag || (block && ui::block_is_pie_menu(block));
    }
    *native = pie_region() != nullptr && popup_is_native(pie_region());
    ck(regions > 0 && has_flag, label + ": Blender's pie opens");
    if (g_check_out) {
      fprintf(g_check_out, "[info] %s: %s\n", label.c_str(),
              *native ? pie_dev_state().c_str() : "stays Blender's own (see the trace for why)");
    }
    if (*native) {
      ck(!pie_region()->runtime->visible, label + ": shown as the kit's pie, Blender's own unseen");
      native_cancel(pie_region());
    }
    else {
      close_all_blender_popups(C);
    }
  });
  steps.push_back([label, before](bContext *C) {
    ck(popup_regions(C) == 0 && object_count(C) == *before && pie_region() == nullptr,
       label + ": the cancel closes it through Blender, and nothing was done");
    close_all_blender_popups(C);
  });
}

/** An operator's settings dialog: shown as a native settings sheet over Blender's own (hidden)
 * dialog when it holds only the operator's settings, else Blender's own; either way it opens,
 * and Cancel (or Blender's close path) closes it with nothing done. */
static void settings_dialog_steps(std::vector<std::function<void(bContext *)>> &steps,
                                  const char *what,
                                  std::function<void(bContext *)> open)
{
  const std::string label = what;
  auto before = std::make_shared<int>(0);
  steps.push_back([open, before](bContext *C) {
    *before = object_count(C);
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) { open(C); });
  });
  steps.push_back([label](bContext *C) {
    const int regions = popup_regions(C);
    if (settings_sheet_showing()) {
      ck(regions > 0, (label + ": a native settings sheet over Blender's own dialog (" +
                       settings_sheet_dev_state() + ")")
                          .c_str());
      ck(settings_sheet_dev_press(false), (label + ": Cancel pressed").c_str());
    }
    else {
      ck(regions > 0, (label + ": opens as Blender's own (it holds more than settings)").c_str());
      close_all_blender_popups(C);
    }
  });
  steps.push_back([label, before](bContext *C) {
    ck(popup_regions(C) == 0 && object_count(C) == *before && !settings_sheet_showing(),
       (label + ": closed, and nothing was done").c_str());
    close_all_blender_popups(C);
  });
}

/** One of Blender's searches: shown as a native list over Blender's own (hidden) popup when it
 * is a plain search, else Blender's own; either way it opens, and cancelling it (the list's
 * cancel, or Blender's close path) closes it with nothing done. */
static void search_steps(std::vector<std::function<void(bContext *)>> &steps,
                         const char *what,
                         std::function<void(bContext *)> open)
{
  const std::string label = what;
  auto before = std::make_shared<int>(0);
  steps.push_back([open, before](bContext *C) {
    *before = object_count(C);
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) { open(C); });
  });
  steps.push_back([label](bContext *C) {
    const int regions = popup_regions(C);
    if (search_list_showing()) {
      ck(regions > 0, (label + ": a native search list over Blender's own popup (" +
                       search_list_dev_state() + ")")
                          .c_str());
      ck(search_list_dev_cancel(), (label + ": cancelled from the list").c_str());
    }
    else {
      ck(regions > 0, (label + ": opens as Blender's own").c_str());
      close_all_blender_popups(C);
    }
  });
  steps.push_back([label](bContext * /*C*/) {
    /* (One more step: the list's cancel is Blender's own cancel, run on its next pass.) */
    (void)label;
  });
  steps.push_back([label, before](bContext *C) {
    ck(popup_regions(C) == 0 && object_count(C) == *before && !search_list_showing(),
       (label + ": closed, and nothing was done").c_str());
    close_all_blender_popups(C);
  });
}

/** The hidden menu's rectangle in window pixels, and a point far from it. */
static bool hidden_rect(ARegion *region, wmWindow *win, rcti *r_rect, int r_far[2])
{
  ui::Block *block = region->runtime->uiblocks.first();
  if (block == nullptr) {
    return false;
  }
  r_rect->xmin = region->winrct.xmin + int(block->rect.xmin);
  r_rect->xmax = region->winrct.xmin + int(block->rect.xmax);
  r_rect->ymin = region->winrct.ymin + int(block->rect.ymin);
  r_rect->ymax = region->winrct.ymin + int(block->rect.ymax);
  const int w = WM_window_native_pixel_x(win), h = WM_window_native_pixel_y(win);
  r_far[0] = (BLI_rcti_cent_x(r_rect) > w / 2) ? 8 : w - 8;
  r_far[1] = (BLI_rcti_cent_y(r_rect) > h / 2) ? 8 : h - 8;
  return true;
}

/** A pointer event as GHOST would add it (a hover is a mouse move). */
static void add_pointer_event(
    wmWindow *win, const int type, const int val, const int xy[2], const int ios_touch = 0)
{
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.val = val;
  event.flag = eWM_EventFlag(0);
  event.tablet.ios_touch = uchar(ios_touch);
  for (int i = 0; i < 2; i++) {
    event.prev_xy[i] = win->runtime->eventstate->xy[i];
    event.xy[i] = xy[i];
  }
  WM_event_add(win, &event);
  win->runtime->eventstate->xy[0] = xy[0];
  win->runtime->eventstate->xy[1] = xy[1];
}

static void open_select_menu(bContext *C)
{
  in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
    WM_menu_name_call(C, "VIEW3D_MT_select_object", wm::OpCallContext::InvokeDefault);
  });
}

/** Opens the menu natively and makes it close as the pointer leaves (as header pull-downs).
 * True: it is the one native popup, number 0. */
static bool pointer_menu_ready(const char *what)
{
  ck(popups_native_count() == 1, (std::string(what) + ": the menu is shown natively").c_str());
  if (popups_native_count() != 1) {
    return false;
  }
  if (ui::Block *block = native_region(0)->runtime->uiblocks.first()) {
    block->flag |= ui::BLOCK_MOVEMOUSE_QUIT;
  }
  return true;
}

/** The operator Blender registered last (an item run from the menu adds one; the list is capped,
 * so its last entry is compared, not its length). */
static const void *last_operator(bContext *C)
{
  return CTX_wm_manager(C)->runtime->operators.last();
}

static void pointer_steps(std::vector<std::function<void(bContext *)>> &steps)
{
  /* Blender closes a menu the pointer leaves only with "Close menus on leave" (U.flag): on for
   * these cases (the guard holds the moves either way), as it was afterwards. */
  auto close_leave = std::make_shared<bool>(false);
  steps.push_back([close_leave](bContext *) {
    *close_leave = (U.flag & USER_MENU_CLOSE_LEAVE) != 0;
    U.flag |= USER_MENU_CLOSE_LEAVE;
  });
  /* A move away from the hidden rectangle, guard on: the menu stays. */
  steps.push_back([](bContext *C) { open_select_menu(C); });
  steps.push_back([](bContext *) {
    const bool p = pointer_menu_ready("pointer move");
    rcti rect;
    int far[2];
    if (p && hidden_rect(native_region(0), native_win(0), &rect, far)) {
      int inside[2] = {BLI_rcti_cent_x(&rect), BLI_rcti_cent_y(&rect)};
      add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, inside);
      add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, far);
      add_pointer_event(native_win(0), WHEELDOWNMOUSE, KM_PRESS, far);
    }
  });
  steps.push_back([](bContext *C) {
    const bool open = popups_native_count() == 1 && menus_count() == 1 &&
                      native_menuretval(0) == 0 && popup_regions(C) > 0;
    ck(open,
       "pointer move: a move away from the hidden menu's rectangle (and a wheel) doesn't close "
       "it");
    /* Control: the guard off, the same move closes it (so the test reaches Blender's close). */
    if (open) {
      g_hold_off = true;
      rcti rect;
      int far[2];
      if (hidden_rect(native_region(0), native_win(0), &rect, far)) {
        int inside[2] = {BLI_rcti_cent_x(&rect), BLI_rcti_cent_y(&rect)};
        add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, inside);
        add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, far);
      }
    }
  });
  steps.push_back([](bContext *C) {
    const bool was_off = g_hold_off;
    g_hold_off = false;
    ck(was_off && popup_regions(C) == 0 && popups_native_count() == 0,
       "pointer move (control): with the guard off the same move closes it, and the native menu "
       "follows");
    close_all_blender_popups(C);
  });
  /* The release of the tap or click that opened the menu (Blender opens header menus on
   * press), after a small drag: held, it neither cancels the menu nor picks an item. A finger
   * (and a trackpad click, which iOS delivers as a touch), then a plain mouse button. */
  for (const int touch : {int(WM_IOS_TOUCH_FINGER), 0}) {
    const std::string what = touch ? "opening release (finger, trackpad click)" :
                                     "opening release (mouse button)";
    auto last = std::make_shared<const void *>(nullptr);
    steps.push_back([last](bContext *C) {
      *last = last_operator(C);
      open_select_menu(C);
    });
    steps.push_back([what, touch](bContext *) {
      const bool p = pointer_menu_ready(what.c_str());
      if (!p) {
        return;
      }
      /* Where the menu opened: the press was there. */
      int at[2];
      native_opened_at(0, at);
      const int drag1[2] = {at[0] + 4, at[1] - 3};
      const int drag2[2] = {at[0] + 9, at[1] - 7};
      add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, drag1, touch);
      add_pointer_event(native_win(0), MOUSEMOVE, KM_NOTHING, drag2, touch);
      add_pointer_event(native_win(0), LEFTMOUSE, KM_RELEASE, drag2, touch);
    });
    steps.push_back([what, last](bContext *C) {
      const bool open = popups_native_count() == 1 && menus_count() == 1 &&
                        native_menuretval(0) == 0 && popup_regions(C) > 0;
      ck(open, (what + ": a small drag and the release are held, the menu stays open").c_str());
      ck(last_operator(C) == *last, (what + ": no item was picked").c_str());
      if (popups_native_count() != 0) {
        native_cancel(native_region(0));
      }
    });
    steps.push_back([what](bContext *C) {
      ck(popup_regions(C) == 0 && popups_native_count() == 0,
         (what + ": the menu still closes as usual afterwards").c_str());
      close_all_blender_popups(C);
    });
  }
  /* A press on the hidden menu's unseen items (one that reached Blender): it cancels. */
  auto before = std::make_shared<const void *>(nullptr);
  steps.push_back([before](bContext *C) {
    *before = last_operator(C);
    open_select_menu(C);
  });
  steps.push_back([](bContext *) {
    const bool p = pointer_menu_ready("pointer press");
    rcti rect;
    int far[2];
    if (p && hidden_rect(native_region(0), native_win(0), &rect, far)) {
      int inside[2] = {BLI_rcti_cent_x(&rect), BLI_rcti_cent_y(&rect)};
      add_pointer_event(native_win(0), LEFTMOUSE, KM_PRESS, inside);
      add_pointer_event(native_win(0), LEFTMOUSE, KM_RELEASE, inside);
    }
  });
  steps.push_back([before](bContext *C) {
    ck(popup_regions(C) == 0 && popups_native_count() == 0 && menus_count() == 0,
       "pointer press: a press on the hidden menu closes it (cancel), native menu too");
    ck(last_operator(C) == *before,
       "pointer press: none of the unseen items ran (no operator registered)");
    close_all_blender_popups(C);
  });
  steps.push_back([close_leave](bContext *) {
    if (!*close_leave) {
      U.flag &= ~USER_MENU_CLOSE_LEAVE;
    }
  });
}

void popups_check_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_check_out) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_popups_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_check_out = fopen((documents_dir() + "/run/touch_popups_check.txt").c_str(), "w");
  g_check_fail = 0;
  fprintf(g_check_out, "[popups] Classic Touch's native popups (style %d, switch %s, mode %s)\n",
          int(U.interface_style.style), switch_on() ? "on" : "off",
          CTX_data_mode_string(C));
  std::vector<std::function<void(bContext *)>> steps;

  /* 0. Blender's own popups closed first (the splash after a relaunch): one open holds every
   * event (a modal handler ahead of the menus'), so no menu could close. */
  steps.push_back([](bContext *C) { close_all_blender_popups(C); });

  /* 1. A menu, shown natively; "All" picked (with nothing selected, so it has something to
   * do: it is cancelled, and not registered, when everything is selected already). */
  steps.push_back([](bContext *C) {
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
      wmOperatorType *sel = WM_operatortype_find("OBJECT_OT_select_all", true);
      PointerRNA sel_ptr = WM_operator_properties_create_ptr(sel);
      RNA_enum_set_identifier(C, &sel_ptr, "action", "DESELECT");
      WM_operator_name_call_ptr(C, sel, wm::OpCallContext::ExecDefault, &sel_ptr, nullptr);
      WM_operator_properties_free(&sel_ptr);
      WM_menu_name_call(C, "VIEW3D_MT_select_object", wm::OpCallContext::InvokeDefault);
    });
  });
  steps.push_back([](bContext *C) {
    ck(popups_native_count() == 1 && !native_region(0)->runtime->visible,
       "menu: VIEW3D_MT_select_object is shown natively (Blender's popup kept, hidden)");
    ck(menus_count() == 1, "menu: the kit's menu is up");
    if (popups_native_count() == 0) {
      return;
    }
    ARegion *region = native_region(0);
    ui::Block *block = region->runtime->uiblocks.first();
    for (int64_t i = 0; block && i < block->buttons_ptrs.size(); i++) {
      const ui::Button &but = *block->buttons_ptrs[i];
      if (but.optype && STREQ(but.optype->idname, "OBJECT_OT_select_all")) {
        native_pick(region, size_t(i));
        return;
      }
    }
    ck(false, "menu: has Blender's \"All\" (object.select_all)");
  });
  steps.push_back([](bContext *C) {
    wmOperator *last = nullptr;
    int selected = 0;
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
      last = WM_operator_last_redo(C);
      blender::Vector<PointerRNA> list;
      CTX_data_selected_objects(C, &list);
      selected = int(list.size());
    });
    ck(popup_regions(C) == 0 && popups_native_count() == 0 && menus_count() == 0,
       "menu: picking an item closes it through Blender's return path");
    PropertyRNA *action = last ? RNA_struct_find_property(last->ptr, "action") : nullptr;
    const char *action_id = "";
    if (action) {
      RNA_property_enum_identifier(C, last->ptr, action, RNA_property_enum_get(last->ptr, action),
                                   &action_id);
    }
    ck(last && STREQ(last->type->idname, "OBJECT_OT_select_all") && STREQ(action_id, "SELECT") &&
           selected > 0,
       "menu: the item ran Blender's operator (All: the object is selected), and it is Adjust "
       "Last Operation's");
  });
  /* 2. The same menu, cancelled. */
  steps.push_back([](bContext *C) {
    in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
      WM_menu_name_call(C, "VIEW3D_MT_select_object", wm::OpCallContext::InvokeDefault);
    });
  });
  steps.push_back([](bContext *) {
    if (popups_native_count() != 0) {
      native_cancel(native_region(0));
    }
  });
  steps.push_back([](bContext *C) {
    ck(popup_regions(C) == 0 && popups_native_count() == 0,
       "menu: cancelling closes it (Blender's handler, its cancel return)");
  });
  /* 3–6. The kinds not native yet: still Blender's, and sound. */
  /* A panel's popover (`wm.call_panel` VIEW3D_PT_overlay, described): the kit's popover over
   * Blender's own (unseen, open), closed by Blender's close path with nothing done. */
  {
    auto before = std::make_shared<int>(0);
    steps.push_back([before](bContext *C) {
      *before = object_count(C);
      in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
        wmOperatorType *ot = WM_operatortype_find("WM_OT_call_panel", true);
        PointerRNA ptr = WM_operator_properties_create_ptr(ot);
        RNA_string_set(&ptr, "name", "VIEW3D_PT_overlay");
        WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
        WM_operator_properties_free(&ptr);
      });
    });
    steps.push_back([](bContext *C) {
      ck(popup_regions(C) > 0 && popover_region() != nullptr && popup_is_native(popover_region()) &&
             popover_described() && popover_panel() == "VIEW3D_PT_overlay",
         "popover (VIEW3D_PT_overlay): native, its described rows, Blender's open unseen");
      close_all_blender_popups(C);
    });
    steps.push_back([before](bContext *C) {
      ck(popup_regions(C) == 0 && popover_region() == nullptr && object_count(C) == *before,
         "popover (VIEW3D_PT_overlay): Blender's close path closes both, and nothing was done");
    });
  }
  /* A confirmation Blender builds as a small menu (Delete's: its title and "Delete"): native,
   * cancelled, nothing done. */
  {
    auto before = std::make_shared<int>(0);
    steps.push_back([before](bContext *C) {
      *before = object_count(C);
      in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
        /* Something to delete (an earlier case's undo may have left nothing selected). */
        wmOperatorType *sel = WM_operatortype_find("OBJECT_OT_select_all", true);
        PointerRNA sel_ptr = WM_operator_properties_create_ptr(sel);
        RNA_enum_set_identifier(C, &sel_ptr, "action", "SELECT");
        WM_operator_name_call_ptr(C, sel, wm::OpCallContext::ExecDefault, &sel_ptr, nullptr);
        WM_operator_properties_free(&sel_ptr);
        wmOperatorType *ot = WM_operatortype_find("OBJECT_OT_delete", true);
        PointerRNA ptr = WM_operator_properties_create_ptr(ot);
        RNA_boolean_set(&ptr, "confirm", true);
        WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
        WM_operator_properties_free(&ptr);
      });
    });
    steps.push_back([](bContext *C) {
      /* In Touch the question is asked natively (`sharit_dialogs.mm`: an action sheet for a
       * confirmation without a message), with no popup of Blender's; cancelled as its Cancel
       * button cancels it. (Try 1 of 11-23: this case still expected Blender's popup, the sheet
       * stayed up and every later confirmation was refused.) */
      const std::string asked = dialog_dev_state();
      if (asked != "no alert") {
        ck(asked.rfind("sheet '", 0) == 0 && asked.find("Delete") != std::string::npos,
           "confirmation (Delete): asked natively with an action sheet (" + asked + ")");
        ck(popup_regions(C) == 0 && popups_native_count() == 0,
           "confirmation (Delete): no popup of Blender's opened with it");
        ck(dialog_dev_press(false), "confirmation (Delete): Cancel pressed");
        return;
      }
      /* Blender builds it as a dialog or as a small menu (then native): either way it opens. */
      const bool native = popups_native_count() != 0;
      ck(native || popup_regions(C) > 0,
         std::string("confirmation (Delete): opens (") +
             (native ? "a menu in Blender: native" : "a dialog: Blender's own") + ")");
      if (native) {
        native_cancel(native_region(0));
      }
      else {
        close_all_blender_popups(C);
      }
    });
    steps.push_back([before](bContext *C) {
      ck(popup_regions(C) == 0 && popups_native_count() == 0 && object_count(C) == *before &&
             dialog_dev_state() == "no alert",
         "confirmation: cancelled, it closes and nothing was deleted");
      close_all_blender_popups(C);
    });
  }
  /* A submenu Blender builds itself (Select ▸ Select All by Type, an operator's enum): it
   * opens from the native menu as a native child; cancelling it closes both, picking in it
   * runs the operator and closes both. */
  for (const bool pick : {false, true}) {
    const std::string what = pick ? "submenu, picked" : "submenu, cancelled";
    auto last = std::make_shared<const void *>(nullptr);
    steps.push_back([last](bContext *C) {
      *last = CTX_wm_manager(C)->runtime->operators.last();
      in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
        WM_menu_name_call(C, "VIEW3D_MT_select_object", wm::OpCallContext::InvokeDefault);
      });
    });
    steps.push_back([what](bContext *) {
      if (popups_native_count() != 1) {
        ck(false, what + ": the menu is shown natively");
        return;
      }
      ARegion *region = native_region(0);
      ui::Block *block = region->runtime->uiblocks.first();
      for (int64_t i = 0; block && i < block->buttons_ptrs.size(); i++) {
        const ui::Button &but = *block->buttons_ptrs[i];
        if (but.type == ui::ButtonType::Pulldown && ui::button_menutype_get(&but) == nullptr &&
            but.str.find("Type") != std::string::npos)
        {
          native_pick(region, size_t(i));
          return;
        }
      }
      ck(false, what + ": has Select All by Type (a submenu Blender builds itself)");
    });
    auto native_child = std::make_shared<bool>(false);
    steps.push_back([what, pick, native_child](bContext *C) {
      ARegion *child_region = nullptr;
      const bool child = native_submenu(&child_region);
      /* The submenu opens: natively as the menu's child, or as Blender's own (a kind of menu
       * the kit doesn't show yet; then the pointer reaches it as on the desktop). */
      *native_child = child;
      ck(child || popup_regions(C) >= 2,
         what + ": the submenu opens (" + (child ? "native" : "Blender's own") + ")");
      if (!child) {
        if (g_check_out) {
          fprintf(g_check_out, "[info] %s: Blender's own submenu, closed by its own path\n",
                  what.c_str());
        }
        close_all_blender_popups(C);
        return;
      }
      ARegion *region = child_region;
      if (!pick) {
        native_cancel(region);
        return;
      }
      ui::Block *block = region->runtime->uiblocks.first();
      for (int64_t i = 0; block && i < block->buttons_ptrs.size(); i++) {
        const ui::Button &but = *block->buttons_ptrs[i];
        if (native_is_item(but)) {
          native_pick(region, size_t(i));
          return;
        }
      }
      ck(false, what + ": the submenu has an item");
    });
    steps.push_back([what, pick, last, native_child](bContext *C) {
      ck(popup_regions(C) == 0 && popups_native_count() == 0,
         what + ": both close through Blender's return path");
      const void *now = CTX_wm_manager(C)->runtime->operators.last();
      const bool picked_native = pick && *native_child;
      ck(picked_native ? now != *last : now == *last,
         what + (picked_native ? ": the item ran its operator" : ": nothing ran"));
      close_all_blender_popups(C);
    });
  }
  settings_dialog_steps(steps, "operator dialog (Calculate Motion Paths)", [](bContext *C) {
    WM_operator_name_call(C, "OBJECT_OT_paths_calculate", wm::OpCallContext::InvokeDefault,
                          nullptr, nullptr);
  });
  search_steps(steps, "enum search (Link Objects to Scene)", [](bContext *C) {
    WM_operator_name_call(C, "OBJECT_OT_make_links_scene", wm::OpCallContext::InvokeDefault,
                          nullptr, nullptr);
  });
  /* 7–9. Pies (the puck's mode pie, Z, the view pie): the kit's pie where it can show them
   * (#supported_pie), else Blender's own; either way one opens, and closes with nothing done. */
  for (const char *pie : {"VIEW3D_MT_object_mode_pie", "VIEW3D_MT_shading_ex_pie",
                          "VIEW3D_MT_view_pie"})
  {
    pie_steps(steps, pie);
  }
  /* 10. A pointer (trackpad, Pencil hover) over and around the native menu: its moves reach
   * Blender's queue (the kit's popover only takes touches), so the hidden menu must not act on
   * them: a move away from its rectangle doesn't close it (with #BLOCK_MOVEMOUSE_QUIT, as many
   * header pull-downs have), a press on its unseen items doesn't run one (it cancels). A
   * control with the guard off shows the move does reach the close. */
  pointer_steps(steps);
  check_steps(steps, 0);
  (void)C;
}

/** \} */

}  // namespace blender::ed::sharit

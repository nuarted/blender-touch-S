/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of switching the interface the way a person does it (development:
 * `Documents/touch_style_ui_check_request`, report `Documents/run/touch_style_ui_check.txt`).
 *
 * Choosing another interface in Preferences once seemed to do nothing: its "Save and Restart"
 * confirmation opened in the main window, under the Preferences window. The scripted style test
 * never took that path (a script switches at once). This one does what a finger or a trackpad
 * does: Preferences opens, a synthetic touch lands on the Interface Style button, the confirmation
 * must show in the window the choice was made in, and a touch on "Save and Restart" (or "Cancel")
 * must switch (or leave the style as it was). Every direction is confirmed once (Classic, Classic
 * Touch and SHARiT, each to the other two), one cancel from each style, then the S app menu's
 * Interface items (main window). It ends in the style it started in.
 */

#include <cstdio>
#include <functional>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BKE_appdir.hh"
#include "BKE_context.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_fileops.hh"
#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_path_utils.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"
#include "BLI_time.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "sharit_internal.hh"

namespace blender::ed::sharit {

namespace {

FILE *g_out = nullptr;
int g_fail = 0;

void ck(const bool ok, const std::string &what)
{
  if (g_out) {
    fprintf(g_out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what.c_str());
    fflush(g_out);
  }
  g_fail += ok ? 0 : 1;
}

const char *style_name(const int style)
{
  return style == USER_INTERFACE_STYLE_CLASSIC ? "Classic Desktop" :
         style == USER_INTERFACE_STYLE_TOUCH   ? "Classic Touch" :
                                                 "SHARiT";
}

bool prefs_set_exists(const int style)
{
  const std::optional<std::string> dir = BKE_appdir_folder_id(BLENDER_USER_CONFIG, nullptr);
  if (!dir) {
    return false;
  }
  char path[FILE_MAX];
  BLI_path_join(path,
                sizeof(path),
                dir->c_str(),
                style == USER_INTERFACE_STYLE_CLASSIC ? "userpref_classic.blend" :
                style == USER_INTERFACE_STYLE_TOUCH   ? "userpref_touch.blend" :
                                                        "userpref_sharit.blend");
  return BLI_exists(path);
}

wmWindow *main_win(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  return wm ? wm->windows.first() : nullptr;
}

/** The Preferences window (iOS opens it as a window of its own, over the main one). */
wmWindow *prefs_win(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *main = main_win(C);
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (&win == main || screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype == SPACE_USERPREF) {
        return &win;
      }
    }
  }
  return nullptr;
}

/** A button's centre in window pixels. */
void button_center(const ARegion *region, const ui::Block *block, const ui::Button *but, int r_xy[2])
{
  rctf rect;
  ui::block_to_window_rctf(region, block, &rect, &but->rect);
  r_xy[0] = int(BLI_rctf_cent_x(&rect));
  r_xy[1] = int(BLI_rctf_cent_y(&rect));
}

/** Preferences' Interface Style button for `style`, in `win`. */
bool find_style_button(wmWindow *win, const int style, int r_xy[2])
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (!screen) {
    return false;
  }
  for (ScrArea &area : screen->areabase) {
    for (ARegion &region : area.regionbase) {
      for (ui::Block &block : region.runtime->uiblocks) {
        for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
          if (but->type == ui::ButtonType::Row && but->rnaprop &&
              STREQ(RNA_property_identifier(but->rnaprop), "interface_style") &&
              int(but->hardmax) == style)
          {
            button_center(&region, &block, but.get(), r_xy);
            return BLI_rcti_isect_pt_v(&region.winrct, r_xy);
          }
        }
      }
    }
  }
  return false;
}

/** A popup in `win` with a button labelled `label` (the confirmation's). */
bool find_popup_button(wmWindow *win, const char *label, int r_xy[2])
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (!screen) {
    return false;
  }
  for (ARegion &region : screen->regionbase) {
    for (ui::Block &block : region.runtime->uiblocks) {
      for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
        if (but->str == label) {
          if (r_xy) {
            button_center(&region, &block, but.get(), r_xy);
          }
          return true;
        }
      }
    }
  }
  return false;
}

int popup_count(wmWindow *win)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  return screen ? int(BLI_listbase_count(&screen->regionbase)) : 0;
}

/** Development: what the temporary regions in `win` are (the stray one in the main window). */
void describe_popups(wmWindow *win, const std::string &where)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (!screen || !g_out) {
    return;
  }
  const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
  for (ARegion &region : screen->regionbase) {
    std::string first;
    int blocks = 0;
    for (ui::Block &block : region.runtime->uiblocks) {
      blocks++;
      for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
        if (!but->str.empty()) {
          first = but->str;
          break;
        }
      }
      if (!first.empty()) {
        break;
      }
    }
    fprintf(g_out, "[info] %s: region type %d%s, %dx%d, %d blocks, first \"%s\"\n",
            where.c_str(), int(region.regiontype), &region == tooltip ? " (tooltip)" : "",
            region.winx, region.winy, blocks, first.c_str());
  }
}

void add_event(wmWindow *win, const int type, const int val, const int xy[2], const int touch)
{
  /* As GHOST's input path notes each pointer event (the "a person did it" clock). */
  WM_ios_touch_note_event(uchar(touch));
  if (type == LEFTMOUSE) {
    WM_ios_touch_note_button(uchar(touch), val == KM_PRESS);
  }
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.val = val;
  event.flag = eWM_EventFlag(0);
  event.tablet.ios_touch = uchar(touch);
  for (int i = 0; i < 2; i++) {
    event.prev_xy[i] = win->runtime->eventstate->xy[i];
    event.xy[i] = xy[i];
  }
  WM_event_add(win, &event);
  win->runtime->eventstate->xy[0] = xy[0];
  win->runtime->eventstate->xy[1] = xy[1];
}

/** A tap: a finger (it touches down there), or a trackpad pointer (it hovers there, then
 * clicks, which iOS delivers as a touch). */
void tap(wmWindow *win, const int xy[2], const bool trackpad)
{
  if (trackpad) {
    add_event(win, MOUSEMOVE, KM_NOTHING, xy, WM_IOS_TOUCH_HOVER);
  }
  else {
    add_event(win, MOUSEMOVE, KM_NOTHING, xy, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
  }
  add_event(win, LEFTMOUSE, KM_PRESS, xy, WM_IOS_TOUCH_FINGER);
  add_event(win, LEFTMOUSE, KM_RELEASE, xy, WM_IOS_TOUCH_FINGER);
}

/** Runs an operator in the main window, as its own buttons would. */
void in_main(bContext *C, const std::function<void()> &fn)
{
  wmWindow *win = main_win(C);
  CTX_wm_window_set(C, win);
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  fn();
}

void switch_now(bContext *C, const int style)
{
  /* The restart itself (as after a confirmation), from the main window: no question asked. */
  in_main(C, [&]() {
    wmOperatorType *ot = WM_operatortype_find("WM_OT_ios_switch_interface", false);
    if (!ot) {
      return;
    }
    PointerRNA ptr = WM_operator_properties_create_ptr(ot);
    RNA_enum_set(&ptr, "style", style);
    WM_operator_name_call_ptr(C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
    WM_operator_properties_free(&ptr);
  });
}

/* -------------------------------------------------------------------- */
/** Steps: each returns the seconds to wait before the next, or -1 to be asked again shortly
 * (it waits for something; after #kPollTimeout it fails and the test moves on). */

using Step = std::function<double(bContext *)>;
std::vector<Step> g_steps;
size_t g_step = 0;
double g_next = 0.0;
double g_step_start = 0.0;
constexpr double kPollTimeout = 10.0;

struct Case {
  int from;
  int to;
  bool confirm;
  bool trackpad;
};

/** The confirmation asked from Touch: the system alert shows (above every window, so over the
 * Preferences panel it was asked from), names the action, and no popup of Blender's opened; its
 * button is pressed as a tap presses it. Returns the step's wait (-1: asked again). */
double native_confirm_step(
    bContext *C, wmWindow *win, const std::string &what, const int from, const bool confirm)
{
  const std::string state = dialog_dev_state();
  if (state.rfind("alert '", 0) != 0) {
    if (BLI_time_now_seconds() - g_step_start < 3.0) {
      return -1.0;
    }
    ck(false, what + ": the confirmation shows as a system alert (" + state + ")");
    /* Fail fast and leave nothing up: another question that was in the way is cancelled, and
     * so is a popup of Blender's that asked instead (left open across the next restart, it was
     * drawn before its layout: the 27 "ui net" lines of 11-23). */
    dialog_dev_cancel_stranded();
    for (wmWindow *w : {win, main_win(C)}) {
      if (w) {
        wmWindow *before = CTX_wm_window(C);
        CTX_wm_window_set(C, w);
        popups_close_blender(C);
        CTX_wm_window_set(C, before);
      }
    }
    return 0.5;
  }
  ck(state.find("Save and Restart") != std::string::npos,
     what + ": the alert's button names the action (" + state + ")");
  ck(state.find(", top") != std::string::npos,
     what + ": the alert is the top window (over Preferences, where it was chosen)");
  ck((win == nullptr || popup_count(win) == 0) && popup_count(main_win(C)) == 0,
     what + ": no popup of Blender's opened with it");
  ck(int(U.interface_style.style) == from,
     what + ": the style waits for the answer (still " + style_name(from) + ")");
  ck(dialog_dev_press(confirm), what + (confirm ? ": Save and Restart pressed" : ": Cancel pressed"));
  return 1.0;
}

/** One choice made in Preferences, confirmed or cancelled. */
void add_prefs_case(const Case c)
{
  const std::string what = std::string(style_name(c.from)) + " -> " + style_name(c.to) +
                           (c.confirm ? "" : " (cancelled)") +
                           (c.trackpad ? ", trackpad" : ", finger");
  /* In the style it starts from (a restart without asking when it isn't). */
  g_steps.push_back([c](bContext *C) {
    if (int(U.interface_style.style) != c.from) {
      switch_now(C, c.from);
      return 4.0;
    }
    return 0.5;
  });
  /* Preferences opens (Interface section), as its menu item does. */
  g_steps.push_back([c, what](bContext *C) {
    ck(int(U.interface_style.style) == c.from,
       what + ": starts in " + style_name(c.from));
    if (!prefs_win(C)) {
      in_main(C, [&]() {
        wmOperatorType *ot = WM_operatortype_find("SCREEN_OT_userpref_show", false);
        PointerRNA ptr = WM_operator_properties_create_ptr(ot);
        RNA_enum_set_identifier(C, &ptr, "section", "INTERFACE");
        WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
        WM_operator_properties_free(&ptr);
      });
    }
    return 0.25;
  });
  /* The touch on the Interface Style button. */
  g_steps.push_back([c, what](bContext *C) {
    wmWindow *win = prefs_win(C);
    int xy[2];
    if (!win || !find_style_button(win, c.to, xy)) {
      if (BLI_time_now_seconds() - g_step_start < kPollTimeout) {
        return -1.0; /* Preferences still opening or drawing. */
      }
      ck(false, what + ": Preferences shows the Interface Style buttons");
      return 0.5;
    }
    tap(win, xy, c.trackpad);
    return 1.0;
  });
  /* The confirmation shows in the Preferences window, the style not changed yet. */
  g_steps.push_back([c, what](bContext *C) {
    wmWindow *win = prefs_win(C);
    int xy[2];
    if (c.from == USER_INTERFACE_STYLE_TOUCH) {
      /* Asked from Touch: a system alert (`sharit_dialogs.mm`), above the Preferences panel. */
      return native_confirm_step(C, win, what, c.from, c.confirm);
    }
    if (!find_popup_button(win, c.confirm ? "Save and Restart" : "Cancel", xy)) {
      if (BLI_time_now_seconds() - g_step_start < 3.0) {
        return -1.0;
      }
      ck(false,
         what + ": the confirmation shows in the Preferences window (popups there: " +
             std::to_string(popup_count(win)) + ", in the main window: " +
             std::to_string(popup_count(main_win(C))) + ")");
      return 0.5;
    }
    ck(true, what + ": the confirmation shows in the Preferences window, where it was chosen");
    ck(popup_count(main_win(C)) == 0, what + ": nothing opened under it in the main window");
    describe_popups(main_win(C), what + ": in the main window");
    ck(int(U.interface_style.style) == c.from,
       what + ": the style waits for the answer (still " + style_name(c.from) + ")");
    tap(win, xy, c.trackpad);
    return 1.0;
  });
  if (c.confirm) {
    /* Switched: Preferences closed, the new style and its preference set. */
    g_steps.push_back([c, what](bContext *C) {
      if (int(U.interface_style.style) != c.to || prefs_win(C)) {
        if (BLI_time_now_seconds() - g_step_start < kPollTimeout) {
          return -1.0;
        }
      }
      ck(int(U.interface_style.style) == c.to,
         what + ": \"Save and Restart\" switches to " + style_name(c.to) + " (style now " +
             style_name(int(U.interface_style.style)) + ")");
      ck(prefs_win(C) == nullptr, what + ": Preferences closed for the restart");
      ck(prefs_set_exists(c.to), what + ": its own preference set is there");
      return 2.0;
    });
  }
  else {
    /* Cancelled: the style as it was, shown in Preferences, which stays open. */
    g_steps.push_back([c, what](bContext *C) {
      wmWindow *win = prefs_win(C);
      int xy[2];
      ck(int(U.interface_style.style) == c.from,
         what + ": \"Cancel\" leaves the style as it was");
      ck(win && popup_count(win) == 0, what + ": the confirmation closed, Preferences still open");
      ck(win && find_style_button(win, c.from, xy),
         what + ": Preferences shows " + style_name(c.from) + " (its button still there)");
      if (win) {
        CTX_wm_window_set(C, win);
        WM_operator_name_call(C, "WM_OT_window_close", wm::OpCallContext::ExecDefault, nullptr,
                              nullptr);
        CTX_wm_window_set(C, main_win(C));
      }
      return 2.0;
    });
  }
}

/** The S app menu's Interface item (main window): asked there, then switched. */
void add_menu_case(const int from, const int to)
{
  const std::string what = std::string("S menu: ") + style_name(from) + " -> " + style_name(to);
  g_steps.push_back([from](bContext *C) {
    if (int(U.interface_style.style) != from) {
      switch_now(C, from);
      return 4.0;
    }
    return 0.5;
  });
  g_steps.push_back([to](bContext *C) {
    in_main(C, [&]() {
      /* As the menu item does (its operator, invoked: it asks). */
      WM_ios_touch_note_event(WM_IOS_TOUCH_FINGER);
      wmOperatorType *ot = WM_operatortype_find("WM_OT_ios_switch_interface", false);
      PointerRNA ptr = WM_operator_properties_create_ptr(ot);
      RNA_enum_set(&ptr, "style", to);
      WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
      WM_operator_properties_free(&ptr);
    });
    return 1.0;
  });
  g_steps.push_back([from, what](bContext *C) {
    int xy[2];
    wmWindow *win = main_win(C);
    if (from == USER_INTERFACE_STYLE_TOUCH) {
      return native_confirm_step(C, win, what, from, true);
    }
    const bool shown = find_popup_button(win, "Save and Restart", xy);
    ck(shown, what + ": the confirmation shows in the main window");
    if (shown) {
      tap(win, xy, false);
    }
    return 1.0;
  });
  g_steps.push_back([to, what](bContext *C) {
    if (int(U.interface_style.style) != to &&
        BLI_time_now_seconds() - g_step_start < kPollTimeout)
    {
      return -1.0;
    }
    ck(int(U.interface_style.style) == to, what + ": switched");
    return 2.0;
  });
}

void finish()
{
  /* No native question may outlive the check. */
  ck(!dialog_dev_cancel_stranded(), "no native question was left up by the check");
  if (g_out) {
    fprintf(g_out, "[style-ui] %s (%d failures)\n[style-ui] done\n", g_fail ? "FAIL" : "PASS",
            g_fail);
    fclose(g_out);
    g_out = nullptr;
  }
  g_steps.clear();
  g_step = 0;
}

}  // namespace

void style_check_tick(bContext *C)
{
  const double now = BLI_time_now_seconds();
  if (!g_steps.empty()) {
    if (now < g_next) {
      return;
    }
    if (g_step >= g_steps.size()) {
      finish();
      return;
    }
    const double wait = g_steps[g_step](C);
    if (wait < 0.0) {
      g_next = now + 0.25;
      return;
    }
    g_step++;
    g_step_start = now + wait;
    g_next = now + wait;
    return;
  }
  static double last = 0.0;
  if (now - last < 1.0) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_style_ui_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_out = fopen((documents_dir() + "/run/touch_style_ui_check.txt").c_str(), "w");
  g_fail = 0;
  const int start = int(U.interface_style.style);
  fprintf(g_out, "[style-ui] switching the interface as a person does (starting in %s)\n",
          style_name(start));
  const int T = USER_INTERFACE_STYLE_TOUCH, K = USER_INTERFACE_STYLE_CLASSIC,
            N = USER_INTERFACE_STYLE_NATIVE_IOS;
  /* Every direction confirmed once, one cancel from each style, finger and trackpad taking
   * turns; each case starts where the one before ended. */
  const Case cases[] = {
      {T, K, true, false},
      {K, N, false, true},
      {K, N, true, false},
      {N, T, false, false},
      {N, T, true, true},
      {T, N, false, true},
      {T, N, true, false},
      {N, K, true, true},
      {K, T, true, false},
  };
  for (const Case &c : cases) {
    add_prefs_case(c);
  }
  add_menu_case(T, K);
  add_menu_case(K, T);
  /* Back to the style it started in. */
  g_steps.push_back([start](bContext *C) {
    if (int(U.interface_style.style) != start) {
      switch_now(C, start);
      return 4.0;
    }
    return 0.0;
  });
  g_steps.push_back([start](bContext *) {
    ck(int(U.interface_style.style) == start,
       std::string("ends in the style it started in (") + style_name(start) + ")");
    return 0.0;
  });
  g_step = 0;
  g_next = now;
  g_step_start = now;
}

}  // namespace blender::ed::sharit

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: Blender's own number fields (Preferences, Blender's panels, popups and
 * dialogs) typed with the native number pad (`SharitNumberPad.java`) instead of the platform
 * keyboard, as the iPad's `sharit_number_pad.mm` does with `SKNumberPad`.
 *
 * - Blender -> Java: `numpad\t<x>\t<y>\t<w>\t<h>\t<label>\t<text>` when a number field's text
 *   edit begins (the field's rectangle in window pixels, top-left origin); `numpad_close` when it
 *   ends on Blender's side first.
 * - Java -> Blender: `numpad\t1\t<text>` (Done or a tap outside: the field's text becomes
 *   `<text>`, then Return applies it, so units and expressions are Blender's) or `numpad\t0`
 *   (Cancel: Escape restores the value).
 */

#include <cstring>
#include <string>

#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_context.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_types.hh"

#include "interface_intern.hh"

#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "sharit_internal.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* The field the pad types into: compared, and read only once found active in its region. */
static ui::Button *g_but = nullptr;
static ARegion *g_region = nullptr;
static wmWindow *g_win = nullptr;
static char *g_str = nullptr;
static size_t g_maxncpy = 0;

static std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

/** Whether `region` is still one of the window's (an area's or the screen's own, popups). */
static bool region_alive(wmWindow *win, const ARegion *region)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr || region == nullptr) {
    return false;
  }
  for (ARegion &r : screen->regionbase) {
    if (&r == region) {
      return true;
    }
  }
  for (ScrArea &area : screen->areabase) {
    for (ARegion &r : area.regionbase) {
      if (&r == region) {
        return true;
      }
    }
  }
  return false;
}

static void add_key(wmWindow *win, const wmEventType type)
{
  wmEvent event = *win->runtime->eventstate;
  event.type = type;
  event.val = KM_PRESS;
  event.flag = eWM_EventFlag(0);
  event.modifier = wmEventModifierFlag(0);
  event.custom = 0;
  event.customdata = nullptr;
  event.customdata_free = false;
  event.utf8_buf[0] = '\0';
  WM_event_add(win, &event);
  event.val = KM_RELEASE;
  WM_event_add(win, &event);
}

bool number_pad_begin(bContext *C,
                      ARegion *region,
                      ui::Button *but,
                      char *edit_string,
                      const size_t maxncpy)
{
  if (U.interface_style.style != USER_INTERFACE_STYLE_TOUCH || !frame_active() ||
      region == nullptr || but == nullptr || edit_string == nullptr || maxncpy == 0)
  {
    return false;
  }
  wmWindow *win = CTX_wm_window(C);
  if (win == nullptr) {
    return false;
  }
  rcti rect;
  ui::button_to_pixelrect(&rect, region, but->block, but);
  const int height = WM_window_native_pixel_y(win);
  const int x = rect.xmin + region->winrct.xmin;
  const int y = height - (rect.ymax + region->winrct.ymin);
  std::string label = but->str.substr(0, but->str.find(UI_SEP_CHAR));
  if (label.empty() && but->rnaprop) {
    label = RNA_property_ui_name(but->rnaprop);
  }
  if (but->rnaprop && RNA_property_array_check(but->rnaprop) && but->rnaindex >= 0) {
    const char item = RNA_property_array_item_char(but->rnaprop, but->rnaindex);
    if (item != '\0' && label.size() <= 1) {
      label = std::string(RNA_property_ui_name(but->rnaprop)) + " " + item;
    }
  }
  g_but = but;
  g_region = region;
  g_win = win;
  g_str = edit_string;
  g_maxncpy = maxncpy;
  const std::string out = "numpad\t" + std::to_string(x) + "\t" + std::to_string(y) + "\t" +
                          std::to_string(BLI_rcti_size_x(&rect)) + "\t" +
                          std::to_string(BLI_rcti_size_y(&rect)) + "\t" + clean(label) + "\t" +
                          clean(edit_string);
  GHOST_android_sharit_ui(out.c_str());
  return true;
}

void number_pad_end(const ui::Button *but)
{
  if (g_but == nullptr || g_but != but) {
    return;
  }
  g_but = nullptr;
  GHOST_android_sharit_ui("numpad_close");
}

bool numpad_command(bContext * /*C*/, const std::string &command)
{
  if (command.rfind("numpad\t", 0) != 0) {
    return false;
  }
  const bool apply = command.size() > 7 && command[7] == '1';
  const std::string text = command.size() > 9 ? command.substr(9) : std::string();
  ui::Button *but = g_but;
  wmWindow *win = g_win;
  g_but = nullptr;
  if (but == nullptr || !region_alive(win, g_region) ||
      ui::region_find_active_but(g_region) != but || but->editstr != g_str)
  {
    return true; /* The edit ended on Blender's side already. */
  }
  if (apply) {
    BLI_strncpy(g_str, text.c_str(), g_maxncpy);
    const int len = int(strlen(g_str));
    but->pos = len;
    but->selsta = len;
    but->selend = len;
    add_key(win, EVT_RETKEY);
  }
  else {
    add_key(win, EVT_ESCKEY);
  }
  return true;
}

}  // namespace blender::ed::sharit::android

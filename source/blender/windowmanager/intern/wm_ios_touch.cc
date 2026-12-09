/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * Classic interface on iOS: what kind of input is in use (finger, Apple Pencil, hovering
 * pointer), so the interface can be touch-friendly (bigger hit areas, a press highlight, no
 * stale hover after a finger lifts, a lift effect under a hovering pointer) without changing
 * what anything does. SHARiT's native interface is left alone.
 */

#if (WITH_APPLE_CROSSPLATFORM)

#  include "DNA_userdef_types.h"

#  include "BLI_time.hh"

#  include "GHOST_Types.hh"

#  include "WM_api.hh"
#  include "WM_types.hh"

extern "C" void GHOST_iosHaptic(int kind);
extern "C" void GHOST_iosTouchLog(const char *what);

namespace blender {

static unsigned char g_last_ios_touch = 0;
static double g_last_input_time = 0.0;
/** The last press: a finger down, a mouse or trackpad click (not a pointer that only moved). */
static double g_last_press_time = 0.0;
static bool g_finger_down = false;

bool WM_ios_classic_active()
{
  return U.interface_style.style != USER_INTERFACE_STYLE_NATIVE_IOS;
}

bool WM_ios_touch_ux()
{
  return WM_ios_classic_active();
}

void WM_ios_touch_note_event(const unsigned char ios_touch)
{
  g_last_ios_touch = ios_touch;
  g_last_input_time = BLI_time_now_seconds();
  if (ios_touch & GHOST_kIOSTouchContact) {
    g_last_press_time = g_last_input_time;
    g_finger_down = true;
    if (WM_ios_touch_ux()) {
      /* Redraw at once: the control or editor edge under the finger shows it's touched. */
      WM_main_add_notifier(NC_WINDOW, nullptr);
    }
  }
}

void WM_ios_touch_note_button(const unsigned char ios_touch, const bool press)
{
  if (press) {
    g_last_press_time = BLI_time_now_seconds();
  }
  if (ios_touch & GHOST_kIOSTouchFinger) {
    const bool was_down = g_finger_down;
    g_finger_down = press;
    if (was_down && !press && WM_ios_touch_ux()) {
      /* Redraw so the control the finger lifted from stops looking pressed (the cursor stays
       * over it, as a finger can't hover). */
      WM_main_add_notifier(NC_WINDOW, nullptr);
    }
  }
  else if (!press) {
    g_finger_down = false;
  }
}

double WM_ios_touch_last_input_time()
{
  return g_last_input_time;
}

double WM_ios_touch_last_press_time()
{
  return g_last_press_time;
}

unsigned char WM_ios_touch_last_flags()
{
  return g_last_ios_touch;
}

bool WM_ios_touch_last_is_finger()
{
  return (g_last_ios_touch & GHOST_kIOSTouchFinger) != 0;
}

bool WM_ios_touch_finger_down()
{
  return g_finger_down;
}

bool WM_ios_touch_last_is_hover()
{
  return (g_last_ios_touch & GHOST_kIOSTouchHover) != 0;
}

void WM_ios_haptic(const int kind)
{
  /* Reaches the Apple Pencil Pro and a trackpad; a finger feels nothing (no haptic motor). */
  if (WM_ios_touch_ux()) {
    GHOST_iosHaptic(kind);
  }
}

void WM_ios_touch_log(const char *what)
{
  GHOST_iosTouchLog(what);
}

float WM_ios_touch_target_px()
{
  /* iPads draw two pixels per point. */
  return 44.0f * 2.0f;
}

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */

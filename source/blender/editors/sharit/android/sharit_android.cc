/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: Blender's half of the native controls.
 *
 * The iPad build draws its controls with UIKit (`sharit_tool_bar.mm` and friends). On Android the
 * controls are Java views in BlenderActivity (`SharitTouchUi.java`), and the two halves talk in
 * short text messages:
 *
 * - Blender -> Java, through #GHOST_android_sharit_ui: `bar` followed by the running tool's rows
 *   (one entry a line, tab separated), or `bar_hide`.
 * - Java -> Blender, through `nativeSharitCommand` (any thread): `key <type> <press> <release>
 *   <modifier>`; queued and run inside Blender's loop by #tick.
 *
 * What a row is and what a key does is decided by the same code as on the iPad
 * (`sharit_running_tool.cc`): only the drawing is Android's own.
 */

#include <deque>
#include <mutex>
#include <sstream>
#include <string>

#include <jni.h>

#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_wm_runtime.hh"

#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_types.hh"

#include "DNA_userdef_types.h"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "sharit_internal.hh"
#include "ED_sharit_running_tool.hh"

/* GHOST_SystemAndroid.cc: calls BlenderActivity.sharitUi(String) on Blender's thread. */
extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* sharit_android_panels.cc: the Properties tabs as native rows. */
bool panels_command(bContext *C, const std::string &command);
bool prefs_command(bContext *C, const std::string &command);
void panels_tick(bContext *C);

/* -------------------------------------------------------------------- */
/** \name Commands from Java
 * \{ */

static std::mutex g_queue_mutex;
static std::deque<std::string> g_queue;

static void queue_push(std::string command)
{
  std::lock_guard<std::mutex> lock(g_queue_mutex);
  g_queue.push_back(std::move(command));
}

static bool queue_pop(std::string &r_command)
{
  std::lock_guard<std::mutex> lock(g_queue_mutex);
  if (g_queue.empty()) {
    return false;
  }
  r_command = std::move(g_queue.front());
  g_queue.pop_front();
  return true;
}

/** As the iPad's #WM_ios_input_send_key: the event a keyboard's key would make. A modifier key
 * stays down in the window's event state between its press and its release. */
static void send_key(wmWindow *win, const short type, const bool press, const uint8_t modifier)
{
  if (win == nullptr || win->runtime == nullptr || win->runtime->eventstate == nullptr) {
    return;
  }
  wmEvent *state = win->runtime->eventstate;
  uint8_t own = 0;
  switch (type) {
    case EVT_LEFTSHIFTKEY:
    case EVT_RIGHTSHIFTKEY:
      own = KM_SHIFT;
      break;
    case EVT_LEFTCTRLKEY:
    case EVT_RIGHTCTRLKEY:
      own = KM_CTRL;
      break;
    case EVT_LEFTALTKEY:
    case EVT_RIGHTALTKEY:
      own = KM_ALT;
      break;
    default:
      break;
  }
  if (own) {
    state->modifier = wmEventModifierFlag(press ? (uint8_t(state->modifier) | own) :
                                                  (uint8_t(state->modifier) & ~own));
  }
  wmEvent event = *state;
  event.type = wmEventType(type);
  event.val = press ? KM_PRESS : KM_RELEASE;
  event.flag = eWM_EventFlag(0);
  event.modifier = wmEventModifierFlag(uint8_t(state->modifier) | modifier);
  event.utf8_buf[0] = '\0';
  event.customdata = nullptr;
  event.customdata_free = false;
  event.prev_xy[0] = event.xy[0];
  event.prev_xy[1] = event.xy[1];
  WM_event_add(win, &event);
}

/* -------------------------------------------------------------------- */
/** \name The puck's modifier keys
 *
 * As the iPad's puck (`SKModifiers`): a tap latches a key for the next touch (it lets go when
 * that touch ends), a double tap locks it until tapped again, a hold works like holding the key.
 * Blender sees one press when a key turns on and one release when it turns off.
 * \{ */

enum { MOD_SHIFT = 1, MOD_CTRL = 2, MOD_ALT = 4 };

static int g_latched = 0, g_locked = 0, g_held = 0;
/** The controller's D-pad holding keys (sharit_android_gamepad.cc). */
static int g_pad_held = 0;
/** The keys Blender was last told are down. */
static int g_sent = 0;
/** A latched key waits for a touch to start, then for it to end. */
static bool g_latch_touch_seen = false;

/* GHOST_SystemAndroid.cc: fingers on Blender's window now. */
extern "C" int GHOST_android_touch_count();

static short mod_type(const int bit)
{
  switch (bit) {
    case MOD_SHIFT:
      return EVT_LEFTSHIFTKEY;
    case MOD_CTRL:
      return EVT_LEFTCTRLKEY;
    case MOD_ALT:
      return EVT_LEFTALTKEY;
  }
  return 0;
}

static void mods_sync(wmWindow *win)
{
  const int want = g_latched | g_locked | g_held | g_pad_held;
  for (const int bit : {MOD_SHIFT, MOD_CTRL, MOD_ALT}) {
    if ((want & bit) && !(g_sent & bit)) {
      send_key(win, mod_type(bit), true, 0);
    }
    else if (!(want & bit) && (g_sent & bit)) {
      send_key(win, mod_type(bit), false, 0);
    }
  }
  if (want != g_sent) {
    g_sent = want;
    WM_event_add_mousemove(win);
  }
  static std::string told;
  const std::string now = "mods " + std::to_string(g_latched) + " " + std::to_string(g_locked) +
                          " " + std::to_string(g_held);
  if (now != told) {
    told = now;
    GHOST_android_sharit_ui(now.c_str());
  }
}

/** A latched key lets go when the next touch on Blender's window ends. */
static void mods_tick(wmWindow *win)
{
  if (g_latched) {
    const int fingers = GHOST_android_touch_count();
    if (fingers > 0) {
      g_latch_touch_seen = true;
    }
    else if (g_latch_touch_seen) {
      g_latched = 0;
      g_latch_touch_seen = false;
    }
  }
  mods_sync(win);
}

void gamepad_modifiers_set(const int bits)
{
  g_pad_held = bits & (MOD_SHIFT | MOD_CTRL | MOD_ALT);
}

void gamepad_key_tap(const bool confirm)
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  if (win == nullptr) {
    return;
  }
  /* As the bar's Confirm and Cancel: Return and Escape, so what they do is the tool's own. */
  const short type = confirm ? EVT_RETKEY : EVT_ESCKEY;
  send_key(win, type, true, 0);
  send_key(win, type, false, 0);
  WM_event_add_mousemove(win);
}

static void mod_command(const std::string &how, const int bit, const int value)
{
  if (how == "tap") {
    if ((g_latched | g_locked) & bit) {
      g_latched &= ~bit;
      g_locked &= ~bit;
    }
    else {
      g_latched |= bit;
      g_latch_touch_seen = GHOST_android_touch_count() > 0;
    }
  }
  else if (how == "lock") {
    g_latched &= ~bit;
    g_locked |= bit;
  }
  else if (how == "hold") {
    g_held = value ? (g_held | bit) : (g_held & ~bit);
  }
  else if (how == "clear") {
    g_latched = g_locked = g_held = 0;
  }
}

/** \} */

static void run_command(bContext *C, const std::string &command)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  if (win == nullptr) {
    return;
  }
  if (popups_command(C, command)) {
    return;
  }
  if (outliner_command(C, command)) {
    return;
  }
  if (panels_command(C, command)) {
    return;
  }
  if (editors_command(C, command)) {
    return;
  }
  if (numpad_command(C, command)) {
    return;
  }
  if (prefs_command(C, command)) {
    return;
  }
  if (welcome_command(C, command)) {
    return;
  }
  if (gamepad_command(C, command)) {
    return;
  }
  if (axis_command(C, command)) {
    return;
  }
  if (brushpie_command(C, command)) {
    return;
  }
  if (nodes_command(C, command)) {
    return;
  }
  if (channels_command(C, command)) {
    return;
  }
  if (strip_command(C, command)) {
    return;
  }
  if (files_command(C, command)) {
    return;
  }
  if (shelf_command(C, command)) {
    return;
  }
  std::istringstream in(command);
  std::string verb;
  in >> verb;
  if (verb == "confirm" || verb == "cancel") {
    /* As the iPad's bar: Return and Escape, so what they do is the tool's own. */
    const short type = (verb == "confirm") ? EVT_RETKEY : EVT_ESCKEY;
    send_key(win, type, true, 0);
    send_key(win, type, false, 0);
    WM_event_add_mousemove(win);
    return;
  }
  if (verb == "frame") {
    /* "frame <on> <pixels per dp>": Classic Touch's screen frame (the main 3D view fills the
     * window; Blender's header, toolbar and status bar give way to the native controls). */
    int on = 0;
    float density = 0.0f;
    in >> on >> density;
    frame_set_pixels_per_point(density);
    const eUserDef_InterfaceStyle style = on ? USER_INTERFACE_STYLE_TOUCH :
                                               USER_INTERFACE_STYLE_CLASSIC;
    if (U.interface_style.style != style) {
      U.interface_style.style = style;
      WM_main_add_notifier(NC_WINDOW, nullptr);
      if (bScreen *screen = WM_window_get_active_screen(win)) {
        ED_screen_areas_iter (win, screen, area) {
          ED_area_tag_redraw(area);
        }
        screen->do_refresh = true;
      }
    }
    return;
  }
  if (verb == "dock" || verb == "drawer") {
    /* "dock outliner|properties" or "drawer": the frame's dock part or drawer opened or closed
     * (Blender's own editors, laid out by the frame). */
    std::string part;
    in >> part;
    if (verb == "drawer") {
      if (frame_drawer_open()) {
        frame_drawer_set(false);
      }
      else {
        drawer_ensure(C); /* (Opens the drawer on the editor it makes.) */
        frame_drawer_set(true);
      }
    }
    else {
      const int spacetype = part == "properties" ? SPACE_PROPERTIES : SPACE_OUTLINER;
      if (spacetype == SPACE_OUTLINER && !frame_dock_part_open(spacetype)) {
        dock_editor_ensure(C, spacetype);
      }
      frame_dock_part_set(spacetype, !frame_dock_part_open(spacetype));
    }
    if (bScreen *screen = WM_window_get_active_screen(win)) {
      screen->do_refresh = true;
    }
    WM_event_add_notifier_ex(CTX_wm_manager(C), win, NC_SCREEN | NA_EDITED, nullptr);
    return;
  }
  if (verb == "chrome") {
    /* "chrome <top> <left> <right x>" in dp from the window's top left (0: none). */
    float top = 0.0f, left = 0.0f, right = 0.0f;
    in >> top >> left >> right;
    frame_set_chrome(top, left, right);
    frame_set_dock_bounds(top + 8.0f, right - 8.0f);
    if (bScreen *screen = WM_window_get_active_screen(win)) {
      screen->do_refresh = true;
    }
    return;
  }
  if (verb == "mod") {
    /* `mod tap|lock|hold|clear <bit> [<on>]` */
    std::string how;
    int bit = 0, value = 0;
    in >> how >> bit >> value;
    mod_command(how, bit, value);
    mods_sync(win);
    return;
  }
  if (verb == "quick") {
    /* The puck's Quick Menu key: a tap is Quick Favorites (Q), a hold the mode pie (Ctrl Tab),
     * as Blender's keymap has them. */
    std::string how;
    in >> how;
    if (how == "tap") {
      send_key(win, EVT_QKEY, true, 0);
      send_key(win, EVT_QKEY, false, 0);
    }
    else {
      send_key(win, EVT_TABKEY, true, KM_CTRL);
      send_key(win, EVT_TABKEY, false, KM_CTRL);
    }
    return;
  }
  if (verb == "key") {
    int type = 0, press = 0, release = 0, modifier = 0;
    in >> type >> press >> release >> modifier;
    if (type <= 0) {
      return;
    }
    if (press) {
      send_key(win, short(type), true, uint8_t(modifier));
    }
    if (release && !ISMOUSE_WHEEL(type)) {
      send_key(win, short(type), false, uint8_t(modifier));
    }
    WM_event_add_mousemove(win);
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The running tool's bar
 * \{ */

static std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n') {
      c = ' ';
    }
  }
  return text;
}

/** The bar's message: what Java needs to draw it, and what changes it. */
static std::string bar_message(const running_tool::Tool &tool)
{
  if (tool.kind == running_tool::Kind::None && tool.entries.is_empty()) {
    return "";
  }
  std::ostringstream out;
  out << "bar\t" << clean(tool.idname) << "\t" << int(tool.kind) << "\n";
  for (const running_tool::Entry &entry : tool.entries) {
    out << int(entry.kind) << "\t" << (entry.on ? 1 : 0) << "\t" << entry.type << "\t"
        << entry.type_down << "\t" << int(entry.modifier) << "\t" << clean(entry.label) << "\n";
  }
  return out.str();
}

static void bar_tick(bContext *C)
{
  static std::string shown;
  wmWindowManager *wm = CTX_wm_manager(C);
  const wmWindow *win = wm ? static_cast<const wmWindow *>(wm->windows.first()) : nullptr;
  const running_tool::Tool tool = running_tool::read(C, win);
  const std::string now = bar_message(tool);
  if (now == shown) {
    return;
  }
  shown = now;
  GHOST_android_sharit_ui(now.empty() ? "bar_hide" : now.c_str());
}

/** \} */

static bool g_enabled = true;

bool touch_bar_enabled()
{
  return g_enabled;
}

void tick(bContext *C)
{
  frame_register();
  frame_tick();
  popups_tick(C);
  std::string command;
  while (queue_pop(command)) {
    run_command(C, command);
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  if (win) {
    mods_tick(win);
  }
  bar_tick(C);
  panels_tick(C);
  shelf_tick(C);
  drag_tick(C);
  view_text_tick();
  pane_bar_tick(C);
  strip_tick(C);
  channels_tick(C);
  nodes_tick(C);
  gamepad_tick(C);
  axis_tick(C);
  brushpie_tick(C);
}

}  // namespace blender::ed::sharit::android

/* Java -> Blender, from any thread (BlenderActivity's UI thread). */
extern "C" JNIEXPORT void JNICALL Java_org_blender_blender_BlenderActivity_nativeSharitCommand(
    JNIEnv *env, jobject /*thiz*/, jstring command)
{
  if (command == nullptr) {
    return;
  }
  const char *utf = env->GetStringUTFChars(command, nullptr);
  if (utf) {
    blender::ed::sharit::android::queue_push(utf);
    env->ReleaseStringUTFChars(command, utf);
  }
}

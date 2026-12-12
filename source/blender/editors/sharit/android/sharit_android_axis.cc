/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the axis puck (-=S=- beta 1.04, `wm_ios_native_ui.cc`, "The axis
 * puck"). While a Move / Rotate / Scale / Transform runs in the main window, Java shows a second
 * puck: up Z, right Y, down X, left Frame, the middle Confirm. Its keys do what Blender's own keys
 * do there: the key the Transform Modal Map binds to AXIS_X / AXIS_Y / AXIS_Z is put in the
 * window's queue, so the same axis again goes to the next orientation, then off. Frame centres the
 * selection with room around it (#ED_view3d_ios_frame_selected_padded) while the transform is
 * held, then re-bases it on the finger where it is.
 *
 * Blender -> Java, when it changes: `axis\t<running>\t<axis>\t<orientation>\t<is_2d>\t<rgb>x3`.
 * Java -> Blender: `axis key <0..4>` (X, Y, Z, Snap held, Snap let go), `axis frame`.
 */

#include <android/log.h>
#include <cstdio>
#include <sstream>
#include <string>

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_listbase.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_wm_runtime.hh"

#include "RNA_access.hh"

#include "ED_sharit_android.hh"
#include "ED_transform.hh"
#include "ED_view3d.hh"

#include "UI_resources.hh"

#include "WM_api.hh"
#include "WM_keymap.hh"
#include "WM_types.hh"

#include "wm_event_system.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* `sharit_android.cc`: Return or Escape, as the running tool's bar sends them. */
void gamepad_key_tap(bool confirm);

/** How much of the view's shorter side Frame gives the selection's box (the iPad's 58%). */
static constexpr float k_frame_fill = 0.58f;

static float g_frame_request = -1.0f;
static bool g_framing = false;

static wmWindow *main_window()
{
  wmWindowManager *wm = G_MAIN ? G_MAIN->wm.first() : nullptr;
  return wm ? wm->windows.first() : nullptr;
}

/** The transform running in `win` that takes axis locks (its state), or null. */
static wmOperator *axis_transform(wmWindow *win, transform::IOSTransformState *r_state)
{
  if (win == nullptr || win->runtime == nullptr) {
    return nullptr;
  }
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    wmOperator *op = reinterpret_cast<wmEventHandler_Op &>(handler).op;
    if (op && transform::ios_transform_state(op, r_state)) {
      return op;
    }
  }
  return nullptr;
}

/** The key the Transform Modal Map binds to `what` (0..2 the axes, 3/4 Snap's press/release),
 * put in the window's queue. */
static bool axis_key(const int what)
{
  static const char *const names[5] = {
      "AXIS_X", "AXIS_Y", "AXIS_Z", "SNAP_INV_ON", "SNAP_INV_OFF"};
  if (what < 0 || what > 4 || G_MAIN == nullptr) {
    return false;
  }
  wmWindowManager *wm = G_MAIN->wm.first();
  wmWindow *win = main_window();
  transform::IOSTransformState state;
  wmOperator *op = axis_transform(win, &state);
  if (op == nullptr) {
    return false;
  }
  wmOperator *top = (op->type->flag & OPTYPE_MACRO) && op->opm ? op->opm : op;
  wmKeyMap *keymap = top->type->modalkeymap ? WM_keymap_active(wm, top->type->modalkeymap) :
                                              nullptr;
  int value = 0;
  if (keymap == nullptr || keymap->modal_items == nullptr ||
      !RNA_enum_value_from_id(
          static_cast<const EnumPropertyItem *>(keymap->modal_items), names[what], &value))
  {
    return false;
  }
  for (wmKeyMapItem &kmi_ref : keymap->items) {
    wmKeyMapItem *kmi = &kmi_ref;
    if ((kmi->flag & KMI_INACTIVE) || kmi->propvalue != value || !ISKEYBOARD(kmi->type) ||
        !ELEM(kmi->val, KM_PRESS, KM_RELEASE))
    {
      continue;
    }
    wmEvent event = *win->runtime->eventstate;
    event.type = wmEventType(kmi->type);
    event.val = kmi->val;
    event.flag = eWM_EventFlag(0);
    /* What the item asks held (nothing for "any"): the puck's Shift held must not make X a
     * plane lock. */
    int modifier = 0;
    modifier |= kmi->shift == KM_MOD_HELD ? KM_SHIFT : 0;
    modifier |= kmi->ctrl == KM_MOD_HELD ? KM_CTRL : 0;
    modifier |= kmi->alt == KM_MOD_HELD ? KM_ALT : 0;
    modifier |= kmi->oskey == KM_MOD_HELD ? KM_OSKEY : 0;
    modifier |= kmi->hyper == KM_MOD_HELD ? KM_HYPER : 0;
    event.modifier = wmEventModifierFlag(modifier);
    event.utf8_buf[0] = '\0';
    event.customdata = nullptr;
    event.customdata_free = false;
    event.prev_xy[0] = event.xy[0];
    event.prev_xy[1] = event.xy[1];
    __android_log_print(ANDROID_LOG_INFO, "SharitAxis", "key %d -> type %d val %d mod %d", what,
                        int(kmi->type), int(kmi->val), modifier);
    WM_event_add(win, &event);
    if (kmi->val == KM_PRESS && what < 3) {
      event.val = KM_RELEASE;
      WM_event_add(win, &event);
    }
    return true;
  }
  return false;
}

/** The Frame key, on the main loop (see the iPad's #axis_puck_frame_tick). */
static void axis_frame_tick(bContext *C, wmWindow *win, wmOperator *op)
{
  const float fill = g_frame_request;
  g_frame_request = -1.0f;
  ScrArea *area = nullptr;
  ARegion *region = op ? transform::ios_transform_region(op, &area) : nullptr;
  if (area == nullptr || region == nullptr || region->regiondata == nullptr) {
    g_framing = false;
    return;
  }
  const int mval[2] = {win->runtime->eventstate->xy[0] - region->winrct.xmin,
                       win->runtime->eventstate->xy[1] - region->winrct.ymin};
  if (fill >= 0.0f && !g_framing) {
    wmWindow *win_prev = CTX_wm_window(C);
    ScrArea *area_prev = CTX_wm_area(C);
    ARegion *region_prev = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
    transform::ios_transform_frame_hold(op);
    g_framing = ED_view3d_ios_frame_selected_padded(C, area, region, fill);
    CTX_wm_window_set(C, win_prev);
    CTX_wm_area_set(C, area_prev);
    CTX_wm_region_set(C, region_prev);
    if (!g_framing) {
      transform::ios_transform_frame_release(op, mval);
      return;
    }
  }
  if (!g_framing) {
    return;
  }
  const RegionView3D *rv3d = static_cast<const RegionView3D *>(region->regiondata);
  if (rv3d->sms != nullptr) {
    return; /* Still framing: the transform held. */
  }
  g_framing = false;
  transform::ios_transform_frame_release(op, mval);
}

/** -=S=- 1.04: Touch mode (fingers work) or Pencil mode (Preferences > Input > Work with),
 * told to Java's top-row button when it changes. */
static void work_with_tick()
{
  static int told = -1;
  const int pencil = U.interface_style.work_with == USER_WORK_WITH_PENCIL ? 1 : 0;
  const int puck = (U.interface_style.flag & USER_INTERFACE_STYLE_HIDE_PUCK) ? 1 : 0;
  const int undo = (U.interface_style.flag & USER_INTERFACE_STYLE_HIDE_UNDO_REDO) ? 1 : 0;
  const int now = pencil | (puck << 1) | (undo << 2);
  if (now != told) {
    told = now;
    char buf[32];
    std::snprintf(buf, sizeof(buf), "workwith\t%d\t%d\t%d", pencil, puck, undo);
    GHOST_android_sharit_ui(buf);
  }
}

void axis_tick(bContext *C)
{
  work_with_tick();
  static std::string told;
  wmWindow *win = main_window();
  transform::IOSTransformState state;
  wmOperator *op = axis_transform(win, &state);
  if (g_frame_request >= 0.0f || g_framing) {
    axis_frame_tick(C, win, op);
    if (op) {
      transform::ios_transform_state(op, &state);
    }
  }
  std::ostringstream out;
  out << "axis\t" << (op ? 1 : 0);
  if (op) {
    out << "\t" << state.axis << "\t" << state.orientation << "\t" << (state.is_2d ? 1 : 0);
    const int ids[3] = {TH_AXIS_X, TH_AXIS_Y, TH_AXIS_Z};
    for (int i = 0; i < 3; i++) {
      float rgb[3];
      ui::theme::get_color_3fv(ids[i], rgb);
      char hex[8];
      std::snprintf(hex,
                    sizeof(hex),
                    "%02x%02x%02x",
                    int(rgb[0] * 255.0f + 0.5f),
                    int(rgb[1] * 255.0f + 0.5f),
                    int(rgb[2] * 255.0f + 0.5f));
      out << "\t" << hex;
    }
  }
  const std::string now = out.str();
  if (now != told) {
    told = now;
    GHOST_android_sharit_ui(now.c_str());
  }
}

bool axis_command(bContext * /*C*/, const std::string &command)
{
  std::istringstream in(command);
  std::string verb, what;
  in >> verb >> what;
  if (verb == "workwith") {
    /* `workwith fingers|pencil`: the top row's mode button. */
    const eUserDef_WorkWith want = what == "pencil" ? USER_WORK_WITH_PENCIL :
                                                        USER_WORK_WITH_FINGERS;
    if (U.interface_style.work_with != want) {
      U.interface_style.work_with = want;
      U.runtime.is_dirty = true;
    }
    return true;
  }
  if (verb != "axis") {
    return false;
  }
  __android_log_print(ANDROID_LOG_INFO, "SharitAxis", "%s", command.c_str());
  if (what == "key") {
    int n = -1;
    in >> n;
    axis_key(n);
  }
  else if (what == "confirm") {
    /* The middle: Return, as the bar's Confirm (the tool's own confirm). */
    gamepad_key_tap(true);
  }
  else if (what == "frame") {
    transform::IOSTransformState state;
    if (axis_transform(main_window(), &state)) {
      g_frame_request = k_frame_fill;
    }
  }
  return true;
}

}  // namespace blender::ed::sharit::android

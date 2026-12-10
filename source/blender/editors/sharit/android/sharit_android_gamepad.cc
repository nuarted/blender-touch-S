/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: gamepad navigation, as the iPad's (`wm_ios_native_ui.cc`, "Gamepad
 * Navigation"). Java reads the controller (SharitPadInput.java) and sends its state as
 * `pad\t<buttons>\t<lx>\t<ly>\t<rx>\t<ry>\t<lt>\t<rt>`, again and again while a stick is off
 * centre; each turn of the main loop drives the largest 3D Viewport from the last state:
 *
 * - Right stick: orbit around the selection, like a third-person game camera.
 * - Left stick: move the view (the sticks swapped from the iPad's, at the user's request).
 * - Select (-): frame the selection (View Selected, or View All with nothing selected).
 * - D-pad up / right / down: hold Shift / Ctrl / Alt; D-pad left: Quick Favorites.
 * - L1: vertex, L1 + L2: edge, L2: face (meshes in Object or Edit Mode).
 * - A: confirm (Return), B: cancel (Escape).
 *
 * Settings: Preferences > Navigation > Gamepad (`U.gamepad_navigation`).
 */

#include <algorithm>
#include <cmath>
#include <optional>
#include <sstream>
#include <string>

#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_bounds_types.hh"
#include "BLI_listbase.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_matrix_c.hh"
#include "BLI_math_rotation_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_math_vector_c.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_time.hh"

#include "BKE_context.hh"
#include "BKE_editmesh.hh"
#include "BKE_global.hh"
#include "BKE_layer.hh"
#include "BKE_main.hh"
#include "BKE_object.hh"
#include "BKE_screen.hh"

#include "bmesh.hh"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"

/* GHOST_SystemAndroid.cc: the controller's sticks and triggers (lx, ly, rx, ry, lt, rt) and its
 * hat as D-pad bits; NativeActivity hands that motion to native code, not to Java. */
extern "C" void GHOST_android_pad_axes(float r_axes[6], uint32_t *r_hat);

namespace blender::ed::sharit {

namespace android {

/* sharit_android.cc: the D-pad's held modifier keys (Shift 1, Ctrl 2, Alt 4). */
void gamepad_modifiers_set(int bits);
/* sharit_android.cc: Return (confirm) or Escape, as the bar's buttons. */
void gamepad_key_tap(bool confirm);

namespace {

/* #GHOST_TGamepadButton's bits (Java sends the same). */
enum : uint32_t {
  PAD_UP = 1 << 0,
  PAD_DOWN = 1 << 1,
  PAD_LEFT = 1 << 2,
  PAD_RIGHT = 1 << 3,
  PAD_A = 1 << 4,
  PAD_B = 1 << 5,
  PAD_L1 = 1 << 8,
  PAD_SELECT = 1 << 12,
};

struct PadState {
  bool connected = false;
  uint32_t buttons = 0;
  float left_x = 0.0f, left_y = 0.0f, right_x = 0.0f, right_y = 0.0f;
  float left_trigger = 0.0f, right_trigger = 0.0f;
  /** When Java last sent it: a state older than a second is let go (the controller went away
   * without its last message). */
  double when = -1.0;
};

struct NavState {
  double last_time = -1.0;
  bool prev_select = false;
  bool orbiting = false;
  std::optional<float3> pivot;
  int component = 0;
  bool prev_left = false;
  double left_down_at = -1.0;
  bool prev_a = false, prev_b = false;
};

PadState g_state;
NavState g_nav;

/** L1: vertex, L1 + L2: edge, L2: face (0: neither held). */
int pad_component(const PadState &pad)
{
  const bool l1 = (pad.buttons & PAD_L1) != 0;
  const bool l2 = pad.left_trigger > 0.5f;
  return (l1 && l2) ? 2 : (l1 ? 1 : (l2 ? 3 : 0));
}

struct Target {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
};

/** The 3D Viewport to drive: the largest one across all windows. */
Target pad_target(wmWindowManager *wm)
{
  Target best;
  int best_size = -1;
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype != SPACE_VIEW3D) {
        continue;
      }
      ARegion *region = BKE_area_find_region_type(&area, RGN_TYPE_WINDOW);
      if (region == nullptr || region->regiondata == nullptr) {
        continue;
      }
      if (area.winx * area.winy > best_size) {
        best_size = area.winx * area.winy;
        best = {&win, &area, region};
      }
    }
  }
  return best;
}

Object *active_object(wmWindow *win)
{
  Scene *scene = WM_window_get_active_scene(win);
  ViewLayer *view_layer = WM_window_get_active_view_layer(win);
  if (scene == nullptr || view_layer == nullptr) {
    return nullptr;
  }
  BKE_view_layer_synced_ensure(*G_MAIN, scene, view_layer);
  return BKE_view_layer_active_object_get(view_layer);
}

/** World-space centre of the current selection, or nullopt when nothing is selected. */
std::optional<float3> selection_center(wmWindow *win)
{
  Scene *scene = WM_window_get_active_scene(win);
  ViewLayer *view_layer = WM_window_get_active_view_layer(win);
  if (scene == nullptr || view_layer == nullptr) {
    return std::nullopt;
  }
  BKE_view_layer_synced_ensure(*G_MAIN, scene, view_layer);
  Object *obact = BKE_view_layer_active_object_get(view_layer);

  if (obact && obact->mode == OB_MODE_EDIT && obact->type == OB_MESH) {
    if (BMEditMesh *em = BKE_editmesh_from_object(obact)) {
      float3 sum(0.0f);
      int count = 0;
      BMIter iter;
      BMVert *v;
      BM_ITER_MESH (v, &iter, em->bm, BM_VERTS_OF_MESH) {
        if (BM_elem_flag_test(v, BM_ELEM_SELECT) && !BM_elem_flag_test(v, BM_ELEM_HIDDEN)) {
          sum += float3(v->co);
          count++;
        }
      }
      if (count > 0) {
        return math::transform_point(obact->object_to_world(), sum / float(count));
      }
    }
    return obact->object_to_world().location();
  }

  float3 sum(0.0f);
  int count = 0;
  for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
    if (!(base.flag & BASE_SELECTED) || !(base.flag & BASE_ENABLED_AND_VISIBLE_IN_DEFAULT_VIEWPORT))
    {
      continue;
    }
    Object *ob = base.object;
    float3 center = ob->object_to_world().location();
    if (const std::optional<Bounds<float3>> bounds = BKE_object_boundbox_get(ob)) {
      center = math::transform_point(ob->object_to_world(),
                                     math::midpoint(bounds->min, bounds->max));
    }
    sum += center;
    count++;
  }
  if (count == 0) {
    return std::nullopt;
  }
  return sum / float(count);
}

void leave_camera_and_side_views(PointerRNA &rv3d_ptr)
{
  RegionView3D *rv3d = static_cast<RegionView3D *>(rv3d_ptr.data);
  if (rv3d->persp == RV3D_CAMOB) {
    rv3d->persp = RV3D_PERSP;
  }
  if (RNA_boolean_get(&rv3d_ptr, "is_orthographic_side_view")) {
    RNA_boolean_set(&rv3d_ptr, "is_orthographic_side_view", false);
    if (U.uiflag & USER_AUTOPERSP) {
      rv3d->persp = RV3D_PERSP;
    }
  }
}

/** Radial dead zone and a gentle response curve: (x, y) in [-1, 1]. */
float2 stick_response(const float x, const float y, const float deadzone)
{
  const float magnitude = std::hypot(x, y);
  if (magnitude <= deadzone) {
    return float2(0.0f);
  }
  const float scaled = std::pow(
      std::min(1.0f, (magnitude - deadzone) / std::max(1e-6f, 1.0f - deadzone)), 1.5f);
  return float2(x / magnitude * scaled, y / magnitude * scaled);
}

void pad_orbit(wmWindow *win, PointerRNA &rv3d_ptr, const float2 stick, const float dt)
{
  const GamepadNavigation &settings = U.gamepad_navigation;
  float3 location;
  float4 quat;
  RNA_float_get_array(&rv3d_ptr, "view_location", location);
  RNA_float_get_array(&rv3d_ptr, "view_rotation", quat);

  if (!g_nav.orbiting) {
    /* A new stick gesture: lock the pivot onto the current selection. */
    g_nav.orbiting = true;
    g_nav.pivot = (settings.flag & USER_GAMEPAD_NAV_ORBIT_SELECTION) ? selection_center(win) :
                                                                       std::nullopt;
  }
  const float3 pivot = g_nav.pivot.value_or(location);

  const float speed = DEG2RADF(settings.orbit_speed) * dt;
  const float yaw = -stick.x * speed *
                    ((settings.flag & USER_GAMEPAD_NAV_INVERT_X) ? -1.0f : 1.0f);
  float pitch = stick.y * speed * ((settings.flag & USER_GAMEPAD_NAV_INVERT_Y) ? -1.0f : 1.0f);

  float rot[3][3];
  quat_to_mat3(rot, quat);

  /* Keep the camera from flipping over the top / bottom, like a game camera. */
  float3 forward;
  mul_v3_m3v3(forward, rot, float3(0.0f, 0.0f, -1.0f));
  const float elevation = std::asin(std::clamp(forward.z, -1.0f, 1.0f));
  const float limit = DEG2RADF(89.0f);
  pitch = std::clamp(elevation + pitch, -limit, limit) - elevation;

  float3 right;
  mul_v3_m3v3(right, rot, float3(1.0f, 0.0f, 0.0f));
  normalize_v3(right);
  float rot_yaw[3][3], rot_pitch[3][3], turn[3][3];
  axis_angle_normalized_to_mat3(rot_yaw, float3(0.0f, 0.0f, 1.0f), yaw);
  axis_angle_normalized_to_mat3(rot_pitch, right, pitch);
  mul_m3_m3m3(turn, rot_yaw, rot_pitch);

  float new_rot[3][3];
  mul_m3_m3m3(new_rot, turn, rot);
  float4 new_quat;
  mat3_normalized_to_quat(new_quat, new_rot);
  normalize_qt(new_quat);

  float3 offset = location - pivot;
  mul_m3_v3(turn, offset);
  const float3 new_location = pivot + offset;

  RNA_float_set_array(&rv3d_ptr, "view_rotation", new_quat);
  RNA_float_set_array(&rv3d_ptr, "view_location", new_location);
}

/** Right stick: move the view across the screen (the view's centre slides along its own right and
 * up), at `pan_speed` view distances a second at full stick. */
void pad_pan(PointerRNA &rv3d_ptr, const float2 stick, const float dt)
{
  const GamepadNavigation &settings = U.gamepad_navigation;
  float3 location;
  float4 quat;
  RNA_float_get_array(&rv3d_ptr, "view_location", location);
  RNA_float_get_array(&rv3d_ptr, "view_rotation", quat);
  const float distance = RNA_float_get(&rv3d_ptr, "view_distance");
  float rot[3][3];
  quat_to_mat3(rot, quat);
  float3 right, up;
  mul_v3_m3v3(right, rot, float3(1.0f, 0.0f, 0.0f));
  mul_v3_m3v3(up, rot, float3(0.0f, 1.0f, 0.0f));
  const float step = settings.pan_speed * std::max(distance, 1e-3f) * dt;
  /* The stick pushes the scene: right moves the view's centre right, so the scene goes left. */
  location += (right * stick.x + up * stick.y) * step;
  RNA_float_set_array(&rv3d_ptr, "view_location", location);
}

void call_in(const Target &t, const char *idname, door::OpSettings settings = {})
{
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (ot == nullptr) {
    return;
  }
  door::run(door::Where::region_of(t.win, t.area, t.region),
            [ot, settings](bContext *C2) { door::operator_call(C2, ot, true, settings); });
}

void pad_release()
{
  gamepad_modifiers_set(0);
  g_nav = NavState();
}

}  // namespace

bool gamepad_command(bContext * /*C*/, const std::string &command)
{
  if (command.rfind("pad\t", 0) != 0) {
    return false;
  }
  std::istringstream in(command.substr(4));
  std::string field;
  PadState s;
  float values[7] = {0};
  for (int i = 0; i < 7 && std::getline(in, field, '\t'); i++) {
    values[i] = float(std::atof(field.c_str()));
  }
  s.buttons = uint32_t(values[0]);
  s.left_x = values[1];
  s.left_y = values[2];
  s.right_x = values[3];
  s.right_y = values[4];
  s.left_trigger = values[5];
  s.right_trigger = values[6];
  s.connected = true;
  s.when = BLI_time_now_seconds();
  g_state = s;
  return true;
}

void gamepad_tick(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  const double now = BLI_time_now_seconds();
  /* The buttons from Java (renewed while held; a second without news lets them go), the sticks,
   * triggers and hat from GHOST, as they are now. */
  PadState pad = (g_state.connected && now - g_state.when < 1.0) ? g_state : PadState();
  float axes[6];
  uint32_t hat = 0;
  GHOST_android_pad_axes(axes, &hat);
  pad.left_x = axes[0];
  pad.left_y = axes[1];
  pad.right_x = axes[2];
  pad.right_y = axes[3];
  pad.left_trigger = std::max(pad.left_trigger, axes[4]);
  pad.right_trigger = std::max(pad.right_trigger, axes[5]);
  pad.buttons |= hat;
  const bool any = pad.buttons != 0 || std::hypot(pad.left_x, pad.left_y) > 0.05f ||
                   std::hypot(pad.right_x, pad.right_y) > 0.05f || pad.left_trigger > 0.05f ||
                   pad.right_trigger > 0.05f;
  /* One more turn after everything is let go (a D-pad left tap opens its menu at the release),
   * then the state is dropped. */
  static bool was_active = false;
  if (wm == nullptr || (!any && !was_active)) {
    return;
  }
  was_active = any;
  struct ReleaseAfter {
    bool on;
    ~ReleaseAfter()
    {
      if (on) {
        pad_release();
      }
    }
  } release_after{!any};
  const float dt = g_nav.last_time < 0.0 ? 0.0f : float(std::min(0.1, now - g_nav.last_time));
  g_nav.last_time = now;

  const GamepadNavigation &settings = U.gamepad_navigation;
  const bool select = (pad.buttons & PAD_SELECT) != 0;
  if (!(settings.flag & USER_GAMEPAD_NAV_ENABLED)) {
    gamepad_modifiers_set(0);
    g_nav.prev_select = select;
    return;
  }

  /* D-pad: Up = Shift, Right = Ctrl, Down = Alt, as the puck's keys. */
  gamepad_modifiers_set(((pad.buttons & PAD_UP) ? 1 : 0) | ((pad.buttons & PAD_RIGHT) ? 2 : 0) |
                        ((pad.buttons & PAD_DOWN) ? 4 : 0));

  /* A confirms (Return), B cancels (Escape): the user's mapping (12-10). */
  {
    const bool a = (pad.buttons & PAD_A) != 0, b = (pad.buttons & PAD_B) != 0;
    if (a && !g_nav.prev_a) {
      gamepad_key_tap(true);
    }
    if (b && !g_nav.prev_b) {
      gamepad_key_tap(false);
    }
    g_nav.prev_a = a;
    g_nav.prev_b = b;
  }

  const Target target = pad_target(wm);
  if (target.area == nullptr) {
    return;
  }

  /* D-pad left: the puck's Quick Menu key; a tap opens Quick Favorites. */
  {
    const bool left = (pad.buttons & PAD_LEFT) != 0;
    if (left && !g_nav.prev_left) {
      g_nav.left_down_at = now;
    }
    if (!left && g_nav.prev_left && g_nav.left_down_at >= 0.0 && now - g_nav.left_down_at < 0.35)
    {
      call_in(target, "WM_OT_call_menu", {{"name", "'SCREEN_MT_user_menu'"}});
    }
    g_nav.prev_left = left;
  }

  RegionView3D *rv3d = static_cast<RegionView3D *>(target.region->regiondata);
  bScreen *screen = WM_window_get_active_screen(target.win);
  if (rv3d == nullptr || screen == nullptr) {
    return;
  }
  PointerRNA rv3d_ptr = RNA_pointer_create_discrete(&screen->id, RNA_RegionView3D, rv3d);

  /* Modeling: L1 vertex, L1 + L2 edge, L2 face, following the held buttons as they change. */
  {
    Object *ob = active_object(target.win);
    const bool modeling = ob && ob->type == OB_MESH &&
                          ELEM(ob->mode, OB_MODE_EDIT, OB_MODE_OBJECT);
    const int wanted = pad_component(pad);
    if (modeling && wanted != 0 && wanted != g_nav.component) {
      if (ob->mode == OB_MODE_OBJECT) {
        call_in(target, "OBJECT_OT_mode_set", {{"mode", "'EDIT'"}});
      }
      call_in(target,
              "MESH_OT_select_mode",
              {{"type", wanted == 1 ? "'VERT'" : (wanted == 2 ? "'EDGE'" : "'FACE'")}});
    }
    g_nav.component = wanted;
  }

  /* Frame the selection on the Select (-) button press. */
  if (select && !g_nav.prev_select) {
    leave_camera_and_side_views(rv3d_ptr);
    if (selection_center(target.win).has_value()) {
      call_in(target, "VIEW3D_OT_view_selected");
    }
    else {
      call_in(target, "VIEW3D_OT_view_all", {{"center", "False"}});
    }
  }
  g_nav.prev_select = select;

  /* Orbit with the right stick (the user's choice, 12-10: sticks swapped from the iPad's). */
  const float2 stick = stick_response(pad.right_x, pad.right_y, settings.deadzone);
  if (stick.x != 0.0f || stick.y != 0.0f) {
    leave_camera_and_side_views(rv3d_ptr);
    pad_orbit(target.win, rv3d_ptr, stick, dt);
    ED_region_tag_redraw(target.region);
  }
  else {
    g_nav.orbiting = false;
    g_nav.pivot.reset();
  }

  /* Move the view with the left stick (the user's mapping, 12-10). */
  const float2 pan = stick_response(pad.left_x, pad.left_y, settings.deadzone);
  if (pan.x != 0.0f || pan.y != 0.0f) {
    pad_pan(rv3d_ptr, pan, dt);
    ED_region_tag_redraw(target.region);
  }
}

}  // namespace android

}  // namespace blender::ed::sharit

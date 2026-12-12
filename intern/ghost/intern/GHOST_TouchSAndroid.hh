/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * -=S=- input model on Android: the iPad fork's gesture recognition (`GHOST_WindowIOS.mm`) for
 * Android's fingers and stylus, asking the same input table (`wm_ios_input_table.cc`) what each
 * gesture becomes. See `GHOST_TouchSAndroid.cc`.
 */

#pragma once

#include "GHOST_Types.hh"

#include <cstdint>

struct AInputEvent;
class GHOST_SystemAndroid;

class GHOST_TouchSAndroid {
 public:
  explicit GHOST_TouchSAndroid(GHOST_SystemAndroid *system);

  /** True while the window manager answers the input table (else Android's own handling). */
  static bool enabled();

  /** A finger or stylus motion event (never a mouse's). Returns 1 when handled. */
  int32_t handleMotion(AInputEvent *event);

  /** The timed parts (the long press, a flick's momentum), from #processEvents. */
  void poll();

  /** Window pixels per point (one Android dp, over the render scale). */
  float pixelsPerPoint() const
  {
    return ptToPx(1.0f);
  }

 private:
  enum class Mode { None, Finger, Stylus };

  struct Finger {
    int32_t id;
    float x, y;
    float down_x, down_y;
  };

  struct Sample {
    uint64_t time;
    float x, y;
  };

  /** A drag that moves the cursor and presses nothing (a running tool's value or point). */
  struct ToolDrag {
    int action = GHOST_kIOSInputNone;
    float start_x = 0.0f, start_y = 0.0f;
    float cached_x = 0.0f, cached_y = 0.0f;
    float cursor_x = 0.0f, cursor_y = 0.0f;
  };

  GHOST_SystemAndroid *system_;
  Mode mode_ = Mode::None;

  /* ---- Fingers. ---- */
  static constexpr int MAX_FINGERS = 10;
  Finger fingers_[MAX_FINGERS];
  int fingers_num_ = 0;
  int fingers_max_ = 0;
  int32_t primary_id_ = -1;
  uint64_t first_down_time_ = 0;
  float down_x_ = 0.0f, down_y_ = 0.0f;
  /** A second finger came: one-finger navigation stops until every finger lifts. */
  bool multi_ = false;
  /** A one-finger drag that is not navigation runs: other fingers are ignored. */
  bool extra_ignored_ = false;
  /** A finger travelled, or a two-finger pan or pinch began: no multi-finger tap. */
  bool multi_moved_ = false;
  float tap_cx_ = 0.0f, tap_cy_ = 0.0f;

  bool hold_checked_ = false;
  bool hold_fired_ = false;
  bool hold_left_pending_ = false;
  bool hold_moved_ = false;
  float hold_x_ = 0.0f, hold_y_ = 0.0f;

  bool pan_began_ = false;
  int pan_action_ = GHOST_kIOSInputNone;
  int pan_flick_action_ = GHOST_kIOSInputNone;
  float pan_cached_x_ = 0.0f, pan_cached_y_ = 0.0f;
  float pan_acc_x_ = 0.0f, pan_acc_y_ = 0.0f;
  ToolDrag tool_drag_;
  /** -=S=- 1.04: the drag's answer was given working with fingers (a stroke, a box). */
  bool pan_fingers_work_ = false;

  static constexpr int SAMPLES_NUM = 16;
  Sample samples_[SAMPLES_NUM];
  int samples_len_ = 0;
  int samples_next_ = 0;

  bool two_base_valid_ = false;
  float two_base_x_ = 0.0f, two_base_y_ = 0.0f, two_base_dist_ = 0.0f;
  bool two_pan_on_ = false;
  float two_pan_prev_x_ = 0.0f, two_pan_prev_y_ = 0.0f;
  float two_pan_acc_x_ = 0.0f, two_pan_acc_y_ = 0.0f;
  bool pinch_on_ = false;
  float pinch_prev_dist_ = 0.0f;
  double pinch_remainder_ = 0.0;

  bool last_tap_valid_ = false;
  uint64_t last_tap_time_ = 0;
  float last_tap_x_ = 0.0f, last_tap_y_ = 0.0f;

  /* ---- A flick's momentum. ---- */
  bool momentum_on_ = false;
  float momentum_x_ = 0.0f, momentum_y_ = 0.0f;
  float momentum_vx_ = 0.0f, momentum_vy_ = 0.0f;
  float momentum_acc_x_ = 0.0f, momentum_acc_y_ = 0.0f;
  uint64_t momentum_last_ = 0, momentum_start_ = 0;

  /* ---- Stylus. ---- */
  bool stylus_down_ = false;
  bool stylus_dragging_ = false;
  /** When the stylus last hovered and last lifted (Pencil mode's resting hand). */
  uint64_t stylus_hover_time_ = 0;
  uint64_t stylus_lift_time_ = 0;
  bool stylus_hover_known_ = false;
  bool stylus_lift_known_ = false;
  ToolDrag stylus_drag_;

  /* Helpers. */
  uint64_t now() const;
  uint64_t eventTime(const AInputEvent *event) const;
  float ptToPx(float pt) const;
  int action(GHOST_TIOSGesture gesture, GHOST_TIOSPointer pointer, float x, float y) const;

  void sendCursor(float x, float y, const GHOST_TabletData &tablet);
  void sendButton(GHOST_TButton mask, bool down, const GHOST_TabletData &tablet);
  void sendScroll(float x, float y, float &acc_x, float &acc_y, bool two_fingers, bool alt);
  void sendKeyTap(GHOST_TKey key);

  int32_t fingerMotion(AInputEvent *event, int32_t action, size_t index);
  void fingerGestureReset();
  void fingerAdd(AInputEvent *event, size_t index, uint64_t time);
  void fingerUpdate(AInputEvent *event, uint64_t time);
  void fingerRemove(int32_t id, uint64_t time, bool cancel);
  Finger *fingerFind(int32_t id);
  void fingerMoved();
  void panBegin(const Finger &f);
  void panChanged(const Finger &f);
  void panEnd(const Finger &f, bool ended);
  void tap(float x, float y, uint64_t time);
  void multiTap(int fingers, float x, float y);
  void twoFingers();
  void holdCheck();

  void toolDragBegin(ToolDrag &drag, int action, float start_x, float start_y);
  void toolDragMove(ToolDrag &drag, float x, float y);

  void sampleAdd(uint64_t time, float x, float y);
  void velocity(float &r_vx, float &r_vy) const;
  void momentumStart(float x, float y, float vx, float vy);
  void momentumStop();
  void momentumTick();

  int32_t stylusMotion(AInputEvent *event, int32_t action);
  void stylusHover(AInputEvent *event, int32_t action);
  void stylusSideButton(AInputEvent *event, const GHOST_TabletData &tablet);
};

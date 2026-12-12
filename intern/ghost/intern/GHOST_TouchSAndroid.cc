/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * -=S=- input model on Android (the "Touch" style of the iPad fork, `native_style` false).
 *
 * The iPad's window (`GHOST_WindowIOS.mm`) recognizes gestures with UIKit and asks the input table
 * (`wm_ios_input_table.cc`, through #GHOST_ISystem::getIOSInputActionCallback) what each becomes;
 * it decides nothing itself. This file is the same recognition for Android's MotionEvents, and
 * sends the same GHOST events for each answer. A mouse never comes here (it stays a mouse). The
 * stylus (TOOL_TYPE_STYLUS / ERASER) is the table's Pencil, a finger its finger.
 *
 * Distances below are UIKit points; a point is one Android dp here (density / 160, over the
 * render scale divisor), an iPad point being two pixels.
 *
 * Recognition (from the iOS source)
 * ---------------------------------
 * - Touch down (each new finger): ask #GHOST_kIOSGestureTouchDown; CursorMove: the cursor moves
 *   there (`gestureRecognizer:shouldReceiveTouch:`). A new touch stops a flick's momentum.
 * - Drag: one finger travels more than 10 pt from where it landed (UIPanGestureRecognizer's
 *   hysteresis) before a hold fired. The table is asked (#GHOST_kIOSGestureDrag and
 *   #GHOST_kIOSGestureFlick) at the landing point, once, at the drag's start (`handlePan:`).
 * - Hold: one finger still (within 10 pt, `allowableMovement`) for 0.45 s
 *   (`minimumPressDuration` outside the SHARiT style). Asked once; None: no hold (the touch stays
 *   a plain touch, it may still become a drag or a tap).
 * - Tap: one finger lifts with neither a drag nor a hold. Double tap: a tap within 0.35 s (by the
 *   lift times) and 40 pt of the previous timed tap, where the table gives
 *   #GHOST_kIOSGestureDoubleTap the answer DoubleTap (`handleTap:`).
 * - Second finger: during a one-finger navigation drag (PanOneFinger, CursorMove) the orbit stops
 *   until every finger lifts and two-finger gestures take over (`nav_multi_touch`); during any
 *   other one-finger drag the extra fingers are ignored; before a drag, the touch becomes a
 *   multi-finger one. A second finger cancels a running LeftHoldThenRightClick (left up, no menu).
 * - Two fingers (exactly two down): the pan begins once their centre travels 10 pt, the pinch once
 *   their spread changes 10 pt; both run together and count from where they began
 *   (`handlePan2f:`, `handleZoom:`). Re-armed whenever the number of fingers changes.
 * - Two, three, four finger tap: that many fingers were down together, all lifted within 0.5 s of
 *   the first landing, no finger travelled 20 pt, no pan or pinch began. (UIKit's tap thresholds
 *   are not in the iOS source; these are this file's.) Asked at the fingers' centre.
 * - Stylus hover: #GHOST_kIOSGestureHover with the Pencil, at each hover move (`handleHover:`).
 *
 * Event sequences per #GHOST_TIOSInputAction
 * ------------------------------------------
 * - CursorMove: cursor move (no tablet data for a finger).
 * - LeftClick (tap): cursor move, left down, left up.
 * - DoubleTap (second tap): cursor move, #GHOST_kTouchEventDoubleTap at the tap; no click.
 * - LeftDrag / LeftDragAndPan (one finger): at the start cursor move to the landing point, left
 *   down, cursor move to the finger; each move a cursor move, and for LeftDragAndPan a trackpad
 *   scroll (one finger, not inverted) at the finger with the move's travel; at the lift a cursor
 *   move and left up, then for a Flick answered PanMomentum and a lift faster than 600 px/s, the
 *   momentum.
 * - PanOneFinger (one finger, 3D view): cursor move to the landing point; each move a trackpad
 *   scroll (one finger, not inverted) kept at the landing point with the move's travel (not the
 *   first 10 pt); nothing once a second finger came; at the lift a cursor move to the finger.
 *   CursorMove as a drag's answer: the same without the scrolls.
 * - RelativeMove (a running tool's value): cursor moves only, from Blender's cursor
 *   (#GHOST_ISystem::getIOSCursorCallback) by the finger's travel since it landed; no tablet data.
 * - CursorDrag (a running tool that points): cursor moves to the finger; no tablet data.
 * - LeftHoldThenRightClick (hold): cursor move and left down where it fired; the cursor follows the
 *   finger; at the lift cursor move and left up, then, if the finger never went 10 pt from where
 *   the hold fired, cursor move back there, right down, right up (the context menu).
 * - RightClick (hold, SHARiT style only): cursor move, right down, right up.
 * - PanTwoFingers(Alt): trackpad scroll (two fingers, inverted) at the centre with the centre's
 *   travel; Alt: #GHOST_TEventTrackpadData::holdAlt.
 * - Zoom(Alt): trackpad magnify (two fingers) at the centre by round(400 * ln(spread / previous
 *   spread)), the rounding's remainder kept for the next one.
 * - PanMomentum: trackpad scrolls (one finger, not inverted) at the lift point, the velocity
 *   decaying by 0.998 per ms, until it is under 40 px/s or 4 s passed; any new touch stops it.
 * - TwoFingerTap / ThreeFingerTap / FourFingerTap: #GHOST_kEventTwoFingerTap and so on.
 * - CancelKey: Esc down and up.
 * - Stylus: on contact the table's Drag answer for the Pencil: LeftDrag (the mouse): cursor move and
 *   left down at once, cursor moves with pressure and tilt, cursor move and left up at the lift
 *   (a tap is the same click). RelativeMove or CursorDrag (a tool runs): as the finger's, past
 *   10 pt; a lift before that is a tap, asked as #GHOST_kIOSGestureTap (CursorMove or None).
 *   Hover: CursorMove (with stylus tablet data) or nothing. The side button stays the right
 *   button.
 *
 * Not done here: edge swipes (Android's own back gesture owns the screen edges), the Pencil's
 * barrel gestures and the pie system, the SHARiT style's own rows.
 */

#include "GHOST_TouchSAndroid.hh"

#include "GHOST_AndroidMemoryTier.hh"
#include "GHOST_Event.hh"
#include "GHOST_EventButton.hh"
#include "GHOST_EventCursor.hh"
#include "GHOST_EventKey.hh"
#include "GHOST_EventTouch.hh"
#include "GHOST_EventTrackpad.hh"
#include "GHOST_SystemAndroid.hh"
#include "GHOST_WindowAndroid.hh"

#include <android/configuration.h>
#include <android/input.h>
#include <android_native_app_glue.h>

#include <cmath>
#include <memory>

/* -------------------------------------------------------------------- */
/** \name The window manager's callbacks
 * \{ */

static GHOST_ISystem::IOSInputActionFn g_input_action_fn = nullptr;
static GHOST_ISystem::IOSCursorFn g_cursor_fn = nullptr;

void GHOST_ISystem::setIOSInputActionCallback(IOSInputActionFn fn)
{
  g_input_action_fn = fn;
}

GHOST_ISystem::IOSInputActionFn GHOST_ISystem::getIOSInputActionCallback()
{
  return g_input_action_fn;
}

void GHOST_ISystem::setIOSCursorCallback(IOSCursorFn fn)
{
  g_cursor_fn = fn;
}

GHOST_ISystem::IOSCursorFn GHOST_ISystem::getIOSCursorCallback()
{
  return g_cursor_fn;
}

/* -=S=- 1.04 (editors, 12-09; decision 44), as `GHOST_WindowIOS.mm`: whether the input
 * table's last answer for a finger was given working with fingers (Preferences > Input >
 * Work with), and whether Pencil mode is chosen. Set by Blender with each finger answer
 * (#wm_ghost_ios_input_action). */
static bool g_finger_answer_fingers_work = false;
static bool g_pencil_mode = false;
static const GHOST_TouchSAndroid *g_touch_s = nullptr;

extern "C" void GHOST_iosFingerAnswerFingersWork(bool on)
{
  g_finger_answer_fingers_work = on;
}

extern "C" void GHOST_iosPencilModeSet(bool on)
{
  g_pencil_mode = on;
}

/* Window pixels per point: a point is one dp here (see #GHOST_TouchSAndroid::ptToPx). */
extern "C" float GHOST_iosPixelsPerPoint(void * /*ghost_window*/)
{
  return g_touch_s ? g_touch_s->pixelsPerPoint() : 2.0f;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Thresholds
 * \{ */

/** UIPanGestureRecognizer's hysteresis: a drag is known after this much travel. */
static constexpr float S_DRAG_SLOP_PT = 10.0f;
/** UILongPressGestureRecognizer: `minimumPressDuration` (Desktop and Touch styles). */
static constexpr uint64_t S_HOLD_MS = 450;
/** UILongPressGestureRecognizer: `allowableMovement`. */
static constexpr float S_HOLD_ALLOWABLE_PT = 10.0f;
/** A held finger that went further than this from where the hold fired opens no menu. */
static constexpr float S_HOLD_MOVED_PT = 10.0f;
/** A second tap within this time and distance of the first is a double tap. */
static constexpr uint64_t S_DOUBLE_TAP_MS = 350;
static constexpr float S_DOUBLE_TAP_PT = 40.0f;
/** A flick: a lift faster than this (window pixels a second). */
static constexpr float S_FLICK_PX_S = 600.0f;
/** Momentum: the velocity's decay a millisecond, the speed it stops under, its longest run. */
static constexpr double S_MOMENTUM_DECAY_MS = 0.998;
static constexpr float S_MOMENTUM_STOP_PX_S = 40.0f;
static constexpr uint64_t S_MOMENTUM_MAX_MS = 4000;
/** The velocity of a lift: the finger's travel over the last this many milliseconds. */
static constexpr uint64_t S_VELOCITY_WINDOW_MS = 100;
/** A pinch's event: this times the log of the spread's ratio. */
static constexpr double S_PINCH_LOG_SCALE = 400.0;
/** Two fingers: the pan's and the pinch's hysteresis. */
static constexpr float S_TWO_FINGER_SLOP_PT = 10.0f;
/** Multi-finger taps (Android's own choice: UIKit's are not in the iOS source). */
static constexpr uint64_t S_MULTI_TAP_MS = 500;
static constexpr float S_MULTI_TAP_SLOP_PT = 20.0f;

/** \} */

static bool is_nav_action(const int action)
{
  return action == GHOST_kIOSInputPanOneFinger || action == GHOST_kIOSInputCursorMove;
}

static bool is_tool_drag_action(const int action)
{
  return action == GHOST_kIOSInputRelativeMove || action == GHOST_kIOSInputCursorDrag;
}

/** The whole-pixel part of \a acc, taken out of it. */
static int32_t take_whole(float &acc)
{
  const int32_t whole = int32_t(acc);
  acc -= float(whole);
  return whole;
}

static GHOST_TabletData stylus_tablet(const AInputEvent *event)
{
  GHOST_TabletData tablet = GHOST_TABLET_DATA_NONE;
  switch (AMotionEvent_getToolType(event, 0)) {
    case AMOTION_EVENT_TOOL_TYPE_STYLUS:
      tablet.Active = GHOST_kTabletModeStylus;
      break;
    case AMOTION_EVENT_TOOL_TYPE_ERASER:
      tablet.Active = GHOST_kTabletModeEraser;
      break;
    default:
      return tablet;
  }
  tablet.Pressure = AMotionEvent_getPressure(event, 0);
  const float tilt = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_TILT, 0);
  const float orient = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_ORIENTATION, 0);
  tablet.Xtilt = std::sin(orient) * (tilt / float(M_PI_2));
  tablet.Ytilt = -std::cos(orient) * (tilt / float(M_PI_2));
  return tablet;
}

static bool tool_is_finger(const int32_t tool)
{
  return tool != AMOTION_EVENT_TOOL_TYPE_STYLUS && tool != AMOTION_EVENT_TOOL_TYPE_ERASER &&
         tool != AMOTION_EVENT_TOOL_TYPE_MOUSE;
}

GHOST_TouchSAndroid::GHOST_TouchSAndroid(GHOST_SystemAndroid *system) : system_(system)
{
  g_touch_s = this;
}

bool GHOST_TouchSAndroid::enabled()
{
  return g_input_action_fn != nullptr;
}

/* -------------------------------------------------------------------- */
/** \name Helpers
 * \{ */

uint64_t GHOST_TouchSAndroid::now() const
{
  return system_->getMilliSeconds();
}

uint64_t GHOST_TouchSAndroid::eventTime(const AInputEvent *event) const
{
  /* The event's own clock (CLOCK_MONOTONIC, as #getMilliSeconds), whenever it gets handled. */
  const uint64_t ms = uint64_t(AMotionEvent_getEventTime(event) / 1000000);
  return ms > system_->start_time_ ? ms - system_->start_time_ : now();
}

float GHOST_TouchSAndroid::ptToPx(const float pt) const
{
  android_app *app = system_->app_;
  int32_t density = (app && app->config) ? AConfiguration_getDensity(app->config) : 0;
  if (density <= 0 || density == ACONFIGURATION_DENSITY_ANY ||
      density == ACONFIGURATION_DENSITY_NONE)
  {
    density = 320;
  }
  return pt * float(density) / 160.0f / float(GHOST_android_render_scale_divisor());
}

int GHOST_TouchSAndroid::action(const GHOST_TIOSGesture gesture,
                                const GHOST_TIOSPointer pointer,
                                const float x,
                                const float y) const
{
  if (g_input_action_fn == nullptr || system_->window_ == nullptr) {
    return GHOST_kIOSInputNone;
  }
  return g_input_action_fn(
      system_->window_, int32_t(x), int32_t(y), int(pointer), int(gesture), false);
}

void GHOST_TouchSAndroid::sendCursor(const float x, const float y, const GHOST_TabletData &tablet)
{
  system_->cursor_x_ = int32_t(x);
  system_->cursor_y_ = int32_t(y);
  system_->pushEvent(std::make_unique<GHOST_EventCursor>(now(),
                                                         GHOST_kEventCursorMove,
                                                         system_->window_,
                                                         int32_t(x),
                                                         int32_t(y),
                                                         tablet));
}

void GHOST_TouchSAndroid::sendButton(const GHOST_TButton mask,
                                     const bool down,
                                     const GHOST_TabletData &tablet)
{
  system_->buttons_.set(mask, down);
  system_->touch_button_ = mask;
  system_->touch_button_down_ = down;
  system_->pushEvent(std::make_unique<GHOST_EventButton>(
      now(), down ? GHOST_kEventButtonDown : GHOST_kEventButtonUp, system_->window_, mask, tablet));
}

void GHOST_TouchSAndroid::sendScroll(const float x,
                                     const float y,
                                     float &acc_x,
                                     float &acc_y,
                                     const bool two_fingers,
                                     const bool alt)
{
  const int32_t dx = take_whole(acc_x);
  const int32_t dy = take_whole(acc_y);
  if (dx == 0 && dy == 0) {
    return;
  }
  system_->pushEvent(std::make_unique<GHOST_EventTrackpad>(now(),
                                                           system_->window_,
                                                           GHOST_kTrackpadEventScroll,
                                                           int32_t(x),
                                                           int32_t(y),
                                                           dx,
                                                           dy,
                                                           two_fingers,
                                                           two_fingers ? 2 : 1,
                                                           alt));
}

void GHOST_TouchSAndroid::sendKeyTap(const GHOST_TKey key)
{
  const uint64_t time = now();
  system_->pushEvent(
      std::make_unique<GHOST_EventKey>(time, GHOST_kEventKeyDown, system_->window_, key, false));
  system_->pushEvent(
      std::make_unique<GHOST_EventKey>(time, GHOST_kEventKeyUp, system_->window_, key, false));
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Dispatch
 * \{ */

int32_t GHOST_TouchSAndroid::handleMotion(AInputEvent *event)
{
  const int32_t action_full = AMotionEvent_getAction(event);
  const int32_t action = action_full & AMOTION_EVENT_ACTION_MASK;
  const size_t index = size_t(action_full & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >>
                       AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;
  if (AMotionEvent_getPointerCount(event) == 0) {
    return 1;
  }
  system_->meta_state_ = AMotionEvent_getMetaState(event);

  if (action == AMOTION_EVENT_ACTION_HOVER_ENTER || action == AMOTION_EVENT_ACTION_HOVER_MOVE ||
      action == AMOTION_EVENT_ACTION_HOVER_EXIT)
  {
    stylusHover(event, action);
    return 1;
  }

  if (action == AMOTION_EVENT_ACTION_DOWN) {
    /* A new touch: whatever an earlier one left behind (its end never came) is over. */
    while (mode_ == Mode::Finger && fingers_num_ > 0) {
      fingerRemove(fingers_[fingers_num_ - 1].id, now(), true);
    }
    if (mode_ == Mode::Stylus && stylus_down_) {
      stylus_down_ = false;
      if (stylus_drag_.action == GHOST_kIOSInputNone) {
        sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
      }
    }
    mode_ = tool_is_finger(AMotionEvent_getToolType(event, 0)) ? Mode::Finger : Mode::Stylus;
  }
  switch (mode_) {
    case Mode::Finger:
      return fingerMotion(event, action, index);
    case Mode::Stylus:
      return stylusMotion(event, action);
    case Mode::None:
      break;
  }
  return 1;
}

void GHOST_TouchSAndroid::poll()
{
  if (mode_ == Mode::Finger) {
    holdCheck();
  }
  momentumTick();
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Fingers
 * \{ */

int32_t GHOST_TouchSAndroid::fingerMotion(AInputEvent *event,
                                          const int32_t action,
                                          const size_t index)
{
  const uint64_t time = eventTime(event);
  switch (action) {
    case AMOTION_EVENT_ACTION_DOWN:
      fingerAdd(event, 0, time);
      break;
    case AMOTION_EVENT_ACTION_POINTER_DOWN:
      fingerUpdate(event, time);
      fingerAdd(event, index, time);
      break;
    case AMOTION_EVENT_ACTION_MOVE:
      fingerUpdate(event, time);
      fingerMoved();
      break;
    case AMOTION_EVENT_ACTION_POINTER_UP:
      fingerUpdate(event, time);
      fingerMoved();
      fingerRemove(AMotionEvent_getPointerId(event, index), time, false);
      break;
    case AMOTION_EVENT_ACTION_UP:
      fingerUpdate(event, time);
      fingerMoved();
      fingerRemove(AMotionEvent_getPointerId(event, index), time, false);
      /* Fingers Android never ended (they can't be down without a pointer of this event). */
      while (fingers_num_ > 0) {
        fingerRemove(fingers_[fingers_num_ - 1].id, time, true);
      }
      mode_ = Mode::None;
      break;
    case AMOTION_EVENT_ACTION_CANCEL:
      while (fingers_num_ > 0) {
        fingerRemove(fingers_[fingers_num_ - 1].id, time, true);
      }
      mode_ = Mode::None;
      break;
    default:
      break;
  }
  return 1;
}

void GHOST_TouchSAndroid::fingerGestureReset()
{
  fingers_num_ = 0;
  fingers_max_ = 0;
  primary_id_ = -1;
  multi_ = false;
  extra_ignored_ = false;
  multi_moved_ = false;
  hold_checked_ = false;
  hold_fired_ = false;
  hold_left_pending_ = false;
  hold_moved_ = false;
  pan_began_ = false;
  pan_action_ = GHOST_kIOSInputNone;
  pan_flick_action_ = GHOST_kIOSInputNone;
  pan_acc_x_ = pan_acc_y_ = 0.0f;
  samples_len_ = 0;
  samples_next_ = 0;
  two_base_valid_ = false;
  two_pan_on_ = false;
  pinch_on_ = false;
}

GHOST_TouchSAndroid::Finger *GHOST_TouchSAndroid::fingerFind(const int32_t id)
{
  for (int i = 0; i < fingers_num_; i++) {
    if (fingers_[i].id == id) {
      return &fingers_[i];
    }
  }
  return nullptr;
}

void GHOST_TouchSAndroid::fingerAdd(AInputEvent *event, const size_t index, const uint64_t time)
{
  if (!tool_is_finger(AMotionEvent_getToolType(event, index)) || fingers_num_ >= MAX_FINGERS) {
    return;
  }
  const int32_t id = AMotionEvent_getPointerId(event, index);
  if (fingerFind(id)) {
    return;
  }
  const float x = ghost_android_scale_input(AMotionEvent_getX(event, index));
  const float y = ghost_android_scale_input(AMotionEvent_getY(event, index));
  fingers_[fingers_num_++] = Finger{id, x, y, x, y};

  momentumStop();
  system_->hover_exit_pending_ = false;

  bool cursor_to_finger = true;
  if (fingers_num_ == 1) {
    fingerGestureReset();
    fingers_num_ = 1;
    fingers_max_ = 1;
    primary_id_ = id;
    first_down_time_ = time;
    down_x_ = x;
    down_y_ = y;
    sampleAdd(time, x, y);
  }
  else {
    if (hold_left_pending_) {
      /* The hold is cancelled: its press is released, no menu. */
      hold_left_pending_ = false;
      if (const Finger *p = fingerFind(primary_id_)) {
        sendCursor(p->x, p->y, GHOST_TABLET_DATA_NONE);
      }
      sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
    }
    if (pan_began_ && pan_fingers_work_ && pan_action_ == GHOST_kIOSInputLeftDrag) {
      /* -=S=- 1.04: a finger's stroke (working with fingers) that a second finger joins ends
       * where it is: the button is let go and the fingers pan or zoom. */
      if (const Finger *p = fingerFind(primary_id_)) {
        sendCursor(p->x, p->y, GHOST_TABLET_DATA_NONE);
      }
      sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
      pan_began_ = false;
      pan_action_ = GHOST_kIOSInputNone;
      pan_fingers_work_ = false;
      multi_ = true;
    }
    else if (pan_began_ && !is_nav_action(pan_action_)) {
      /* A drag runs with the first finger: the others are not part of it. */
      extra_ignored_ = true;
      cursor_to_finger = false;
    }
    else {
      multi_ = true;
    }
    if (fingers_num_ > fingers_max_) {
      fingers_max_ = fingers_num_;
      tap_cx_ = tap_cy_ = 0.0f;
      for (int i = 0; i < fingers_num_; i++) {
        tap_cx_ += fingers_[i].x / float(fingers_num_);
        tap_cy_ += fingers_[i].y / float(fingers_num_);
      }
    }
    two_base_valid_ = false;
  }

  if (cursor_to_finger &&
      action(GHOST_kIOSGestureTouchDown, GHOST_kIOSPointerFinger, x, y) ==
          GHOST_kIOSInputCursorMove)
  {
    sendCursor(x, y, GHOST_TABLET_DATA_NONE);
  }
}

void GHOST_TouchSAndroid::fingerUpdate(AInputEvent *event, const uint64_t time)
{
  const size_t count = AMotionEvent_getPointerCount(event);
  const float tap_slop = ptToPx(S_MULTI_TAP_SLOP_PT);
  for (size_t i = 0; i < count; i++) {
    Finger *f = fingerFind(AMotionEvent_getPointerId(event, i));
    if (f == nullptr) {
      continue;
    }
    f->x = ghost_android_scale_input(AMotionEvent_getX(event, i));
    f->y = ghost_android_scale_input(AMotionEvent_getY(event, i));
    if (std::hypot(f->x - f->down_x, f->y - f->down_y) > tap_slop) {
      multi_moved_ = true;
    }
    if (f->id == primary_id_) {
      sampleAdd(time, f->x, f->y);
    }
  }
}

void GHOST_TouchSAndroid::fingerMoved()
{
  if (const Finger *p = fingerFind(primary_id_)) {
    if (hold_left_pending_) {
      if (std::hypot(p->x - hold_x_, p->y - hold_y_) > ptToPx(S_HOLD_MOVED_PT)) {
        hold_moved_ = true;
      }
      sendCursor(p->x, p->y, GHOST_TABLET_DATA_NONE);
    }
    else if (hold_fired_) {
      /* A hold that clicked at once: the rest of the touch is nothing. */
    }
    else if (pan_began_) {
      panChanged(*p);
    }
    else if (!multi_ && fingers_num_ == 1 &&
             std::hypot(p->x - down_x_, p->y - down_y_) > ptToPx(S_DRAG_SLOP_PT))
    {
      panBegin(*p);
    }
  }
  if (multi_ && !extra_ignored_ && fingers_num_ == 2) {
    twoFingers();
  }
}

void GHOST_TouchSAndroid::fingerRemove(const int32_t id, const uint64_t time, const bool cancel)
{
  int index = -1;
  for (int i = 0; i < fingers_num_; i++) {
    if (fingers_[i].id == id) {
      index = i;
    }
  }
  if (index == -1) {
    return;
  }
  const Finger f = fingers_[index];
  for (int i = index; i + 1 < fingers_num_; i++) {
    fingers_[i] = fingers_[i + 1];
  }
  fingers_num_--;

  if (id == primary_id_) {
    primary_id_ = -1;
    if (hold_left_pending_) {
      hold_left_pending_ = false;
      sendCursor(f.x, f.y, GHOST_TABLET_DATA_NONE);
      sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
      if (!hold_moved_ && !cancel) {
        /* Never moved: it was the context menu. */
        sendCursor(hold_x_, hold_y_, GHOST_TABLET_DATA_NONE);
        sendButton(GHOST_kButtonMaskRight, true, GHOST_TABLET_DATA_NONE);
        sendButton(GHOST_kButtonMaskRight, false, GHOST_TABLET_DATA_NONE);
      }
    }
    else if (pan_began_) {
      panEnd(f, !cancel);
    }
    else if (!multi_ && !hold_fired_ && !cancel) {
      tap(f.x, f.y, time);
    }
  }

  if (fingers_num_ == 0) {
    if (multi_ && !cancel && !extra_ignored_ && !multi_moved_ && !pan_began_ && !hold_fired_ &&
        time - first_down_time_ <= S_MULTI_TAP_MS && fingers_max_ >= 2 && fingers_max_ <= 4)
    {
      multiTap(fingers_max_, tap_cx_, tap_cy_);
    }
    fingerGestureReset();
  }
  else {
    two_base_valid_ = false;
  }
}

void GHOST_TouchSAndroid::panBegin(const Finger &f)
{
  pan_began_ = true;
  g_finger_answer_fingers_work = false;
  pan_action_ = action(GHOST_kIOSGestureDrag, GHOST_kIOSPointerFinger, down_x_, down_y_);
  pan_fingers_work_ = g_finger_answer_fingers_work;
  pan_flick_action_ = action(GHOST_kIOSGestureFlick, GHOST_kIOSPointerFinger, down_x_, down_y_);
  pan_acc_x_ = pan_acc_y_ = 0.0f;
  /* The travel since the finger landed; the moves before the drag was known are not sent. */
  pan_cached_x_ = f.x - down_x_;
  pan_cached_y_ = f.y - down_y_;

  if (is_tool_drag_action(pan_action_)) {
    /* From zero: the travel before the drag was known counts too. */
    toolDragBegin(tool_drag_, pan_action_, down_x_, down_y_);
    toolDragMove(tool_drag_, f.x, f.y);
    return;
  }
  if (is_nav_action(pan_action_)) {
    sendCursor(down_x_, down_y_, GHOST_TABLET_DATA_NONE);
    return;
  }
  /* Press where the finger landed, then go where it is. */
  sendCursor(down_x_, down_y_, GHOST_TABLET_DATA_NONE);
  sendButton(GHOST_kButtonMaskLeft, true, GHOST_TABLET_DATA_NONE);
  sendCursor(f.x, f.y, GHOST_TABLET_DATA_NONE);
}

void GHOST_TouchSAndroid::panChanged(const Finger &f)
{
  if (is_tool_drag_action(pan_action_)) {
    toolDragMove(tool_drag_, f.x, f.y);
    return;
  }
  const float tx = f.x - down_x_, ty = f.y - down_y_;
  const float step_x = tx - pan_cached_x_, step_y = ty - pan_cached_y_;
  pan_cached_x_ = tx;
  pan_cached_y_ = ty;

  if (is_nav_action(pan_action_)) {
    if (!multi_ && pan_action_ == GHOST_kIOSInputPanOneFinger) {
      pan_acc_x_ += step_x;
      pan_acc_y_ += step_y;
      /* Kept at the drag's start, so it keeps going to that region. */
      sendScroll(down_x_, down_y_, pan_acc_x_, pan_acc_y_, false, false);
    }
    return;
  }
  sendCursor(f.x, f.y, GHOST_TABLET_DATA_NONE);
  if (pan_action_ == GHOST_kIOSInputLeftDragAndPan) {
    pan_acc_x_ += step_x;
    pan_acc_y_ += step_y;
    sendScroll(f.x, f.y, pan_acc_x_, pan_acc_y_, false, false);
  }
}

void GHOST_TouchSAndroid::panEnd(const Finger &f, const bool ended)
{
  const int pan_action = pan_action_;
  pan_began_ = false;
  pan_fingers_work_ = false;
  pan_action_ = GHOST_kIOSInputNone;
  if (is_tool_drag_action(pan_action)) {
    return;
  }
  if (is_nav_action(pan_action)) {
    /* Blender's cursor stays where the finger lifted (shortcuts act on the view under it). */
    sendCursor(f.x, f.y, GHOST_TABLET_DATA_NONE);
    return;
  }
  if (ended) {
    sendCursor(f.x, f.y, GHOST_TABLET_DATA_NONE);
  }
  sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
  if (ended && pan_flick_action_ == GHOST_kIOSInputPanMomentum) {
    float vx, vy;
    velocity(vx, vy);
    if (std::hypot(vx, vy) > S_FLICK_PX_S) {
      momentumStart(f.x, f.y, vx, vy);
    }
  }
}

void GHOST_TouchSAndroid::tap(const float x, const float y, const uint64_t time)
{
  const int tap_action = action(GHOST_kIOSGestureTap, GHOST_kIOSPointerFinger, x, y);
  if (tap_action == GHOST_kIOSInputNone) {
    /* A tap that is nothing here (a tool runs): not even the cursor moves. */
    return;
  }
  sendCursor(x, y, GHOST_TABLET_DATA_NONE);
  bool second_tap = false;
  /* Where a second tap has a meaning of its own, taps are timed (by when the finger lifted). */
  if (action(GHOST_kIOSGestureDoubleTap, GHOST_kIOSPointerFinger, x, y) ==
      GHOST_kIOSInputDoubleTap)
  {
    if (last_tap_valid_ && time - last_tap_time_ < S_DOUBLE_TAP_MS &&
        std::hypot(x - last_tap_x_, y - last_tap_y_) < ptToPx(S_DOUBLE_TAP_PT))
    {
      last_tap_valid_ = false;
      second_tap = true;
      system_->pushEvent(std::make_unique<GHOST_EventTouch>(
          now(), system_->window_, GHOST_kTouchEventDoubleTap, int32_t(x), int32_t(y)));
    }
    else {
      last_tap_valid_ = true;
      last_tap_time_ = time;
      last_tap_x_ = x;
      last_tap_y_ = y;
    }
  }
  if (!second_tap && tap_action == GHOST_kIOSInputLeftClick) {
    sendButton(GHOST_kButtonMaskLeft, true, GHOST_TABLET_DATA_NONE);
    sendButton(GHOST_kButtonMaskLeft, false, GHOST_TABLET_DATA_NONE);
  }
}

void GHOST_TouchSAndroid::multiTap(const int fingers, const float x, const float y)
{
  switch (fingers) {
    case 2: {
      const int tap_action = action(
          GHOST_kIOSGestureTwoFingerTap, GHOST_kIOSPointerFinger, x, y);
      if (tap_action == GHOST_kIOSInputCancelKey) {
        sendKeyTap(GHOST_kKeyEsc);
      }
      else if (tap_action == GHOST_kIOSInputTwoFingerTap) {
        system_->pushEvent(
            std::make_unique<GHOST_Event>(now(), GHOST_kEventTwoFingerTap, system_->window_));
      }
      break;
    }
    case 3:
      if (action(GHOST_kIOSGestureThreeFingerTap, GHOST_kIOSPointerFinger, x, y) ==
          GHOST_kIOSInputThreeFingerTap)
      {
        system_->pushEvent(
            std::make_unique<GHOST_Event>(now(), GHOST_kEventThreeFingerTap, system_->window_));
      }
      break;
    case 4:
      if (action(GHOST_kIOSGestureFourFingerTap, GHOST_kIOSPointerFinger, x, y) ==
          GHOST_kIOSInputFourFingerTap)
      {
        system_->pushEvent(
            std::make_unique<GHOST_Event>(now(), GHOST_kEventFourFingerTap, system_->window_));
      }
      break;
    default:
      break;
  }
}

void GHOST_TouchSAndroid::twoFingers()
{
  const Finger &a = fingers_[0];
  const Finger &b = fingers_[1];
  const float cx = (a.x + b.x) * 0.5f, cy = (a.y + b.y) * 0.5f;
  const float dist = std::hypot(b.x - a.x, b.y - a.y);
  if (!two_base_valid_) {
    two_base_valid_ = true;
    two_base_x_ = cx;
    two_base_y_ = cy;
    two_base_dist_ = dist;
    two_pan_on_ = false;
    pinch_on_ = false;
    return;
  }
  const float slop = ptToPx(S_TWO_FINGER_SLOP_PT);

  /* The pan. */
  if (!two_pan_on_) {
    if (std::hypot(cx - two_base_x_, cy - two_base_y_) > slop) {
      two_pan_on_ = true;
      multi_moved_ = true;
      two_pan_prev_x_ = cx;
      two_pan_prev_y_ = cy;
      two_pan_acc_x_ = two_pan_acc_y_ = 0.0f;
    }
  }
  else {
    two_pan_acc_x_ += cx - two_pan_prev_x_;
    two_pan_acc_y_ += cy - two_pan_prev_y_;
    two_pan_prev_x_ = cx;
    two_pan_prev_y_ = cy;
    if (int32_t(two_pan_acc_x_) != 0 || int32_t(two_pan_acc_y_) != 0) {
      const int pan_action = action(
          GHOST_kIOSGestureTwoFingerDrag, GHOST_kIOSPointerFinger, cx, cy);
      if (pan_action == GHOST_kIOSInputPanTwoFingers ||
          pan_action == GHOST_kIOSInputPanTwoFingersAlt)
      {
        sendScroll(cx,
                   cy,
                   two_pan_acc_x_,
                   two_pan_acc_y_,
                   true,
                   pan_action == GHOST_kIOSInputPanTwoFingersAlt);
      }
      else {
        two_pan_acc_x_ = two_pan_acc_y_ = 0.0f;
      }
    }
  }

  /* The pinch. */
  if (!pinch_on_) {
    if (std::fabs(dist - two_base_dist_) > slop) {
      pinch_on_ = true;
      multi_moved_ = true;
      pinch_prev_dist_ = dist;
      pinch_remainder_ = 0.0;
    }
  }
  else {
    const float previous = pinch_prev_dist_;
    pinch_prev_dist_ = dist;
    if (dist < 1.0f || previous < 1.0f) {
      return;
    }
    pinch_remainder_ += S_PINCH_LOG_SCALE * std::log(double(dist) / double(previous));
    const double relative = std::round(pinch_remainder_);
    pinch_remainder_ -= relative;
    if (relative != 0.0) {
      const int zoom_action = action(GHOST_kIOSGesturePinch, GHOST_kIOSPointerFinger, cx, cy);
      if (zoom_action == GHOST_kIOSInputZoom || zoom_action == GHOST_kIOSInputZoomAlt) {
        system_->pushEvent(std::make_unique<GHOST_EventTrackpad>(
            now(),
            system_->window_,
            GHOST_kTrackpadEventMagnify,
            int32_t(cx),
            int32_t(cy),
            int32_t(relative),
            0,
            false,
            2,
            zoom_action == GHOST_kIOSInputZoomAlt));
      }
    }
  }
}

void GHOST_TouchSAndroid::holdCheck()
{
  if (hold_checked_ || hold_fired_ || pan_began_ || multi_ || fingers_num_ != 1) {
    return;
  }
  const Finger *p = fingerFind(primary_id_);
  if (p == nullptr || now() < first_down_time_ + S_HOLD_MS) {
    return;
  }
  hold_checked_ = true;
  if (std::hypot(p->x - down_x_, p->y - down_y_) > ptToPx(S_HOLD_ALLOWABLE_PT)) {
    return;
  }
  int hold_action = action(GHOST_kIOSGestureHold, GHOST_kIOSPointerFinger, p->x, p->y);
  /* -=S=- 1.03/1.04: a hand resting while the stylus draws is not a hold. In Pencil mode, where
   * a click paints, a hand resting between strokes opens no context menu either: the stylus
   * hovered within the last half second or lifted within the last second and a half. */
  if (stylus_down_) {
    hold_action = GHOST_kIOSInputNone;
  }
  else if (hold_action == GHOST_kIOSInputRightClick && g_pencil_mode) {
    const uint64_t t = now();
    const bool recent = (stylus_hover_known_ && t - stylus_hover_time_ < 500) ||
                        (stylus_lift_known_ && t - stylus_lift_time_ < 1500);
    if (recent && action(GHOST_kIOSGestureTap, GHOST_kIOSPointerFinger, p->x, p->y) ==
                      GHOST_kIOSInputCursorMove)
    {
      hold_action = GHOST_kIOSInputNone;
    }
  }
  switch (hold_action) {
    case GHOST_kIOSInputLeftHoldThenRightClick:
      /* The press goes to Blender at once (it picks up what is under the finger); a lift that
       * never moved makes it the context menu. */
      hold_fired_ = true;
      hold_left_pending_ = true;
      hold_moved_ = false;
      hold_x_ = p->x;
      hold_y_ = p->y;
      sendCursor(p->x, p->y, GHOST_TABLET_DATA_NONE);
      sendButton(GHOST_kButtonMaskLeft, true, GHOST_TABLET_DATA_NONE);
      break;
    case GHOST_kIOSInputRightClick:
      hold_fired_ = true;
      sendCursor(p->x, p->y, GHOST_TABLET_DATA_NONE);
      sendButton(GHOST_kButtonMaskRight, true, GHOST_TABLET_DATA_NONE);
      sendButton(GHOST_kButtonMaskRight, false, GHOST_TABLET_DATA_NONE);
      break;
    default:
      /* No hold here: the touch stays a plain touch. */
      break;
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name A running tool's drag
 * \{ */

void GHOST_TouchSAndroid::toolDragBegin(ToolDrag &drag,
                                        const int action,
                                        const float start_x,
                                        const float start_y)
{
  drag.action = action;
  drag.start_x = start_x;
  drag.start_y = start_y;
  drag.cached_x = drag.cached_y = 0.0f;
  /* Blender may have put its cursor elsewhere since it was last sent from here. */
  drag.cursor_x = float(system_->cursor_x_);
  drag.cursor_y = float(system_->cursor_y_);
  int32_t cursor_x = 0, cursor_y = 0;
  if (g_cursor_fn && system_->window_ && g_cursor_fn(system_->window_, &cursor_x, &cursor_y)) {
    drag.cursor_x = float(cursor_x);
    drag.cursor_y = float(cursor_y);
  }
}

void GHOST_TouchSAndroid::toolDragMove(ToolDrag &drag, const float x, const float y)
{
  float to_x = x, to_y = y;
  if (drag.action == GHOST_kIOSInputRelativeMove) {
    const float tx = x - drag.start_x, ty = y - drag.start_y;
    drag.cursor_x += tx - drag.cached_x;
    drag.cursor_y += ty - drag.cached_y;
    drag.cached_x = tx;
    drag.cached_y = ty;
    to_x = drag.cursor_x;
    to_y = drag.cursor_y;
  }
  /* A mouse's move: no pressure or tilt. */
  sendCursor(to_x, to_y, GHOST_TABLET_DATA_NONE);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name A flick's momentum
 * \{ */

void GHOST_TouchSAndroid::sampleAdd(const uint64_t time, const float x, const float y)
{
  samples_[samples_next_] = Sample{time, x, y};
  samples_next_ = (samples_next_ + 1) % SAMPLES_NUM;
  if (samples_len_ < SAMPLES_NUM) {
    samples_len_++;
  }
}

void GHOST_TouchSAndroid::velocity(float &r_vx, float &r_vy) const
{
  r_vx = r_vy = 0.0f;
  if (samples_len_ < 2) {
    return;
  }
  const Sample &last = samples_[(samples_next_ + SAMPLES_NUM - 1) % SAMPLES_NUM];
  const Sample *oldest = nullptr;
  for (int i = 2; i <= samples_len_; i++) {
    const Sample &s = samples_[(samples_next_ + SAMPLES_NUM - i) % SAMPLES_NUM];
    if (last.time - s.time > S_VELOCITY_WINDOW_MS) {
      break;
    }
    oldest = &s;
  }
  if (oldest == nullptr || last.time <= oldest->time) {
    return;
  }
  const float dt = float(last.time - oldest->time) / 1000.0f;
  r_vx = (last.x - oldest->x) / dt;
  r_vy = (last.y - oldest->y) / dt;
}

void GHOST_TouchSAndroid::momentumStart(const float x,
                                        const float y,
                                        const float vx,
                                        const float vy)
{
  momentum_on_ = true;
  momentum_x_ = x;
  momentum_y_ = y;
  momentum_vx_ = vx;
  momentum_vy_ = vy;
  momentum_acc_x_ = momentum_acc_y_ = 0.0f;
  momentum_last_ = momentum_start_ = now();
}

void GHOST_TouchSAndroid::momentumStop()
{
  momentum_on_ = false;
}

void GHOST_TouchSAndroid::momentumTick()
{
  if (!momentum_on_) {
    return;
  }
  const uint64_t time = now();
  if (time <= momentum_last_) {
    return;
  }
  const float dt_ms = float(time - momentum_last_);
  momentum_last_ = time;
  const float decay = float(std::pow(S_MOMENTUM_DECAY_MS, double(dt_ms)));
  momentum_vx_ *= decay;
  momentum_vy_ *= decay;
  if (std::hypot(momentum_vx_, momentum_vy_) < S_MOMENTUM_STOP_PX_S ||
      time - momentum_start_ > S_MOMENTUM_MAX_MS)
  {
    momentumStop();
    return;
  }
  momentum_acc_x_ += momentum_vx_ * dt_ms / 1000.0f;
  momentum_acc_y_ += momentum_vy_ * dt_ms / 1000.0f;
  sendScroll(momentum_x_, momentum_y_, momentum_acc_x_, momentum_acc_y_, false, false);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Stylus
 * \{ */

void GHOST_TouchSAndroid::stylusSideButton(AInputEvent *event, const GHOST_TabletData &tablet)
{
  /* The S Pen's side button: the right button, hovering or touching (as before). */
  const bool side = (AMotionEvent_getButtonState(event) & AMOTION_EVENT_BUTTON_STYLUS_PRIMARY) !=
                    0;
  if (side == system_->stylus_button_down_) {
    return;
  }
  system_->stylus_button_down_ = side;
  system_->buttons_.set(GHOST_kButtonMaskRight, side);
  system_->pushEvent(std::make_unique<GHOST_EventButton>(now(),
                                                         side ? GHOST_kEventButtonDown :
                                                                GHOST_kEventButtonUp,
                                                         system_->window_,
                                                         GHOST_kButtonMaskRight,
                                                         tablet));
}

void GHOST_TouchSAndroid::stylusHover(AInputEvent *event, const int32_t action_type)
{
  const bool exit = action_type == AMOTION_EVENT_ACTION_HOVER_EXIT;
  const GHOST_TabletData tablet = exit ? GHOST_TABLET_DATA_NONE : stylus_tablet(event);
  const float x = ghost_android_scale_input(AMotionEvent_getX(event, 0));
  const float y = ghost_android_scale_input(AMotionEvent_getY(event, 0));
  stylusSideButton(event, tablet);
  const bool follows = action(GHOST_kIOSGestureHover, GHOST_kIOSPointerPencil, x, y) ==
                       GHOST_kIOSInputCursorMove;
  if (!exit) {
    stylus_hover_time_ = now();
    stylus_hover_known_ = true;
  }
  if (exit) {
    /* Out of range: the cursor is parked outside the window a moment later (hoverExitCheck),
     * unless the hover moves nothing here (a running tool's value must not jump). */
    if (follows && !system_->touch_button_down_ && !system_->stylus_button_down_) {
      system_->hover_exit_pending_ = true;
      system_->hover_exit_time_ = now();
    }
    return;
  }
  if (follows) {
    sendCursor(x, y, tablet);
  }
}

int32_t GHOST_TouchSAndroid::stylusMotion(AInputEvent *event, const int32_t action_type)
{
  const GHOST_TabletData tablet = stylus_tablet(event);
  const float x = ghost_android_scale_input(AMotionEvent_getX(event, 0));
  const float y = ghost_android_scale_input(AMotionEvent_getY(event, 0));
  stylusSideButton(event, tablet);

  switch (action_type) {
    case AMOTION_EVENT_ACTION_DOWN: {
      momentumStop();
      system_->hover_exit_pending_ = false;
      stylus_down_ = true;
      stylus_dragging_ = false;
      const int drag_action = action(GHOST_kIOSGestureDrag, GHOST_kIOSPointerPencil, x, y);
      if (is_tool_drag_action(drag_action)) {
        /* A tool runs: the stylus is a finger's drag there (nothing pressed). */
        stylus_drag_ = ToolDrag();
        stylus_drag_.action = drag_action;
        stylus_drag_.start_x = x;
        stylus_drag_.start_y = y;
      }
      else {
        /* The mouse: pressed on contact (a tap is the same click, a drag a left drag). */
        stylus_drag_.action = GHOST_kIOSInputNone;
        sendCursor(x, y, tablet);
        sendButton(GHOST_kButtonMaskLeft, true, tablet);
      }
      break;
    }
    case AMOTION_EVENT_ACTION_MOVE:
      if (!stylus_down_) {
        break;
      }
      if (stylus_drag_.action == GHOST_kIOSInputNone) {
        sendCursor(x, y, tablet);
      }
      else if (stylus_dragging_) {
        toolDragMove(stylus_drag_, x, y);
      }
      else if (std::hypot(x - stylus_drag_.start_x, y - stylus_drag_.start_y) >
               ptToPx(S_DRAG_SLOP_PT))
      {
        stylus_dragging_ = true;
        toolDragBegin(stylus_drag_, stylus_drag_.action, stylus_drag_.start_x, stylus_drag_.start_y);
        toolDragMove(stylus_drag_, x, y);
      }
      break;
    case AMOTION_EVENT_ACTION_UP:
    case AMOTION_EVENT_ACTION_CANCEL:
      if (!stylus_down_) {
        break;
      }
      stylus_down_ = false;
      stylus_lift_time_ = now();
      stylus_lift_known_ = true;
      if (stylus_drag_.action == GHOST_kIOSInputNone) {
        sendCursor(x, y, tablet);
        sendButton(GHOST_kButtonMaskLeft, false, tablet);
      }
      else if (!stylus_dragging_ && action_type == AMOTION_EVENT_ACTION_UP) {
        /* A tap while a tool runs: what the table says (a pointing tool points there). */
        const int tap_action = action(GHOST_kIOSGestureTap, GHOST_kIOSPointerPencil, x, y);
        if (tap_action == GHOST_kIOSInputCursorMove) {
          sendCursor(x, y, tablet);
        }
        else if (tap_action == GHOST_kIOSInputLeftClick) {
          sendCursor(x, y, tablet);
          sendButton(GHOST_kButtonMaskLeft, true, tablet);
          sendButton(GHOST_kButtonMaskLeft, false, tablet);
        }
      }
      stylus_dragging_ = false;
      stylus_drag_.action = GHOST_kIOSInputNone;
      mode_ = Mode::None;
      break;
    default:
      /* Other pointers (a finger beside the stylus) are not part of a stylus stroke. */
      break;
  }
  return 1;
}

/** \} */

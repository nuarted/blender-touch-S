/* SPDX-FileCopyrightText: 2025 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#include <string>
#include "GHOST_WindowIOS.hh"

#include "GHOST_ContextIOS.hh"
#include "GHOST_SystemIOS.hh"
#include "GHOST_WindowManager.hh"

#include "GHOST_Debug.hh"
#include "GHOST_EventButton.hh"
#include "GHOST_EventCursor.hh"
#include "GHOST_EventDragnDrop.hh"
#include "GHOST_EventKey.hh"
#include "GHOST_EventTouch.hh"
#include "GHOST_EventTrackpad.hh"

#import <GameController/GameController.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <UIKit/UIPencilInteraction.h>

#include <unordered_map>

/* -=S=- (usd U3): `GHOST_DropIOS.mm`. */
extern "C" void GHOST_iosDropAttach(void *view);


/** Panel windows open now (see #GHOST_WindowIOS::is_panel_window_). */
static int ghost_ios_panel_count = 0;

/** Classic's "finger held still, then dragged: pick the editor up" exists (Classic Desktop). In
 * Classic Touch's frame editors aren't picked up, so a drag is never "held" there (hand test 3:
 * a stale held drag became a select box). Set by Blender (#GHOST_iosSetEditorPickUp). */
static bool ghost_ios_editor_pick_up = true;
extern "C" void GHOST_iosSetEditorPickUp(const bool on)
{
  ghost_ios_editor_pick_up = on;
}

/** The bar on the on-screen keyboard (Done, Cancel, the text being typed) in Classic Touch's frame.
 * #ghost_ios_editor_pick_up is on in Classic Desktop (and SHARiT's own interface never clears
 * it); Blender turns it off only while Classic Touch's frame is up, so "off" means that frame.
 * There Blender's own field shows what is typed, so the bar comes only for a field the keyboard
 * would cover: lying on the keyboard, it otherwise covers what is under it (the brush popup's
 * grid). Where the keyboard's top is comes from the keyboard's own frame once it has shown. */
static CGFloat ghost_ios_field_bottom = -1.0;  /* The edited field's lower edge, from the top. */
static CGFloat ghost_ios_keyboard_top = -1.0;  /* The keys' top (without the bar); -1: not seen. */
static bool ghost_ios_keyboard_docked = false; /* Full width at the bottom (not floating). */
static CGFloat ghost_ios_view_height = 0.0;
/* Not retained (this file isn't ARC): the main window's, which live as long as the app. */
static UITextField *ghost_ios_text_field = nil;
static UIView *ghost_ios_keyboard_toolbar = nil;

/** The keyboard's frame as its last notification gave it (the screen's space); null: none yet. */
static CGRect ghost_ios_keyboard_rect = CGRectNull;
/** iPadOS's floating keyboard (its notifications give no frame, or a narrow one, or say it hid
 * while the field keeps it): a number pad there has no return key, so the bar (Done, Cancel)
 * always stays with it (hand test 11-22, issue 9: "no confirmation button"). */
static bool ghost_ios_keyboard_floating = false;

@class GHOSTUIWindow;
/** The window whose text field takes the keyboard's input now (one of Blender's fields is being
 * edited there), or nil. Not retained: cleared when the entry ends or the window goes. */
static GHOSTUIWindow *ghost_ios_entry_window = nil;

/** Where the keys are now: the keyboard's last frame against the window as it is at this moment
 * (read a moment after the notification, so right after a rotation too). */
static void ghost_ios_keyboard_read(UITextField *field)
{
  UIWindow *host = field.window;
  if (host == nil || CGRectIsNull(ghost_ios_keyboard_rect)) {
    return;
  }
  const CGRect rect = [host convertRect:ghost_ios_keyboard_rect
                    fromCoordinateSpace:host.screen.coordinateSpace];
  const CGSize size = host.bounds.size;
  const CGFloat bar = field.inputAccessoryView ? field.inputAccessoryView.bounds.size.height : 0.0;
  if (rect.size.height > bar + 40.0 && rect.origin.y < size.height - 40.0) {
    ghost_ios_keyboard_top = rect.origin.y + bar;
    ghost_ios_keyboard_docked = rect.size.width >= size.width - 2.0 &&
                                CGRectGetMaxY(rect) >= size.height - 2.0;
  }
}

static void ghost_ios_keyboard_bar_update(const CGFloat view_height)
{
  UITextField *field = ghost_ios_text_field;
  UIView *toolbar = ghost_ios_keyboard_toolbar;
  if (field == nil || toolbar == nil) {
    return;
  }
  ghost_ios_keyboard_read(field);
  /* Before the keyboard has shown once: a guess that errs towards keeping the bar. */
  const bool known = ghost_ios_keyboard_top > 0.0;
  const CGFloat top = known ? ghost_ios_keyboard_top : view_height * 0.4;
  const bool in_view = !ghost_ios_editor_pick_up && !ghost_ios_keyboard_floating &&
                       (!known || ghost_ios_keyboard_docked) &&
                       ghost_ios_field_bottom >= 0.0 && ghost_ios_field_bottom + 8.0 < top;
  UIView *accessory = in_view ? nil : toolbar;
  ghost_ios_view_height = view_height;
  if (field.inputAccessoryView != accessory) {
    field.inputAccessoryView = accessory;
    [field reloadInputViews];
  }
}

/** Development: [0] the bar is on, [1] the field's lower edge, [2] the keys' top (-1 unseen),
 * [3] the keyboard is docked, [4] the field is the first responder, [5] the window's height. Points from the top. */
extern "C" void GHOST_iosKeyboardBarState(double r_state[6])
{
  r_state[5] = ghost_ios_view_height;
  UITextField *field = ghost_ios_text_field;
  r_state[0] = (field != nil && field.inputAccessoryView != nil) ? 1.0 : 0.0;
  r_state[1] = ghost_ios_field_bottom;
  r_state[2] = ghost_ios_keyboard_top;
  r_state[3] = ghost_ios_keyboard_docked ? 1.0 : 0.0;
  r_state[4] = (field != nil && field.isFirstResponder) ? 1.0 : 0.0;
}

/** Development: types as the keyboard does, or (null) hides the keyboard as its hide key does. */
extern "C" void GHOST_iosKeyboardDev(const char *text)
{
  UITextField *field = ghost_ios_text_field;
  if (field == nil || !field.isFirstResponder) {
    return;
  }
  if (text) {
    [field insertText:[NSString stringWithUTF8String:text]];
  }
  else {
    [field resignFirstResponder];
  }
}

/** Number entry with SHARiT's number pad instead of the keyboard (hand test 11-22, issue 9): the
 * pad's code is SHARiT's (it registers these at startup); GHOST asks it for each number field
 * Blender edits. `wanted`: the pad is used now (not in Desktop, no hardware keyboard). `begin`:
 * the pad for a field at `x, y, w, h` (points, in `view`), its text and name; `changed` as keys
 * are typed, `finished` once (applied or not, with the text). `end`: closes it without a word
 * (Blender ended the entry). `apply`: as a tap outside it. `active`: a pad is up. */
struct GHOST_IOSNumberPad {
  bool (*wanted)(void);
  bool (*begin)(void *view, double x, double y, double w, double h, const char *text,
                const char *label, void *context, void (*changed)(void *context, const char *text),
                void (*finished)(void *context, bool apply, const char *text));
  void (*end)(void);
  void (*apply)(void);
  bool (*active)(void);
};
static GHOST_IOSNumberPad ghost_ios_number_pad = {};
extern "C" void GHOST_iosSetNumberPad(const GHOST_IOSNumberPad *pad)
{
  ghost_ios_number_pad = pad ? *pad : GHOST_IOSNumberPad{};
}
static bool ghost_ios_pad_active()
{
  return ghost_ios_number_pad.active && ghost_ios_number_pad.active();
}

/** Ends the entry in one of Blender's fields (the keyboard's Return: Blender applies the text), if
 * one is being edited; once per entry. SHARiT's native views call it for a touch on them (a touch
 * outside the field applies it, as a click elsewhere does in Blender; only Esc or Cancel
 * cancels). Defined after #GHOSTUIWindow. */
extern "C" void GHOST_iosCommitTextEntry(void);

/* Implemented in GHOST_SystemIOS.mm. */
extern "C" void GHOST_iosLatencyPencilSamples(double oldest, double newest);
extern "C" void GHOST_iosLatencyPencilEnd();
extern "C" void GHOST_iosSceneLog(const char *what);
UIWindowScene *GHOST_iosGetWindowScene();

/* -------------------------------------------------------------------- */
/** \name Windows in Their Own iPad Windows (SHARiT)
 *
 * iPadOS shows each window scene as an iPad window of its own. A Blender window after the first
 * asks for a scene with a user activity naming it; the scene delegate hands the connected scene
 * to it (#GHOST_iosTakeSceneWindow).
 * \{ */

static NSString *const ghost_scene_window_activity = @"com.sharit.window";

static NSMutableDictionary<NSString *, NSValue *> *ghost_pending_scene_windows()
{
  static NSMutableDictionary<NSString *, NSValue *> *pending = [[NSMutableDictionary alloc] init];
  return pending;
}

static NSString *ghost_scene_window_key(const GHOST_WindowIOS *window)
{
  return [NSString stringWithFormat:@"%p", (const void *)window];
}

void GHOST_iosRequestSceneWindow(GHOST_WindowIOS *window)
{

  NSString *key = ghost_scene_window_key(window);
  [ghost_pending_scene_windows() setObject:[NSValue valueWithPointer:window] forKey:key];
  NSUserActivity *activity = [[[NSUserActivity alloc]
      initWithActivityType:ghost_scene_window_activity] autorelease];
  activity.userInfo = @{@"window" : key};
  [[UIApplication sharedApplication]
      requestSceneSessionActivation:nil
                       userActivity:activity
                            options:nil
                       errorHandler:^(NSError *error) {
                         NSLog(@"SHARiT: no iPad window for a Blender window: %@", error);
                       }];
}

GHOST_WindowIOS *GHOST_iosTakeSceneWindow(NSSet<NSUserActivity *> *activities)
{
  for (NSUserActivity *activity in activities) {
    if (![activity.activityType isEqualToString:ghost_scene_window_activity]) {
      continue;
    }
    NSString *key = activity.userInfo[@"window"];
    NSValue *value = key ? ghost_pending_scene_windows()[key] : nil;
    if (value != nil) {
      /* Read before removing: the dictionary holds the only reference (no ARC here). */
      GHOST_WindowIOS *window = static_cast<GHOST_WindowIOS *>(value.pointerValue);
      [ghost_pending_scene_windows() removeObjectForKey:key];
      return window;
    }
  }
  return nullptr;
}

void GHOST_iosForgetSceneWindow(GHOST_WindowIOS *window)
{
  [ghost_pending_scene_windows() removeObjectForKey:ghost_scene_window_key(window)];
}

/** \} */

/* Native iOS interface (GHOST_NativeUIIOS.mm). */
void GHOST_iosNativeUISetHostWindow(UIWindow *window);
bool GHOST_iosNativeUIEnabled();
/* The pie system's two doors for the Pencil's barrel (`GHOST_NativeUIIOS.mm`), called when the
 * input table says so (#GHOST_iosPencilBarrelDoubleTap, #GHOST_iosPencilBarrelSqueeze below). */
bool GHOST_iosPencilSqueeze(CGPoint point, bool has_point, int phase);
bool GHOST_iosPencilDoubleTap();
extern "C" bool GHOST_iosPieSystemActive();
void GHOST_iosNativeUISetPencilPoint(CGPoint point);
void GHOST_iosNativeUISetFingerPoint(CGPoint point);
/* A quick meter is up: the Pencil changes its value (and must not reach Blender). */
bool GHOST_iosNativeUIQuickMeterPencil(CGPoint point, int phase);

// #define IOS_INPUT_LOGGING
#if defined(IOS_INPUT_LOGGING)
#  define IOS_INPUT_LOG(...) NSLog(__VA_ARGS__)
#else
#  define IOS_INPUT_LOG(...)
#endif

// #define IOS_WINDOW_LOGGING
#if defined(IOS_WINDOW_LOGGING)
#  define IOS_WINDOW_LOG(...) NSLog(__VA_ARGS__)
#else
#  define IOS_WINDOW_LOG(...)
#endif

struct TouchData {
  CGPoint pos;
  bool part_of_multitouch = false;
};

typedef struct UserInputEvent {
  enum EventTypes {
    CURSOR_MOVE,
    PAN_GESTURE,
    PAN_GESTURE_TWO_FINGERS,
    PINCH_GESTURE,
    LEFT_BUTTON_DOWN,
    LEFT_BUTTON_UP,
    RIGHT_BUTTON_DOWN,
    RIGHT_BUTTON_UP,
    PENCIL_TAP,
    DOUBLE_TAP,
  };
  EventTypes event_list[10];
  int num_events;
  CGPoint location;
  CGPoint translation;
  CGFloat distance;
  bool pencil_used;
  /** #GHOST_TIOSTouchFlags for the cursor and button events (finger unless the Pencil). */
  uint8_t touch_flags;
  /** The pan and pinch events are read with Alt held (#GHOST_TEventTrackpadData::holdAlt). */
  bool hold_alt = false;

  UserInputEvent(CGPoint *loc, CGPoint *tran, CGFloat *dist, bool pencil)
  {
    num_events = 0;
    location = loc ? *loc : CGPointMake(-1.0f, -1.0f);
    translation = tran ? *tran : CGPointMake(0.0f, 0.0f);
    distance = dist ? *dist : 0.0f;
    pencil_used = pencil;
    touch_flags = pencil ? 0 : GHOST_kIOSTouchFinger;
  }

  void add_event(EventTypes event_type)
  {
    GHOST_ASSERT(num_events <= sizeof(event_list) / sizeof(*event_list),
                 "add_event: Failed to add event");
    event_list[num_events] = event_type;
    num_events++;
  }

  NSString *getEventTypeDesc(EventTypes event_type) const
  {
    switch (event_type) {
      case CURSOR_MOVE:
        return @"CM";
      case PAN_GESTURE:
        return @"PAN";
      case PAN_GESTURE_TWO_FINGERS:
        return @"PAN2F";
      case PINCH_GESTURE:
        return @"PINCH";
      case LEFT_BUTTON_DOWN:
        return @"LB-DOWN";
      case LEFT_BUTTON_UP:
        return @"LB-UP";
      case RIGHT_BUTTON_DOWN:
        return @"RB-DOWN";
      case RIGHT_BUTTON_UP:
        return @"RB-UP";
      case PENCIL_TAP:
        return @"PENCIL-TAP";
      case DOUBLE_TAP:
        return @"DOUBLE-TAP";
    }
    BLI_assert_unreachable();
    return @"Event undefined";
  }

} UserInputEvent;

/* GHOSTUITapGesture interface for capturing taps. */
@interface GHOSTUITapGestureRecognizer : UITapGestureRecognizer
{
  /** When the tap's finger lifted, by the touch's own clock (`UITouch.timestamp`): the time a
   * tap happened, whenever its action gets to run. */
  NSTimeInterval touch_end_time;
}

- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window;
- (NSTimeInterval)touchEndTime;

@end

@implementation GHOSTUITapGestureRecognizer

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *touch in touches) {
    touch_end_time = touch.timestamp;
  }
  [super touchesEnded:touches withEvent:event];
}

- (NSTimeInterval)touchEndTime
{
  return touch_end_time;
}

- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window
{
  CGPoint touch_point = [self locationInView:window->getView()];
  return window->scalePointToWindow(touch_point);
}

@end

/* GHOSTUITapGesture interface for capturing taps. */
/* Frame pacing (GHOST_SystemIOS.mm). */
extern "C" bool GHOST_iosPerfLegacy();
extern "C" void GHOST_iosPerfWake();
/* -=S=-: a window's own pause of its view, told to the idle stop (F7 step 4). */
extern "C" void GHOST_iosLoopViewPauseSet(MTKView *view, bool paused);
extern "C" void GHOST_iosSharitFrameInputBegin();
extern "C" void GHOST_iosHaptic(int kind);
extern "C" void GHOST_iosTouchLog(const char *what);
extern "C" void GHOST_iosHapticSetPoint(void *view, double x, double y);
extern "C" void GHOST_iosPerfPencilMoves(int count);
/* -=S=- (editors, 12-09; decision 44): whether the input table's last answer for a finger was
 * given working with fingers (Preferences > Input > Work with), set by Blender with each answer
 * (#wm_ghost_ios_input_action). A drag notes it when it begins (#pan_fingers_work). */
static bool g_finger_answer_fingers_work = false;
extern "C" void GHOST_iosFingerAnswerFingersWork(bool on)
{
  g_finger_answer_fingers_work = on;
}
/* -=S=- (editors, 12-09; decision 44): Pencil mode is chosen (Preferences > Input > Work with),
 * set by Blender with each finger answer: a resting hand is looked for (#handleLongPress) by
 * the person's choice, not by a Pencil seen. */
static bool g_pencil_mode = false;
extern "C" void GHOST_iosPencilModeSet(bool on)
{
  g_pencil_mode = on;
}
#ifdef WITH_APPLE_CROSSPLATFORM
static bool ghost_ios_forward_pointer(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y);
extern "C" void GHOST_iosForwardPointerFnSet(bool (*fn)(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y));
#endif

/* -=S=- (sculpt, 12-10): where each of a recognizer's touches landed, in its view's points, as
 * the recognizer gets them (first: the view may get a touch's begin later, held back with a later
 * finger's). A touch landing re-bases those already down to where they are now, so a gesture
 * counts from the last finger's landing. */
static void sk_landings_began(NSMapTable<UITouch *, NSValue *> *book, NSSet<UITouch *> *touches,
                              UIView *view)
{
  if (view == nil) {
    return;
  }
  bool any = false;
  for (UITouch *t in touches) {
    if (t.type == UITouchTypeDirect && [book objectForKey:t] == nil) {
      any = true;
    }
  }
  if (!any) {
    return;
  }
  for (UITouch *t in [[book keyEnumerator] allObjects]) {
    [book setObject:[NSValue valueWithCGPoint:[t locationInView:view]] forKey:t];
  }
  for (UITouch *t in touches) {
    if (t.type == UITouchTypeDirect) {
      [book setObject:[NSValue valueWithCGPoint:[t locationInView:view]] forKey:t];
    }
  }
}

static void sk_landings_gone(NSMapTable<UITouch *, NSValue *> *book, NSSet<UITouch *> *touches)
{
  for (UITouch *t in touches) {
    [book removeObjectForKey:t];
  }
}

/* Two touches of the book, where they are and where they landed (window pixels); false unless
 * exactly two. */
static bool sk_landings_two(NSMapTable<UITouch *, NSValue *> *book,
                            GHOST_WindowIOS *window,
                            CGPoint r_now[2],
                            CGPoint r_down[2])
{
  if (book.count != 2) {
    return false;
  }
  int i = 0;
  for (UITouch *t in book) {
    CGPoint now = [t locationInView:window->getView()];
    CGPoint down = [book objectForKey:t].CGPointValue;
    r_now[i] = window->scalePointToWindow(now);
    r_down[i] = window->scalePointToWindow(down);
    i++;
  }
  return true;
}

@interface GHOSTUIPanGestureRecognizer : UIPanGestureRecognizer
{
  CGPoint cached_translation;
  /** The Apple Pencil's samples since the last action (it reports at 240 Hz, the screen
   * refreshes at 120 Hz: UIKit coalesces the ones in between). Retained (manual reference
   * counting). */
  NSMutableArray<UITouch *> *pencil_samples;
  /** -=S=- (sculpt, 12-10): see #sk_landings_began. */
  NSMapTable<UITouch *, NSValue *> *landings;
}
/** -=S=- (sculpt, 12-10): this recognizer's two fingers, now and where they landed. */
- (BOOL)twoFingersNow:(CGPoint *)r_now down:(CGPoint *)r_down window:(GHOST_WindowIOS *)window;
/** Takes the Pencil samples gathered since the last call (the caller owns them). */
- (NSArray<UITouch *> *)takePencilSamples;
- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window;
- (CGPoint)getScaledTranslation:(GHOST_WindowIOS *)window;

- (void)setCachedTranslation:(CGPoint)translation;
- (CGPoint)getCachedTranslation;
@end

@implementation GHOSTUIPanGestureRecognizer

- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window
{
  CGPoint touch_point = [self locationInView:window->getView()];
  return window->scalePointToWindow(touch_point);
}

- (CGPoint)getScaledTranslation:(GHOST_WindowIOS *)window
{
  CGPoint translation = [self translationInView:window->getView()];
  return window->scalePointToWindow(translation);
}

- (CGPoint)getRelativeTranslation:(CGPoint)translation
{
  CGPoint relative_translation;
  relative_translation.x = translation.x - cached_translation.x;
  relative_translation.y = translation.y - cached_translation.y;
  return relative_translation;
}

- (void)setCachedTranslation:(CGPoint)translation
{
  cached_translation = translation;
}

- (CGPoint)getCachedTranslation
{
  return cached_translation;
}

/* -=S=- (12-08, the stray marks in Grease Pencil): the samples are one Pencil touch's. A touch
 * that never became a drag (a tap, a dot, a tap on a control: it moves under UIKit's ten points)
 * left its samples here, and the next stroke's first move sent them: a line to where the Pencil
 * last tapped and back. Dropped when a Pencil touch begins and when the recognizer starts over. */
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      [pencil_samples removeAllObjects];
    }
  }
  if (landings == nil) {
    landings = [[NSMapTable strongToStrongObjectsMapTable] retain];
  }
  sk_landings_began(landings, touches, self.view);
  [super touchesBegan:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  sk_landings_gone(landings, touches);
  [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  sk_landings_gone(landings, touches);
  [super touchesCancelled:touches withEvent:event];
}

- (BOOL)twoFingersNow:(CGPoint *)r_now down:(CGPoint *)r_down window:(GHOST_WindowIOS *)window
{
  return sk_landings_two(landings, window, r_now, r_down) ? YES : NO;
}

- (void)reset
{
  [pencil_samples removeAllObjects];
  [landings removeAllObjects];
  [super reset];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  /* Before the action runs (from super): the samples of this very event. */
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      NSArray<UITouch *> *coalesced = [event coalescedTouchesForTouch:touch];
      if (coalesced.count > 0) {
        GHOST_iosLatencyPencilSamples(coalesced.firstObject.timestamp,
                                      coalesced.lastObject.timestamp);
        if (pencil_samples == nil) {
          pencil_samples = [[NSMutableArray alloc] init];
        }
        [pencil_samples addObjectsFromArray:coalesced];
      }
      break;
    }
  }
  [super touchesMoved:touches withEvent:event];
}

- (NSArray<UITouch *> *)takePencilSamples
{
  NSArray<UITouch *> *samples = pencil_samples ? [[pencil_samples copy] autorelease] : @[];
  [pencil_samples removeAllObjects];
  return samples;
}

- (void)dealloc
{
  [pencil_samples release];
  [landings release];
  [super dealloc];
}
@end

@interface GHOSTUIHoverGestureRecognizer : UIHoverGestureRecognizer
- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window;
@end

@implementation GHOSTUIHoverGestureRecognizer

- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window
{
  CGPoint touch_point = [self locationInView:window->getView()];
  return window->scalePointToWindow(touch_point);
}
@end

@interface GHOSTUIPinchGestureRecognizer : UIPinchGestureRecognizer
{
  CGFloat cached_distance;
  /** -=S=- (sculpt, 12-10): see #sk_landings_began. */
  NSMapTable<UITouch *, NSValue *> *landings;
}
/** -=S=- (sculpt, 12-10): this recognizer's two fingers, now and where they landed. */
- (BOOL)twoFingersNow:(CGPoint *)r_now down:(CGPoint *)r_down window:(GHOST_WindowIOS *)window;
- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window touch_id:(int)touch_id;
- (CGFloat)getScaledDistance:(GHOST_WindowIOS *)window;
- (CGPoint)getPinchMidpoint:(GHOST_WindowIOS *)window;
- (void)setCachedDistance:(CGFloat)distance;
- (CGFloat)getCachedDistance;
@end

@implementation GHOSTUIPinchGestureRecognizer
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (landings == nil) {
    landings = [[NSMapTable strongToStrongObjectsMapTable] retain];
  }
  sk_landings_began(landings, touches, self.view);
  [super touchesBegan:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  sk_landings_gone(landings, touches);
  [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  sk_landings_gone(landings, touches);
  [super touchesCancelled:touches withEvent:event];
}

- (void)reset
{
  [landings removeAllObjects];
  [super reset];
}

- (void)dealloc
{
  [landings release];
  [super dealloc];
}

- (BOOL)twoFingersNow:(CGPoint *)r_now down:(CGPoint *)r_down window:(GHOST_WindowIOS *)window
{
  return sk_landings_two(landings, window, r_now, r_down) ? YES : NO;
}

- (CGPoint)getScaledTouchPoint:(GHOST_WindowIOS *)window touch_id:(int)touch_id
{
  CGPoint touch_point = [self locationOfTouch:touch_id inView:window->getView()];
  return window->scalePointToWindow(touch_point);
}

- (CGFloat)getScaledDistance:(GHOST_WindowIOS *)window
{
  CGPoint touch_point0 = [self locationOfTouch:0 inView:window->getView()];
  CGPoint touch_point1 = [self locationOfTouch:1 inView:window->getView()];
  touch_point0 = window->scalePointToWindow(touch_point0);
  touch_point1 = window->scalePointToWindow(touch_point1);
  float dx = touch_point1.x - touch_point0.x;
  float dy = touch_point1.y - touch_point0.y;
  CGFloat point_distance = sqrt(dx * dx + dy * dy);
  return point_distance;
}

- (CGPoint)getPinchMidpoint:(GHOST_WindowIOS *)window
{
  CGPoint touch_point0 = [self locationOfTouch:0 inView:window->getView()];
  CGPoint touch_point1 = [self locationOfTouch:1 inView:window->getView()];
  touch_point0 = window->scalePointToWindow(touch_point0);
  touch_point1 = window->scalePointToWindow(touch_point1);
  CGPoint midPoint = CGPointMake((touch_point0.x + touch_point1.x) / 2.0f,
                                 (touch_point0.y + touch_point1.y) / 2.0f);
  return midPoint;
}

- (void)setCachedDistance:(CGFloat)distance
{
  cached_distance = distance;
}

- (CGFloat)getCachedDistance
{
  return cached_distance;
}
@end

/* GHOSTUIWindow interface. */
/* -------------------------------------------------------------------- */
/** \name Hardware Keyboard: Whose Keys (SHARiT, editors, 12-08)
 *
 * UIKit gives a hardware keyboard's key presses to the responder holding the keyboard, then up
 * its responder chain; Blender's window (#GHOSTUIWindow) gets the presses no responder before it
 * took, and gives them to Blender (#GHOST_SystemIOS::handleKeyEvent) only when the keyboard is
 * Blender's: none of SHARiT's native text fields, number pad, menus, pies or sheets holds it (each
 * takes its own keys first; the rest are dropped while it is up, never run in Blender under it).
 * Blender's own text entry types through its hidden field (#popupOnscreenKeyboard), so it is not
 * Blender's keyboard either: its text goes as the field's edits. Blender's view controller holds
 * the keyboard for Blender (it becomes the first responder when Blender's view is touched and
 * when a native field is done), so that the presses come up through Blender's window.
 * \{ */

static UIResponder *ghost_ios_found_responder = nil;

@interface UIResponder (GHOSTKeyboardResponder)
- (void)ghost_ios_nameKeyboardResponder:(id)sender;
@end

@implementation UIResponder (GHOSTKeyboardResponder)
/** Sent to the first responder (an action sent to nil): it names itself. */
- (void)ghost_ios_nameKeyboardResponder:(id)sender
{
  ghost_ios_found_responder = self;
}
@end

/** The responder holding the keyboard, or nil when none does (the action then reaches a window, a
 * scene or the application). */
static UIResponder *ghost_ios_keyboard_responder()
{
  ghost_ios_found_responder = nil;
  [UIApplication.sharedApplication sendAction:@selector(ghost_ios_nameKeyboardResponder:)
                                           to:nil
                                         from:nil
                                     forEvent:nil];
  UIResponder *found = ghost_ios_found_responder;
  ghost_ios_found_responder = nil;
  if ([found isKindOfClass:UIWindow.class] || [found isKindOfClass:UIScene.class] ||
      [found isKindOfClass:UIApplication.class] ||
      found == (UIResponder *)UIApplication.sharedApplication.delegate)
  {
    return nil;
  }
  return found;
}

/** Blender's own: its view, or the view controller whose view it is. */
static bool ghost_ios_responder_is_blenders(UIResponder *responder)
{
  if ([responder isKindOfClass:MTKView.class]) {
    return true;
  }
  return [responder isKindOfClass:UIViewController.class] &&
         [((UIViewController *)responder).viewIfLoaded isKindOfClass:MTKView.class];
}

/** The keys go to Blender now: no native text entry, number pad or other responder of SHARiT's
 * holds the keyboard. */
static bool ghost_ios_keys_reach_blender()
{
  if (ghost_ios_pad_active()) {
    return false;
  }
  UIResponder *first = ghost_ios_keyboard_responder();
  return first == nil || ghost_ios_responder_is_blenders(first);
}

extern "C" bool GHOST_iosKeysReachBlender(void)
{
  return ghost_ios_keys_reach_blender();
}

/** \} */

@interface GHOSTUIWindow : UIWindow <UIGestureRecognizerDelegate, UIPencilInteractionDelegate>
{
  GHOST_SystemIOS *system;
  GHOST_WindowIOS *window;

  GHOSTUITapGestureRecognizer *tap_gesture_recognizer;
  /** -=S=- (12-08): the Apple Pencil's own tap and drag. They shared the fingers' recognizers,
   * which follow one touch: a hand resting on the glass held it, and the Pencil could neither
   * tap nor draw until the hand lifted. */
  GHOSTUITapGestureRecognizer *pencil_tap_gesture_recognizer;
  GHOSTUIPanGestureRecognizer *pencil_pan_gesture_recognizer;
  /** The fingers' drag is live (its end is still to be handled) / is to be ignored until it
   * ends (it began while the Pencil was down, or the Pencil came down during it). */
  bool finger_pan_live;
  bool finger_pan_dropped;
  GHOSTUITapGestureRecognizer *tap2f_gesture_recognizer;
  GHOSTUITapGestureRecognizer *tap3f_gesture_recognizer;
  GHOSTUITapGestureRecognizer *tap4f_gesture_recognizer;
  GHOSTUIPanGestureRecognizer *pan_gesture_recognizer;
  GHOSTUIPanGestureRecognizer *pan2f_gesture_recognizer;
  GHOSTUIPinchGestureRecognizer *zoom_gesture_recognizer;
  GHOSTUIHoverGestureRecognizer *hover_gesture_recognizer;
  UILongPressGestureRecognizer *long_press_gesture_recognizer;
  UIPencilInteraction *pencil_interaction;
  UIScreenEdgePanGestureRecognizer *edge_swipe_left;
  UIScreenEdgePanGestureRecognizer *edge_swipe_right;
  // GHOSTUILongPressGestureRecognizer *long_press_gesture_recognizer;

  /* Data from the Apple pencil */
  UITouch *current_pencil_touch;
  GHOST_TabletData tablet_data;
  bool last_tap_with_pencil;
  /* True while the single-touch pan was started by the Apple Pencil. */
  bool pan_with_pencil;

  /* Touch navigation (fingers over a 3D View or 2D view's main region). */
  /** #GHOST_TTouchRegionFlags where the current single-finger pan started. */
  int pan_region_flags;
  /** SHARiT's input table (#inputAction): what the current single-touch drag is
   * (#GHOST_TIOSInputAction), what its fast lift would be, and what the current hold is. */
  int pan_action;
  int pan_flick_action;
  /** -=S=- (editors, 12-09): the current finger drag's answer was given working with fingers. */
  bool pan_fingers_work;
  int long_press_action;
  /** Where the cursor was last sent (window coordinates), and where a drag that moves it by
   * its own travel has brought it (#GHOST_kIOSInputRelativeMove). */
  CGPoint last_cursor_point;
  bool last_cursor_known;
  CGPoint relative_cursor_point;
  /** Where the current single-finger navigation pan started (its events stay in that region). */
  CGPoint pan_start_point;
  /** Where the last finger and the last Pencil touch landed, in window pixels: a drag starts
   * there, not where UIKit knew it for a drag (about 10 points on). */
  CGPoint pan_start_offset;
  CGPoint finger_down_point;
  bool finger_down_known;
  CGPoint pencil_down_point;
  bool pencil_down_known;
  /** -=S=-: when the Pencil last hovered over this view (a hand resting meanwhile is no hold). */
  NSTimeInterval pencil_hover_time;
  /** -=S=-: when the Pencil last lifted off this view. */
  NSTimeInterval pencil_lift_time;
  /** -=S=-: where the running click-drag last was (a cancelled one releases there). */
  CGPoint pan_last_point;
  bool pan_last_known;
  /** Time and place of the last finger tap in a navigation region, for double taps. */
  CFTimeInterval last_nav_tap_time;
  CGPoint last_nav_tap_point;
  /** A long press opened the context menu: this touch's tap is not a click. */
  bool long_press_fired;
  /** A second finger touched during this gesture: a one-finger orbit stops for its rest. */
  bool nav_multi_touch;
  /** This view's fingers on the glass now (retained). Touch navigation counts these only, never
   * the app's other windows' touches (SHARiT's native views) nor a recognizer's leftover state,
   * so no state can outlive its gesture (hand test 3: one-finger orbit stuck off). */
  NSMutableSet<UITouch *> *active_fingers;
  /** -=S=- (sculpt, 12-09): pan travel not yet sent, one finger's and two fingers' (trackpad
   * events carry whole pixels; the rest goes with the next move). */
  CGPoint pan1_remainder;
  CGPoint pan2_remainder;
  /** -=S=- (sculpt, 12-09): the two-finger pan's and the pinch's travel before UIKit recognized
   * them is still to be made up (see #handlePan2f, #handleZoom). */
  bool pan2_catch_up;
  bool pinch_catch_up;
  /** The pinch's spread when UIKit recognized it (window pixels). */
  CGFloat pinch_first_distance;
  /** Pinch zoom amount not yet sent (#handleZoom sends whole units). */
  CGFloat pinch_remainder;

  /* Classic interface touch interaction. */
  /** The finger touch last given a touch-down highlight (identity only, not retained). */
  void *feedback_touch;
  /** Its time: UIKit reuses UITouch objects, so a new finger can come in the object of the last
   * one; the pair (object, time) tells them apart (hand test 3: a stale finger-down time made
   * every quick drag a "held" one, which picks an editor up, so one-finger orbit stopped). */
  NSTimeInterval feedback_touch_time;
  /** Trace: moves of the current drag. */
  int nav_trace_count;
  /** When the current finger touched down (UITouch timestamp, system uptime). */
  NSTimeInterval finger_down_time;
  /** This pan started after the finger was held still (Classic: move the editor). */
  /** A pan began during the current finger touch (a long press then isn't a context menu). */
  bool pan_began_this_touch;
  /** Classic: a long press in progress (it picked the editor up; a lift in place is the
   * context menu). */
  bool long_press_pending;
  /** The long press moved beyond a few points (it's moving the editor, not a context menu). */
  bool long_press_moved;
  CGPoint long_press_point;
  /** Momentum after a finger flick over a scrollable region: velocity in window pixels/s. */
  CADisplayLink *momentum_link;
  CGPoint momentum_velocity;
  CGPoint momentum_point;
  CFTimeInterval momentum_last_time;
  CFTimeInterval momentum_start_time;

  /* Keyboard handling. */
  UITextField *text_field;
  NSString *original_text;
  bool onscreen_keyboard_active;
  /** The entry's Return has gone to Blender (it ends the entry; one per entry: a second would
   * reach the button under the pointer once the entry has ended). */
  bool entry_return_sent;
  /** The entry's text-edit key (#handleKeyboardEditChange) is down in Blender's event state: its
   * one release goes when the entry ends (#hideOnscreenKeyboard). */
  bool entry_text_key_down;
  /** The entry types with SHARiT's number pad, not the keyboard. */
  bool entry_pad;
  const char *text_field_string;
  /** Our own copy of the keyboard text: `UTF8String` points into the NSString, which UIKit can
   * free at any time (deleting all text left Blender a dangling or null pointer: a crash). */
  std::string keyboard_text;
  GHOST_KeyboardProperties current_keyboard_properties;
  bool external_keyboard_connected;

  /* Toolbar */
  bool toolbar_enabled;
  UIToolbar *toolbar;
  UIBarButtonItem *toolbar_tip_item;
  UIBarButtonItem *toolbar_live_text_item;
  UIBarButtonItem *toolbar_done_editing_item;
  UIBarButtonItem *toolbar_cancel_editing_item;
}

- (void)setSystemAndWindowIOS:(GHOST_SystemIOS *)sysCocoa windowIOS:(GHOST_WindowIOS *)winCocoa;
/* Its GHOST window is being destroyed: nothing here may reach it afterwards. */
- (void)windowIOSWillClose;

/* Blender event generation. */
- (void)generateUserInputEvents:(const UserInputEvent &)event_info;
/* The same with the tablet data of this call (not the window's own, which the Pencil updates). */
- (void)generateUserInputEvents:(const UserInputEvent &)event_info
                         tablet:(const GHOST_TabletData &)tablet;

/* Gesture recognizers. */
- (void)registerGestureRecognizers;

/* Touch navigation's state (development self-test). */
- (BOOL)navMultiTouch;
- (NSUInteger)ownFingerCount;
- (BOOL)panHeld;
- (int)panRegionFlags;
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer;
- (void)handleTap:(GHOSTUITapGestureRecognizer *)sender;
- (void)handlePan:(GHOSTUIPanGestureRecognizer *)sender;
- (void)handlePan2f:(GHOSTUIPanGestureRecognizer *)sender;
- (void)handleZoom:(GHOSTUIPinchGestureRecognizer *)sender;

/* On screen keyboard handling */
- (UITextField *)getUITextField;
- (const GHOST_TabletData)getTabletData;
- (void)setCurrentPencilTouch:(UITouch *)touch;
- (BOOL)pencilIsDown;
- (void)sendPencilSamples:(NSArray<UITouch *> *)samples;
- (GHOST_TSuccess)popupOnscreenKeyboard:(const GHOST_KeyboardProperties &)keyboard_properties;
- (GHOST_TSuccess)hideOnscreenKeyboard;
- (const char *)getLastKeyboardString;
@end

@interface GHOSTUIWindow ()
- (BOOL)pencilBarrelDoubleTap;
/** A hardware key pressed or released, as UIKit gives it (`UIPress.key`): to Blender when the keys
 * are Blender's (#ghost_ios_keys_reach_blender). YES: taken (Blender's, or Esc ending Blender's
 * own text entry). (editors, 12-08) */
- (BOOL)ghostKey:(long)usage
      characters:(NSString *)characters
        ignoring:(NSString *)ignoring
           flags:(long)flags
            down:(BOOL)down;
/** Blender's view controller holds the keyboard, unless a text entry or the number pad has it. */
- (void)ghostClaimKeyboard;
- (BOOL)pencilBarrelSqueezePhase:(int)phase at:(CGPoint)point hasPoint:(BOOL)has_point;
@end

/**
 * The main window's iPad window: the test bench's barrel gestures come in there
 * (#GHOST_iosPencilBarrelSqueeze). Only the main window sets it (the GHOST_WindowIOS
 * constructor), and its #windowIOSWillClose clears it: it never outlives its window. A person's
 * squeeze or double tap acts on the window whose Pencil interaction heard it (its delegate is that
 * window), not through this. (Until 12-04 every window took it as it opened, Preferences and
 * other panels too, and kept it after it closed: a squeeze then reached the freed GHOST window,
 * the bench app's quits.)
 */
static GHOSTUIWindow *g_pencil_window = nil;

/* -=S=- (12-08): an Apple Pencil is in use: one has touched or hovered since the app started
 * (never reset within a run of the app), or iPadOS's own "Only Draw with Apple Pencil" is on.
 * From then on a finger held where a click paints is a resting hand, not a press (the input
 * table's `finger_hold_view3d_paint_pencil`). */
static bool g_pencil_seen = false;
extern "C" bool GHOST_iosPencilSeen()
{
  return g_pencil_seen || UIPencilInteraction.prefersPencilOnlyDrawing;
}

/** iPadOS's Pencil setting made up by the test bench: -1 the system's own, 0 as if set to
 * something, 1 as if set to Ignore. */
static int g_bench_pencil_setting = -1;

/**
 * iPadOS's own setting for a gesture of the Pencil's barrel says Ignore
 * (`UIPencilInteraction.preferredTapAction`, `UIPencilInteraction.preferredSqueezeAction`:
 * `UIPencilPreferredActionIgnore`). The one place SHARiT reads it; the input table's barrel
 * rows take it as an input.
 */
extern "C" bool GHOST_iosPencilSettingIgnored(int gesture)
{
  if (g_bench_pencil_setting >= 0) {
    return g_bench_pencil_setting == 1;
  }
  if (gesture == GHOST_kIOSGestureBarrelSqueeze) {
    if (@available(iOS 17.5, *)) {
      return UIPencilInteraction.preferredSqueezeAction == UIPencilPreferredActionIgnore;
    }
    return false;
  }
  return UIPencilInteraction.preferredTapAction == UIPencilPreferredActionIgnore;
}

/** Development (the test bench): the setting made up (see #g_bench_pencil_setting). */
extern "C" void GHOST_iosPencilSettingBench(int ignore)
{
  g_bench_pencil_setting = ignore;
}

/** The barrel's double tap and squeeze at the door the window's Pencil delegate uses (also the
 * test bench's): through the input table. Each returns whether the pie system is on. */
extern "C" bool GHOST_iosPencilBarrelDoubleTap()
{
  GHOSTUIWindow *view = g_pencil_window;
  return view != nil && [view pencilBarrelDoubleTap];
}

extern "C" bool GHOST_iosPencilBarrelSqueeze(CGPoint point, bool has_point, int phase)
{
  GHOSTUIWindow *view = g_pencil_window;
  return view != nil && [view pencilBarrelSqueezePhase:phase at:point hasPoint:has_point];
}

@implementation GHOSTUIWindow
- (void)setSystemAndWindowIOS:(GHOST_SystemIOS *)sys windowIOS:(GHOST_WindowIOS *)win
{
  system = sys;
  window = win;
#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: native editor canvases hand gestures to Blender through this window. */
  GHOST_iosForwardPointerFnSet(ghost_ios_forward_pointer);
#endif
  text_field = nil;
  original_text = nil;
  onscreen_keyboard_active = false;
  entry_text_key_down = false;
  text_field_string = nullptr;
  current_pencil_touch = nil;
  tablet_data = GHOST_TABLET_DATA_NONE;
  toolbar_enabled = true;
  toolbar = nil;
  last_tap_with_pencil = false;
  pan_with_pencil = false;
  pan_region_flags = 0;
  pan_action = GHOST_kIOSInputNone;
  pan_flick_action = GHOST_kIOSInputNone;
  pan_fingers_work = false;
  long_press_action = GHOST_kIOSInputNone;
  last_cursor_point = CGPointZero;
  last_cursor_known = false;
  relative_cursor_point = CGPointZero;
  pan_start_point = CGPointZero;
  last_nav_tap_time = 0.0;
  last_nav_tap_point = CGPointZero;
  long_press_fired = false;
  nav_multi_touch = false;
  active_fingers = [[NSMutableSet alloc] init];
  pinch_remainder = 0.0;
  feedback_touch = nullptr;
  finger_down_time = 0.0;
  pan_start_offset = CGPointZero;
  finger_down_known = false;
  pencil_down_known = false;
  pencil_hover_time = 0.0;
  pencil_lift_time = 0.0;
  finger_pan_live = false;
  finger_pan_dropped = false;
  pan_last_point = CGPointZero;
  pan_last_known = false;
  pan_began_this_touch = false;
  long_press_pending = false;
  long_press_moved = false;
  long_press_point = CGPointZero;
  momentum_link = nil;
  momentum_velocity = CGPointZero;
  momentum_point = CGPointZero;
  momentum_last_time = 0.0;
  momentum_start_time = 0.0;
  external_keyboard_connected = [GCKeyboard coalescedKeyboard] != nil;

  /* Register for notifications of chnanges to the onscreen keyboard. */
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(keyboardWillChange:)
                                               name:UIKeyboardWillChangeFrameNotification
                                             object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(keyboardWillChange:)
                                               name:UIKeyboardWillShowNotification
                                             object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(keyboardWillChange:)
                                               name:UIKeyboardWillHideNotification
                                             object:nil];

  /* (editors, 12-08) A native text field or view done typing: the keyboard back to Blender. */
  for (NSNotificationName name :
       {UITextFieldTextDidEndEditingNotification, UITextViewTextDidEndEditingNotification})
  {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ghostTextEditingEnded:)
                                                 name:name
                                               object:nil];
  }

  /* Check whether we've linked the GameController framework. */
  if (&GCKeyboardDidConnectNotification != NULL) {
    /* Register for notifcations an external keyboard has been added/removed. */
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(externalKeyboardChange:)
                                                 name:GCKeyboardDidConnectNotification
                                               object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(externalKeyboardChange:)
                                                 name:GCKeyboardDidDisconnectNotification
                                               object:nil];
  }
}

/** While a panel window is open (Preferences over the main window), the window a touch lands in
 * takes the keyboard, as clicking a window does on the desktop. Without a panel this does
 * nothing: the main window keeps the keyboard as before. */
- (void)sendEvent:(UIEvent *)event
{
  /* A touch in another window than the one whose field is being edited (outside the
   * Preferences panel while typing in it): the entry ends and applies, as a click elsewhere does
   * in Blender (hand test 11-22, issue 9: the keyboard went and the value was never applied).
   * In the same window, Blender's own click outside the field does it. */
  if (event.type == UIEventTypeTouches && ghost_ios_entry_window != nil &&
      ghost_ios_entry_window != self)
  {
    for (UITouch *touch in event.allTouches) {
      if (touch.window == self && touch.phase == UITouchPhaseBegan) {
        GHOST_iosCommitTextEntry();
        break;
      }
    }
  }
  if (ghost_ios_panel_count > 0 && event.type == UIEventTypeTouches && !self.isKeyWindow &&
      window != nullptr)
  {
    for (UITouch *touch in event.allTouches) {
      if (touch.window == self && touch.phase == UITouchPhaseBegan) {
        [self makeKeyWindow];
        system->focusWindow(window);
        break;
      }
    }
  }
  [super sendEvent:event];
}

/* Hardware keyboard (editors, 12-08): the presses no responder before Blender's window took. */

- (BOOL)ghostKey:(long)usage
      characters:(NSString *)characters
        ignoring:(NSString *)ignoring
           flags:(long)flags
            down:(BOOL)down
{
  if (window == nullptr) {
    return NO; /* Its window has closed (#windowIOSWillClose). */
  }
  if (down && !ghost_ios_keys_reach_blender()) {
    /* Not Blender's keys. Esc that Blender's own text entry's field let through cancels the entry,
     * as the keyboard bar's Cancel does (Return is the field's own: #handleKeyboardReturn). */
    if (usage == UIKeyboardHIDUsageKeyboardEscape && ghost_ios_entry_window != nil &&
        ghost_ios_keyboard_responder() == ghost_ios_text_field)
    {
      [ghost_ios_entry_window handleCancelButton];
      return YES;
    }
    return NO;
  }
  GHOST_IOSKeyPress press;
  press.window = window;
  press.usage = usage;
  press.characters = characters.UTF8String;
  press.characters_ignoring = ignoring.UTF8String;
  press.modifier_flags = flags;
  press.down = down;
  /* (A release always goes: the system lets go only of keys Blender was told were pressed, and
   * says so.) */
  return system->handleKeyEvent(&press) == GHOST_kSuccess;
}

- (void)ghostPresses:(NSSet<UIPress *> *)presses down:(BOOL)down rest:(NSMutableSet *)rest
{
  for (UIPress *press in presses) {
    UIKey *key = press.key;
    if (key == nil || ![self ghostKey:key.keyCode
                           characters:key.characters
                             ignoring:key.charactersIgnoringModifiers
                                flags:key.modifierFlags
                                 down:down])
    {
      [rest addObject:press];
    }
  }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  NSMutableSet *rest = [NSMutableSet set];
  [self ghostPresses:presses down:YES rest:rest];
  if (rest.count > 0) {
    [super pressesBegan:rest withEvent:event];
  }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  NSMutableSet *rest = [NSMutableSet set];
  [self ghostPresses:presses down:NO rest:rest];
  if (rest.count > 0) {
    [super pressesEnded:rest withEvent:event];
  }
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  NSMutableSet *rest = [NSMutableSet set];
  [self ghostPresses:presses down:NO rest:rest];
  if (rest.count > 0) {
    [super pressesCancelled:rest withEvent:event];
  }
}

- (void)ghostClaimKeyboard
{
  if (window == nullptr || ghost_ios_pad_active()) {
    return;
  }
  UIResponder *first = ghost_ios_keyboard_responder();
  if ([first conformsToProtocol:@protocol(UIKeyInput)]) {
    return; /* Typing goes on there (Blender's own entry ends with its own click elsewhere). */
  }
  UIViewController *controller = self.rootViewController;
  if (controller != nil && first != controller && controller.canBecomeFirstResponder) {
    [controller becomeFirstResponder];
  }
}

- (void)ghostTextEditingEnded:(NSNotification *)note
{
  /* After the field has let go (the next turn of the loop), if nothing else took the keyboard. */
  dispatch_async(dispatch_get_main_queue(), ^{
    if (window != nullptr && self.isKeyWindow && ghost_ios_keyboard_responder() == nil) {
      [self ghostClaimKeyboard];
    }
  });
}

- (void)dealloc
{
  if (ghost_ios_entry_window == self) {
    ghost_ios_entry_window = nil;
  }
  if (g_pencil_window == self) {
    g_pencil_window = nil;
  }
  [active_fingers release];
  active_fingers = nil;
  [original_text release];
  original_text = nil;
  [self stopMomentum];
  [pencil_interaction release];
  pencil_interaction = nil;
  [super dealloc];
}

- (void)windowIOSWillClose
{
  /* Called from #~GHOST_WindowIOS while the window is still whole. UIKit may keep this object a
   * moment longer than the GHOST window (its own references; the momentum's display link): every
   * way in from outside is stopped here at its source, and `window` is cleared. The entries that
   * may still come (a notification on its way, a touch already begun, the text field's and the
   * number pad's callbacks) check it. (Editors' review, 12-04.) */
  if (window == nullptr) {
    return;
  }
  /* The momentum's display link holds this object and ticks into `window` every frame. */
  [self stopMomentum];
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  self.userInteractionEnabled = NO;
  UIView *view = window->getView();
  for (UIGestureRecognizer **recognizer : {(UIGestureRecognizer **)&tap_gesture_recognizer,
                                           (UIGestureRecognizer **)&pencil_tap_gesture_recognizer,
                                           (UIGestureRecognizer **)&pencil_pan_gesture_recognizer,
                                           (UIGestureRecognizer **)&tap2f_gesture_recognizer,
                                           (UIGestureRecognizer **)&tap3f_gesture_recognizer,
                                           (UIGestureRecognizer **)&tap4f_gesture_recognizer,
                                           (UIGestureRecognizer **)&pan_gesture_recognizer,
                                           (UIGestureRecognizer **)&pan2f_gesture_recognizer,
                                           (UIGestureRecognizer **)&zoom_gesture_recognizer,
                                           (UIGestureRecognizer **)&edge_swipe_left,
                                           (UIGestureRecognizer **)&edge_swipe_right,
                                           (UIGestureRecognizer **)&hover_gesture_recognizer,
                                           (UIGestureRecognizer **)&long_press_gesture_recognizer})
  {
    if (*recognizer != nil) {
      [view removeGestureRecognizer:*recognizer];
      (*recognizer).delegate = nil;
      [*recognizer removeTarget:self action:nil];
      [*recognizer release];
      *recognizer = nil;
    }
  }
  if (pencil_interaction != nil) {
    pencil_interaction.delegate = nil;
    [view removeInteraction:pencil_interaction];
    [pencil_interaction release];
    pencil_interaction = nil;
  }
  if (onscreen_keyboard_active) {
    /* (No key release for a window that is going: Blender drops its events.) */
    entry_text_key_down = false;
    [self hideOnscreenKeyboard];
  }
  if (ghost_ios_entry_window == self) {
    ghost_ios_entry_window = nil;
  }
  if (g_pencil_window == self) {
    g_pencil_window = nil;
  }
  [text_field removeTarget:self action:nil forControlEvents:UIControlEventAllEvents];
  window = nullptr;
}

- (BOOL)navMultiTouch
{
  return nav_multi_touch;
}

- (NSUInteger)ownFingerCount
{
  return active_fingers.count;
}

- (int)panRegionFlags
{
  return int(pan_region_flags);
}

- (void)registerGestureRecognizers
{
  /** Create Gesture recognisers. */
  /* Tap gesture recognizer. */
  tap_gesture_recognizer = [[GHOSTUITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleTap:)];
  tap_gesture_recognizer.delegate = self;
  tap_gesture_recognizer.cancelsTouchesInView = false;
  tap_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:tap_gesture_recognizer];
  /* The Pencil's own (see #pencil_tap_gesture_recognizer). */
  pencil_tap_gesture_recognizer = [[GHOSTUITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleTap:)];
  pencil_tap_gesture_recognizer.delegate = self;
  pencil_tap_gesture_recognizer.cancelsTouchesInView = false;
  pencil_tap_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypePencil) ];
  [window->getView() addGestureRecognizer:pencil_tap_gesture_recognizer];

  /* Two-finger tap gesture recognizer. */
  tap2f_gesture_recognizer = [[GHOSTUITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleTap2F:)];
  tap2f_gesture_recognizer.delegate = self;
  tap2f_gesture_recognizer.cancelsTouchesInView = false;
  tap2f_gesture_recognizer.delaysTouchesBegan = YES;
  tap2f_gesture_recognizer.numberOfTouchesRequired = 2;
  /* -=S=- (12-08): fingers only, as every gesture of several touches: the Pencil with a hand
   * resting beside it is not two fingers (a two-finger tap is Undo), and the Pencil's touch
   * isn't held back for it (`delaysTouchesBegan`). */
  tap2f_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:tap2f_gesture_recognizer];

  /* Three-finger tap gesture recognizer. */
  tap3f_gesture_recognizer = [[GHOSTUITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleTap3F:)];
  tap3f_gesture_recognizer.delegate = self;
  tap3f_gesture_recognizer.cancelsTouchesInView = false;
  tap3f_gesture_recognizer.delaysTouchesBegan = YES;
  tap3f_gesture_recognizer.numberOfTouchesRequired = 3;
  tap3f_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:tap3f_gesture_recognizer];

  /* Four-finger tap gesture recognizer. */
  tap4f_gesture_recognizer = [[GHOSTUITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleTap4F:)];
  tap4f_gesture_recognizer.delegate = self;
  tap4f_gesture_recognizer.cancelsTouchesInView = false;
  tap4f_gesture_recognizer.delaysTouchesBegan = YES;
  tap4f_gesture_recognizer.numberOfTouchesRequired = 4;
  tap4f_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:tap4f_gesture_recognizer];

  /* Pan gesture recognizer - static UI. */
  pan_gesture_recognizer = [[GHOSTUIPanGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handlePan:)];
  pan_gesture_recognizer.delegate = self;
  pan_gesture_recognizer.cancelsTouchesInView = false;
  /* Allow scrolling only with a single finger. */
  pan_gesture_recognizer.minimumNumberOfTouches = 1;
  pan_gesture_recognizer.maximumNumberOfTouches = 1;
  /* Allow finger and pencil. */
  pan_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:pan_gesture_recognizer];
  /* The Pencil's own (see #pencil_pan_gesture_recognizer). */
  pencil_pan_gesture_recognizer = [[GHOSTUIPanGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handlePan:)];
  pencil_pan_gesture_recognizer.delegate = self;
  pencil_pan_gesture_recognizer.cancelsTouchesInView = false;
  pencil_pan_gesture_recognizer.minimumNumberOfTouches = 1;
  pencil_pan_gesture_recognizer.maximumNumberOfTouches = 1;
  pencil_pan_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypePencil) ];
  [window->getView() addGestureRecognizer:pencil_pan_gesture_recognizer];

  /* Pan gesture recognizer - two fingers 3D UI. */
  pan2f_gesture_recognizer = [[GHOSTUIPanGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handlePan2f:)];
  pan2f_gesture_recognizer.delegate = self;
  pan2f_gesture_recognizer.cancelsTouchesInView = false;
  /* Two finger gestures only.  */
  pan2f_gesture_recognizer.minimumNumberOfTouches = 2;
  pan2f_gesture_recognizer.maximumNumberOfTouches = 2;
  /* -=S=-: fingers only. The Pencil and a resting palm are not two fingers (they panned and
   * zoomed the view into the Pencil's stroke, 12-08). */
  pan2f_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:pan2f_gesture_recognizer];

  /* Pinch/Zoom gesture recognizer. */
  zoom_gesture_recognizer = [[GHOSTUIPinchGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleZoom:)];
  zoom_gesture_recognizer.delegate = self;
  zoom_gesture_recognizer.cancelsTouchesInView = false;
  zoom_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ]; /* (As the pan above.) */
  [window->getView() addGestureRecognizer:zoom_gesture_recognizer];

  /* Edge swipe. */
  edge_swipe_left = [[UIScreenEdgePanGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleEdgeSwipe:)];
  edge_swipe_left.edges = UIRectEdgeLeft;
  edge_swipe_left.delegate = self;
  /* -=S=- (12-08): a finger's. The Pencil's stroke from the screen's edge draws (its drag runs
   * beside any finger gesture now, so it would have swiped as well). */
  edge_swipe_left.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:edge_swipe_left];

  edge_swipe_right = [[UIScreenEdgePanGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleEdgeSwipe:)];
  edge_swipe_right.edges = UIRectEdgeRight;
  edge_swipe_right.delegate = self;
  edge_swipe_right.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:edge_swipe_right];

  /* Apple Pencil hover recognizer. */
  hover_gesture_recognizer = [[GHOSTUIHoverGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleHover:)];
  hover_gesture_recognizer.delegate = self;
  [window->getView() addGestureRecognizer:hover_gesture_recognizer];
  current_pencil_touch = nil;

  /* Finger long press: the context menu over a navigation region (touch navigation). */
  long_press_gesture_recognizer = [[UILongPressGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(handleLongPress:)];
  long_press_gesture_recognizer.delegate = self;
  long_press_gesture_recognizer.cancelsTouchesInView = false;
  long_press_gesture_recognizer.minimumPressDuration = 0.6;
  long_press_gesture_recognizer.allowableMovement = 10.0;
  long_press_gesture_recognizer.allowedTouchTypes = @[ @(UITouchTypeDirect) ];
  [window->getView() addGestureRecognizer:long_press_gesture_recognizer];

  /**  Apple Pencil double-tap. */
  pencil_interaction = [[UIPencilInteraction alloc] init];
  pencil_interaction.delegate = self;
  [window->getView() addInteraction:pencil_interaction];
}

/* Turn the user inputs into Blender events.
 * We batch up the events rather than send them directly in the gesture
 * recognisers to ensure we don't interleave events if we detect simultaneous
 * inputs. */
- (void)generateUserInputEvents:(const UserInputEvent &)event_info
{
  @synchronized(self) {
    [self generateUserInputEvents:event_info tablet:tablet_data];
  }
}

- (void)generateUserInputEvents:(const UserInputEvent &)event_info
                         tablet:(const GHOST_TabletData &)tablet
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  /* Lock access to ensure all input-events are received sequentially. */
  @synchronized(self) {
    GHOST_TabletData ev_tablet = tablet;
    ev_tablet.IOSTouch = event_info.touch_flags;
    /* Where haptic feedback plays (in view points). */
    if (event_info.location.x >= 0.0) {
      const CGFloat scale = window->getView().contentScaleFactor;
      GHOST_iosHapticSetPoint((void *)window->getView(),
                              event_info.location.x / scale,
                              event_info.location.y / scale);
    }
    for (int i = 0; i < event_info.num_events; i++) {
      UserInputEvent::EventTypes event_type = event_info.event_list[i];
      IOS_INPUT_LOG(@"%d-%@ %f,%f",
                    i,
                    event_info.getEventTypeDesc(event_type),
                    event_info.location.x,
                    event_info.location.y);

      switch (event_type) {
        case UserInputEvent::EventTypes::CURSOR_MOVE:
          last_cursor_point = event_info.location;
          last_cursor_known = true;
          system->pushEvent(std::make_unique<GHOST_EventCursor>(system->getMilliSeconds(),
                                                                GHOST_kEventCursorMove,
                                                                window,
                                                                event_info.location.x,
                                                                event_info.location.y,
                                                                ev_tablet));
          break;
        case UserInputEvent::EventTypes::PAN_GESTURE:
          system->pushEvent(std::make_unique<GHOST_EventTrackpad>(system->getMilliSeconds(),
                                                                  window,
                                                                  GHOST_kTrackpadEventScroll,
                                                                  event_info.location.x,
                                                                  event_info.location.y,
                                                                  event_info.translation.x,
                                                                  event_info.translation.y,
                                                                  false,
                                                                  1));
          break;
        case UserInputEvent::EventTypes::PAN_GESTURE_TWO_FINGERS:
          system->pushEvent(std::make_unique<GHOST_EventTrackpad>(system->getMilliSeconds(),
                                                                  window,
                                                                  GHOST_kTrackpadEventScroll,
                                                                  event_info.location.x,
                                                                  event_info.location.y,
                                                                  event_info.translation.x,
                                                                  event_info.translation.y,
                                                                  true,
                                                                  2,
                                                                  event_info.hold_alt));
          break;
        case UserInputEvent::EventTypes::LEFT_BUTTON_DOWN:
          system->pushEvent(std::make_unique<GHOST_EventButton>(system->getMilliSeconds(),
                                                                GHOST_kEventButtonDown,
                                                                window,
                                                                GHOST_kButtonMaskLeft,
                                                                ev_tablet));
          break;
        case UserInputEvent::EventTypes::LEFT_BUTTON_UP:
          system->pushEvent(std::make_unique<GHOST_EventButton>(system->getMilliSeconds(),
                                                                GHOST_kEventButtonUp,
                                                                window,
                                                                GHOST_kButtonMaskLeft,
                                                                ev_tablet));
          break;
        case UserInputEvent::EventTypes::RIGHT_BUTTON_DOWN:
          system->pushEvent(std::make_unique<GHOST_EventButton>(system->getMilliSeconds(),
                                                                GHOST_kEventButtonDown,
                                                                window,
                                                                GHOST_kButtonMaskRight,
                                                                ev_tablet));
          break;
        case UserInputEvent::EventTypes::RIGHT_BUTTON_UP:
          system->pushEvent(std::make_unique<GHOST_EventButton>(system->getMilliSeconds(),
                                                                GHOST_kEventButtonUp,
                                                                window,
                                                                GHOST_kButtonMaskRight,
                                                                ev_tablet));
          break;
        case UserInputEvent::EventTypes::DOUBLE_TAP:
          system->pushEvent(std::make_unique<GHOST_EventTouch>(system->getMilliSeconds(),
                                                               window,
                                                               GHOST_kTouchEventDoubleTap,
                                                               event_info.location.x,
                                                               event_info.location.y));
          break;
        case UserInputEvent::EventTypes::PINCH_GESTURE:
          system->pushEvent(std::make_unique<GHOST_EventTrackpad>(system->getMilliSeconds(),
                                                                  window,
                                                                  GHOST_kTrackpadEventMagnify,
                                                                  event_info.location.x,
                                                                  event_info.location.y,
                                                                  event_info.distance,
                                                                  0,
                                                                  false,
                                                                  2,
                                                                  event_info.hold_alt));
          break;
        case UserInputEvent::EventTypes::PENCIL_TAP:
          /* Simulate clicking with the right mouse button. */
          system->pushEvent(std::make_unique<GHOST_EventButton>(system->getMilliSeconds(),
                                                                GHOST_kEventButtonDown,
                                                                window,
                                                                GHOST_kButtonMaskRight,
                                                                ev_tablet));
          break;
        default:
          GHOST_ASSERT(FALSE, "GHOST_SystemIOS::generateUserInputEvents unsupported event type");
      }
    }
  }
}

/** #GHOST_TTouchRegionFlags for a finger touch at a point in window coordinates. */
- (int)touchRegionFlagsAt:(CGPoint)point
{
  GHOST_ISystem::TouchRegionFlagsFn fn = GHOST_ISystem::getTouchRegionFlagsCallback();
  if (fn == nullptr) {
    return 0;
  }
  return fn(window, int32_t(point.x), int32_t(point.y));
}

/**
 * SHARiT's input table (F4, `wm_ios_input_table.cc`): what \a gesture of \a pointer at a point in
 * window coordinates becomes, a #GHOST_TIOSInputAction. Every handler below asks here and only
 * sends what it is told; none decides by itself what a gesture means.
 */
- (int)inputAction:(GHOST_TIOSGesture)gesture pointer:(GHOST_TIOSPointer)pointer at:(CGPoint)point
{
  GHOST_ISystem::IOSInputActionFn fn = GHOST_ISystem::getIOSInputActionCallback();
  if (fn == nullptr) {
    return GHOST_kIOSInputNone;
  }
  return fn(window,
            int32_t(point.x),
            int32_t(point.y),
            int(pointer),
            int(gesture),
            GHOST_iosNativeUIEnabled());
}

/* The long press only starts where the table gives it a meaning, so elsewhere a held finger
 * stays a plain touch. */
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer
{
  if (gestureRecognizer == long_press_gesture_recognizer) {
    CGPoint point = [gestureRecognizer locationInView:window->getView()];
    point = window->scalePointToWindow(point);
    return ([self inputAction:GHOST_kIOSGestureHold pointer:GHOST_kIOSPointerFinger at:point] !=
            GHOST_kIOSInputNone) ?
               YES :
               NO;
  }
  return YES;
}

/* Allow simultaneous gestures for two finger pans and zooms but nothing else. */
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer
{
  /* -=S=- (12-08): the Pencil's tap and drag go on whatever a hand is doing (UIKit stops a
   * recognizer when another one of the view begins, unless told they may run together: a
   * resting hand that slid, or was held, ended the Pencil's stroke). What the hand's gesture
   * may do meanwhile is each handler's to say. */
  for (UIGestureRecognizer *pencils :
       {(UIGestureRecognizer *)pencil_pan_gesture_recognizer,
        (UIGestureRecognizer *)pencil_tap_gesture_recognizer})
  {
    if (gestureRecognizer == pencils || otherGestureRecognizer == pencils) {
      const UIGestureRecognizer *other = gestureRecognizer == pencils ? otherGestureRecognizer :
                                                                        gestureRecognizer;
      /* (The Pencil's own two, and its hover, keep UIKit's rules.) */
      return (other != pencil_pan_gesture_recognizer && other != pencil_tap_gesture_recognizer) ?
                 YES :
                 NO;
    }
  }
  if (gestureRecognizer == pan2f_gesture_recognizer &&
      otherGestureRecognizer == zoom_gesture_recognizer)
  {
    return YES;
  }
  if (gestureRecognizer == pan_gesture_recognizer &&
      otherGestureRecognizer == zoom_gesture_recognizer)
  {
    return YES;
  }
  /* Touch navigation: a second finger landing during a one-finger orbit starts the two-finger
   * pan (with the pinch), as if the gesture had started with two fingers. The orbit itself
   * stops (see #handlePan). Elsewhere a one-finger drag stays a plain drag. */
  if ((pan_action == GHOST_kIOSInputPanOneFinger || pan_action == GHOST_kIOSInputCursorMove) &&
      ((gestureRecognizer == pan_gesture_recognizer &&
        otherGestureRecognizer == pan2f_gesture_recognizer) ||
       (gestureRecognizer == pan2f_gesture_recognizer &&
        otherGestureRecognizer == pan_gesture_recognizer)))
  {
    return YES;
  }
  return NO;
}

/** Drops fingers that are over (ended, cancelled) or belong to another window; and, when a new
 * touch begins (`event` given), one UIKit no longer tracks (not in the event's touches: its end
 * never came) or one unchanged for over 10 s (a last safety). A finger resting still is in the
 * event's touches, so it stays: rest one, add another, and that is two. */
- (void)sk_purgeFingers:(UIEvent *)event
{
  NSMutableArray<UITouch *> *stale = [NSMutableArray array];
  const NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
  NSSet<UITouch *> *tracked = event ? event.allTouches : nil;
  for (UITouch *t in active_fingers) {
    const bool over = t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled;
    const bool elsewhere = t.window != self;
    const bool untracked = tracked && ![tracked containsObject:t];
    const bool ancient = event && t.phase == UITouchPhaseStationary && now - t.timestamp > 10.0;
    if (over || elsewhere || untracked || ancient) {
      [stale addObject:t];
      GHOST_iosTouchLog([NSString stringWithFormat:@"finger dropped (%s, phase %d)",
                                                   over        ? "over" :
                                                   elsewhere   ? "other window" :
                                                   untracked   ? "no longer tracked" :
                                                                 "unchanged 10 s",
                                                   int(t.phase)]
                            .UTF8String);
    }
  }
  for (UITouch *t in stale) {
    [active_fingers removeObject:t];
  }
}

/** Development (`touch.log`): why touch navigation counts more than one finger. */
- (void)sk_logMultiTouch:(const char *)why event:(UIEvent *)event
{
  NSMutableString *line = [NSMutableString stringWithFormat:@"multi-touch on (%s): %d own fingers;",
                                                            why, int(active_fingers.count)];
  for (UITouch *t in event ? event.allTouches : active_fingers) {
    [line appendFormat:@" [phase %d type %d %@ in %@]", int(t.phase), int(t.type),
                       NSStringFromClass([t.view class]), NSStringFromClass([t.window class])];
  }
  [line appendFormat:@"; pinch state %d touches %d, two-finger pan state %d touches %d",
                     int(zoom_gesture_recognizer.state), int(zoom_gesture_recognizer.numberOfTouches),
                     int(pan2f_gesture_recognizer.state),
                     int(pan2f_gesture_recognizer.numberOfTouches)];
  GHOST_iosTouchLog(line.UTF8String);
}

/* Override touch methods to capture the UITouch object. */
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [super touchesBegan:touches withEvent:event];
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  GHOST_iosPerfWake(); /* The full refresh rate at once. */
  /* Blender's input goes to the window last touched (each may be its own iPad window). */
  system->focusWindow(window);
  /* And the keyboard (editors, 12-08), as a click gives it on a desktop. */
  [self ghostClaimKeyboard];

  /* This view's fingers (see #active_fingers): touches elsewhere in the app don't count. */
  [self sk_purgeFingers:event];
  int new_fingers = 0;
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypeDirect && touch.window == self) {
      [active_fingers addObject:touch];
      CGPoint landed = [touch locationInView:window->getView()];
      GHOST_iosNativeUISetFingerPoint(landed); /* (sculpt, 12-10: what opens at the hand.) */
      new_fingers++;
    }
  }
  if (new_fingers > 0) {
    /* SHARiT's frame: the wake frame (viewport session). Fingers only: the Pencil's hover began
     * before it touches, and its first dab must not wait behind a wake frame. */
    GHOST_iosSharitFrameInputBegin();
  }
  /* A new gesture (no other finger of this view still down): forget an earlier long press and
   * second finger. */
  if (int(active_fingers.count) == new_fingers) {
    long_press_fired = false;
    nav_multi_touch = false;
  }
  /* Two fingers on this view: a running orbit stops (touch navigation). */
  if (active_fingers.count >= 2 && !nav_multi_touch) {
    nav_multi_touch = true;
    [self sk_logMultiTouch:"second finger" event:event];
  }

  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      [self setCurrentPencilTouch:touch];
      break;
    }
  }
}

/* An Apple Pencil touch on the glass. Hovering arrives as touches too (the region phases:
 * entered, moved, exited): those are not contact and must never count as the Pencil being down. */
static bool pencil_touch_is_contact(UITouch *touch)
{
  return touch != nil && touch.type == UITouchTypePencil &&
         (touch.phase == UITouchPhaseBegan || touch.phase == UITouchPhaseMoved ||
          touch.phase == UITouchPhaseStationary);
}

/* -=S=-: the Apple Pencil is on the glass now (asked of the touch itself: a remembered touch
 * that is over doesn't count, see #handleHover). */
- (BOOL)pencilIsDown
{
  return pencil_touch_is_contact(current_pencil_touch);
}

/* The current Apple Pencil touch is retained (this file uses manual reference counting): UIKit
 * frees a touch once it is over, and the touch is still compared and read after that. */
- (void)setCurrentPencilTouch:(UITouch *)touch
{
  if (touch == current_pencil_touch) {
    return;
  }
  [touch retain];
  [current_pencil_touch release];
  current_pencil_touch = touch;
}

/* Read pressure and tilt from the current Apple Pencil touch (UIKit updates the UITouch object
 * in place for the life of the touch, so this can be called from any handler). */
- (void)updateTabletDataFromPencil
{
  if (current_pencil_touch == nil) {
    return;
  }
  tablet_data.Active = GHOST_kTabletModeStylus;

  /* Map apple pessure Range to Blender range: 0.0 (not touching) to 1.0 (full pressure). */
  if (current_pencil_touch.maximumPossibleForce > 0.0) {
    tablet_data.Pressure = current_pencil_touch.force / current_pencil_touch.maximumPossibleForce;
  }

  CGFloat azimuthAngle = [current_pencil_touch azimuthAngleInView:window->getView()];
  CGFloat altitudeAngle = [current_pencil_touch altitudeAngle];

  /* Calculate the maximum possible tilt (1.0) when altitude is 0. */
  CGFloat maxTilt = cos(0);

  /* Convert to x and y tilt - range -1.0 (left) to +1.0 (right). */
  tablet_data.Xtilt = sin(azimuthAngle) * cos(altitudeAngle) / maxTilt;
  tablet_data.Ytilt = -cos(azimuthAngle) * cos(altitudeAngle) / maxTilt;
  IOS_INPUT_LOG(
      @"TABLET: X:%f,Y:%f,P:%f", tablet_data.Xtilt, tablet_data.Ytilt, tablet_data.Pressure);
}

/* Recognizers get each touch before they begin, while the view's #touchesBegan can be held back
 * (the multi-finger taps delay it). Note the Apple Pencil here so a Pencil drag is never taken
 * for a finger: the Pencil sculpts, paints, selects and moves; only fingers navigate. */
/* -=S=- (editors, 12-09; decision 44): a finger's left drag begun working with fingers (a stroke,
 * a box, a handle's drag) ends where it is: the button let go at its last place, the rest of the
 * drag nothing (two fingers pan or zoom; the stroke does not go on under them). Other finger left
 * drags (a slider, a node, on Automatic) are as before. False when no such drag runs. */
- (BOOL)sk_endFingerLeftDrag:(const char *)why
{
  if (pan_with_pencil || !pan_fingers_work || !finger_pan_live ||
      pan_action != GHOST_kIOSInputLeftDrag)
  {
    return NO;
  }
  [self sk_logMultiTouch:why event:nil];
  if (pan_last_known) {
    UserInputEvent up_info(&pan_last_point, nullptr, nullptr, false);
    up_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
    [self generateUserInputEvents:up_info];
  }
  pan_action = GHOST_kIOSInputNone;
  pan_last_known = false;
  finger_pan_live = false;
  finger_pan_dropped = true;
  return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch
{
  if (pencil_touch_is_contact(touch)) {
    g_pencil_seen = true;
    [self setCurrentPencilTouch:touch];
    [self updateTabletDataFromPencil];
    if (touch.phase == UITouchPhaseBegan) {
      pencil_down_known = touch.view != nil;
      if (pencil_down_known) {
        CGPoint down = [touch locationInView:window->getView()];
        pencil_down_point = window->scalePointToWindow(down);
      }
    }
  }
  else if (touch.type == UITouchTypeDirect &&
           ((void *)touch != feedback_touch || touch.timestamp != feedback_touch_time))
  {
    /* A new finger touch (each recognizer asks about it, at the same time; act once). */
    feedback_touch = (void *)touch;
    feedback_touch_time = touch.timestamp;
    finger_down_time = touch.timestamp;
    pan_began_this_touch = false;
    long_press_pending = false;
    long_press_fired = false;
    /* Classic: hold a little shorter to pick an editor up. */
    long_press_gesture_recognizer.minimumPressDuration = GHOST_iosNativeUIEnabled() ? 0.6 : 0.45;
    [self stopMomentum];
    /* Classic: move Blender's cursor where the finger touched down, so the control under it
     * lights up at once, as a pressed button does on iOS (the click itself comes when the tap
     * or drag is recognized). */
    CGPoint view_point = touch.view != nil ? [touch locationInView:window->getView()] :
                                             CGPointZero;
    CGPoint point = window->scalePointToWindow(view_point);
    finger_down_known = touch.view != nil;
    finger_down_point = point;
    /* -=S=- (editors, 12-09): a second finger landing ends a finger's left drag first, and its
     * landing moves no cursor: a stroke takes every cursor move as a place it went (the finger's
     * stroke drew a straight run to the second finger). */
    const bool ended_drag = [self sk_endFingerLeftDrag:"second finger landing on a finger's left "
                                                       "drag"];
    /* -=S=- (12-08): not while the Pencil is down. Its stroke takes every cursor move as a place
     * it went (Grease Pencil draws a straight run there): a palm landing at the screen's edge
     * drew a line from the tip to the edge and back, with the Pencil's own pressure. */
    if (touch.view != nil && ![self pencilIsDown] && !ended_drag &&
        [self inputAction:GHOST_kIOSGestureTouchDown pointer:GHOST_kIOSPointerFinger at:point] ==
            GHOST_kIOSInputCursorMove)
    {
      UserInputEvent event_info(&point, nullptr, nullptr, false);
      event_info.touch_flags |= GHOST_kIOSTouchContact;
      event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      [self generateUserInputEvents:event_info];
    }
  }
  return YES;
}

/* Classic: momentum after a finger flick over a scrollable region, as a scroll view
 * decelerates (UIScrollView's normal rate). Any new touch stops it. */
- (void)startMomentumAt:(CGPoint)point velocity:(CGPoint)velocity
{
  [self stopMomentum];
  momentum_point = point;
  momentum_velocity = velocity;
  momentum_last_time = CACurrentMediaTime();
  momentum_start_time = momentum_last_time;
  momentum_link = [[CADisplayLink displayLinkWithTarget:self
                                               selector:@selector(momentumTick:)] retain];
  [momentum_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)stopMomentum
{
  if (momentum_link != nil) {
    [momentum_link invalidate];
    [momentum_link release];
    momentum_link = nil;
  }
}

- (void)momentumTick:(CADisplayLink *)link
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  const CFTimeInterval now = CACurrentMediaTime();
  const CGFloat dt = CGFloat(now - momentum_last_time);
  momentum_last_time = now;
  const CGFloat decay = pow(0.998, dt * 1000.0);
  momentum_velocity.x *= decay;
  momentum_velocity.y *= decay;
  const CGFloat speed = hypot(momentum_velocity.x, momentum_velocity.y);
  if (speed < 40.0 || now - momentum_start_time > 4.0) {
    [self stopMomentum];
    return;
  }
  CGPoint step = CGPointMake(momentum_velocity.x * dt, momentum_velocity.y * dt);
  UserInputEvent event_info(&momentum_point, &step, nullptr, false);
  event_info.add_event(UserInputEvent::EventTypes::PAN_GESTURE);
  [self generateUserInputEvents:event_info];
  GHOST_iosPerfWake();
}

/* Get updated tablet data. */
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [super touchesMoved:touches withEvent:event];
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  GHOST_iosPerfWake();

  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      [self setCurrentPencilTouch:touch];
      [self updateTabletDataFromPencil];
      GHOST_iosNativeUISetPencilPoint([touch locationInView:window->getView()]);
      break;
    }
  }
  /* -=S=- (sculpt, 12-10): where a finger is on the view, for what opens at the hand. */
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypeDirect && touch.window == self) {
      GHOST_iosNativeUISetFingerPoint([touch locationInView:window->getView()]);
      break;
    }
  }
}

/** Fingers lifted or cancelled: once none of this view's is left, the gesture is over. */
- (void)sk_fingersGone:(NSSet<UITouch *> *)touches
{
  for (UITouch *touch in touches) {
    [active_fingers removeObject:touch];
    /* That finger is over: the next one is new even in the same (reused) object. */
    if ((void *)touch == feedback_touch) {
      feedback_touch = nullptr;
    }
  }
  [self sk_purgeFingers:nil];
  GHOST_iosTouchLog([NSString stringWithFormat:@"fingers lifted: %d own left, multi-touch %d",
                                               int(active_fingers.count), int(nav_multi_touch)]
                        .UTF8String);
  if (active_fingers.count == 0 && nav_multi_touch) {
    nav_multi_touch = false;
  }
}

/* Reset tablet data when the Pencil lifts (a finger lifting leaves it alone). */
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [super touchesEnded:touches withEvent:event];
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  [self sk_fingersGone:touches];
  GHOST_iosLatencyPencilEnd();
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      pencil_lift_time = [[NSProcessInfo processInfo] systemUptime]; /* (#handleLongPress.) */
    }
  }
  if (current_pencil_touch == nil || [touches containsObject:current_pencil_touch]) {
    [self setCurrentPencilTouch:nil];
    tablet_data = GHOST_TABLET_DATA_NONE;
  }
}

/* Reset tablet data. */
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [super touchesCancelled:touches withEvent:event];
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  [self sk_fingersGone:touches];
  for (UITouch *touch in touches) {
    if (touch.type == UITouchTypePencil) {
      pencil_lift_time = [[NSProcessInfo processInfo] systemUptime];
    }
  }
  if (current_pencil_touch != nil && ![touches containsObject:current_pencil_touch]) {
    return;
  }
  [self setCurrentPencilTouch:nil];
  tablet_data = GHOST_TABLET_DATA_NONE;
}

- (void)handleTap:(GHOSTUITapGestureRecognizer *)sender
{
  CGPoint touch_point = [sender getScaledTouchPoint:window];
  /* -=S=- (12-08): by whose recognizer it is. A remembered Pencil touch made a finger's (a palm's)
   * tap the Pencil's click: a dot where the palm touched. And a finger's tap while the Pencil is
   * down is nothing at all (a cursor move there is a place in the Pencil's stroke). */
  last_tap_with_pencil = sender == pencil_tap_gesture_recognizer;
  if (!last_tap_with_pencil && ([self pencilIsDown] || pan_with_pencil)) {
    return;
  }
  UserInputEvent event_info(&touch_point, nullptr, nullptr, last_tap_with_pencil);

  /* Send events to indicate a 'click' on event end. */
  if (sender.state == UIGestureRecognizerStateEnded) {
    /* Touch navigation: a finger tap over a navigation region. A second tap close by in time
     * and place frames the view; in modes that paint or sculpt a tap only moves the cursor. */
    const GHOST_TIOSPointer pointer = last_tap_with_pencil ? GHOST_kIOSPointerPencil :
                                                             GHOST_kIOSPointerFinger;
    const int tap_action = [self inputAction:GHOST_kIOSGestureTap pointer:pointer at:touch_point];
    if (tap_action == GHOST_kIOSInputNone) {
      /* A tap that is nothing here (a tool runs): not even the cursor moves. */
      long_press_fired = false;
      return;
    }
    event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    bool second_tap = false;
    if (long_press_fired) {
      /* The context menu already opened for this touch. */
      long_press_fired = false;
    }
    else {
      /* Where a second tap has a meaning of its own, taps are timed. */
      if ([self inputAction:GHOST_kIOSGestureDoubleTap pointer:pointer at:touch_point] ==
          GHOST_kIOSInputDoubleTap)
      {
        /* By when the finger lifted (the touch's own clock), not by when this action runs:
         * Blender held for a moment by the first tap (its redraw, a busy iPad) must not turn a
         * double tap into two taps. */
        const CFTimeInterval now = ([sender touchEndTime] > 0.0) ? [sender touchEndTime] :
                                                                   CACurrentMediaTime();
        const CGFloat max_dist = 40.0 * window->getWindowScaleFactor();
        if (now - last_nav_tap_time < 0.35 &&
            hypot(touch_point.x - last_nav_tap_point.x, touch_point.y - last_nav_tap_point.y) <
                max_dist)
        {
          last_nav_tap_time = 0.0;
          second_tap = true;
          event_info.add_event(UserInputEvent::EventTypes::DOUBLE_TAP);
        }
        else {
          last_nav_tap_time = now;
          last_nav_tap_point = touch_point;
        }
      }
      if (!second_tap && tap_action == GHOST_kIOSInputLeftClick) {
        event_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_DOWN);
        event_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
      }
    }
  }

  [self generateUserInputEvents:event_info];
}

/* Touch navigation: a finger held still opens the context menu where it is (a right click). */
- (void)handleLongPress:(UILongPressGestureRecognizer *)sender
{
  /* Classic: a held finger picks the editor up (the press goes to Blender at once, so it lifts
   * and follows the finger to a docking place); if it lifts without moving, it was the context
   * menu instead. The pan can't start once the long press has (they don't run together), so
   * the long press carries the drag itself. */
  if (sender.state == UIGestureRecognizerStateBegan) {
    CGPoint began_point = [sender locationInView:window->getView()];
    began_point = window->scalePointToWindow(began_point);
    long_press_action = [self inputAction:GHOST_kIOSGestureHold
                                  pointer:GHOST_kIOSPointerFinger
                                       at:began_point];
    /* -=S=- (12-08): a hand resting while the Pencil draws is not a hold, anywhere. And where a
     * click paints (a finger's tap only moves the cursor there), in Pencil mode, a hand
     * that rests between strokes opens no context menu either: the Pencil hovered within the
     * last half second, or (an iPad without hover) lifted within the last second and a half. */
    const NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    if ([self pencilIsDown]) {
      long_press_action = GHOST_kIOSInputNone;
    }
    else if (long_press_action == GHOST_kIOSInputRightClick && g_pencil_mode &&
             (now - pencil_hover_time < 0.5 || now - pencil_lift_time < 1.5) &&
             [self inputAction:GHOST_kIOSGestureTap pointer:GHOST_kIOSPointerFinger at:began_point] ==
                 GHOST_kIOSInputCursorMove)
    {
      long_press_action = GHOST_kIOSInputNone;
    }
  }
  if (long_press_action == GHOST_kIOSInputLeftHoldThenRightClick) {
    CGPoint view_point = [sender locationInView:window->getView()];
    CGPoint point = window->scalePointToWindow(view_point);
    if (sender.state == UIGestureRecognizerStateBegan) {
      long_press_point = point;
      long_press_pending = true;
      long_press_fired = true;
      long_press_moved = false;
      GHOST_iosHaptic(2);
      GHOST_iosTouchLog([NSString stringWithFormat:@"hold began at %.0f %.0f", point.x, point.y]
                            .UTF8String);
      UserInputEvent press_info(&point, nullptr, nullptr, false);
      press_info.touch_flags |= GHOST_kIOSTouchDrag | GHOST_kIOSTouchHeld;
      press_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      press_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_DOWN);
      [self generateUserInputEvents:press_info];
      return;
    }
    if (!long_press_pending) {
      return;
    }
    if (sender.state == UIGestureRecognizerStateChanged) {
      if (hypot(point.x - long_press_point.x, point.y - long_press_point.y) >
          10.0 * window->getWindowScaleFactor())
      {
        long_press_moved = true;
      }
      UserInputEvent move_info(&point, nullptr, nullptr, false);
      move_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      [self generateUserInputEvents:move_info];
      return;
    }
    /* Ended, cancelled or failed: release (it docks where it is, or nothing happens). */
    long_press_pending = false;
    GHOST_iosTouchLog([NSString stringWithFormat:@"hold %s at %.0f %.0f, moved %d",
                                                 sender.state == UIGestureRecognizerStateEnded ?
                                                     "ended" :
                                                     "cancelled",
                                                 point.x,
                                                 point.y,
                                                 int(long_press_moved)]
                          .UTF8String);
    UserInputEvent up_info(&point, nullptr, nullptr, false);
    up_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    up_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
    [self generateUserInputEvents:up_info];
    if (sender.state == UIGestureRecognizerStateEnded && !long_press_moved &&
        !pan_began_this_touch)
    {
      UserInputEvent menu_info(&long_press_point, nullptr, nullptr, false);
      menu_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      menu_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_DOWN);
      menu_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_UP);
      [self generateUserInputEvents:menu_info];
    }
    return;
  }
  if (sender.state != UIGestureRecognizerStateBegan ||
      long_press_action != GHOST_kIOSInputRightClick)
  {
    return;
  }
  CGPoint touch_point = [sender locationInView:window->getView()];
  touch_point = window->scalePointToWindow(touch_point);
  long_press_fired = true;

  UserInputEvent event_info(&touch_point, nullptr, nullptr, false);
  event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
  event_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_DOWN);
  event_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_UP);
  [self generateUserInputEvents:event_info];
}

- (void)handleTap2F:(GHOSTUITapGestureRecognizer *)sender
{
  if (sender.state != UIGestureRecognizerStateEnded) {
    return;
  }

  CGPoint touch_point = [sender locationInView:window->getView()];
  CGFloat scale = [window->getView() contentScaleFactor];
  touch_point.x *= scale;
  touch_point.y *= scale;

  [self sendTwoFingerTapAt:touch_point];
}

/** A two-finger tap at \a touch_point (the view's pixels): what the input table says it is. Also
 * for a native canvas's tap (`ghost_ios_forward_pointer`). */
- (void)sendTwoFingerTapAt:(CGPoint)touch_point
{
  const int tap2_action = [self inputAction:GHOST_kIOSGestureTwoFingerTap
                                    pointer:GHOST_kIOSPointerFinger
                                         at:touch_point];
  if (tap2_action == GHOST_kIOSInputCancelKey) {
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyDown, window, GHOST_kKeyEsc, false, nullptr));
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyUp, window, GHOST_kKeyEsc, false, nullptr));
    return;
  }
  if (tap2_action != GHOST_kIOSInputTwoFingerTap) {
    return;
  }
  system->pushEvent(
      std::make_unique<GHOST_Event>(system->getMilliSeconds(), GHOST_kEventTwoFingerTap, window));
}

- (void)handleTap3F:(GHOSTUITapGestureRecognizer *)sender
{
  if (sender.state != UIGestureRecognizerStateEnded) {
    return;
  }

  CGPoint touch_point = [sender locationInView:window->getView()];
  CGFloat scale = [window->getView() contentScaleFactor];
  touch_point.x *= scale;
  touch_point.y *= scale;

  [self sendThreeFingerTapAt:touch_point];
}

- (void)sendThreeFingerTapAt:(CGPoint)touch_point
{
  if ([self inputAction:GHOST_kIOSGestureThreeFingerTap pointer:GHOST_kIOSPointerFinger at:touch_point] !=
      GHOST_kIOSInputThreeFingerTap)
  {
    return;
  }
  system->pushEvent(
      std::make_unique<GHOST_Event>(system->getMilliSeconds(), GHOST_kEventThreeFingerTap, window));
}

- (void)handleTap4F:(GHOSTUITapGestureRecognizer *)sender
{
  if (sender.state != UIGestureRecognizerStateEnded) {
    return;
  }

  CGPoint touch_point = [sender locationInView:window->getView()];
  CGFloat scale = [window->getView() contentScaleFactor];
  touch_point.x *= scale;
  touch_point.y *= scale;

  if ([self inputAction:GHOST_kIOSGestureFourFingerTap pointer:GHOST_kIOSPointerFinger at:touch_point] !=
      GHOST_kIOSInputFourFingerTap)
  {
    return;
  }
  system->pushEvent(
      std::make_unique<GHOST_Event>(system->getMilliSeconds(), GHOST_kEventFourFingerTap, window));
}

/* The Pencil's in-between samples (all but the last, which is where the Pencil is now and goes
 * with the drag's own move), each with its own pressure and tilt. */
- (void)sendPencilSamples:(NSArray<UITouch *> *)samples
{
  if (GHOST_iosPerfLegacy() || samples.count <= 1) {
    return;
  }
  const GHOST_TabletData frame_tablet = tablet_data;
  for (NSUInteger k = 0; k + 1 < samples.count; k++) {
    UITouch *sample = samples[k];
    CGPoint view_point = [sample locationInView:window->getView()];
    CGPoint point = window->scalePointToWindow(view_point);
    if (sample.maximumPossibleForce > 0.0) {
      tablet_data.Pressure = sample.force / sample.maximumPossibleForce;
    }
    const CGFloat azimuth = [sample azimuthAngleInView:window->getView()];
    const CGFloat altitude = sample.altitudeAngle;
    tablet_data.Xtilt = sin(azimuth) * cos(altitude);
    tablet_data.Ytilt = -cos(azimuth) * cos(altitude);
    UserInputEvent sample_info(&point, nullptr, nullptr, true);
    sample_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    [self generateUserInputEvents:sample_info];
  }
  tablet_data = frame_tablet;
  GHOST_iosPerfPencilMoves(int(samples.count) - 1);
}

- (void)handlePan:(GHOSTUIPanGestureRecognizer *)sender
{
  /* -=S=- (12-08): the fingers' drag and the Pencil's are two recognizers with one handler and
   * one state (a hand never does both to Blender at once). A finger's drag that begins while the
   * Pencil is down is nothing, to its end; one the Pencil comes down into is ended here first. */
  const bool sender_is_pencil = sender == pencil_pan_gesture_recognizer;
  const bool sender_ending = sender.state == UIGestureRecognizerStateEnded ||
                             sender.state == UIGestureRecognizerStateCancelled ||
                             sender.state == UIGestureRecognizerStateFailed;
  if (!sender_is_pencil) {
    if (sender.state == UIGestureRecognizerStateBegan) {
      finger_pan_dropped = [self pencilIsDown] || pan_with_pencil;
      finger_pan_live = !finger_pan_dropped;
    }
    if (finger_pan_dropped) {
      if (sender_ending) {
        finger_pan_dropped = false;
        [sender setCachedTranslation:CGPointZero];
      }
      return;
    }
    if (sender_ending) {
      finger_pan_live = false;
    }
  }
  else if (sender.state == UIGestureRecognizerStateBegan && finger_pan_live) {
    /* The Pencil comes down into a finger's drag: that drag ends where it is (a pressed button
     * is let go; an orbit just stops), and its later events are ignored. */
    if (pan_action != GHOST_kIOSInputNone && pan_action != GHOST_kIOSInputPanOneFinger &&
        pan_action != GHOST_kIOSInputCursorMove && pan_action != GHOST_kIOSInputRelativeMove &&
        pan_action != GHOST_kIOSInputCursorDrag && pan_last_known)
    {
      UserInputEvent up_info(&pan_last_point, nullptr, nullptr, false);
      up_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
      [self generateUserInputEvents:up_info];
    }
    pan_action = GHOST_kIOSInputNone;
    pan_region_flags = 0;
    pan_last_known = false;
    finger_pan_live = false;
    finger_pan_dropped = true;
  }
  CGPoint touch_point = [sender getScaledTouchPoint:window];
  CGPoint translation = [sender getScaledTranslation:window];

  if (sender.state == UIGestureRecognizerStateBegan) {
    /* -=S=- (12-08): by whose recognizer it is, not a remembered Pencil touch (a finger's orbit
     * after a Pencil stroke was taken for the Pencil's drag: a line across the canvas). */
    pan_with_pencil = sender_is_pencil;
    /* Where the finger or the Pencil touched down. UIKit knows a drag only after about
     * 10 points of travel and counts its translation from there, so the place is the one
     * noted when the touch arrived; UIKit's own start stands in when that is unknown or is
     * another touch's (far from this drag). */
    pan_start_point = CGPointMake(touch_point.x - translation.x, touch_point.y - translation.y);
    {
      const bool known = pan_with_pencil ? pencil_down_known : finger_down_known;
      const CGPoint down = pan_with_pencil ? pencil_down_point : finger_down_point;
      if (known && hypot(down.x - pan_start_point.x, down.y - pan_start_point.y) <
                       40.0 * window->getWindowScaleFactor())
      {
        pan_start_point = down;
      }
    }
    pan_region_flags = pan_with_pencil ? 0 : [self touchRegionFlagsAt:pan_start_point];
    pan_start_offset = CGPointMake(touch_point.x - translation.x - pan_start_point.x,
                                   touch_point.y - translation.y - pan_start_point.y);
    pan_began_this_touch = true;
    {
      const GHOST_TIOSPointer pointer = pan_with_pencil ? GHOST_kIOSPointerPencil :
                                                          GHOST_kIOSPointerFinger;
      g_finger_answer_fingers_work = false;
      pan_action = [self inputAction:GHOST_kIOSGestureDrag pointer:pointer at:pan_start_point];
      pan_fingers_work = !pan_with_pencil && g_finger_answer_fingers_work;
      pan_flick_action = [self inputAction:GHOST_kIOSGestureFlick
                                   pointer:pointer
                                        at:pan_start_point];
    }
    if (!pan_with_pencil) {
      GHOST_iosTouchLog(
          [NSString stringWithFormat:@"drag began at %.0f %.0f, region flags %d "
                                     @"(finger down %.2f s ago), own fingers %d, multi-touch %d",
                                     pan_start_point.x,
                                     pan_start_point.y,
                                     pan_region_flags,
                                     [[NSProcessInfo processInfo] systemUptime] -
                                         finger_down_time,
                                     int(active_fingers.count),
                                     int(nav_multi_touch)]
              .UTF8String);
    }
  }
  /* The travel since the touch landed (UIKit's is counted from where it knew the drag). */
  translation.x += pan_start_offset.x;
  translation.y += pan_start_offset.y;
  /* Pencil strokes carry live pressure and tilt with every movement (sculpting, painting). */
  if (pan_with_pencil) {
    [self updateTabletDataFromPencil];
  }

  /* A tool runs: the drag moves the cursor and presses nothing. By its own travel from where
   * the cursor is (the tool's value follows the drag wherever it starts), or to the touch (a
   * tool that asks where the pointer is). Sent as a mouse's moves, without the Pencil's data. */
  if (pan_action == GHOST_kIOSInputRelativeMove || pan_action == GHOST_kIOSInputCursorDrag) {
    if (sender.state == UIGestureRecognizerStateBegan) {
      /* From zero: the travel before UIKit knew the drag counts too. */
      [sender setCachedTranslation:CGPointZero];
      relative_cursor_point = last_cursor_known ? last_cursor_point : pan_start_point;
      /* Blender may have put its cursor elsewhere since it was last sent from here. */
      GHOST_ISystem::IOSCursorFn cursor_fn = GHOST_ISystem::getIOSCursorCallback();
      int32_t cursor_x = 0, cursor_y = 0;
      if (cursor_fn && cursor_fn(window, &cursor_x, &cursor_y)) {
        relative_cursor_point = CGPointMake(cursor_x, cursor_y);
      }
    }
    if (sender.state == UIGestureRecognizerStateBegan ||
        sender.state == UIGestureRecognizerStateChanged)
    {
      CGPoint to = touch_point;
      if (pan_action == GHOST_kIOSInputRelativeMove) {
        const CGPoint step = [sender getRelativeTranslation:translation];
        relative_cursor_point.x += step.x;
        relative_cursor_point.y += step.y;
        to = relative_cursor_point;
      }
      [sender setCachedTranslation:translation];
      [sender takePencilSamples];
      UserInputEvent move_info(&to, nullptr, nullptr, false);
      move_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      [self generateUserInputEvents:move_info tablet:GHOST_TABLET_DATA_NONE];
    }
    else {
      pan_with_pencil = false;
      pan_action = GHOST_kIOSInputNone;
    }
    return;
  }

  /* Touch navigation: a finger dragged over a 3D View's main region orbits it, over a flat
   * view's main region it does nothing (two fingers pan those). No click-drag is sent, so the
   * active tool (box select etc.) does not run under the finger. The events stay at the
   * starting point so they keep going to that region when the finger leaves it. */
  if (pan_action == GHOST_kIOSInputPanOneFinger || pan_action == GHOST_kIOSInputCursorMove) {
    UserInputEvent nav_info(&pan_start_point, nullptr, nullptr, false);
    if (sender.state == UIGestureRecognizerStateBegan) {
      /* -=S=- (sculpt, 12-09): from zero, so the first move sends the travel since the finger
       * landed (`translation` counts from there): what is under the finger stays under it. */
      [sender setCachedTranslation:CGPointZero];
      pan1_remainder = CGPointZero;
      nav_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    }
    else if (sender.state == UIGestureRecognizerStateChanged) {
      CGPoint relative_translation = [sender getRelativeTranslation:translation];
      [sender setCachedTranslation:translation];
      /* A second finger (pinch or two-finger pan) takes over: the orbit stops where it is and
       * stays stopped until all fingers lift, as when the gesture starts with two fingers.
       * Gesture recognizers see touches before the view does, so ask them too. */
      /* Counted from this view's own fingers only: a recognizer's touch count or state can be
       * left over from an earlier gesture (a touch UIKit never finished), which kept every later
       * one-finger drag from orbiting (hand test 3). */
      [self sk_purgeFingers:nil];
      if (active_fingers.count >= 2 && !nav_multi_touch) {
        nav_multi_touch = true;
        [self sk_logMultiTouch:"second finger during a drag" event:nil];
      }
      const bool send = !nav_multi_touch && pan_action == GHOST_kIOSInputPanOneFinger &&
                        !CGPointEqualToPoint(relative_translation, CGPointMake(0.0f, 0.0f));
      if (send) {
        pan1_remainder.x += relative_translation.x;
        pan1_remainder.y += relative_translation.y;
        nav_info.translation = CGPointMake(round(pan1_remainder.x), round(pan1_remainder.y));
        pan1_remainder.x -= nav_info.translation.x;
        pan1_remainder.y -= nav_info.translation.y;
        if (nav_info.translation.x != 0.0 || nav_info.translation.y != 0.0) {
          nav_info.add_event(UserInputEvent::EventTypes::PAN_GESTURE);
        }
      }
      /* Trace (hand test 3): the first moves of each drag, then every 30th. */
      if (++nav_trace_count <= 3 || nav_trace_count % 30 == 0) {
        GHOST_iosTouchLog([NSString stringWithFormat:@"drag moved %.1f %.1f: own fingers %d, "
                                                     @"multi-touch %d, orbit sent %d",
                                                     relative_translation.x,
                                                     relative_translation.y,
                                                     int(active_fingers.count),
                                                     int(nav_multi_touch),
                                                     int(send)]
                              .UTF8String);
      }
    }
    else {
      /* Leave Blender's cursor where the finger lifted, so keyboard shortcuts act on the view
       * under it. */
      nav_info.location = touch_point;
      nav_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      pan_region_flags = 0;
      pan_action = GHOST_kIOSInputNone;
      GHOST_iosTouchLog([NSString stringWithFormat:@"drag ended (state %d) after %d moves",
                                                   int(sender.state), nav_trace_count]
                            .UTF8String);
      nav_trace_count = 0;
    }
    [self generateUserInputEvents:nav_info];
    return;
  }

  UserInputEvent event_info(&touch_point, nullptr, nullptr, pan_with_pencil);

  /* -=S=- (editors, 12-09; decision 44): a finger's left drag (a stroke, working with fingers)
   * that a second finger joins ends where it is: the button is let go, and the rest of the drag
   * is nothing. The two fingers pan or zoom; the stroke does not go on under them. */
  if (!pan_with_pencil && pan_fingers_work && pan_action == GHOST_kIOSInputLeftDrag &&
      sender.state == UIGestureRecognizerStateChanged)
  {
    [self sk_purgeFingers:nil];
    if (active_fingers.count >= 2 && [self sk_endFingerLeftDrag:"second finger during a finger's "
                                                                "left drag"])
    {
      return;
    }
  }

  if (sender.state == UIGestureRecognizerStateBegan ||
      sender.state == UIGestureRecognizerStateChanged)
  {
    pan_last_point = touch_point;
    pan_last_known = true;
    /* Register initial click for click and drag support. */
    if (sender.state == UIGestureRecognizerStateBegan) {
      /* Set inital translation */
      [sender setCachedTranslation:translation];
      if (!pan_with_pencil) {
        /* A finger: press where it touched down, not where the drag was recognized (about
         * 10 pt further), so a drag starts on what the finger is on (an editor edge, not the
         * corner next to it). Held still first, it's a "touch and hold, then drag". */
        UserInputEvent press_info(&pan_start_point, nullptr, nullptr, false);
        press_info.touch_flags |= GHOST_kIOSTouchDrag;
        if (fabs(translation.y) > fabs(translation.x)) {
          press_info.touch_flags |= GHOST_kIOSTouchVertical;
        }
        press_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
        press_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_DOWN);
        [self generateUserInputEvents:press_info];
      }
      else {
        /* The Pencil too: its press is where its tip landed (a gizmo's handle, a small
         * control), then it moves to where it is now. */
        UserInputEvent press_info(&pan_start_point, nullptr, nullptr, true);
        press_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
        press_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_DOWN);
        [self generateUserInputEvents:press_info];
        /* -=S=- (12-08): the samples from the touch down until UIKit knew the drag, in their
         * order, now (they were sent with the first move after this one: the stroke went to
         * where the Pencil is and then back over its first ten points). */
        [self sendPencilSamples:[sender takePencilSamples]];
        event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
      }
    }

    /* Update cursor position on change. Sent before any scroll event so Blender sees the
     * motion relative to the previous cursor position. */
    if (sender.state == UIGestureRecognizerStateBegan && !pan_with_pencil) {
      event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    }
    if (sender.state == UIGestureRecognizerStateChanged) {
      /* The Pencil's in-between samples first, each with its own pressure and tilt (Blender
       * keeps them as in-between moves: a stroke follows every one). */
      NSArray<UITouch *> *samples = [sender takePencilSamples];
      if (pan_with_pencil) {
        [self sendPencilSamples:samples];
      }
      if (pan_with_pencil) {
        GHOST_iosPerfPencilMoves(1);
      }
      event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    }

    /* Calculate translation change since last begin/change event */
    CGPoint relative_translation = [sender getRelativeTranslation:translation];
    /* Update cached translation */
    [sender setCachedTranslation:translation];
    /* Send pan event if non zero. The Apple Pencil acts like a pen tablet: its drags are
     * plain click-drags (sliders, moving objects, box select), so only fingers scroll. */
    if (pan_action == GHOST_kIOSInputLeftDragAndPan &&
        !CGPointEqualToPoint(relative_translation, CGPointMake(0.0f, 0.0f)))
    {
      event_info.translation = relative_translation;
      event_info.add_event(UserInputEvent::EventTypes::PAN_GESTURE);
    }
  }

  /* Mouse release for pan. */
  if (sender.state == UIGestureRecognizerStateEnded ||
      sender.state == UIGestureRecognizerStateCancelled ||
      sender.state == UIGestureRecognizerStateFailed)
  {
    /* Release at the position the touch ended, so the release is not applied at a stale
     * cursor position (which made Pencil-moved objects snap back). */
    if (sender.state == UIGestureRecognizerStateEnded) {
      event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    }
    else if (pan_last_known) {
      /* -=S=- (12-08): a drag the system took away (cancelled, failed) lets go where it last
       * was: the recognizer's place by then is not one the Pencil touched. */
      event_info.location = pan_last_point;
    }
    pan_last_known = false;
    event_info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
    const bool flick = sender.state == UIGestureRecognizerStateEnded &&
                       pan_flick_action == GHOST_kIOSInputPanMomentum;
    pan_with_pencil = false;
    [self generateUserInputEvents:event_info];
    if (flick) {
      /* Velocity in window pixels per second (the same scaling as the translation). */
      const CGPoint v = [sender velocityInView:window->getView()];
      CGPoint p0 = CGPointZero, p1 = CGPointMake(100.0, 100.0);
      const CGPoint o = window->scalePointToWindow(p0);
      const CGPoint s1 = window->scalePointToWindow(p1);
      const CGPoint velocity = CGPointMake(v.x * (s1.x - o.x) / 100.0,
                                           v.y * (s1.y - o.y) / 100.0);
      if (hypot(velocity.x, velocity.y) > 600.0) {
        [self startMomentumAt:touch_point velocity:velocity];
      }
    }
    return;
  }
  [self generateUserInputEvents:event_info];
}

- (void)handlePan2f:(GHOSTUIPanGestureRecognizer *)sender
{
  if (sender.state != UIGestureRecognizerStateChanged) {
    GHOST_iosTouchLog([NSString stringWithFormat:@"two-finger pan state %d, own fingers %d",
                                                 int(sender.state), int(active_fingers.count)]
                          .UTF8String);
  }
  /* Translation can be non-zero on begin event */
  if (sender.state == UIGestureRecognizerStateBegan ||
      sender.state == UIGestureRecognizerStateChanged)
  {
    CGPoint translation = [sender getScaledTranslation:window];

    /* -=S=- (sculpt, 12-09): UIKit counts the translation from where it knew the drag, about
     * 10 points on; the fingers' travel since they landed counts too (what is under them stays
     * under them), counted from the last finger's landing, as the recognizer saw it
     * (#sk_landings_began): on the first move that knows both, what was sent so far (the cached
     * translation) plus this move comes to the travel since then. */
    if (sender.state == UIGestureRecognizerStateBegan) {
      pan2_remainder = CGPointZero;
      pan2_catch_up = true;
    }
    if (pan2_catch_up) {
      CGPoint now[2], down[2];
      if ([sender twoFingersNow:now down:down window:window]) {
        pan2_catch_up = false;
        const CGPoint travel = CGPointMake((now[0].x + now[1].x - down[0].x - down[1].x) * 0.5,
                                           (now[0].y + now[1].y - down[0].y - down[1].y) * 0.5);
        const CGPoint sent = [sender getCachedTranslation];
        [sender setCachedTranslation:CGPointMake(translation.x - travel.x + sent.x,
                                                 translation.y - travel.y + sent.y)];
      }
    }

    /* Calculate translation relative to previous cached value. */
    CGPoint relative_translation = [sender getRelativeTranslation:translation];

    /* Cache new translation. */
    [sender setCachedTranslation:translation];

    /* Generate pan event if translation is non zero. */
    /* (A running transform's navigation: the same pan, read with Alt held.) */
    const int pan_action = CGPointEqualToPoint(relative_translation, CGPointMake(0.0f, 0.0f)) ?
                               GHOST_kIOSInputNone :
                               [self inputAction:GHOST_kIOSGestureTwoFingerDrag
                                         pointer:GHOST_kIOSPointerFinger
                                              at:[sender getScaledTouchPoint:window]];
    if (pan_action == GHOST_kIOSInputPanTwoFingers || pan_action == GHOST_kIOSInputPanTwoFingersAlt) {
      CGPoint touch_point = [sender getScaledTouchPoint:window];
      bool pencil_pan = false; /* (Fingers only, see #registerGestureRecognizers.) */
      pan2_remainder.x += relative_translation.x;
      pan2_remainder.y += relative_translation.y;
      CGPoint whole = CGPointMake(round(pan2_remainder.x), round(pan2_remainder.y));
      pan2_remainder.x -= whole.x;
      pan2_remainder.y -= whole.y;
      UserInputEvent event_info(&touch_point, &whole, nullptr, pencil_pan);
      event_info.hold_alt = (pan_action == GHOST_kIOSInputPanTwoFingersAlt);
      event_info.add_event(UserInputEvent::EventTypes::PAN_GESTURE_TWO_FINGERS);
      [self generateUserInputEvents:event_info];
    }
  }
  else if (sender.state == UIGestureRecognizerStateEnded ||
           sender.state == UIGestureRecognizerStateCancelled ||
           sender.state == UIGestureRecognizerStateFailed)
  {
    /* Set translation back to zero. */
    [sender setCachedTranslation:CGPointMake(0.0f, 0.0f)];
  }
}

- (void)handleEdgeSwipe:(UIScreenEdgePanGestureRecognizer *)gesture
{
  if (gesture.state != UIGestureRecognizerStateEnded) {
    return;
  }

  UIView *view = window->getView();
  CGPoint location = [gesture locationInView:view];
  CGSize viewSize = view.bounds.size;

  GHOST_TTouchEventSubTypes ghostEventType;

  if (gesture.edges != UIRectEdgeLeft && gesture.edges != UIRectEdgeRight) {
    /* For now only handle left/right. */
    return;
  }
  switch ([self inputAction:(gesture.edges == UIRectEdgeLeft ? GHOST_kIOSGestureEdgeSwipeLeft :
                                                                GHOST_kIOSGestureEdgeSwipeRight)
                    pointer:GHOST_kIOSPointerFinger
                         at:location])
  {
    case GHOST_kIOSInputEdgeSwipeLeft:
      ghostEventType = GHOST_kTouchEventEdgeSwipeInLeft;
      break;
    case GHOST_kIOSInputEdgeSwipeRight:
      ghostEventType = GHOST_kTouchEventEdgeSwipeInRight;
      break;
    default:
      return;
  }

  system->pushEvent(std::make_unique<GHOST_EventTouch>(
      system->getMilliSeconds(), window, ghostEventType, location.x, location.y));
}

- (void)handleHover:(GHOSTUIHoverGestureRecognizer *)sender
{
  GHOST_iosPerfWake();
  if (sender.state == UIGestureRecognizerStateBegan) {
    GHOST_iosSharitFrameInputBegin(); /* SHARiT's frame: the wake frame (viewport session). */
  }
  /* While the Pencil touches the screen the touch and pan handlers own the cursor.
   * Hover updates can still arrive with an older position, which would move the cursor
   * away from the Pencil mid-drag and clear the Pencil's pressure data.
   *
   * Ask the touch itself whether it is still down: the view doesn't always hear that a
   * Pencil touch ended (after some strokes, after a native menu took the Pencil), and a
   * remembered touch that is over must never stop hovering. */
  if (current_pencil_touch != nil && !pencil_touch_is_contact(current_pencil_touch)) {
    [self setCurrentPencilTouch:nil];
  }
  if (pan_with_pencil && pencil_pan_gesture_recognizer.state != UIGestureRecognizerStateBegan &&
      pencil_pan_gesture_recognizer.state != UIGestureRecognizerStateChanged)
  {
    pan_with_pencil = false;
  }
  if (current_pencil_touch != nil || pan_with_pencil) {
    return;
  }
  /* The Pencil's own hover (above the glass: a pointer's has no height). See #handleLongPress. */
  if (sender.state == UIGestureRecognizerStateBegan ||
      sender.state == UIGestureRecognizerStateChanged)
  {
    if (@available(iOS 16.1, *)) {
      if (sender.zOffset > 0.0) {
        g_pencil_seen = true;
        pencil_hover_time = [[NSProcessInfo processInfo] systemUptime];
      }
    }
  }
  /* A quick meter (Size, Strength, Falloff) is up: the brush cursor stays put and the hover
   * changes the meter's value instead. */
  {
    const int phase = (sender.state == UIGestureRecognizerStateBegan)   ? 0 :
                      (sender.state == UIGestureRecognizerStateChanged) ? 1 :
                                                                          2;
    if (GHOST_iosNativeUIQuickMeterPencil([sender locationInView:window->getView()], phase)) {
      return;
    }
  }

  if ((sender.state == UIGestureRecognizerStateBegan ||
       sender.state == UIGestureRecognizerStateChanged) &&
      [self inputAction:GHOST_kIOSGestureHover
                pointer:GHOST_kIOSPointerPencil
                     at:[sender getScaledTouchPoint:window]] == GHOST_kIOSInputCursorMove)
  {
    /* Tablet needs to be set to stylus mode because we need
     * wmTabletData.is_motion_absolute set to true. For this event only: a pointer resting over
     * the window (a trackpad's, a mouse's) hovers for as long as it rests, and the window's own
     * tablet data left in stylus mode made every finger event since say "tablet". */
    GHOST_TabletData hover_tablet = tablet_data;
    hover_tablet.Active = GHOST_kTabletModeStylus;
    /* Where the Pencil is, for native controls that open at it (quick sliders). */
    GHOST_iosNativeUISetPencilPoint([sender locationInView:window->getView()]);
    CGPoint hover_point = [sender getScaledTouchPoint:window];
    /* Add cursor move event. */
    UserInputEvent event_info(&hover_point, nullptr, nullptr, true);
    event_info.touch_flags = GHOST_kIOSTouchHover;
    event_info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    [self generateUserInputEvents:event_info tablet:hover_tablet];
  }
}

- (void)handleZoom:(GHOSTUIPinchGestureRecognizer *)sender
{
  if (sender.state != UIGestureRecognizerStateChanged) {
    GHOST_iosTouchLog([NSString stringWithFormat:@"pinch state %d, own fingers %d",
                                                 int(sender.state), int(active_fingers.count)]
                          .UTF8String);
  }
  /* Ignore any calls where don't have two touches to work with. */
  if ([sender numberOfTouches] < 2) {
    return;
  }

  /* Pinch/Zoom gestures */
  if (sender.state == UIGestureRecognizerStateBegan) {
    /* Set an initial distance value. */
    CGFloat point_distance = [sender getScaledDistance:window];
    [sender setCachedDistance:point_distance];
    /* -=S=- (sculpt, 12-09): the spread made before UIKit knew the pinch zooms too: on the
     * first move that knows both fingers, the change counts from their spread at the last
     * finger's landing, as the recognizer saw it (#sk_landings_began). */
    pinch_catch_up = true;
    pinch_first_distance = point_distance;
    pinch_remainder = 0.0;
  }
  else if (sender.state == UIGestureRecognizerStateChanged) {

    /* The change in the fingers' spread, as a ratio of the previous spread. */
    CGFloat point_distance = [sender getScaledDistance:window];
    const CGFloat previous_distance = [sender getCachedDistance];

    if (pinch_catch_up) {
      CGPoint now[2], down[2];
      if ([sender twoFingersNow:now down:down window:window]) {
        pinch_catch_up = false;
        /* The spread from where they landed to where UIKit knew the pinch. */
        const CGFloat landed = hypot(down[1].x - down[0].x, down[1].y - down[0].y);
        if (landed >= 1.0 && pinch_first_distance >= 1.0) {
          pinch_remainder += 400.0 * log(pinch_first_distance / landed);
        }
      }
    }

    /* Updated cached distance. */
    [sender setCachedDistance:point_distance];

    if (point_distance < 1.0 || previous_distance < 1.0) {
      return;
    }

    /* Send the zoom as `400 * ln(new spread / old spread)` (positive spreads, zooming in).
     * Blender adds up consecutive pinch events, and adding logarithms multiplies the ratios,
     * so a view can zoom by exactly the fingers' spread ratio (touch navigation, see
     * #viewzoom_invoke). Events carry whole units: the rest is kept for the next one.
     * At a typical spread of 400 pixels this matches the pixel change sent before. */
    pinch_remainder += 400.0 * log(point_distance / previous_distance);
    CGFloat relative_dist = round(pinch_remainder);
    pinch_remainder -= relative_dist;

    /* Send pinch/zoom event. */
    /* (A running transform's navigation: the same zoom, read with Alt held.) */
    const int zoom_action = (fabs(relative_dist) > 0.0) ?
                                [self inputAction:GHOST_kIOSGesturePinch
                                          pointer:GHOST_kIOSPointerFinger
                                               at:[sender getPinchMidpoint:window]] :
                                GHOST_kIOSInputNone;
    if (zoom_action == GHOST_kIOSInputZoom || zoom_action == GHOST_kIOSInputZoomAlt) {
      /* Calculate midpoint between the two touch points. */
      CGPoint midPoint = [sender getPinchMidpoint:window];

      UserInputEvent event_info(&midPoint, nullptr, &relative_dist, false);
      event_info.hold_alt = (zoom_action == GHOST_kIOSInputZoomAlt);
      event_info.add_event(UserInputEvent::EventTypes::PINCH_GESTURE);
      [self generateUserInputEvents:event_info];
    }
  }
  /* Nothing to do here. */
  else if (sender.state == UIGestureRecognizerStateEnded ||
           sender.state == UIGestureRecognizerStateCancelled ||
           sender.state == UIGestureRecognizerStateFailed)
  {
  }
}

/**
 * The double tap on the Pencil's barrel, as the input table reads it (its rows
 * `pencil_barrel_double_tap...`): the pie system's previous tool, Blender's right press, or
 * nothing. Returns whether the pie system is on (the gesture is then nobody else's).
 */
- (BOOL)pencilBarrelDoubleTap
{
  if (window == nullptr) {
    return NO; /* Its window has closed (#windowIOSWillClose). */
  }
  const int action = [self inputAction:GHOST_kIOSGestureBarrelDoubleTap
                               pointer:GHOST_kIOSPointerPencil
                                    at:CGPointZero];
  if (action == GHOST_kIOSInputPiePrevious) {
    GHOST_iosPencilDoubleTap();
  }
  else if (action == GHOST_kIOSInputRightClick) {
    /* The button goes down and up again, as a mouse's click does (until 12-03 it stayed down). */
    UserInputEvent event_info(nullptr, nullptr, nullptr, true);
    event_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_DOWN);
    event_info.add_event(UserInputEvent::EventTypes::RIGHT_BUTTON_UP);
    [self generateUserInputEvents:event_info];
  }
  return GHOST_iosPieSystemActive();
}

/**
 * The Pencil's squeeze (\a phase: 0 began, 1 changed, 2 ended, 3 cancelled; \a point: where the
 * Pencil hovers, in this window), as the input table reads it (`pencil_squeeze...`): the pie
 * system's pie, or nothing. Returns whether the pie system is on.
 */
- (BOOL)pencilBarrelSqueezePhase:(int)phase at:(CGPoint)point hasPoint:(BOOL)has_point
{
  if (window == nullptr) {
    return NO; /* Its window has closed (#windowIOSWillClose). */
  }
  const int action = [self inputAction:GHOST_kIOSGestureBarrelSqueeze
                               pointer:GHOST_kIOSPointerPencil
                                    at:has_point ? window->scalePointToWindow(point) : CGPointZero];
  if (action == GHOST_kIOSInputPie) {
    GHOST_iosPencilSqueeze(point, has_point, phase);
  }
  return GHOST_iosPieSystemActive();
}

- (void)pencilInteractionDidTap:(UIPencilInteraction *)interaction
{
  [self pencilBarrelDoubleTap];
}

- (void)pencilInteraction:(UIPencilInteraction *)interaction
         didReceiveSqueeze:(UIPencilInteractionSqueeze *)squeeze API_AVAILABLE(ios(17.5))
{
  int phase;
  switch (squeeze.phase) {
    case UIPencilInteractionPhaseBegan:
      phase = 0;
      break;
    case UIPencilInteractionPhaseChanged:
      phase = 1;
      break;
    case UIPencilInteractionPhaseEnded:
      phase = 2;
      break;
    default:
      phase = 3; /* Cancelled. */
      break;
  }
  UIPencilHoverPose *pose = squeeze.hoverPose;
  if (pose != nil) {
    CGPoint point = [self convertPoint:pose.location fromView:interaction.view];
    [self pencilBarrelSqueezePhase:phase at:point hasPoint:YES];
  }
  else {
    [self pencilBarrelSqueezePhase:phase at:CGPointZero hasPoint:NO];
  }
}

- (void)beginFrame
{
}

- (void)endFrame
{
}

- (void)initToolbar
{
  /* This gets the current view size */
  UIView *ui_view = window->getView();
  CGSize frame_size = [ui_view sizeThatFits:CGSizeMake(0.0f, 0.0f)];
  /* Create a toolbar the width of the screen. */
  toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, frame_size.width, 44)];
  toolbar.barStyle = UIBarStyleDefault;
  toolbar.translucent = true;
  /* IOS_FIXME - Despite following Apple guidelines this toolbar still
   * appears to apparently violate the view constraints. It displays fine
   * but generates a lot of warning output to the console. */
  toolbar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  toolbar.translatesAutoresizingMaskIntoConstraints = NO;
  [toolbar sizeToFit];

  toolbar_tip_item = [[UIBarButtonItem alloc] initWithTitle:@""
                                                      style:UIBarButtonItemStylePlain
                                                     target:nil
                                                     action:nil];

  toolbar_live_text_item = [[UIBarButtonItem alloc] initWithTitle:@""
                                                            style:UIBarButtonItemStylePlain
                                                           target:nil
                                                           action:nil];

  toolbar_done_editing_item = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                           target:nil
                           action:@selector(handleDoneButton)];

  toolbar_cancel_editing_item = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                           target:nil
                           action:@selector(handleCancelButton)];

  /* Prevents editing of tip and live text fields. */
  toolbar_tip_item.enabled = NO;
  toolbar_live_text_item.enabled = NO;
  toolbar_live_text_item.tintColor = UIColor.blackColor;

  /* Set the live text to a fixed width. */
  /* IOS_FIXME - should this be set dynamically? Need to move out of init if so. */
  toolbar_live_text_item.width = 150.0f;

  toolbar.items = @[
    toolbar_tip_item,
    toolbar_live_text_item,
    toolbar_done_editing_item,
    toolbar_cancel_editing_item
  ];
}

- (void)generateKeyboardReturnEvent
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  /*
   Only push the event back if the keyboard is active otherwise we may generate new
   spurious events.
   */
  if (onscreen_keyboard_active && !entry_return_sent) {
    entry_return_sent = true;
    /*
     This event should cause ui_textedit_end() to be called which will
     hide the keyboard.
     */
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyDown, window, GHOST_kKeyEnter, false, nullptr));
    /* And its release: a key down alone leaves the key held in Blender's event state
     * (`eventstate->keymodifier`) for everything that follows. */
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyUp, window, GHOST_kKeyEnter, false, nullptr));
  }
  else {
    IOS_INPUT_LOG(@"Ignoring handleKeyboardReturn %@", text_field.text);
  }
}

/** Cancel the entry (the bar's Cancel, the number pad's): Esc, Blender's own cancel, which leaves
 * the value as it was. Not "the original text back in the field, then Return": Blender reads the
 * text when the entry ends, after the keyboard is hidden (#ui_textedit_end), and then gets the
 * text kept at the last keystroke (#getLastKeyboardString), so the Return applied what had been
 * typed. Once per entry, as the Return. */
- (void)generateKeyboardCancelEvent
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  if (onscreen_keyboard_active && !entry_return_sent) {
    entry_return_sent = true;
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyDown, window, GHOST_kKeyEsc, false, nullptr));
    /* And its release (see #generateKeyboardReturnEvent): with Esc left held, an Esc sent later
     * (an eyedropper's Cancel) did nothing (11-23). */
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyUp, window, GHOST_kKeyEsc, false, nullptr));
  }
}

- (void)handleKeyboardReturn:(UITextField *)text_field
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  @synchronized(self) {
    IOS_INPUT_LOG(@"handleKeyboardReturn %@", text_field.text);
    [self generateKeyboardReturnEvent];
  }
}

- (void)handleKeyboardEditChange:(UITextField *)text_field
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  @synchronized(self) {

    /* Update the text in the tool bar as the edits arrive. */
    if (toolbar_live_text_item) {
      toolbar_live_text_item.title = text_field.text;
      /* Force toolbar to update */
      [toolbar setNeedsLayout];
      [toolbar layoutIfNeeded];
    }
    IOS_INPUT_LOG(@"Keyboard Edit change detected %@", text_field.text);

    /* IOS_FIXME - Enabling this will propogate text changes back into the Blender text field
     as they happen. Since pushing back individual key presses appears to be difficult this
     might be the best we can do. However this currently causes a segmentation fault if you delete
     text as the Blender-side string ends up being NULL in some cases. */
    /* The crash was a dangling pointer to the NSString's text (see #getLastKeyboardString), now
     * a copy; Blender's field shows what's typed as it's typed. */
    bool push_edits_back_to_blender = true;

    if (push_edits_back_to_blender) {
      system->pushEvent(std::make_unique<GHOST_EventKey>(system->getMilliSeconds(),
                                                         GHOST_kEventKeyDown,
                                                         window,
                                                         GHOST_kKeyTextEdit,
                                                         false,
                                                         nullptr));
      /* (No release after each change: two presses of one key inside the double-click time
       * would reach Blender as a double-click, and fast typing is the normal case. The key is
       * released once, when the entry ends.) */
      entry_text_key_down = true;
    }
  }
}

/** The number pad for Blender's field: anchored to the field (#setupKeyboard placed it), the
 * text Blender's (the whole value selected: a digit replaces it). What it types goes to Blender
 * as the keyboard's typing does; Done applies (Return), Cancel cancels (Esc, as the bar's Cancel:
 * see #generateKeyboardCancelEvent). */
static void ghost_ios_pad_changed(void *context, const char *text)
{
  [(GHOSTUIWindow *)context padTextChanged:text];
}

static void ghost_ios_pad_finished(void *context, bool apply, const char *text)
{
  [(GHOSTUIWindow *)context padFinished:apply text:text];
}

- (BOOL)beginNumberPad:(const GHOST_KeyboardProperties &)keyboard_properties
{
  /* (#popupOnscreenKeyboard has set the hidden text field up: it holds the text for Blender.) */
  if (ghost_ios_number_pad.begin == nullptr) {
    return NO;
  }
  /* The field's rectangle in points from the window's top left (see #setupKeyboard: the origin
   * there is the field's lower edge). */
  const CGFloat scale = window->getWindowScaleFactor();
  const CGFloat w = keyboard_properties.text_box_size[0] / scale;
  const CGFloat h = keyboard_properties.text_box_size[1] / scale;
  const CGFloat x = keyboard_properties.text_box_origin[0] / scale;
  const CGFloat y = window->getLogicalWindowSize().height -
                    keyboard_properties.text_box_origin[1] / scale - h;
  UIView *view = self.rootViewController.view ?: self;
  const char *label = keyboard_properties.tip_text ? keyboard_properties.tip_text : "";
  if (!ghost_ios_number_pad.begin(view, x, y, w, h, text_field.text.UTF8String ?: "", label,
                                  self, ghost_ios_pad_changed, ghost_ios_pad_finished))
  {
    return NO;
  }
  onscreen_keyboard_active = true;
  entry_return_sent = false;
  entry_pad = true;
  ghost_ios_entry_window = self;
  return YES;
}

- (void)padTextChanged:(const char *)text
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  if (!onscreen_keyboard_active || !entry_pad) {
    return;
  }
  text_field.text = [NSString stringWithUTF8String:text ? text : ""];
  [self handleKeyboardEditChange:text_field];
}

- (void)padFinished:(bool)apply text:(const char *)text
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  if (!onscreen_keyboard_active || !entry_pad) {
    return;
  }
  if (apply) {
    text_field.text = [NSString stringWithUTF8String:text ? text : ""];
    [self handleKeyboardEditChange:text_field];
    [self generateKeyboardReturnEvent];
    return;
  }
  [self generateKeyboardCancelEvent];
}

- (void)handleKeyboardEditBegin:(UITextField *)text_field
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  @synchronized(self) {
    IOS_INPUT_LOG(@"Keyboard Edit begin detected %@", text_field.text);
  }
}

- (void)handleKeyboardEditEnd:(UITextField *)text_field
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  @synchronized(self) {
    /*
     This can get called when the keyboard is minimised
     so send a return keypress to emulate effective end
     of editing. Otherwise Blender's focus will remain
     on the text field.
     */
    IOS_INPUT_LOG(@"Keyboard Edit end detected %@", text_field.text);
    [self generateKeyboardReturnEvent];
  }
}

- (void)handleDoneButton
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  IOS_INPUT_LOG(@"Keyboard Done button press detected %@", text_field.text);
  [self generateKeyboardReturnEvent];
}

- (void)handleCancelButton
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  IOS_INPUT_LOG(@"Keyboard Cancel button press detected %@", text_field.text);
  /* Restore the original text (shown until the keyboard closes) and cancel. */
  text_field.text = original_text;
  [self generateKeyboardCancelEvent];
}

/*
 * Add a text field so we can handle input from a popup keyboard and
 * attach it to our root window.
 */
- (void)initUITextField
{
  /* Initialise it if we have not already done so. */
  if (!text_field) {
    text_field = [[UITextField alloc] init];

    text_field.contentScaleFactor = window->getWindowScaleFactor();

    if (toolbar_enabled) {
      [self initToolbar];
      text_field.inputAccessoryView = toolbar;
    }

    [window->rootWindow addSubview:text_field];

    /* Add a handler for when 'return' is pressed on keyboard. */
    [text_field addTarget:self
                   action:@selector(handleKeyboardReturn:)
         forControlEvents:UIControlEventEditingDidEndOnExit];

    /* Add a handler for when the text field changes. */
    [text_field addTarget:self
                   action:@selector(handleKeyboardEditChange:)
         forControlEvents:UIControlEventEditingChanged];

    /* Add a handler for when user edits a text field. */
    [text_field addTarget:self
                   action:@selector(handleKeyboardEditBegin:)
         forControlEvents:UIControlEventEditingDidBegin];

    /* Add a handler for when user finishes editing a text field. */
    [text_field addTarget:self
                   action:@selector(handleKeyboardEditEnd:)
         forControlEvents:UIControlEventEditingDidEnd];
  }
}

- (void)convertWindowCoordToDisplayCoordWithWindow:(int)windowX
                                           windowY:(int)windowY
                                          displayX:(double *)displayX
                                          displayY:(double *)displayY
                                             flipY:(BOOL)flipY
{
  float pixelScale = window->getWindowScaleFactor();
  CGSize logicalWindowSize = window->getLogicalWindowSize();

  *displayX = (double)windowX / pixelScale;
  *displayY = (double)windowY / pixelScale;

  if (flipY) {
    *displayY = logicalWindowSize.height - *displayY;
  }
}

- (UITextField *)getUITextField
{
  return text_field;
}

- (void)setupKeyboard:(const GHOST_KeyboardProperties &)keyboard_properties
{
  /* Initialise it if we have not already done so */
  if (!text_field) {
    [self initUITextField];
  }

  /* Save this set of keyboard properties */
  current_keyboard_properties = keyboard_properties;

  /* Convert the text box coords to display coords */
  CGRect displayRect;
  [self convertWindowCoordToDisplayCoordWithWindow:keyboard_properties.text_box_origin[0]
                                           windowY:keyboard_properties.text_box_origin[1]
                                          displayX:&displayRect.origin.x
                                          displayY:&displayRect.origin.y
                                             flipY:true];

  [self convertWindowCoordToDisplayCoordWithWindow:keyboard_properties.text_box_size[0]
                                           windowY:keyboard_properties.text_box_size[1]
                                          displayX:&displayRect.size.width
                                          displayY:&displayRect.size.height
                                             flipY:false];

  /* The iOS text field only collects the keyboard's input: Blender's own field shows the text,
   * its selection and cursor as they're typed (#handleKeyboardEditChange). It sits off screen so
   * no tap reaches it (on top of Blender's field it took taps: the iOS edit menu, a caret where
   * the finger was) and draws nothing. */
  text_field.frame = CGRectMake(-4000.0, -4000.0, displayRect.size.width, displayRect.size.height);

  if (toolbar_enabled) {
    /* Classic Touch's frame: no bar for a field that stays in view (see above). */
    ghost_ios_text_field = text_field;
    ghost_ios_keyboard_toolbar = toolbar;
    ghost_ios_field_bottom = displayRect.origin.y;
    ghost_ios_keyboard_bar_update(window->getLogicalWindowSize().height);
  }

  /* Initialise text with existing string. */
  text_field.text = keyboard_properties.text_string ?
                        [NSString stringWithUTF8String:keyboard_properties.text_string] :
                        @"";
  /* Take a copy of the string so we can restore it if neccessary (retained: this file isn't ARC;
   * an autoreleased copy was gone by the time Cancel read it). */
  [original_text release];
  original_text = keyboard_properties.text_string ?
                      [[NSString alloc] initWithUTF8String:keyboard_properties.text_string] :
                      [@"" retain];

  /* Set keyboard type and text alignment.
   * NOTE - the keyboard type is only honoured if using an Apple
   * pencil or if the keyboard is floating.
   * Otherwise it will just be the default full screen type. */
  switch (keyboard_properties.keyboard_type) {
    case GHOST_KeyboardProperties::ascii_keyboard_type: {
      text_field.keyboardType = UIKeyboardTypeASCIICapable;
      text_field.textAlignment = NSTextAlignmentLeft;
      break;
    }
    case GHOST_KeyboardProperties::decimal_numpad_keyboard_type: {
      text_field.keyboardType = UIKeyboardTypeDecimalPad;
      text_field.textAlignment = NSTextAlignmentCenter;
      break;
    }
    case GHOST_KeyboardProperties::numpad_keyboard_type: {
      text_field.keyboardType = UIKeyboardTypeNumberPad;
      text_field.textAlignment = NSTextAlignmentCenter;
      break;
    }
    default: {
      /* What's the sensible baviour here? Default? Assert? */
      text_field.keyboardType = UIKeyboardTypeDefault;
      text_field.textAlignment = NSTextAlignmentLeft;
    }
  }
  /* Reset keyboard type to default if not using Apple Pencil
   * or it's not floating. (Need to add floating detection.) */
  if (!last_tap_with_pencil) {
    // text_field.keyboardType = UIKeyboardTypeDefault;
  }

  /* Set light/dark mode or adopt system default. */
  text_field.keyboardAppearance = UIKeyboardAppearanceDefault;

  /* The keyboard's return key says what it does (HIG: Done ends the entry and applies it). */
  text_field.returnKeyType = UIReturnKeyDone;

  /* This seems sensible given Blender's typical behaviour. */
  text_field.autocorrectionType = UITextAutocorrectionTypeNo;
  text_field.spellCheckingType = UITextSpellCheckingTypeNo;

  /* Set font size. */
  float fontSize = keyboard_properties.font_size / window->getWindowScaleFactor();
  text_field.font = [UIFont systemFontOfSize:fontSize];

  /* Invisible: Blender draws the text. */
  text_field.textColor = UIColor.clearColor;
  text_field.tintColor = UIColor.clearColor;

  [self applyInitialTextSelection];

  /* Setup the tool bar if it's enabled. */
  if (toolbar_enabled) {
    toolbar_live_text_item.title = text_field.text;
    toolbar_tip_item.title = keyboard_properties.tip_text ?
                                 [NSString stringWithCString:keyboard_properties.tip_text
                                                    encoding:NSUTF8StringEncoding] :
                                 @"";
  }
}

/* The selection Blender asked for (the whole value, as on the desktop: typing replaces it).
 * UIKit keeps a selection only once the field is the first responder, so this runs again after
 * #popupOnscreenKeyboard makes it so. */
- (void)applyInitialTextSelection
{
  const GHOST_KeyboardProperties &keyboard_properties = current_keyboard_properties;
  switch (keyboard_properties.inital_text_state) {
    case GHOST_KeyboardProperties::select_all_text: {
      [text_field selectAll:nil];
      break;
    }
    case GHOST_KeyboardProperties::select_text_range: {
      UITextPosition *startPosition = [text_field
          positionFromPosition:text_field.beginningOfDocument
                        offset:keyboard_properties.text_select_range[0]];
      UITextPosition *endPosition = [text_field
          positionFromPosition:text_field.beginningOfDocument
                        offset:keyboard_properties.text_select_range[1]];
      text_field.selectedTextRange = [text_field textRangeFromPosition:startPosition
                                                            toPosition:endPosition];
      break;
    }
    case GHOST_KeyboardProperties::move_cursor_to_start: {
      UITextPosition *beginning = text_field.beginningOfDocument;
      text_field.selectedTextRange = [text_field textRangeFromPosition:beginning
                                                            toPosition:beginning];
      break;
    }
    case GHOST_KeyboardProperties::move_cursor_to_end: {
      UITextPosition *end = text_field.endOfDocument;
      text_field.selectedTextRange = [text_field textRangeFromPosition:end toPosition:end];
      break;
    }
    default: {
      GHOST_ASSERT(FALSE, "GHOST_SystemIOS::setupTextField unsupported text select option");
    }
  }
}

- (void)externalKeyboardChange:(NSNotification *)notification
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }
  external_keyboard_connected = [GCKeyboard coalescedKeyboard] != nil;
  IOS_INPUT_LOG(@"External Keyboard %s",
                external_keyboard_connected ? "Connected" : "Disconnected");
}

/* IOS_FIXME - Not currently used, could be removed. */
- (void)keyboardWillChange:(NSNotification *)notification
{
  if (window == nullptr) {
    return; /* Its window has closed (#windowIOSWillClose). */
  }

  CGRect keyboardRect = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
  const bool will_hide = [notification.name isEqualToString:UIKeyboardWillHideNotification];
  /* iPadOS's floating keyboard: a frame of no size (it gives none), one narrower than the
   * screen, or "hidden" while the field still has it (undocked to floating). A full width frame:
   * docked again. */
  {
    const bool zero = keyboardRect.size.width < 1.0 || keyboardRect.size.height < 1.0;
    UIScreen *screen = text_field.window.screen ?: UIScreen.mainScreen;
    if (will_hide) {
      if (onscreen_keyboard_active && text_field.isFirstResponder) {
        ghost_ios_keyboard_floating = true;
      }
    }
    else if (zero) {
      ghost_ios_keyboard_floating = true;
    }
    else {
      ghost_ios_keyboard_floating = keyboardRect.size.width < screen.bounds.size.width - 2.0;
    }
  }
  /* Sometimes we see a zero value for the end-frame value, possibly because... timing? */
  if (keyboardRect.size.width == 0 || keyboardRect.size.height == 0) {
    keyboardRect = [notification.userInfo[UIKeyboardFrameBeginUserInfoKey] CGRectValue];
  }
  if (will_hide && ghost_ios_keyboard_floating && toolbar_enabled && text_field != nil &&
      text_field.isFirstResponder)
  {
    /* Floating now: the bar comes back with it. */
    dispatch_async(dispatch_get_main_queue(), ^{
      UITextField *field = ghost_ios_text_field;
      if (field != nil && field.window != nil && field.isFirstResponder) {
        ghost_ios_keyboard_bar_update(field.window.bounds.size.height);
      }
    });
  }
  /* Classic Touch's frame: where the keys' top is decides whether the edited field needs the bar
   * (see #ghost_ios_keyboard_bar_update). The frame is the screen's; the window fills it. */
  if (toolbar_enabled && text_field != nil && window != nullptr &&
      ![notification.name isEqualToString:UIKeyboardWillHideNotification])
  {
    ghost_ios_keyboard_rect = keyboardRect;
    /* Development (touch.log): what the keyboard said and the window's size at that moment, to
     * find why the keys' place is read wrong after a rotation. */
    {
      const CGRect begin = [notification.userInfo[UIKeyboardFrameBeginUserInfoKey] CGRectValue];
      const CGRect end = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
      UIWindow *host = text_field.window;
      GHOST_iosTouchLog(
          [NSString stringWithFormat:@"keyboard %@: begin %.0f,%.0f %.0fx%.0f end %.0f,%.0f "
                                     @"%.0fx%.0f, window %.0fx%.0f, screen %.0fx%.0f, local %d",
                                     notification.name, begin.origin.x, begin.origin.y,
                                     begin.size.width, begin.size.height, end.origin.x,
                                     end.origin.y, end.size.width, end.size.height,
                                     host.bounds.size.width, host.bounds.size.height,
                                     host.screen.bounds.size.width, host.screen.bounds.size.height,
                                     int([notification.userInfo[UIKeyboardIsLocalUserInfoKey]
                                         boolValue])]
              .UTF8String);
    }
    /* Once the keyboard has taken its new place (this arrives before it moves). */
    const bool active = onscreen_keyboard_active;
    for (const double delay : {0.05, 0.5}) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(delay * NSEC_PER_SEC)),
                     dispatch_get_main_queue(),
                     ^{
                       UITextField *field = ghost_ios_text_field;
                       if (field != nil && field.window != nil) {
                         if (active && field.isFirstResponder) {
                           ghost_ios_keyboard_bar_update(field.window.bounds.size.height);
                         }
                         else {
                           ghost_ios_keyboard_read(field);
                         }
                       }
                     });
    }
  }
}

- (const GHOST_TabletData)getTabletData
{
  return tablet_data;
}

- (GHOST_TSuccess)popupOnscreenKeyboard:(const GHOST_KeyboardProperties &)keyboard_properties
{
  @synchronized(self) {
    IOS_INPUT_LOG(@"Keyboard popup request received %@", text_field.text);
    [self setupKeyboard:keyboard_properties];

    if (!onscreen_keyboard_active &&
        keyboard_properties.keyboard_type ==
            GHOST_KeyboardProperties::decimal_numpad_keyboard_type &&
        ghost_ios_number_pad.wanted && ghost_ios_number_pad.wanted() &&
        [self beginNumberPad:keyboard_properties])
    {
      return GHOST_kSuccess;
    }
    if (!onscreen_keyboard_active) {
      text_field.userInteractionEnabled = YES;
      if (![text_field becomeFirstResponder]) {
        GHOST_ASSERT(FALSE, "GHOST_SystemIOS::popupOnScreenKeyboard Failed to display keyboard");
      }
      onscreen_keyboard_active = true;
      entry_return_sent = false;
      ghost_ios_entry_window = self;
      /* Now that the field is the first responder its selection holds (whole value selected). */
      [self applyInitialTextSelection];
    }
  }
  return GHOST_kSuccess;
}

- (GHOST_TSuccess)hideOnscreenKeyboard
{
  /* Lock access around keyboard handling events. */
  @synchronized(self) {
    IOS_INPUT_LOG(@"Keyboard hide request received %@", text_field.text);

    if (onscreen_keyboard_active) {
      /*
       This must come first so that any of the keyboard event handlers that get
       triggered in response to shutting down the keyboard don't do anything
       (like generating events back to Blender)
       */
      onscreen_keyboard_active = false;
      if (ghost_ios_entry_window == self) {
        ghost_ios_entry_window = nil;
      }
      if (entry_text_key_down) {
        /* The entry has ended (Blender asks for this from #ui_textedit_end, however it ended:
         * Return, Esc, a click elsewhere): the release of the text-edit key, which every change
         * of the text pressed. Never released, it was the key Blender's event state held from
         * the first character typed on (`eventstate->keymodifier` 254, read on the device
         * 11-23). */
        entry_text_key_down = false;
        system->pushEvent(std::make_unique<GHOST_EventKey>(system->getMilliSeconds(),
                                                           GHOST_kEventKeyUp,
                                                           window,
                                                           GHOST_kKeyTextEdit,
                                                           false,
                                                           nullptr));
      }
      if (entry_pad) {
        /* Blender ended the entry (the pad's Done or Cancel, a click elsewhere, a key): the pad
         * closes without a word (its own text already went to Blender). */
        entry_pad = false;
        if (ghost_ios_number_pad.end) {
          ghost_ios_number_pad.end();
        }
      }

      /* Shut down the keyboard. */
      [text_field resignFirstResponder];
      /*
       IOS_FIXME - Note: This may cause the console to display the warning message:
       "-[UIApplication _touchesEvent] will no longer work as expected. Please stop using it."
       But since this is being generated by Apple OS code there's nothing obvious to fix it right
       now.
       */

      IOS_INPUT_LOG(@"Resigned keyboard responder");
      /*
       This is required to disable any subsequent interactions with the text field that could
       potentially bypass Blender's input handling (since the UITextField is now live
       on the view)
       */
      text_field.userInteractionEnabled = NO;

      /* Save the input (a copy: the NSString goes away with the text field's text). */
      keyboard_text = text_field.text ? std::string([text_field.text UTF8String]) : std::string();
      text_field_string = keyboard_text.c_str();

      /* Delete the text field copy of the string */
      text_field.text = nil;
    }
  }
  IOS_INPUT_LOG(@"Text field value was %s", text_field_string);
  return GHOST_kSuccess;
}

- (const char *)getLastKeyboardString
{
  /* Lock access around keyboard handling events */
  @synchronized(self) {
    /* While typing, the field's live text (empty too, when everything was deleted); after the
     * keyboard closed, the text it had then. */
    if (onscreen_keyboard_active && text_field != nil) {
      keyboard_text = text_field.text ? std::string([text_field.text UTF8String]) :
                                        std::string();
    }
    text_field_string = keyboard_text.c_str();
  }
  return text_field_string;
}

@end

extern "C" void GHOST_iosCommitTextEntry(void)
{
  if (ghost_ios_pad_active()) {
    /* The number pad is up: as a tap outside it (it applies; its own text goes to Blender). */
    if (ghost_ios_number_pad.apply) {
      ghost_ios_number_pad.apply();
    }
    return;
  }
  if (ghost_ios_entry_window != nil) {
    [ghost_ios_entry_window generateKeyboardReturnEvent];
  }
}

/** Development: the bar's Cancel, pressed (the keyboard bar check's `cancel`). */
extern "C" void GHOST_iosCancelTextEntry(void)
{
  if (ghost_ios_entry_window != nil) {
    [ghost_ios_entry_window handleCancelButton];
  }
}

/**
 * Development (SHARiT's checks: `Documents/sharit_key_request`): one step of a key script, as a
 * keyboard would give it. `text`: typed into Blender's text entry while one is open, as the
 * on-screen keyboard types; else as a hardware keyboard's key presses. `key`: "RETURN", "ESC",
 * "TAB", "BACKSPACE", "DEL", "UP", "DOWN", "LEFT", "RIGHT", "SPACE"; while an entry is open,
 * Return and Esc end it as the keyboard bar does (Blender applies or cancels). False: unknown key.
 */
static UIResponder *ghost_ios_dev_first_responder = nil; /* Only during GHOST_iosDevKey. */

@interface UIResponder (GHOSTDevFirstResponder)
- (void)ghost_ios_devFindFirstResponder:(id)sender;
@end

@implementation UIResponder (GHOSTDevFirstResponder)
/** Sent to the first responder (an action sent to nil): it names itself. */
- (void)ghost_ios_devFindFirstResponder:(id)sender
{
  ghost_ios_dev_first_responder = self;
}
@end

extern "C" bool GHOST_iosDevKey(const char *text, const char *key)
{
  GHOST_System *system = static_cast<GHOST_System *>(GHOST_ISystem::getSystem());
  GHOST_IWindow *window = system ? system->getWindowManager()->getActiveWindow() : nullptr;
  const bool entry = ghost_ios_text_field != nil && ghost_ios_text_field.isFirstResponder;
  /* A native text field of SHARiT's holding the keyboard (a search field, a name field) gets the
   * keys as the on-screen keyboard gives them. */
  if (!entry) {
    ghost_ios_dev_first_responder = nil;
    [UIApplication.sharedApplication sendAction:@selector(ghost_ios_devFindFirstResponder:)
                                             to:nil
                                           from:nil
                                       forEvent:nil];
    UIResponder *found = ghost_ios_dev_first_responder;
    const bool text_view = [found isKindOfClass:UITextField.class] ||
                           [found isKindOfClass:UITextView.class];
    UIResponder<UIKeyInput> *native = text_view ?
                                          (UIResponder<UIKeyInput> *)found :
                                          nil;
    if (native) {
      const std::string name = key ? key : "";
      if (text) {
        [native insertText:[NSString stringWithUTF8String:text]];
      }
      else if (name == "RETURN") {
        [native insertText:@"\n"];
      }
      else if (name == "BACKSPACE") {
        [native deleteBackward];
      }
      else if (name == "ESC") {
        [native resignFirstResponder];
      }
      else {
        return false;
      }
      return true;
    }
  }
  auto press = [&](const GHOST_TKey k, const char *utf8) {
    if (system == nullptr || window == nullptr) {
      return;
    }
    char buf[6] = {0};
    if (utf8) {
      strncpy(buf, utf8, sizeof(buf) - 1);
    }
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyDown, window, k, false, buf));
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(), GHOST_kEventKeyUp, window, k, false, nullptr));
  };
  if (text) {
    if (entry) {
      [ghost_ios_text_field insertText:[NSString stringWithUTF8String:text]];
      return true;
    }
    for (const char *c = text; *c; c++) {
      const char ch = *c;
      const char utf8[2] = {ch, 0};
      GHOST_TKey k = GHOST_kKeyUnknown;
      if (ch >= 'a' && ch <= 'z') {
        k = GHOST_TKey(GHOST_kKeyA + (ch - 'a'));
      }
      else if (ch >= 'A' && ch <= 'Z') {
        k = GHOST_TKey(GHOST_kKeyA + (ch - 'A'));
      }
      else if (ch >= '0' && ch <= '9') {
        k = GHOST_TKey(GHOST_kKey0 + (ch - '0'));
      }
      else if (ch == ' ') {
        k = GHOST_kKeySpace;
      }
      press(k, utf8);
    }
    return true;
  }
  const std::string name = key ? key : "";
  if (entry && (name == "RETURN" || name == "ESC")) {
    if (name == "RETURN") {
      GHOST_iosCommitTextEntry();
    }
    else {
      GHOST_iosCancelTextEntry();
    }
    return true;
  }
  static const std::pair<const char *, GHOST_TKey> keys[] = {
      {"RETURN", GHOST_kKeyEnter}, {"ESC", GHOST_kKeyEsc}, {"TAB", GHOST_kKeyTab},
      {"BACKSPACE", GHOST_kKeyBackSpace}, {"DEL", GHOST_kKeyDelete}, {"UP", GHOST_kKeyUpArrow},
      {"DOWN", GHOST_kKeyDownArrow}, {"LEFT", GHOST_kKeyLeftArrow},
      {"RIGHT", GHOST_kKeyRightArrow}, {"SPACE", GHOST_kKeySpace},
  };
  for (const auto &k : keys) {
    if (name == k.first) {
      press(k.second, k.second == GHOST_kKeySpace ? " " : nullptr);
      return true;
    }
  }
  return false;
}

/**
 * Development (the bench's `Documents/sharit_keyboard_request`, editors 12-08): a hardware key
 * pressed (\a down) or released, as UIKit gives it: \a usage its HID usage, \a characters and
 * \a ignoring its text with and without the modifiers (UTF-8; the bench gives a US layout's), and
 * \a flags the #UIKeyModifierFlags held. The bench cannot make UIKit's key events (an iPad app on
 * the Mac gets them from AppKit), so this does what UIKit does with one: a text field or view
 * holding the keyboard types the key's text (and takes Backspace and Return); any other key goes
 * up to the key window's Blender window as an unhandled press does (#GHOSTUIWindow's
 * `ghostKey:`, the same method UIKit's presses reach). Returns whether Blender took it.
 */
extern "C" bool GHOST_iosBenchKey(
    long usage, const char *characters, const char *ignoring, long flags, bool down)
{
  UIResponder *first = ghost_ios_keyboard_responder();
  if ([first conformsToProtocol:@protocol(UIKeyInput)] &&
      (flags & (UIKeyModifierCommand | UIKeyModifierControl)) == 0)
  {
    UIResponder<UIKeyInput> *input = (UIResponder<UIKeyInput> *)first;
    NSString *text = characters ? [NSString stringWithUTF8String:characters] : @"";
    const unichar c = text.length > 0 ? [text characterAtIndex:0] : 0;
    if (usage == UIKeyboardHIDUsageKeyboardDeleteOrBackspace) {
      if (down) {
        [input deleteBackward];
      }
      return false;
    }
    if (usage == UIKeyboardHIDUsageKeyboardReturnOrEnter) {
      if (down) {
        [input insertText:@"\n"];
      }
      return false;
    }
    if (c >= 32 && c != 127 && !(c >= 0xF700 && c <= 0xF8FF)) {
      if (down) {
        [input insertText:text];
      }
      return false;
    }
  }
  /* The key window, if it is one of Blender's; else Blender's active window's. */
  GHOSTUIWindow *target = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *w in ((UIWindowScene *)scene).windows) {
      if (w.isKeyWindow && [w isKindOfClass:GHOSTUIWindow.class]) {
        target = (GHOSTUIWindow *)w;
      }
    }
  }
  if (target == nil) {
    GHOST_System *system = static_cast<GHOST_System *>(GHOST_ISystem::getSystem());
    GHOST_WindowIOS *active = system ? static_cast<GHOST_WindowIOS *>(
                                           system->getWindowManager()->getActiveWindow()) :
                                       nullptr;
    UIWindow *w = active ? active->getView().window : nil;
    if ([w isKindOfClass:GHOSTUIWindow.class]) {
      target = (GHOSTUIWindow *)w;
    }
  }
  return target != nil && [target ghostKey:usage
                                characters:characters ? @(characters) : @""
                                  ignoring:ignoring ? @(ignoring) : @""
                                     flags:flags
                                      down:down];
}

@interface GHOST_IOSViewController : UIViewController

- (nonnull instancetype)initWithMetalKitView:(nonnull MTKView *)mtkView;

@end

@implementation GHOST_IOSViewController
{
  MTKView *_view;
  GHOST_IOSMetalRenderer *_renderer;
}

- (nonnull instancetype)initWithMetalKitView:(nonnull MTKView *)mtkView
{
  _view = mtkView;
  _view.multipleTouchEnabled = YES;
  self = [super init];
  self.view = (UIView *)mtkView;

  return self;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  _view = (MTKView *)self.view;
  _view.enableSetNeedsDisplay = NO;
  _view.device = MTLCreateSystemDefaultDevice();
  _view.clearColor = MTLClearColorMake(0, 0, 0, 1.0);
  _view.paused = NO;
  _view.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
  _view.autoResizeDrawable = YES;
  _view.contentMode = UIViewContentModeScaleToFill;
  _view.contentScaleFactor = [[UIScreen mainScreen] scale];
  /* Set the refresh rate to the screen's maximum. There may be some value in capping
   * this value to preserve battery life (60fps seems to work well). */
  _view.preferredFramesPerSecond = [UIScreen mainScreen].maximumFramesPerSecond;
  _renderer = [[GHOST_IOSMetalRenderer alloc] initWithMetalKitView:_view];
  if (!_renderer) {
    NSLog(@"Renderer initialization failed");
    return;
  }

  [_renderer mtkView:_view drawableSizeWillChange:_view.drawableSize];

  _view.delegate = _renderer;
}

- (void)handleGesture:(UIGestureRecognizer *)gestureRecognizer
{
}

/* (editors, 12-08) Blender's keyboard: holding it, the hardware keys come up through Blender's
 * window (#GHOSTUIWindow's presses). */
- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  if ([self.view.window respondsToSelector:@selector(ghostClaimKeyboard)]) {
    [(GHOSTUIWindow *)self.view.window ghostClaimKeyboard];
  }
}

- (BOOL)prefersHomeIndicatorAutoHidden
{
  /* Make the Home Indicator (the bottom-center white navigation bar) auto-hide when possible. */
  return YES;
}

@end

/* -------------------------------------------------------------------- */
/** \name Panel windows (SHARiT, hand test 1)
 *
 * Preferences and Blender's other temporary windows open as a centred floating panel over the
 * main window, in its scene (Apple's form sheet proportions: about 2/3 of the width and 3/4 of
 * the height), not as a full screen iPad window of their own. Behind Blender's window, a chrome
 * window draws the panel's body and shadow and its 44 pt title bar with Done. Touches inside
 * the panel go to it; outside it, to the main window, which stays visible around it.
 * \{ */

static constexpr CGFloat ghost_panel_bar = 44.0;
static constexpr CGFloat ghost_panel_radius = 14.0;

@interface GHOSTPanelChrome : NSObject {
 @public
  UIWindow *chrome_window;
  UILabel *title_label;
  GHOST_WindowIOS *ghost_window;
}
- (instancetype)initWithScene:(UIWindowScene *)scene
                  ghostWindow:(GHOST_WindowIOS *)ghost_window
                        level:(UIWindowLevel)level;
- (void)setTitle:(NSString *)title;
- (void)tearDown;
@end

/** The panel's chrome (its title bar with Done): a touch on it ends a field's entry and applies
 * it, as a touch in any other window does (see #GHOSTUIWindow sendEvent). */
@interface GHOSTPanelChromeWindow : UIWindow
@end
@implementation GHOSTPanelChromeWindow
- (void)sendEvent:(UIEvent *)event
{
  if (event.type == UIEventTypeTouches) {
    for (UITouch *touch in event.allTouches) {
      if (touch.window == self && touch.phase == UITouchPhaseBegan) {
        GHOST_iosCommitTextEntry();
        break;
      }
    }
  }
  [super sendEvent:event];
}
@end

@implementation GHOSTPanelChrome

- (instancetype)initWithScene:(UIWindowScene *)scene
                  ghostWindow:(GHOST_WindowIOS *)ghost
                        level:(UIWindowLevel)level
{
  self = [super init];
  ghost_window = ghost;
  chrome_window = [[GHOSTPanelChromeWindow alloc] initWithWindowScene:scene];
  chrome_window.windowLevel = level;
  chrome_window.backgroundColor = UIColor.clearColor;
  chrome_window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  /* The shadow on the window; the body's corners clipped on its root view. */
  chrome_window.layer.shadowColor = UIColor.blackColor.CGColor;
  chrome_window.layer.shadowOpacity = 0.35f;
  chrome_window.layer.shadowRadius = 24.0;
  chrome_window.layer.shadowOffset = CGSizeMake(0.0, 8.0);

  UIViewController *controller = [[[UIViewController alloc] init] autorelease];
  UIView *body = controller.view;
  body.backgroundColor = UIColor.secondarySystemBackgroundColor;
  body.layer.cornerRadius = ghost_panel_radius;
  body.layer.cornerCurve = kCACornerCurveContinuous;
  body.clipsToBounds = YES;
  chrome_window.rootViewController = controller;

  UIView *bar = [[[UIView alloc] init] autorelease];
  bar.translatesAutoresizingMaskIntoConstraints = NO;
  [body addSubview:bar];
  title_label = [[UILabel alloc] init];
  title_label.translatesAutoresizingMaskIntoConstraints = NO;
  title_label.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
  title_label.textColor = UIColor.labelColor;
  title_label.textAlignment = NSTextAlignmentCenter;
  title_label.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [bar addSubview:title_label];

  UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
  config.title = @"Done";
  config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
    NSMutableDictionary *out = [[attrs mutableCopy] autorelease];
    out[NSFontAttributeName] = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    return out;
  };
  UIButton *done = [UIButton buttonWithConfiguration:config primaryAction:nil];
  done.translatesAutoresizingMaskIntoConstraints = NO;
  done.accessibilityIdentifier = @"SHARiTPanelDone";
  [done addTarget:self action:@selector(donePressed) forControlEvents:UIControlEventTouchUpInside];
  [bar addSubview:done];

  UIView *line = [[[UIView alloc] init] autorelease];
  line.translatesAutoresizingMaskIntoConstraints = NO;
  line.backgroundColor = UIColor.separatorColor;
  [bar addSubview:line];

  [NSLayoutConstraint activateConstraints:@[
    [bar.topAnchor constraintEqualToAnchor:body.topAnchor],
    [bar.leadingAnchor constraintEqualToAnchor:body.leadingAnchor],
    [bar.trailingAnchor constraintEqualToAnchor:body.trailingAnchor],
    [bar.heightAnchor constraintEqualToConstant:ghost_panel_bar],
    [title_label.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
    [title_label.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
    [title_label.leadingAnchor constraintGreaterThanOrEqualToAnchor:bar.leadingAnchor
                                                           constant:88.0],
    [done.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-8.0],
    [done.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
    [done.heightAnchor constraintGreaterThanOrEqualToConstant:44.0],
    [done.widthAnchor constraintGreaterThanOrEqualToConstant:60.0],
    [done.leadingAnchor constraintGreaterThanOrEqualToAnchor:title_label.trailingAnchor
                                                    constant:8.0],
    [line.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
    [line.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
    [line.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
    [line.heightAnchor
        constraintEqualToConstant:1.0 / MAX(chrome_window.traitCollection.displayScale, 1.0)],
  ]];
  return self;
}

- (void)setTitle:(NSString *)title
{
  title_label.text = title;
}

- (void)donePressed
{
  if (ghost_window) {
    ghost_window->requestPanelClose();
  }
}

- (void)tearDown
{
  ghost_window = nullptr;
  chrome_window.hidden = YES;
  chrome_window.rootViewController = nil;
  chrome_window.windowScene = nil;
}

- (void)dealloc
{
  [title_label release];
  [chrome_window release];
  [super dealloc];
}
@end

void GHOST_WindowIOS::attachAsPanel()
{
  UIWindowScene *scene = GHOST_iosGetWindowScene();
  if (scene == nil) {
    /* No main scene (should not happen): an iPad window of its own, as before. */
    is_panel_window_ = false;
    GHOST_iosRequestSceneWindow(this);
    return;
  }
  is_panel_window_ = true;
  ghost_ios_panel_count++;
  /* Above the main window and SHARiT's native views over it (they sit at most one level over
   * the alert level); a later panel above an earlier one. */
  const UIWindowLevel level = UIWindowLevelAlert + 2.0 + 0.2 * (ghost_ios_panel_count - 1);
  GHOSTPanelChrome *chrome = [[GHOSTPanelChrome alloc] initWithScene:scene
                                                         ghostWindow:this
                                                               level:level];
  panel_chrome_ = chrome;
  if (window_title_) {
    [chrome setTitle:[NSString stringWithUTF8String:window_title_]];
  }
  rootWindow.windowScene = scene;
  rootWindow.windowLevel = level + 0.1;
  rootWindow.clipsToBounds = YES;
  rootWindow.layer.cornerRadius = ghost_panel_radius;
  rootWindow.layer.cornerCurve = kCACornerCurveContinuous;
  rootWindow.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
  layoutPanel();
  chrome->chrome_window.hidden = NO;
  [rootWindow makeKeyAndVisible];
  system_ios_->pushEvent(std::make_unique<GHOST_Event>(
      system_ios_->getMilliSeconds(), GHOST_kEventWindowSize, this));
  system_ios_->pushEvent(std::make_unique<GHOST_Event>(
      system_ios_->getMilliSeconds(), GHOST_kEventWindowUpdate, this));
  system_ios_->focusWindow(this);
}

void GHOST_WindowIOS::layoutPanel()
{
  GHOSTPanelChrome *chrome = (GHOSTPanelChrome *)panel_chrome_;
  UIWindowScene *scene = GHOST_iosGetWindowScene();
  if (!is_panel_window_ || chrome == nil || scene == nil) {
    return;
  }
  const CGRect b = scene.coordinateSpace.bounds;
  /* The main window's safe area (the status bar, the home indicator). */
  UIEdgeInsets safe = UIEdgeInsetsZero;
  for (UIWindow *w in scene.windows) {
    if (CGRectEqualToRect(w.frame, b)) {
      safe = w.safeAreaInsets;
      break;
    }
  }
  const CGFloat side = MAX(MAX(safe.left, safe.right), 20.0);
  const CGFloat top = MAX(safe.top, 20.0) + 12.0;
  const CGFloat bottom = MAX(safe.bottom, 12.0) + 12.0;
  const CGFloat avail_w = MAX(b.size.width - 2.0 * side, 320.0);
  const CGFloat avail_h = MAX(b.size.height - top - bottom, 320.0);
  const CGFloat w = MIN(MAX(round(b.size.width * 2.0 / 3.0), 560.0), avail_w);
  const CGFloat h = MIN(MAX(round(b.size.height * 3.0 / 4.0), 420.0), avail_h);
  const CGFloat x = round((b.size.width - w) / 2.0);
  const CGFloat y = round(top + MAX(0.0, (avail_h - h) / 2.0));
  chrome->chrome_window.frame = CGRectMake(x, y, w, h);
  chrome->chrome_window.layer.shadowPath =
      [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, w, h)
                                 cornerRadius:ghost_panel_radius]
          .CGPath;
  rootWindow.frame = CGRectMake(x, y + ghost_panel_bar, w, h - ghost_panel_bar);
  panel_scene_width_ = b.size.width;
  panel_scene_height_ = b.size.height;
}

void GHOST_WindowIOS::panelRelayoutIfNeeded()
{
  if (!is_panel_window_) {
    return;
  }
  UIWindowScene *scene = GHOST_iosGetWindowScene();
  const CGSize size = scene ? scene.coordinateSpace.bounds.size : CGSizeZero;
  if (scene && (size.width != panel_scene_width_ || size.height != panel_scene_height_)) {
    /* The new frame changes the view's drawable: the display callback then tells Blender. */
    layoutPanel();
  }
}

void GHOST_WindowIOS::requestPanelClose()
{
  system_ios_->pushEvent(std::make_unique<GHOST_Event>(
      system_ios_->getMilliSeconds(), GHOST_kEventWindowClose, this));
}

/** \} */

GHOST_WindowIOS::GHOST_WindowIOS(GHOST_SystemIOS *system_ios,
                                 const char *title,
                                 int32_t left,
                                 int32_t bottom,
                                 uint32_t width,
                                 uint32_t height,
                                 GHOST_TWindowState state,
                                 GHOST_TDrawingContextType type,
                                 const GHOST_ContextParams &context_params,
                                 bool /*is_dialog*/,
                                 GHOST_WindowIOS *parent_window)
    : GHOST_Window(width, height, state, context_params, false), metal_view_(nil)
{
  full_screen_ = false;
  system_ios_ = system_ios;
  /* Parent window will be the window that focus is returned to upon close. */
  parent_window_ = parent_window;
  window_title_ = nullptr;

  /* Create MTKView. */
  metal_view_ = [[MTKView alloc] initWithFrame:CGRectMake(left, bottom, width, height)];
  [metal_view_ retain];
  GHOST_ASSERT(metal_view_, "metalview not valid");

  /* Create view controller. */
  UIApplication *app = [UIApplication sharedApplication];
  GHOST_ASSERT(app, "App not valid");
  id<UIApplicationDelegate> app_delegate = [app delegate];
  GHOST_ASSERT(app_delegate, "App not valid");

  GHOSTUIWindow *ghost_rootWindow = nullptr;

  if (full_screen_) {
    /* Init window at native res. */
    /* (One reference, `rootWindow`'s, released by #~GHOST_WindowIOS: until 12-04 a second
     * `retain` here was never released, so no iPad window was ever freed and its `dealloc` never
     * ran.) */
    ghost_rootWindow = [[GHOSTUIWindow alloc] init];
    /* Ensure fullscreen. */
    CGRect rect = [UIScreen mainScreen].bounds;
    rootWindow.frame = rect;
  }
  else {
    /* Init window at specified size. */
    ghost_rootWindow = [[GHOSTUIWindow alloc]
        initWithFrame:CGRectMake(left, bottom, width, height)];
    [ghost_rootWindow setClipsToBounds:YES];
  }

  rootWindow = (UIWindow *)ghost_rootWindow;

  /* With the UIScene life-cycle a window is only shown once it belongs to a scene. The first
   * window takes the app's scene; any other asks iOS for an iPad window of its own (see
   * #attachToWindowScene). */
  /* Every window after the first, with a parent or not (a render view opens without one): a
   * second top-level window would take over the main window's place (its drawing stopped). */
  is_scene_window_ = (parent_window != nullptr) ||
                     !system_ios_->getWindowManager()->getWindows().empty();
  if (!is_scene_window_) {
    if (UIWindowScene *window_scene = GHOST_iosGetWindowScene()) {
      rootWindow.windowScene = window_scene;
    }
  }

  [ghost_rootWindow setSystemAndWindowIOS:system_ios_ windowIOS:this];
  /* The main window (the first, with no parent) hosts the native iOS interface. */
  if (!is_scene_window_) {
    GHOST_iosNativeUISetHostWindow(rootWindow);
  }
  if (!is_scene_window_) {
    rootWindow.windowLevel = UIWindowLevelAlert;
  }

  GHOST_ASSERT(rootWindow, "UIWindow not valid");
  uiview_controller_ = [[[GHOST_IOSViewController alloc] initWithMetalKitView:metal_view_] retain];
  [uiview_controller_ viewDidLoad];
  GHOST_ASSERT(uiview_controller_, "UIViewController not valid");

  /* Set presentation style depending on whether main window, dialog or temporary window. */
  if (full_screen_) {
    /* Initial window has no parent and is always fullscreen. */
    uiview_controller_.modalPresentationStyle = UIModalPresentationFullScreen;
  }
  else {
    /* Initial window has no parent and is always fullscreen. */
    uiview_controller_.modalPresentationStyle = UIModalPresentationPageSheet;
  }
  rootWindow.rootViewController = uiview_controller_;

  /* Create UIView */
  GHOST_ASSERT(width > 0 && height > 0, "invalid wh");
  uiview_ = uiview_controller_.view;
  GHOST_ASSERT(uiview_, "uiview not valid");

  /* -=S=- hook (usd U3): files of the app's document types dropped on the window
   * (`GHOST_DropIOS.mm`). */
  GHOST_iosDropAttach(uiview_);

  /* Initialize Metal device. */
  metal_view_.device = MTLCreateSystemDefaultDevice();

  /* Enable HDR/EDR Support. */
  CAMetalLayer *metalLayer = (CAMetalLayer *)metal_view_.layer;
  metalLayer.wantsExtendedDynamicRangeContent = YES;
  metalLayer.pixelFormat = MTLPixelFormatRGBA16Float;
  CGColorSpaceRef colorspace = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
  metalLayer.colorspace = colorspace;
  CGColorSpaceRelease(colorspace);

  setDrawingContextType(type);
  updateDrawingContext();
  activateDrawingContext();

  setTitle(title);

  /* Gesture recognizers. */
  [ghost_rootWindow registerGestureRecognizers];
  if (!is_scene_window_) {
    g_pencil_window = ghost_rootWindow;
  }

  deferred_swap_buffers_count = 0;

  if (is_scene_window_) {
    /* It draws from its own display callback, the first window keeps the main loop. SHARiT: a
     * panel over the main window, in its scene (it was an iPad window of its own, full screen,
     * closed like an app). */
    metal_view_.paused = NO;
    is_active_window_ = true;
    attachAsPanel();
    return;
  }

  /* Deactive the parent (if it exists) and activate this one. */
  if (parent_window_) {
    parent_window_->requestToDeactivateWindow();
  }

  /* Make it the key window if there is no other window.
   * (Otherwise there will never be a call to drawInMTKView) */
  if (!system_ios_->current_active_window_) {
    request_to_make_active_ = true;
    makeKeyWindow();
  }
  /* Activate this window at the end of the next draw loop. */
  else {
    requestToActivateWindow();
  }
}

void GHOST_WindowIOS::attachToWindowScene(UIWindowScene *scene)
{
  window_scene_ = [scene retain];
  rootWindow.windowScene = scene;
  rootWindow.frame = scene.coordinateSpace.bounds;
  [rootWindow makeKeyAndVisible];
  metal_view_.paused = NO;
  is_active_window_ = true;
  system_ios_->pushEvent(std::make_unique<GHOST_Event>(
      system_ios_->getMilliSeconds(), GHOST_kEventWindowSize, this));
  /* Its drawing texture is new (and cleared) now that the view has its iPad window: Blender drew
   * the window before that, so it must draw it again at once (it waited for an unrelated redraw:
   * a gray window for up to half a minute). */
  system_ios_->pushEvent(std::make_unique<GHOST_Event>(
      system_ios_->getMilliSeconds(), GHOST_kEventWindowUpdate, this));
  system_ios_->focusWindow(this);
}

GHOST_WindowIOS::~GHOST_WindowIOS()
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

  /* Its iPad window may outlive it a moment (UIKit's own references): nothing there may reach
   * this window afterwards (the bench app's quits, 12-04). */
  [(GHOSTUIWindow *)rootWindow windowIOSWillClose];

  releaseNativeHandles();

  if (is_panel_window_) {
    /* The panel goes; the main window (its parent) takes the keyboard back. */
    GHOSTPanelChrome *chrome = (GHOSTPanelChrome *)panel_chrome_;
    [chrome tearDown];
    [chrome release];
    panel_chrome_ = nil;
    rootWindow.hidden = YES;
    ghost_ios_panel_count = std::max(ghost_ios_panel_count - 1, 0);
    GHOST_WindowIOS *back = (parent_window_ && system_ios_->validWindow(parent_window_)) ?
                                parent_window_ :
                                nullptr;
    if (back == nullptr) {
      /* No parent (a render view): the first window, which isn't a panel. */
      for (GHOST_IWindow *iwindow : system_ios_->getWindowManager()->getWindows()) {
        GHOST_WindowIOS *w = static_cast<GHOST_WindowIOS *>(iwindow);
        if (w != this && !w->is_scene_window_) {
          back = w;
          break;
        }
      }
    }
    if (back) {
      [back->rootWindow makeKeyWindow];
    }
  }
  if (is_scene_window_) {
    /* Its iPad window goes with it. */
    GHOST_iosForgetSceneWindow(this);
    if (window_scene_ != nil) {
      const bool was_on_screen = window_scene_.activationState ==
                                 UISceneActivationStateForegroundActive;
      GHOST_iosSceneLog(was_on_screen ? "window closed: destroying its (on screen) scene" :
                                        "window closed: destroying its scene");
      [[UIApplication sharedApplication] requestSceneSessionDestruction:window_scene_.session
                                                                options:nil
                                                           errorHandler:nil];
      [window_scene_ release];
      window_scene_ = nil;
      /* Full screen it had replaced the main window: bring that back. */
      if (was_on_screen) {
        if (UIWindowScene *main_scene = GHOST_iosGetWindowScene()) {
          [[UIApplication sharedApplication] requestSceneSessionActivation:main_scene.session
                                                              userActivity:nil
                                                                   options:nil
                                                              errorHandler:nil];
        }
      }
    }
    parent_window_ = nullptr;
  }

  /* Restore application control and display to parent window. */
  if (parent_window_) {
    parent_window_->requestToActivateWindow();
    parent_window_ = nil;
  }
  /* We have no choice but to resign, however this seems like it might cause issues. */
  if (system_ios_->current_active_window_ == this) {
    IOS_WINDOW_LOG(@"~GHOST_WindowIOS(): Warning, deactivating the active window %p?", this);
    requestToDeactivateWindow();
    resignKeyWindow();
  }

  if (metal_view_) {
    metal_view_.delegate = nil;
    [metal_view_ release];
    metal_view_ = nil;
  }
  if (uiview_) {
    [uiview_ release];
    uiview_ = nil;
  }

  /* Release window. */
  if (rootWindow) {
    [rootWindow release];
    rootWindow = nil;
  }
  if (uiview_controller_) {
    [uiview_controller_ release];
    uiview_controller_ = nil;
  }

  if (window_title_) {
    free(window_title_);
    window_title_ = nullptr;
  }

  [pool drain];
}

#pragma mark accessors

bool GHOST_WindowIOS::getValid() const
{
  MTKView *view = metal_view_;
  return GHOST_Window::getValid() && uiview_ != NULL && view != NULL;
}

void *GHOST_WindowIOS::getOSWindow() const
{
  return (void *)uiview_;
}

GHOST_TSuccess GHOST_WindowIOS::swapBufferRelease()
{
  deferred_swap_buffers_count++;
  return GHOST_kSuccess;
}

void GHOST_WindowIOS::flushDeferredSwapBuffers()
{
  if (deferred_swap_buffers_count) {

    /* These two messages should be made asserts when we've fixed all the issues. */
    if (!getValid()) {
      IOS_WINDOW_LOG(@"Ignoring swap (invalid) con(%p) (win=%p)", getContext(), this);
      return;
    }

    if (!is_active_window_) {
      IOS_WINDOW_LOG(@"Ignoring swap (not active window) con(%p) (win=%p)", getContext(), this);
      return;
    }

    IOS_WINDOW_LOG(@"Swapping (ui_View)%p (mtkView)%p con(%p) (win=%p) (sc=%d)",
                   uiview_,
                   metal_view_,
                   getContext(),
                   this,
                   deferred_swap_buffers_count);

    GHOST_ContextIOS *context = reinterpret_cast<GHOST_ContextIOS *>(getContext());
    context->swapBufferRelease();
    deferred_swap_buffers_count = 0;
  }
}

void GHOST_WindowIOS::beginFrame()
{
  GHOSTUIWindow *ui_window = (GHOSTUIWindow *)rootWindow;
  [ui_window beginFrame];
}

void GHOST_WindowIOS::endFrame()
{
  GHOSTUIWindow *ui_window = (GHOSTUIWindow *)rootWindow;
  [ui_window endFrame];
}

void GHOST_WindowIOS::setTitle(const char *title)
{
  if (window_title_) {
    free(window_title_);
    window_title_ = nullptr;
  }
  window_title_ = (char *)malloc(strlen(title) + 1);
  if (!window_title_) {
    GHOST_ASSERT(getValid(), "GHOST_WindowIOS::setTitle(): Failed to alloc mem for window title");
  }
  strcpy(window_title_, title);
  NSString *window_title = [NSString stringWithCString:title encoding:NSUTF8StringEncoding];
  uiview_controller_.title = window_title;
  if (panel_chrome_) {
    [(GHOSTPanelChrome *)panel_chrome_ setTitle:window_title];
  }
}

std::string GHOST_WindowIOS::getTitle() const
{
  return window_title_;
}

void GHOST_WindowIOS::needsDisplayUpdate()
{
  [uiview_ setNeedsDisplay];
}

void GHOST_WindowIOS::getWindowBounds(GHOST_Rect &bounds) const
{
  GHOST_ASSERT(getValid(), "GHOST_WindowIOS::getWindowBounds(): window invalid");

  /* The size Blender draws at is the Metal drawable's: the window's frame can lag behind it
   * while the iPad rotates, or at launch (Blender then drew a stretched, cut-off frame). */
  CGRect screenRect = rootWindow.frame;
  CGFloat scale = [UIScreen mainScreen].scale;
  CGFloat screenWidth = screenRect.size.width * scale;
  CGFloat screenHeight = screenRect.size.height * scale;
  if (metal_view_ != nil && metal_view_.drawableSize.width > 0.0 &&
      metal_view_.drawableSize.height > 0.0)
  {
    screenWidth = metal_view_.drawableSize.width;
    screenHeight = metal_view_.drawableSize.height;
  }

  bounds.b_ = screenHeight;
  bounds.l_ = rootWindow.frame.origin.x;
  bounds.r_ = screenWidth;
  bounds.t_ = rootWindow.frame.origin.y;
}

void GHOST_WindowIOS::getClientBounds(GHOST_Rect &bounds) const
{
  GHOST_ASSERT(getValid(), "GHOST_WindowIOS::getWindowBounds(): window invalid");

  /* The size Blender draws at is the Metal drawable's: the window's frame can lag behind it
   * while the iPad rotates, or at launch (Blender then drew a stretched, cut-off frame). */
  CGRect screenRect = rootWindow.frame;
  CGFloat scale = [UIScreen mainScreen].scale;
  CGFloat screenWidth = screenRect.size.width * scale;
  CGFloat screenHeight = screenRect.size.height * scale;
  if (metal_view_ != nil && metal_view_.drawableSize.width > 0.0 &&
      metal_view_.drawableSize.height > 0.0)
  {
    screenWidth = metal_view_.drawableSize.width;
    screenHeight = metal_view_.drawableSize.height;
  }

  bounds.b_ = screenHeight;
  bounds.l_ = 0;
  bounds.r_ = screenWidth;
  bounds.t_ = 0;
}

GHOST_TSuccess GHOST_WindowIOS::setClientWidth(uint32_t /*width*/)
{
  /* Ignore on iOS fow now. */
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::setClientHeight(uint32_t /*height*/)
{
  /* Ignore on iOS fow now. */
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::setClientSize(uint32_t /*width*/, uint32_t /*height*/)
{
  /* Ignore on iOS fow now. */
  return GHOST_kSuccess;
}

GHOST_TWindowState GHOST_WindowIOS::getState() const
{
  /* TODO: Implement. */
  return GHOST_kWindowStateNormal;
}

void GHOST_WindowIOS::screenToClient(int32_t inX, int32_t inY, int32_t &outX, int32_t &outY) const
{
  /* Pass through for fullscreen windows.
   * TODO: Support coordinate mapping for sized windows. */
  outX = inX;
  outY = inY;
}

void GHOST_WindowIOS::clientToScreen(int32_t inX, int32_t inY, int32_t &outX, int32_t &outY) const
{
  /* Pass through for fullscreen windows.
   * TODO: Support coordinate mapping for sized windows. */
  outX = inX;
  outY = inY;
}

void GHOST_WindowIOS::screenToClientIntern(int32_t inX,
                                           int32_t inY,
                                           int32_t &outX,
                                           int32_t &outY) const
{
  /* Pass through for fullscreen windows.
   * TODO: Support coordinate mapping for sized windows. */
  outX = inX;
  outY = inY;
}

void GHOST_WindowIOS::clientToScreenIntern(int32_t inX,
                                           int32_t inY,
                                           int32_t &outX,
                                           int32_t &outY) const
{
  /* Pass through for fullscreen windows.
   * TODO: Support coordinate mapping for sized windows. */
  outX = inX;
  outY = inY;
}

/* called for event, when window leaves monitor to another */
void GHOST_WindowIOS::setNativePixelSize(void) {}

/**
 * \note Fullscreen switch is not actual fullscreen with display capture.
 * As this capture removes all OS X window manager features.
 *
 * Instead, the menu bar and the dock are hidden, and the window is made border-less and
 * enlarged. Thus, process switch, exposé, spaces, ... still work in fullscreen mode
 */
GHOST_TSuccess GHOST_WindowIOS::setState(GHOST_TWindowState /*state*/)
{
  // Ignore on iOS?
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::setModifiedState(bool isUnsavedChanges)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

  [pool drain];
  return GHOST_Window::setModifiedState(isUnsavedChanges);
}

GHOST_TSuccess GHOST_WindowIOS::setOrder(GHOST_TWindowOrder /*order*/)
{
  /* TODO: Support or deprecate for iOS */
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

  GHOST_ASSERT(getValid(), "GHOST_WindowIOS::setOrder(): window invalid");

  [pool drain];
  return GHOST_kSuccess;
}

#pragma mark Drawing context

GHOST_Context *GHOST_WindowIOS::newDrawingContext(GHOST_TDrawingContextType type)
{

  if (type == GHOST_kDrawingContextTypeMetal) {

    GHOST_Context *context = new GHOST_ContextIOS(want_context_params_, uiview_, metal_view_);

    if (context->initializeDrawingContext())
      return context;
    else
      delete context;
  }

  return NULL;
}

#pragma mark invalidate

GHOST_TSuccess GHOST_WindowIOS::invalidate()
{
  GHOST_ASSERT(getValid(), "GHOST_WindowIOS::invalidate(): window invalid");
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  [pool drain];
  return GHOST_kSuccess;
}

#pragma mark Progress bar

GHOST_TSuccess GHOST_WindowIOS::setProgressBar(float /*progress*/)
{
  return GHOST_kSuccess;
}

static void postNotification() {}

GHOST_TSuccess GHOST_WindowIOS::endProgressBar()
{
  return GHOST_kSuccess;
}

#pragma mark Cursor handling

void GHOST_WindowIOS::loadCursor(bool /*visible*/, GHOST_TStandardCursor /*shape*/) const {}

bool GHOST_WindowIOS::isDialog() const
{
  return is_dialog_;
}

GHOST_TSuccess GHOST_WindowIOS::setWindowCursorVisibility(bool /*visible*/)
{
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::setWindowCursorGrab(GHOST_TGrabCursorMode /*mode*/)
{
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::setWindowCursorShape(GHOST_TStandardCursor /*shape*/)
{
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_WindowIOS::hasCursorShape(GHOST_TStandardCursor /*shape*/)
{
  return GHOST_kSuccess;
}

/** Reverse the bits in a uint16_t */
static uint16_t uns16ReverseBits(uint16_t shrt)
{
  shrt = ((shrt >> 1) & 0x5555) | ((shrt << 1) & 0xAAAA);
  shrt = ((shrt >> 2) & 0x3333) | ((shrt << 2) & 0xCCCC);
  shrt = ((shrt >> 4) & 0x0F0F) | ((shrt << 4) & 0xF0F0);
  shrt = ((shrt >> 8) & 0x00FF) | ((shrt << 8) & 0xFF00);
  return shrt;
}

GHOST_TSuccess GHOST_WindowIOS::setWindowCustomCursorShape(const uint8_t * /*bitmap*/,
                                                           const uint8_t * /*mask*/,
                                                           const int /*size*/[2],
                                                           const int /*hot_spot*/[2],
                                                           bool /*canInvertColor*/)
{
  /* Passthrough for iOS. */
  return GHOST_kSuccess;
}

uint16_t GHOST_WindowIOS::getDPIHint()
{
  return 288;
}

GHOST_TSuccess GHOST_WindowIOS::popupOnscreenKeyboard(
    const GHOST_KeyboardProperties &keyboard_properties)
{
  GHOSTUIWindow *ghost_rootWindow = (GHOSTUIWindow *)rootWindow;
  return [ghost_rootWindow popupOnscreenKeyboard:keyboard_properties];
}

GHOST_TSuccess GHOST_WindowIOS::hideOnscreenKeyboard()
{
  GHOSTUIWindow *ghost_rootWindow = (GHOSTUIWindow *)rootWindow;
  return [ghost_rootWindow hideOnscreenKeyboard];
}

const char *GHOST_WindowIOS::getLastKeyboardString()
{
  GHOSTUIWindow *ghost_rootWindow = (GHOSTUIWindow *)rootWindow;
  return [ghost_rootWindow getLastKeyboardString];
}

UITextField *GHOST_WindowIOS::getUITextField()
{
  GHOSTUIWindow *ghost_rootWindow = (GHOSTUIWindow *)rootWindow;
  return [ghost_rootWindow getUITextField];
}

const GHOST_TabletData GHOST_WindowIOS::getTabletData()
{
  GHOSTUIWindow *ghost_rootWindow = (GHOSTUIWindow *)rootWindow;
  return [ghost_rootWindow getTabletData];
}

/* This is the size of the window pre-scaled */
CGSize GHOST_WindowIOS::getLogicalWindowSize()
{
  return metal_view_.frame.size;
}

/* This is the size of the window post-scaled */
CGSize GHOST_WindowIOS::getNativeWindowSize()
{
  return metal_view_.drawableSize;
}

float GHOST_WindowIOS::getWindowScaleFactor()
{
  return [[UIScreen mainScreen] scale];
}

/* -=S=- (editors, 12-09): window pixels per point, as #scalePointToWindow turns a touch's points
 * into Blender's pixels (#getNativePixelSize is 1 on iOS: only Cocoa sets it). */
extern "C" float GHOST_iosPixelsPerPoint(void *ghost_window)
{
  GHOST_WindowIOS *window = static_cast<GHOST_WindowIOS *>(
      static_cast<GHOST_IWindow *>(ghost_window));
  return window ? float([window->getView() contentScaleFactor]) : 1.0f;
}

/* Indicate that we want this window to be the next active one. */
void GHOST_WindowIOS::requestToActivateWindow()
{
  /* Check we're not already active. */
  if (system_ios_->current_active_window_ != this) {
    /* Replace any outstanding requests. */
    if (system_ios_->next_active_window_) {
      system_ios_->next_active_window_->requestToDeactivateWindow();
    }
    request_to_make_active_ = true;
    system_ios_->next_active_window_ = this;
  }
}

void GHOST_WindowIOS::requestToDeactivateWindow()
{
  if (system_ios_->next_active_window_ == this) {
    IOS_WINDOW_LOG(@"requestToDeactivateWindow(): Has something gone wrong? %p", this);
    system_ios_->next_active_window_ = nullptr;
  }
  request_to_make_active_ = false;
}

bool GHOST_WindowIOS::makeKeyWindow()
{
  if (!getValid()) {
    IOS_WINDOW_LOG(@"Failed to activate (invalid) con(%p) (win=%p)", getContext(), this);
    return false;
  }

  GHOST_ContextIOS *context = reinterpret_cast<GHOST_ContextIOS *>(getContext());
  GHOST_ASSERT(rootWindow != nil, "GHOST_WindowIOS::makeKeyWindow() root window required");
  GHOST_ASSERT(context != nullptr, "GHOST_WindowIOS::makeKeyWindow() context required");
  GHOST_ASSERT(request_to_make_active_,
               "GHOST_WindowIOS::makeKeyWindow() must request activation first");

  /* Make window primary visible window. */
  [rootWindow makeKeyAndVisible];
  /* Enable the drawInMTKView() calls for this window. */
  metal_view_.paused = NO;
  GHOST_iosLoopViewPauseSet(metal_view_, false);

  IOS_WINDOW_LOG(@"Key Window: (ui_View)%p (mtkView)%p con(%p) (win=%p)",
                 uiview_,
                 metal_view_,
                 getContext(),
                 this);

  system_ios_->current_active_window_ = this;
  is_active_window_ = true;
  request_to_make_active_ = false;
  return true;
}

void GHOST_WindowIOS::resignKeyWindow()
{
  GHOST_ASSERT(system_ios_->current_active_window_ == this,
               "GHOST_WindowIOS::resignKeyWindow(): Can only resign current active window");
  GHOST_ASSERT(is_active_window_,
               "GHOST_WindowIOS::resignKeyWindow(): Can't resign non active window");
  GHOST_ASSERT(!request_to_make_active_,
               "GHOST_WindowIOS::resignKeyWindow(): activation request outstanding");

  /* Disable the drawInMTKView() calls for this window. */
  metal_view_.paused = YES;
  GHOST_iosLoopViewPauseSet(metal_view_, true);
  /* Wait until any outstanding presents in flight are done. */
  while (uiview_controller_.beingPresented) {
  }
  IOS_WINDOW_LOG(@"Resigning Key Window: (ui_View)%p (mtkView)%p con(%p) (win=%p)",
                 uiview_,
                 metal_view_,
                 getContext(),
                 this);
  is_active_window_ = false;
  system_ios_->current_active_window_ = nullptr;
}

CGPoint GHOST_WindowIOS::scalePointToWindow(CGPoint &point)
{
  CGPoint scaled_point;
  scaled_point.x = point.x * getWindowScaleFactor();
  scaled_point.y = point.y * getWindowScaleFactor();
  return scaled_point;
}

#ifdef WITH_INPUT_IME
void GHOST_WindowIOS::beginIME(
    int32_t /*x*/, int32_t /*y*/, int32_t /*w*/, int32_t /*h*/, bool /*completed*/)
{
  /* Passthrough for iOS. */
}

void GHOST_WindowIOS::endIME()
{
  /* Passthrough for iOS. */
}
#endif /* WITH_INPUT_IME */

/* -------------------------------------------------------------------- */
/** \name Touch navigation self-test (development: `Documents/touch_nav_check_request`)
 *
 * Hand test 3: a one-finger drag stopped orbiting for good. The decision is
 * #GHOSTUIWindow::nav_multi_touch (a one-finger drag orbits only while it is false). Real stuck
 * touches can't be made on purpose, so stand-in touches (a UITouch whose phase, window and time
 * are set) go through the main window's own touch methods, as UIKit's would:
 * - a finger on another window (SHARiT's native views) that never ends, then a one-finger drag;
 * - a touch of this view UIKit never finished (stationary, 10 s old), then a one-finger drag;
 * - a pinch (two fingers, lifted), then a one-finger drag: 20 times.
 * After each, a one-finger drag must orbit (no multi-touch, one finger counted).
 * \{ */

@interface GHOSTStandInTouch : UITouch
@property(nonatomic) UITouchPhase standInPhase;
@property(nonatomic, assign) UIWindow *standInWindow;
@property(nonatomic) NSTimeInterval standInTime;
@end

@implementation GHOSTStandInTouch
- (UITouchPhase)phase
{
  return _standInPhase;
}
- (UITouchType)type
{
  return UITouchTypeDirect;
}
- (UIWindow *)window
{
  return _standInWindow;
}
- (NSTimeInterval)timestamp
{
  return _standInTime;
}
- (UIView *)view
{
  return nil;
}
@end

/** A stand-in event: the touches UIKit tracks now. */
@interface GHOSTStandInEvent : UIEvent
@property(nonatomic, retain) NSSet<UITouch *> *standInTouches;
@end

@implementation GHOSTStandInEvent
- (NSSet<UITouch *> *)allTouches
{
  return _standInTouches;
}
- (void)dealloc
{
  [_standInTouches release];
  [super dealloc];
}
@end

static GHOSTStandInEvent *stand_in_event(NSSet<UITouch *> *touches)
{
  GHOSTStandInEvent *e = [[[GHOSTStandInEvent alloc] init] autorelease];
  e.standInTouches = touches;
  return e;
}

/** A stand-in one-finger pan recognizer: its state, location and translation are set. */
@interface GHOSTStandInPan : GHOSTUIPanGestureRecognizer
@property(nonatomic) UIGestureRecognizerState standInState;
@property(nonatomic) CGPoint standInLocation;
@property(nonatomic) CGPoint standInTranslation;
@end

@implementation GHOSTStandInPan
- (UIGestureRecognizerState)state
{
  return _standInState;
}
- (CGPoint)locationInView:(UIView *)view
{
  return _standInLocation;
}
- (CGPoint)translationInView:(UIView *)view
{
  return _standInTranslation;
}
- (NSUInteger)numberOfTouches
{
  return 1;
}
@end

static GHOSTStandInTouch *stand_in(UIWindow *window, UITouchPhase phase, NSTimeInterval age)
{
  GHOSTStandInTouch *t = [[[GHOSTStandInTouch alloc] init] autorelease];
  t.standInWindow = window;
  t.standInPhase = phase;
  t.standInTime = [NSProcessInfo processInfo].systemUptime - age;
  return t;
}

extern "C" bool GHOST_iosTouchNavCheck(const char *out_path)
{
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (system == nullptr || system->getWindowManager()->getWindows().empty()) {
    return false;
  }
  GHOST_WindowIOS *main = static_cast<GHOST_WindowIOS *>(
      system->getWindowManager()->getWindows().front());
  GHOSTUIWindow *win = (GHOSTUIWindow *)main->rootWindow;
  FILE *out = fopen(out_path, "w");
  if (out == nullptr) {
    return false;
  }
  int fails = 0;
  auto ck = [&](const bool ok, const char *what) {
    fprintf(out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what);
    fails += ok ? 0 : 1;
  };
  auto orbits = [&]() { return ![win navMultiTouch] && [win ownFingerCount] == 1; };
  UIWindow *other = [[[UIWindow alloc] initWithFrame:CGRectZero] autorelease];
  @autoreleasepool {
    fprintf(out, "[touch-nav] one-finger orbit after stuck and multi-finger touches\n");
    /* 1. A finger on another window (a native control), never ended. */
    GHOSTStandInTouch *native = stand_in(other, UITouchPhaseStationary, 0.0);
    [win touchesBegan:[NSSet setWithObject:native] withEvent:nil];
    GHOSTStandInTouch *a = stand_in(win, UITouchPhaseBegan, 0.0);
    [win touchesBegan:[NSSet setWithObject:a] withEvent:nil];
    ck(orbits(), "a finger on a native control left down: a one-finger drag on the view orbits");
    a.standInPhase = UITouchPhaseEnded;
    [win touchesEnded:[NSSet setWithObject:a] withEvent:nil];
    ck([win ownFingerCount] == 0 && ![win navMultiTouch], "lifted: no finger left, no state kept");

    /* 2. A touch of this view whose end never came (UIKit no longer tracks it). */
    GHOSTStandInTouch *stuck = stand_in(win, UITouchPhaseBegan, 0.0);
    [win touchesBegan:[NSSet setWithObject:stuck] withEvent:stand_in_event([NSSet setWithObject:stuck])];
    stuck.standInPhase = UITouchPhaseStationary;
    GHOSTStandInTouch *b = stand_in(win, UITouchPhaseBegan, 0.0);
    [win touchesBegan:[NSSet setWithObject:b] withEvent:stand_in_event([NSSet setWithObject:b])];
    ck(orbits(), "a touch whose end never came: dropped, a one-finger drag orbits");
    b.standInPhase = UITouchPhaseEnded;
    [win touchesEnded:[NSSet setWithObject:b] withEvent:nil];

    /* 2b. A finger resting still on the view for 5 s, then a second one: two fingers (pan,
     * pinch), the resting one is not dropped. */
    GHOSTStandInTouch *rest = stand_in(win, UITouchPhaseBegan, 0.0);
    [win touchesBegan:[NSSet setWithObject:rest] withEvent:stand_in_event([NSSet setWithObject:rest])];
    rest.standInPhase = UITouchPhaseStationary;
    rest.standInTime = [NSProcessInfo processInfo].systemUptime - 5.0;
    GHOSTStandInTouch *second = stand_in(win, UITouchPhaseBegan, 0.0);
    [win touchesBegan:[NSSet setWithObject:second]
            withEvent:stand_in_event([NSSet setWithObjects:rest, second, nil])];
    ck([win navMultiTouch] && [win ownFingerCount] == 2,
       "a finger resting 5 s, then a second: counted as two (pan or pinch, no orbit)");
    rest.standInPhase = second.standInPhase = UITouchPhaseEnded;
    [win touchesEnded:[NSSet setWithObjects:rest, second, nil] withEvent:nil];
    ck([win ownFingerCount] == 0 && ![win navMultiTouch], "both lifted: no state kept");

    /* 3. Pinch, then a one-finger drag: 20 times. */
    int good = 0;
    for (int i = 0; i < 20; i++) {
      GHOSTStandInTouch *f1 = stand_in(win, UITouchPhaseBegan, 0.0);
      GHOSTStandInTouch *f2 = stand_in(win, UITouchPhaseBegan, 0.0);
      [win touchesBegan:[NSSet setWithObject:f1] withEvent:nil];
      [win touchesBegan:[NSSet setWithObject:f2] withEvent:nil];
      const bool multi = [win navMultiTouch];
      f1.standInPhase = f2.standInPhase = UITouchPhaseEnded;
      [win touchesEnded:[NSSet setWithObjects:f1, f2, nil] withEvent:nil];
      GHOSTStandInTouch *one = stand_in(win, UITouchPhaseBegan, 0.0);
      [win touchesBegan:[NSSet setWithObject:one] withEvent:nil];
      good += (multi && orbits()) ? 1 : 0;
      one.standInPhase = UITouchPhaseEnded;
      [win touchesEnded:[NSSet setWithObject:one] withEvent:nil];
    }
    char line[96];
    snprintf(line, sizeof(line), "pinch, then a one-finger drag: it orbits %d of 20 times", good);
    ck(good == 20, line);
    /* 4. UIKit reuses UITouch objects: the next finger comes in the last one's object. Its
     * quick drag must not be taken for a held one (a held drag picks an editor up and never
     * orbits): rotate, pan with two fingers, rotate again was broken this way. */
    {
      UIPanGestureRecognizer *asker = [[[UIPanGestureRecognizer alloc] init] autorelease];
      GHOSTStandInTouch *reused = stand_in(win, UITouchPhaseBegan, 5.0);
      [win gestureRecognizer:asker shouldReceiveTouch:reused];
      reused.standInPhase = UITouchPhaseEnded;
      [win touchesEnded:[NSSet setWithObject:reused] withEvent:nil];
      /* The same object, a new finger now. */
      reused.standInPhase = UITouchPhaseBegan;
      reused.standInTime = [NSProcessInfo processInfo].systemUptime;
      [win gestureRecognizer:asker shouldReceiveTouch:reused];
      [win touchesBegan:[NSSet setWithObject:reused]
              withEvent:stand_in_event([NSSet setWithObject:reused])];
      GHOSTStandInPan *pan = [[[GHOSTStandInPan alloc] initWithTarget:nil action:nil] autorelease];
      const CGRect bounds = main->getView().bounds;
      pan.standInTranslation = CGPointMake(12.0, 0.0);
      pan.standInLocation = CGPointMake(CGRectGetMidX(bounds) + 12.0, CGRectGetMidY(bounds));
      pan.standInState = UIGestureRecognizerStateBegan;
      [win handlePan:pan];
      const bool held = [win panHeld];
      const int flags = [win panRegionFlags];
      char line[160];
      snprintf(line, sizeof(line),
               "a new finger in a reused touch object: a quick drag isn't 'held' (held %d) and "
               "navigates (region flags %d)",
               int(held), flags);
      ck(!held && (flags & GHOST_kTouchRegionNavigate3D), line);
      pan.standInState = UIGestureRecognizerStateEnded;
      [win handlePan:pan];
      reused.standInPhase = UITouchPhaseEnded;
      [win touchesEnded:[NSSet setWithObject:reused] withEvent:nil];

      /* 5. One-finger drag, two-finger pan (lift both), one-finger drag in the reused object:
       * 20 times. Each one-finger drag must navigate, never be "held" (a select box). */
      int good5 = 0;
      for (int i = 0; i < 20; i++) {
        GHOSTStandInTouch *p1 = stand_in(win, UITouchPhaseBegan, 0.0);
        GHOSTStandInTouch *p2 = stand_in(win, UITouchPhaseBegan, 0.0);
        [win gestureRecognizer:asker shouldReceiveTouch:p1];
        [win gestureRecognizer:asker shouldReceiveTouch:p2];
        [win touchesBegan:[NSSet setWithObject:p1] withEvent:stand_in_event([NSSet setWithObject:p1])];
        [win touchesBegan:[NSSet setWithObject:p2]
                withEvent:stand_in_event([NSSet setWithObjects:p1, p2, nil])];
        GHOSTStandInPan *pan2 = [[[GHOSTStandInPan alloc] initWithTarget:nil action:nil] autorelease];
        pan2.standInLocation = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
        pan2.standInState = UIGestureRecognizerStateBegan;
        [win handlePan2f:pan2];
        pan2.standInTranslation = CGPointMake(20.0, 10.0);
        pan2.standInState = UIGestureRecognizerStateChanged;
        [win handlePan2f:pan2];
        pan2.standInState = UIGestureRecognizerStateEnded;
        [win handlePan2f:pan2];
        p1.standInPhase = p2.standInPhase = UITouchPhaseEnded;
        [win touchesEnded:[NSSet setWithObjects:p1, p2, nil] withEvent:nil];
        /* Half a second later, a new finger in the reused object (and in p2's: the last one). */
        GHOSTStandInTouch *next = (i % 2) ? p2 : reused;
        next.standInPhase = UITouchPhaseBegan;
        next.standInTime = [NSProcessInfo processInfo].systemUptime;
        [win gestureRecognizer:asker shouldReceiveTouch:next];
        [win touchesBegan:[NSSet setWithObject:next]
                withEvent:stand_in_event([NSSet setWithObject:next])];
        GHOSTStandInPan *one = [[[GHOSTStandInPan alloc] initWithTarget:nil action:nil] autorelease];
        one.standInTranslation = CGPointMake(12.0, 0.0);
        one.standInLocation = CGPointMake(CGRectGetMidX(bounds) + 12.0, CGRectGetMidY(bounds));
        one.standInState = UIGestureRecognizerStateBegan;
        [win handlePan:one];
        good5 += (![win panHeld] && ([win panRegionFlags] & GHOST_kTouchRegionNavigate3D)) ? 1 : 0;
        one.standInState = UIGestureRecognizerStateEnded;
        [win handlePan:one];
        next.standInPhase = UITouchPhaseEnded;
        [win touchesEnded:[NSSet setWithObject:next] withEvent:nil];
      }
      snprintf(line, sizeof(line),
               "one-finger drag, two-finger pan, one-finger drag (reused touch objects): "
               "navigates %d of 20 times",
               good5);
      ck(good5 == 20, line);

      /* 6. A finger genuinely held still 0.8 s, then dragged: in Classic Touch (no editor
       * pick-up) it still orbits, never "held" (a dead drag or a select box). */
      GHOSTStandInTouch *still = stand_in(win, UITouchPhaseBegan, 0.8);
      [win gestureRecognizer:asker shouldReceiveTouch:still];
      [win touchesBegan:[NSSet setWithObject:still]
              withEvent:stand_in_event([NSSet setWithObject:still])];
      GHOSTStandInPan *after_hold =
          [[[GHOSTStandInPan alloc] initWithTarget:nil action:nil] autorelease];
      after_hold.standInTranslation = CGPointMake(12.0, 0.0);
      after_hold.standInLocation = CGPointMake(CGRectGetMidX(bounds) + 12.0, CGRectGetMidY(bounds));
      after_hold.standInState = UIGestureRecognizerStateBegan;
      [win handlePan:after_hold];
      const int flags6 = [win panRegionFlags];
      snprintf(line, sizeof(line),
               "a finger held still 0.8 s, then dragged (%s): region flags %d",
               ghost_ios_editor_pick_up ? "Classic Desktop" : "Classic Touch",
               flags6);
      /* Classic Touch: navigates (a drag is never "held"; the hold is the long press's). */
      ck(ghost_ios_editor_pick_up || (flags6 & GHOST_kTouchRegionNavigate3D), line);
      after_hold.standInState = UIGestureRecognizerStateEnded;
      [win handlePan:after_hold];
      still.standInPhase = UITouchPhaseEnded;
      [win touchesEnded:[NSSet setWithObject:still] withEvent:nil];
    }
    /* The stand-in on the other window: lifted too (it was never this view's). */
    native.standInPhase = UITouchPhaseEnded;
  }
  ck([win ownFingerCount] == 0 && ![win navMultiTouch], "ends with no finger and no state kept");
  fprintf(out, "[touch-nav] %s\n[touch-nav] done\n", fails ? "FAIL" : "PASS");
  fclose(out);
  return fails == 0;
}

/** \} */

#ifdef WITH_APPLE_CROSSPLATFORM
/* -------------------------------------------------------------------- */
/** \name SHARiT: a native canvas hands a gesture to Blender
 *
 * The viewport session's native editors in Touch (`editors/sharit/sharit_editor_canvas.mm`) draw a
 * region themselves and take its touches; a one-finger or Pencil gesture that belongs to one of
 * Blender's own tools (a UV select or move, a UV sculpt stroke, a node link drag) is handed here
 * whole, as the same cursor and left-button events the window's own touches make. The redesign's
 * one-time OK for this block (2026-11-23).
 * \{ */

/**
 * \a phase: 0 the gesture begins (cursor to the point, then the press of a drag), 1 it moves,
 * 2 it ends (the release), 3 it is cancelled (the release all the same, so no operator is left
 * waiting for it), 4 a tap (cursor, press and release at once), 5 a two-finger tap, 6 a
 * three-finger tap (both as the window's own, by the input table).
 * \a x_px, \a y_px: the view's pixels, top-left origin (the window's own touch coordinates).
 * \a pencil: the Apple Pencil, with its \a pressure (0..1) and tilt (-1..1); else a finger.
 * Main thread only, never inside Blender's drawing. False: nothing was sent. Reached through
 * `GHOST_iosForwardPointer` (GHOST_SharitFrameIOS.mm), registered when the window is set up.
 */
static bool ghost_ios_forward_pointer(const int phase,
                                      const double x_px,
                                      const double y_px,
                                      const bool pencil,
                                      const float pressure,
                                      const float tilt_x,
                                      const float tilt_y)
{
  if (![NSThread isMainThread] || phase < 0 || phase > 7) {
    return false;
  }
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (system == nullptr || system->getWindowManager()->getWindows().empty()) {
    return false;
  }
  GHOST_WindowIOS *main = static_cast<GHOST_WindowIOS *>(
      system->getWindowManager()->getWindows().front());
  GHOSTUIWindow *win = (GHOSTUIWindow *)main->rootWindow;
  if (win == nil) {
    return false;
  }
  /* The Pencil as its own touches report it; a finger without tablet data. */
  GHOST_TabletData tablet = GHOST_TABLET_DATA_NONE;
  if (pencil) {
    tablet.Active = GHOST_kTabletModeStylus;
    tablet.Pressure = pressure;
    tablet.Xtilt = tilt_x;
    tablet.Ytilt = tilt_y;
  }
  CGPoint point = CGPointMake(x_px, y_px);
  if (phase == 5) {
    [win sendTwoFingerTapAt:point];
    return true;
  }
  if (phase == 6) {
    [win sendThreeFingerTapAt:point];
    return true;
  }
  if (phase == 7) {
    /* A canvas's double tap on empty content: the window's own (`handleTap`'s second tap), the
     * cursor there and TOUCH_DOUBLE_TAP, which the editor's keymap answers with its View All. */
    UserInputEvent tap(&point, nullptr, nullptr, pencil);
    tap.touch_flags = pencil ? 0 : GHOST_kIOSTouchFinger;
    tap.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    tap.add_event(UserInputEvent::EventTypes::DOUBLE_TAP);
    [win generateUserInputEvents:tap tablet:tablet];
    return true;
  }
  /* The flags as the window's own finger path sets them: the cursor's move to a new touch is a
   * contact, the press of a drag a drag; the Pencil has none. */
  const uint8_t finger = pencil ? 0 : GHOST_kIOSTouchFinger;
  if (phase == 0 || phase == 4) {
    UserInputEvent contact(&point, nullptr, nullptr, pencil);
    contact.touch_flags = finger | (pencil ? 0 : GHOST_kIOSTouchContact);
    contact.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
    [win generateUserInputEvents:contact tablet:tablet];
    UserInputEvent press(&point, nullptr, nullptr, pencil);
    press.touch_flags = finger | ((phase == 0 && !pencil) ? GHOST_kIOSTouchDrag : 0);
    press.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_DOWN);
    if (phase == 4) {
      press.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
    }
    [win generateUserInputEvents:press tablet:tablet];
    return true;
  }
  UserInputEvent info(&point, nullptr, nullptr, pencil);
  info.touch_flags = finger;
  info.add_event(UserInputEvent::EventTypes::CURSOR_MOVE);
  if (phase >= 2) {
    info.add_event(UserInputEvent::EventTypes::LEFT_BUTTON_UP);
  }
  [win generateUserInputEvents:info tablet:tablet];
  return true;
}

/** \} */
#endif /* WITH_APPLE_CROSSPLATFORM */

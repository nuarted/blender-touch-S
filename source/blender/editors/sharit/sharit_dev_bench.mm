/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Development: the test bench's two eyes and one finger (`SHARiT_TOUCH_PLAN.md`, R5 and R6).
 *
 * Real touches. `Documents/sharit_touch_request` holds a touch script: an optional first line
 * `id <token>`, then one line per sample, `<ms> <finger> <b|m|e|c> <x> <y>` (milliseconds from the
 * script's start; any small finger number; begin, move, end or cancel; a point in screen points).
 * A sixth field, a pressure from 0 to 1, makes the touch the Apple Pencil's (given on its begin
 * sample; later samples may change it): the Pencil sculpts and paints, fingers navigate.
 * Each sample becomes a `UITouch` handed to `-[UIApplication sendEvent:]`, the door every
 * finger's touch comes in by: UIKit hit-tests it, gesture recognizers see it, and the view's
 * `touchesBegan:` runs, for Blender's window and the native views alike. Nothing is called
 * directly. Samples with the same time go out as one event (two fingers). The answer,
 * `Documents/run/sharit_touch.txt`: `done <token> ...` or `error <token> <what>`.
 *
 * The view list. `Documents/sharit_views_request` (its text is a token) writes every shown view
 * of every window to `Documents/run/sharit_views.json`: class, frame and visible part in screen
 * points, accessibility label and identifier, text, control state, and whether a touch at the
 * middle of its visible part would reach it. A test finds a control by what it says and taps it
 * where it is, as a person does.
 *
 * Blender's own interface. `Documents/sharit_blender_ui_request` (a token, then optionally
 * " expand") writes every button of Blender's own blocks to `Documents/run/sharit_blender_ui.json`:
 * its panel, the property it edits, its operator, whether Blender greys or locks it, its frame.
 * A test compares the native interface with it ("the settings Blender's own panel shows").
 *
 * `UITouch` has no public way to be made, so this uses UIKit's private setters, as the testing
 * libraries (KIF, EarlGrey) do. SHARiT is side-loaded (decision 23); nothing here runs unless a
 * request file is dropped.
 */

#import <MetalKit/MetalKit.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "SKControl.h"
#import "SKGlass.h"
#import "SKOverlayList.h"
#import "SKPullDown.h"
#import "SKTheme.h"

#include <dlfcn.h>
#include <mach/mach_time.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <dirent.h>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"

#include "DNA_modifier_types.h"
#include "DNA_object_types.h"
#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_path.hh"

#include "ED_screen.hh"
#include "ED_sharit_dev_bench.hh"
#include "ED_sharit_frame.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "sharit_internal.hh"

/* The pie system's own doors (`GHOST_NativeUIIOS.mm`): the Pencil's squeeze and double tap as
 * the window's Pencil delegate hands them over, iPadOS's Pencil setting made up, and a made-up
 * game controller. */
extern "C" bool GHOST_iosPencilBarrelSqueeze(CGPoint point, bool has_point, int phase);
/* F7 step 4: the main loop stopped on purpose while idle, and its wake. */
extern "C" bool GHOST_iosLoopAsleep();
extern "C" void GHOST_iosPerfWake();
extern "C" bool GHOST_iosPencilBarrelDoubleTap();
extern "C" void GHOST_iosPencilSettingBench(int ignore);
extern "C" void GHOST_iosBenchGamepadSet(int on, uint32_t buttons, const float axes[6]);
extern "C" void GHOST_iosBenchGamepadPower(int power_info);
extern "C" void GHOST_iosBenchGamepadBattery(float level, int state);
extern "C" bool GHOST_iosBenchKey(
    long usage, const char *characters, const char *ignoring, long flags, bool down);
/* The sculpt rail's Objects panel (`sharit_sculpt_objects.mm`): a held row shown and let go. */
std::string sculpt_objects_dev_drop(const std::string &name, double x, double y, bool drop);

/* -------------------------------------------------------------------- */
/** \name UIKit's private touch setters
 * \{ */

@interface UITouch (SharitDevBench)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)count;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)setPhase:(UITouchPhase)phase;
- (void)setIsTap:(BOOL)is_tap;
- (void)setGestureView:(UIView *)view;
- (void)_setLocationInWindow:(CGPoint)location resetPrevious:(BOOL)reset;
- (void)_setIsFirstTouchForView:(BOOL)first;
- (void)_setIsTapToClick:(BOOL)tap_to_click;
- (void)_setHidEvent:(void *)event;
- (void)_setType:(UITouchType)type;
- (void)_setPressure:(CGFloat)pressure resetPrevious:(BOOL)reset;
- (void)_setMaximumPossiblePressure:(CGFloat)pressure;
- (void)_setAltitudeAngle:(CGFloat)angle;
@end

@interface UIEvent (SharitDevBench)
- (void)_addTouch:(UITouch *)touch forDelayedDelivery:(BOOL)delayed;
- (void)_clearTouches;
- (void)_setHIDEvent:(void *)event;
@end

@interface UIApplication (SharitDevBench)
- (UIEvent *)_touchesEvent;
@end

/** \} */

namespace blender::ed::sharit {

/* -------------------------------------------------------------------- */
/** \name The HID event under a touch event (IOKit, found at run time: iOS has no headers for it)
 * \{ */

using HidEvent = void *;
using HidCreateHand = HidEvent (*)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                   uint32_t, uint32_t, double, double, double, double, double,
                                   Boolean, Boolean, uint32_t);
using HidCreateFinger = HidEvent (*)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                     double, double, double, double, double, Boolean, Boolean,
                                     uint32_t);
using HidAppend = void (*)(HidEvent, HidEvent, uint32_t);
using HidSetInt = void (*)(HidEvent, uint32_t, int);

static HidCreateHand hid_create_hand = nullptr;
static HidCreateFinger hid_create_finger = nullptr;
static HidAppend hid_append = nullptr;
static HidSetInt hid_set_int = nullptr;

static bool hid_load()
{
  static bool tried = false;
  if (!tried) {
    tried = true;
    hid_create_hand = HidCreateHand(dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerEvent"));
    hid_create_finger = HidCreateFinger(
        dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerFingerEvent"));
    hid_append = HidAppend(dlsym(RTLD_DEFAULT, "IOHIDEventAppendEvent"));
    hid_set_int = HidSetInt(dlsym(RTLD_DEFAULT, "IOHIDEventSetIntegerValue"));
  }
  return hid_create_hand && hid_create_finger && hid_append && hid_set_int;
}

/* IOHIDEventTypes.h: the digitizer's transducer types, event mask bits, and the "display
 * integrated" field (digitizer event type 11, field 25). */
enum {
  HID_TRANSDUCER_HAND = 3,
  HID_MASK_RANGE = 1 << 0,
  HID_MASK_TOUCH = 1 << 1,
  HID_MASK_POSITION = 1 << 2,
  HID_FIELD_DISPLAY_INTEGRATED = (11 << 16) + 25,
};

/** One hand event with a finger event per touch (to be released by the caller). */
static HidEvent hid_event_for(NSArray<UITouch *> *touches)
{
  const uint64_t stamp = mach_absolute_time();
  HidEvent hand = hid_create_hand(kCFAllocatorDefault, stamp, HID_TRANSDUCER_HAND, 0, 0,
                                  HID_MASK_TOUCH, 0, 0, 0, 0, 0, 0, false, true, 0);
  hid_set_int(hand, HID_FIELD_DISPLAY_INTEGRATED, 1);
  uint32_t index = 0;
  for (UITouch *touch in touches) {
    index++;
    const bool moved = touch.phase == UITouchPhaseMoved || touch.phase == UITouchPhaseStationary;
    const bool down = !(touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled);
    const CGPoint at = [touch locationInView:touch.window];
    HidEvent finger = hid_create_finger(kCFAllocatorDefault, stamp, index, 2,
                                        moved ? HID_MASK_POSITION :
                                                (HID_MASK_RANGE | HID_MASK_TOUCH),
                                        at.x, at.y, 0, 0, 0, down, down, 0);
    hid_set_int(finger, HID_FIELD_DISPLAY_INTEGRATED, 1);
    hid_append(hand, finger, 0);
    CFRelease(finger);
  }
  return hand;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Windows and answers
 * \{ */

/** Every shown window, the topmost first (as UIKit looks for a touch's window). */
static NSArray<UIWindow *> *shown_windows()
{
  NSMutableArray<UIWindow *> *out = [NSMutableArray array];
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *w in ((UIWindowScene *)scene).windows) {
      if (!w.hidden && w.alpha > 0.01) {
        [out addObject:w];
      }
    }
  }
  /* A stable sort: among windows of one level the later one is above. */
  NSArray<UIWindow *> *order = [out copy];
  [out sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
    if (a.windowLevel != b.windowLevel) {
      return a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedDescending;
    }
    const NSUInteger ia = [order indexOfObjectIdenticalTo:a];
    const NSUInteger ib = [order indexOfObjectIdenticalTo:b];
    return ia > ib ? NSOrderedAscending : (ia < ib ? NSOrderedDescending : NSOrderedSame);
  }];
  return out;
}

/** The view a touch at `screen_point` reaches, and its window. */
static UIView *view_at(const CGPoint screen_point, UIWindow **r_window)
{
  for (UIWindow *w in shown_windows()) {
    if (!w.userInteractionEnabled) {
      continue;
    }
    const CGPoint local = [w convertPoint:screen_point fromWindow:nil];
    if (UIView *hit = [w hitTest:local withEvent:nil]) {
      if (r_window) {
        *r_window = w;
      }
      return hit;
    }
  }
  return nil;
}

static NSString *documents()
{
  return [NSString stringWithUTF8String:documents_dir().c_str()];
}

static void write_answer(NSString *name, NSString *text)
{
  NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [text writeToFile:[dir stringByAppendingPathComponent:name]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Touch scripts
 * \{ */

struct Sample {
  int ms;
  int finger;
  char phase; /* 'b', 'm', 'e', 'c' */
  CGPoint at;
  /** 0 to 1 for the Apple Pencil; negative: a finger (or, after the begin sample, unchanged). */
  double pressure = -1.0;
};

/** The Pencil's full force, as iPads report it. */
static const CGFloat PENCIL_MAX_FORCE = 4.1667;

struct TouchPlay {
  std::vector<Sample> samples;
  size_t next = 0;
  std::string token;
  double started = 0.0;
  int events = 0;
  std::string first_hit;
  /** A finger's touch was taken over by UIKit's drag (the lift): the script ends there. */
  bool lifted = false;
};

static TouchPlay g_play;
static bool g_playing = false;
static NSMutableDictionary<NSNumber *, UITouch *> *g_fingers = nil;
/* For tap counts (a double tap is two taps close in time and place). */
static double g_last_end_time = 0.0;
static CGPoint g_last_end_at = {0, 0};
static NSUInteger g_last_tap_count = 0;

static void play_finish(const std::string &error)
{
  g_playing = false;
  /* A script that stopped half way leaves no finger down. */
  if (g_fingers.count > 0) {
    UIEvent *event = [UIApplication.sharedApplication _touchesEvent];
    [event _clearTouches];
    NSArray<UITouch *> *touches = g_fingers.allValues;
    for (UITouch *touch in touches) {
      [touch setPhase:UITouchPhaseCancelled];
      [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    }
    HidEvent hid = hid_event_for(touches);
    [event _setHIDEvent:hid];
    for (UITouch *touch in touches) {
      [touch _setHidEvent:hid];
      [event _addTouch:touch forDelayedDelivery:NO];
    }
    [UIApplication.sharedApplication sendEvent:event];
    CFRelease(hid);
    [g_fingers removeAllObjects];
  }
  NSString *text = error.empty() ?
                       [NSString stringWithFormat:@"done %s events=%d hit=%s%s\n",
                                                  g_play.token.c_str(),
                                                  g_play.events,
                                                  g_play.first_hit.c_str(),
                                                  g_play.lifted ? " lifted=1" : ""] :
                       [NSString stringWithFormat:@"error %s %s\n",
                                                  g_play.token.c_str(),
                                                  error.c_str()];
  write_answer(@"sharit_touch.txt", text);
}

/** The samples of one moment, as one event. False (with `r_error`): the script cannot go on. */
static bool play_group(const size_t begin, const size_t end, std::string &r_error)
{
  if (g_fingers == nil) {
    g_fingers = [NSMutableDictionary dictionary];
  }
  /* A made touch carries the time the script gives it, as a real touch carries the time the
   * finger moved: not the time this turn of the run loop got to it (a held main thread would
   * put two taps further apart than they were made). The same clock as the system's uptime. */
  const NSTimeInterval now = g_play.started + double(g_play.samples[begin].ms) / 1000.0;
  NSMutableSet<NSNumber *> *changed = [NSMutableSet set];
  NSMutableArray<NSNumber *> *lifted = [NSMutableArray array];
  for (size_t i = begin; i < end; i++) {
    const Sample &s = g_play.samples[i];
    NSNumber *key = @(s.finger);
    UITouch *touch = g_fingers[key];
    if (s.phase == 'b') {
      if (touch != nil) {
        r_error = "finger " + std::to_string(s.finger) + " is already down";
        return false;
      }
      UIWindow *window = nil;
      UIView *hit = view_at(s.at, &window);
      if (hit == nil) {
        r_error = "no view takes a touch at " + std::to_string(int(s.at.x)) + "," +
                  std::to_string(int(s.at.y));
        return false;
      }
      const CGPoint local = [window convertPoint:s.at fromWindow:nil];
      touch = [[UITouch alloc] init];
      [touch setWindow:window]; /* First: it clears other values. */
      [touch _setLocationInWindow:local resetPrevious:YES];
      [touch setView:hit];
      [touch setPhase:UITouchPhaseBegan];
      NSUInteger taps = 1;
      if (g_fingers.count == 0 && now - g_last_end_time < 0.35 &&
          hypot(s.at.x - g_last_end_at.x, s.at.y - g_last_end_at.y) < 30.0)
      {
        taps = g_last_tap_count + 1;
      }
      [touch setTapCount:taps];
      if (s.pressure >= 0.0 && [touch respondsToSelector:@selector(_setType:)] &&
          [touch respondsToSelector:@selector(_setPressure:resetPrevious:)])
      {
        [touch _setType:UITouchTypePencil];
        if ([touch respondsToSelector:@selector(_setMaximumPossiblePressure:)]) {
          [touch _setMaximumPossiblePressure:PENCIL_MAX_FORCE];
        }
        if ([touch respondsToSelector:@selector(_setAltitudeAngle:)]) {
          [touch _setAltitudeAngle:M_PI / 3.0];
        }
        [touch _setPressure:s.pressure * PENCIL_MAX_FORCE resetPrevious:YES];
      }
      if ([touch respondsToSelector:@selector(_setIsTapToClick:)]) {
        [touch _setIsTapToClick:NO];
      }
      if ([touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) {
        [touch _setIsFirstTouchForView:YES];
      }
      if ([touch respondsToSelector:@selector(setIsTap:)]) {
        [touch setIsTap:YES];
      }
      if ([touch respondsToSelector:@selector(setGestureView:)]) {
        [touch setGestureView:hit];
      }
      g_fingers[key] = touch;
      if (g_play.first_hit.empty()) {
        g_play.first_hit = NSStringFromClass(hit.class).UTF8String;
      }
    }
    else {
      if (touch == nil) {
        r_error = "finger " + std::to_string(s.finger) + " is not down";
        return false;
      }
      if (touch.window == nil) {
        if (touch.phase == UITouchPhaseCancelled) {
          /* UIKit's drag took the touch over (its lift): what follows is the system's own drag,
           * which no made touch can carry. The script ends here, done, saying so. */
          [g_fingers removeObjectForKey:key];
          g_play.lifted = true;
          r_error = "";
          return false;
        }
        r_error = "the touched window went away";
        return false;
      }
      const CGPoint local = [touch.window convertPoint:s.at fromWindow:nil];
      [touch _setLocationInWindow:local resetPrevious:NO];
      if (touch.type == UITouchTypePencil) {
        /* The Pencil lifts with no force; else the force given, or as it was. */
        if (s.phase != 'm') {
          [touch _setPressure:0.0 resetPrevious:NO];
        }
        else if (s.pressure >= 0.0) {
          [touch _setPressure:s.pressure * PENCIL_MAX_FORCE resetPrevious:NO];
        }
      }
      [touch setPhase:(s.phase == 'm' ? UITouchPhaseMoved :
                       s.phase == 'e' ? UITouchPhaseEnded :
                                        UITouchPhaseCancelled)];
      if (s.phase != 'm') {
        [lifted addObject:key];
        if (g_fingers.count == 1) {
          g_last_end_time = now;
          g_last_end_at = s.at;
          g_last_tap_count = touch.tapCount;
        }
      }
    }
    [touch setTimestamp:now];
    [changed addObject:key];
  }
  /* The fingers that stayed where they were are part of the event too. */
  for (NSNumber *key in g_fingers) {
    if (![changed containsObject:key]) {
      [g_fingers[key] setPhase:UITouchPhaseStationary];
      [g_fingers[key] setTimestamp:now];
    }
  }
  NSArray<UITouch *> *touches = g_fingers.allValues;
  UIEvent *event = [UIApplication.sharedApplication _touchesEvent];
  [event _clearTouches];
  HidEvent hid = hid_event_for(touches);
  [event _setHIDEvent:hid];
  for (UITouch *touch in touches) {
    [touch _setHidEvent:hid];
    [event _addTouch:touch forDelayedDelivery:NO];
  }
  [UIApplication.sharedApplication sendEvent:event];
  CFRelease(hid);
  g_play.events++;
  for (NSNumber *key in lifted) {
    [g_fingers removeObjectForKey:key];
  }
  return true;
}

/** One moment of the script per turn of the run loop, when its time has come. */
static void play_step()
{
  if (g_play.next >= g_play.samples.size()) {
    play_finish("");
    return;
  }
  const double elapsed_ms = (CACurrentMediaTime() - g_play.started) * 1000.0;
  const int ms = g_play.samples[g_play.next].ms;
  if (elapsed_ms < ms) {
    return;
  }
  size_t end = g_play.next;
  while (end < g_play.samples.size() && g_play.samples[end].ms == ms) {
    end++;
  }
  std::string error;
  @try {
    if (!play_group(g_play.next, end, error)) {
      play_finish(error);
      return;
    }
  }
  @catch (NSException *e) {
    play_finish(std::string("exception ") + (e.reason.UTF8String ?: "?"));
    return;
  }
  g_play.next = end;
  if (g_play.next >= g_play.samples.size()) {
    play_finish("");
  }
}

static void touch_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  g_play = TouchPlay();
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet
                                                                        .newlineCharacterSet])
  {
    NSArray<NSString *> *parts = [[line
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
        componentsSeparatedByString:@" "];
    if (parts.count == 2 && [parts[0] isEqualToString:@"id"]) {
      g_play.token = parts[1].UTF8String;
    }
    else if ((parts.count == 5 || parts.count == 6) && parts[2].length == 1) {
      Sample s;
      s.ms = parts[0].intValue;
      s.finger = parts[1].intValue;
      s.phase = char([parts[2] characterAtIndex:0]);
      s.at = CGPointMake(parts[3].doubleValue, parts[4].doubleValue);
      if (parts.count == 6) {
        s.pressure = std::clamp(parts[5].doubleValue, 0.0, 1.0);
      }
      if (strchr("bmec", s.phase) == nullptr) {
        g_play.samples.clear();
        break;
      }
      g_play.samples.push_back(s);
    }
    else if (parts.count > 1) {
      g_play.samples.clear();
      break;
    }
  }
  std::stable_sort(g_play.samples.begin(), g_play.samples.end(), [](const Sample &a, const Sample &b) {
    return a.ms < b.ms;
  });
  UIApplication *app = UIApplication.sharedApplication;
  UITouch *probe = [[UITouch alloc] init];
  if (g_play.samples.empty()) {
    play_finish("the script has no samples or a line that cannot be read");
  }
  else if (!hid_load()) {
    play_finish("IOKit's touch event functions were not found");
  }
  else if (![app respondsToSelector:@selector(_touchesEvent)] ||
           ![probe respondsToSelector:@selector(_setLocationInWindow:resetPrevious:)] ||
           ![probe respondsToSelector:@selector(_setHidEvent:)] ||
           ![probe respondsToSelector:@selector(setWindow:)] ||
           ![probe respondsToSelector:@selector(setView:)] ||
           ![probe respondsToSelector:@selector(setPhase:)])
  {
    play_finish("this iOS has no way to make a touch (UIKit's private setters are gone)");
  }
  else {
    g_playing = true;
    g_play.started = CACurrentMediaTime();
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The view list
 * \{ */

static NSArray *rect_list(const CGRect r)
{
  if (CGRectIsNull(r)) {
    return @[ @0, @0, @0, @0 ];
  }
  auto round1 = [](const CGFloat v) { return @(std::round(v * 10.0) / 10.0); };
  return @[ round1(r.origin.x), round1(r.origin.y), round1(r.size.width), round1(r.size.height) ];
}

static NSString *view_text(UIView *view)
{
  if ([view isKindOfClass:UILabel.class]) {
    return ((UILabel *)view).text;
  }
  if ([view isKindOfClass:UITextField.class]) {
    return ((UITextField *)view).text;
  }
  if ([view isKindOfClass:UITextView.class]) {
    return ((UITextView *)view).text;
  }
  if ([view isKindOfClass:UIButton.class]) {
    UIButton *button = (UIButton *)view;
    return button.currentTitle ?: button.configuration.title;
  }
  if ([view isKindOfClass:UISegmentedControl.class]) {
    UISegmentedControl *seg = (UISegmentedControl *)view;
    if (seg.selectedSegmentIndex >= 0) {
      return [seg titleForSegmentAtIndex:seg.selectedSegmentIndex];
    }
  }
  return nil;
}

/** `clip`: the part of the screen the view's ancestors let through (screen points). */
static void views_walk(UIView *view,
                       const int window_index,
                       const int parent,
                       const CGRect clip,
                       NSMutableArray *out)
{
  if (view.hidden || view.alpha < 0.01 || out.count >= 30000) {
    return;
  }
  const CGRect frame = [view convertRect:view.bounds toView:nil];
  const CGRect screen = view.window ? [view.window convertRect:frame toWindow:nil] : frame;
  const CGRect visible = CGRectIntersection(screen, clip);
  const int index = int(out.count);
  NSMutableDictionary *entry = [NSMutableDictionary dictionary];
  entry[@"i"] = @(index);
  entry[@"p"] = @(parent);
  entry[@"w"] = @(window_index);
  entry[@"c"] = NSStringFromClass(view.class);
  /* Which view it is ("the same view after the hover moved"): its address as a name, never
   * read as a pointer. */
  entry[@"a"] = [NSString stringWithFormat:@"%p", view];
  entry[@"f"] = rect_list(screen);
  entry[@"vis"] = rect_list(visible);
  if (view.accessibilityIdentifier.length) {
    entry[@"id"] = view.accessibilityIdentifier;
  }
  /* (A label's own accessibility label is its text: listed once, as text.) */
  NSString *text = view_text(view);
  if (text.length) {
    entry[@"t"] = text;
  }
  NSString *label = view.accessibilityLabel;
  if (label.length && ![label isEqualToString:text ?: @""]) {
    entry[@"l"] = label;
  }
  NSString *value = view.accessibilityValue;
  if (value.length) {
    entry[@"v"] = value;
  }
  /* A control's state colour (keyed, driven, overridden, changed since its key...:
   * `SKPropertyState`): what a person sees as the field's tint. */
  if ([view isKindOfClass:SKControl.class] && ((SKControl *)view).propertyState != 0) {
    entry[@"ps"] = @(((SKControl *)view).propertyState);
  }
  if ([view isKindOfClass:UITextField.class]) {
    /* A text field whose text is wider than its room (it shows cut off): said, so a test knows
     * without a picture. */
    UITextField *text_field = (UITextField *)view;
    if (text_field.text.length && text_field.font != nil) {
      const CGFloat wide = ceil(
          [text_field.text sizeWithAttributes:@{NSFontAttributeName : text_field.font}].width);
      if (wide > [text_field textRectForBounds:text_field.bounds].size.width + 0.5) {
        entry[@"cut"] = @1;
      }
    }
  }
  if ([view isKindOfClass:UILabel.class]) {
    /* A label on more than one line: its lines as laid out. */
    UILabel *label_view = (UILabel *)view;
    /* (editors, 12-06: F5, the layout check) A one-line label whose text is wider than it: shown
     * cut off (its tail truncated or clipped), as a text field's "cut" above. */
    if (label_view.numberOfLines == 1 && label_view.text.length && label_view.font != nil &&
        label_view.bounds.size.width > 0.0 && !label_view.adjustsFontSizeToFitWidth &&
        ceil([label_view.text sizeWithAttributes:@{NSFontAttributeName : label_view.font}].width) >
            label_view.bounds.size.width + 0.5)
    {
      entry[@"cut"] = @1;
    }
    if (label_view.numberOfLines != 1 && label_view.text.length &&
        label_view.bounds.size.height > label_view.font.lineHeight * 1.5)
    {
      NSTextStorage *storage = [[NSTextStorage alloc]
          initWithString:label_view.text
              attributes:@{NSFontAttributeName : label_view.font}];
      NSLayoutManager *manager = [[NSLayoutManager alloc] init];
      NSTextContainer *box = [[NSTextContainer alloc]
          initWithSize:CGSizeMake(label_view.bounds.size.width, CGFLOAT_MAX)];
      box.lineFragmentPadding = 0.0;
      box.lineBreakMode = label_view.lineBreakMode;
      box.maximumNumberOfLines = NSUInteger(MAX(label_view.numberOfLines, 0));
      [manager addTextContainer:box];
      [storage addLayoutManager:manager];
      NSMutableArray<NSString *> *lines = [NSMutableArray array];
      const NSRange all = [manager glyphRangeForTextContainer:box];
      [manager enumerateLineFragmentsForGlyphRange:all
                                        usingBlock:^(CGRect, CGRect, NSTextContainer *,
                                                     NSRange glyphs, BOOL *) {
                                          const NSRange chars = [manager
                                              characterRangeForGlyphRange:glyphs
                                                         actualGlyphRange:nullptr];
                                          [lines addObject:[label_view.text substringWithRange:chars]];
                                        }];
      if (lines.count > 1) {
        entry[@"lines"] = lines;
      }
      /* (F5) Its line limit reached before the text's end: the rest is cut off. */
      NSUInteger shown = 0;
      for (NSString *line in lines) {
        shown += line.length;
      }
      if (shown < [label_view.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
        entry[@"cut"] = @1;
      }
    }
  }
  if (!view.userInteractionEnabled) {
    entry[@"ui"] = @0;
  }
  /* (What VoiceOver is told is selected: a list's row that is no control.) */
  if (view.accessibilityTraits & UIAccessibilityTraitSelected) {
    entry[@"sel"] = @1;
  }
  if ([view isKindOfClass:UIControl.class]) {
    UIControl *control = (UIControl *)view;
    entry[@"ctl"] = @1;
    /* (editors, 12-06: F5) The area a touch reaches it by, as its own `pointInside` says (the
     * kit widens a small control's to `SKTheme.minimumHitSize`, 44 pt, and its extra insets):
     * measured from its middle outwards in half points, for a control under 44 pt either way
     * (the layout check's "small" judges this, not the frame). Screen points: [w, h]. */
    const CGSize size = view.bounds.size;
    if (size.width > 0.0 && size.height > 0.0 && (size.width < 44.0 || size.height < 44.0)) {
      const CGPoint mid = CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds));
      auto reach = [&](const CGFloat dx, const CGFloat dy, const CGFloat half) {
        CGFloat d = 0.0;
        while (d < half + 40.0 &&
               [view pointInside:CGPointMake(mid.x + dx * (d + 0.5), mid.y + dy * (d + 0.5))
                       withEvent:nil])
        {
          d += 0.5;
        }
        return d;
      };
      const CGFloat w = reach(-1, 0, size.width * 0.5) + reach(1, 0, size.width * 0.5);
      const CGFloat h = reach(0, -1, size.height * 0.5) + reach(0, 1, size.height * 0.5);
      /* (In the view's own points; the bench's screen is the same scale, no transform on
       * controls in Touch's groups.) */
      entry[@"hs"] = @[ @(w), @(h) ];
    }
    if (!control.enabled) {
      entry[@"en"] = @0;
    }
    if (control.selected) {
      entry[@"sel"] = @1;
    }
    if ([view isKindOfClass:UISwitch.class]) {
      entry[@"on"] = @(((UISwitch *)view).on ? 1 : 0);
    }
    if ([view isKindOfClass:UISlider.class]) {
      entry[@"num"] = @(((UISlider *)view).value);
    }
  }
  /* -=S=- (12-09) A glass view's corner radius as drawn (the kit's read, the system's own). */
  if ([view isKindOfClass:SKGlassView.class]) {
    entry[@"cr"] = @(std::round(((SKGlassView *)view).effectiveCornerRadius * 10.0) / 10.0);
  }
  /* And a control's own glass (a button's lit or pressed shape), which the list does not walk
   * into. */
  if ([view isKindOfClass:UIControl.class]) {
    for (UIView *sub in view.subviews) {
      if ([sub isKindOfClass:SKGlassView.class]) {
        entry[@"gcr"] = @(std::round(((SKGlassView *)sub).effectiveCornerRadius * 10.0) / 10.0);
        break;
      }
    }
  }
  /* -=S=- (interface, 12-10) A pull-down's menu open now, as UIKit tells the button: that a
   * finger's tap opened it (UIKit shows the menu outside the app's views on the Mac). */
  if ([view isKindOfClass:SKPullDownButton.class]) {
    entry[@"mo"] = @(((SKPullDownButton *)view).isMenuOpen ? 1 : 0);
  }
  if ([view isKindOfClass:UIScrollView.class]) {
    UIScrollView *scroll = (UIScrollView *)view;
    entry[@"scroll"] = @[
      @(std::round(scroll.contentOffset.x)), @(std::round(scroll.contentOffset.y)),
      @(std::round(scroll.contentSize.width)), @(std::round(scroll.contentSize.height))
    ];
  }
  /* Would a touch at the middle of what shows reach it? (It, a view inside it, or a control it is
   * part of.) */
  bool reached = false;
  if (!CGRectIsEmpty(visible)) {
    UIView *hit = view_at(CGPointMake(CGRectGetMidX(visible), CGRectGetMidY(visible)), nullptr);
    reached = hit != nil && ([hit isDescendantOfView:view] || [view isDescendantOfView:hit]);
  }
  entry[@"hit"] = @(reached ? 1 : 0);
  [out addObject:entry];
  const CGRect inner = (view.clipsToBounds || [view isKindOfClass:UIScrollView.class]) ? visible :
                                                                                         clip;
  for (UIView *sub in view.subviews) {
    views_walk(sub, window_index, index, inner, out);
  }
}

static void views_request_read(NSString *path)
{
  NSString *token = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSMutableArray *views = [NSMutableArray array];
  NSMutableArray *windows = [NSMutableArray array];
  int index = 0;
  UIWindow *blender = blender_window();
  for (UIWindow *w in shown_windows()) {
    const CGRect screen = [w convertRect:w.bounds toWindow:nil];
    [windows addObject:@{
      @"c" : NSStringFromClass(w.class),
      @"level" : @(w.windowLevel),
      @"f" : rect_list(screen),
      @"key" : @(w.isKeyWindow ? 1 : 0),
      @"blender" : @(w == blender ? 1 : 0),
      /* -=S=- (12-08): the light-canvas state as this window's views see it (the trait). */
      @"lc" : @([w.traitCollection valueForNSIntegerTrait:SKLightCanvasTrait.class]),
    }];
    views_walk(w, index, -1, screen, views);
    index++;
  }
  const CGRect bounds = blender ? [blender convertRect:blender.bounds toWindow:nil] : CGRectZero;
  /* -=S=- (12-09) A number that is not one (JSON refuses it, and the app stopped): 0 in its
   * place, the view and key named in the log. */
  for (NSMutableDictionary *entry in views) {
    for (NSString *key in entry.allKeys) {
      id v = entry[key];
      NSArray *list = [v isKindOfClass:NSArray.class] ? v : @[ v ];
      for (id n in list) {
        if ([n isKindOfClass:NSNumber.class] && !std::isfinite([n doubleValue])) {
          NSLog(@"SHARiT bench: view %@ %@ has %@ not a number", entry[@"c"], entry[@"a"], key);
          entry[key] = [v isKindOfClass:NSArray.class] ? @[ @0, @0, @0, @0 ] : @0;
          break;
        }
      }
    }
  }
  NSDictionary *root = @{
    @"token" : token ?: @"",
    @"screen" : rect_list(bounds),
    @"scale" : @(blender ? blender.screen.scale : 1.0),
    @"windows" : windows,
    @"views" : views,
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
  NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_views.json"] atomically:YES];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The frame recorder
 *
 * Where views are in every frame of a change, not only before and after it (a bar that jumps up
 * and comes back is in its place at both ends). `Documents/sharit_record_request`: `id <token>`,
 * `ms <how long>`, and one `watch <word>` line per kind of view: a class name, an accessibility
 * identifier or an accessibility label. From then on, each turn of the bench's own timer (120
 * times a second, in every run-loop mode: at least once per frame drawn) reads each watched
 * view's frame on screen as it is drawn now (its presentation layer's while an animation runs).
 * The answer, `Documents/run/sharit_record.json`: the samples that differ from the one before
 * (`ms` from the start, and per view its class, identifier, label, frame and position among the
 * watched views of its kind), and how many samples were taken.
 * \{ */

static bool g_recording = false;
static NSString *g_record_token = nil;
static NSArray<NSString *> *g_record_watch = nil;
static double g_record_start = 0.0, g_record_end = 0.0;
static NSMutableArray *g_record_samples = nil;
static NSArray *g_record_last = nil;
static NSUInteger g_record_count = 0;

static void record_walk(UIView *view, NSMutableArray *out)
{
  if (view.hidden || view.alpha < 0.01 || out.count >= 400) {
    return;
  }
  NSString *cls = NSStringFromClass(view.class);
  NSString *ident = view.accessibilityIdentifier ?: @"";
  NSString *label = view.accessibilityLabel ?: @"";
  if ([g_record_watch containsObject:cls] || (ident.length && [g_record_watch containsObject:ident]) ||
      (label.length && [g_record_watch containsObject:label]))
  {
    /* As drawn now: the presentation layers up to the window (an animated ancestor moves it
     * too). */
    CALayer *layer = view.layer.presentationLayer ?: view.layer;
    CALayer *root = view.window.layer.presentationLayer ?: view.window.layer;
    const CGRect in_window = root ? [layer convertRect:layer.bounds toLayer:root] :
                                    [view convertRect:view.bounds toView:nil];
    const CGRect screen = view.window ? [view.window convertRect:in_window toWindow:nil] :
                                        in_window;
    [out addObject:@{@"c" : cls, @"id" : ident, @"label" : label, @"f" : rect_list(screen)}];
  }
  for (UIView *sub in view.subviews) {
    record_walk(sub, out);
  }
}

static void record_sample()
{
  const double now = CACurrentMediaTime();
  NSMutableArray *views = [NSMutableArray array];
  for (UIWindow *w in shown_windows()) {
    record_walk(w, views);
  }
  g_record_count++;
  if (g_record_last == nil || ![g_record_last isEqualToArray:views]) {
    g_record_last = views;
    [g_record_samples addObject:@{
      @"ms" : @(std::round((now - g_record_start) * 1000.0)),
      @"views" : views,
    }];
  }
  if (now >= g_record_end) {
    g_recording = false;
    NSDictionary *root = @{
      @"token" : g_record_token ?: @"",
      @"count" : @(g_record_count),
      @"samples" : g_record_samples,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
    NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_record.json"] atomically:YES];
    g_record_samples = nil;
    g_record_last = nil;
  }
}

static void record_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSMutableArray<NSString *> *watch = [NSMutableArray array];
  double ms = 1000.0;
  g_record_token = @"";
  for (NSString *raw in [text ?: @"" componentsSeparatedByString:@"\n"]) {
    NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([line hasPrefix:@"id "]) {
      g_record_token = [line substringFromIndex:3];
    }
    else if ([line hasPrefix:@"ms "]) {
      ms = MIN(MAX([line substringFromIndex:3].doubleValue, 50.0), 20000.0);
    }
    else if ([line hasPrefix:@"watch "]) {
      [watch addObject:[line substringFromIndex:6]];
    }
  }
  g_record_watch = watch;
  g_record_samples = [NSMutableArray array];
  g_record_last = nil;
  g_record_count = 0;
  g_record_start = CACurrentMediaTime();
  g_record_end = g_record_start + ms / 1000.0;
  g_recording = true;
  write_answer(@"sharit_record_started.txt", g_record_token);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name A hover
 *
 * The bench cannot make UIKit's hover events (the Pencil above the screen, a pointer): there is
 * no `UITouch` in a hover. `Documents/sharit_hover_request` (`id <token>`, then `at <x> <y>` in
 * screen points, or `end`) gives the point to the kit's own hover handler of the list under it
 * (`-[SKOverlayListView hoverAtPoint:active:]`, the method the system's hover recognizer calls),
 * and tells the list the hover was over before that it has left. So what a hover does is
 * tested; that the Pencil's hover reaches the list is the hand test's. The answer,
 * `Documents/run/sharit_hover.txt`: `done <token> <list|none>`.
 * \{ */

static __weak SKOverlayListView *g_hover_list = nil;

static void hover_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  BOOL at = NO;
  CGPoint point = CGPointZero;
  for (NSString *raw in [text ?: @"" componentsSeparatedByString:@"\n"]) {
    NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([line hasPrefix:@"id "]) {
      token = [line substringFromIndex:3];
    }
    else if ([line hasPrefix:@"at "]) {
      NSArray<NSString *> *parts = [[line substringFromIndex:3] componentsSeparatedByString:@" "];
      if (parts.count >= 2) {
        point = CGPointMake(parts[0].doubleValue, parts[1].doubleValue);
        at = YES;
      }
    }
  }
  SKOverlayListView *list = nil;
  UIWindow *window = nil;
  if (at) {
    for (UIView *v = view_at(point, &window); v != nil; v = v.superview) {
      if ([v isKindOfClass:SKOverlayListView.class]) {
        list = (SKOverlayListView *)v;
        break;
      }
    }
  }
  SKOverlayListView *before = g_hover_list;
  if (before != nil && before != list) {
    [before hoverAtPoint:CGPointZero active:NO];
  }
  g_hover_list = list;
  if (list != nil) {
    const CGPoint in_window = [window convertPoint:point fromWindow:nil];
    [list hoverAtPoint:[list convertPoint:in_window fromView:nil] active:YES];
  }
  write_answer(@"sharit_hover.txt",
               [NSString stringWithFormat:@"done %@ %@", token, list ? @"list" : @"none"]);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name A look
 *
 * `Documents/sharit_look_request` (`id <token>`, then `reduce_transparency on|off|system`): the
 * kit's Reduce Transparency look without the Mac's own setting being changed (it is the
 * user's). The answer, `Documents/run/sharit_look.txt`: `done <token>`.
 * \{ */

static void look_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  for (NSString *raw in [text ?: @"" componentsSeparatedByString:@"\n"]) {
    NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([line hasPrefix:@"id "]) {
      token = [line substringFromIndex:3];
    }
    else if ([line hasPrefix:@"reduce_transparency "]) {
      NSString *how = [line substringFromIndex:20];
      [SKTheme setReduceTransparencyForBench:[how isEqualToString:@"on"] ? 1 :
                                             [how isEqualToString:@"off"] ? 0 : -1];
    }
  }
  write_answer(@"sharit_look.txt", [NSString stringWithFormat:@"done %@", token]);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name System menus
 *
 * A pull-down button's menu is UIKit's own (`UIMenu`, shown by the system). On the Mac bench the
 * system shows it as a Mac menu, outside the app's views, where no `UITouch` reaches: so the bench
 * reads the menu the control gives the system (what a finger would be offered) and runs an item's
 * own action (what the system does when a finger picks it). This is the one place a test does not
 * touch: the menu's drawing and tracking are the system's, the items and what they do are SHARiT's.
 * \{ */

static NSDictionary *menu_element_entry(UIMenuElement *element)
{
  NSMutableDictionary *entry = [NSMutableDictionary dictionary];
  entry[@"title"] = element.title ?: @"";
  if ([element isKindOfClass:UIMenu.class]) {
    NSMutableArray *children = [NSMutableArray array];
    for (UIMenuElement *child in ((UIMenu *)element).children) {
      [children addObject:menu_element_entry(child)];
    }
    entry[@"children"] = children;
  }
  else if ([element isKindOfClass:UIAction.class]) {
    UIAction *action = (UIAction *)element;
    entry[@"on"] = @(action.state == UIMenuElementStateOn ? 1 : 0);
    if (action.attributes & UIMenuElementAttributesDisabled) {
      entry[@"disabled"] = @1;
    }
    if (action.attributes & UIMenuElementAttributesDestructive) {
      entry[@"destructive"] = @1; /* (The system draws it red.) */
    }
    if (action.attributes & UIMenuElementAttributesHidden) {
      entry[@"hidden"] = @1;
    }
  }
  return entry;
}

/** The action called `title` (the first, depth first; groups without a title are looked into). */
static UIAction *menu_find_action(UIMenu *menu, NSArray<NSString *> *path, const NSUInteger depth)
{
  for (UIMenuElement *child in menu.children) {
    if ([child isKindOfClass:UIMenu.class]) {
      UIMenu *sub = (UIMenu *)child;
      const BOOL named = sub.title.length > 0 && !(sub.options & UIMenuOptionsDisplayInline);
      if (named) {
        if (depth + 1 < path.count && [sub.title isEqualToString:path[depth]]) {
          if (UIAction *found = menu_find_action(sub, path, depth + 1)) {
            return found;
          }
        }
      }
      else if (UIAction *found = menu_find_action(sub, path, depth)) {
        return found;
      }
    }
    else if ([child isKindOfClass:UIAction.class] && depth + 1 == path.count &&
             [child.title isEqualToString:path[depth]])
    {
      return (UIAction *)child;
    }
  }
  return nil;
}

/** `Documents/sharit_menu_request`: `id <token>`, `at <x> <y>` (a screen point on the control),
 * optionally `held` (the long-press menu of the view there, not a pull-down's) and
 * optionally `pick <title>` (a submenu's item: one `pick` line per level). The answer,
 * `Documents/run/sharit_menu.json`: the menu's items, and whether the pick ran. */
static void menu_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  CGPoint at = CGPointZero;
  bool held = false;
  NSMutableArray<NSString *> *pick = [NSMutableArray array];
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet
                                                                        .newlineCharacterSet])
  {
    if ([line hasPrefix:@"id "]) {
      token = [line substringFromIndex:3];
    }
    else if ([line hasPrefix:@"at "]) {
      NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
      if (parts.count == 3) {
        at = CGPointMake(parts[1].doubleValue, parts[2].doubleValue);
      }
    }
    else if ([line hasPrefix:@"pick "]) {
      [pick addObject:[line substringFromIndex:5]];
    }
    else if ([line isEqualToString:@"held"]) {
      held = true;
    }
  }
  NSMutableDictionary *answer = [NSMutableDictionary dictionary];
  answer[@"token"] = token;
  NSString *error = nil;
  UIMenu *menu = nil;
  UIView *owner = nil;
  @try {
    UIWindow *window = nil;
    UIView *hit = view_at(at, &window);
    /* The control under the point that shows a menu as its primary action. */
    for (UIView *v = hit; v != nil && owner == nil; v = v.superview) {
      if ([v isKindOfClass:UIControl.class] && ((UIControl *)v).showsMenuAsPrimaryAction &&
          ((UIControl *)v).contextMenuInteraction != nil)
      {
        owner = v;
      }
    }
    /* `held`: the menu a long press shows, of the nearest view under the point that has a
     * context-menu interaction of its own (a property's control: Blender's property menu). */
    UIContextMenuInteraction *held_interaction = nil;
    if (held) {
      owner = nil;
      for (UIView *v = hit; v != nil && owner == nil; v = v.superview) {
        for (id<UIInteraction> interaction in v.interactions) {
          if ([(NSObject *)interaction isKindOfClass:UIContextMenuInteraction.class] &&
              v.userInteractionEnabled)
          {
            held_interaction = (UIContextMenuInteraction *)interaction;
            owner = v;
            break;
          }
        }
      }
    }
    if (owner == nil) {
      error = held ? @"no view with a long-press menu there" : @"no control with a menu there";
    }
    else if ([owner isKindOfClass:UIControl.class] && !((UIControl *)owner).enabled) {
      error = @"the control is disabled";
    }
    else {
      UIView *control = owner;
      UIContextMenuInteraction *interaction = held ? held_interaction :
                                                     ((UIControl *)owner).contextMenuInteraction;
      const CGPoint local = [control convertPoint:[window convertPoint:at fromWindow:nil]
                                         fromView:nil];
      UIContextMenuConfiguration *config = [interaction.delegate
                     contextMenuInteraction:interaction
          configurationForMenuAtLocation:local];
      UIContextMenuActionProvider provider = config ? [config valueForKey:@"actionProvider"] : nil;
      menu = provider ? provider(@[]) : nil;
      if (menu == nil) {
        error = @"the control gave no menu";
      }
    }
    if (menu != nil) {
      answer[@"title"] = menu.title ?: @"";
      answer[@"items"] = menu_element_entry(menu)[@"children"];
      if (pick.count > 0) {
        UIAction *action = menu_find_action(menu, pick, 0);
        if (action == nil) {
          error = @"no such item";
        }
        else if (action.attributes & UIMenuElementAttributesDisabled) {
          error = @"the item is disabled";
        }
        else {
          [action performWithSender:owner target:nil];
          answer[@"picked"] = @1;
        }
      }
    }
  }
  @catch (NSException *e) {
    error = [NSString stringWithFormat:@"exception %@", e.reason ?: @"?"];
  }
  if (error) {
    answer[@"error"] = error;
  }
  NSData *data = [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
  NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_menu.json"] atomically:YES];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Blender's own interface, listed
 * \{ */

static const char *button_type_name(const ui::ButtonType type)
{
  switch (type) {
    case ui::ButtonType::But:
      return "But";
    case ui::ButtonType::Row:
      return "Row";
    case ui::ButtonType::Text:
      return "Text";
    case ui::ButtonType::TextBox:
      return "TextBox";
    case ui::ButtonType::Menu:
      return "Menu";
    case ui::ButtonType::ButMenu:
      return "ButMenu";
    case ui::ButtonType::Num:
      return "Num";
    case ui::ButtonType::NumSlider:
      return "NumSlider";
    case ui::ButtonType::Toggle:
      return "Toggle";
    case ui::ButtonType::ToggleN:
      return "ToggleN";
    case ui::ButtonType::IconToggle:
      return "IconToggle";
    case ui::ButtonType::IconToggleN:
      return "IconToggleN";
    case ui::ButtonType::ButToggle:
      return "ButToggle";
    case ui::ButtonType::Checkbox:
      return "Checkbox";
    case ui::ButtonType::CheckboxN:
      return "CheckboxN";
    case ui::ButtonType::Color:
      return "Color";
    case ui::ButtonType::Tab:
      return "Tab";
    case ui::ButtonType::Popover:
      return "Popover";
    case ui::ButtonType::Block:
      return "Block";
    case ui::ButtonType::Label:
      return "Label";
    case ui::ButtonType::Pulldown:
      return "Pulldown";
    case ui::ButtonType::ColorBand:
      return "ColorBand";
    case ui::ButtonType::Unitvec:
      return "Unitvec";
    case ui::ButtonType::Curve:
      return "Curve";
    case ui::ButtonType::CurveProfile:
      return "CurveProfile";
    case ui::ButtonType::ListBox:
      return "ListBox";
    case ui::ButtonType::ListRow:
      return "ListRow";
    case ui::ButtonType::SearchMenu:
      return "SearchMenu";
    case ui::ButtonType::Sepr:
    case ui::ButtonType::SeprLine:
    case ui::ButtonType::SeprSpacer:
      return "Separator";
    case ui::ButtonType::Decorator:
      return "Decorator";
    case ui::ButtonType::Roundbox:
      return "Roundbox";
    case ui::ButtonType::Grip:
      return "Grip";
    case ui::ButtonType::ViewItem:
      return "ViewItem";
    default:
      return "Other";
  }
}

static NSString *ns_text(const std::string &text)
{
  return [NSString stringWithUTF8String:text.c_str()] ?: @"";
}

/** One region's blocks: every button with what it edits or runs, as Blender laid it out at its
 * last draw. `area` is null for a popup's region. */
static void blender_ui_region(const wmWindow &win,
                              const ScrArea *area,
                              ARegion &region,
                              const CGRect window_points,
                              const CGFloat scale,
                              NSMutableArray *out)
{
  if (region.runtime == nullptr) {
    return;
  }
  const char *area_name = nullptr;
  const char *region_name = nullptr;
  if (area) {
    RNA_enum_identifier(rna_enum_space_type_items, area->spacetype, &area_name);
  }
  RNA_enum_identifier(rna_enum_region_type_items, region.regiontype, &region_name);
  const int win_height = WM_window_native_pixel_y(&win);
  for (ui::Block &block : region.runtime->uiblocks) {
    NSMutableArray *buttons = [NSMutableArray array];
    for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
      const ui::Button &but = *but_ptr;
      if (but.flag & ui::UI_HIDDEN) {
        continue;
      }
      NSMutableDictionary *b = [NSMutableDictionary dictionary];
      b[@"type"] = @(button_type_name(but.type));
      const std::string text = but.str.substr(0, but.str.find(UI_SEP_CHAR));
      if (!text.empty()) {
        b[@"text"] = ns_text(text);
      }
      if (!but.drawstr.empty() && but.drawstr != but.str) {
        b[@"draw"] = ns_text(but.drawstr.substr(0, but.drawstr.find(UI_SEP_CHAR)));
      }
      if (but.rnaprop != nullptr && but.rnapoin.data != nullptr) {
        PointerRNA ptr = but.rnapoin;
        const int index = RNA_property_array_check(but.rnaprop) ? but.rnaindex : -1;
        const std::optional<std::string> inside = RNA_path_from_ID_to_property(&ptr, but.rnaprop);
        if (inside && !inside->empty()) {
          if (const std::optional<std::string> key = RNA_path_full_property_py(
                  &ptr, but.rnaprop, index))
          {
            b[@"key"] = ns_text(*key);
          }
        }
        b[@"prop"] = @(RNA_property_identifier(but.rnaprop));
        b[@"struct"] = @(RNA_struct_identifier(ptr.type));
      }
      if (but.optype != nullptr) {
        char py_idname[OP_MAX_TYPENAME];
        WM_operator_py_idname(py_idname, but.optype->idname);
        b[@"op"] = @(py_idname);
      }
      /* A menu button: the menu it opens (Desktop's Menus button and the S have no text). */
      if (MenuType *mt = ui::button_menutype_get(&but)) {
        b[@"menu"] = @(mt->idname);
      }
      if (but.flag & ui::BUT_DISABLED) {
        b[@"disabled"] = @1;
      }
      if (but.flag & ui::BUT_INACTIVE) {
        b[@"inactive"] = @1;
      }
      /* Its frame in screen points (Blender's window pixels have y up). */
      rctf r;
      ui::block_to_window_rctf(&region, &block, &r, &but.rect);
      const CGRect frame = CGRectMake(window_points.origin.x + r.xmin / scale,
                                      window_points.origin.y + (win_height - r.ymax) / scale,
                                      (r.xmax - r.xmin) / scale,
                                      (r.ymax - r.ymin) / scale);
      b[@"f"] = rect_list(frame);
      /* Inside its region's part of the window (a panel scrolled out of view is not). */
      const int cx = int((r.xmin + r.xmax) * 0.5f), cy = int((r.ymin + r.ymax) * 0.5f);
      b[@"shown"] = @(BLI_rcti_isect_pt(&region.winrct, cx, cy) ? 1 : 0);
      [buttons addObject:b];
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"area"] = area_name ? @(area_name) : @"";
    entry[@"region"] = region_name ? @(region_name) : @"";
    entry[@"name"] = ns_text(block.name);
    if (block.panel != nullptr) {
      if (block.panel->type != nullptr) {
        entry[@"panel"] = @(block.panel->type->idname);
        entry[@"label"] = @(block.panel->type->label);
        if (block.panel->type->parent != nullptr) {
          entry[@"parent"] = @(block.panel->type->parent->idname);
        }
      }
      if (block.panel->runtime && block.panel->runtime->custom_data_ptr) {
        if (const std::optional<std::string> data = RNA_path_full_struct_py(
                block.panel->runtime->custom_data_ptr))
        {
          entry[@"panel_data"] = ns_text(*data);
        }
      }
      entry[@"closed"] = @((block.panel->flag & PNL_CLOSED) ? 1 : 0);
    }
    entry[@"buttons"] = buttons;
    [out addObject:entry];
  }
}

/** Every panel and sub-panel open: a folded panel has no buttons to list. A modifier's panels
 * keep their fold in the modifier itself (`ui_expand_flag`, a bit per sub-panel). Blender lays
 * them out at its next draw. */
static void blender_ui_expand(bScreen *screen)
{
  if (G_MAIN != nullptr) {
    for (Object &ob : G_MAIN->objects) {
      for (ModifierData &md : ob.modifiers) {
        md.ui_expand_flag = short(0x7fff);
        md.layout_panel_open_flag = uint16_t(0xffff);
      }
    }
  }
  std::function<void(Panel &)> open = [&](Panel &panel) {
    panel.flag &= ~PNL_CLOSED;
    for (Panel &child : panel.children) {
      open(child);
    }
  };
  for (ScrArea &area : screen->areabase) {
    for (ARegion &region : area.regionbase) {
      for (Panel &panel : region.panels) {
        open(panel);
      }
      ED_region_tag_redraw(&region);
    }
  }
}

/* -------------------------------------------------------------------- */
/** \name F5's "blender-drawn" ledger (editors, 12-06; decision 40: "touch mode should not have any
 * blender looking windows or menus")
 *
 * `Documents/sharit_blender_drawn_request` (a token) writes `run/sharit_blender_drawn.json`: in
 * Touch, every region on screen whose drawing is Blender's own and shows. A region is left out
 * when Blender hides it (`RGN_FLAG_HIDDEN`, an empty rectangle), when the frame hides it
 * (#frame_area_hidden, #frame_region_hidden) or a native host draws it (#frame_region_native),
 * and when native views cover it: it shows where, at one of nine points over it (a 3 x 3 grid)
 * or at the middle of one of its buttons, the front window a touch would reach is Blender's own
 * (#view_at: SHARiT's overlays answer for what they cover, and pass the rest through). The 3D
 * view's main region is the scene itself and is left out; its buttons (if any) are not.
 * \{ */

static void blender_drawn_region(const wmWindow &win,
                                 const ScrArea *area,
                                 const ARegion &region,
                                 UIWindow *blender,
                                 const CGRect window_points,
                                 const CGFloat scale,
                                 NSMutableArray *out)
{
  if (region.runtime == nullptr || BLI_rcti_is_empty(&region.winrct) ||
      (region.flag & RGN_FLAG_HIDDEN) || (area && ed::sharit::frame_area_hidden(area)) ||
      (area && ed::sharit::frame_region_hidden(area, &region)) ||
      ed::sharit::frame_region_native(&region))
  {
    return;
  }
  const int win_height = WM_window_native_pixel_y(&win);
  auto to_points = [&](const float x, const float y) {
    return CGPointMake(window_points.origin.x + x / scale,
                       window_points.origin.y + (win_height - y) / scale);
  };
  auto blender_in_front = [&](const CGPoint p) {
    UIWindow *front = nil;
    view_at(p, &front);
    return front == blender;
  };
  const bool scene = area && area->spacetype == SPACE_VIEW3D &&
                     region.regiontype == RGN_TYPE_WINDOW;
  int shown = 0;
  if (!scene) {
    const rcti &r = region.winrct;
    for (int i = 0; i < 3; i++) {
      for (int j = 0; j < 3; j++) {
        const float x = r.xmin + (r.xmax - r.xmin) * (0.15f + 0.35f * i);
        const float y = r.ymin + (r.ymax - r.ymin) * (0.15f + 0.35f * j);
        shown += blender_in_front(to_points(x, y)) ? 1 : 0;
      }
    }
  }
  NSMutableArray<NSString *> *blocks = [NSMutableArray array];
  int buttons = 0;
  for (const ui::Block &block : region.runtime->uiblocks) {
    int block_shown = 0;
    for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
      const ui::Button &but = *but_ptr;
      if (but.flag & ui::UI_HIDDEN) {
        continue;
      }
      rctf rf;
      ui::block_to_window_rctf(const_cast<ARegion *>(&region), const_cast<ui::Block *>(&block),
                               &rf, &but.rect);
      const int cx = int((rf.xmin + rf.xmax) * 0.5f), cy = int((rf.ymin + rf.ymax) * 0.5f);
      if (BLI_rcti_isect_pt(&region.winrct, cx, cy) && blender_in_front(to_points(cx, cy))) {
        block_shown++;
      }
    }
    if (block_shown) {
      buttons += block_shown;
      [blocks addObject:ns_text(block.name)];
    }
  }
  if (shown == 0 && buttons == 0) {
    return;
  }
  const char *area_name = nullptr, *region_name = nullptr;
  if (area) {
    RNA_enum_identifier(rna_enum_space_type_items, area->spacetype, &area_name);
  }
  RNA_enum_identifier(rna_enum_region_type_items, region.regiontype, &region_name);
  NSMutableDictionary *entry = [NSMutableDictionary dictionary];
  entry[@"area"] = area_name ? @(area_name) : @"";
  entry[@"region"] = region_name ? @(region_name) : @"";
  entry[@"popup"] = @(area == nullptr ? 1 : 0);
  entry[@"points"] = @(shown);
  entry[@"buttons"] = @(buttons);
  entry[@"blocks"] = blocks;
  [out addObject:entry];
}

static void blender_drawn_request_read(NSString *path)
{
  NSString *token = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSMutableArray *regions = [NSMutableArray array];
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  UIWindow *blender = blender_window();
  const bool touch = ed::sharit::frame_active();
  if (touch && screen != nullptr && blender != nil) {
    const CGRect bounds = [blender convertRect:blender.bounds toWindow:nil];
    const CGFloat scale = blender.screen.scale;
    for (ScrArea &area : screen->areabase) {
      for (ARegion &region : area.regionbase) {
        blender_drawn_region(*win, &area, region, blender, bounds, scale, regions);
      }
    }
    for (ARegion &region : screen->regionbase) {
      blender_drawn_region(*win, nullptr, region, blender, bounds, scale, regions);
    }
  }
  NSDictionary *root = @{@"token" : token ?: @"", @"touch" : @(touch ? 1 : 0), @"regions" : regions};
  NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
  NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_blender_drawn.json"] atomically:YES];
}

/** \} */

/** `Documents/sharit_blender_ui_request` (its text is a token) writes Blender's own buttons to
 * `Documents/run/sharit_blender_ui.json`: the reference a test compares the native interface
 * with ("what does Blender show here?"), and where its buttons are, for a touch in Desktop
 * style. Read from the main loop (the blocks are Blender's own, between its draws). */
static void blender_ui_request_read(NSString *path)
{
  NSString *text = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSArray<NSString *> *words = [text componentsSeparatedByString:@" "];
  NSString *token = words.firstObject;
  const bool expand = words.count > 1 && [words[1] isEqualToString:@"expand"];
  NSMutableArray *blocks = [NSMutableArray array];
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  UIWindow *blender = blender_window();
  if (screen != nullptr && expand) {
    blender_ui_expand(screen);
  }
  if (screen != nullptr && blender != nil) {
    const CGRect bounds = [blender convertRect:blender.bounds toWindow:nil];
    const CGFloat scale = blender.screen.scale;
    for (ScrArea &area : screen->areabase) {
      for (ARegion &region : area.regionbase) {
        blender_ui_region(*win, &area, region, bounds, scale, blocks);
      }
    }
    for (ARegion &region : screen->regionbase) {
      blender_ui_region(*win, nullptr, region, bounds, scale, blocks);
    }
    /* The window's global areas: the top bar (Desktop's S and Menus) and the status bar. */
    for (ScrArea &area : win->global_areas.areabase) {
      if (area.global && (area.global->flag & GLOBAL_AREA_IS_HIDDEN)) {
        continue;
      }
      for (ARegion &region : area.regionbase) {
        blender_ui_region(*win, &area, region, bounds, scale, blocks);
      }
    }
  }
  /* Blender's other windows (Preferences' panel, over the main one): their blocks too, framed
   * in the panel's own place. */
  for (wmWindow *other_ptr = win; other_ptr != nullptr; other_ptr = other_ptr->next) {
    wmWindow &other = *other_ptr;
    bScreen *other_screen = WM_window_get_active_screen(&other);
    if (&other == win || other_screen == nullptr) {
      continue;
    }
    /* Its UIWindow: GHOST's other window of the same size in pixels. */
    UIWindow *uiwin = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
      if (![scene isKindOfClass:UIWindowScene.class]) {
        continue;
      }
      for (UIWindow *w in ((UIWindowScene *)scene).windows) {
        if (w != blender && [NSStringFromClass(w.class) isEqualToString:@"GHOSTUIWindow"] &&
            std::abs(w.bounds.size.width * w.screen.scale - WM_window_native_pixel_x(&other)) < 2.0 &&
            std::abs(w.bounds.size.height * w.screen.scale - WM_window_native_pixel_y(&other)) < 2.0)
        {
          uiwin = w;
        }
      }
    }
    if (uiwin == nil || uiwin.bounds.size.width < 1.0) {
      continue;
    }
    const CGRect bounds = [uiwin convertRect:uiwin.bounds toWindow:nil];
    const CGFloat scale = CGFloat(WM_window_native_pixel_x(&other)) / uiwin.bounds.size.width;
    for (ScrArea &area : other_screen->areabase) {
      for (ARegion &region : area.regionbase) {
        blender_ui_region(other, &area, region, bounds, scale, blocks);
      }
    }
    for (ARegion &region : other_screen->regionbase) {
      blender_ui_region(other, nullptr, region, bounds, scale, blocks);
    }
  }
  NSDictionary *root = @{@"token" : token ?: @"", @"blocks" : blocks};
  NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
  NSString *dir = [documents() stringByAppendingPathComponent:@"run"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_blender_ui.json"] atomically:YES];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The watcher
 * \{ */

static double g_last_request = -1.0e9;

/**
 * `Documents/sharit_pencil_request`: a token line (`id <token>`), then one line each:
 * `squeeze <phase> <x> <y>` (phase 0 began, 1 changed, 2 ended, 3 cancelled; screen points, the
 * Pencil's hover point; `squeeze <phase>` alone: no hover point), `doubletap`,
 * `setting ignore|act|system` (iPadOS's Pencil setting, made up or the system's own again).
 * They go in at the door the window's Pencil delegate uses. The answer, in
 * `run/sharit_pencil.txt`: `done <token>` and, per line, whether the pie system took it.
 */
/**
 * `Documents/sharit_objects_drop_request`: a token line (`id <token>`), then one line
 * `show|drop <x> <y> <row name>` (screen points; the name may hold spaces). The sculpt rail's
 * Objects panel holds that row at the point and shows what a drop there would do; `drop` lets it
 * go there. UIKit's lift is the bench's made touch; after it a drag session follows the system's
 * own touches only, so this stands in for carrying the row. The answer, in
 * `run/sharit_objects_drop.txt`: `done <token> <what the panel showed: line <row>|line end|into
 * <folder>|combine <object>|none|nopanel>`.
 */
static void objects_drop_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  std::string what = "nopanel";
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
  {
    NSArray<NSString *> *w = [line componentsSeparatedByString:@" "];
    if (w.count >= 2 && [w[0] isEqualToString:@"id"]) {
      token = w[1];
    }
    else if (w.count >= 4 && ([w[0] isEqualToString:@"show"] || [w[0] isEqualToString:@"drop"])) {
      NSString *name = [[w subarrayWithRange:NSMakeRange(3, w.count - 3)] componentsJoinedByString:@" "];
      const std::string shown = sculpt_objects_dev_drop(
          name.UTF8String, w[1].doubleValue, w[2].doubleValue, [w[0] isEqualToString:@"drop"]);
      what = shown.empty() ? "nopanel" : shown;
    }
  }
  write_answer(@"sharit_objects_drop.txt",
               [NSString stringWithFormat:@"done %@ %s\n", token, what.c_str()]);
}

static void pencil_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  NSMutableString *taken = [NSMutableString string];
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
  {
    NSArray<NSString *> *w = [[line stringByTrimmingCharactersInSet:NSCharacterSet
                                                                        .whitespaceCharacterSet]
        componentsSeparatedByString:@" "];
    if (w.count == 0 || w[0].length == 0) {
      continue;
    }
    if ([w[0] isEqualToString:@"id"] && w.count > 1) {
      token = w[1];
    }
    else if ([w[0] isEqualToString:@"squeeze"] && w.count > 1) {
      const bool has_point = w.count >= 4;
      const CGPoint point = has_point ? CGPointMake(w[2].doubleValue, w[3].doubleValue) :
                                        CGPointZero;
      [taken appendString:GHOST_iosPencilBarrelSqueeze(point, has_point, w[1].intValue) ? @" 1" :
                                                                                         @" 0"];
    }
    else if ([w[0] isEqualToString:@"doubletap"]) {
      [taken appendString:GHOST_iosPencilBarrelDoubleTap() ? @" 1" : @" 0"];
    }
    else if ([w[0] isEqualToString:@"setting"] && w.count > 1) {
      GHOST_iosPencilSettingBench([w[1] isEqualToString:@"ignore"] ? 1 :
                                  [w[1] isEqualToString:@"act"]    ? 0 :
                                                                     -1);
    }
  }
  write_answer(@"sharit_pencil.txt", [NSString stringWithFormat:@"done %@%@\n", token, taken]);
}

/**
 * `Documents/sharit_gamepad_request`: `id <token>`, then `off` (no made-up controller: the real
 * one, if any) or `pad <buttons> <lx> <ly> <rx> <ry> <lt> <rt>` (the #GHOST_TGamepadButton bits
 * held, the sticks -1..1 with up and right positive, the triggers 0..1), and `power <byte>` its
 * battery as a Switch 2 Joy-Con's "Power Info" byte (-1: none read; it stays across `pad`). The
 * state stays until the next request. The answer, in `run/sharit_gamepad.txt`: `done <token>`.
 */
static void gamepad_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
  {
    NSArray<NSString *> *w = [[line stringByTrimmingCharactersInSet:NSCharacterSet
                                                                        .whitespaceCharacterSet]
        componentsSeparatedByString:@" "];
    if (w.count == 0 || w[0].length == 0) {
      continue;
    }
    float axes[6] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
    if ([w[0] isEqualToString:@"id"] && w.count > 1) {
      token = w[1];
    }
    else if ([w[0] isEqualToString:@"off"]) {
      GHOST_iosBenchGamepadSet(0, 0, axes);
      GHOST_iosBenchGamepadPower(-1);
      GHOST_iosBenchGamepadBattery(-1.0f, -1);
    }
    else if ([w[0] isEqualToString:@"battery"] && w.count >= 3) {
      /* A controller iPadOS knows: its battery level 0..1 (-1: it reports none) and state (-1
       * unknown, 0 on battery, 1 charging, 2 full). */
      GHOST_iosBenchGamepadBattery(w[1].floatValue, w[2].intValue);
    }
    else if ([w[0] isEqualToString:@"power"] && w.count >= 2) {
      GHOST_iosBenchGamepadPower(w[1].intValue);
    }
    else if ([w[0] isEqualToString:@"pad"] && w.count >= 8) {
      for (int i = 0; i < 6; i++) {
        axes[i] = w[2 + i].floatValue;
      }
      GHOST_iosBenchGamepadSet(1, uint32_t(w[1].longLongValue), axes);
    }
  }
  write_answer(@"sharit_gamepad.txt", [NSString stringWithFormat:@"done %@\n", token]);
}

/**
 * `Documents/sharit_keyboard_request` (editors, 12-08): hardware keys, as UIKit gives them
 * (`GHOST_iosBenchKey`): `id <token>`, then lines `down|up <usage> <flags> <text> <ignoring>`, the
 * key's HID usage and #UIKeyModifierFlags in decimal, its text with and without the modifiers in
 * UTF-8 hex (`-`: none). All lines at once, in order (the bench waits between requests for a held
 * key). The answer, in `run/sharit_keyboard.txt`: `done <token>` and per line 1 (Blender took it)
 * or 0 (a text field typed it, or not Blender's keys).
 */
static NSString *hex_text(NSString *hex)
{
  if ([hex isEqualToString:@"-"]) {
    return @"";
  }
  NSMutableData *data = [NSMutableData data];
  for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
    const uint8_t byte = uint8_t(strtol([hex substringWithRange:NSMakeRange(i, 2)].UTF8String,
                                        nullptr, 16));
    [data appendBytes:&byte length:1];
  }
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static void keyboard_request_read(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  NSString *token = @"";
  NSMutableString *taken = [NSMutableString string];
  for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
  {
    NSArray<NSString *> *w = [[line stringByTrimmingCharactersInSet:NSCharacterSet
                                                                        .whitespaceCharacterSet]
        componentsSeparatedByString:@" "];
    if (w.count == 0 || w[0].length == 0) {
      continue;
    }
    if ([w[0] isEqualToString:@"id"] && w.count > 1) {
      token = w[1];
    }
    else if (([w[0] isEqualToString:@"down"] || [w[0] isEqualToString:@"up"]) && w.count >= 5) {
      const bool took = GHOST_iosBenchKey(w[1].integerValue,
                                          hex_text(w[3]).UTF8String,
                                          hex_text(w[4]).UTF8String,
                                          w[2].integerValue,
                                          [w[0] isEqualToString:@"down"]);
      [taken appendString:took ? @" 1" : @" 0"];
    }
  }
  write_answer(@"sharit_keyboard.txt", [NSString stringWithFormat:@"done %@%@\n", token, taken]);
}

static MTKView *metal_view_in(UIView *view)
{
  if ([view isKindOfClass:MTKView.class]) {
    return (MTKView *)view;
  }
  for (UIView *sub in view.subviews) {
    if (MTKView *found = metal_view_in(sub)) {
      return found;
    }
  }
  return nil;
}

/** When Blender's loop last ran (#dev_bench_tick is called in it), and how many of its turns
 * were not started by #mac_background_frames. */
static double g_loop_time = 0.0;
static uint64_t g_loop_turns_own = 0;
static bool g_driven_frame = false;

/**
 * On the Mac the bench app is an iPad app in a window. When that window is out of sight (another
 * desktop, a full-screen app before it, minimized, the app hidden) macOS can make it a background
 * app: the Metal view pauses itself, and Blender's main loop, which runs in that view's frames,
 * stops. The app is alive and answers nothing: every test "hangs" for as long as somebody uses
 * the Mac that way (11-29: two integration runs lost, and very likely the one "freeze" of that
 * morning; `hang_backtrace.log` said "view paused 1, app state 2"). So when the loop has not run
 * for a quarter of a second, the frames are run from the bench's own timer, 60 a second at most,
 * until the view's own frames come again; and macOS is told the process does work somebody
 * waits for, so it does not slow the timer down (App Nap). Never on an iPad, where an app in the
 * background must stop.
 */
/**
 * The three bench copies (master, interface, editors: bundle ids ending in "", "bench2",
 * "bench3") run at the same time, each in a window of the iPad's size, larger than the Mac's
 * screen. Opened at the same place, the last one launched covers the others whole; macOS then
 * makes those background apps and UIKit holds their sheets back (11-30: the Save test failed
 * that way in two integration runs). So each copy puts its window a step down and right of the
 * one before: a strip of every window stays in sight (the window of copy n is the only one
 * reaching right of copy n-1's and above copy n+1's). Once, a few seconds after launch.
 */
static void mac_place_window()
{
  static bool placed = false;
  static double first_look = 0.0;
  if (placed) {
    return;
  }
  const double now = CACurrentMediaTime();
  if (first_look == 0.0) {
    first_look = now;
  }
  if (now - first_look < 1.0) {
    return; /* (The scene settles first.) */
  }
  placed = true;
  NSString *bundle = NSBundle.mainBundle.bundleIdentifier ?: @"";
  const int copy = [bundle hasSuffix:@"bench3"] ? 2 : [bundle hasSuffix:@"bench2"] ? 1 : 0;
  UIWindowScene *scene = nil;
  for (UIWindow *w in shown_windows()) {
    if (metal_view_in(w) != nil) {
      scene = w.windowScene;
      break;
    }
  }
  if (scene == nil) {
    placed = false;
    return;
  }
  const CGSize size = scene.coordinateSpace.bounds.size;
  UIWindowSceneGeometryPreferencesMac *prefs = [[UIWindowSceneGeometryPreferencesMac alloc]
      initWithSystemFrame:CGRectMake(80.0 * copy, 40.0 + 40.0 * copy, size.width, size.height)];
  [scene requestGeometryUpdateWithPreferences:prefs
                                 errorHandler:^(NSError *error) {
                                   NSLog(@"SHARiT bench: window not placed: %@", error);
                                 }];
}

static void mac_background_frames()
{
  if (!NSProcessInfo.processInfo.isiOSAppOnMac) {
    return;
  }
  mac_place_window();
  static id<NSObject> activity = nil;
  if (activity == nil) {
    activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:(NSActivityUserInitiatedAllowingIdleSystemSleep |
                                  NSActivityLatencyCritical)
                          reason:@"SHARiT test bench"];
  }
  if (g_driven_frame || g_loop_time == 0.0) {
    return; /* (Inside a frame of ours, a run loop turned; or the loop has not started yet.) */
  }
  if (GHOST_iosLoopAsleep()) {
    return; /* (Stopped on purpose, F7 step 4: not a stalled view.) */
  }
  static bool driving = false;
  static int stale = 0;
  static uint64_t turns_at_start = 0;
  const double since = CACurrentMediaTime() - g_loop_time;
  if (!driving) {
    /* (Three looks in a row: one long turn of the loop alone is not a stop.) */
    stale = since > 0.25 ? stale + 1 : 0;
    if (stale < 3) {
      return;
    }
    stale = 0;
    driving = true;
    turns_at_start = g_loop_turns_own;
  }
  else if (g_loop_turns_own != turns_at_start) {
    driving = false; /* The view's own frames are back. */
    return;
  }
  if (since < 1.0 / 60.0) {
    return;
  }
  static __weak MTKView *view = nil;
  if (view == nil) {
    for (UIWindow *w in shown_windows()) {
      if (MTKView *found = metal_view_in(w)) {
        view = found;
        break;
      }
    }
  }
  MTKView *v = view;
  if (v == nil) {
    return;
  }
  g_driven_frame = true;
  [v draw];
  g_driven_frame = false;
}

/** F7 step 4: while the main loop is stopped, a test's Python request (`Documents/run/*.py`, run
 * by a turn of the loop) wakes it. (Touch scripts and the other requests are read here, on this
 * timer, and their touches wake the loop themselves.) */
static void wake_for_python_requests()
{
  static double next_look = 0.0;
  const double now = CACurrentMediaTime();
  if (now < next_look || !GHOST_iosLoopAsleep()) {
    return;
  }
  next_look = now + 1.0 / 60.0;
  const std::string dir = documents_dir() + "/run";
  if (DIR *d = opendir(dir.c_str())) {
    bool found = false;
    while (dirent *entry = readdir(d)) {
      const size_t n = strlen(entry->d_name);
      if (entry->d_type == DT_REG && n > 3 && strcmp(entry->d_name + n - 3, ".py") == 0) {
        found = true;
        break;
      }
    }
    closedir(d);
    if (found) {
      GHOST_iosPerfWake();
    }
  }
}

static void watcher_tick()
{
  wake_for_python_requests();
  if (g_recording) {
    g_last_request = CACurrentMediaTime();
    record_sample();
  }
  else {
    static double next_record_look = 0.0;
    const double now = CACurrentMediaTime();
    if (now >= next_record_look) {
      next_record_look = now + (now - g_last_request < 60.0 ? 0.02 : 0.5);
      const std::string record = documents_dir() + "/sharit_record_request";
      if (access(record.c_str(), F_OK) == 0) {
        g_last_request = now;
        record_request_read([NSString stringWithUTF8String:record.c_str()]);
      }
    }
  }
  if (g_playing) {
    g_last_request = CACurrentMediaTime();
    play_step();
    return;
  }
  /* Two `access` calls a twentieth of a second while the bench is in use, twice a second
   * otherwise. */
  static double next_look = 0.0;
  const double now = CACurrentMediaTime();
  if (now < next_look) {
    return;
  }
  next_look = now + (now - g_last_request < 60.0 ? 0.02 : 0.5);
  const std::string docs = documents_dir();
  const std::string touch = docs + "/sharit_touch_request";
  const std::string views = docs + "/sharit_views_request";
  if (access(views.c_str(), F_OK) == 0) {
    g_last_request = now;
    views_request_read([NSString stringWithUTF8String:views.c_str()]);
  }
  if (access(touch.c_str(), F_OK) == 0) {
    g_last_request = now;
    touch_request_read([NSString stringWithUTF8String:touch.c_str()]);
  }
  const std::string hover = docs + "/sharit_hover_request";
  if (access(hover.c_str(), F_OK) == 0) {
    g_last_request = now;
    hover_request_read([NSString stringWithUTF8String:hover.c_str()]);
  }
  const std::string look = docs + "/sharit_look_request";
  if (access(look.c_str(), F_OK) == 0) {
    g_last_request = now;
    look_request_read([NSString stringWithUTF8String:look.c_str()]);
  }
  const std::string menu = docs + "/sharit_menu_request";
  if (access(menu.c_str(), F_OK) == 0) {
    g_last_request = now;
    menu_request_read([NSString stringWithUTF8String:menu.c_str()]);
  }
  const std::string objects_drop = docs + "/sharit_objects_drop_request";
  if (access(objects_drop.c_str(), F_OK) == 0) {
    g_last_request = now;
    objects_drop_request_read([NSString stringWithUTF8String:objects_drop.c_str()]);
  }
  const std::string pencil = docs + "/sharit_pencil_request";
  if (access(pencil.c_str(), F_OK) == 0) {
    g_last_request = now;
    pencil_request_read([NSString stringWithUTF8String:pencil.c_str()]);
  }
  const std::string gamepad = docs + "/sharit_gamepad_request";
  if (access(gamepad.c_str(), F_OK) == 0) {
    g_last_request = now;
    gamepad_request_read([NSString stringWithUTF8String:gamepad.c_str()]);
  }
  const std::string keyboard = docs + "/sharit_keyboard_request";
  if (access(keyboard.c_str(), F_OK) == 0) {
    g_last_request = now;
    keyboard_request_read([NSString stringWithUTF8String:keyboard.c_str()]);
  }
}

bool dev_bench_tick()
{
  g_loop_time = CACurrentMediaTime();
  if (!g_driven_frame) {
    g_loop_turns_own++;
  }
  /* Blender's own interface is read here, in Blender's turn of the loop (not from the timer:
   * its blocks are Blender's own). */
  static double next_look = 0.0;
  const double now = CACurrentMediaTime();
  if (now >= next_look) {
    next_look = now + (now - g_last_request < 60.0 ? 0.02 : 0.5);
    const std::string request = documents_dir() + "/sharit_blender_ui_request";
    if (access(request.c_str(), F_OK) == 0) {
      g_last_request = now;
      blender_ui_request_read([NSString stringWithUTF8String:request.c_str()]);
    }
    /* (F5, 12-06) The blender-drawn ledger: what of Blender's own drawing shows in Touch. */
    const std::string drawn = documents_dir() + "/sharit_blender_drawn_request";
    if (access(drawn.c_str(), F_OK) == 0) {
      g_last_request = now;
      blender_drawn_request_read([NSString stringWithUTF8String:drawn.c_str()]);
    }
  }
  static bool started = false;
  if (!started) {
    started = true;
    /* Its own timer, in every run-loop mode: a script's timing does not hang on Blender's
     * redraws, and a touch being tracked does not stop the next sample. */
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / 120.0
                                            repeats:YES
                                              block:^(NSTimer *) {
                                                mac_background_frames();
                                                watcher_tick();
                                              }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  }
  return CACurrentMediaTime() - g_last_request < 60.0;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name A link opened, recorded (`_sharit_frame.open_url_record`)
 *
 * A test of a link (Preferences > Donate, `wm.url_open`) checks that the link reaches
 * `-[UIApplication openURL:options:completionHandler:]` without leaving the app: while the
 * recorder is on, that method only records the link and answers "not opened". A native block
 * (`imp_implementationWithBlock`): a Python callback (ctypes) cannot be called in the app.
 * \{ */

static IMP g_open_url_original = nullptr;
static NSMutableArray<NSString *> *g_open_url_seen = nil;

}  // namespace blender::ed::sharit

extern "C" void SHARIT_bench_open_url_record(const bool on)
{
  using namespace blender::ed::sharit;
  Method method = class_getInstanceMethod(UIApplication.class,
                                          @selector(openURL:options:completionHandler:));
  if (method == nullptr) {
    return;
  }
  if (on) {
    g_open_url_seen = [NSMutableArray array];
    if (g_open_url_original == nullptr) {
      IMP recorder = imp_implementationWithBlock(
          ^(UIApplication * /*app*/, NSURL *url, NSDictionary * /*options*/,
            void (^completion)(BOOL)) {
            [g_open_url_seen addObject:url.absoluteString ?: @""];
            if (completion) {
              completion(NO);
            }
          });
      g_open_url_original = method_setImplementation(method, recorder);
    }
  }
  else if (g_open_url_original != nullptr) {
    IMP recorder = method_setImplementation(method, g_open_url_original);
    imp_removeBlock(recorder);
    g_open_url_original = nullptr;
  }
}

extern "C" void SHARIT_bench_open_url_recorded(void (*each)(const char *url, void *user),
                                               void *user)
{
  for (NSString *url in blender::ed::sharit::g_open_url_seen) {
    each(url.UTF8String, user);
  }
}

namespace blender::ed::sharit {

/** \} */

}  // namespace blender::ed::sharit

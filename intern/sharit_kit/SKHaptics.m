/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKHaptics.h"

#import <QuartzCore/QuartzCore.h>

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static SKHapticHandler g_handler = nil;
static SKHapticHandler g_observer = nil;
static BOOL g_enabled = YES;
static CFTimeInterval g_last_tick = 0.0;

@implementation SKHaptics

+ (SKHapticHandler)handler
{
  return g_handler;
}
+ (void)setHandler:(SKHapticHandler)handler
{
  g_handler = [handler copy];
}
+ (SKHapticHandler)observer
{
  return g_observer;
}
+ (void)setObserver:(SKHapticHandler)observer
{
  g_observer = [observer copy];
}
+ (BOOL)enabled
{
  return g_enabled;
}
+ (void)setEnabled:(BOOL)enabled
{
  g_enabled = enabled;
}

+ (NSString *)nameOfEvent:(SKHapticEvent)event
{
  switch (event) {
    case SKHapticEventSelection:
      return @"selection";
    case SKHapticEventAlignment:
      return @"alignment";
    case SKHapticEventLimit:
      return @"limit";
    case SKHapticEventPickUp:
      return @"pick up";
    case SKHapticEventDrop:
      return @"drop";
    case SKHapticEventError:
      return @"error";
    case SKHapticEventSuccess:
      return @"success";
  }
  return @"?";
}

+ (void)play:(SKHapticEvent)event inView:(UIView *)view at:(CGPoint)location
{
  if (!g_enabled || view == nil) {
    return;
  }
  /* Ticks during a drag: at most one every 80 ms. */
  if (event == SKHapticEventAlignment || event == SKHapticEventLimit) {
    const CFTimeInterval now = CACurrentMediaTime();
    if (now - g_last_tick < 0.08) {
      return;
    }
    g_last_tick = now;
  }

  if (g_handler) {
    g_handler(event, view, location);
  }
  else if (@available(iOS 17.5, *)) {
    switch (event) {
      case SKHapticEventSelection:
        [[UISelectionFeedbackGenerator feedbackGeneratorForView:view]
            selectionChangedAtLocation:location];
        break;
      case SKHapticEventAlignment:
        [[UICanvasFeedbackGenerator feedbackGeneratorForView:view]
            alignmentOccurredAtLocation:location];
        break;
      case SKHapticEventLimit:
        [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleLight
                                                       forView:view]
            impactOccurredAtLocation:location];
        break;
      case SKHapticEventPickUp:
        [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleMedium
                                                       forView:view]
            impactOccurredAtLocation:location];
        break;
      case SKHapticEventDrop:
        [[UICanvasFeedbackGenerator feedbackGeneratorForView:view]
            pathCompletedAtLocation:location];
        break;
      case SKHapticEventError:
        [[UINotificationFeedbackGenerator feedbackGeneratorForView:view]
            notificationOccurred:UINotificationFeedbackTypeError
                      atLocation:location];
        break;
      case SKHapticEventSuccess:
        [[UINotificationFeedbackGenerator feedbackGeneratorForView:view]
            notificationOccurred:UINotificationFeedbackTypeSuccess
                      atLocation:location];
        break;
    }
  }
  if (g_observer) {
    g_observer(event, view, location);
  }
}

@end

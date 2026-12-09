/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Color ramp (`ColorBand`, interface_drawing.md section 4 kind 3): Blender's `draw_but_COLORBAND`
 * and `do_but_COLORBAND`, with a model a host binds to a `ColorRamp` (stops, active stop,
 * interpolation, color mode, hue interpolation). Evaluation is `BKE_colorband_evaluate` ported
 * exactly (linear, ease, B-spline, cardinal, constant; RGB, HSV and HSL blending).
 *
 * Touch: tap a stop to make it active; drag it to move it (clamped 0–1, limit haptic at the
 * ends; Shift moves at 0.1×, Ctrl snaps to 0.05); hold on empty track adds a stop there (Ctrl+tap
 * too, as Blender's Ctrl+click); hold on a stop opens the menu (delete, flip, distribute, reset).
 * Every change sends `EditingDidBegin`, `ValueChanged` (also during a drag) and `EditingDidEnd`;
 * the active stop changing sends `ValueChanged` too.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/** Blender's `COLBAND_INTERP_*` (same values). */
typedef NS_ENUM(NSInteger, SKColorRampInterpolation) {
  SKColorRampInterpolationLinear = 0,
  SKColorRampInterpolationEase = 1,
  SKColorRampInterpolationBSpline = 2,
  SKColorRampInterpolationCardinal = 3,
  SKColorRampInterpolationConstant = 4,
};

/** Blender's `COLBAND_BLEND_*`. */
typedef NS_ENUM(NSInteger, SKColorRampColorMode) {
  SKColorRampColorModeRGB = 0,
  SKColorRampColorModeHSV = 1,
  SKColorRampColorModeHSL = 2,
};

/** Blender's `COLBAND_HUE_*`. */
typedef NS_ENUM(NSInteger, SKColorRampHueInterpolation) {
  SKColorRampHueNear = 0,
  SKColorRampHueFar = 1,
  SKColorRampHueClockwise = 2,
  SKColorRampHueCounterClockwise = 3,
};

/** One stop (immutable; the model replaces stops when they change). */
@interface SKColorRampStop : NSObject
+ (instancetype)stopWithPosition:(CGFloat)position color:(UIColor *)color;
+ (instancetype)stopWithPosition:(CGFloat)position
                             red:(CGFloat)red
                           green:(CGFloat)green
                            blue:(CGFloat)blue
                           alpha:(CGFloat)alpha;
@property(nonatomic, readonly) CGFloat position;
@property(nonatomic, readonly) CGFloat red, green, blue, alpha;
@property(nonatomic, readonly) UIColor *color;
@end

/** Posted (object: the model) after any change. */
extern NSNotificationName const SKColorRampModelDidChangeNotification;

@interface SKColorRampModel : NSObject

/** Blender's default ramp: black at 0, white at 1, both opaque. */
- (instancetype)init;

/** Sorted by position (setting sorts; the active index follows its stop). */
@property(nonatomic, copy) NSArray<SKColorRampStop *> *stops;
@property(nonatomic) NSInteger activeIndex;
@property(nonatomic, readonly, nullable) SKColorRampStop *activeStop;
@property(nonatomic) SKColorRampInterpolation interpolation;
@property(nonatomic) SKColorRampColorMode colorMode;
@property(nonatomic) SKColorRampHueInterpolation hueInterpolation;

/** Blender's `MAXCOLORBAND`: 32. */
@property(class, nonatomic, readonly) NSInteger maximumStops;

/** `BKE_colorband_element_add`: a stop with the ramp's color there; it becomes active.
 * Returns its index, or -1 when the ramp is full. */
- (NSInteger)addStopAtPosition:(CGFloat)position;
/** `BKE_colorband_element_remove`: NO when it is the last stop. */
- (BOOL)removeStopAtIndex:(NSInteger)index;
/** Moves a stop (clamped 0–1) and re-sorts; returns its new index. */
- (NSInteger)moveStopAtIndex:(NSInteger)index toPosition:(CGFloat)position;
- (void)setColor:(UIColor *)color forStopAtIndex:(NSInteger)index;

/** Blender's ramp specials: Flip Color Ramp, Distribute Stops from Left / Evenly, Reset. */
- (void)flip;
- (void)distributeFromLeft;
- (void)distributeEvenly;
- (void)reset;

/** `BKE_colorband_evaluate`. */
- (void)evaluateAt:(CGFloat)position rgba:(CGFloat[_Nonnull 4])r_rgba;
- (UIColor *)colorAt:(CGFloat)position;

@end

@interface SKColorRamp : SKControl

/** The ramp shown and edited (a new default model when not set). */
@property(nonatomic, strong) SKColorRampModel *model;

/** The ramp's own menu items for the stop under `point` (or the whole ramp when `point` is
 * not on a stop), for merging into a host's #contextMenuProvider. */
- (NSArray<UIMenuElement *> *)rampMenuElementsAtPoint:(CGPoint)point;

@end

NS_ASSUME_NONNULL_END

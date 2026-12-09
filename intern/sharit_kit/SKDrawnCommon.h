/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Shared helpers for the own-drawn kinds (Part B): color math (Blender's HSV and HSL), the
 * transparency checkerboard, bitmap creation, the canvas unit that follows density and pinch
 * scale, and a block-driven accessibility element for the items inside a canvas.
 *
 * Colors: every own-drawn view draws its color content in the display's sRGB as given. Blender's
 * color management (scene linear → display, the perceptual picker space) is the host's job: it
 * converts before handing values in and after reading them out.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/* -------------------------------------------------------------------- */
/* Color math (same formulas as `BLI_math_color`). All values 0–1, hue wraps. */

void SKHSVToRGB(CGFloat h, CGFloat s, CGFloat v, CGFloat *r_r, CGFloat *r_g, CGFloat *r_b);
void SKRGBToHSV(CGFloat r, CGFloat g, CGFloat b, CGFloat *r_h, CGFloat *r_s, CGFloat *r_v);
void SKHSLToRGB(CGFloat h, CGFloat s, CGFloat l, CGFloat *r_r, CGFloat *r_g, CGFloat *r_b);
void SKRGBToHSL(CGFloat r, CGFloat g, CGFloat b, CGFloat *r_h, CGFloat *r_s, CGFloat *r_l);

/** sRGB components of any color (extended range kept), alpha in `rgba[3]`. */
void SKColorGetRGBA(UIColor *color, CGFloat rgba[_Nonnull 4]);
/** Rec. 709 luma of display sRGB values. */
CGFloat SKLuma(CGFloat r, CGFloat g, CGFloat b);
/** "R 0.800, G 0.200, B 0.100[, A 0.50], hex CC331A" for VoiceOver. */
NSString *SKColorAccessibilityValue(UIColor *color, BOOL with_alpha);
/** "CC331A". */
NSString *SKColorHexString(UIColor *color);

/* -------------------------------------------------------------------- */
/* Drawing. */

/** Blender's transparency checkerboard (`UI_ALPHA_CHECKER_DARK/LIGHT`, 100 and 160). */
void SKDrawCheckerboard(CGContextRef ctx, CGRect rect, CGFloat cell);

/** A device RGB bitmap of `width` × `height` pixels filled by `fill` (premultiplied RGBA8,
 * rows top to bottom). Returns NULL on failure; the caller releases. */
CGImageRef _Nullable SKCreateImage(size_t width,
                                   size_t height,
                                   void (^fill)(uint8_t *pixels, size_t bytes_per_row))
    CF_RETURNS_RETAINED;

/** The sRGB color space shared by the drawn kinds. */
CGColorSpaceRef SKDrawnColorSpace(void);

/** Canvas unit: 1.0 at Balanced density and scale 1. Point sizes, handle radii and line widths
 * inside canvases multiply by this, so they follow density and pinch scale. */
CGFloat SKDrawnUnit(UITraitCollection *traits);

/** Clamp helper. */
static inline CGFloat SKClamp(CGFloat v, CGFloat lo, CGFloat hi)
{
  return v < lo ? lo : (v > hi ? hi : v);
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

/**
 * One item inside an own-drawn canvas (a ramp stop, a curve point, the hue of a wheel). Its frame
 * comes from `frameProvider` in the container's coordinates, so it follows layout and zoom. When
 * `onIncrement` is set it is adjustable.
 */
@interface SKDrawnAXElement : UIAccessibilityElement
@property(nonatomic, nullable, copy) CGRect (^frameProvider)(void);
@property(nonatomic, nullable, copy) NSString *_Nullable (^valueProvider)(void);
@property(nonatomic, nullable, copy) void (^onIncrement)(void);
@property(nonatomic, nullable, copy) void (^onDecrement)(void);
@property(nonatomic, nullable, copy) BOOL (^onActivate)(void);
@end

/* -------------------------------------------------------------------- */
/* Context menus over canvas items. */

/**
 * SKControl's context-menu delegate method (implemented in SKControl.m). A canvas overrides it to
 * show its own menu only over its items (a ramp stop, a curve point) and to remember where the
 * menu was asked for, then calls super.
 */
@interface SKControl (SKDrawnMenu)
- (nullable UIContextMenuConfiguration *)contextMenuInteraction:
                                             (UIContextMenuInteraction *)interaction
                                 configurationForMenuAtLocation:(CGPoint)location;
@end

NS_ASSUME_NONNULL_END

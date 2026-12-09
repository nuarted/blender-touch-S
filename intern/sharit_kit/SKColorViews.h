/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The color kinds (interface_drawing.md section 4, kinds 1, 2 and 14):
 *  - #SKColorWheel: Blender's `HsvCircle` (`draw_but_HSVCIRCLE`, `do_but_HSVCIRCLE`).
 *  - #SKColorSquare: the `HsvCube` canvases (`GRAD_SV`, `GRAD_HS`, `GRAD_HV`).
 *  - #SKColorStrip: the `HsvCube` strips (`GRAD_H`, `GRAD_S`, `GRAD_V`, the vertical `GRAD_V_ALT`
 *    and `GRAD_L_ALT`), plus an alpha strip.
 *  - #SKColorSwatch: the `Color` button (`widget_swatch`, `do_but_COLOR`).
 *
 * Values are Blender's picker values (`ColorPicker.hsv_perceptual`), 0–1, drawn in the display's
 * sRGB as given; converting to and from scene linear is the host's job.
 *
 * Interaction (as Blender): touch down sets the value under the finger, dragging follows it.
 * Shift (puck or keyboard) drags relative at 0.05 × the finger's motion, Ctrl snaps the hue to
 * 12 steps (Ctrl+Shift: 24) with an alignment haptic. Events: `EditingDidBegin` on touch down,
 * `ValueChanged` while the value changes, `EditingDidEnd` on lift, #SKControlEventEditingCancelled
 * (value restored) when the system cancels the touch. Pick-up and drop haptics around a drag.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/* -------------------------------------------------------------------- */
/* Color wheel (`HsvCircle`). */

/**
 * Hue/saturation disc: hue around (red at the bottom, increasing clockwise, as Blender), saturation
 * from the center out, shaded by `value`. VoiceOver: two adjustable items, Hue and Saturation.
 */
@interface SKColorWheel : SKControl
@property(nonatomic) CGFloat hue, saturation, value; /* 0–1; value shades the disc. */

/** Blender's `use_color_cubic`: saturation grows cubically from the center (finer near white). */
@property(nonatomic) BOOL cubicSaturation;
/** Blender's `use_color_lock`: the disc is drawn at full value whatever `value` is. */
@property(nonatomic) BOOL lockValue;

/** Sets all three at once (one redraw, no events). */
- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value;
/** The current color (display sRGB). */
@property(nonatomic, readonly) UIColor *color;
@end

/* -------------------------------------------------------------------- */
/* Color square (`HsvCube` canvases). */

typedef NS_ENUM(NSInteger, SKColorSquareKind) {
  /** Saturation across, value up (`GRAD_SV`; the square picker type). */
  SKColorSquareSV = 0,
  /** Hue across, saturation up (`GRAD_HS`). */
  SKColorSquareHS = 1,
  /** Hue across, value up (`GRAD_HV`). */
  SKColorSquareHV = 2,
};

@interface SKColorSquare : SKControl
@property(nonatomic) SKColorSquareKind kind;
@property(nonatomic) CGFloat hue, saturation, value;
- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value;
@property(nonatomic, readonly) UIColor *color;
@end

/* -------------------------------------------------------------------- */
/* Color strips (`HsvCube` strips). */

typedef NS_ENUM(NSInteger, SKColorStripKind) {
  SKColorStripValue,      /* Vertical: `GRAD_V_ALT` (grey, range 0–#valueMax); across: `GRAD_V`. */
  SKColorStripLightness,  /* `GRAD_L_ALT`: the triple is HSL, `value` holds lightness. */
  SKColorStripHue,        /* `GRAD_H`. */
  SKColorStripSaturation, /* `GRAD_S`. */
  SKColorStripAlpha,      /* The color over the checkerboard, transparent to opaque. */
};

/**
 * A strip for one component. Note: `alpha` is the color's alpha (the contract's name) and shadows
 * UIView's opacity on this class; fade a strip with `layer.opacity` instead.
 */
@interface SKColorStrip : SKControl
@property(nonatomic) SKColorStripKind kind;
@property(nonatomic) CGFloat hue, saturation, value;
/** The color's alpha (0–1); not the view's opacity. */
@property(nonatomic) CGFloat colorAlpha;
@property(nonatomic, getter=isVertical) BOOL vertical;

/** Upper end of the value strip (Blender's `softmax`, above 1 for HDR colors). Default 1. */
@property(nonatomic) CGFloat valueMax;
- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value;
/** The component this strip edits (hue, saturation, value/lightness or alpha). */
@property(nonatomic) CGFloat stripValue;
@end

/* -------------------------------------------------------------------- */
/* Color swatch (`Color`). */

/**
 * Color well. Tap sends `PrimaryActionTriggered` (the host opens the picker); hold then drag
 * drags the color out (a `UIColor` item), and a color dropped on it is taken (`EditingDidBegin`,
 * `ValueChanged`, `EditingDidEnd`). Long press opens #contextMenuProvider, which defaults to Copy
 * and Paste Color. Property states draw Blender's 3 pt state border.
 */
@interface SKColorSwatch : SKControl         /* Color well; tap sends PrimaryActionTriggered. */
@property(nonatomic, copy) UIColor *color;
@property(nonatomic) BOOL showsAlpha;        /* Checkerboard behind, alpha half. */

/** Palette color that is the palette's active one: Blender's corner triangle. */
@property(nonatomic, getter=isPaletteActive) BOOL paletteActive;
/** Drag out and drop in (default YES both). */
@property(nonatomic) BOOL allowsDrag;
@property(nonatomic) BOOL allowsDrop;
/** Copy Color / Paste Color, for merging into a host's own context menu. */
- (NSArray<UIMenuElement *> *)colorMenuElements;
@end

/* -------------------------------------------------------------------- */
/* Inline color picker (`template_color_picker`). */

/**
 * Blender's color wheel in a panel (`template_color_picker`, value slider on): the hue and
 * saturation wheel with a value strip beside it, above the color's row (#swatch: a tap opens the
 * full picker, whose RGB, HSV and Hex modes give the values). The wheel and strip edit the
 * color: `EditingDidBegin`, `ValueChanged` while dragging, `EditingDidEnd`. The host reads
 * #getRed:green:blue: and writes it to the property, as the swatch's own edits do.
 */
@interface SKInlineColorPicker : SKControl
- (instancetype)initWithSwatch:(SKColorSwatch *)swatch;
@property(nonatomic, readonly) SKColorSwatch *swatch;
/** The value strip's top (the property's soft maximum: 2 for lift, gamma and gain). */
@property(nonatomic) CGFloat valueMax;
/** Blender's `cubic`: saturation grows cubically from the center. */
@property(nonatomic) BOOL cubicSaturation;
/** Blender's `lock_luminosity`: a hue or saturation change keeps the color's length (as Blender
 * keeps it: the RGB vector's length). */
@property(nonatomic) BOOL lockLuminosity;
/** True while a finger edits the wheel or the strip (the host leaves the color alone then). */
@property(nonatomic, readonly, getter=isEditingColor) BOOL editingColor;
/** The color from Blender (no events): RGB, possibly above 1. Grey keeps the last hue. */
- (void)setRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b;
- (void)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b;
/** Development: an edit as a finger makes it, the wheel to (hue, saturation) and the strip to
 * `value` (negative: left as it is), with the events a drag sends. */
- (void)simulateEditHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value;
@end

NS_ASSUME_NONNULL_END

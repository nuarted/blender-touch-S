/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * SHARiT's control kit: design tokens (design language sections 1–4, 6, 9).
 *
 * The kit is a small UIKit library with no Blender dependency, so its gallery app runs without
 * Blender. Every control reads its colors, sizes and fonts from here, and follows two custom
 * traits that propagate down the view tree:
 *  - #SKDensityTrait: Compact, Balanced (default) or Touch (D2).
 *  - #SKScaleTrait: the pinch-to-scale factor of a list or panel editor (1.0 = default), which
 *    scales text and icons, and the row heights with them.
 *
 * Compiled with ARC.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKDensity) {
  SKDensityCompact = 0,
  SKDensityBalanced = 1,
  SKDensityTouch = 2,
};

/**
 * The states Blender shows on a property (`wcol_state` and the button flags). They tint the
 * field and change the decorator glyph; they are meaning colors and stay (D4).
 */
typedef NS_OPTIONS(NSUInteger, SKPropertyState) {
  SKPropertyStateNone = 0,
  SKPropertyStateAnimated = 1 << 0,  /* Has animation, not on a key (green). */
  SKPropertyStateKeyed = 1 << 1,     /* On a keyframe (yellow). */
  SKPropertyStateDriven = 1 << 2,    /* Driven (purple). */
  SKPropertyStateOverridden = 1 << 3, /* Library override (teal). */
  SKPropertyStateChanged = 1 << 4,   /* Animated but changed since the key (orange). */
  SKPropertyStateRedAlert = 1 << 5,  /* Invalid value (red). */
  SKPropertyStateInactive = 1 << 6,  /* Dimmed but still editable (`BUT_INACTIVE`). */
  SKPropertyStateIndeterminate = 1 << 7, /* Mixed values ("–"). */
  SKPropertyStateSearchMiss = 1 << 8, /* Dimmed by property search. */
};

/** Pinch-to-scale factor of the editor a control is in (CGFloat trait, default 1.0). */
@interface SKScaleTrait : NSObject <UICGFloatTraitDefinition>
@end

/** Density (NSInteger trait holding an #SKDensity, default Balanced). */
@interface SKDensityTrait : NSObject <UINSIntegerTraitDefinition>
@end

@interface SKTheme : NSObject

/* -------------------------------------------------------------------- */
/* Colors (dark only). */

/** The app background behind every editor: black. */
@property(class, nonatomic, readonly) UIColor *appBackground;
/** An editor's content card (#1C1C1E). */
@property(class, nonatomic, readonly) UIColor *contentCard;
/** A panel section inside an editor (#2C2C2E). */
@property(class, nonatomic, readonly) UIColor *section;
/** A field inside a section: the system tertiary fill (118,118,128 at 24%). */
@property(class, nonatomic, readonly) UIColor *fieldFill;
/** A field while pressed or dragged. */
@property(class, nonatomic, readonly) UIColor *fieldFillActive;
/** The accent (system blue): selected rows, active tab, slider fill, selected segment. */
@property(class, nonatomic, readonly) UIColor *accent;
/** The label and the arrow of a menu's highlighted row, on glass tinted with #accent: the
 * yellow-orange of Blender's toolbar icons, as the selected tool shows it on the same blue. */
@property(class, nonatomic, readonly) UIColor *menuHighlightContent;
/** Hairlines and separators. */
@property(class, nonatomic, readonly) UIColor *separator;
/** Label colors (system). */
@property(class, nonatomic, readonly) UIColor *labelPrimary;
@property(class, nonatomic, readonly) UIColor *labelSecondary;
@property(class, nonatomic, readonly) UIColor *labelTertiary;

/** Blender's viewport gradient (theme 3D view background), for previews in the gallery. */
@property(class, nonatomic, readonly) UIColor *viewportTop;
@property(class, nonatomic, readonly) UIColor *viewportBottom;

/** Axis colors X, Y, Z (index 0–2), W (3). */
+ (UIColor *)axisColor:(NSInteger)axis;

/** The tint a property state gives a field (nil for none). `selected` is the `_sel` variant. */
+ (nullable UIColor *)tintForState:(SKPropertyState)state selected:(BOOL)selected;

/** Status colors (stay, D4). */
@property(class, nonatomic, readonly) UIColor *statusError;
@property(class, nonatomic, readonly) UIColor *statusWarning;
@property(class, nonatomic, readonly) UIColor *statusInfo;
@property(class, nonatomic, readonly) UIColor *statusSuccess;

/* -------------------------------------------------------------------- */
/* Sizes (points). */

/** Every hit target is at least this big at every density. */
@property(class, nonatomic, readonly) CGFloat minimumHitSize; /* 44 */

/** Row height of lists, menus and property rows for a density and scale. */
+ (CGFloat)rowHeightForDensity:(SKDensity)density scale:(CGFloat)scale;
/** Visible height of a control inside a row or header. */
+ (CGFloat)controlHeightForDensity:(SKDensity)density scale:(CGFloat)scale;
/** Floating header buttons: 44 at Balanced (prototype), 40 Compact, 50 Touch. */
+ (CGFloat)floatingButtonSizeForDensity:(SKDensity)density;
/** Inner padding of sections. */
+ (CGFloat)paddingForDensity:(SKDensity)density;
/** Icon size inside rows (16 at Balanced and scale 1). */
+ (CGFloat)iconSizeForDensity:(SKDensity)density scale:(CGFloat)scale;

@property(class, nonatomic, readonly) CGFloat fieldCornerRadius;   /* 8 */
@property(class, nonatomic, readonly) CGFloat sectionCornerRadius; /* 12 */
@property(class, nonatomic, readonly) CGFloat cardCornerRadius;    /* 10 */

/* -------------------------------------------------------------------- */
/* Type. Sizes follow density × pinch scale × Dynamic Type (capped), weights follow Bold Text. */

+ (UIFont *)bodyFontForTraits:(UITraitCollection *)traits;
+ (UIFont *)smallFontForTraits:(UITraitCollection *)traits;
+ (UIFont *)titleFontForTraits:(UITraitCollection *)traits;
/** Tabular figures, for values that line up. */
+ (UIFont *)numberFontForTraits:(UITraitCollection *)traits;
+ (UIFont *)monoFontForTraits:(UITraitCollection *)traits;

/* -------------------------------------------------------------------- */
/* Trait helpers. */

+ (SKDensity)densityForTraits:(UITraitCollection *)traits;
+ (CGFloat)scaleForTraits:(UITraitCollection *)traits;
/** Row height for a view's current traits. */
+ (CGFloat)rowHeightForTraits:(UITraitCollection *)traits;
+ (CGFloat)controlHeightForTraits:(UITraitCollection *)traits;
+ (CGFloat)iconSizeForTraits:(UITraitCollection *)traits;

/** Allowed pinch scale range: 0.75–2.0. */
+ (CGFloat)clampScale:(CGFloat)scale;

/** Accessibility shortcuts. */
@property(class, nonatomic, readonly) BOOL reduceTransparency;
/** Development (the bench): the Reduce Transparency look whatever the system's setting says,
 * so a test can look at it without changing the Mac's own setting. 1: on, 0: off, -1 (the
 * start): the system's. Every glass view follows at once, as when the setting changes. */
+ (void)setReduceTransparencyForBench:(NSInteger)state;
@property(class, nonatomic, readonly) BOOL increaseContrast;
@property(class, nonatomic, readonly) BOOL reduceMotion;
@property(class, nonatomic, readonly) BOOL buttonShapes;

/** Spring used for expand, collapse and slide-in (0.35 s, no bounce; a cross-fade under Reduce
 * Motion is the caller's job via #reduceMotion). */
+ (void)animate:(void (^)(void))animations completion:(nullable void (^)(BOOL finished))completion;

@end

/** Every kit view that depends on the traits above calls this once to re-layout on change. */
@interface UIView (SKTraits)
- (void)sk_registerForKitTraitChanges:(SEL)action;
/** Sets the pinch scale for this view's subtree. */
- (void)sk_setScale:(CGFloat)scale;
- (void)sk_setDensity:(SKDensity)density;
@end

NS_ASSUME_NONNULL_END

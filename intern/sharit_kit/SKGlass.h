/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Liquid Glass surfaces (design language section 1). Glass is only for the controls layer
 * (floating headers, toolbars, the dock, the puck) and the overlay layer (menus, popovers,
 * tooltips); content uses solid materials (#SKTheme section and card colors).
 *
 * Reduce Transparency turns glass into the thick opaque material (#2C2C2E at 98%); Increase
 * Contrast adds a 1 pt light border. Before iPadOS 26 the system chrome material stands in.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKGlassStyle) {
  /** Controls layer: headers, toolbars, the dock. */
  SKGlassStyleRegular = 0,
  /** Controls over the 3D picture, image and video previews: clear glass; set `dimmed` when the
   * picture behind is bright (Apple: 35% dimming). */
  SKGlassStyleClear = 1,
  /** Overlay layer: menus, popovers, tooltips, dialogs. Regular glass with a shadow. */
  SKGlassStyleOverlay = 2,
};

typedef NS_ENUM(NSInteger, SKGlassShape) {
  SKGlassShapeCapsule = 0,
  /** Corners concentric with the container's, never under `minimumCornerRadius`. */
  SKGlassShapeConcentric = 1,
  SKGlassShapeCircle = 2,
  /** -=S=- (12-09, the user: "more squared off and just kind of with rounded corners", not
   * "really circle round"): a fixed #SKSectionCornerRadius, continuous corners. The tool column's
   * sections and every glass group of Touch's chrome (bars' groups, capsules over the 3D view). */
  SKGlassShapeSection = 3,
  /** A fixed radius of exactly #minimumCornerRadius, continuous corners: what is lit inside a
   * #SKGlassShapeSection group, concentric with it (#SKButton sets it). */
  SKGlassShapeFixed = 4,
};

/** -=S=- (12-09) The one corner radius of Touch's glass groups (#SKGlassShapeSection): the tool
 * column's sections' as they drew before (concentric, 15 pt at least). */
FOUNDATION_EXTERN const CGFloat SKSectionCornerRadius;

/**
 * A glass surface. Put content in `contentView`. Follows Reduce Transparency and Increase
 * Contrast live.
 */
@interface SKGlassView : UIView

- (instancetype)initWithStyle:(SKGlassStyle)style shape:(SKGlassShape)shape;

@property(nonatomic, readonly) SKGlassStyle style;
@property(nonatomic) SKGlassShape shape;
@property(nonatomic) CGFloat minimumCornerRadius; /* Default 12. */
/** The radius its corners are drawn with now (the system's `effectiveRadiusForCorner:` on iPadOS
 * 26, the layer's before): what the bench reads. */
@property(nonatomic, readonly) CGFloat effectiveCornerRadius;
/** Interactive glass (responds to touch with the system's highlight); for buttons. */
@property(nonatomic, getter=isInteractive) BOOL interactive;
/** Optional tint (a selected or "on" state). */
@property(nonatomic, nullable, copy) UIColor *tint;
/** Reduce Transparency's solid fill, for a tinted glass. NO (default): the tint as a solid
 * colour (a selected button stays plainly selected). YES: the same look made solid: the solid
 * material with the tint laid over it at the tint's own alpha, so what is drawn on a faint tint
 * keeps the contrast it has on the glass (a menu's highlight). */
@property(nonatomic) BOOL solidKeepsTintAlpha;
/** Clear style only: a 35% dimming layer for bright content behind. */
@property(nonatomic, getter=isDimmed) BOOL dimmed;

@property(nonatomic, readonly) UIView *contentView;

/** The #contentView clipped to the glass's own shape (its concentric or capsule corners), so
 * nothing inside can show a square corner: for a card holding a list or rows that reach its
 * edge (the sculpting rail's panels). Default NO. Never set `clipsToBounds` on the glass view
 * itself for this: that clips to a rectangle. */
@property(nonatomic) BOOL clipsContentToShape;

/** The glass itself there or not (default YES). Animated, it materializes and dissolves as the
 * system's glass does (the effect is set inside an animation); a glass view is never faded by
 * its alpha, which shows it flat and grey until the fade ends. Under Reduce Transparency the
 * solid fill cross-fades instead. */
@property(nonatomic, readonly, getter=isMaterialized) BOOL materialized;
- (void)setMaterialized:(BOOL)materialized animated:(BOOL)animated;

@end

/** Glass groups that merge when they come within `spacing` (Apple's glass container). Add
 * #SKGlassView children to `contentView`. */
@interface SKGlassContainer : UIView
- (instancetype)initWithSpacing:(CGFloat)spacing;
@property(nonatomic, readonly) UIView *contentView;
@end

/** The lit row's glass, as a menu's highlighted row has it (the user's "C", 12-02): regular
 * glass, concentric (at least 10 pt), tinted with #SKTheme accent at #SKLitRowTintAlpha,
 * interactive, and under Reduce Transparency the same faint blue made solid. Lay it BEHIND the
 * row's content, 6 pt in from the card's edges; the lit row's label and icon take
 * #SKTheme menuHighlightContent. `SKOverlayList` (the menus) uses it, so the two stay one. */
FOUNDATION_EXTERN SKGlassView *SKMakeLitRowGlass(void);
/** -=S=- (12-09, the user: "copy the exact code, whatever is highlighting that object, and use
 * that ... the new way we highlight"): the lit menu row's glass as any highlight (a slider's
 * bar, the selected tab, a list's active row, the selected segment): tinted with #SKTheme
 * accentFill (on the dark interface the lit row's own blue at #SKLitRowTintAlpha; over a light
 * canvas the quieted orange), interactive, not touchable. Content on it: #SKTheme
 * accentContent. Lay it behind the content. */
FOUNDATION_EXTERN SKGlassView *SKMakeHighlightGlass(void);
/** 0.26: the highest alpha at which the accent label keeps 4.5 to 1 on the glass
 * (`test_menu_submenus.py` measures it). */
FOUNDATION_EXTERN const CGFloat SKLitRowTintAlpha;

/** Applies the shape's corners to any view (concentric on iPadOS 26, continuous before). */
FOUNDATION_EXTERN void SKApplyShape(UIView *view, SKGlassShape shape, CGFloat minimum_corner_radius);

NS_ASSUME_NONNULL_END

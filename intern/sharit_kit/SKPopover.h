/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The overlay layer (design language section 1): one glass popover at a time.
 *
 * - A popover is an #SKGlassView (style Overlay, concentric corners) placed beside its source
 *   without an arrow, kept inside the window's safe area and above the software keyboard.
 * - It grows out of the source (scale and fade from the source's frame, the Liquid Glass morph)
 *   and shrinks back into it; under Reduce Motion it cross-fades.
 * - A new popover closes the old one (popovers never cascade, decision 14).
 * - A menu's submenu is not a popover of its own: it belongs to its menu and opens beside the
 *   row that owns it, toward the side with room, with the menu still shown (decision 14 as
 *   changed 12-01, the user's request for the Add Modifier menu: one submenu, one level deep).
 *   #presentSubmenuContent: places it; it goes with its menu.
 * - A tap outside dismisses it and does not reach what is under it; Escape on a hardware
 *   keyboard and the VoiceOver escape gesture dismiss it too.
 * - It lives in a pass-through overlay view on the source's window, which also hosts the kit's
 *   non-modal overlays (tooltips).
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(NSUInteger, SKPopoverOptions) {
  SKPopoverOptionNone = 0,
  /** Below the source, else above, else beside (menus, pickers). The default. */
  SKPopoverOptionPreferVertical = 0,
  /** Beside the source (right, else left), else below or above: the number pad. */
  SKPopoverOptionPreferSide = 1 << 0,
  /** Centered on the source rect (pie menus at a point). */
  SKPopoverOptionCentered = 1 << 1,
  /** No glass surface: the content draws its own (pie menus). */
  SKPopoverOptionNoGlass = 1 << 2,
  /** Don't dim or block anything outside (non-modal); a tap outside still closes it but also
   * reaches what is under it. Not used by the kit's own popovers. */
  SKPopoverOptionPassThrough = 1 << 3,
};

/** Why a popover went away. */
typedef NS_ENUM(NSInteger, SKPopoverDismissReason) {
  /** #dismissCurrentAnimated: was called (the content picked something, Done, Cancel). */
  SKPopoverDismissReasonProgrammatic = 0,
  /** A tap outside. */
  SKPopoverDismissReasonTapOutside = 1,
  /** Escape on a hardware keyboard, or the VoiceOver escape gesture. */
  SKPopoverDismissReasonEscape = 2,
  /** Another popover opened. */
  SKPopoverDismissReasonReplaced = 3,
};

@interface SKPopover : NSObject

/** Presents `content` in a glass overlay popover anchored to `source` (one at a time: a new one
 * closes the old). Grows out of the source; tapping outside dismisses. */
+ (void)presentContent:(UIView *)content
         preferredSize:(CGSize)size
              fromView:(UIView *)source
             onDismiss:(nullable void (^)(void))on_dismiss;

/** The full form: anchored to `rect` in `view`'s coordinates, with placement options, and a
 * dismiss callback that says why. */
+ (void)presentContent:(UIView *)content
         preferredSize:(CGSize)size
              fromRect:(CGRect)rect
                inView:(UIView *)view
               options:(SKPopoverOptions)options
             onDismiss:(nullable void (^)(SKPopoverDismissReason reason))on_dismiss;

+ (void)dismissCurrentAnimated:(BOOL)animated;

/** A menu's submenu: `content` in its own glass beside the popover that holds `owner` (the
 * current popover's content), level with `rect` (the owner's row, in `view`'s coordinates). To
 * the right of the owner when it fits there, else to its left, else on the wider side, over the
 * owner if it must: never off the screen. The owner stays shown and usable. One at a time for an
 * owner: a new one closes the old. A tap outside both closes both. */
+ (void)presentSubmenuContent:(UIView *)content
                preferredSize:(CGSize)size
                   besideRect:(CGRect)rect
                       inView:(UIView *)view
                      ofOwner:(UIView *)owner
                    onDismiss:(nullable void (^)(SKPopoverDismissReason reason))on_dismiss;
/** Closes the popover or submenu that shows `content` (and its submenus); nothing when it is
 * not shown. */
+ (void)dismissContent:(UIView *)content animated:(BOOL)animated;
/** The contents of the submenus shown now, the owner's first. */
@property(class, nonatomic, readonly) NSArray<UIView *> *submenuContents;

/** Changes the current popover's size (a submenu sliding in, a list filtering), re-placing it
 * with the system spring. */
+ (void)setCurrentPreferredSize:(CGSize)size animated:(BOOL)animated;
/** The current popover's preferred size (CGSizeZero with none). */
@property(class, nonatomic, readonly) CGSize currentPreferredSize;

@property(class, nonatomic, readonly, nullable) UIView *currentContent;

/** The glass surface of the current popover (for content that wants its own corner radius
 * or tint), nil for #SKPopoverOptionNoGlass. */
@property(class, nonatomic, readonly, nullable) UIView *currentSurface;

@end

/**
 * The pass-through overlay view on a window, created on demand and kept above the window's
 * other subviews. Touches pass through it unless a modal popover is up. Kit overlays that are
 * not popovers (tooltips) add themselves here.
 */
UIView *SKOverlayViewForWindow(UIWindow *window);

/** The rectangle overlays may use in `overlay`'s coordinates: the safe area, minus the
 * software keyboard, inset by the overlay margin. */
CGRect SKOverlayUsableRect(UIView *overlay);

NS_ASSUME_NONNULL_END

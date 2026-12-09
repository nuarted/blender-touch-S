/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Pinch to scale (design language section 13, "Lists and panels"): a view that scales text,
 * icons and rows of its whole subtree live while two fingers pinch (or the trackpad pinches),
 * through the kit's #SKScaleTrait (`sk_setScale:`, clamped by `+[SKTheme clampScale:]`).
 *
 * The content under the fingers stays under the fingers: the enclosing scroll view's offset is
 * adjusted as the content grows or shrinks. Only a pinch is taken, so a scroll view's own
 * scrolling (one or two fingers) is never blocked once it has started. A limit haptic plays once
 * when the scale reaches either end.
 *
 * The final scale is reported through #onScaleChanged so the host can remember it per editor
 * (Blender keeps it in the region's view settings).
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SKPinchScaleHost : UIView

/** Current scale (1.0 = default). Setting it applies it to the subtree without animation. */
@property(nonatomic) CGFloat scale;

/** The scroll view that keeps the fingers' content anchored. Default nil: the nearest enclosing
 * scroll view (if any) is used. */
@property(nonatomic, nullable, weak) UIScrollView *scrollView;

/** Called when a pinch ends with a new scale. */
@property(nonatomic, nullable, copy) void (^onScaleChanged)(CGFloat scale);

@property(nonatomic, readonly) UIPinchGestureRecognizer *pinchGestureRecognizer;

@end

NS_ASSUME_NONNULL_END

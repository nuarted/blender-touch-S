/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Blender's pie menu (`menu_pie.cc`) as an overlay centered on a point: glass item capsules in
 * Blender's eight directions around a center ring with a direction pointer.
 *
 * Items fill the directions in Blender's order: W, E, S, N, NW, NE, SW, SE (`pie_dir` order).
 * A separator item leaves its direction empty. An item with children opens them as a menu.
 *
 * Picking: drag from the center toward an item and release (press-drag-release), or tap an
 * item, or tap in its direction. Releasing in the center keeps the pie open (Blender's
 * click-click style); a tap in the center or far outside closes it. A selection haptic plays
 * when the pointed item changes. Keyboard: the number pad digits as in Blender (4 W, 6 E, 2 S,
 * 8 N, 7 NW, 9 NE, 1 SW, 3 SE), arrows, Return, Escape.
 *
 * The host decides when to open one (puck hold, a keyboard shortcut) and may forward the touch
 * that opened it (#trackPointInWindow:, #releaseAtPointInWindow:).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKPieDirection) {
  SKPieDirectionW = 0,
  SKPieDirectionE,
  SKPieDirectionS,
  SKPieDirectionN,
  SKPieDirectionNW,
  SKPieDirectionNE,
  SKPieDirectionSW,
  SKPieDirectionSE,
  SKPieDirectionNone = -1,
};

@interface SKPieMenu : UIView

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(nullable NSString *)title
                     atPoint:(CGPoint)point
                      inView:(UIView *)view
                     handler:(void (^)(SKEnumItem *item))handler;

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items title:(nullable NSString *)title;

@property(nonatomic, readonly, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic, nullable, readonly, copy) NSString *title;
@property(nonatomic, nullable, copy) void (^handler)(SKEnumItem *item);
/** Called when the pie closes without a pick. */
@property(nonatomic, nullable, copy) void (^onCancel)(void);

/** The direction currently pointed at. */
@property(nonatomic, readonly) SKPieDirection pointedDirection;

/** The touch that opened the pie, forwarded by the host (window coordinates). */
- (void)trackPointInWindow:(CGPoint)point;
- (void)releaseAtPointInWindow:(CGPoint)point;

/** The size the pie needs (for presenting it yourself). */
- (CGSize)preferredSize;

@end

NS_ASSUME_NONNULL_END

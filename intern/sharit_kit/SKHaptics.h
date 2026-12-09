/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The haptics map (design language section 7). An iPad has no haptic motor: feedback reaches
 * the Apple Pencil Pro (for its own touches) and the Magic Keyboard trackpad, through
 * generators tied to a view and played at the input's location (iPadOS 17.5). A finger feels
 * nothing. Discrete events only; snap and limit ticks at most one every 80 ms.
 *
 * Inside Blender, set #handler to forward to the app's shared helper (`GHOST_iosHaptic`), so
 * one switch turns all feedback off.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKHapticEvent) {
  /** A toggle, switch, segment, tab, radio row or menu item changes. */
  SKHapticEventSelection = 0,
  /** A dragged value snaps to an increment, or a point snaps to a target. */
  SKHapticEventAlignment = 1,
  /** A dragged value reaches its soft or hard limit (once per crossing). */
  SKHapticEventLimit = 2,
  /** A drag is picked up (editor edge, panel reorder, list item, asset, color). */
  SKHapticEventPickUp = 3,
  /** A drag is dropped on a valid target. */
  SKHapticEventDrop = 4,
  /** An operator reports an error, or a drop is refused. */
  SKHapticEventError = 5,
  /** A long operation the user started finishes. */
  SKHapticEventSuccess = 6,
};

typedef void (^SKHapticHandler)(SKHapticEvent event, UIView *view, CGPoint location);

@interface SKHaptics : NSObject

/** Replaces the built-in generators (nil restores them). */
@property(class, nonatomic, nullable, copy) SKHapticHandler handler;
/** All feedback on or off (default on). */
@property(class, nonatomic) BOOL enabled;
/** Called after each event that played, for the gallery's event log (nil by default). */
@property(class, nonatomic, nullable, copy) SKHapticHandler observer;

/** Plays `event` at `location` (in `view`'s coordinates). Main thread. */
+ (void)play:(SKHapticEvent)event inView:(UIView *)view at:(CGPoint)location;

+ (NSString *)nameOfEvent:(SKHapticEvent)event;

@end

NS_ASSUME_NONNULL_END

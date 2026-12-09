/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Shift, Ctrl and Alt for touch: the state the puck sets (decision 14, "The puck") merged with
 * a hardware keyboard's modifier keys. Controls ask it for the active modifiers when an
 * interaction starts and moves: number fields drag finely with Shift and snap with Ctrl, as in
 * Blender.
 *
 * Puck behavior: tap latches a key for the next touch (it lets go when that interaction
 * ends), double-tap locks it until tapped again, holding it works like holding the key.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(NSUInteger, SKModifierFlags) {
  SKModifierNone = 0,
  SKModifierShift = 1 << 0,
  SKModifierCtrl = 1 << 1,
  SKModifierAlt = 1 << 2,
  SKModifierCmd = 1 << 3,
};

/** Posted on the main thread when the latched, locked or held keys change. */
extern NSNotificationName const SKModifiersDidChangeNotification;

@interface SKModifiers : NSObject

@property(class, nonatomic, readonly) SKModifiers *shared;

@property(nonatomic, readonly) SKModifierFlags latched;
@property(nonatomic, readonly) SKModifierFlags locked;
@property(nonatomic, readonly) SKModifierFlags held;

/** Latched, locked and held keys together. */
@property(nonatomic, readonly) SKModifierFlags active;

/** Fingers on the glass of the observed windows (see #observeTouchesInWindow:). */
@property(nonatomic, readonly) NSInteger fingerCount;

/** G2 (decided): a second finger resting on the glass while a control is dragged works like
 * Shift (fine adjustment). Counts fingers in `window` without taking any touch from anything. */
- (void)observeTouchesInWindow:(UIWindow *)window;

/** #active plus the hardware keyboard's keys from a touch or press event, plus Shift while a
 * second finger rests (G2). */
- (SKModifierFlags)flagsForEvent:(nullable UIEvent *)event;

/** Tap on a puck key: latches it, or unlatches/unlocks it if already on. */
- (void)tapKey:(SKModifierFlags)key;
/** Double-tap: locks it on until tapped again. */
- (void)lockKey:(SKModifierFlags)key;
/** Hold: on while held. */
- (void)setKey:(SKModifierFlags)key held:(BOOL)held;
/** Called when an interaction that used the latched keys ends: releases them. */
- (void)consumeLatched;
/** Clears everything (e.g. when the puck hides). */
- (void)reset;

@end

NS_ASSUME_NONNULL_END

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The puck's on-screen controller (-=S=- editors, 12-07, the user: "so anybody with the
 * touchscreen could have the same controls and functionality as someone with the Joy-Con"): a
 * left stick as wide as the puck, and above it L2 (left) and L1 (right), shown above the puck
 * while it is expanded (`-[SKPuck accessoryView]`).
 *
 * - Stick: a glass circle; a finger on it puts the thumb (a smaller circle) under the finger,
 *   kept inside the ring; lifting springs it back to the middle. The value is the thumb's offset
 *   over its travel, -1..1, up and right positive, as a controller's stick.
 * - L1, L2: held while a finger is on them; both at once with two fingers.
 * - VoiceOver: the stick allows direct interaction ("Left stick"); L1 and L2 are toggle buttons
 *   (a double-tap holds or lets go: nobody can hold a VoiceOver button).
 *
 * The host forwards #changed to where a controller's state is read, so the stick and the
 * buttons work exactly as the controller's.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SKPuckControls : UIView

/** Any change: `on` while a finger is on the stick or a button (or VoiceOver holds one); the
 * stick (-1..1, up and right positive); L1 and L2 held. */
@property(nonatomic, nullable, copy) void (^changed)(BOOL on, CGPoint stick, BOOL l1, BOOL l2);

@property(nonatomic, readonly) CGPoint stick;
@property(nonatomic, readonly) BOOL l1;
@property(nonatomic, readonly) BOOL l2;

/** The height the controls take at `width` (the stick is `width` across). */
+ (CGFloat)heightForWidth:(CGFloat)width;

/** (-=S=- editors, 12-07) A game controller's state shown (the host, each turn): the thumb at the
 * controller's stick while no finger is on this one, lit while pushed or clicked; L1 and L2 lit
 * while it holds them. Shown only: nothing of it goes to #changed. Lit is the tool in use's look
 * (the accent filled, its glow), one look for a finger's press and the controller's. */
- (void)mirrorStick:(CGPoint)stick l1:(BOOL)l1 l2:(BOOL)l2 click:(BOOL)click;
/** Development: what is lit now ("L1", "L2", "stick"). */
- (NSArray<NSString *> *)litNamesForCheck;

/** Lets go of everything (the controls hide): the stick back to the middle, L1 and L2 up. */
- (void)releaseAll;

/** Development: where the stick's middle and its travel are, and the buttons' middles, in the
 * window (for a test that drags as a finger does). */
- (NSDictionary<NSString *, NSValue *> *)framesInWindowForCheck;

@end

NS_ASSUME_NONNULL_END

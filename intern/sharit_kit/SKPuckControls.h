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
 * - A tap on the stick (-=S=- sculpt, 12-09) is the controller's stick click: down and up within
 *   0.3 s, moved no more than 8 pt. It is told by #SKPuckControlsStickTappedNotification, after
 *   the stick was let go; a tap never moves the stick's value, a push is never a tap.
 * - L1, L2: held while a finger is on them; both at once with two fingers.
 * - VoiceOver: the stick allows direct interaction ("Left stick") and has the action "Open
 *   Pie", its tap; L1 and L2 are toggle buttons (a double-tap holds or lets go: nobody can hold
 *   a VoiceOver button).
 *
 * The host forwards #changed to where a controller's state is read, so the stick and the
 * buttons work exactly as the controller's.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/** (-=S=- sculpt, 12-09) The stick was tapped (the controller's stick click); the object is the
 * controls. Where a controller's state is read listens (`GHOST_SystemIOS.mm`), so the tap does
 * what the controller's click does there and nothing of its own. */
FOUNDATION_EXPORT NSNotificationName const SKPuckControlsStickTappedNotification;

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
/** Development: what is lit now ("L1", "L2", "stick"; the axis puck's locked "X", "Y" or "Z"). */
- (NSArray<NSString *> *)litNamesForCheck;

/** (-=S=- sculpt, 12-09) The stick's tap, as a finger's gives it (VoiceOver's "Open Pie"). */
- (void)tapStick;

/** (-=S=- editors, 12-10, the user) While a transform runs the stick shows as the axis puck, the
 * bottom puck's look with up Z, right Y, down X (each its letter in the theme's axis color) and
 * left Frame. A finger down on an axis is that axis key's press (#axisPressed: 0 X, 1 Y, 2 Z);
 * on Frame, #framePressed (the selection framed with room round it, the transform going on). The
 * host sets Blender's state each turn (#showAxisPuck:...): the
 * axis locked is lit in its color, with its orientation in the middle. */
@property(nonatomic, nullable, copy) void (^axisPressed)(NSInteger axis);
@property(nonatomic, nullable, copy) void (^framePressed)(void);
@property(nonatomic, readonly) BOOL axisPuckShown;
/** `shown`: a transform runs (else the stick again); `axis` the one locked (-1 none),
 * `orientation` its name, `noZ` a 2D editor's transform (Z dimmed, does nothing), `colors` X, Y,
 * Z. */
- (void)showAxisPuck:(BOOL)shown
          lockedAxis:(NSInteger)axis
         orientation:(nullable NSString *)orientation
                 noZ:(BOOL)noZ
              colors:(NSArray<UIColor *> *)colors;

/** Lets go of everything (the controls hide): the stick back to the middle, L1 and L2 up. */
- (void)releaseAll;

/** Development: where the stick's middle and its travel are, and the buttons' middles, in the
 * window (for a test that drags as a finger does); while the axis puck shows, its quadrants'
 * labels too ("X", "Y", "Z", "Frame"). */
- (NSDictionary<NSString *, NSValue *> *)framesInWindowForCheck;

@end

NS_ASSUME_NONNULL_END

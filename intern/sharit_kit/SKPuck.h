/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The puck (new element N1, decision 14): a round glass control with four quadrant keys around
 * a center handle, from Blender's iPad prototype ("iPad v3 polishing"); since 12-07 (the user)
 * Shift at the top, Ctrl on the right, Alt at the bottom and Quick Menu on the left (#layout
 * changes it).
 *
 * - Shift, Ctrl, Alt: tap latches the key for the next touch (`-[SKModifiers tapKey:]`),
 *   double-tap locks it, holding works like holding the key (`setKey:held:`). On keys are blue;
 *   a locked key shows a small lock. Latched keys go out when the interaction that used them
 *   ends (the puck follows #SKModifiersDidChangeNotification).
 * - Quick Menu: tap sends #quickMenuHandler (the host opens Quick Favorites); hold sends
 *   #quickMenuHoldHandler (the mode's pie), and the same touch keeps going to
 *   #quickMenuDragHandler so press-drag-release works in the pie.
 * - Center: drag to move the puck anywhere (it snaps to stay fully on screen, and the position is
 *   remembered under #positionDefaultsKey); tap to shrink it to a dot and back.
 * - Hidden while a hardware keyboard is attached unless #hidesWithHardwareKeyboard is NO.
 * - VoiceOver: each key is a toggle button with lock as a custom action.
 *
 * The host adds the puck to the view it floats over (the 3D view) and may place it with a frame
 * or Auto Layout (its intrinsic size is #diameter; shrinking to a dot doesn't change it). The
 * user's moves are kept as a translation on top of that placement, so the host's layout is never
 * fought; with no placement and no saved position it goes bottom left, as in the prototype.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKPuckKey) {
  SKPuckKeyShift = 0,
  SKPuckKeyCtrl,
  SKPuckKeyAlt,
  SKPuckKeyQuickMenu,
};

/** Which key sits in each quadrant: top, right, bottom, left. */
typedef struct SKPuckLayout {
  SKPuckKey top, right, bottom, left;
} SKPuckLayout;

/** The layout: Shift top, Ctrl right, Alt bottom, Quick Menu left (-=S=- 12-07, the user; the
 * prototype had Ctrl at the bottom, Quick Menu right and Alt left). */
extern const SKPuckLayout SKPuckLayoutPrototype;

@interface SKPuck : SKControl

@property(nonatomic) SKPuckLayout layout;

/** Quick Menu tapped: open Quick Favorites. */
@property(nonatomic, nullable, copy) void (^quickMenuHandler)(SKPuck *puck);
/** Quick Menu held: open the current mode's pie at `point` (window coordinates). */
@property(nonatomic, nullable, copy) void (^quickMenuHoldHandler)(SKPuck *puck, CGPoint point);
/** After a hold, the same touch moving and lifting (window coordinates): forward it to the pie
 * (`-[SKPieMenu trackPointInWindow:]` / `releaseAtPointInWindow:`). */
@property(nonatomic, nullable, copy) void (^quickMenuDragHandler)(CGPoint point, BOOL ended);

/** Shrunk to a dot (tap the center). */
@property(nonatomic, getter=isCollapsed) BOOL collapsed;
- (void)setCollapsed:(BOOL)collapsed animated:(BOOL)animated;

/** NSUserDefaults key for the remembered position (nil: not remembered). Default
 * "SKPuckPosition". */
@property(nonatomic, nullable, copy) NSString *positionDefaultsKey;

/** Default YES: hidden while a hardware keyboard is attached (the keyboard has the keys). */
@property(nonatomic) BOOL hidesWithHardwareKeyboard;
/** Hidden by the person's own choice (default NO), whatever the keyboard (-=S=- editors, 12-06:
 * Touch's "Puck" option, for someone who uses a game controller instead). */
@property(nonatomic) BOOL userHidden;

/** (-=S=- editors, 12-07) A view shown above the puck while it is expanded (the on-screen
 * controller, `SKPuckControls`): as wide as the puck, as tall as its `sizeThatFits:` for that
 * width says, centred over it with a gap. It moves, hides and resizes with the puck; when it
 * hides (the puck shrinks to a dot or hides) and it answers `releaseAll`, that is sent. */
@property(nonatomic, nullable, strong) UIView *accessoryView;
/** Whether the accessory shows now (set, the puck expanded and shown). */
@property(nonatomic, readonly) BOOL accessoryShown;
/** What the puck shows, in its superview: the circle (or dot) and, while it shows, the
 * accessory over it (for the host's layout: nothing of its own may lie under it). */
@property(nonatomic, readonly) CGRect visibleFrame;

/** Called after what the puck shows moved or changed (a move, the dot, hidden or shown, a new
 * size): the host's layout around #visibleFrame may follow. */
@property(nonatomic, nullable, copy) void (^layoutChanged)(SKPuck *puck);

/** (-=S=- editors, 12-07) Keys a game controller holds now (bits `1 << SKPuckKey`): lit as a
 * key in use, for as long as it holds them, so a viewer sees what is pressed (the host sets it
 * each turn from the controller's state). Lit is one look for every key in use: a modifier on, a
 * finger on a key, the controller's: the accent filled, the label white, the accent's glow. */
@property(nonatomic) NSUInteger padKeys;
/** Development: the names of the keys lit now ("Shift", "Ctrl", "Alt", "Quick Menu"). */
- (NSArray<NSString *> *)litKeyNamesForCheck;

/** (-=S=- editors, 12-07) A person dragged the puck this session (its centre moved by a finger):
 * the host's own placements stop then. */
@property(nonatomic, readonly) BOOL movedByPerson;

/** Diameter in points (default 170, the prototype's size). */
@property(nonatomic) CGFloat diameter;

/** Moves the puck back fully on screen (inside the superview's safe area), e.g. after the
 * host's size changed. */
- (void)keepOnScreenAnimated:(BOOL)animated;

/** Places the puck's center at `point` in its superview (then keeps it on screen). */
- (void)moveToCenter:(CGPoint)point animated:(BOOL)animated;

/** Resizing (hand test 11-22, as Procreate's wheel): one finger held still on the centre, a
 * second finger anywhere; the size follows the second finger's distance from the centre (the
 * ratio of the current to the starting distance), live, the centre staying put; lifting either
 * finger ends it. While the centre is held still the host routes every new touch to the puck
 * (`capturesTouches`), so the second finger may land anywhere. Between `minimumDiameter` (every
 * key at least 44 pt deep) and `maximumDiameter` (twice the default, inside the safe area); saved
 * under `positionDefaultsKey` + ".diameter" and restored with the position. */
@property(nonatomic, readonly) BOOL capturesTouches;
@property(nonatomic, readonly) CGFloat minimumDiameter;
@property(nonatomic, readonly) CGFloat maximumDiameter;
/** Sets the size (clamped) and saves it (the Puck Size slider, VoiceOver's adjust). */
- (void)setDiameterAndSave:(CGFloat)diameter;
/** Development: the resize as the gesture drives it, without fingers. */
- (void)resizeBeginForCheck;
- (void)resizeScaleForCheck:(CGFloat)scale;
- (void)resizeEndForCheck;

@end

NS_ASSUME_NONNULL_END

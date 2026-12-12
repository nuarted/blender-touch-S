/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: push buttons and toggles.
 *
 * - `But` → #SKButton (glass capsule, bare icon, text link, prominent default; optional hold
 *   action).
 * - `ButToggle` → #SKToggleButton with `showsOnState = NO`.
 * - `Toggle`, `ToggleN`, `IconToggle`, `IconToggleN` → #SKToggleButton (`inverted` for the N
 *   kinds, `onIcon` for the icon swap).
 * - Drag-toggle (Blender's `handler_region_drag_toggle`): hold, then drag across toggles, switches
 *   or check marks to set them all to the first one's new state (#SKDragToggle).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/** Sent when a held button's hold action fires (Blender's `hold_func`, e.g. tool variants). */
static const UIControlEvents SKControlEventHoldTriggered = (UIControlEvents)(1 << 25);

typedef NS_ENUM(NSInteger, SKButtonStyle) {
  /** Controls layer (headers, toolbars): a glass capsule, floating-button height. */
  SKButtonStyleGlass = 0,
  /** Content layer (operator buttons and toggles in panels): field fill, field radius. */
  SKButtonStyleField = 1,
  /** Emboss None (outliner eye, header icons): the icon alone; glass appears while pressed; a
   * visible capsule under Button Shapes. */
  SKButtonStyleBareIcon = 2,
  /** `draw_as_link`: tinted text. */
  SKButtonStyleLink = 3,
  /** `BUT_ACTIVE_DEFAULT`: a dialog's default button, accent glass. */
  SKButtonStyleProminent = 4,
};

/** `But`: a push button. Tap sends `PrimaryActionTriggered`. */
@interface SKButton : SKControl

+ (instancetype)buttonWithTitle:(nullable NSString *)title
                           icon:(nullable NSString *)icon
                          style:(SKButtonStyle)style;

@property(nonatomic) SKButtonStyle style;
@property(nonatomic, nullable, copy) NSString *title;
/** Blender icon name ("MESH_CUBE"), drawn as a template image. */
@property(nonatomic, nullable, copy) NSString *icon;
/** SF Symbol name for system glyphs (plus, minus, xmark, ellipsis), used when #icon is nil. */
@property(nonatomic, nullable, copy) NSString *symbol;
/** Blender's icon category tint (object orange, modifier blue); nil = label color. */
@property(nonatomic, nullable, copy) UIColor *iconColor;
/** Draws even an icon with its own colours (a Blender tool's) as a template, tinted with
 * #iconColor or the content colour (-=S=- editors, 12-06: the tool in use, white on its glow). */
@property(nonatomic) BOOL iconTemplate;
/** A destructive action (Delete, Delete Higher): the icon and title in the system's red, as
 * #SKMenuItem.destructive draws a menu row. No confirmation is implied: an action that is one
 * undo step asks nothing (Apple: Undo instead of an alert). */
@property(nonatomic, getter=isDestructive) BOOL destructive;
/** The icon drawn larger or smaller than the theme's size (1 = the theme's; a wide tool-column
 * row uses more). */
@property(nonatomic) CGFloat iconScale;
/** -=S=- (12-09) A glass button that is a group of the chrome on its own (the workspace button,
 * the Adjust Last Operation and report capsules, a bar's name): its glass is
 * #SKGlassShapeSection, not a capsule. Default NO. (A button inside a section group needs
 * nothing: its glass, lit or pressed, takes corners concentric with the group's.) */
@property(nonatomic) BOOL sectionShaped;
/** -=S=- (editors, 12-09) The title wraps onto as many lines as it needs in the width the layout
 * gives the button, which grows in height to hold them (a message is never cut: the report
 * capsule). Its height in the layout is then at least, not exactly, a row's. Default NO: one
 * line, cut at its end. */
@property(nonatomic) BOOL titleWraps;

/** Called on a hold instead of a tap; also sends #SKControlEventHoldTriggered. Setting it turns
 * #holdEnabled on. The hold is the system's long press (`UILongPressGestureRecognizer`'s own
 * duration, as Apple's controls use) and is felt (a medium impact, as a context menu's); a hold
 * never also runs the tap. */
@property(nonatomic, nullable, copy) void (^holdAction)(SKButton *button);
/** Hold sends #SKControlEventHoldTriggered and shows the corner triangle. */
@property(nonatomic) BOOL holdEnabled;

/** Visible height for the style and the current traits. */
- (CGFloat)sk_visibleHeight;

@end

/** Controls that take part in a drag-toggle. */
@protocol SKDragToggling <NSObject>
/** The on/off state as shown (after any inversion). */
@property(nonatomic, readonly) BOOL sk_dragToggleState;
/** Sets the shown state, sends `ValueChanged` and plays the selection haptic. */
- (void)sk_setDragToggleState:(BOOL)state;
@optional
/** NO to be skipped by a drag passing over (default YES). */
- (BOOL)sk_acceptsDragToggle;
@end

/**
 * The drag-toggle gesture: hold (0.3 s) then drag. The first control flips; every control the
 * finger passes over (hit-tested in the window, so it works down an Outliner column or across a
 * row) is set to the same state. Each control touched gets `EditingDidBegin` before its change
 * and `EditingDidEnd` when the finger lifts; a cancelled gesture restores them all and sends
 * #SKControlEventEditingCancelled. Pick-up and drop haptics at the start and end.
 * Hold-then-lift without moving leaves the long press to the context menu.
 */
@interface SKDragToggle : NSObject
+ (void)installOnControl:(SKControl<SKDragToggling> *)control;
+ (void)uninstallFromControl:(SKControl *)control;
/** YES while a drag-toggle runs (hosts that push undo per `ValueChanged` can wait for the end). */
@property(class, nonatomic, readonly, getter=isActive) BOOL active;
@end

/** `Toggle`, `ToggleN`, `IconToggle`, `IconToggleN`, `ButToggle`. Tap flips #value and sends
 * `ValueChanged`. Drag-toggle is on by default. */
@interface SKToggleButton : SKButton <SKDragToggling>

/** The property's value. */
@property(nonatomic) BOOL value;
/** `ToggleN` / `IconToggleN`: shown as on when #value is NO. */
@property(nonatomic, getter=isInverted) BOOL inverted;
/** The shown state: `value != inverted`. */
@property(nonatomic, readonly, getter=isOn) BOOL on;
/** `IconToggle`: the icon shown when on (e.g. "HIDE_ON" for a closed eye); nil keeps #icon. */
@property(nonatomic, nullable, copy) NSString *onIcon;
/** NO for `ButToggle`: flips the value but looks like a push button. Default YES. */
@property(nonatomic) BOOL showsOnState;
/** Tint (accent fill or accent icon) when on. NO for icon toggles that only swap icons (the
 * outliner eye). Default YES. */
@property(nonatomic) BOOL tintsWhenOn;
/** Default YES. */
@property(nonatomic) BOOL dragToggleEnabled;

@end

NS_ASSUME_NONNULL_END

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: `Checkbox` and `CheckboxN`. In property rows a switch, in menus a check mark. Mixed
 * values (`BUT_INDETERMINATE`, #SKPropertyStateIndeterminate) show a centered knob with a dash,
 * or a dash instead of the check mark. Takes part in drag-toggle (#SKDragToggle).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKButton.h"
#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKCheckStyle) {
  /** Property rows: an iPadOS 26 style switch (tinted track, capsule knob). */
  SKCheckStyleSwitch = 0,
  /** Menus and pop-up lists: a check mark before the label, nothing when off. */
  SKCheckStyleCheckmark = 1,
};

/**
 * Tap flips #value and sends `ValueChanged` (selection haptic). The switch's knob can also be
 * slid sideways. With a #label the label sits left and the switch right (a full-width row);
 * the whole row is the hit area.
 */
@interface SKSwitch : SKControl <SKDragToggling>

+ (instancetype)switchWithLabel:(nullable NSString *)label style:(SKCheckStyle)style;

@property(nonatomic) SKCheckStyle style;
/** The property's value. */
@property(nonatomic) BOOL value;
/** `CheckboxN`: shown as on when #value is NO. */
@property(nonatomic, getter=isInverted) BOOL inverted;
/** The shown state: `value != inverted`. */
@property(nonatomic, readonly, getter=isOn) BOOL on;
@property(nonatomic, nullable, copy) NSString *label;
/** Default YES. */
@property(nonatomic) BOOL dragToggleEnabled;

- (void)setValue:(BOOL)value animated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Blender's color picker popup (`color_picker.cc`, `block_func_COLOR`) as a glass popover from
 * a color swatch: the hue/saturation wheel with a value strip beside it, an alpha strip when the
 * swatch shows alpha, RGB / HSV / Hex modes with number fields, an eyedropper button, and the
 * previous and new colors side by side (tap the previous one to go back to it).
 *
 * It edits `swatch.color` live and sends the swatch's events: `EditingDidBegin` and
 * `EditingDidEnd` around each drag or typed edit (Blender pushes undo at the end),
 * `ValueChanged` on every change, #SKControlEventEditingCancelled when an edit is cancelled.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class SKColorSwatch;

typedef NS_ENUM(NSInteger, SKColorPickerMode) {
  SKColorPickerModeRGB = 0,
  SKColorPickerModeHSV = 1,
  SKColorPickerModeHex = 2,
};

/** The host's eyedropper: sample a color somewhere and call `completion` (nil when cancelled). */
typedef void (^SKEyedropperHandler)(SKColorSwatch *swatch,
                                    void (^completion)(UIColor *_Nullable color));

@interface SKColorPicker : UIView

/** Opens the picker for `swatch` (closing any other popover). */
+ (nullable instancetype)presentFromSwatch:(SKColorSwatch *)swatch;

/** The eyedropper button calls this (it is hidden when nil). The picker closes first, so the
 * user can touch the canvas; the sampled color is applied as one edit. */
@property(class, nonatomic, nullable, copy) SKEyedropperHandler eyedropperHandler;

/** The mode the next picker opens in (remembered, as Blender does for the session). */
@property(class, nonatomic) SKColorPickerMode lastMode;

@property(nonatomic, readonly, weak, nullable) SKColorSwatch *swatch;
@property(nonatomic) SKColorPickerMode mode;

@end

NS_ASSUME_NONNULL_END

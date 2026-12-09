/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Normal sphere (`Unitvec`, interface_drawing.md section 4 kind 4): a white ball lit from the
 * direction it holds (Blender's `draw_but_UNITVEC`, simple lighting), with a marker where the
 * direction meets the surface. Dragging rotates the direction as Blender's `numedit_but_UNITVEC`
 * (dragging past the rim turns it toward the back); Ctrl snaps each axis to 45° (Ctrl+Shift:
 * 15°) with an alignment haptic. Value as x, y, z (unit length, y up as in Blender).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

@interface SKNormalSphere : SKControl

/** The direction, normalized on set (default 0, 0, 1: toward the viewer). */
@property(nonatomic) CGFloat x, y, z;
- (void)setX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z;

@end

NS_ASSUME_NONNULL_END

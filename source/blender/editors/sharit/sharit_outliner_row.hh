/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch's Outliner row (`sharit_outliner.mm`), for whatever else lists rows the way the Outliner
 * does: the disclosure, the icon, the name, the eye, the indent and the lit row, all from the
 * kit's sizes for the traits (row height, icon size, body font). The SHARiT sculpt rail's Objects
 * panel uses it (the user, 12-03: its rows look as the Outliner's do), so both are one.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKButton.h"

NS_ASSUME_NONNULL_BEGIN

@interface SHOutlinerRowView : UIView
@property(nonatomic) NSInteger rowIndex;
@property(nonatomic, strong) UIImageView *chevron;
@property(nonatomic, strong) UIImageView *icon;
@property(nonatomic, strong) UILabel *name;
@property(nonatomic, strong) SKToggleButton *eye;
/** Blender File's users column: the fake user toggle and the count beside it (an object: the
 * count alone). */
@property(nonatomic, strong) SKToggleButton *fake;
@property(nonatomic, strong) UILabel *users;
/** The warning column: Blender's warning icon; a tap says the warning (Blender's tooltip). */
@property(nonatomic, strong) UIButton *warn;
@property(nonatomic) int depth;
@property(nonatomic) BOOL hasEye;
@property(nonatomic) BOOL hasUsers;
/** View Layer's columns: Blender's buttons, right to left by slot; and the mode column's, left. */
@property(nonatomic, strong) NSMutableArray<SKToggleButton *> *columns;
@property(nonatomic, strong) SKToggleButton *modeButton;
@property(nonatomic) int rightColumns;
@property(nonatomic) BOOL hasModeColumn;
@property(nonatomic) BOOL usersCountOnly;
@property(nonatomic) BOOL dropTarget;
/** A list that shows pictures in its rows (the sculpt rail's Objects panel: each object's own
 * render, a big folder): the icon's side in points, scaled to fit and rounded. 0 (the Outliner):
 * the kit's icon size, the image as it is. */
@property(nonatomic) CGFloat largeIconSize;
/** The eye drawn larger than the kit's icons (-=S=- editors, 12-06: the sculpt rail's Objects
 * panel, the user: "double or triple the size ... it should be pretty big"): the glyph's scale,
 * its column as wide as the glyph needs and never under 44 pt. 0 (the Outliner): the kit's. */
@property(nonatomic) CGFloat eyeScale;

/** A row's height, its icons' size and its name's font, for these traits (the kit's). */
+ (CGFloat)rowHeightForTraits:(UITraitCollection *)traits;
+ (CGFloat)iconSizeForTraits:(UITraitCollection *)traits;
+ (UIFont *)fontForTraits:(UITraitCollection *)traits;
/** How far one level of depth indents a row. */
+ (CGFloat)indentForTraits:(UITraitCollection *)traits;
/** The row's fill: the drop target's, the active row's (lit), a selected row's, else none. */
+ (UIColor *)fillActive:(BOOL)active selected:(BOOL)selected dropTarget:(BOOL)drop;
/** The name's color on that fill. */
+ (UIColor *)nameColorActive:(BOOL)active;
/** The icon's tint: an object's, a collection's (the View Layer's tree), other data's. */
+ (UIColor *)iconTintObject:(BOOL)object collection:(BOOL)collection;
/** The disclosure: a chevron, down when open; none without children. */
- (void)setDisclosure:(BOOL)has_children open:(BOOL)open iconSize:(CGFloat)icon_size;
@end

NS_ASSUME_NONNULL_END

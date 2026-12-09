/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: `Row`. An aligned row of radio items (an expanded enum) is one segmented control:
 * text, icon-only or icon and text segments. Tap picks; dragging across the segments picks the
 * one under the finger as it goes (selection haptic on each change); a cancelled touch puts the
 * old choice back. Enum flags (`allowsMultipleSelection`) toggle segments, and a drag across sets
 * each to the first one's new state.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"
#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKSegmentContent) {
  /** Icon and text when the item has both, else whichever it has. */
  SKSegmentContentAutomatic = 0,
  SKSegmentContentText = 1,
  /** `icon_only` rows (Blender's header toggles such as select modes). */
  SKSegmentContentIcon = 2,
  SKSegmentContentIconAndText = 3,
};

@interface SKSegmentedControl : SKControl

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items;

@property(nonatomic, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic) SKSegmentContent content;

/** The chosen item, -1 for none. Setting it sends no event. */
@property(nonatomic) NSInteger selectedIndex;
/** The chosen item's identifier (nil for none). */
@property(nonatomic, nullable, copy) NSString *selectedIdentifier;

/** Enum flags: any number of segments on. */
@property(nonatomic) BOOL allowsMultipleSelection;
@property(nonatomic, copy) NSIndexSet *selectedIndexes;

/** Controls layer (headers): a glass capsule instead of the field fill. */
@property(nonatomic) BOOL glassBackground;
/** Equal segment widths (Blender's aligned row). NO sizes each to its content. Default YES. */
@property(nonatomic) BOOL equalWidths;

@end

NS_ASSUME_NONNULL_END

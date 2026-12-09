/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The Properties editor's tab rail and the sidebar's category tabs (controls layer, glass):
 * a vertical rail of Blender icons (or a horizontal one), separators between groups, the active
 * tab filled with the accent. Tabs without an icon (sidebar categories: "Item", "Tool", "View")
 * show their name, turned on a vertical rail as in Blender.
 *
 * Tap selects; a swipe along the rail moves to the next or previous tab (the selection follows
 * the finger: down or right is next). A selection haptic plays on every change, and
 * `ValueChanged` is sent. Trackpad and Pencil hover show the tab's name. VoiceOver reads a tab
 * bar ("Modifiers, tab, 8 of 14").
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"
#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

@interface SKTabRail : SKControl

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items vertical:(BOOL)vertical;

/** Tabs in Blender's order; a separator item starts a new group. */
@property(nonatomic, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic, getter=isVertical) BOOL vertical;
/** Glass behind the rail (default YES); NO when it sits on another glass surface. */
@property(nonatomic) BOOL showsGlass;

/** Index into #items (separators count), or -1. */
@property(nonatomic) NSInteger selectedIndex;
@property(nonatomic, nullable, copy) NSString *selectedIdentifier;
- (void)setSelectedIndex:(NSInteger)index animated:(BOOL)animated;

/** Called on a user change (as well as `ValueChanged`). */
@property(nonatomic, nullable, copy) void (^onSelect)(SKEnumItem *item);

/** Moves to the next / previous enabled tab (as the swipe does). */
- (void)selectNext;
- (void)selectPrevious;

@end

NS_ASSUME_NONNULL_END

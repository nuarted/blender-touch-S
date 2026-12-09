/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: pull-down buttons.
 * - `Menu` (enum drop-down) → #SKPullDownButton, kind Menu: the current item and
 *   chevron.up.chevron.down; tap opens a `UIMenu` built from #SKEnumItem with the current item
 *   checked; press-drag-release picks (UIKit's menu). Icon-only variant.
 * - `Popover`, `Block` → #SKPullDownButton, kind Popover: the same look with a down chevron;
 *   a tap sends `PrimaryActionTriggered` for the host to open its popover (Part C's
 *   `SKPopover`).
 * - `Pulldown` (header menu: File, Edit, View…) → #SKMenuBarItem: plain text, glass while
 *   pressed or open; holds a `UIMenu` or sends `PrimaryActionTriggered`.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"
#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKPullDownKind) {
  /** `Menu`: picks an item from #items. */
  SKPullDownKindMenu = 0,
  /** `Popover`, `Block`: sends `PrimaryActionTriggered`. */
  SKPullDownKindPopover = 1,
};

typedef NS_ENUM(NSInteger, SKPullDownStyle) {
  /** Content layer (panels): field fill, text left, chevron right. */
  SKPullDownStyleField = 0,
  /** Controls layer (headers): a glass capsule. */
  SKPullDownStyleGlass = 1,
  /** Emboss None: no background; glass while pressed. */
  SKPullDownStylePlain = 2,
};

@interface SKPullDownButton : SKControl

/** `Menu` over `items`. */
+ (instancetype)menuButtonWithItems:(NSArray<SKEnumItem *> *)items;
/** `Popover` / `Block`. */
+ (instancetype)popoverButtonWithTitle:(nullable NSString *)title icon:(nullable NSString *)icon;

@property(nonatomic) SKPullDownKind kind;
@property(nonatomic) SKPullDownStyle style;

/** Menu kind: the enum items (separators with a name are headings, `children` submenus). */
@property(nonatomic, copy) NSArray<SKEnumItem *> *items;
/** Index into #items, -1 for none. Setting it sends no event. */
@property(nonatomic) NSInteger selectedIndex;
@property(nonatomic, nullable, copy) NSString *selectedIdentifier;
/** The menu's title (the property name), shown at the top of the menu. */
@property(nonatomic, nullable, copy) NSString *menuTitle;

/** Shown text: overrides the current item's name (Popover kind: its title). */
@property(nonatomic, nullable, copy) NSString *title;
/** Shown icon: overrides the current item's icon. */
@property(nonatomic, nullable, copy) NSString *icon;
/** `MenuIconRadio`: the icon and chevron only. */
@property(nonatomic) BOOL iconOnly;
/** No chevron beside the icon: one glyph (a card's Options button, 44 pt). */
@property(nonatomic) BOOL hidesChevron;

@property(nonatomic, readonly, getter=isMenuOpen) BOOL menuOpen;

@end

/** `Pulldown`: a header menu title. */
@interface SKMenuBarItem : SKControl

+ (instancetype)itemWithTitle:(NSString *)title menu:(nullable UIMenu *)menu;

@property(nonatomic, copy) NSString *title;
/** The menu shown on tap; nil sends `PrimaryActionTriggered` instead. */
@property(nonatomic, nullable, copy) UIMenu *menu;
/** Builds the menu when it opens (Blender's menus are drawn on demand); wins over #menu. */
@property(nonatomic, nullable, copy) UIMenu *_Nullable (^menuProvider)(SKMenuBarItem *item);
@property(nonatomic, readonly, getter=isMenuOpen) BOOL menuOpen;

@end

NS_ASSUME_NONNULL_END

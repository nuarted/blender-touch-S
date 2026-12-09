/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Menus (design language section 13, `interface_input.md` section 9).
 *
 * - #SKMenuBuilder turns #SKEnumItem trees (Blender's names and entry order) into system
 *   `UIMenu`s: separators split sections, a named separator is a section heading, checked items
 *   get a check mark, disabled items are dimmed, children are submenus, and shortcuts show
 *   (as the subtitle) only while a hardware keyboard is attached. System menus are used when a
 *   menu holds only plain items.
 * - #SKMenuPopover is the glass list for long menus and menus that need type-to-search: a
 *   search field at the top, keyboard navigation (arrows, Return, ← back, → into a submenu),
 *   submenus that slide in to the side on tap with one level visible at a time (never
 *   cascading), press-drag-release picking, and a selection haptic on pick.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^SKMenuHandler)(SKEnumItem *item);

@interface SKMenuBuilder : NSObject

/** A system menu for `items`. `source` (optional) is where the pick's selection haptic plays. */
+ (UIMenu *)menuWithTitle:(nullable NSString *)title
                    items:(NSArray<SKEnumItem *> *)items
               sourceView:(nullable UIView *)source
                  handler:(SKMenuHandler)handler;

/** The elements alone (to merge into another menu, e.g. a context menu). */
+ (NSArray<UIMenuElement *> *)elementsForItems:(NSArray<SKEnumItem *> *)items
                                    sourceView:(nullable UIView *)source
                                       handler:(SKMenuHandler)handler;

/** Makes `button` open the menu on tap (a header pull-down). The menu is rebuilt each time it
 * opens, so shortcuts follow the keyboard and `items_provider` can return the current state. */
+ (void)configureButton:(UIButton *)button
                  title:(nullable NSString *)title
                  items:(NSArray<SKEnumItem *> *_Nonnull (^)(void))items_provider
                handler:(SKMenuHandler)handler;

/** YES when a menu is better as an #SKMenuPopover: long enough to need type-to-search. */
+ (BOOL)prefersPopoverForItems:(NSArray<SKEnumItem *> *)items;

/** YES when a hardware keyboard is attached (`GCKeyboard.coalescedKeyboard`). */
@property(class, nonatomic, readonly) BOOL hardwareKeyboardAttached;

@end

@interface SKMenuPopover : UIView

/** Presents `items` in a glass menu below (or beside) `source`. */
+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(nullable NSString *)title
                    fromView:(UIView *)source
                     handler:(SKMenuHandler)handler;

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(nullable NSString *)title
                    fromRect:(CGRect)rect
                      inView:(UIView *)view
                     handler:(SKMenuHandler)handler;

/** A submenu of `owner`, beside it and level with `item`'s row (#SKPopover's submenu: toward
 * the side with room, the owner still shown). For an item with `opensSubmenu`, when the owner's
 * `onSubmenu` asked for it. A pick in it closes the owner too; closing the owner closes it. */
+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(nullable NSString *)title
                asSubmenuOf:(SKMenuPopover *)owner
                        item:(SKEnumItem *)item
                     handler:(SKMenuHandler)handler;

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items title:(nullable NSString *)title;

@property(nonatomic, readonly, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic, nullable, copy) SKMenuHandler handler;
/** Called when the menu closes without a pick. */
@property(nonatomic, nullable, copy) void (^onCancel)(void);
/** An item with `opensSubmenu` was tapped, or a hover rested on it: its owner builds the
 * submenu and presents it with #presentItems:title:asSubmenuOf:item:handler:. The menu stays
 * open, the row under the highlight. Not called again for the item whose submenu is open. */
@property(nonatomic, nullable, copy) void (^onSubmenu)(SKEnumItem *item);
/** A hover rested on another row while a submenu was open: the submenu is to close (its owner
 * closes it; the menu has already taken the highlight off its row). */
@property(nonatomic, nullable, copy) void (^onSubmenuClose)(void);
/** The item whose submenu is open or asked for (nil: none). */
@property(nonatomic, readonly, nullable) SKEnumItem *openSubmenuItem;
/** A row's context menu is asked for (a finger resting on it, VoiceOver's "Options"): its
 * owner opens it (-=S=- 12-07). Nil: no context menus. */
@property(nonatomic, nullable, copy) void (^onContextItem)(SKEnumItem *item);
/** The item lit by the hover (the Pencil above it, a pointer) or the keyboard now (nil: none):
 * the Pencil's squeeze opens its context menu (-=S=- 12-07). */
@property(nonatomic, readonly, nullable) SKEnumItem *highlightedItem;
/** The row of `item` in `view`'s coordinates (CGRectNull when not shown). */
- (CGRect)rectForItem:(SKEnumItem *)item inView:(UIView *)view;
/** The submenu asked for will not come (its owner could not build it). */
- (void)submenuDidNotOpen;
/** In a submenu: the menu it is shown beside, and that menu's item it belongs to (else nil). */
@property(nonatomic, readonly, nullable) SKMenuPopover *ownerMenu;
@property(nonatomic, readonly, nullable) SKEnumItem *ownerItem;

/** Shows the search field. Default: YES when the menu has 12 items or more in all levels. */
@property(nonatomic) BOOL searchable;

/** Press-drag-release from the button that opened the menu: the button forwards its touch
 * (window coordinates); release on an item picks it, on a submenu opens it. */
- (void)trackPointInWindow:(CGPoint)point;
- (void)releaseAtPointInWindow:(CGPoint)point;

/** Preferred size for the current level. */
- (CGSize)preferredSize;

@end

NS_ASSUME_NONNULL_END

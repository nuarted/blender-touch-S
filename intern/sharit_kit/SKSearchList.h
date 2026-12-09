/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The searchable list popover Blender uses for data-block pickers (`template_ID` browse,
 * `template_search`), `prop_search`, enum search (`invoke_search_popup`) and operator / menu
 * search (F3): a search field, filtered rows with icon, name and an optional detail (user
 * count, menu path, shortcut), fuzzy prefix and word matching (#SKFuzzyMatch), an optional
 * "New" row. Picking calls a block. Keyboard: type, ↑ ↓, Return, Escape.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SKSearchItem : NSObject

+ (instancetype)itemWithIdentifier:(NSString *)identifier
                              name:(NSString *)name
                              icon:(nullable NSString *)icon;

/** RNA identifier, ID name or operator idname. */
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *name;
/** Blender icon name, or nil. */
@property(nonatomic, nullable, copy) NSString *icon;
/** Right-aligned secondary text: "2" users, "Object ▸ Apply", "Ctrl A". */
@property(nonatomic, nullable, copy) NSString *detail;
/** VoiceOver hint (the item's description). */
@property(nonatomic, nullable, copy) NSString *hint;
@property(nonatomic, getter=isEnabled) BOOL enabled; /* Default YES. */
@property(nonatomic, nullable, strong) id representedObject;

@end

/** Host-supplied results for a query (Blender's search update callbacks). */
typedef NSArray<SKSearchItem *> *_Nonnull (^SKSearchUpdateHandler)(NSString *query);

@interface SKSearchList : UIView

- (instancetype)initWithItems:(NSArray<SKSearchItem *> *)items;

/** All items; with no #updateHandler the list filters these with #SKFuzzyMatch. */
@property(nonatomic, copy) NSArray<SKSearchItem *> *items;
/** When set, called for every query; its results are shown in its order. */
@property(nonatomic, nullable, copy) SKSearchUpdateHandler updateHandler;

/** Optional heading above the field ("Browse Material"). */
@property(nonatomic, nullable, copy) NSString *title;
@property(nonatomic, nullable, copy) NSString *placeholder;
/** The current value (check mark). */
@property(nonatomic, nullable, copy) NSString *currentIdentifier;
/** Shows a "New" row at the top with this title (nil hides it). With a query typed it reads
 * `New "query"`. */
@property(nonatomic, nullable, copy) NSString *createItemTitle;
/** Focus the field on open even without a hardware keyboard (operator search). Default NO:
 * pickers open without the software keyboard; with a hardware keyboard the field always takes
 * the typing. */
@property(nonatomic) BOOL focusesSearchOnPresent;

@property(nonatomic, nullable, copy) void (^onPick)(SKSearchItem *item);
@property(nonatomic, nullable, copy) void (^onNew)(NSString *query);
@property(nonatomic, nullable, copy) void (^onCancel)(void);

/** Rows visible before the list scrolls (default 12). */
@property(nonatomic) NSInteger visibleRows;
/** Popover width (default 320). */
@property(nonatomic) CGFloat preferredWidth;

- (void)presentFromView:(UIView *)source;
- (void)presentFromRect:(CGRect)rect inView:(UIView *)view;

/** Convenience: builds, presents and returns a list. */
+ (instancetype)presentFromView:(UIView *)source
                          items:(NSArray<SKSearchItem *> *)items
                        handler:(void (^)(SKSearchItem *item))handler;

@end

NS_ASSUME_NONNULL_END

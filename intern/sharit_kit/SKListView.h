/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Blender's UI list (`template_list`: `ListRow`, `ListBox`) and tree views (`ViewItem`: asset
 * catalogs, bone collections, light linking) as one native list in the content layer.
 *
 * - Rows: disclosure chevron and indentation for trees, icon, name, trailing toggles (Blender's
 *   restrict columns: visibility, selectability, …). The active row is filled with the accent.
 * - Tap activates a row. Double-tap renames it inline with the system keyboard (Return or
 *   tapping elsewhere commits, Escape cancels).
 * - Hold then drag reorders a row among its siblings (pick-up and drop haptics); hold then lift
 *   (or a secondary click) opens the row's menu.
 * - At the bottom, as in Blender: a disclosure for the filter options (filter by name, invert,
 *   sort by name, reverse) and a resize grip; dragging the grip changes the visible row count.
 * - Rows follow pinch scale and density (#SKPinchScaleHost and the kit's traits).
 * - VoiceOver: each row reads its name and state, with Rename, the toggles, Expand / Collapse
 *   and Move Up / Move Down as custom actions. A hardware keyboard moves the active row with
 *   the arrows (focus).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKItems.h"

NS_ASSUME_NONNULL_BEGIN

/** A trailing toggle on a row (Blender's restrict columns: `hide_viewport`, `hide_select`…). */
@interface SKListToggle : NSObject
+ (instancetype)toggleWithIdentifier:(NSString *)identifier
                                name:(NSString *)name
                              onIcon:(NSString *)on_icon
                             offIcon:(NSString *)off_icon;
@property(nonatomic, copy) NSString *identifier;
/** VoiceOver and tooltip name ("Disable in Viewports"). */
@property(nonatomic, copy) NSString *name;
/** Blender icons for the two states (e.g. "HIDE_OFF" / "HIDE_ON"). */
@property(nonatomic, copy) NSString *onIcon;
@property(nonatomic, copy) NSString *offIcon;
@property(nonatomic, getter=isOn) BOOL on;
@end

@interface SKListItem : NSObject
+ (instancetype)itemWithIdentifier:(NSString *)identifier
                              name:(NSString *)name
                              icon:(nullable NSString *)icon;
/** Unique within the list. */
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, nullable, copy) NSString *icon;
/** Right-aligned secondary text (a weight, a count), or nil. */
@property(nonatomic, nullable, copy) NSString *detail;
@property(nonatomic, nullable, copy) NSArray<SKListToggle *> *toggles;
/** Tree children (`ViewItem` trees), or nil. */
@property(nonatomic, nullable, copy) NSArray<SKListItem *> *children;
@property(nonatomic, getter=isExpanded) BOOL expanded;
/** Dimmed, as Blender draws inactive items (a disabled modifier, an excluded collection). */
@property(nonatomic, getter=isInactive) BOOL inactive;
/** Double-tap renames (default YES). */
@property(nonatomic, getter=isRenamable) BOOL renamable;
@property(nonatomic, nullable, strong) id representedObject;
@end

@interface SKListView : UIView

@property(nonatomic, copy) NSArray<SKListItem *> *items;
/** The active item (accent fill). */
@property(nonatomic, nullable, copy) NSString *activeIdentifier;

/** Rows shown before the list scrolls (Blender's `rows`, default 5); the grip changes it. */
@property(nonatomic) NSInteger visibleRows;
@property(nonatomic) NSInteger minimumRows; /* Default 1. */
@property(nonatomic) NSInteger maximumRows; /* Default 20. */

@property(nonatomic) BOOL allowsReorder; /* Default YES. */
@property(nonatomic) BOOL allowsRename;  /* Default YES. */
/** The filter options row is open. */
@property(nonatomic) BOOL showsFilterOptions;
@property(nonatomic, copy) NSString *filterText;
@property(nonatomic) BOOL filterInvert;
@property(nonatomic) BOOL sortAlphabetical;
@property(nonatomic) BOOL sortReverse;

@property(nonatomic, nullable, copy) void (^onActivate)(SKListItem *item);
/** Return NO to refuse the name (an error haptic plays and the old name stays). */
@property(nonatomic, nullable, copy) BOOL (^onRename)(SKListItem *item, NSString *name);
@property(nonatomic, nullable, copy) void (^onToggle)(SKListItem *item, SKListToggle *toggle);
/** `item` moved to `index` among the children of `parent` (nil: the top level). The list has
 * already reordered its items. */
@property(nonatomic, nullable, copy) void (^onMove)
    (SKListItem *item, NSInteger index, SKListItem *_Nullable parent);
@property(nonatomic, nullable, copy) void (^onExpand)(SKListItem *item, BOOL expanded);
/** The grip changed the row count (remember it, as Blender stores `list_grip`). */
@property(nonatomic, nullable, copy) void (^onRowsChanged)(NSInteger rows);
/** The row menu (hold then lift, secondary click): items, then the pick. */
@property(nonatomic, nullable, copy) NSArray<SKEnumItem *> *_Nullable (^rowMenuItems)
    (SKListItem *item);
@property(nonatomic, nullable, copy) void (^onRowMenuPick)(SKListItem *item, SKEnumItem *pick);

/** Rebuilds the rows from #items (after the host changed them). */
- (void)reloadData;
/** Starts renaming the item's row. */
- (void)beginRenamingItem:(SKListItem *)item;

@end

NS_ASSUME_NONNULL_END

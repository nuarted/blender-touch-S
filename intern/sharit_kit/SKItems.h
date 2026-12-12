/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Shared models: enum items (segmented controls, pull-downs, menus, pies, tab rails) and icons.
 *
 * Icons are Blender's (decision 10, D7): inside Blender, #SKIcons.provider renders Blender's
 * SVG icons as template images; the gallery reads the same SVGs from its asset catalog. System
 * glyphs (chevrons, check mark, close, search, plus, minus, more) are SF Symbols.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/** One item of an enum, menu, pie or tab rail. */
@interface SKEnumItem : NSObject

+ (instancetype)itemWithIdentifier:(NSString *)identifier
                              name:(NSString *)name
                              icon:(nullable NSString *)icon;
/** A separator (menus); a separator with a name is a heading. */
+ (instancetype)separatorWithName:(nullable NSString *)name;

/** Blender's identifier (RNA enum identifier or operator idname). */
@property(nonatomic, copy) NSString *identifier;
/** Display name (UI name). */
@property(nonatomic, copy) NSString *name;
/** Blender icon name (e.g. "MESH_CUBE"), or nil. */
@property(nonatomic, nullable, copy) NSString *icon;
/** Description (tooltip, VoiceOver hint). */
@property(nonatomic, nullable, copy) NSString *itemDescription;
/** Enum value. */
@property(nonatomic) NSInteger value;
/** Shortcut text, shown only with a hardware keyboard attached. */
@property(nonatomic, nullable, copy) NSString *shortcut;
@property(nonatomic, getter=isSeparator) BOOL separator;
@property(nonatomic, getter=isEnabled) BOOL enabled; /* Default YES. */
/** A destructive action (Delete): a menu shows it in red, as the system's own do. */
@property(nonatomic, getter=isDestructive) BOOL destructive;
/** Checked / current (menus with check marks, radio menus). */
@property(nonatomic, getter=isChecked) BOOL checked;
/** Submenu items (menus only). */
@property(nonatomic, nullable, copy) NSArray<SKEnumItem *> *children;
/** The item opens a submenu whose items are not known yet (its owner builds it when asked:
 * #SKMenuPopover's `onSubmenu`). */
@property(nonatomic) BOOL opensSubmenu;

@end

typedef UIImage *_Nullable (^SKIconProvider)(NSString *name, CGFloat point_size);

@interface SKIcons : NSObject

/** Inside Blender: renders Blender's icon by name. Default: the app's asset catalog. */
@property(class, nonatomic, nullable, copy) SKIconProvider provider;

/** A template image of Blender's icon `name` at `point_size`, or an SF Symbol stand-in when no
 * icon is found (logged once). */
+ (nullable UIImage *)icon:(nullable NSString *)name size:(CGFloat)point_size;

/** An SF Symbol for a system glyph. */
+ (nullable UIImage *)symbol:(NSString *)name size:(CGFloat)point_size;

@end

/** -=S=- (interface, 12-09) The app's one More glyph, an SF Symbol name: Apple's plain ellipsis,
 * as a More button in a Liquid Glass bar draws it (the glass gives its shape). Every button that
 * opens a menu of more choices uses it (the user, 12-09: "replace the hamburger menus with Apple
 * standard"). */
extern NSString *const SKMoreSymbol;

/** What VoiceOver should say for words written another way on screen: each key, where it
 * appears in a text, is said as its value (the app sets its name: "-=S=-" is said "S"). Empty by
 * default. */
@interface SKSpokenNames : NSObject
@property(class, nonatomic, copy) NSDictionary<NSString *, NSString *> *names;
@end

/** `text` as VoiceOver should say it (#SKSpokenNames); nil stays nil. Every accessibility label
 * the kit takes from a shown title goes through it. */
FOUNDATION_EXPORT NSString *_Nullable SKSpoken(NSString *_Nullable text);

NS_ASSUME_NONNULL_END

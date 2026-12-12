/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The list inside the kit's glass menus and search popovers (#SKMenuPopover, #SKSearchList):
 * rows with icon, name, detail (shortcut, user count, menu path), check mark or submenu
 * chevron; headings and separators; a highlight that follows the keyboard, the trackpad or
 * Pencil hover and a dragging finger; picking by tap or press-drag-release.
 *
 * Also the fuzzy matching Blender's search uses (word prefixes first, then substrings, then
 * letters in order), shared by every search field in the kit.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKOverlayRowKind) {
  SKOverlayRowItem = 0,
  SKOverlayRowHeading = 1,
  SKOverlayRowSeparator = 2,
  /** "‹ Parent" at the top of a submenu. */
  SKOverlayRowBack = 3,
  /** "New" in data-block pickers (a plus icon, accent text). */
  SKOverlayRowNew = 4,
};

@interface SKOverlayRow : NSObject
@property(nonatomic) SKOverlayRowKind kind;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, nullable, copy) NSString *detail;
/** Blender icon name, or nil. */
@property(nonatomic, nullable, copy) NSString *icon;
/** An SF Symbol instead of a Blender icon (system glyphs: plus, chevron). */
@property(nonatomic, nullable, copy) NSString *symbol;
@property(nonatomic, nullable, copy) NSString *hint;
@property(nonatomic, getter=isChecked) BOOL checked;
@property(nonatomic, getter=isEnabled) BOOL enabled; /* Default YES. */
@property(nonatomic) BOOL hasChildren;
/** Ranges of #title matched by the search (drawn in the primary label color, the rest
 * secondary), as NSValue-wrapped NSRange. */
@property(nonatomic, nullable, copy) NSArray<NSValue *> *matchedRanges;
@property(nonatomic, nullable, strong) id payload;

+ (instancetype)rowWithKind:(SKOverlayRowKind)kind title:(NSString *)title;
/** Items, Back and New rows can be highlighted and picked. */
@property(nonatomic, readonly, getter=isSelectable) BOOL selectable;
@end

@interface SKOverlayListView : UIView

@property(nonatomic, copy) NSArray<SKOverlayRow *> *rows;
/** -1 for none. */
@property(nonatomic) NSInteger highlightedIndex;
/** The row whose submenu is open (-1: none): it keeps the highlight while the pointer is in the
 * submenu, and its arrow. */
@property(nonatomic) NSInteger openIndex;
/** The side this list's submenus open on (-=S=- 12-09): NO, the right (the arrows trailing,
 * pointing right), YES, the left (leading, pointing left). The menu sets it as a submenu opens. */
@property(nonatomic) BOOL submenuLeading;
/** The highlight: one piece of the kit's glass, tinted with the accent, that moves from row to
 * row (it is not made again for each row). Hidden while no row is highlighted or open. */
@property(nonatomic, readonly) UIView *highlightView;
/** A hover (the Pencil above the screen, a pointer) has rested on one selectable row for the
 * dwell (a third of a second, as the system's menus wait before a submenu opens): a menu opens
 * that row's submenu, or closes the one open for another row. */
@property(nonatomic, nullable, copy) void (^onDwell)(SKOverlayRow *row, NSInteger index);
/** The hover's own handler: a point in this view while the hover is over the list (`active`),
 * and once when it leaves. The system's hover recognizer calls it; so does the test bench,
 * which cannot make a hover event. */
- (void)hoverAtPoint:(CGPoint)point active:(BOOL)active;
/** A row's context menu is asked for (-=S=- 12-07): a finger resting still on a selectable
 * row for #SKOverlayListContextHold (iPadOS's own context-menu timing; that release picks
 * nothing), or VoiceOver's "Options" action on the row. Nil: no context menus. */
@property(nonatomic, nullable, copy) void (^onContext)(SKOverlayRow *row, NSInteger index);
/** Called on a pick (tap, release after a drag, Return). */
@property(nonatomic, nullable, copy) void (^onPick)(SKOverlayRow *row, NSInteger index);

@property(nonatomic, readonly) UITableView *tableView;

/** Height that shows every row (for sizing the popover). */
- (CGFloat)contentHeight;
/** Height of one item row for the current traits. */
- (CGFloat)itemRowHeight;

/** Keyboard navigation: moves the highlight by `delta` selectable rows (wraps, as Blender's
 * `BLOCK_LOOP`), scrolling it into view. */
- (void)moveHighlight:(NSInteger)delta;
/** Picks the highlighted row (Return). */
- (BOOL)pickHighlighted;

/** Press-drag-release from the button that opened the list: the host forwards its touch. */
- (void)trackPointInWindow:(CGPoint)point;
- (void)releaseAtPointInWindow:(CGPoint)point;

/** The row's frame in this view's coordinates (haptics location). */
- (CGRect)rectForRowAtIndex:(NSInteger)index;

@end

/**
 * Blender-style search match: 0 when `query` does not match `text`, else a score (higher is
 * better). Every query word must match: as the prefix of a word in `text` (best), anywhere in
 * it, or as its letters in order. Case and diacritics are ignored. `r_ranges` receives the
 * matched ranges of `text` for highlighting.
 */
NSInteger SKFuzzyMatch(NSString *query,
                       NSString *text,
                       NSArray<NSValue *> *_Nullable *_Nullable r_ranges);

/** YES when a hardware keyboard is attached (GameController's coalesced keyboard). */
BOOL SKHardwareKeyboardAttached(void);

NS_ASSUME_NONNULL_END

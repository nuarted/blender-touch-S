/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The structure of SHARiT's panels (decision 15): property rows, sections (Blender's panels and
 * sub-panels and layout panels) and a section stack (a Properties tab, a sidebar category, or a
 * modifier stack that reorders).
 *
 * Content layer: solid materials, no glass. Sections are #2C2C2E with 12 pt corners; rows follow
 * density and pinch scale through the kit's traits.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKTheme.h"

NS_ASSUME_NONNULL_BEGIN

/**
 * One property row in Blender's split layout (`use_property_split`): the label right-aligned in
 * the left column, the control on the right, the decorator (keyframe dot) at the far right.
 */
@interface SKPropertyRow : UIView

- (instancetype)initWithLabel:(nullable NSString *)label
                      control:(UIView *)control
                    decorator:(nullable UIView *)decorator;

@property(nonatomic, nullable, copy) NSString *label;
@property(nonatomic, readonly) UIView *control;
@property(nonatomic, nullable, readonly) UIView *decorator;
/** Left column fraction (Blender's split factor, 0.4). 0 puts the control full width. */
@property(nonatomic) CGFloat splitFraction;
/** Reserve the decorator column even without a decorator, so controls line up (default YES). */
@property(nonatomic) BOOL reservesDecoratorSpace;
/** Rows that share a label column (Blender's aligned columns): only the first shows the label. */
@property(nonatomic, getter=isLabelHidden) BOOL labelHidden;
/** Dimmed by property search or inactive. */
@property(nonatomic) CGFloat contentAlpha;

@end

@class SKSection;
typedef void (^SKSectionToggleHandler)(SKSection *section, BOOL expanded);

/** A collapsible panel: header (disclosure, title, header controls, optional reorder grip) and a
 * body of rows, labels, sub-sections. */
@interface SKSection : UIView

- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier;

@property(nonatomic, copy) NSString *title;
/** Blender's panel idname (or layout panel idname), for remembering the open state. */
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, getter=isExpanded) BOOL expanded;
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated;
/** A card with no header (a lone button, a headerless group of rows): the header takes no room
 * and the rows get the same padding above as below. Hiding #headerView alone leaves its height
 * as empty space above the first row. */
@property(nonatomic, getter=isHeaderHidden) BOOL headerHidden;

/** The section sits on glass (a rail card, a popover), not on a solid page: no opaque
 * #SKTheme section card behind it, a faint white fill instead (concentric with a card whose
 * margin is 10 pt: 12 pt corners, 8 for a sub-panel), and under Increase Contrast a 1 pt light
 * border as the glass has. Apple: glass holds controls; grouping on it is a fill, not a slab. */
@property(nonatomic, getter=isOnGlass) BOOL onGlass;
/** A sub-panel: indented, lighter background, smaller title. */
@property(nonatomic, getter=isSubsection) BOOL subsection;
/** Rows as they sit on something that is the card already (a node's body, a socket's value on a
 * node): no card behind them, no padding around them, no gap between them, and no column kept
 * for keyframe dots. Set before the rows are added. */
@property(nonatomic, getter=isPlain) BOOL plain;
/** Controls in the header after the title (e.g. the check box that enables the feature). */
@property(nonatomic, copy) NSArray<UIView *> *headerAccessoryViews;
/** A control left of the title (Blender's `draw_header` check box sits before the title). */
@property(nonatomic, nullable, strong) UIView *headerLeadingView;
/** Shows a reorder grip at the header's right (instanced panels: modifiers, constraints). */
@property(nonatomic) BOOL showsReorderGrip;
/** Called when the user opens or closes the section. */
@property(nonatomic, nullable, copy) SKSectionToggleHandler onToggle;

/** Body content, in order. */
- (void)addRow:(UIView *)row;
- (void)insertRow:(UIView *)row atIndex:(NSUInteger)index;
- (void)removeAllRows;
@property(nonatomic, readonly) NSArray<UIView *> *rows;

/** The header view (for hit tests and drags). */
@property(nonatomic, readonly) UIView *headerView;

@end

typedef void (^SKSectionReorderHandler)(NSUInteger from_index, NSUInteger to_index);

/** A vertical stack of sections in a scroll view: a Properties tab or a sidebar category. */
@interface SKSectionStack : UIView

@property(nonatomic, readonly) UIScrollView *scrollView;
@property(nonatomic, readonly) NSArray<SKSection *> *sections;

- (void)addSection:(SKSection *)section;
- (void)removeAllSections;
/** Arbitrary views between sections (a header row, a data-block picker, a list). */
- (void)addView:(UIView *)view;

/** Hold-then-drag on a header with a grip moves the section; called on drop. */
@property(nonatomic, nullable, copy) SKSectionReorderHandler onReorder;

/** Drag across headers opens or closes every section passed (Blender's drag-collapse). */
@property(nonatomic) BOOL allowsDragCollapse; /* Default YES. */
/** No margin around the sections and no gap between them (see #SKSection.plain): the stack is
 * exactly as tall as its rows. */
@property(nonatomic, getter=isPlain) BOOL plain;
/** Every section of the stack, now and added later, on glass (#SKSection.onGlass). */
@property(nonatomic, getter=isOnGlass) BOOL onGlass;

@end

NS_ASSUME_NONNULL_END

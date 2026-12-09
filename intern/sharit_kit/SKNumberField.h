/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: `Num` and `NumSlider` (#SKNumberField) and grouped columns of them (#SKFieldStack).
 *
 * Drag sideways to scrub with Blender's math (`numedit_but_NUM`, `numedit_but_SLI` in
 * `interface_handlers.cc`): a float moves 0.01 × step per point, Shift is ×0.1 precision, Ctrl
 * snaps as `numedit_apply_snapf` (Ctrl+Shift finer), log and cubic scales, integer drag rates by
 * soft range. The drag stops at the soft limits (dragging back moves away at once, as Blender's
 * "fake moving the click start"); typed values are clamped to the hard limits. A limit haptic
 * plays once per crossing, an alignment haptic when the snapped value steps.
 *
 * The scrub starts only after a small horizontal movement; mostly vertical movement leaves the
 * touch to an enclosing scroll view. A tap types: #padPresenter (Part C's number pad) or an
 * inline field with the system keyboard. No stepper arrows.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKModifiers.h"

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKNumberScale) {
  SKNumberScaleLinear,
  SKNumberScaleLog,
  SKNumberScaleCubic
};

@interface SKNumberField : SKControl

@property(nonatomic) double value;
/** Defaults: hard and soft limits ±DBL_MAX (none). Soft limits are kept inside the hard ones. */
@property(nonatomic) double hardMin, hardMax, softMin, softMax;
@property(nonatomic) double step;            /* Blender's step: a drag changes 0.01 × step per point. */
@property(nonatomic) NSInteger precision;    /* Decimals shown. */
@property(nonatomic, getter=isInteger) BOOL integer;
@property(nonatomic) SKNumberScale scale;
@property(nonatomic) BOOL showsSlider;       /* NumSlider: fill between softMin and softMax. */
@property(nonatomic, nullable, copy) NSString *label;      /* Inside, left ("X", "Radius"). */
@property(nonatomic, nullable, copy) NSString *unitSuffix; /* Default formatter: "m", "°". */
@property(nonatomic, nullable, copy) NSString *_Nonnull (^formatter)(double value);
@property(nonatomic, nullable, copy) BOOL (^parser)(NSString *text, double *out_value);
@property(nonatomic, nullable, copy) UIColor *axisColor;   /* Grouped stacks: a colored axis letter. */
/** Tap to type: called with the field (Part C's number pad installs itself here). When nil,
 * the field edits inline with the system keyboard. */
@property(class, nonatomic, nullable, copy) void (^padPresenter)(SKNumberField *field);
- (NSString *)displayText;   /* Formatted value. */
- (NSString *)editText;      /* Full-precision text for typing. */
- (void)beginTypedEdit;      /* Sends EditingDidBegin. */
- (BOOL)commitTypedText:(NSString *)text; /* Parse (parser, else default arithmetic expression),
                                             clamp to hard limits, set, send ValueChanged and
                                             EditingDidEnd; on bad input NO + error haptic. */
- (void)cancelTypedEdit;     /* Restores the value, sends SKControlEventEditingCancelled. */

/* Additions to the contract. */

/** YES between #beginTypedEdit and the commit or cancel. */
@property(nonatomic, readonly, getter=isTypedEditing) BOOL typedEditing;
/** While a typed edit runs without the inline text field (the number pad): the text typed so far,
 * shown in the field in place of the value (nil: the value). Cleared when the edit ends. */
@property(nonatomic, nullable, copy) NSString *liveText;
/** In a typed edit: types with the system keyboard in the field itself (what a #padPresenter
 * does with a hardware keyboard attached). */
- (void)beginKeyboardEdit;
/** YES while a scrub runs. */
@property(nonatomic, readonly, getter=isDragging) BOOL dragging;

/** Fault finding (the iPad's "first Radius drag does nothing", 12-01; goes when that is closed):
 * told what a touch on the field did or why it was refused. Nil (every other field): nothing. */
@property(nonatomic, nullable, copy) void (^sk_traceHandler)(NSString *what);
/** For the scrub recognizer: one line to #sk_traceHandler. */
- (void)sk_trace:(NSString *)what;

/** The default parser: + − × ÷ (and * / ^), parentheses, unary minus, π, decimal comma when
 * there is no point; `unit_suffix` and spaces are stripped. No Python. */
+ (BOOL)evaluateExpression:(NSString *)text
                unitSuffix:(nullable NSString *)unit_suffix
                     value:(double *)out_value;

@end

/**
 * A grouped column of number fields (Location X/Y/Z): one rounded container with hairline
 * separators; axis letters colored by #SKTheme axisColor:. Multi-edit (Blender's
 * `USE_DRAG_MULTINUM`): hold, drag down the stack to select several fields, then drag sideways
 * to change them all by the same delta (or the same factor with #proportional). Lifting after
 * selecting without a sideways drag types one value for all of them.
 */
@interface SKFieldStack : UIView

- (instancetype)initWithFields:(NSArray<SKNumberField *> *)fields;
/** Fields labeled `labels` ("X", "Y", "Z", "W") with axis colors. */
+ (instancetype)vectorStackWithLabels:(NSArray<NSString *> *)labels;

@property(nonatomic, readonly, copy) NSArray<SKNumberField *> *fields;
/** The property name ("Location"): the VoiceOver group label and each field's label prefix. */
@property(nonatomic, nullable, copy) NSString *title;
/** Default YES. */
@property(nonatomic) BOOL multiEditEnabled;
/** Multi-edit scales the others by the dragged field's ratio (Blender does this for lengths and
 * `PROP_PROPORTIONAL` properties). */
@property(nonatomic) BOOL proportional;

@end

/**
 * The paths a touch takes, callable directly (SHARiT's self-tests drive these to check drag
 * math, precision, snapping and multi-edit end to end, through the same code as a finger).
 */
@interface SKNumberField (SKDragPath)
- (void)sk_dragBeginAtX:(CGFloat)x;
- (BOOL)sk_dragMoveToX:(CGFloat)x modifiers:(SKModifierFlags)mods;
- (void)sk_dragEndCancelled:(BOOL)cancelled;
@end

@interface SKFieldStack (SKDragPath)
/** As a hold then a drag down the stack would select (`primary` is the held field). */
- (void)sk_selectRange:(NSRange)range primary:(NSUInteger)primary;
- (void)sk_multiDragBeginAtX:(CGFloat)x;
- (void)sk_multiDragMoveToX:(CGFloat)x modifiers:(SKModifierFlags)mods;
- (void)sk_multiDragEnd;
@end

NS_ASSUME_NONNULL_END

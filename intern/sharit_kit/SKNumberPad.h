/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * SHARiT's number entry (decision 14, "Numbers"): a glass pad beside the field with digits, the
 * decimal point, sign change, + − × ÷, parentheses, backspace, clear, the field's unit buttons
 * (m, cm, mm, °, rad, % as the host lists them), π, Cancel and Done. It shows the field's name,
 * the expression and a live preview of the result, so Blender's expressions and units keep
 * working.
 *
 * - Done (or Return) calls `-[SKNumberField commitTypedText:]`; on bad input the pad stays open.
 * - Cancel (or Escape) calls `-[SKNumberField cancelTypedEdit]`.
 * - Tapping outside applies, the iOS way (and so does opening another popover).
 * - A hardware keyboard types into it: digits, operators, parentheses, unit letters, Backspace.
 *
 * The pad opens with the field's full-precision text selected: a digit replaces it, an
 * operator or unit continues it.
 *
 * What is committed: when the field has its own `parser` (inside Blender: units and Python
 * expressions), the expression text in ASCII ("pi", "*", "/"); otherwise the pad evaluates the
 * expression itself and commits the number in the field's display unit.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class SKNumberField;

/** One unit button: its symbol, and how many of the field's display unit one of it is
 * (cm on a meter field: 0.01; rad on a degree field: 57.29…). */
@interface SKNumberPadUnit : NSObject
+ (instancetype)unitWithSymbol:(NSString *)symbol factor:(double)factor;
@property(nonatomic, readonly, copy) NSString *symbol;
@property(nonatomic, readonly) double factor;
/** VoiceOver name ("centimeters"); defaults from the symbol. */
@property(nonatomic, nullable, copy) NSString *spokenName;
@end

@interface SKNumberPad : UIView

/** Makes every #SKNumberField open this pad on tap (sets `SKNumberField.padPresenter`). The
 * field's `beginTypedEdit` sends `EditingDidBegin` and then calls the presenter, so to open the
 * pad from code call `-[SKNumberField beginTypedEdit]`. */
+ (void)install;

/** Opens the pad beside `field` (closing any other popover). The field must already be in a
 * typed edit (`beginTypedEdit` calls this through the presenter). */
+ (nullable instancetype)presentForField:(SKNumberField *)field;

/** A pad for `field` to show inside another popover (the color picker swaps its content for
 * it, so popovers never stack). The field must already be in a typed edit. Done and Cancel
 * call `on_finish` instead of closing a popover. Use #sizeThatFits: for its size. */
+ (instancetype)embeddedPadForField:(SKNumberField *)field
                           onFinish:(void (^)(void))on_finish;

/** What a tap outside does: applies, or restores on bad input. For embedded pads whose host
 * closes. */
- (void)applyFromOutside;

/** The pad that is open now, if any. */
@property(class, nonatomic, readonly, nullable) SKNumberPad *current;

/** The keys play the system keyboard's click (HIG, Virtual keyboards: "Play the standard keyboard
 * sound while people type"; the user's Keyboard Clicks setting decides): a presented pad takes
 * the first responder with an empty input view that enables input clicks. Default YES. */
@property(class, nonatomic) BOOL inputClicks;

/** Unit buttons for a field. When none are set, they follow its `unitSuffix`: "m" (or another
 * length) → m, cm, mm; "°" → °, rad; "%" → %. An empty array shows none. */
+ (void)setUnits:(nullable NSArray<SKNumberPadUnit *> *)units forField:(SKNumberField *)field;
+ (NSArray<SKNumberPadUnit *> *)unitsForField:(SKNumberField *)field;

/** Evaluates a pad expression (numbers, + − × ÷ ^, parentheses, π, units, implicit
 * multiplication) in the display unit. NO when it doesn't parse. */
+ (BOOL)evaluateExpression:(NSString *)expression
                     units:(NSArray<SKNumberPadUnit *> *)units
                    result:(double *)r_value;

@property(nonatomic, readonly, weak, nullable) SKNumberField *field;
/** The expression as shown (with × ÷ − π). */
@property(nonatomic, readonly, copy) NSString *expression;

/** Done: commits; returns NO (and stays open) on bad input. */
- (BOOL)done;
/** Cancel: restores the field's value and closes. */
- (void)cancel;

/** Types `text` as if from the keys (digits, operators, unit symbols). */
- (void)typeText:(NSString *)text;
- (void)backspace;
- (void)clear;

@end

NS_ASSUME_NONNULL_END

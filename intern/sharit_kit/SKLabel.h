/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: `Label` (#SKLabel: icon and text, multi-line, 5.3's Markdown labels) and `Decorator`
 * (#SKDecorator: the keyframe dot right of a property).
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKLabelStyle) {
  /** Primary text, body size. */
  SKLabelStyleBody = 0,
  /** Property labels in the left column (`use_property_split`): secondary color. */
  SKLabelStyleSecondary = 1,
  /** Header labels, rulers, status text. */
  SKLabelStyleSmall = 2,
  /** Panel and section titles: semibold. */
  SKLabelStyleTitle = 3,
};

/**
 * A label. Not interactive unless it has links, a tooltip or a context menu, so touches pass
 * through to what is behind it. With #markdown the text is read as a Markdown subset:
 * **bold**, *italic* (or _italic_), `code`, [links](https://…), ~~strikethrough~~, and per line
 * `#` headings, `-`/`*` bullets, `1.` numbered items, `>` quotes, ``` code blocks and `---` rules.
 */
@interface SKLabel : SKControl

+ (instancetype)labelWithText:(nullable NSString *)text icon:(nullable NSString *)icon;

@property(nonatomic, nullable, copy) NSString *text;
@property(nonatomic, nullable, copy) NSString *icon;
@property(nonatomic) SKLabelStyle style;
/** Blender's `but->col` override (e.g. the splash screen); nil = the style's color. */
@property(nonatomic, nullable, copy) UIColor *textColor;
@property(nonatomic, nullable, copy) UIColor *iconColor;
@property(nonatomic) NSTextAlignment textAlignment;
/** Default 1 (0 = as many as needed; Markdown labels default to 0). */
@property(nonatomic) NSInteger numberOfLines;
@property(nonatomic) BOOL markdown;
/** Link taps; return NO to let the system open the URL. */
@property(nonatomic, nullable, copy) BOOL (^linkHandler)(NSURL *url);

/** The attributed text a Markdown string becomes for `traits` (exposed for other kit views). */
+ (NSAttributedString *)attributedStringForMarkdown:(NSString *)markdown
                                              style:(SKLabelStyle)style
                                              color:(nullable UIColor *)color
                                             traits:(UITraitCollection *)traits;

@end

/**
 * `Decorator`: a small glyph from the control's #propertyState: a dot (not animated), a hollow
 * diamond (animated), a half-filled diamond (changed since the key), a filled diamond (on a
 * key), a driver glyph (driven), a square (library override). The shapes differ, so the state
 * reads without color (Differentiate Without Color adds an outline). Tap sends
 * `PrimaryActionTriggered` (the host inserts or removes the keyframe).
 */
@interface SKDecorator : SKControl
@end

NS_ASSUME_NONNULL_END

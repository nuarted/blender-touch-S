/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Part A: text input.
 * - `Text` → #SKTextField: an inset field with a clear button; Pencil Scribble works.
 * - `TextBox` → #SKTextBox: multi-line, with a resize grip.
 * - `SearchMenu` → #SKSearchField: looks like a search field; a tap sends
 *   `PrimaryActionTriggered` so the host opens its search list; the clear "x" unlinks.
 * - `KeyEvent`, `HotkeyEvent` → #SKKeyCaptureField: tap, then press a key on a hardware keyboard.
 *
 * Text edits send `EditingDidBegin`, `ValueChanged` when the committed text changed (or on every
 * keystroke with `continuous`), and `EditingDidEnd`. Escape on a hardware keyboard cancels: the
 * old text comes back and #SKControlEventEditingCancelled is sent.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/** Sent by #SKSearchField's clear button (Blender's `BUT_VALUE_CLEAR`: unlink the data-block). */
static const UIControlEvents SKControlEventUnlink = (UIControlEvents)(1 << 26);

/** A text field that reports the Escape key (hardware keyboard). Used by the kit's inline
 * editors. */
@interface SKKitTextField : UITextField
@property(nonatomic, nullable, copy) void (^escapeHandler)(void);
@end

/** `Text`. */
@interface SKTextField : SKControl

@property(nonatomic, nullable, copy) NSString *text;
@property(nonatomic, nullable, copy) NSString *placeholder;
/** Optional Blender icon at the leading edge. */
@property(nonatomic, nullable, copy) NSString *icon;
/** Send `ValueChanged` on every keystroke (filters), not only when the edit ends. */
@property(nonatomic) BOOL continuous;
/** Blender's maximum string length (0 = none). */
@property(nonatomic) NSInteger maximumLength;
/** Checks the text when the edit ends; NO rejects it (error haptic, the field stays open on
 * Return, the old text comes back when focus leaves). */
@property(nonatomic, nullable, copy) BOOL (^validator)(NSString *text);
@property(nonatomic, readonly) UITextField *textField;

- (void)beginEditing;

@end

/** `TextBox`: multi-line text with a bottom-right resize grip. */
@interface SKTextBox : SKControl

@property(nonatomic, nullable, copy) NSString *text;
@property(nonatomic, nullable, copy) NSString *placeholder;
@property(nonatomic) BOOL continuous;
/** Height before any resize, in lines (default 3). */
@property(nonatomic) NSInteger minimumLines;
/** Current height in points set by the grip (0 = from #minimumLines). */
@property(nonatomic) CGFloat preferredHeight;
@property(nonatomic, readonly) UITextView *textView;

@end

/** `SearchMenu`. */
@interface SKSearchField : SKControl

/** The current item's name (e.g. the linked material); empty shows #placeholder. */
@property(nonatomic, nullable, copy) NSString *text;
@property(nonatomic, nullable, copy) NSString *placeholder;
/** Blender icon of the item type ("MATERIAL"); nil shows a magnifying glass. */
@property(nonatomic, nullable, copy) NSString *icon;
/** Shows the "x" while there is text. Default YES. */
@property(nonatomic) BOOL showsClearButton;
/** Called by the "x" (after #SKControlEventUnlink is sent). */
@property(nonatomic, nullable, copy) void (^clearAction)(SKSearchField *field);

@end

typedef NS_ENUM(NSInteger, SKKeyCaptureMode) {
  /** `KeyEvent`: any single key, modifiers included. */
  SKKeyCaptureModeKey = 0,
  /** `HotkeyEvent`: modifiers are collected until a non-modifier key completes the shortcut. */
  SKKeyCaptureModeHotkey = 1,
};

/**
 * `KeyEvent` / `HotkeyEvent`. Tap to start capturing; the next hardware key press (via
 * `pressesBegan`) is captured and shown as keycaps, then `ValueChanged` and `EditingDidEnd` are
 * sent with a success haptic. Escape, a second tap or losing focus cancels. Without a hardware
 * keyboard the field says so.
 */
@interface SKKeyCaptureField : SKControl

@property(nonatomic) SKKeyCaptureMode mode;
/** HID usage of the key (`UIKeyboardHIDUsage`), 0 for none. */
@property(nonatomic) NSInteger keyCode;
/** Shift, Control, Option, Command held with it (`HotkeyEvent` only). */
@property(nonatomic) UIKeyModifierFlags modifierFlags;
@property(nonatomic, readonly, getter=isCapturing) BOOL capturing;

/** Shown name of a key ("A", "Space", "F5", "Numpad 1"). */
+ (NSString *)nameForKeyCode:(NSInteger)key_code;
/** The whole shortcut as text ("⌃⇧A"). */
- (NSString *)displayString;
- (void)beginCapture;
- (void)cancelCapture;

@end

NS_ASSUME_NONNULL_END

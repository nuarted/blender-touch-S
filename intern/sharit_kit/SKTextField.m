/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKTextField.h"

#import <GameController/GameController.h>

#import "SKItems.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static UIKeyCommand *escape_command(SEL action)
{
  UIKeyCommand *esc = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                          modifierFlags:0
                                                 action:action];
  esc.wantsPriorityOverSystemBehavior = YES;
  return esc;
}

/** Text settings shared by the kit's text inputs: Blender names are not prose. */
static void configure_text_input(id<UITextInputTraits> input)
{
  input.autocorrectionType = UITextAutocorrectionTypeNo;
  input.autocapitalizationType = UITextAutocapitalizationTypeNone;
  input.spellCheckingType = UITextSpellCheckingTypeNo;
  input.smartQuotesType = UITextSmartQuotesTypeNo;
  input.smartDashesType = UITextSmartDashesTypeNo;
  input.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
}

/* -------------------------------------------------------------------- */
/** \name Escape-aware text field and text view
 * \{ */

@implementation SKKitTextField

- (NSArray<UIKeyCommand *> *)keyCommands
{
  NSArray<UIKeyCommand *> *base = [super keyCommands] ?: @[];
  return [base arrayByAddingObject:escape_command(@selector(sk_escape:))];
}

- (void)sk_escape:(id)sender
{
  if (_escapeHandler) {
    _escapeHandler();
  }
}

@end

@interface SKKitTextView : UITextView
@property(nonatomic, nullable, copy) void (^escapeHandler)(void);
@end

@implementation SKKitTextView

- (NSArray<UIKeyCommand *> *)keyCommands
{
  NSArray<UIKeyCommand *> *base = [super keyCommands] ?: @[];
  return [base arrayByAddingObject:escape_command(@selector(sk_escape:))];
}

- (void)sk_escape:(id)sender
{
  if (_escapeHandler) {
    _escapeHandler();
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Text field
 * \{ */

@interface SKTextField () <UITextFieldDelegate>
@end

@implementation SKTextField {
  SKKitTextField *_field;
  UIImageView *_icon_view;
  NSString *_text_at_begin;
  BOOL _cancelling;
  BOOL _rejected; /* Red flash after a rejected value. */
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  /* VoiceOver lands on the inner text field. */
  self.isAccessibilityElement = NO;

  _icon_view = [[UIImageView alloc] init];
  _icon_view.contentMode = UIViewContentModeCenter;
  _icon_view.userInteractionEnabled = NO;
  [self addSubview:_icon_view];

  _field = [[SKKitTextField alloc] init];
  _field.borderStyle = UITextBorderStyleNone;
  _field.clearButtonMode = UITextFieldViewModeWhileEditing;
  _field.returnKeyType = UIReturnKeyDone;
  _field.delegate = self;
  configure_text_input(_field);
  __weak SKTextField *weak_self = self;
  _field.escapeHandler = ^{
    SKTextField *strong = weak_self;
    if (strong == nil) {
      return;
    }
    strong->_cancelling = YES;
    [strong->_field resignFirstResponder];
  };
  [_field addTarget:self
                action:@selector(sk_editingChanged)
      forControlEvents:UIControlEventEditingChanged];
  [self addSubview:_field];
  [self sk_traitsDidChange];
  return self;
}

- (UITextField *)textField
{
  return _field;
}

- (NSString *)text
{
  return _field.text;
}

- (void)setText:(NSString *)text
{
  _field.text = text;
}

- (NSString *)placeholder
{
  return _field.placeholder;
}

- (void)setPlaceholder:(NSString *)placeholder
{
  _field.placeholder = placeholder;
  [self sk_updatePlaceholder];
}

- (void)setIcon:(NSString *)icon
{
  _icon = [icon copy];
  [self sk_traitsDidChange];
}

- (void)setAccessibilityLabel:(NSString *)accessibilityLabel
{
  [super setAccessibilityLabel:accessibilityLabel];
  _field.accessibilityLabel = accessibilityLabel;
}

- (void)setTooltip:(NSString *)tooltip
{
  [super setTooltip:tooltip];
  _field.accessibilityHint = tooltip;
}

- (void)setEnabled:(BOOL)enabled
{
  [super setEnabled:enabled];
  _field.enabled = enabled;
}

- (void)beginEditing
{
  [_field becomeFirstResponder];
}

- (void)sk_updatePlaceholder
{
  if (_field.placeholder.length == 0 || _field.font == nil) {
    return;
  }
  _field.attributedPlaceholder = [[NSAttributedString alloc]
      initWithString:_field.placeholder
          attributes:@{
            NSForegroundColorAttributeName : SKTheme.labelTertiary,
            NSFontAttributeName : _field.font,
          }];
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  _field.font = [SKTheme bodyFontForTraits:traits];
  _field.textColor = SKTheme.labelPrimary;
  _field.tintColor = SKTheme.accent;
  _field.alpha = self.sk_contentAlpha;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  _icon_view.image = _icon.length ? [[SKIcons icon:_icon size:icon]
                                        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] :
                                    nil;
  _icon_view.tintColor = SKTheme.labelSecondary;
  _icon_view.alpha = self.sk_contentAlpha;
  [self sk_updatePlaceholder];
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, [SKTheme controlHeightForTraits:self.traitCollection]);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  const CGFloat pad = round(8.0 * scale);
  CGFloat x = pad;
  if (_icon_view.image) {
    const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
    _icon_view.frame = CGRectMake(x, round((b.size.height - icon) * 0.5), icon, icon);
    x += icon + round(6.0 * scale);
  }
  else {
    _icon_view.frame = CGRectZero;
  }
  /* The clear button sits inside the text field; keep a little room at the trailing edge. */
  _field.frame = CGRectMake(x, 0.0, MAX(0.0, b.size.width - x - round(4.0 * scale)),
                            b.size.height);
}

- (void)drawRect:(CGRect)rect
{
  UIColor *fill = _field.isEditing ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  UIColor *tint = _rejected ? SKTheme.statusError : self.stateTint;
  if (tint) {
    fill = [tint colorWithAlphaComponent:0.35];
  }
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  SKDrawFieldBackground(self.bounds, UIRectCornerAllCorners, fill);
  if (_field.isEditing) {
    /* Focus ring, as a text field in focus shows. */
    UIBezierPath *ring = SKFieldPath(CGRectInset(self.bounds, 0.75, 0.75), UIRectCornerAllCorners);
    ring.lineWidth = 1.5;
    [(tint ?: SKTheme.accent) setStroke];
    [ring stroke];
  }
  CGContextRestoreGState(ctx);
}

/** While the field is not being edited a touch on it is this control's, not the text field's
 * own: a tap (the finger lifted inside) starts the entry, and a drag stays the list's, which
 * scrolls, as a form's fields do on an iPad. (The text field itself took a press as the start of
 * an entry on the Mac's UIKit: a finger that went down on a modifier's name to scroll the list
 * opened the name for typing and the list stayed, 11-29.) Inside an entry the field has its
 * touches as before: a tap places the cursor, the clear button clears. */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  if (hit != nil && hit != self && !_field.isEditing && [hit isDescendantOfView:_field]) {
    return self;
  }
  return hit;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  /* A tap anywhere on the control (the text, the padding, the icon) starts editing; a touch
   * that ends outside it does not. */
  [super endTrackingWithTouch:touch withEvent:event];
  const BOOL inside = touch != nil && CGRectContainsPoint(self.bounds, [touch locationInView:self]);
  if (self.enabled && inside && !_field.isEditing) {
    [_field becomeFirstResponder];
  }
}

- (void)sk_reject
{
  [self sk_playHaptic:SKHapticEventError];
  _rejected = YES;
  [self setNeedsDisplay];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   self->_rejected = NO;
                   [self setNeedsDisplay];
                 });
}

- (void)sk_editingChanged
{
  if (_continuous) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

/* UITextFieldDelegate. */

- (void)textFieldDidBeginEditing:(UITextField *)text_field
{
  _text_at_begin = [_field.text copy] ?: @"";
  _cancelling = NO;
  [self setNeedsDisplay];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
}

- (BOOL)textFieldShouldReturn:(UITextField *)text_field
{
  if (_validator && !_validator(_field.text ?: @"")) {
    [self sk_reject];
    return NO;
  }
  [_field resignFirstResponder];
  return NO;
}

- (BOOL)textField:(UITextField *)text_field
    shouldChangeCharactersInRange:(NSRange)range
                replacementString:(NSString *)string
{
  if (_maximumLength <= 0) {
    return YES;
  }
  const NSUInteger len = _field.text.length - range.length + string.length;
  return len <= (NSUInteger)_maximumLength;
}

- (void)textFieldDidEndEditing:(UITextField *)text_field
{
  NSString *old = _text_at_begin ?: @"";
  NSString *now = _field.text ?: @"";
  [self setNeedsDisplay];
  if (!_cancelling && _validator && !_validator(now)) {
    [self sk_reject];
    _cancelling = YES;
  }
  if (_cancelling) {
    _cancelling = NO;
    _field.text = old;
    if (_continuous && ![old isEqualToString:now]) {
      [self sendActionsForControlEvents:UIControlEventValueChanged];
    }
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
    return;
  }
  if (!_continuous && ![old isEqualToString:now]) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Text box
 * \{ */

@interface SKTextBox () <UITextViewDelegate>
@end

@implementation SKTextBox {
  SKKitTextView *_view;
  UILabel *_placeholder_label;
  SKGrip *_grip;
  NSString *_text_at_begin;
  BOOL _cancelling;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _minimumLines = 3;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = NO;

  _view = [[SKKitTextView alloc] init];
  _view.backgroundColor = UIColor.clearColor;
  _view.delegate = self;
  configure_text_input(_view);
  __weak SKTextBox *weak_self = self;
  _view.escapeHandler = ^{
    SKTextBox *strong = weak_self;
    if (strong == nil) {
      return;
    }
    strong->_cancelling = YES;
    [strong->_view resignFirstResponder];
  };
  [self addSubview:_view];

  _placeholder_label = [[UILabel alloc] init];
  _placeholder_label.userInteractionEnabled = NO;
  _placeholder_label.isAccessibilityElement = NO;
  [self addSubview:_placeholder_label];

  _grip = [[SKGrip alloc] init];
  _grip.style = SKGripStyleCorner;
  [_grip addTarget:self
                action:@selector(sk_gripMoved)
      forControlEvents:UIControlEventValueChanged];
  [self addSubview:_grip];

  [self sk_traitsDidChange];
  return self;
}

- (UITextView *)textView
{
  return _view;
}

- (NSString *)text
{
  return _view.text;
}

- (void)setText:(NSString *)text
{
  _view.text = text;
  _placeholder_label.hidden = _view.text.length > 0;
}

- (NSString *)placeholder
{
  return _placeholder_label.text;
}

- (void)setPlaceholder:(NSString *)placeholder
{
  _placeholder_label.text = placeholder;
}

- (void)setMinimumLines:(NSInteger)minimumLines
{
  _minimumLines = MAX(1, minimumLines);
  [self invalidateIntrinsicContentSize];
}

- (void)setPreferredHeight:(CGFloat)preferredHeight
{
  _preferredHeight = MAX(0.0, preferredHeight);
  [self invalidateIntrinsicContentSize];
}

- (void)setAccessibilityLabel:(NSString *)accessibilityLabel
{
  [super setAccessibilityLabel:accessibilityLabel];
  _view.accessibilityLabel = accessibilityLabel;
}

- (void)setTooltip:(NSString *)tooltip
{
  [super setTooltip:tooltip];
  _view.accessibilityHint = tooltip;
}

- (void)setEnabled:(BOOL)enabled
{
  [super setEnabled:enabled];
  _view.editable = enabled;
  _grip.enabled = enabled;
}

- (CGFloat)sk_inset
{
  return round(8.0 * [SKTheme scaleForTraits:self.traitCollection]);
}

- (CGFloat)sk_minimumHeight
{
  const CGFloat line = _view.font.lineHeight;
  return ceil(line * (CGFloat)_minimumLines + 2.0 * [self sk_inset]);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  _view.font = [SKTheme bodyFontForTraits:traits];
  _view.textColor = SKTheme.labelPrimary;
  _view.tintColor = SKTheme.accent;
  const CGFloat inset = [self sk_inset];
  _view.textContainerInset = UIEdgeInsetsMake(inset, inset, inset, inset);
  _view.textContainer.lineFragmentPadding = 0.0;
  _view.alpha = self.sk_contentAlpha;
  _placeholder_label.font = _view.font;
  _placeholder_label.textColor = SKTheme.labelTertiary;
  _placeholder_label.hidden = _view.text.length > 0;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat h = MAX([self sk_minimumHeight], _preferredHeight);
  return CGSizeMake(UIViewNoIntrinsicMetric, h);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  _view.frame = b;
  const CGFloat inset = [self sk_inset];
  _placeholder_label.frame = CGRectMake(
      inset, inset, MAX(0.0, b.size.width - 2.0 * inset), ceil(_view.font.lineHeight));
  const CGSize g = _grip.intrinsicContentSize;
  _grip.frame = CGRectMake(b.size.width - g.width - 3.0, b.size.height - g.height - 3.0, g.width,
                           g.height);
}

- (void)drawRect:(CGRect)rect
{
  UIColor *fill = _view.isFirstResponder ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  UIColor *tint = self.stateTint;
  if (tint) {
    fill = [tint colorWithAlphaComponent:0.35];
  }
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  SKDrawFieldBackground(self.bounds, UIRectCornerAllCorners, fill);
  if (_view.isFirstResponder) {
    UIBezierPath *ring = SKFieldPath(CGRectInset(self.bounds, 0.75, 0.75), UIRectCornerAllCorners);
    ring.lineWidth = 1.5;
    [(tint ?: SKTheme.accent) setStroke];
    [ring stroke];
  }
  CGContextRestoreGState(ctx);
}

- (void)sk_gripMoved
{
  const CGFloat current = MAX([self sk_minimumHeight], _preferredHeight ?: self.bounds.size.height);
  const CGFloat limit = round(600.0 * [SKTheme scaleForTraits:self.traitCollection]);
  _preferredHeight = MIN(limit, MAX([self sk_minimumHeight], current + _grip.delta));
  [self invalidateIntrinsicContentSize];
  [self.superview layoutIfNeeded];
}

/* UITextViewDelegate. */

- (void)textViewDidBeginEditing:(UITextView *)text_view
{
  _text_at_begin = [_view.text copy] ?: @"";
  _cancelling = NO;
  [self setNeedsDisplay];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
}

- (void)textViewDidChange:(UITextView *)text_view
{
  _placeholder_label.hidden = _view.text.length > 0;
  if (_continuous) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (void)textViewDidEndEditing:(UITextView *)text_view
{
  NSString *old = _text_at_begin ?: @"";
  NSString *now = _view.text ?: @"";
  [self setNeedsDisplay];
  if (_cancelling) {
    _cancelling = NO;
    _view.text = old;
    _placeholder_label.hidden = old.length > 0;
    if (_continuous && ![old isEqualToString:now]) {
      [self sendActionsForControlEvents:UIControlEventValueChanged];
    }
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
    return;
  }
  if (!_continuous && ![old isEqualToString:now]) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Search field (`SearchMenu`)
 * \{ */

@implementation SKSearchField {
  UIImageView *_icon_view;
  UILabel *_text_label;
  UIImageView *_clear_view;
  BOOL _clear_pressed;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _showsClearButton = YES;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;

  _icon_view = [[UIImageView alloc] init];
  _icon_view.contentMode = UIViewContentModeCenter;
  [self addSubview:_icon_view];
  _text_label = [[UILabel alloc] init];
  _text_label.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:_text_label];
  _clear_view = [[UIImageView alloc] init];
  _clear_view.contentMode = UIViewContentModeCenter;
  [self addSubview:_clear_view];
  for (UIView *v in @[ _icon_view, _text_label, _clear_view ]) {
    v.userInteractionEnabled = NO;
  }
  [self sk_traitsDidChange];
  return self;
}

- (void)setText:(NSString *)text
{
  _text = [text copy];
  [self sk_traitsDidChange];
}

- (void)setPlaceholder:(NSString *)placeholder
{
  _placeholder = [placeholder copy];
  [self sk_traitsDidChange];
}

- (void)setIcon:(NSString *)icon
{
  _icon = [icon copy];
  [self sk_traitsDidChange];
}

- (void)setShowsClearButton:(BOOL)showsClearButton
{
  _showsClearButton = showsClearButton;
  [self sk_traitsDidChange];
}

- (BOOL)sk_clearVisible
{
  return _showsClearButton && _text.length > 0;
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  UIImage *image = _icon.length ? [SKIcons icon:_icon size:icon] :
                                  [SKIcons symbol:@"magnifyingglass" size:icon];
  _icon_view.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
  _icon_view.tintColor = SKTheme.labelSecondary;
  _text_label.font = [SKTheme bodyFontForTraits:traits];
  _text_label.text = _text.length ? _text : _placeholder;
  _text_label.textColor = _text.length ? SKTheme.labelPrimary : SKTheme.labelTertiary;
  _clear_view.image = [SKIcons symbol:@"xmark.circle.fill" size:icon];
  _clear_view.tintColor = SKTheme.labelTertiary;
  _clear_view.hidden = ![self sk_clearVisible];
  const CGFloat alpha = self.sk_contentAlpha;
  _icon_view.alpha = _text_label.alpha = _clear_view.alpha = alpha;
  [self sk_updateAccessibility];
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, [SKTheme controlHeightForTraits:self.traitCollection]);
}

/** (F5 "cut") Its name whole: the icon, the text and the "x" (no intrinsic width: it fills). */
- (CGFloat)sk_fittingWidth
{
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
  const CGFloat pad = round(8.0 * scale);
  NSString *shown = _text.length ? _text : _placeholder;
  UIFont *font = _text_label.font ?: [SKTheme bodyFontForTraits:self.traitCollection];
  const CGFloat text = shown.length ? ceil([shown sizeWithAttributes:@{NSFontAttributeName : font}].width) :
                                      0.0;
  const CGFloat clear_w = [self sk_clearVisible] ? icon + 2.0 * pad : pad;
  return pad + icon + round(6.0 * scale) + text + clear_w;
}

/** Width of the trailing zone that belongs to the "x" (44 pt hit area). */
- (CGFloat)sk_clearZone
{
  return [self sk_clearVisible] ? MAX(SKTheme.minimumHitSize, self.bounds.size.height) : 0.0;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
  const CGFloat pad = round(8.0 * scale);
  _icon_view.frame = CGRectMake(pad, round((b.size.height - icon) * 0.5), icon, icon);
  const CGFloat x = pad + icon + round(6.0 * scale);
  const CGFloat clear_w = [self sk_clearVisible] ? icon + 2.0 * pad : pad;
  const CGFloat line = ceil(_text_label.font.lineHeight);
  _text_label.frame = CGRectMake(
      x, round((b.size.height - line) * 0.5), MAX(0.0, b.size.width - x - clear_w), line);
  _clear_view.frame = CGRectMake(
      b.size.width - pad - icon, round((b.size.height - icon) * 0.5), icon, icon);
}

- (void)drawRect:(CGRect)rect
{
  UIColor *fill = (self.highlighted && !_clear_pressed) ? SKTheme.fieldFillActive :
                                                          SKTheme.fieldFill;
  UIColor *tint = self.stateTint;
  if (tint) {
    fill = [tint colorWithAlphaComponent:0.35];
  }
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  SKDrawFieldBackground(self.bounds, UIRectCornerAllCorners, fill);
  CGContextRestoreGState(ctx);
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGFloat x = [touch locationInView:self].x;
  _clear_pressed = [self sk_clearVisible] && x >= self.bounds.size.width - [self sk_clearZone];
  _clear_view.alpha = _clear_pressed ? 0.5 * self.sk_contentAlpha : self.sk_contentAlpha;
  [self setNeedsDisplay];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  const BOOL clear = _clear_pressed;
  _clear_pressed = NO;
  _clear_view.alpha = self.sk_contentAlpha;
  [self setNeedsDisplay];
  if (touch == nil) {
    return;
  }
  const CGPoint p = [touch locationInView:self];
  if (!CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), p)) {
    return;
  }
  if (clear) {
    [self sk_clear];
  }
  else {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _clear_pressed = NO;
  _clear_view.alpha = self.sk_contentAlpha;
  [self setNeedsDisplay];
}

- (void)sk_clear
{
  [self sendActionsForControlEvents:SKControlEventUnlink];
  if (_clearAction) {
    _clearAction(self);
  }
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : _placeholder;
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton | UIAccessibilityTraitSearchField;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  self.accessibilityValue = _text;
  if ([self sk_clearVisible]) {
    __weak SKSearchField *weak_self = self;
    self.accessibilityCustomActions = @[ [[UIAccessibilityCustomAction alloc]
        initWithName:NSLocalizedString(@"Clear", nil)
       actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
         [weak_self sk_clear];
         return YES;
       }] ];
  }
  else {
    self.accessibilityCustomActions = nil;
  }
}

- (BOOL)accessibilityActivate
{
  if (!self.enabled) {
    return NO;
  }
  [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  return YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Key capture (`KeyEvent`, `HotkeyEvent`)
 * \{ */

static BOOL key_is_modifier(NSInteger code)
{
  return code >= UIKeyboardHIDUsageKeyboardLeftControl &&
         code <= UIKeyboardHIDUsageKeyboardRightGUI;
}

static UIKeyModifierFlags key_modifier_flag(NSInteger code)
{
  switch (code) {
    case UIKeyboardHIDUsageKeyboardLeftControl:
    case UIKeyboardHIDUsageKeyboardRightControl:
      return UIKeyModifierControl;
    case UIKeyboardHIDUsageKeyboardLeftShift:
    case UIKeyboardHIDUsageKeyboardRightShift:
      return UIKeyModifierShift;
    case UIKeyboardHIDUsageKeyboardLeftAlt:
    case UIKeyboardHIDUsageKeyboardRightAlt:
      return UIKeyModifierAlternate;
    case UIKeyboardHIDUsageKeyboardLeftGUI:
    case UIKeyboardHIDUsageKeyboardRightGUI:
      return UIKeyModifierCommand;
    default:
      return 0;
  }
}

static const UIKeyModifierFlags k_modifier_mask = UIKeyModifierControl | UIKeyModifierAlternate |
                                                  UIKeyModifierShift | UIKeyModifierCommand;

/** Keycap tokens for modifiers, in the macOS order (⌃ ⌥ ⇧ ⌘). */
static NSArray<NSString *> *modifier_tokens(UIKeyModifierFlags flags, BOOL spoken)
{
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  if (flags & UIKeyModifierControl) {
    [out addObject:spoken ? NSLocalizedString(@"Control", nil) : @"⌃"];
  }
  if (flags & UIKeyModifierAlternate) {
    [out addObject:spoken ? NSLocalizedString(@"Option", nil) : @"⌥"];
  }
  if (flags & UIKeyModifierShift) {
    [out addObject:spoken ? NSLocalizedString(@"Shift", nil) : @"⇧"];
  }
  if (flags & UIKeyModifierCommand) {
    [out addObject:spoken ? NSLocalizedString(@"Command", nil) : @"⌘"];
  }
  return out;
}

@implementation SKKeyCaptureField {
  UIKeyModifierFlags _pending_mods;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  [self sk_updateAccessibility];
  return self;
}

+ (NSString *)nameForKeyCode:(NSInteger)code
{
  if (code >= UIKeyboardHIDUsageKeyboardA && code <= UIKeyboardHIDUsageKeyboardZ) {
    const unichar c = (unichar)('A' + (code - UIKeyboardHIDUsageKeyboardA));
    return [NSString stringWithCharacters:&c length:1];
  }
  if (code >= UIKeyboardHIDUsageKeyboard1 && code <= UIKeyboardHIDUsageKeyboard9) {
    return [NSString stringWithFormat:@"%ld", (long)(code - UIKeyboardHIDUsageKeyboard1 + 1)];
  }
  if (code >= UIKeyboardHIDUsageKeyboardF1 && code <= UIKeyboardHIDUsageKeyboardF12) {
    return [NSString stringWithFormat:@"F%ld", (long)(code - UIKeyboardHIDUsageKeyboardF1 + 1)];
  }
  if (code >= UIKeyboardHIDUsageKeyboardF13 && code <= UIKeyboardHIDUsageKeyboardF24) {
    return [NSString stringWithFormat:@"F%ld", (long)(code - UIKeyboardHIDUsageKeyboardF13 + 13)];
  }
  if (code >= UIKeyboardHIDUsageKeypad1 && code <= UIKeyboardHIDUsageKeypad9) {
    return [NSString stringWithFormat:NSLocalizedString(@"Numpad %ld", nil),
                                      (long)(code - UIKeyboardHIDUsageKeypad1 + 1)];
  }
  switch (code) {
    case 0:
      return NSLocalizedString(@"None", nil);
    case UIKeyboardHIDUsageKeyboard0:
      return @"0";
    case UIKeyboardHIDUsageKeyboardReturnOrEnter:
      return NSLocalizedString(@"Return", nil);
    case UIKeyboardHIDUsageKeyboardEscape:
      return NSLocalizedString(@"Esc", nil);
    case UIKeyboardHIDUsageKeyboardDeleteOrBackspace:
      return NSLocalizedString(@"Backspace", nil);
    case UIKeyboardHIDUsageKeyboardTab:
      return NSLocalizedString(@"Tab", nil);
    case UIKeyboardHIDUsageKeyboardSpacebar:
      return NSLocalizedString(@"Space", nil);
    case UIKeyboardHIDUsageKeyboardHyphen:
      return @"-";
    case UIKeyboardHIDUsageKeyboardEqualSign:
      return @"=";
    case UIKeyboardHIDUsageKeyboardOpenBracket:
      return @"[";
    case UIKeyboardHIDUsageKeyboardCloseBracket:
      return @"]";
    case UIKeyboardHIDUsageKeyboardBackslash:
      return @"\\";
    case UIKeyboardHIDUsageKeyboardSemicolon:
      return @";";
    case UIKeyboardHIDUsageKeyboardQuote:
      return @"'";
    case UIKeyboardHIDUsageKeyboardGraveAccentAndTilde:
      return @"`";
    case UIKeyboardHIDUsageKeyboardComma:
      return @",";
    case UIKeyboardHIDUsageKeyboardPeriod:
      return @".";
    case UIKeyboardHIDUsageKeyboardSlash:
      return @"/";
    case UIKeyboardHIDUsageKeyboardCapsLock:
      return NSLocalizedString(@"Caps Lock", nil);
    case UIKeyboardHIDUsageKeyboardPause:
      return NSLocalizedString(@"Pause", nil);
    case UIKeyboardHIDUsageKeyboardInsert:
      return NSLocalizedString(@"Insert", nil);
    case UIKeyboardHIDUsageKeyboardHome:
      return NSLocalizedString(@"Home", nil);
    case UIKeyboardHIDUsageKeyboardPageUp:
      return NSLocalizedString(@"Page Up", nil);
    case UIKeyboardHIDUsageKeyboardDeleteForward:
      return NSLocalizedString(@"Delete", nil);
    case UIKeyboardHIDUsageKeyboardEnd:
      return NSLocalizedString(@"End", nil);
    case UIKeyboardHIDUsageKeyboardPageDown:
      return NSLocalizedString(@"Page Down", nil);
    case UIKeyboardHIDUsageKeyboardRightArrow:
      return @"→";
    case UIKeyboardHIDUsageKeyboardLeftArrow:
      return @"←";
    case UIKeyboardHIDUsageKeyboardDownArrow:
      return @"↓";
    case UIKeyboardHIDUsageKeyboardUpArrow:
      return @"↑";
    case UIKeyboardHIDUsageKeypadSlash:
      return NSLocalizedString(@"Numpad /", nil);
    case UIKeyboardHIDUsageKeypadAsterisk:
      return NSLocalizedString(@"Numpad *", nil);
    case UIKeyboardHIDUsageKeypadHyphen:
      return NSLocalizedString(@"Numpad -", nil);
    case UIKeyboardHIDUsageKeypadPlus:
      return NSLocalizedString(@"Numpad +", nil);
    case UIKeyboardHIDUsageKeypadEnter:
      return NSLocalizedString(@"Numpad Enter", nil);
    case UIKeyboardHIDUsageKeypad0:
      return NSLocalizedString(@"Numpad 0", nil);
    case UIKeyboardHIDUsageKeypadPeriod:
      return NSLocalizedString(@"Numpad .", nil);
    case UIKeyboardHIDUsageKeyboardLeftControl:
    case UIKeyboardHIDUsageKeyboardRightControl:
      return NSLocalizedString(@"Ctrl", nil);
    case UIKeyboardHIDUsageKeyboardLeftShift:
    case UIKeyboardHIDUsageKeyboardRightShift:
      return NSLocalizedString(@"Shift", nil);
    case UIKeyboardHIDUsageKeyboardLeftAlt:
    case UIKeyboardHIDUsageKeyboardRightAlt:
      return NSLocalizedString(@"Option", nil);
    case UIKeyboardHIDUsageKeyboardLeftGUI:
    case UIKeyboardHIDUsageKeyboardRightGUI:
      return NSLocalizedString(@"Command", nil);
    default:
      return [NSString stringWithFormat:NSLocalizedString(@"Key %ld", nil), (long)code];
  }
}

- (void)setMode:(SKKeyCaptureMode)mode
{
  _mode = mode;
  [self sk_changed];
}

- (void)setKeyCode:(NSInteger)keyCode
{
  _keyCode = keyCode;
  [self sk_changed];
}

- (void)setModifierFlags:(UIKeyModifierFlags)modifierFlags
{
  _modifierFlags = modifierFlags & k_modifier_mask;
  [self sk_changed];
}

- (void)sk_changed
{
  [self invalidateIntrinsicContentSize];
  [self setNeedsDisplay];
  [self sk_updateAccessibility];
}

- (NSArray<NSString *> *)sk_tokens
{
  NSMutableArray<NSString *> *tokens = [NSMutableArray array];
  if (_capturing) {
    [tokens addObjectsFromArray:modifier_tokens(_pending_mods, NO)];
    return tokens;
  }
  if (_keyCode == 0) {
    return tokens;
  }
  if (_mode == SKKeyCaptureModeHotkey) {
    [tokens addObjectsFromArray:modifier_tokens(_modifierFlags, NO)];
  }
  [tokens addObject:[SKKeyCaptureField nameForKeyCode:_keyCode]];
  return tokens;
}

- (NSString *)displayString
{
  return [[self sk_tokens] componentsJoinedByString:@""];
}

+ (BOOL)sk_hasHardwareKeyboard
{
  return GCKeyboard.coalescedKeyboard != nil;
}

- (NSString *)sk_promptText
{
  if (![SKKeyCaptureField sk_hasHardwareKeyboard]) {
    return NSLocalizedString(@"Press a key on a keyboard", nil);
  }
  return (_mode == SKKeyCaptureModeHotkey && _pending_mods) ? @"…" :
                                                               NSLocalizedString(@"Press a key…",
                                                                                 nil);
}

/* -------------------------------------------------------------------- */
/* Measuring and drawing. */

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat scale = [SKTheme scaleForTraits:traits];
  UIFont *font = [SKTheme smallFontForTraits:traits];
  const CGFloat pad = round(8.0 * scale);
  const CGFloat cap_pad = round(5.0 * scale);
  const CGFloat gap = round(4.0 * scale);
  CGFloat w = 2.0 * pad;
  for (NSString *token in [self sk_tokens]) {
    w += ceil([token sizeWithAttributes:@{NSFontAttributeName : font}].width) + 2.0 * cap_pad +
         gap;
  }
  /* Room for the prompt. */
  UIFont *body = [SKTheme bodyFontForTraits:traits];
  const CGFloat prompt = ceil(
      [NSLocalizedString(@"Press a key on a keyboard", nil) sizeWithAttributes:@{
        NSFontAttributeName : body
      }].width);
  return CGSizeMake(MAX(w, MIN(prompt + 2.0 * pad, 260.0 * scale)),
                    [SKTheme controlHeightForTraits:traits]);
}

- (void)drawRect:(CGRect)rect
{
  UITraitCollection *traits = self.traitCollection;
  const CGRect b = self.bounds;
  const CGFloat scale = [SKTheme scaleForTraits:traits];
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);

  UIColor *tint = self.stateTint;
  UIColor *fill = (_capturing || self.highlighted) ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  if (tint) {
    fill = [tint colorWithAlphaComponent:0.35];
  }
  SKDrawFieldBackground(b, UIRectCornerAllCorners, fill);
  if (_capturing) {
    UIBezierPath *ring = SKFieldPath(CGRectInset(b, 0.75, 0.75), UIRectCornerAllCorners);
    ring.lineWidth = 1.5;
    [SKTheme.accent setStroke];
    [ring stroke];
  }

  const CGFloat pad = round(8.0 * scale);
  const CGFloat cap_pad = round(5.0 * scale);
  const CGFloat gap = round(4.0 * scale);
  UIFont *font = [SKTheme smallFontForTraits:traits];
  NSArray<NSString *> *tokens = [self sk_tokens];
  CGFloat x = pad;
  const CGFloat cap_h = MIN(b.size.height - 6.0, ceil(font.lineHeight) + round(6.0 * scale));
  const CGFloat cap_y = round((b.size.height - cap_h) * 0.5);
  NSDictionary *attrs = @{
    NSFontAttributeName : font,
    NSForegroundColorAttributeName : SKTheme.labelPrimary,
  };
  for (NSString *token in tokens) {
    const CGSize ts = [token sizeWithAttributes:attrs];
    const CGRect cap = CGRectMake(x, cap_y, ceil(ts.width) + 2.0 * cap_pad, cap_h);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:cap
                                                    cornerRadius:round(4.0 * scale)];
    [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
    [path fill];
    [[UIColor colorWithWhite:1.0 alpha:0.22] setStroke];
    path.lineWidth = 1.0 / MAX(1.0, traits.displayScale);
    [path stroke];
    [token drawAtPoint:CGPointMake(x + cap_pad, round(cap_y + (cap_h - ts.height) * 0.5))
        withAttributes:attrs];
    x = CGRectGetMaxX(cap) + gap;
  }

  NSString *text = nil;
  UIColor *color = SKTheme.labelSecondary;
  if (_capturing) {
    text = [self sk_promptText];
    color = [SKKeyCaptureField sk_hasHardwareKeyboard] ? SKTheme.accent : SKTheme.statusWarning;
  }
  else if (tokens.count == 0) {
    text = NSLocalizedString(@"None", nil);
    color = SKTheme.labelTertiary;
  }
  if (text) {
    UIFont *body = [SKTheme bodyFontForTraits:traits];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *tattrs = @{
      NSFontAttributeName : body,
      NSForegroundColorAttributeName : color,
      NSParagraphStyleAttributeName : para,
    };
    const CGFloat line = ceil(body.lineHeight);
    [text drawInRect:CGRectMake(x, round((b.size.height - line) * 0.5),
                                MAX(0.0, b.size.width - x - pad), line)
        withAttributes:tattrs];
  }
  CGContextRestoreGState(ctx);
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

/* -------------------------------------------------------------------- */
/* Capturing. */

- (BOOL)canBecomeFirstResponder
{
  return _capturing;
}

- (void)beginCapture
{
  if (_capturing || !self.enabled) {
    return;
  }
  _capturing = YES;
  _pending_mods = 0;
  [self becomeFirstResponder];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self sk_changed];
}

- (void)sk_finishCapture:(BOOL)cancelled
{
  if (!_capturing) {
    return;
  }
  _capturing = NO;
  _pending_mods = 0;
  if (self.isFirstResponder) {
    [self resignFirstResponder];
  }
  [self sk_changed];
  if (cancelled) {
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  }
  else {
    [self sk_playHaptic:SKHapticEventSuccess];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
}

- (void)cancelCapture
{
  [self sk_finishCapture:YES];
}

- (BOOL)resignFirstResponder
{
  const BOOL ok = [super resignFirstResponder];
  if (ok && _capturing) {
    _capturing = NO;
    _pending_mods = 0;
    [self sk_changed];
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  }
  return ok;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (touch == nil ||
      !CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), [touch locationInView:self]))
  {
    return;
  }
  if (_capturing) {
    [self cancelCapture];
  }
  else {
    [self beginCapture];
  }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  if (!_capturing) {
    [super pressesBegan:presses withEvent:event];
    return;
  }
  for (UIPress *press in presses) {
    UIKey *key = press.key;
    if (key == nil) {
      continue;
    }
    const NSInteger code = key.keyCode;
    if (code == UIKeyboardHIDUsageKeyboardEscape) {
      [self cancelCapture];
      return;
    }
    if (key_is_modifier(code) && _mode == SKKeyCaptureModeHotkey) {
      /* Collect modifiers until a real key arrives. */
      _pending_mods = (key.modifierFlags & k_modifier_mask) | key_modifier_flag(code);
      [self sk_changed];
      continue;
    }
    _keyCode = code;
    _modifierFlags = (_mode == SKKeyCaptureModeHotkey) ? (key.modifierFlags & k_modifier_mask) :
                                                         0;
    [self sk_finishCapture:NO];
    return;
  }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  if (!_capturing) {
    [super pressesEnded:presses withEvent:event];
    return;
  }
  for (UIPress *press in presses) {
    UIKey *key = press.key;
    if (key && key_is_modifier(key.keyCode)) {
      _pending_mods = key.modifierFlags & k_modifier_mask & ~key_modifier_flag(key.keyCode);
      [self sk_changed];
    }
  }
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  if (_capturing) {
    self.accessibilityValue = [self sk_promptText];
    return;
  }
  if (_keyCode == 0) {
    self.accessibilityValue = NSLocalizedString(@"None", nil);
    return;
  }
  NSMutableArray<NSString *> *spoken = [NSMutableArray array];
  if (_mode == SKKeyCaptureModeHotkey) {
    [spoken addObjectsFromArray:modifier_tokens(_modifierFlags, YES)];
  }
  [spoken addObject:[SKKeyCaptureField nameForKeyCode:_keyCode]];
  self.accessibilityValue = [spoken componentsJoinedByString:@" "];
}

- (BOOL)accessibilityActivate
{
  if (_capturing) {
    [self cancelCapture];
  }
  else {
    [self beginCapture];
  }
  return YES;
}

@end

/** \} */

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import <objc/runtime.h>

#import "SKControl.h"
#import "SKItems.h"
#import "SKNumberPad.h"
#import "SKPopover.h"
#import "SKTheme.h"

#if __has_include("SKNumberField.h")
#  import "SKNumberField.h"
#endif

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static NSString *const k_pi = @"π";
static NSString *const k_minus = @"−";
static NSString *const k_times = @"×";
static NSString *const k_divide = @"÷";

/* -------------------------------------------------------------------- */
/** \name Units
 * \{ */

@implementation SKNumberPadUnit

+ (instancetype)unitWithSymbol:(NSString *)symbol factor:(double)factor
{
  SKNumberPadUnit *unit = [[SKNumberPadUnit alloc] init];
  unit->_symbol = [symbol copy];
  unit->_factor = factor;
  return unit;
}

- (NSString *)spokenName
{
  if (_spokenName) {
    return _spokenName;
  }
  NSDictionary<NSString *, NSString *> *names = @{
    @"m" : @"meters",
    @"cm" : @"centimeters",
    @"mm" : @"millimeters",
    @"km" : @"kilometers",
    @"µm" : @"micrometers",
    @"°" : @"degrees",
    @"rad" : @"radians",
    @"%" : @"percent",
    @"s" : @"seconds",
    @"ms" : @"milliseconds",
    @"kg" : @"kilograms",
    @"g" : @"grams",
  };
  return NSLocalizedString(names[_symbol] ?: _symbol, nil);
}

@end

static NSDictionary<NSString *, NSNumber *> *length_units(void)
{
  return @{@"km" : @1000.0, @"m" : @1.0, @"cm" : @0.01, @"mm" : @0.001, @"µm" : @1e-6};
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Expression evaluation
 * \{ */

typedef struct SKPadParser {
  __unsafe_unretained NSString *text;
  __unsafe_unretained NSArray<SKNumberPadUnit *> *units; /* Longest symbol first. */
  NSUInteger i;
  BOOL ok;
} SKPadParser;

static double parse_expr(SKPadParser *p);

static void skip_space(SKPadParser *p)
{
  while (p->i < p->text.length &&
         [NSCharacterSet.whitespaceCharacterSet characterIsMember:[p->text characterAtIndex:p->i]])
  {
    p->i++;
  }
}

static unichar peek(SKPadParser *p)
{
  skip_space(p);
  return p->i < p->text.length ? [p->text characterAtIndex:p->i] : 0;
}

static SKNumberPadUnit *match_unit(SKPadParser *p)
{
  skip_space(p);
  for (SKNumberPadUnit *unit in p->units) {
    NSString *sym = unit.symbol;
    if (sym.length && p->i + sym.length <= p->text.length &&
        [[p->text substringWithRange:NSMakeRange(p->i, sym.length)] isEqualToString:sym])
    {
      /* A unit isn't the start of a longer word ("m" in "mm" is handled by order). */
      p->i += sym.length;
      return unit;
    }
  }
  return nil;
}

static BOOL starts_primary(unichar c)
{
  return (c >= '0' && c <= '9') || c == '.' || c == '(' || c == 0x03C0;
}

static double parse_primary(SKPadParser *p)
{
  const unichar c = peek(p);
  if ((c >= '0' && c <= '9') || c == '.') {
    const NSUInteger start = p->i;
    BOOL dot = NO;
    while (p->i < p->text.length) {
      const unichar d = [p->text characterAtIndex:p->i];
      if (d == '.') {
        if (dot) {
          break;
        }
        dot = YES;
      }
      else if (!(d >= '0' && d <= '9')) {
        break;
      }
      p->i++;
    }
    NSString *num = [p->text substringWithRange:NSMakeRange(start, p->i - start)];
    if ([num isEqualToString:@"."]) {
      p->ok = NO;
      return 0.0;
    }
    return num.doubleValue;
  }
  if (c == 0x03C0) {
    p->i++;
    return M_PI;
  }
  if (c == '(') {
    p->i++;
    const double v = parse_expr(p);
    if (peek(p) == ')') {
      p->i++;
    }
    /* An unclosed parenthesis at the end is forgiven (it is being typed). */
    return v;
  }
  SKNumberPadUnit *unit = match_unit(p);
  if (unit) {
    return unit.factor; /* A bare unit: "cm" alone is one centimeter. */
  }
  p->ok = NO;
  return 0.0;
}

static double parse_postfix(SKPadParser *p)
{
  double v = parse_primary(p);
  SKNumberPadUnit *unit;
  while (p->ok && (unit = match_unit(p))) {
    v *= unit.factor;
  }
  return v;
}

static double parse_unary(SKPadParser *p);

static double parse_power(SKPadParser *p)
{
  const double base = parse_postfix(p);
  if (p->ok && peek(p) == '^') {
    p->i++;
    return pow(base, parse_unary(p));
  }
  return base;
}

static double parse_unary(SKPadParser *p)
{
  const unichar c = peek(p);
  if (c == '-') {
    p->i++;
    return -parse_unary(p);
  }
  if (c == '+') {
    p->i++;
    return parse_unary(p);
  }
  return parse_power(p);
}

static double parse_term(SKPadParser *p)
{
  double v = parse_unary(p);
  while (p->ok) {
    const unichar c = peek(p);
    if (c == '*') {
      p->i++;
      v *= parse_unary(p);
    }
    else if (c == '/') {
      p->i++;
      const double d = parse_unary(p);
      if (d == 0.0) {
        p->ok = NO;
        return 0.0;
      }
      v /= d;
    }
    else if (starts_primary(c)) {
      v *= parse_unary(p); /* Implicit: "2π", "2(1+1)". */
    }
    else {
      break;
    }
  }
  return v;
}

static double parse_expr(SKPadParser *p)
{
  double v = parse_term(p);
  while (p->ok) {
    const unichar c = peek(p);
    if (c == '+') {
      p->i++;
      v += parse_term(p);
    }
    else if (c == '-') {
      p->i++;
      v -= parse_term(p);
    }
    else {
      break;
    }
  }
  return v;
}

/** The expression with ASCII operators and π as `pi` (what Blender's parser reads). */
static NSString *ascii_expression(NSString *text)
{
  NSString *s = text;
  s = [s stringByReplacingOccurrencesOfString:k_times withString:@"*"];
  s = [s stringByReplacingOccurrencesOfString:k_divide withString:@"/"];
  s = [s stringByReplacingOccurrencesOfString:k_minus withString:@"-"];
  s = [s stringByReplacingOccurrencesOfString:k_pi withString:@"pi"];
  return s;
}

/** Typed ASCII into the pad's display form. */
static NSString *display_expression(NSString *text)
{
  NSString *s = text;
  s = [s stringByReplacingOccurrencesOfString:@"*" withString:k_times];
  s = [s stringByReplacingOccurrencesOfString:@"/" withString:k_divide];
  s = [s stringByReplacingOccurrencesOfString:@"pi" withString:k_pi];
  s = [s stringByReplacingOccurrencesOfString:@"," withString:@"."];
  return s;
}

static NSString *format_number(double v)
{
  if (v == 0.0) {
    v = 0.0; /* No "-0". */
  }
  return [NSString stringWithFormat:@"%.10g", v];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Keys
 * \{ */

typedef NS_ENUM(NSInteger, SKPadKeyKind) {
  SKPadKeyDigit,
  SKPadKeyOperator,
  SKPadKeyFunction,
  SKPadKeyUnit,
  SKPadKeyCancel,
  SKPadKeyDone,
};

@interface SKPadKey : SKControl
@property(nonatomic) SKPadKeyKind kind;
@property(nonatomic, copy) NSString *input;
@property(nonatomic, getter=isOn) BOOL on; /* A unit that is the field's own. */
@end

@implementation SKPadKey {
  UILabel *_label;
  UIImageView *_image;
  NSString *_symbol;
}

- (instancetype)initWithTitle:(NSString *)title
                       symbol:(NSString *)symbol
                         kind:(SKPadKeyKind)kind
                        input:(NSString *)input
                       spoken:(NSString *)spoken
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _kind = kind;
  _input = [input copy];
  _symbol = [symbol copy];
  self.layer.cornerCurve = kCACornerCurveContinuous;
  _label = [[UILabel alloc] init];
  _label.text = title;
  _label.textAlignment = NSTextAlignmentCenter;
  _label.adjustsFontSizeToFitWidth = YES;
  _label.minimumScaleFactor = 0.6;
  [self addSubview:_label];
  if (symbol) {
    _image = [[UIImageView alloc] init];
    _image.contentMode = UIViewContentModeCenter;
    [self addSubview:_image];
  }
  self.accessibilityLabel = SKSpoken(spoken ?: title);
  self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitKeyboardKey;
  [self sk_traitsDidChange];
  return self;
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  UIFont *font = (_kind == SKPadKeyDigit) ?
                     [SKTheme numberFontForTraits:traits] :
                     [SKTheme bodyFontForTraits:traits];
  if (_kind == SKPadKeyDigit || _kind == SKPadKeyOperator) {
    font = [font fontWithSize:round(font.pointSize * 1.3)];
  }
  if (_kind == SKPadKeyDone) {
    font = [SKTheme titleFontForTraits:traits];
  }
  _label.font = font;
  _image.image = _symbol ? [SKIcons symbol:_symbol size:font.pointSize * 1.2] : nil;
  [self sk_updateLook];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self sk_updateLook];
}

- (void)setOn:(BOOL)on
{
  _on = on;
  [self sk_updateLook];
}

- (void)sk_updateLook
{
  UIColor *fill;
  UIColor *text = SKTheme.labelPrimary;
  switch (_kind) {
    case SKPadKeyDone:
      fill = SKTheme.accentFill;
      text = SKTheme.accentContent;
      break;
    case SKPadKeyOperator:
      fill = SKTheme.fieldFillActive;
      text = SKTheme.accent;
      break;
    case SKPadKeyUnit:
      fill = _on ? [SKTheme.highlight colorWithAlphaComponent:0.3] : SKTheme.fieldFill;
      break;
    case SKPadKeyFunction:
    case SKPadKeyCancel:
      fill = SKTheme.fieldFillActive;
      break;
    default:
      fill = SKTheme.fieldFill;
      break;
  }
  if (self.highlighted) {
    fill = _kind == SKPadKeyDone ? [SKTheme.highlight colorWithAlphaComponent:0.7] :
                                   [UIColor colorWithWhite:1.0 alpha:0.3];
  }
  self.backgroundColor = fill;
  _label.textColor = text;
  _image.tintColor = text;
  if (SKTheme.increaseContrast) {
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
  }
  else {
    self.layer.borderWidth = 0.0;
  }
  self.alpha = [self sk_contentAlpha];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  self.layer.cornerRadius = MIN(12.0, self.bounds.size.height * 0.3);
  _label.frame = CGRectInset(self.bounds, 4.0, 0.0);
  _label.hidden = _image.image != nil;
  _image.frame = self.bounds;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The pad
 * \{ */

static __weak SKNumberPad *g_current_pad = nil;
static BOOL g_input_clicks = YES;

/** An input view with nothing in it whose only job is to let the pad's keys click: UIKit plays
 * `-[UIDevice playInputClick]` only while an input view that enables clicks is on screen. */
@interface SKPadClickInputView : UIInputView <UIInputViewAudioFeedback>
@end
@implementation SKPadClickInputView
- (BOOL)enableInputClicksWhenVisible
{
  return YES;
}
@end

@implementation SKNumberPad {
  __weak SKNumberField *_field;
  NSArray<SKNumberPadUnit *> *_units;
  NSArray<SKNumberPadUnit *> *_parse_units;
  NSMutableString *_text;
  BOOL _replace; /* The initial text is selected: a digit replaces it. */
  BOOL _finished;

  UIView *_display;
  UILabel *_name_label;
  UILabel *_expr_label;
  UILabel *_preview_label;
  NSArray<SKPadKey *> *_grid;
  NSArray<SKPadKey *> *_unit_keys;
  SKPadKey *_cancel_key;
  SKPadKey *_done_key;
  BOOL _error;
  BOOL _embedded;
  /** Laid over the content of the popover holding its field (#presentForField:). */
  BOOL _in_popover;
  void (^_on_finish)(void);
}

+ (void)install
{
#if __has_include("SKNumberField.h")
  SKNumberField.padPresenter = ^(SKNumberField *field) {
    [SKNumberPad presentForField:field];
  };
#endif
}

+ (SKNumberPad *)current
{
  return g_current_pad;
}

+ (BOOL)inputClicks
{
  return g_input_clicks;
}

+ (void)setInputClicks:(BOOL)inputClicks
{
  g_input_clicks = inputClicks;
}

- (UIView *)inputView
{
  /* Taken as the first responder only for the clicks (and a hardware keyboard's keys): an empty
   * input view, nothing on screen. */
  static SKPadClickInputView *empty = nil;
  if (empty == nil) {
    empty = [[SKPadClickInputView alloc] initWithFrame:CGRectZero
                                        inputViewStyle:UIInputViewStyleDefault];
    empty.allowsSelfSizing = NO;
  }
  return empty;
}

static char k_units_key;

+ (void)setUnits:(NSArray<SKNumberPadUnit *> *)units forField:(SKNumberField *)field
{
  objc_setAssociatedObject(field, &k_units_key, [units copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (NSArray<SKNumberPadUnit *> *)unitsForField:(SKNumberField *)field
{
  NSArray<SKNumberPadUnit *> *units = objc_getAssociatedObject(field, &k_units_key);
  if (units) {
    return units;
  }
  NSString *suffix = [field.unitSuffix
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (suffix.length == 0) {
    return @[];
  }
  NSNumber *base = length_units()[suffix];
  if (base) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *sym in @[ @"m", @"cm", @"mm" ]) {
      [out addObject:[SKNumberPadUnit unitWithSymbol:sym
                                              factor:length_units()[sym].doubleValue /
                                                     base.doubleValue]];
    }
    return out;
  }
  if ([suffix isEqualToString:@"°"]) {
    return @[
      [SKNumberPadUnit unitWithSymbol:@"°" factor:1.0],
      [SKNumberPadUnit unitWithSymbol:@"rad" factor:180.0 / M_PI],
    ];
  }
  return @[ [SKNumberPadUnit unitWithSymbol:suffix factor:1.0] ];
}

/** Units for parsing: the buttons plus typed aliases, longest symbol first. */
static NSArray<SKNumberPadUnit *> *parse_units(NSArray<SKNumberPadUnit *> *units)
{
  NSMutableArray<SKNumberPadUnit *> *all = [units mutableCopy];
  for (SKNumberPadUnit *u in units) {
    if ([u.symbol isEqualToString:@"°"]) {
      [all addObject:[SKNumberPadUnit unitWithSymbol:@"deg" factor:u.factor]];
    }
  }
  [all sortUsingComparator:^NSComparisonResult(SKNumberPadUnit *a, SKNumberPadUnit *b) {
    return a.symbol.length > b.symbol.length ? NSOrderedAscending :
           a.symbol.length < b.symbol.length ? NSOrderedDescending :
                                               NSOrderedSame;
  }];
  return all;
}

+ (BOOL)evaluateExpression:(NSString *)expression
                     units:(NSArray<SKNumberPadUnit *> *)units
                    result:(double *)r_value
{
  NSString *text = [display_expression(expression) stringByReplacingOccurrencesOfString:k_minus
                                                                             withString:@"-"];
  text = [text stringByReplacingOccurrencesOfString:k_times withString:@"*"];
  text = [text stringByReplacingOccurrencesOfString:k_divide withString:@"/"];
  if ([text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0) {
    return NO;
  }
  NSArray<SKNumberPadUnit *> *all = parse_units(units);
  SKPadParser p = {text, all, 0, YES};
  const double v = parse_expr(&p);
  skip_space(&p);
  if (!p.ok || p.i != text.length || !isfinite(v)) {
    return NO;
  }
  if (r_value) {
    *r_value = v;
  }
  return YES;
}

/** The field is in the popover on screen (Adjust Last Operation, a header's popover): the pad
 * takes the popover's place over its content, the popover resized to it, and gives the content
 * back when it ends (Done, Cancel). Apple shows one popover at a time: a second popover for the
 * pad replaced the first, the field went with it and Done committed nothing. */
+ (instancetype)sk_presentInPopoverForField:(SKNumberField *)field content:(UIView *)content
{
  UIView *host = content.superview;
  if (host == nil) {
    return nil;
  }
  const CGSize previous = SKPopover.currentPreferredSize;
  __block __weak SKNumberPad *weak_pad = nil;
  __weak UIView *weak_content = content;
  SKNumberPad *pad = [SKNumberPad embeddedPadForField:field
                                             onFinish:^{
                                               SKNumberPad *p = weak_pad;
                                               UIView *c = weak_content;
                                               if (g_current_pad == p) {
                                                 g_current_pad = nil;
                                               }
                                               c.accessibilityElementsHidden = NO;
                                               [SKTheme animate:^{
                                                 p.alpha = 0.0;
                                                 c.alpha = 1.0;
                                               }
                                                     completion:^(BOOL finished) {
                                                       [p removeFromSuperview];
                                                     }];
                                               if (c && SKPopover.currentContent == c) {
                                                 [SKPopover setCurrentPreferredSize:previous
                                                                           animated:YES];
                                               }
                                               UIAccessibilityPostNotification(
                                                   UIAccessibilityScreenChangedNotification, c);
                                             }];
  weak_pad = pad;
  pad->_in_popover = YES;
  pad.traitOverrides.preferredContentSizeCategory =
      field.traitCollection.preferredContentSizeCategory;
  pad.frame = content.frame;
  pad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  pad.alpha = 0.0;
  [host insertSubview:pad aboveSubview:content];
  content.accessibilityElementsHidden = YES;
  [SKTheme animate:^{
    pad.alpha = 1.0;
    content.alpha = 0.0;
  }
        completion:nil];
  [SKPopover setCurrentPreferredSize:[pad sk_preferredSize] animated:YES];
  g_current_pad = pad;
  [pad becomeFirstResponder];
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, pad);
  return pad;
}

+ (instancetype)presentForField:(SKNumberField *)field
{
  if (field.window == nil) {
    return nil;
  }
  UIView *content = SKPopover.currentContent;
  if (content && [field isDescendantOfView:content]) {
    SKNumberPad *embedded = [self sk_presentInPopoverForField:field content:content];
    if (embedded) {
      return embedded;
    }
  }
  SKNumberPad *pad = [[SKNumberPad alloc] initWithField:field];
  [pad sk_setDensity:[SKTheme densityForTraits:field.traitCollection]];
  pad.traitOverrides.preferredContentSizeCategory =
      field.traitCollection.preferredContentSizeCategory;
  __weak SKNumberPad *weak_pad = pad;
  [SKPopover presentContent:pad
              preferredSize:[pad sk_preferredSize]
                   fromRect:field.bounds
                     inView:field
                    options:SKPopoverOptionPreferSide
                  onDismiss:^(SKPopoverDismissReason reason) {
                    [weak_pad sk_dismissedWithReason:reason];
                  }];
  g_current_pad = pad;
  if (g_input_clicks) {
    /* No shortcuts bar over the empty input view. */
    pad.inputAssistantItem.leadingBarButtonGroups = @[];
    pad.inputAssistantItem.trailingBarButtonGroups = @[];
    dispatch_async(dispatch_get_main_queue(), ^{
      SKNumberPad *p = weak_pad;
      if (p && p.window && g_current_pad == p) {
        [p becomeFirstResponder];
      }
    });
  }
  return pad;
}

+ (instancetype)embeddedPadForField:(SKNumberField *)field onFinish:(void (^)(void))on_finish
{
  SKNumberPad *pad = [[SKNumberPad alloc] initWithField:field];
  pad->_embedded = YES;
  pad->_on_finish = [on_finish copy];
  [pad sk_setDensity:[SKTheme densityForTraits:field.traitCollection]];
  return pad;
}

- (CGSize)sizeThatFits:(CGSize)size
{
  return [self sk_preferredSize];
}

- (void)sk_finished
{
  if (_embedded) {
    void (^on_finish)(void) = _on_finish;
    _on_finish = nil;
    if (on_finish) {
      on_finish();
    }
  }
  else if (SKPopover.currentContent == self) {
    [SKPopover dismissCurrentAnimated:YES];
  }
}

- (instancetype)initWithField:(SKNumberField *)field
{
  if (!(self = [super initWithFrame:CGRectMake(0, 0, 300, 460)])) {
    return nil;
  }
  _field = field;
  _units = [SKNumberPad unitsForField:field];
  _parse_units = _units;
  _text = [NSMutableString stringWithString:display_expression(field.editText ?: @"")];
  _replace = _text.length > 0;

  _display = [[UIView alloc] init];
  _display.isAccessibilityElement = YES;
  _display.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
  [self addSubview:_display];
  _name_label = [[UILabel alloc] init];
  _name_label.textColor = SKTheme.labelSecondary;
  _name_label.text = field.label.length ? field.label : field.accessibilityLabel;
  [_display addSubview:_name_label];
  _expr_label = [[UILabel alloc] init];
  _expr_label.textAlignment = NSTextAlignmentRight;
  _expr_label.adjustsFontSizeToFitWidth = YES;
  _expr_label.minimumScaleFactor = 0.5;
  _expr_label.lineBreakMode = NSLineBreakByTruncatingHead;
  [_display addSubview:_expr_label];
  _preview_label = [[UILabel alloc] init];
  _preview_label.textAlignment = NSTextAlignmentRight;
  _preview_label.textColor = SKTheme.labelSecondary;
  [_display addSubview:_preview_label];

  /* Grid: C ( ) ÷ / 7 8 9 × / 4 5 6 − / 1 2 3 + / ± 0 . ⌫ */
  NSArray *defs = @[
    @[ @"C", @"", @(SKPadKeyFunction), @"clear", @"Clear" ],
    @[ @"(", @"", @(SKPadKeyOperator), @"(", @"Open parenthesis" ],
    @[ @")", @"", @(SKPadKeyOperator), @")", @"Close parenthesis" ],
    @[ k_divide, @"", @(SKPadKeyOperator), k_divide, @"Divide" ],
    @[ @"7", @"", @(SKPadKeyDigit), @"7", @"7" ],
    @[ @"8", @"", @(SKPadKeyDigit), @"8", @"8" ],
    @[ @"9", @"", @(SKPadKeyDigit), @"9", @"9" ],
    @[ k_times, @"", @(SKPadKeyOperator), k_times, @"Multiply" ],
    @[ @"4", @"", @(SKPadKeyDigit), @"4", @"4" ],
    @[ @"5", @"", @(SKPadKeyDigit), @"5", @"5" ],
    @[ @"6", @"", @(SKPadKeyDigit), @"6", @"6" ],
    @[ k_minus, @"", @(SKPadKeyOperator), k_minus, @"Minus" ],
    @[ @"1", @"", @(SKPadKeyDigit), @"1", @"1" ],
    @[ @"2", @"", @(SKPadKeyDigit), @"2", @"2" ],
    @[ @"3", @"", @(SKPadKeyDigit), @"3", @"3" ],
    @[ @"+", @"", @(SKPadKeyOperator), @"+", @"Plus" ],
    @[ @"±", @"plus.forwardslash.minus", @(SKPadKeyFunction), @"negate", @"Change sign" ],
    @[ @"0", @"", @(SKPadKeyDigit), @"0", @"0" ],
    @[ @".", @"", @(SKPadKeyDigit), @".", @"Decimal point" ],
    @[ @"⌫", @"delete.left", @(SKPadKeyFunction), @"backspace", @"Delete" ],
  ];
  NSMutableArray<SKPadKey *> *grid = [NSMutableArray array];
  for (NSArray *d in defs) {
    NSString *symbol = [d[1] length] ? d[1] : nil;
    SKPadKey *key = [[SKPadKey alloc] initWithTitle:d[0]
                                             symbol:symbol
                                               kind:(SKPadKeyKind)[d[2] integerValue]
                                              input:d[3]
                                             spoken:NSLocalizedString(d[4], nil)];
    [key addTarget:self action:@selector(sk_key:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:key];
    [grid addObject:key];
  }
  _grid = grid;

  NSMutableArray<SKPadKey *> *unit_keys = [NSMutableArray array];
  for (SKNumberPadUnit *unit in _units) {
    SKPadKey *key = [[SKPadKey alloc] initWithTitle:unit.symbol
                                             symbol:nil
                                               kind:SKPadKeyUnit
                                              input:unit.symbol
                                             spoken:unit.spokenName];
    key.on = unit.factor == 1.0;
    [key addTarget:self action:@selector(sk_key:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:key];
    [unit_keys addObject:key];
  }
  SKPadKey *pi = [[SKPadKey alloc] initWithTitle:k_pi
                                          symbol:nil
                                            kind:SKPadKeyOperator
                                           input:k_pi
                                          spoken:NSLocalizedString(@"Pi", nil)];
  [pi addTarget:self action:@selector(sk_key:) forControlEvents:UIControlEventTouchUpInside];
  [self addSubview:pi];
  [unit_keys addObject:pi];
  _unit_keys = unit_keys;

  _cancel_key = [[SKPadKey alloc] initWithTitle:NSLocalizedString(@"Cancel", nil)
                                         symbol:nil
                                           kind:SKPadKeyCancel
                                          input:@"cancel"
                                         spoken:nil];
  [_cancel_key addTarget:self
                  action:@selector(sk_key:)
        forControlEvents:UIControlEventTouchUpInside];
  [self addSubview:_cancel_key];
  _done_key = [[SKPadKey alloc] initWithTitle:NSLocalizedString(@"Done", nil)
                                       symbol:nil
                                         kind:SKPadKeyDone
                                        input:@"done"
                                       spoken:nil];
  [_done_key addTarget:self action:@selector(sk_key:) forControlEvents:UIControlEventTouchUpInside];
  [self addSubview:_done_key];

  self.accessibilityLabel = NSLocalizedString(@"Number pad", nil);
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_traitsChanged];
  return self;
}

- (SKNumberField *)field
{
  return _field;
}

- (NSString *)expression
{
  return [_text copy];
}

/* Layout. */

- (CGFloat)sk_keyHeight
{
  return MAX(SKTheme.minimumHitSize, [SKTheme controlHeightForTraits:self.traitCollection] + 12.0);
}

- (CGFloat)sk_displayHeight
{
  UITraitCollection *traits = self.traitCollection;
  return ceil([SKTheme smallFontForTraits:traits].lineHeight * 2.0 +
              [self sk_expressionFont].lineHeight + 14.0);
}

- (UIFont *)sk_expressionFont
{
  UIFont *f = [SKTheme numberFontForTraits:self.traitCollection];
  return [f fontWithSize:round(f.pointSize * 1.7)];
}

- (CGSize)sk_preferredSize
{
  const CGFloat kh = [self sk_keyHeight];
  const CGFloat gap = 6.0, pad = 12.0;
  const CGFloat kw = round(kh * 1.45);
  const CGFloat w = pad * 2.0 + kw * 4.0 + gap * 3.0;
  const CGFloat h = pad * 2.0 + [self sk_displayHeight] + gap + 7.0 * kh + 7.0 * gap;
  return CGSizeMake(w, h);
}

- (void)sk_traitsChanged
{
  UITraitCollection *traits = self.traitCollection;
  _name_label.font = [SKTheme smallFontForTraits:traits];
  _expr_label.font = [self sk_expressionFont];
  _preview_label.font = [SKTheme smallFontForTraits:traits];
  [self sk_update];
  [self setNeedsLayout];
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[self sk_preferredSize] animated:NO];
  }
}

static void layout_row(NSArray<UIView *> *views, CGFloat x, CGFloat y, CGFloat w, CGFloat h,
                       CGFloat gap)
{
  const NSUInteger n = views.count;
  if (n == 0) {
    return;
  }
  const CGFloat kw = (w - gap * (n - 1)) / n;
  for (NSUInteger i = 0; i < n; i++) {
    views[i].frame = CGRectMake(round(x + i * (kw + gap)), y, round(kw), h);
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat pad = 12.0, gap = 6.0;
  const CGFloat kh = [self sk_keyHeight];
  const CGFloat w = self.bounds.size.width - pad * 2.0;
  CGFloat y = pad;
  const CGFloat dh = [self sk_displayHeight];
  _display.frame = CGRectMake(pad, y, w, dh);
  const CGFloat small = ceil(_name_label.font.lineHeight);
  _name_label.frame = CGRectMake(4.0, 2.0, w - 8.0, small);
  _expr_label.frame = CGRectMake(4.0, small + 4.0, w - 8.0, ceil(_expr_label.font.lineHeight));
  _preview_label.frame = CGRectMake(4.0, CGRectGetMaxY(_expr_label.frame) + 2.0, w - 8.0, small);
  y += dh + gap;
  for (NSUInteger r = 0; r < 5; r++) {
    layout_row([_grid subarrayWithRange:NSMakeRange(r * 4, 4)], pad, y, w, kh, gap);
    y += kh + gap;
  }
  layout_row(_unit_keys, pad, y, w, kh, gap);
  y += kh + gap;
  layout_row(@[ _cancel_key, _done_key ], pad, y, w, kh, gap);
}

/* Editing. */

- (void)sk_update
{
  NSString *shown = _text.length ? _text : @"0";
  if (_replace && _text.length) {
    /* The initial text is selected: shown on an accent fill, as a selection. */
    NSMutableAttributedString *s = [[NSMutableAttributedString alloc]
        initWithString:shown
            attributes:@{
              NSFontAttributeName : [self sk_expressionFont],
              NSForegroundColorAttributeName : SKTheme.labelPrimary,
              NSBackgroundColorAttributeName : [SKTheme.highlight colorWithAlphaComponent:0.45],
            }];
    _expr_label.attributedText = s;
  }
  else {
    _expr_label.attributedText = nil;
    _expr_label.text = shown;
    _expr_label.font = [self sk_expressionFont];
    _expr_label.textColor = _text.length ? SKTheme.labelPrimary : SKTheme.labelTertiary;
  }

  NSString *base_symbol = nil;
  for (SKNumberPadUnit *u in _units) {
    if (u.factor == 1.0) {
      base_symbol = u.symbol;
    }
  }
  if (base_symbol == nil) {
    base_symbol = _field.unitSuffix;
  }
  double v = 0.0;
  NSString *preview = @"";
  _preview_label.textColor = SKTheme.labelSecondary;
  if (_error) {
    preview = NSLocalizedString(@"Invalid expression", nil);
    _preview_label.textColor = SKTheme.statusError;
  }
  else if ([SKNumberPad evaluateExpression:_text units:_parse_units result:&v]) {
    NSString *num = format_number(v);
    const BOOL same = [num isEqualToString:[_text stringByTrimmingCharactersInSet:
                                                      NSCharacterSet.whitespaceCharacterSet]];
    if (!same) {
      preview = base_symbol.length ?
                    [NSString stringWithFormat:@"= %@ %@", num, base_symbol] :
                    [NSString stringWithFormat:@"= %@", num];
    }
  }
  _preview_label.text = preview;
  /* The field shows what is typed as it's typed (the selected initial text: its value). */
  SKNumberField *field = _field;
  if (field && field.isTypedEditing) {
    field.liveText = _replace ? nil : shown;
    [field sendActionsForControlEvents:UIControlEventEditingChanged];
  }
  _display.accessibilityLabel = _name_label.text;
  _display.accessibilityValue = preview.length ?
                                    [NSString stringWithFormat:@"%@, %@", shown, preview] :
                                    shown;
}

static BOOL is_operator_char(unichar c)
{
  return c == '+' || c == 0x2212 || c == 0x00D7 || c == 0x00F7 || c == '^' || c == '-' ||
         c == '*' || c == '/';
}

static BOOL is_value_start(NSString *t)
{
  if (t.length == 0) {
    return NO;
  }
  const unichar c = [t characterAtIndex:0];
  return (c >= '0' && c <= '9') || c == '.' || c == '(' || c == 0x03C0;
}

- (void)typeText:(NSString *)input
{
  NSString *t = display_expression(input);
  if (t.length == 0) {
    return;
  }
  _error = NO;
  if (_replace) {
    _replace = NO;
    if (is_value_start(t)) {
      [_text setString:@""];
    }
  }
  const unichar c = [t characterAtIndex:0];
  NSString *trimmed = [_text stringByTrimmingCharactersInSet:
                                 NSCharacterSet.whitespaceCharacterSet];
  const unichar last = trimmed.length ? [trimmed characterAtIndex:trimmed.length - 1] : 0;
  if (t.length == 1 && is_operator_char(c) && c != '-' && c != 0x2212) {
    /* A binary operator: needs something before it; a second one replaces the first. */
    if (trimmed.length == 0 || last == '(') {
      return;
    }
    if (is_operator_char(last)) {
      [_text setString:[trimmed substringToIndex:trimmed.length - 1]];
      trimmed = [_text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
      [_text setString:trimmed];
    }
    [_text appendFormat:@" %@ ", t];
  }
  else if (t.length == 1 && (c == '-' || c == 0x2212)) {
    /* Minus: binary after a value, else the sign of what follows. */
    if (trimmed.length && !is_operator_char(last) && last != '(') {
      [_text setString:trimmed];
      [_text appendFormat:@" %@ ", k_minus];
    }
    else if (last != 0x2212 && last != '-') {
      [_text appendString:k_minus];
    }
  }
  else if (!is_value_start(t) && ![t isEqualToString:@")"]) {
    /* A unit or a letter: a space after a number reads like Blender's "25 cm". */
    if (last >= '0' && last <= '9' && t.length > 1) {
      [_text appendString:@" "];
    }
    else if (last >= '0' && last <= '9' && ![t isEqualToString:@"°"] &&
             ![t isEqualToString:@"%"])
    {
      [_text appendString:@" "];
    }
    [_text appendString:t];
  }
  else {
    [_text appendString:t];
  }
  [self sk_update];
}

- (void)backspace
{
  _error = NO;
  if (_replace) {
    _replace = NO;
    [_text setString:@""];
    [self sk_update];
    return;
  }
  NSString *trimmed = [_text stringByTrimmingCharactersInSet:
                                 NSCharacterSet.whitespaceCharacterSet];
  /* A whole unit symbol at the end goes in one step. */
  for (SKNumberPadUnit *u in parse_units(_units)) {
    if (u.symbol.length > 1 && [trimmed hasSuffix:u.symbol]) {
      trimmed = [trimmed substringToIndex:trimmed.length - u.symbol.length];
      [_text setString:[trimmed stringByTrimmingCharactersInSet:
                                    NSCharacterSet.whitespaceCharacterSet]];
      [self sk_update];
      return;
    }
  }
  if (trimmed.length) {
    const NSRange last = [trimmed rangeOfComposedCharacterSequenceAtIndex:trimmed.length - 1];
    trimmed = [trimmed substringToIndex:last.location];
  }
  [_text setString:[trimmed stringByTrimmingCharactersInSet:
                                NSCharacterSet.whitespaceCharacterSet]];
  [self sk_update];
}

- (void)clear
{
  _error = NO;
  _replace = NO;
  [_text setString:@""];
  [self sk_update];
}

- (void)sk_negate
{
  _error = NO;
  _replace = NO;
  NSString *t = [_text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (t.length == 0) {
    [_text setString:k_minus];
  }
  else if ([t hasPrefix:[k_minus stringByAppendingString:@"("]] && [t hasSuffix:@")"]) {
    [_text setString:[t substringWithRange:NSMakeRange(2, t.length - 3)]];
  }
  else if ([t hasPrefix:k_minus] || [t hasPrefix:@"-"]) {
    NSString *rest = [t substringFromIndex:1];
    double v;
    if ([SKNumberPad evaluateExpression:rest units:_parse_units result:&v] &&
        [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
                                                          @"+−×÷"]]
                .location == NSNotFound)
    {
      [_text setString:rest];
    }
    else {
      [_text setString:[NSString stringWithFormat:@"%@(%@)", k_minus, t]];
    }
  }
  else if ([t rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
                                                          @"+−×÷^"]]
               .location == NSNotFound)
  {
    [_text setString:[k_minus stringByAppendingString:t]];
  }
  else {
    [_text setString:[NSString stringWithFormat:@"%@(%@)", k_minus, t]];
  }
  [self sk_update];
}

- (void)sk_key:(SKPadKey *)key
{
  [UIDevice.currentDevice playInputClick];
  NSString *input = key.input;
  if ([input isEqualToString:@"done"]) {
    [self done];
  }
  else if ([input isEqualToString:@"cancel"]) {
    [self cancel];
  }
  else if ([input isEqualToString:@"clear"]) {
    [self clear];
  }
  else if ([input isEqualToString:@"backspace"]) {
    [self backspace];
  }
  else if ([input isEqualToString:@"negate"]) {
    [self sk_negate];
  }
  else {
    [self typeText:input];
  }
}

/* Committing. */

/** What the field gets: the raw expression for a field with its own parser (Blender's units
 * and Python), else the evaluated number. */
- (NSString *)sk_commitText
{
  SKNumberField *field = _field;
  NSString *ascii = ascii_expression(_text);
  if (field.parser) {
    return ascii;
  }
  double v;
  if ([SKNumberPad evaluateExpression:_text units:_parse_units result:&v]) {
    return [NSString stringWithFormat:@"%.17g", v];
  }
  return ascii;
}

- (BOOL)done
{
  SKNumberField *field = _field;
  if (_finished) {
    return NO;
  }
  if (field == nil) {
    /* The field went while the pad was open (its row built again after an undo, a file load,
     * its data deleted): nothing to apply to, so the pad ends, as Blender ends a text edit whose
     * button is gone. It returned NO here and stayed up: a modal popover over the whole screen
     * that no key closed (12-04, test_panel_lifetime). */
    _finished = YES;
    [self sk_finished];
    return YES;
  }
  if (!field.isTypedEditing) {
    /* The field's edit already ended elsewhere (committed or cancelled, e.g. a hardware
     * keyboard's Return on the field): the pad's own text is stale and must not be applied. */
    _finished = YES;
    [self sk_finished];
    return YES;
  }
  if (_replace || _text.length == 0) {
    /* Nothing typed: keeps the value, ends the edit. */
    if (_text.length == 0) {
      [_text setString:display_expression(field.editText ?: @"")];
    }
  }
  if (![field commitTypedText:[self sk_commitText]]) {
    /* The field played the error haptic; show why and shake. */
    _error = YES;
    [self sk_update];
    if (!SKTheme.reduceMotion) {
      CAKeyframeAnimation *shake = [CAKeyframeAnimation
          animationWithKeyPath:@"transform.translation.x"];
      shake.values = @[ @0, @-8, @8, @-6, @6, @-3, @3, @0 ];
      shake.duration = 0.4;
      [_display.layer addAnimation:shake forKey:@"shake"];
    }
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                                    _preview_label.text);
    return NO;
  }
  _finished = YES;
  [self sk_finished];
  return YES;
}

- (void)cancel
{
  if (_finished) {
    return;
  }
  _finished = YES;
  [_field cancelTypedEdit];
  [self sk_finished];
}

- (void)sk_dismissedWithReason:(SKPopoverDismissReason)reason
{
  if (g_current_pad == self) {
    g_current_pad = nil;
  }
  if (_finished) {
    return;
  }
  if (reason == SKPopoverDismissReasonEscape) {
    [self cancel];
    return;
  }
  [self applyFromOutside];
}

- (void)willMoveToWindow:(UIWindow *)new_window
{
  [super willMoveToWindow:new_window];
  if (new_window == nil && _in_popover && !_finished) {
    if (g_current_pad == self) {
      g_current_pad = nil;
    }
    [self applyFromOutside];
  }
}

- (void)applyFromOutside
{
  if (_finished) {
    return;
  }
  /* Tapping outside (or another popover opening) applies, the iOS way; bad input restores. */
  _embedded = NO; /* The host is closing: nothing to hand back to. */
  _on_finish = nil;
  if (![self done]) {
    _finished = YES;
    [_field cancelTypedEdit];
  }
}

/* Hardware keyboard. */

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
  UIKeyCommand *escape = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                             modifierFlags:0
                                                    action:@selector(sk_escapeKey:)];
  escape.wantsPriorityOverSystemBehavior = YES;
  return @[ escape ];
}

- (void)sk_escapeKey:(id)sender
{
  [self cancel];
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  BOOL handled = NO;
  for (UIPress *press in presses) {
    UIKey *key = press.key;
    if (key == nil) {
      continue;
    }
    if (key.modifierFlags & (UIKeyModifierCommand | UIKeyModifierControl)) {
      continue;
    }
    switch (key.keyCode) {
      case UIKeyboardHIDUsageKeyboardReturnOrEnter:
      case UIKeyboardHIDUsageKeypadEnter:
        [self done];
        handled = YES;
        continue;
      case UIKeyboardHIDUsageKeyboardDeleteOrBackspace:
        [self backspace];
        handled = YES;
        continue;
      case UIKeyboardHIDUsageKeyboardDeleteForward:
        [self clear];
        handled = YES;
        continue;
      default:
        break;
    }
    NSString *chars = key.characters;
    if (chars.length == 0) {
      continue;
    }
    const unichar c = [chars characterAtIndex:0];
    if ([NSCharacterSet.controlCharacterSet characterIsMember:c]) {
      continue;
    }
    if (c == ' ') {
      handled = YES;
      continue;
    }
    [self typeText:chars];
    handled = YES;
  }
  if (!handled) {
    [super pressesBegan:presses withEvent:event];
  }
}

@end

/** \} */

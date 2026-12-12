/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKItems.h"
#import "SKNumberField.h"

#import <UIKit/UIGestureRecognizerSubclass.h>
#import <float.h>
#import <math.h>

#import "SKMisc.h"
#import "SKTextField.h"
#import "SKGlass.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* Blender's constants (`interface_handlers.cc`, `UI_interface_c.hh`). */
static const double k_scale_log_min = 0.5e-8;      /* UI_PROP_SCALE_LOG_MIN */
static const double k_scale_log_snap_offset = 0.03; /* UI_PROP_SCALE_LOG_SNAP_OFFSET */
static const NSInteger k_precision_float_max = 6;  /* UI_PRECISION_FLOAT_MAX */
static const double k_precision_float_scale = 0.01; /* UI_PRECISION_FLOAT_SCALE */

typedef NS_ENUM(NSInteger, SKSnap) {
  SKSnapOff = 0,
  SKSnapOn = 1,
  SKSnapOnSmall = 2,
};

/* -------------------------------------------------------------------- */
/** \name Expression parser
 *
 * A small recursive-descent evaluator for typed values, so a number field works without
 * Python: `1.5*2`, `(10+5)/3`, `-2^2`, `90/4`, `2π`.
 * \{ */

typedef struct SKExpr {
  const unichar *s;
  NSUInteger len;
  NSUInteger pos;
  BOOL error;
} SKExpr;

static double expr_sum(SKExpr *e);

static unichar expr_peek(const SKExpr *e)
{
  return (e->pos < e->len) ? e->s[e->pos] : 0;
}

static BOOL expr_accept(SKExpr *e, unichar c)
{
  if (expr_peek(e) == c) {
    e->pos++;
    return YES;
  }
  return NO;
}

static double expr_number(SKExpr *e)
{
  const NSUInteger start = e->pos;
  BOOL digits = NO;
  while (expr_peek(e) >= '0' && expr_peek(e) <= '9') {
    e->pos++;
    digits = YES;
  }
  if (expr_peek(e) == '.') {
    e->pos++;
    while (expr_peek(e) >= '0' && expr_peek(e) <= '9') {
      e->pos++;
      digits = YES;
    }
  }
  if (!digits) {
    e->error = YES;
    return 0.0;
  }
  if (expr_peek(e) == 'e' || expr_peek(e) == 'E') {
    const NSUInteger save = e->pos;
    e->pos++;
    if (expr_peek(e) == '+' || expr_peek(e) == '-') {
      e->pos++;
    }
    BOOL exp_digits = NO;
    while (expr_peek(e) >= '0' && expr_peek(e) <= '9') {
      e->pos++;
      exp_digits = YES;
    }
    if (!exp_digits) {
      e->pos = save;
    }
  }
  char buf[64];
  const NSUInteger n = MIN(e->pos - start, (NSUInteger)63);
  for (NSUInteger i = 0; i < n; i++) {
    buf[i] = (char)e->s[start + i];
  }
  buf[n] = 0;
  return strtod(buf, NULL);
}

static double expr_unary(SKExpr *e);

static double expr_primary(SKExpr *e)
{
  if (expr_accept(e, '(')) {
    const double v = expr_sum(e);
    if (!expr_accept(e, ')')) {
      e->error = YES;
    }
    return v;
  }
  if (expr_accept(e, 0x03C0 /* π */)) {
    return M_PI;
  }
  if (e->pos + 1 < e->len && (e->s[e->pos] == 'p' || e->s[e->pos] == 'P') &&
      (e->s[e->pos + 1] == 'i' || e->s[e->pos + 1] == 'I'))
  {
    e->pos += 2;
    return M_PI;
  }
  double v = expr_number(e);
  /* "2π" and "2(3+1)": a number directly followed by π or a bracket multiplies. */
  if (!e->error && (expr_peek(e) == 0x03C0 || expr_peek(e) == '(' || expr_peek(e) == 'p' ||
                    expr_peek(e) == 'P'))
  {
    v *= expr_primary(e);
  }
  return v;
}

static double expr_power(SKExpr *e)
{
  const double base = expr_primary(e);
  if (expr_accept(e, '^')) {
    return pow(base, expr_unary(e));
  }
  if (e->pos + 1 < e->len && e->s[e->pos] == '*' && e->s[e->pos + 1] == '*') {
    e->pos += 2;
    return pow(base, expr_unary(e));
  }
  return base;
}

static double expr_unary(SKExpr *e)
{
  if (expr_accept(e, '-')) {
    return -expr_unary(e);
  }
  if (expr_accept(e, '+')) {
    return expr_unary(e);
  }
  return expr_power(e);
}

static double expr_product(SKExpr *e)
{
  double v = expr_unary(e);
  while (!e->error) {
    if (e->pos + 1 < e->len && e->s[e->pos] == '*' && e->s[e->pos + 1] == '*') {
      break; /* Power, handled below the unary minus. */
    }
    if (expr_accept(e, '*')) {
      v *= expr_unary(e);
    }
    else if (expr_accept(e, '/')) {
      v /= expr_unary(e);
    }
    else {
      break;
    }
  }
  return v;
}

static double expr_sum(SKExpr *e)
{
  double v = expr_product(e);
  while (!e->error) {
    if (expr_accept(e, '+')) {
      v += expr_product(e);
    }
    else if (expr_accept(e, '-')) {
      v -= expr_product(e);
    }
    else {
      break;
    }
  }
  return v;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Scrub gesture
 *
 * Begins once the finger has moved a few points mostly sideways; fails on mostly vertical
 * movement so an enclosing scroll view can scroll.
 * \{ */

@interface SKScrubGestureRecognizer : UIGestureRecognizer
@end

@implementation SKScrubGestureRecognizer {
  UITouch *_touch;
  CGPoint _start;
}

- (void)reset
{
  [super reset];
  _touch = nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch || touches.count > 1) {
    /* A second finger: not a scrub. */
    [(SKNumberField *)self.view
        sk_trace:[NSString stringWithFormat:@"scrub refused: not the first touch (%s, %lu new)",
                                            _touch ? "one is held" : "none held",
                                            (unsigned long)touches.count]];
    if (self.state == UIGestureRecognizerStatePossible) {
      self.state = UIGestureRecognizerStateFailed;
    }
    return;
  }
  _touch = touches.anyObject;
  _start = [_touch locationInView:nil];
  [(SKNumberField *)self.view
      sk_trace:[NSString stringWithFormat:@"touch down (type %ld) at x %.0f",
                                          (long)_touch.type, [_touch locationInView:self.view].x]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch == nil || ![touches containsObject:_touch]) {
    return;
  }
  if (self.state == UIGestureRecognizerStatePossible) {
    const CGPoint p = [_touch locationInView:nil];
    const CGFloat dx = fabs(p.x - _start.x);
    const CGFloat dy = fabs(p.y - _start.y);
    /* Pointer drags (trackpad) need less travel than a finger. */
    const BOOL pointer = _touch.type == UITouchTypeIndirectPointer;
    const CGFloat h_threshold = pointer ? 3.0 : 6.0;
    const CGFloat v_threshold = pointer ? 6.0 : 8.0;
    if (dx >= h_threshold && dx > dy) {
      self.state = UIGestureRecognizerStateBegan;
    }
    else if (dy >= v_threshold && dy >= dx) {
      [(SKNumberField *)self.view sk_trace:@"scrub refused: the touch moved up or down"];
      self.state = UIGestureRecognizerStateFailed;
    }
    return;
  }
  if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged)
  {
    self.state = UIGestureRecognizerStateChanged;
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch == nil || ![touches containsObject:_touch]) {
    return;
  }
  if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged)
  {
    self.state = UIGestureRecognizerStateEnded;
  }
  else {
    self.state = UIGestureRecognizerStateFailed;
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [(SKNumberField *)self.view sk_trace:@"the touch was cancelled (another gesture or view took it)"];
  if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged)
  {
    self.state = UIGestureRecognizerStateCancelled;
  }
  else {
    self.state = UIGestureRecognizerStateFailed;
  }
}

- (CGPoint)locationInView:(UIView *)view
{
  return _touch ? [_touch locationInView:view] : [super locationInView:view];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Number field
 * \{ */

static void (^g_pad_presenter)(SKNumberField *field) = nil;

@interface SKNumberField () <UITextFieldDelegate, UIGestureRecognizerDelegate>
/* Used by #SKFieldStack. */
@property(nonatomic) UIRectCorner sk_corners;
@property(nonatomic) BOOL sk_multiSelected;
@property(nonatomic, nullable, copy) NSString *sk_accessibilityPrefix;
@property(nonatomic, nullable, copy) NSArray<SKNumberField *> *sk_typedGroup;
@property(nonatomic, nullable, copy) void (^sk_typedEnded)(void);
@property(nonatomic, readonly) double sk_dragStartValue;
- (void)sk_dragBeginAtX:(CGFloat)x;
- (BOOL)sk_dragMoveToX:(CGFloat)x modifiers:(SKModifierFlags)mods;
- (void)sk_dragEndCancelled:(BOOL)cancelled;
- (void)sk_setValueFromUser:(double)value;
- (double)sk_softMinEff;
- (double)sk_softMaxEff;
@end

/** -=S=- (12-09) The field's text, drawn over the slider's glass bar (a subview draws over its
 * view's own drawing, so the text needs a layer of its own above the glass). */
@interface SKNumberFieldText : UIView
@property(nonatomic, weak) SKNumberField *owner;
@end

@interface SKNumberField (SKDrawPass)
- (void)sk_drawPass:(BOOL)ground;
@end

@implementation SKNumberFieldText
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.isAccessibilityElement = NO;
  }
  return self;
}
- (void)drawRect:(CGRect)rect
{
  [self.owner sk_drawPass:NO];
}
@end

@implementation SKNumberField {
  /* -=S=- (12-09, the user: the lit menu row's glass "with dimension", not a flat colour, for
   * the bars too): the slider's fill as the menu's lit-row glass (#SKMakeHighlightGlass), in a
   * view clipped to the field's shape, the text drawn over it by #_text_view. */
  UIView *_bar_clip;
  CAShapeLayer *_bar_mask;
  SKGlassView *_bar_glass;
  SKNumberFieldText *_text_view;
  SKScrubGestureRecognizer *_scrub;
  SKKitTextField *_inline;
  double _typed_start_value;
  BOOL _rejected;

  /* Drag state (names follow Blender's `HandleButtonData`). */
  double _start_value;    /* Value when the drag began (cancel restores it). */
  double _drag_value;     /* Value the drag math starts from (rebased when Shift changes). */
  CGFloat _drag_start_x;  /* Moves when the value hits a soft limit. */
  double _drag_f_start;   /* Slider: fraction at the rebase. */
  BOOL _precise;
  BOOL _at_limit;
  BOOL _snap_valid;
  double _last_snap_value;
}

+ (void (^)(SKNumberField *))padPresenter
{
  return g_pad_presenter;
}

+ (void)setPadPresenter:(void (^)(SKNumberField *))padPresenter
{
  g_pad_presenter = [padPresenter copy];
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _hardMin = _softMin = -DBL_MAX;
  _hardMax = _softMax = DBL_MAX;
  _step = 10.0;
  _precision = 3;
  _sk_corners = UIRectCornerAllCorners;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;

  _scrub = [[SKScrubGestureRecognizer alloc] initWithTarget:self action:@selector(sk_scrub:)];
  _scrub.delegate = self;
  [self addGestureRecognizer:_scrub];
  [self sk_updateAccessibility];
  return self;
}

/* -------------------------------------------------------------------- */
/* Properties. */

static double clamp_d(double v, double lo, double hi)
{
  return (v < lo) ? lo : (v > hi) ? hi : v;
}

- (double)sk_softMinEff
{
  return clamp_d(_softMin, _hardMin, _hardMax);
}

- (double)sk_softMaxEff
{
  return clamp_d(_softMax, MAX(_hardMin, [self sk_softMinEff]), _hardMax);
}

- (void)setValue:(double)value
{
  if (!isfinite(value) && fabs(value) != DBL_MAX) {
    return;
  }
  value = clamp_d(value, _hardMin, _hardMax);
  if (_integer) {
    value = round(value);
  }
  if (value == _value) {
    return;
  }
  _value = value;
  [self setNeedsDisplay];
  [self sk_updateAccessibility];
}

- (void)setHardMin:(double)hardMin
{
  _hardMin = hardMin;
  self.value = _value;
  [self setNeedsDisplay];
}

- (void)setHardMax:(double)hardMax
{
  _hardMax = hardMax;
  self.value = _value;
  [self setNeedsDisplay];
}

- (void)setSoftMin:(double)softMin
{
  _softMin = softMin;
  [self setNeedsDisplay];
}

- (void)setSoftMax:(double)softMax
{
  _softMax = softMax;
  [self setNeedsDisplay];
}

- (void)setPrecision:(NSInteger)precision
{
  _precision = MAX(0, MIN(precision, k_precision_float_max));
  [self sk_changed];
}

- (void)setInteger:(BOOL)integer
{
  _integer = integer;
  if (integer) {
    _value = round(_value);
  }
  [self sk_changed];
}

- (void)setShowsSlider:(BOOL)showsSlider
{
  _showsSlider = showsSlider;
  [self sk_changed];
}

- (void)setLabel:(NSString *)label
{
  _label = [label copy];
  [self sk_changed];
}

- (void)setUnitSuffix:(NSString *)unitSuffix
{
  _unitSuffix = [unitSuffix copy];
  [self sk_changed];
}

- (void)setFormatter:(NSString *_Nonnull (^)(double))formatter
{
  _formatter = [formatter copy];
  [self sk_changed];
}

- (void)setAxisColor:(UIColor *)axisColor
{
  _axisColor = [axisColor copy];
  [self sk_changed];
}

- (void)setSk_corners:(UIRectCorner)sk_corners
{
  _sk_corners = sk_corners;
  [self setNeedsDisplay];
}

- (void)setSk_multiSelected:(BOOL)sk_multiSelected
{
  _sk_multiSelected = sk_multiSelected;
  [self setNeedsDisplay];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (void)sk_changed
{
  [self invalidateIntrinsicContentSize];
  [self setNeedsDisplay];
  [self sk_updateAccessibility];
}

- (double)sk_dragStartValue
{
  return _start_value;
}

/* -------------------------------------------------------------------- */
/* Text. */

/** Blender's `UI_calc_float_precision`: show enough decimals that a small value isn't "0". */
- (NSInteger)sk_displayPrecisionFor:(double)value
{
  NSInteger prec = _precision;
  const double a = fabs(value);
  if (a > 0.0 && a < 1.0) {
    const double threshold = pow(10.0, -(double)prec);
    if (a < threshold) {
      const NSInteger needed = (NSInteger)ceil(-log10(a));
      prec = MIN(k_precision_float_max, MAX(prec, needed));
    }
  }
  return prec;
}

static NSString *strip_zeros(NSString *s)
{
  if ([s rangeOfString:@"."].location == NSNotFound) {
    return s;
  }
  NSUInteger end = s.length;
  while (end > 0 && [s characterAtIndex:end - 1] == '0') {
    end--;
  }
  if (end > 0 && [s characterAtIndex:end - 1] == '.') {
    end--;
  }
  return [s substringToIndex:end];
}

static NSString *without_negative_zero(NSString *s)
{
  if ([s hasPrefix:@"-"]) {
    NSString *rest = [s substringFromIndex:1];
    NSCharacterSet *zeros = [NSCharacterSet characterSetWithCharactersInString:@"0."];
    if ([rest stringByTrimmingCharactersInSet:zeros].length == 0) {
      return rest;
    }
  }
  return s;
}

- (NSString *)sk_suffixed:(NSString *)number
{
  if (_unitSuffix.length == 0) {
    return number;
  }
  /* "90°", "50%" but "1.5 m". */
  const BOOL tight = [_unitSuffix isEqualToString:@"°"] || [_unitSuffix isEqualToString:@"%"] ||
                     [_unitSuffix isEqualToString:@"″"] || [_unitSuffix isEqualToString:@"′"];
  return [NSString stringWithFormat:tight ? @"%@%@" : @"%@ %@", number, _unitSuffix];
}

- (NSString *)displayText
{
  if (self.propertyState & SKPropertyStateIndeterminate) {
    return @"–";
  }
  if (_formatter) {
    return _formatter(_value);
  }
  NSString *number;
  if (_integer) {
    number = [NSString stringWithFormat:@"%.0f", _value];
  }
  else {
    const NSInteger prec = [self sk_displayPrecisionFor:_value];
    number = [NSString stringWithFormat:@"%.*f", (int)prec, _value];
    if (_unitSuffix.length) {
      /* Blender's unit strings drop trailing zeros ("1 m", "1.25 m"). */
      number = strip_zeros(number);
    }
  }
  return [self sk_suffixed:without_negative_zero(number)];
}

- (NSString *)editText
{
  if (_integer) {
    return [NSString stringWithFormat:@"%.0f", _value];
  }
  NSString *s = [NSString stringWithFormat:@"%.*f", (int)k_precision_float_max, _value];
  return without_negative_zero(strip_zeros(s));
}

/* -------------------------------------------------------------------- */
/* Measuring and drawing. */

- (CGFloat)sk_padding
{
  return round(8.0 * [SKTheme scaleForTraits:self.traitCollection]);
}

- (UIFont *)sk_labelFont
{
  return _axisColor ? [SKTheme titleFontForTraits:self.traitCollection] :
                      [SKTheme bodyFontForTraits:self.traitCollection];
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat h = [SKTheme controlHeightForTraits:traits];
  const CGFloat pad = [self sk_padding];
  const CGFloat value_w = ceil([[self displayText] sizeWithAttributes:@{
                                 NSFontAttributeName : [SKTheme numberFontForTraits:traits]
                               }].width);
  const CGFloat label_w = _label.length ? ceil([_label sizeWithAttributes:@{
                                            NSFontAttributeName : [self sk_labelFont]
                                          }].width) +
                                              pad :
                                          0.0;
  return CGSizeMake(MAX(2.0 * pad + label_w + value_w, round(h * 2.5)), h);
}

- (BOOL)sk_hasFiniteSoftRange
{
  const double lo = [self sk_softMinEff];
  const double hi = [self sk_softMaxEff];
  return fabs(lo) < DBL_MAX * 0.5 && fabs(hi) < DBL_MAX * 0.5 && hi > lo;
}

/** Slider fraction 0–1 of `value` within the soft range, following the scale. */
- (double)sk_fractionForValue:(double)value
{
  const double lo = [self sk_softMinEff];
  const double hi = [self sk_softMaxEff];
  if (!(hi > lo)) {
    return 0.0;
  }
  double f;
  switch (_scale) {
    case SKNumberScaleLog: {
      if (lo <= 0.0 || value <= lo) {
        f = (value - lo) / (hi - lo);
        if (lo > 0.0) {
          f = 0.0;
        }
      }
      else {
        f = log(value / lo) / log(hi / lo);
      }
      break;
    }
    case SKNumberScaleCubic: {
      /* Inverse of the slider mapping: t = (cube(lo + f·r) − cube(lo)) / (cube(hi) − cube(lo)). */
      const double cl = lo * lo * lo;
      const double ch = hi * hi * hi;
      const double t = (value - lo) / (hi - lo);
      const double c = cl + t * (ch - cl);
      f = (cbrt(c) - lo) / (hi - lo);
      break;
    }
    case SKNumberScaleLinear:
    default:
      f = (value - lo) / (hi - lo);
      break;
  }
  return clamp_d(f, 0.0, 1.0);
}

- (BOOL)sk_isActive
{
  return self.highlighted || _dragging || _typedEditing;
}

- (void)drawRect:(CGRect)rect
{
  [self sk_ensureLayers];
  [self sk_drawPass:YES];
}

- (void)setNeedsDisplay
{
  [super setNeedsDisplay];
  [_text_view setNeedsDisplay];
  [self setNeedsLayout];
}

/** The slider's fill width, and whether it is the glass (the accent's; a tinted state keeps its
 * own flat colour). */
- (CGFloat)sk_barWidth:(BOOL *)glass
{
  UIColor *tint = _rejected ? SKTheme.statusError : self.stateTint;
  const BOOL slider = _showsSlider && [self sk_hasFiniteSoftRange] &&
                      !(self.propertyState & SKPropertyStateIndeterminate);
  CGFloat w = slider ? round(self.bounds.size.width * [self sk_fractionForValue:_value]) : 0.0;
  /* (A range with no width gives no fraction: no bar, never a frame that is not a number.) */
  if (!isfinite(w) || w < 0.0) {
    w = 0.0;
  }
  w = MIN(w, self.bounds.size.width);
  *glass = slider && tint == nil && w > 0.0;
  return w;
}

- (void)sk_ensureLayers
{
  if (_text_view) {
    return;
  }
  _bar_clip = [[UIView alloc] initWithFrame:self.bounds];
  _bar_clip.userInteractionEnabled = NO;
  _bar_mask = [CAShapeLayer layer];
  _bar_clip.layer.mask = _bar_mask;
  _bar_glass = SKMakeHighlightGlass();
  [_bar_clip addSubview:_bar_glass];
  [self insertSubview:_bar_clip atIndex:0];
  _text_view = [[SKNumberFieldText alloc] initWithFrame:self.bounds];
  _text_view.owner = self;
  [self insertSubview:_text_view aboveSubview:_bar_clip];
  [self setNeedsLayout];
}

- (void)sk_placeBar
{
  if (_text_view == nil) {
    return;
  }
  const CGRect b = self.bounds;
  _text_view.frame = b;
  _bar_clip.frame = b;
  _bar_mask.path = SKFieldPath(b, _sk_corners).CGPath;
  BOOL glass = NO;
  const CGFloat w = [self sk_barWidth:&glass];
  _bar_clip.hidden = !glass;
  _bar_clip.alpha = self.sk_contentAlpha;
  [UIView performWithoutAnimation:^{
    self->_bar_glass.frame = CGRectMake(0.0, 0.0, glass ? w : 0.0, b.size.height);
  }];
}

- (void)sk_drawPass:(BOOL)ground
{
  UITraitCollection *traits = self.traitCollection;
  const CGRect b = self.bounds;
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);

  UIColor *tint = _rejected ? SKTheme.statusError : self.stateTint;
  const BOOL slider = _showsSlider && [self sk_hasFiniteSoftRange] &&
                      !(self.propertyState & SKPropertyStateIndeterminate);
  UIColor *fill = [self sk_isActive] ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  if (tint) {
    /* A tinted slider shows the state color as its fill over a dim version of it. */
    fill = [tint colorWithAlphaComponent:slider ? ([self sk_isActive] ? 0.55 : 0.4) :
                                         ([self sk_isActive] ? 1.0 : 0.85)];
  }
  if (ground) {
    SKDrawFieldBackground(b, _sk_corners, fill);
  }

  /* Text over the field (and over the unfilled part of a slider). */
  UIColor *text_color = SKTheme.labelPrimary;
  UIColor *label_color = SKTheme.labelSecondary;
  if (tint && !slider) {
    text_color = label_color = SKTextColorOnColor(tint);
  }
  else if (tint) {
    label_color = SKTheme.labelPrimary;
  }

  /* NumSlider: the fill from the soft minimum to the value. */
  CGFloat fill_w = 0.0;
  UIColor *fill_text = nil;
  UIColor *fill_label = nil;
  if (slider) {
    fill_w = round(b.size.width * [self sk_fractionForValue:_value]);
    if (fill_w > 0.0) {
      UIColor *bar = tint ?: SKTheme.accentFill;
      if (ground && tint) { /* (The accent's bar is the glass, #sk_placeBar.) */
        CGContextSaveGState(ctx);
        [SKFieldPath(b, _sk_corners) addClip];
        [bar setFill];
        UIRectFill(CGRectMake(0.0, 0.0, fill_w, b.size.height));
        CGContextRestoreGState(ctx);
      }
      /* (On the accent itself: its own content colour, dark on the orange.) */
      fill_text = tint ? SKTextColorOnColor(bar) : SKTheme.accentContent;
      fill_label = [fill_text colorWithAlphaComponent:0.85];
    }
  }

  if (ground) {
    CGContextRestoreGState(ctx);
    return;
  }
  if (_sk_multiSelected) {
    UIBezierPath *ring = SKFieldPath(CGRectInset(b, 0.75, 0.75), _sk_corners);
    ring.lineWidth = 1.5;
    [SKTheme.accent setStroke];
    [ring stroke];
  }

  /* While typing inline the text field draws the text. */
  if (!(_typedEditing && _inline)) {
    const CGFloat pad = [self sk_padding];
    UIFont *number_font = [SKTheme numberFontForTraits:traits];
    UIFont *label_font = [self sk_labelFont];
    /* What the number pad has typed so far, as it's typed. */
    NSString *value = (_typedEditing && _liveText.length) ? _liveText : [self displayText];
    const CGFloat line = ceil(MAX(number_font.lineHeight, label_font.lineHeight));
    const CGFloat y = round((b.size.height - line) * 0.5);
    UIColor *axis_color = (tint == nil) ? _axisColor : nil;

    void (^draw_text)(UIColor *, UIColor *) = ^(UIColor *value_color, UIColor *name_color) {
      NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
      para.lineBreakMode = NSLineBreakByTruncatingTail;
      if (self->_label.length) {
        /* Blender's look: the label inside on the left, the value on the right. The label
         * gives way first when space is short. */
        const CGFloat value_w = MIN(ceil([value sizeWithAttributes:@{
                                      NSFontAttributeName : number_font
                                    }].width),
                                    b.size.width - 2.0 * pad);
        [value drawInRect:CGRectMake(b.size.width - pad - value_w, y, value_w, line)
            withAttributes:@{
              NSFontAttributeName : number_font,
              NSForegroundColorAttributeName : value_color,
              NSParagraphStyleAttributeName : para,
            }];
        const CGFloat label_w = b.size.width - 3.0 * pad - value_w;
        if (label_w > 4.0) {
          [self->_label drawInRect:CGRectMake(pad, y, label_w, line)
                    withAttributes:@{
                      NSFontAttributeName : label_font,
                      NSForegroundColorAttributeName : axis_color ?: name_color,
                      NSParagraphStyleAttributeName : para,
                    }];
        }
      }
      else {
        para.alignment = NSTextAlignmentCenter;
        [value drawInRect:CGRectMake(pad, y, MAX(0.0, b.size.width - 2.0 * pad), line)
            withAttributes:@{
              NSFontAttributeName : number_font,
              NSForegroundColorAttributeName : value_color,
              NSParagraphStyleAttributeName : para,
            }];
      }
    };

    if (fill_text) {
      /* Two passes clipped at the fill's edge, so the text reads on both sides of it. */
      CGContextSaveGState(ctx);
      CGContextClipToRect(ctx, CGRectMake(0.0, 0.0, fill_w, b.size.height));
      draw_text(fill_text, fill_label);
      CGContextRestoreGState(ctx);
      CGContextSaveGState(ctx);
      CGContextClipToRect(ctx, CGRectMake(fill_w, 0.0, b.size.width - fill_w, b.size.height));
      draw_text(text_color, label_color);
      CGContextRestoreGState(ctx);
    }
    else {
      draw_text(text_color, label_color);
    }
  }
  CGContextRestoreGState(ctx);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self sk_placeBar];
  if (_inline) {
    const CGFloat pad = [self sk_padding];
    _inline.frame = CGRectInset(self.bounds, pad, 0.0);
  }
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  if (_inline) {
    _inline.font = [SKTheme numberFontForTraits:self.traitCollection];
  }
  [self sk_updateAccessibility];
}

/* -------------------------------------------------------------------- */
/* Drag math (Blender's `numedit_but_NUM` / `numedit_but_SLI`). */

- (BOOL)sk_isDegrees
{
  return [_unitSuffix isEqualToString:@"°"];
}

/** `numedit_apply_snapf`. */
- (double)sk_snapFloat:(double)tempf softMin:(double)softmin softMax:(double)softmax
                  snap:(SKSnap)snap
{
  if (tempf == softmin || tempf == softmax || snap == SKSnapOff) {
    return tempf;
  }
  double softrange = softmax - softmin;
  /* Snapping by 10s is annoying for location and scale, but fine for rotations in degrees. */
  if (softrange >= 21.0 && ![self sk_isDegrees]) {
    softrange = 20.0;
  }
  switch (_scale) {
    case SKNumberScaleLinear:
    case SKNumberScaleCubic: {
      const double snap_fac = (snap == SKSnapOnSmall) ? 0.1 : 1.0;
      if (softrange < 2.10) {
        tempf = round(tempf * 10.0 / snap_fac) * 0.1 * snap_fac;
      }
      else if (softrange < 21.0) {
        tempf = round(tempf / snap_fac) * snap_fac;
      }
      else {
        tempf = round(tempf * 0.1 / snap_fac) * 10.0 * snap_fac;
      }
      break;
    }
    case SKNumberScaleLog: {
      if (tempf > 0.0) {
        const double snap_fac = pow(10.0,
                                    round(log10(tempf) + k_scale_log_snap_offset) -
                                        ((snap == SKSnapOnSmall) ? 2.0 : 1.0));
        tempf = round(tempf / snap_fac) * snap_fac;
      }
      break;
    }
  }
  return tempf;
}

/** `numedit_apply_snap` (integers; truncating as C's int division). */
static double snap_int(double temp, double softmin, double softmax, SKSnap snap)
{
  if (temp == softmin || temp == softmax) {
    return temp;
  }
  switch (snap) {
    case SKSnapOff:
      break;
    case SKSnapOn:
      temp = 10.0 * trunc(temp / 10.0);
      break;
    case SKSnapOnSmall:
      temp = 100.0 * trunc(temp / 100.0);
      break;
  }
  return temp;
}

- (double)sk_logMin
{
  return MAX(MAX([self sk_softMinEff], k_scale_log_min), pow(10.0, -(double)_precision) * 0.5);
}

/** Cursor-warp number drag. Sets `*hit_limit` when the value was stopped by a soft limit. */
- (double)sk_numValueAtX:(CGFloat)mx snap:(SKSnap)snap hitLimit:(BOOL *)hit_limit
{
  const double softmin = [self sk_softMinEff];
  const double softmax = [self sk_softMaxEff];
  const double softrange = softmax - softmin;
  *hit_limit = NO;

  if (!_integer) {
    const double fac = (_precise ? 0.1 : 1.0) * 0.01 * _step;
    if (fac == 0.0) {
      return _value;
    }
    double tempf = 0.0;
    switch (_scale) {
      case SKNumberScaleLinear:
        tempf = _drag_value + (double)(mx - _drag_start_x) * fac;
        break;
      case SKNumberScaleLog: {
        const double start = MAX(_drag_value, [self sk_logMin]);
        tempf = exp((double)(mx - _drag_start_x) * fac) * start;
        if (tempf <= [self sk_logMin]) {
          tempf = 0.0;
        }
        break;
      }
      case SKNumberScaleCubic:
        tempf = cbrt(_drag_value) + (double)(mx - _drag_start_x) * fac;
        tempf *= tempf * tempf;
        break;
    }
    tempf = [self sk_snapFloat:tempf softMin:softmin softMax:softmax snap:snap];

    /* Fake moving the click start, so dragging back after passing a limit responds at once. */
    switch (_scale) {
      case SKNumberScaleLinear:
        if (tempf < softmin) {
          _drag_start_x -= (CGFloat)((softmin - tempf) / fac);
          tempf = softmin;
          *hit_limit = YES;
        }
        else if (tempf > softmax) {
          _drag_start_x -= (CGFloat)((softmax - tempf) / fac);
          tempf = softmax;
          *hit_limit = YES;
        }
        break;
      case SKNumberScaleLog: {
        const double log_min = [self sk_logMin];
        const double start = MAX(_drag_value, log_min);
        if (tempf < log_min) {
          _drag_start_x = mx - (CGFloat)(log(log_min / start) / fac);
          tempf = softmin;
          *hit_limit = YES;
        }
        else if (tempf > softmax) {
          _drag_start_x = mx - (CGFloat)(log(softmax / start) / fac);
          tempf = softmax;
          *hit_limit = YES;
        }
        break;
      }
      case SKNumberScaleCubic:
        if (tempf < softmin) {
          _drag_start_x = mx - (CGFloat)((cbrt(softmin) - cbrt(_drag_value)) / fac);
          tempf = softmin;
          *hit_limit = YES;
        }
        else if (tempf > softmax) {
          _drag_start_x = mx - (CGFloat)((cbrt(softmax) - cbrt(_drag_value)) / fac);
          tempf = softmax;
          *hit_limit = YES;
        }
        break;
    }
    return tempf;
  }

  /* Integers: 1 pt per unit for big ranges, 2 pt for medium, 16 pt for small ones. */
  double fac;
  if (softrange > 256.0) {
    fac = 1.0;
  }
  else if (softrange > 32.0) {
    fac = 1.0 / 2.0;
  }
  else {
    fac = 1.0 / 16.0;
  }
  double temp = trunc(_drag_value + (double)(mx - _drag_start_x) * fac);
  temp = snap_int(temp, softmin, softmax, snap);
  if (temp < softmin) {
    _drag_start_x -= (CGFloat)((softmin - temp) / fac);
    temp = softmin;
    *hit_limit = YES;
  }
  else if (temp > softmax) {
    _drag_start_x += (CGFloat)((temp - softmax) / fac);
    temp = softmax;
    *hit_limit = YES;
  }
  return temp;
}

/** Slider drag: the value follows the finger across the field's width. */
- (double)sk_sliderValueAtX:(CGFloat)mx snap:(SKSnap)snap hitLimit:(BOOL *)hit_limit
{
  const double softmin = [self sk_softMinEff];
  const double softmax = [self sk_softMaxEff];
  const double softrange = softmax - softmin;
  const CGFloat width = MAX(1.0, self.bounds.size.width);
  double f = (double)(mx - _drag_start_x) / (double)width * (_precise ? 0.1 : 1.0) +
             _drag_f_start;
  *hit_limit = (f <= 0.0 || f >= 1.0);
  f = clamp_d(f, 0.0, 1.0);

  double tempf;
  switch (_scale) {
    case SKNumberScaleLog:
      tempf = (softmin > 0.0) ? pow(softmax / softmin, f) * softmin : softmin + f * softrange;
      break;
    case SKNumberScaleCubic: {
      const double cubicmin = softmin * softmin * softmin;
      const double cubicmax = softmax * softmax * softmax;
      const double c = softmin + f * softrange;
      tempf = c * c * c;
      tempf = (tempf - cubicmin) / (cubicmax - cubicmin) * softrange + softmin;
      break;
    }
    case SKNumberScaleLinear:
    default:
      tempf = softmin + f * softrange;
      break;
  }
  double temp = round(tempf);

  if (snap != SKSnapOff && tempf != softmin && tempf != softmax) {
    if (!_integer) {
      const BOOL fine = (snap == SKSnapOnSmall);
      if (softrange < 2.10) {
        tempf = fine ? round(tempf * 100.0) * 0.01 : round(tempf * 10.0) * 0.1;
      }
      else if (softrange < 21.0) {
        tempf = fine ? round(tempf * 10.0) * 0.1 : round(tempf);
      }
      else {
        tempf = fine ? round(tempf) : round(tempf * 0.1) * 10.0;
      }
    }
    else {
      temp = 10.0 * trunc(temp / 10.0);
    }
  }
  return _integer ? clamp_d(temp, softmin, softmax) : clamp_d(tempf, softmin, softmax);
}

- (BOOL)sk_usesSliderDrag
{
  return _showsSlider && [self sk_hasFiniteSoftRange];
}

- (void)sk_rebaseAtX:(CGFloat)x
{
  _drag_value = _value;
  _drag_start_x = x;
  _drag_f_start = [self sk_fractionForValue:_value];
}

- (void)sk_trace:(NSString *)what
{
  if (_sk_traceHandler) {
    _sk_traceHandler(what);
  }
}

- (void)sk_dragBeginAtX:(CGFloat)x
{
  [self sk_trace:[NSString stringWithFormat:@"drag began: value %g, hard %g..%g, soft %g..%g, "
                                            @"slider %d, enabled %d",
                                            _value, _hardMin, _hardMax, _softMin, _softMax,
                                            (int)[self sk_usesSliderDrag], (int)self.enabled]];
  _dragging = YES;
  _start_value = _value;
  _precise = (SKModifiers.shared.active & SKModifierShift) != 0;
  _at_limit = NO;
  _snap_valid = NO;
  [self sk_rebaseAtX:x];
  [self setNeedsDisplay];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
}

- (BOOL)sk_dragMoveToX:(CGFloat)x modifiers:(SKModifierFlags)mods
{
  if (!_dragging) {
    return NO;
  }
  const BOOL precise = (mods & SKModifierShift) != 0;
  if (precise != _precise) {
    /* Changing precision mid-drag continues from the current value instead of jumping. */
    _precise = precise;
    [self sk_rebaseAtX:x];
  }
  SKSnap snap = SKSnapOff;
  if (mods & SKModifierCtrl) {
    snap = precise ? SKSnapOnSmall : SKSnapOn;
  }
  BOOL hit = NO;
  double v = [self sk_usesSliderDrag] ? [self sk_sliderValueAtX:x snap:snap hitLimit:&hit] :
                                        [self sk_numValueAtX:x snap:snap hitLimit:&hit];
  v = clamp_d(v, _hardMin, _hardMax);
  if (!isfinite(v)) {
    return NO;
  }

  const CGPoint at = CGPointMake(x, CGRectGetMidY(self.bounds));
  if (hit && !_at_limit) {
    [SKHaptics play:SKHapticEventLimit inView:self at:at];
  }
  _at_limit = hit;
  if (v == _value) {
    return NO;
  }
  if (snap != SKSnapOff && !hit) {
    if (_snap_valid && v != _last_snap_value) {
      [SKHaptics play:SKHapticEventAlignment inView:self at:at];
    }
    _last_snap_value = v;
    _snap_valid = YES;
  }
  else {
    _snap_valid = NO;
  }
  [self sk_setValueFromUser:v];
  return YES;
}

- (void)sk_setValueFromUser:(double)value
{
  const double before = _value;
  self.value = value;
  if (_value != before) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (void)sk_dragEndCancelled:(BOOL)cancelled
{
  if (!_dragging) {
    return;
  }
  [self sk_trace:[NSString stringWithFormat:@"drag %s: value %g (began at %g)",
                                            cancelled ? "cancelled" : "ended", _value,
                                            _start_value]];
  _dragging = NO;
  if (cancelled) {
    [self sk_setValueFromUser:_start_value];
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  }
  else {
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
  if (SKModifiers.shared.latched) {
    [SKModifiers.shared consumeLatched];
  }
  [self setNeedsDisplay];
}

- (void)sk_scrub:(SKScrubGestureRecognizer *)gesture
{
  const CGFloat x = [gesture locationInView:self].x;
  switch (gesture.state) {
    case UIGestureRecognizerStateBegan:
      /* Blender ignores the movement inside the drag threshold: start from here. */
      [self sk_dragBeginAtX:x];
      break;
    case UIGestureRecognizerStateChanged:
      [self sk_dragMoveToX:x modifiers:SKModifiersForGesture(gesture)];
      break;
    case UIGestureRecognizerStateEnded:
      [self sk_dragMoveToX:x modifiers:SKModifiersForGesture(gesture)];
      [self sk_dragEndCancelled:NO];
      break;
    case UIGestureRecognizerStateCancelled:
    case UIGestureRecognizerStateFailed:
      [self sk_dragEndCancelled:YES];
      break;
    case UIGestureRecognizerStatePossible:
      break;
  }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture == _scrub) {
    const BOOL ok = self.enabled && !_typedEditing && !_dragging;
    if (!ok) {
      [self sk_trace:[NSString stringWithFormat:@"drag refused: %s",
                                                !self.enabled ? "the field is disabled" :
                                                _typedEditing ? "a typed edit is open" :
                                                                "a drag is already running"]];
    }
    return ok;
  }
  return [super gestureRecognizerShouldBegin:gesture];
}

/* -------------------------------------------------------------------- */
/* Tap to type. */

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (touch == nil || _dragging || _typedEditing) {
    [self sk_trace:[NSString stringWithFormat:@"touch up: no tap (%s)",
                                              touch == nil ? "tracking was cancelled" :
                                              _dragging ? "a drag runs" : "a typed edit is open"]];
    return;
  }
  const CGPoint p = [touch locationInView:self];
  if (CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), p)) {
    [self sk_trace:[NSString stringWithFormat:@"tap: typed edit asked (enabled %d)",
                                              (int)self.enabled]];
    [self beginTypedEdit];
  }
  else {
    [self sk_trace:@"touch up outside the field: no tap"];
  }
}

- (void)beginTypedEdit
{
  if (_typedEditing || !self.enabled) {
    return;
  }
  _typedEditing = YES;
  _typed_start_value = _value;
  [self setNeedsDisplay];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  if (g_pad_presenter) {
    g_pad_presenter(self);
    return;
  }
  [self sk_beginInlineEdit];
}

- (void)sk_beginInlineEdit
{
  _inline = [[SKKitTextField alloc] init];
  _inline.font = [SKTheme numberFontForTraits:self.traitCollection];
  _inline.textColor = SKTheme.labelPrimary;
  _inline.tintColor = SKTheme.accent;
  _inline.text = [self editText];
  _inline.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
  _inline.returnKeyType = UIReturnKeyDone;
  _inline.autocorrectionType = UITextAutocorrectionTypeNo;
  _inline.spellCheckingType = UITextSpellCheckingTypeNo;
  _inline.smartDashesType = UITextSmartDashesTypeNo;
  _inline.clearButtonMode = UITextFieldViewModeNever;
  _inline.accessibilityLabel = self.accessibilityLabel;
  _inline.delegate = self;
  __weak SKNumberField *weak_self = self;
  _inline.escapeHandler = ^{
    [weak_self cancelTypedEdit];
  };
  [self addSubview:_inline];
  [self setNeedsLayout];
  [self layoutIfNeeded];
  [_inline becomeFirstResponder];
  /* Everything selected, so typing replaces the value (Blender selects all on edit). */
  UITextField *field = _inline;
  dispatch_async(dispatch_get_main_queue(), ^{
    field.selectedTextRange = [field textRangeFromPosition:field.beginningOfDocument
                                                toPosition:field.endOfDocument];
  });
}

- (void)beginKeyboardEdit
{
  if (_typedEditing && _inline == nil) {
    [self sk_beginInlineEdit];
  }
}

- (void)setLiveText:(NSString *)liveText
{
  _liveText = [liveText copy];
  [self setNeedsDisplay];
}

- (void)sk_endTyping
{
  [self sk_trace:[NSString stringWithFormat:@"typed edit ended: value %g", _value]];
  _typedEditing = NO;
  _liveText = nil;
  if (_inline) {
    SKKitTextField *field = _inline;
    _inline = nil;
    field.delegate = nil;
    field.escapeHandler = nil;
    [field resignFirstResponder];
    [field removeFromSuperview];
  }
  void (^ended)(void) = _sk_typedEnded;
  _sk_typedEnded = nil;
  _sk_typedGroup = nil;
  [self setNeedsDisplay];
  if (ended) {
    ended();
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

- (BOOL)commitTypedText:(NSString *)text
{
  double v = 0.0;
  const BOOL ok = _parser ? _parser(text ?: @"", &v) :
                            [SKNumberField evaluateExpression:text ?: @""
                                                   unitSuffix:_unitSuffix
                                                        value:&v];
  if (!ok || !isfinite(v)) {
    [self sk_reject];
    return NO;
  }
  if (_integer) {
    v = round(v);
  }
  v = clamp_d(v, _hardMin, _hardMax);
  NSArray<SKNumberField *> *group = _sk_typedGroup;
  if (_typedEditing) {
    [self sk_endTyping];
  }
  self.value = v;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  /* Multi-edit: the typed value goes to every selected field (Blender: "set all"). */
  for (SKNumberField *other in group) {
    if (other == self) {
      continue;
    }
    [other sendActionsForControlEvents:UIControlEventEditingDidBegin];
    other.value = other.isInteger ? round(v) : v;
    [other sendActionsForControlEvents:UIControlEventValueChanged];
    [other sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
  return YES;
}

- (void)cancelTypedEdit
{
  if (!_typedEditing) {
    return;
  }
  [self sk_endTyping];
  if (_value != _typed_start_value) {
    self.value = _typed_start_value;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
}

/* UITextFieldDelegate (inline edit). */

- (BOOL)textFieldShouldReturn:(UITextField *)text_field
{
  [self commitTypedText:text_field.text];
  return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)text_field
{
  /* Focus moved away: apply, as Blender does when clicking elsewhere; bad input cancels. */
  if (_typedEditing && text_field == _inline) {
    if (![self commitTypedText:text_field.text]) {
      [self cancelTypedEdit];
    }
  }
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  if (_sk_accessibilityPrefix.length && _label.length) {
    return [NSString stringWithFormat:@"%@ %@", _sk_accessibilityPrefix, _label];
  }
  return _label ?: _sk_accessibilityPrefix;
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitAdjustable;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  self.accessibilityValue = [self displayText];
}

- (void)sk_accessibilityStep:(double)sign
{
  if (!self.enabled) {
    return;
  }
  /* One step: an integer, or Blender's arrow-click step (0.01 × step). */
  const double step = _integer ? 1.0 : _step * k_precision_float_scale;
  const double before = _value;
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  self.value = clamp_d(_value + sign * step, [self sk_softMinEff], [self sk_softMaxEff]);
  if (_value != before) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (void)accessibilityIncrement
{
  [self sk_accessibilityStep:1.0];
}

- (void)accessibilityDecrement
{
  [self sk_accessibilityStep:-1.0];
}

- (BOOL)accessibilityActivate
{
  [self beginTypedEdit];
  return YES;
}

/* -------------------------------------------------------------------- */
/* Default parser. */

+ (BOOL)evaluateExpression:(NSString *)text
                unitSuffix:(NSString *)unit_suffix
                     value:(double *)out_value
{
  NSMutableString *s = [text mutableCopy];
  if (unit_suffix.length) {
    [s replaceOccurrencesOfString:unit_suffix
                       withString:@""
                          options:0
                            range:NSMakeRange(0, s.length)];
  }
  NSDictionary<NSString *, NSString *> *replace = @{
    @"×" : @"*",
    @"÷" : @"/",
    @"−" : @"-", /* Minus sign. */
    @"–" : @"-", /* En dash. */
    @"=" : @"",
  };
  for (NSString *from in replace) {
    [s replaceOccurrencesOfString:from
                       withString:replace[from]
                          options:0
                            range:NSMakeRange(0, s.length)];
  }
  NSArray<NSString *> *parts = [s componentsSeparatedByCharactersInSet:
                                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSString *clean = [parts componentsJoinedByString:@""];
  /* A decimal comma ("1,5") when there is no point. */
  if ([clean rangeOfString:@"."].location == NSNotFound) {
    clean = [clean stringByReplacingOccurrencesOfString:@"," withString:@"."];
  }
  if (clean.length == 0) {
    return NO;
  }
  const NSUInteger len = clean.length;
  unichar *buf = malloc(sizeof(unichar) * len);
  if (buf == NULL) {
    return NO;
  }
  [clean getCharacters:buf range:NSMakeRange(0, len)];
  SKExpr e = {buf, len, 0, NO};
  const double v = expr_sum(&e);
  const BOOL ok = !e.error && e.pos == e.len && isfinite(v);
  free(buf);
  if (ok && out_value) {
    *out_value = v;
  }
  return ok;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Field stack
 * \{ */

typedef NS_ENUM(NSInteger, SKMultiPhase) {
  SKMultiPhaseNone = 0,
  SKMultiPhaseSelecting = 1,
  SKMultiPhaseDragging = 2,
};

@interface SKFieldStack () <UIGestureRecognizerDelegate>
@end

@implementation SKFieldStack {
  NSArray<SKNumberField *> *_fields;
  NSMutableArray<UIView *> *_separators;
  UILongPressGestureRecognizer *_hold;
  SKMultiPhase _phase;
  NSInteger _primary;
  NSRange _range;
  CGFloat _h_anchor_x;
  NSMutableArray<NSNumber *> *_orig;
}

+ (instancetype)vectorStackWithLabels:(NSArray<NSString *> *)labels
{
  NSMutableArray<SKNumberField *> *fields = [NSMutableArray array];
  for (NSUInteger i = 0; i < labels.count; i++) {
    SKNumberField *field = [[SKNumberField alloc] init];
    field.label = labels[i];
    field.axisColor = [SKTheme axisColor:(NSInteger)MIN(i, (NSUInteger)3)];
    [fields addObject:field];
  }
  return [[self alloc] initWithFields:fields];
}

- (instancetype)initWithFields:(NSArray<SKNumberField *> *)fields
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _fields = [fields copy];
  _separators = [NSMutableArray array];
  _multiEditEnabled = YES;
  _orig = [NSMutableArray array];
  self.backgroundColor = UIColor.clearColor;
  self.accessibilityContainerType = UIAccessibilityContainerTypeSemanticGroup;

  for (NSUInteger i = 0; i < _fields.count; i++) {
    SKNumberField *field = _fields[i];
    [self addSubview:field];
    if (i > 0) {
      UIView *sep = [[UIView alloc] init];
      sep.userInteractionEnabled = NO;
      [self addSubview:sep];
      [_separators addObject:sep];
    }
  }
  _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(sk_hold:)];
  _hold.minimumPressDuration = 0.3;
  _hold.allowableMovement = 10.0;
  _hold.delegate = self;
  [self addGestureRecognizer:_hold];

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_traitsChanged];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithFields:@[]];
}

- (NSArray<SKNumberField *> *)fields
{
  return _fields;
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  self.accessibilityLabel = SKSpoken(title);
  for (SKNumberField *field in _fields) {
    field.sk_accessibilityPrefix = title;
  }
}

- (void)sk_traitsChanged
{
  for (UIView *sep in _separators) {
    sep.backgroundColor = SKTheme.separator;
  }
  const NSUInteger n = _fields.count;
  for (NSUInteger i = 0; i < n; i++) {
    UIRectCorner corners = 0;
    if (i == 0) {
      corners |= UIRectCornerTopLeft | UIRectCornerTopRight;
    }
    if (i + 1 == n) {
      corners |= UIRectCornerBottomLeft | UIRectCornerBottomRight;
    }
    _fields[i].sk_corners = corners;
  }
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

- (CGSize)intrinsicContentSize
{
  CGFloat w = 0.0;
  CGFloat h = 0.0;
  for (SKNumberField *field in _fields) {
    const CGSize s = field.intrinsicContentSize;
    w = MAX(w, s.width);
    h += s.height;
  }
  return CGSizeMake(w, h);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat px = 1.0 / MAX(1.0, self.traitCollection.displayScale);
  const CGFloat inset = round(8.0 * [SKTheme scaleForTraits:self.traitCollection]);
  CGFloat total = 0.0;
  for (SKNumberField *field in _fields) {
    total += field.intrinsicContentSize.height;
  }
  /* Share extra height evenly if the stack was given more than it asked for. */
  const CGFloat extra = (_fields.count && b.size.height > total) ?
                            (b.size.height - total) / (CGFloat)_fields.count :
                            0.0;
  CGFloat y = 0.0;
  for (NSUInteger i = 0; i < _fields.count; i++) {
    SKNumberField *field = _fields[i];
    const CGFloat h = round(field.intrinsicContentSize.height + extra);
    field.frame = CGRectMake(0.0, y, b.size.width, h);
    if (i > 0) {
      _separators[i - 1].frame = CGRectMake(inset, y - px * 0.5, b.size.width - inset, px);
    }
    y += h;
  }
}

- (void)didAddSubview:(UIView *)subview
{
  [super didAddSubview:subview];
  /* Separators above the fields. */
  for (UIView *sep in _separators) {
    [self bringSubviewToFront:sep];
  }
}

/* -------------------------------------------------------------------- */
/* Multi-edit. */

- (NSInteger)sk_indexAtY:(CGFloat)y
{
  NSInteger best = -1;
  for (NSUInteger i = 0; i < _fields.count; i++) {
    const CGRect f = _fields[i].frame;
    best = (NSInteger)i;
    if (y < CGRectGetMaxY(f)) {
      break;
    }
  }
  return best;
}

- (void)sk_setRange:(NSRange)range
{
  _range = range;
  for (NSUInteger i = 0; i < _fields.count; i++) {
    _fields[i].sk_multiSelected = (_phase != SKMultiPhaseNone) && NSLocationInRange(i, range) &&
                                  range.length > 0;
  }
}

- (void)sk_clearSelection
{
  _phase = SKMultiPhaseNone;
  [self sk_setRange:NSMakeRange(0, 0)];
}

- (NSArray<SKNumberField *> *)sk_selectedFields
{
  if (_range.length == 0) {
    return @[];
  }
  return [_fields subarrayWithRange:_range];
}

- (void)sk_applyFollowers
{
  SKNumberField *primary = _fields[(NSUInteger)_primary];
  const double start = primary.sk_dragStartValue;
  const double delta = primary.value - start;
  const BOOL proportional = _proportional && start != 0.0;
  const double ratio = proportional ? primary.value / start : 1.0;
  NSArray<SKNumberField *> *selected = [self sk_selectedFields];
  for (NSUInteger i = 0; i < selected.count; i++) {
    SKNumberField *field = selected[i];
    if (field == primary) {
      continue;
    }
    const double orig = _orig[i].doubleValue;
    double v = proportional ? orig * ratio : orig + delta;
    /* Blender clamps the others to their soft limits (#40154). */
    v = MAX([field sk_softMinEff], MIN([field sk_softMaxEff], v));
    [field sk_setValueFromUser:v];
  }
}

- (void)sk_selectRange:(NSRange)range primary:(NSUInteger)primary
{
  _primary = (NSInteger)primary;
  _phase = SKMultiPhaseSelecting;
  [self sk_setRange:range];
}

- (void)sk_multiDragBeginAtX:(CGFloat)x
{
  _phase = SKMultiPhaseDragging;
  [_orig removeAllObjects];
  for (SKNumberField *field in [self sk_selectedFields]) {
    [_orig addObject:@(field.value)];
  }
  SKNumberField *primary = _fields[(NSUInteger)_primary];
  [primary sk_dragBeginAtX:x];
  for (SKNumberField *field in [self sk_selectedFields]) {
    if (field != primary) {
      [field sendActionsForControlEvents:UIControlEventEditingDidBegin];
    }
  }
}

- (void)sk_multiDragMoveToX:(CGFloat)x modifiers:(SKModifierFlags)mods
{
  if (_phase != SKMultiPhaseDragging) {
    return;
  }
  [_fields[(NSUInteger)_primary] sk_dragMoveToX:x modifiers:mods];
  [self sk_applyFollowers];
}

- (void)sk_multiDragEnd
{
  if (_phase != SKMultiPhaseDragging) {
    return;
  }
  SKNumberField *primary = _fields[(NSUInteger)_primary];
  [primary sk_dragEndCancelled:NO];
  for (SKNumberField *field in [self sk_selectedFields]) {
    if (field != primary) {
      [field sendActionsForControlEvents:UIControlEventEditingDidEnd];
    }
  }
  [self sk_clearSelection];
}

- (void)sk_hold:(UILongPressGestureRecognizer *)gesture
{
  const CGPoint p = [gesture locationInView:self];
  switch (gesture.state) {
    case UIGestureRecognizerStateBegan: {
      _primary = [self sk_indexAtY:p.y];
      if (_primary < 0) {
        return;
      }
      _phase = SKMultiPhaseSelecting;
      _h_anchor_x = p.x;
      [self sk_setRange:NSMakeRange((NSUInteger)_primary, 1)];
      break;
    }
    case UIGestureRecognizerStateChanged: {
      if (_phase == SKMultiPhaseSelecting) {
        const NSInteger i = [self sk_indexAtY:p.y];
        const NSUInteger lo = (NSUInteger)MIN(i, _primary);
        const NSUInteger hi = (NSUInteger)MAX(i, _primary);
        const NSRange range = NSMakeRange(lo, hi - lo + 1);
        if (!NSEqualRanges(range, _range)) {
          if (_range.length == 1 && range.length > 1) {
            /* The hold became a multi-selection: not a context menu. */
            SKDismissContextMenus(_fields[(NSUInteger)_primary]);
            [SKHaptics play:SKHapticEventPickUp inView:self at:p];
          }
          else {
            [SKHaptics play:SKHapticEventSelection inView:self at:p];
          }
          [self sk_setRange:range];
          _h_anchor_x = p.x;
        }
        if (fabs(p.x - _h_anchor_x) >= 10.0) {
          /* Sideways: lock the selection and drag all of them. */
          SKDismissContextMenus(_fields[(NSUInteger)_primary]);
          [self sk_multiDragBeginAtX:[gesture locationInView:_fields[(NSUInteger)_primary]].x];
        }
      }
      if (_phase == SKMultiPhaseDragging) {
        [self sk_multiDragMoveToX:[gesture locationInView:_fields[(NSUInteger)_primary]].x
                        modifiers:SKModifiersForGesture(gesture)];
      }
      break;
    }
    case UIGestureRecognizerStateEnded: {
      if (_phase == SKMultiPhaseDragging) {
        if (_range.length > 1) {
          [SKHaptics play:SKHapticEventDrop inView:self at:p];
        }
        [self sk_multiDragEnd];
      }
      else if (_phase == SKMultiPhaseSelecting && _range.length > 1) {
        /* Selected without dragging: type one value for all of them. */
        SKNumberField *primary = _fields[(NSUInteger)_primary];
        primary.sk_typedGroup = [self sk_selectedFields];
        __weak SKFieldStack *weak_self = self;
        primary.sk_typedEnded = ^{
          [weak_self sk_clearSelection];
        };
        [primary beginTypedEdit];
        if (!primary.isTypedEditing) {
          [self sk_clearSelection];
        }
      }
      else {
        [self sk_clearSelection];
      }
      break;
    }
    case UIGestureRecognizerStateCancelled:
    case UIGestureRecognizerStateFailed: {
      if (_phase == SKMultiPhaseDragging) {
        SKNumberField *primary = _fields[(NSUInteger)_primary];
        [primary sk_dragEndCancelled:YES];
        NSArray<SKNumberField *> *selected = [self sk_selectedFields];
        for (NSUInteger i = 0; i < selected.count; i++) {
          SKNumberField *field = selected[i];
          if (field != primary) {
            [field sk_setValueFromUser:_orig[i].doubleValue];
            [field sendActionsForControlEvents:SKControlEventEditingCancelled];
          }
        }
      }
      [self sk_clearSelection];
      break;
    }
    case UIGestureRecognizerStatePossible:
      break;
  }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture != _hold) {
    return [super gestureRecognizerShouldBegin:gesture];
  }
  if (!_multiEditEnabled || _phase != SKMultiPhaseNone) {
    return NO;
  }
  const NSInteger i = [self sk_indexAtY:[gesture locationInView:self].y];
  if (i < 0) {
    return NO;
  }
  for (SKNumberField *field in _fields) {
    if (field.isTypedEditing || field.isDragging) {
      return NO;
    }
  }
  return _fields[(NSUInteger)i].enabled;
}

/** Runs alongside the fields' own long press (context menu), never alongside their scrub or an
 * enclosing scroll view. */
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return [other.view isDescendantOfView:self] && other.view != self &&
         ![other isKindOfClass:SKScrubGestureRecognizer.class];
}

@end

/** \} */

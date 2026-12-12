/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Drawing: the wheel's hue/saturation disc is one bitmap at full value, made once per size;
 * value shades it with a black layer (HSV is linear in value), so dragging the value strip only
 * changes a layer's opacity. Squares and strips are Core Graphics gradients (HSV at full value
 * and saturation is piecewise linear in hue, so a 7-stop gradient is exact) redrawn only when
 * the component they depend on changes. Cursors are separate layers that move without redraws.
 */

#import "SKColorViews.h"
#import "SKDrawnCommon.h"
#import "SKItems.h"
#import "SKMisc.h"

/* -=S=- (12-09, the user: the wheel and the value bar "scrolls the whole bar ... very erratic"):
 * the wheel's disc, the square and the strips keep a touch that began on them; a panel does not
 * scroll for it (#SKScrollView). */
@interface SKColorWheel () <SKTouchClaiming>
@end
@interface SKColorSquare () <SKTouchClaiming>
@end
@interface SKColorStrip () <SKTouchClaiming>
@end

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/* Shared pieces. */

/** Blender's `mouse_scale_warp_factor`: Shift drags relative at this factor. */
static const CGFloat k_precision_factor = 0.05;
/** Movement before a touch counts as a drag (pick-up haptic). */
static const CGFloat k_drag_slop = 4.0;

typedef struct SKColorDrag {
  CGPoint relative; /* Blender's `relative_drag`: the virtual pointer. */
  CGPoint last;
  CGPoint start;
  BOOL picked_up;
  NSInteger snap_index;
  NSInteger limit_side; /* Strips: -1 at the low end, 1 at the high end, 0 inside. */
  CGFloat orig[4];
} SKColorDrag;

/** Blender's `color_snap_hue`: 0 = off, 12 with Ctrl, 24 with Ctrl+Shift. */
static NSInteger hue_snap_steps(SKModifierFlags mods)
{
  if (!(mods & SKModifierCtrl)) {
    return 0;
  }
  return (mods & SKModifierShift) ? 24 : 12;
}

static CGFloat hue_snap(CGFloat hue, NSInteger steps)
{
  return round(hue * steps) / steps;
}

static UIColor *rgb_color(CGFloat r, CGFloat g, CGFloat b, CGFloat a)
{
  return [UIColor colorWithRed:SKClamp(r, 0.0, 1.0)
                         green:SKClamp(g, 0.0, 1.0)
                          blue:SKClamp(b, 0.0, 1.0)
                         alpha:a];
}

static UIColor *hsv_color(CGFloat h, CGFloat s, CGFloat v, CGFloat a)
{
  CGFloat r, g, b;
  SKHSVToRGB(h, s, v, &r, &g, &b);
  return rgb_color(r, g, b, a);
}

/** 7-stop hue gradient at full saturation and value: exact for Blender's `hsv_to_rgb`. */
static CGGradientRef hue_gradient(void)
{
  static CGGradientRef gradient = NULL;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    CGFloat comps[7 * 4];
    CGFloat locs[7];
    for (int i = 0; i < 7; i++) {
      SKHSVToRGB(i / 6.0, 1.0, 1.0, &comps[i * 4], &comps[i * 4 + 1], &comps[i * 4 + 2]);
      comps[i * 4 + 3] = 1.0;
      locs[i] = i / 6.0;
    }
    gradient = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), comps, locs, 7);
  });
  return gradient;
}

static void draw_linear(CGContextRef ctx,
                        CGRect r,
                        BOOL vertical,
                        const CGFloat from[4],
                        const CGFloat to[4])
{
  const CGFloat comps[8] = {from[0], from[1], from[2], from[3], to[0], to[1], to[2], to[3]};
  CGGradientRef g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), comps, NULL, 2);
  /* "from" is the low end: left, or bottom for vertical (Blender's y goes up). */
  const CGPoint p0 = vertical ? CGPointMake(r.origin.x, CGRectGetMaxY(r)) :
                                CGPointMake(r.origin.x, r.origin.y);
  const CGPoint p1 = vertical ? CGPointMake(r.origin.x, r.origin.y) :
                                CGPointMake(CGRectGetMaxX(r), r.origin.y);
  CGContextDrawLinearGradient(ctx, g, p0, p1, 0);
  CGGradientRelease(g);
}

static void draw_hue(CGContextRef ctx, CGRect r, BOOL vertical)
{
  const CGPoint p0 = vertical ? CGPointMake(r.origin.x, CGRectGetMaxY(r)) : r.origin;
  const CGPoint p1 = vertical ? r.origin : CGPointMake(CGRectGetMaxX(r), r.origin.y);
  CGContextDrawLinearGradient(ctx, hue_gradient(), p0, p1, 0);
}

/** The round cursor of the wheel and squares (Blender's `hsv_cursor`). */
static CAShapeLayer *make_cursor_layer(void)
{
  CAShapeLayer *layer = [CAShapeLayer layer];
  layer.strokeColor = UIColor.whiteColor.CGColor;
  layer.shadowColor = UIColor.blackColor.CGColor;
  layer.shadowOpacity = 0.5f;
  layer.shadowRadius = 1.5;
  layer.shadowOffset = CGSizeMake(0.0, 0.5);
  return layer;
}

static void place_round_cursor(
    CAShapeLayer *layer, CGPoint center, CGFloat radius, CGFloat ring, UIColor *fill, BOOL animate)
{
  [CATransaction begin];
  if (animate && !SKTheme.reduceMotion) {
    [CATransaction setAnimationDuration:0.15];
  }
  else {
    [CATransaction setDisableActions:YES];
  }
  const CGRect bounds = CGRectMake(0.0, 0.0, radius * 2.0, radius * 2.0);
  layer.bounds = bounds;
  layer.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(bounds, ring * 0.5, ring * 0.5)]
                   .CGPath;
  layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:bounds].CGPath;
  layer.lineWidth = ring;
  layer.fillColor = fill.CGColor;
  [CATransaction commit];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  layer.position = center;
  [CATransaction commit];
}

static void send_single_edit(UIControl *control)
{
  [control sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [control sendActionsForControlEvents:UIControlEventValueChanged];
  [control sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

static NSString *percent(CGFloat v)
{
  return [NSString stringWithFormat:@"%.0f%%", v * 100.0];
}

static NSString *degrees(CGFloat hue)
{
  return [NSString stringWithFormat:@"%.0f°", fmod(hue, 1.0) * 360.0];
}

/* -------------------------------------------------------------------- */
/* Color wheel. */

@implementation SKColorWheel {
  CALayer *_content;
  CALayer *_disc;
  CAShapeLayer *_shade;
  CAShapeLayer *_rim;
  CAShapeLayer *_cursor;
  CGFloat _disc_pixels;
  BOOL _disc_cubic;
  BOOL _active;
  SKColorDrag _drag;
  SKDrawnAXElement *_ax_hue;
  SKDrawnAXElement *_ax_sat;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _value = 1.0;
  self.backgroundColor = UIColor.clearColor;
  self.isAccessibilityElement = NO;
  /* Keep its intrinsic size in stacks unless a layout asks for more. */
  [self setContentHuggingPriority:UILayoutPriorityDefaultHigh
                          forAxis:UILayoutConstraintAxisHorizontal];
  [self setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisVertical];

  _content = [CALayer layer];
  [self.layer addSublayer:_content];
  _disc = [CALayer layer];
  _disc.contentsGravity = kCAGravityResize;
  [_content addSublayer:_disc];
  _shade = [CAShapeLayer layer];
  _shade.fillColor = UIColor.blackColor.CGColor;
  [_content addSublayer:_shade];
  _rim = [CAShapeLayer layer];
  _rim.fillColor = nil;
  [_content addSublayer:_rim];
  _cursor = make_cursor_layer();
  [_content addSublayer:_cursor];

  [self setupAccessibility];
  return self;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(180.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(side, side);
}

- (BOOL)sk_claimsTouchesFromScrollView
{
  return YES;
}

/** The disc and its rim's handle (11 pt); the corners of the square around it scroll. */
- (BOOL)sk_claimsTouchAtPoint:(CGPoint)point
{
  const CGPoint c = [self center_point];
  return hypot(point.x - c.x, point.y - c.y) <= [self radius] + 11.0;
}

- (CGRect)discRect
{
  const CGRect b = self.bounds;
  const CGFloat side = MIN(b.size.width, b.size.height);
  return CGRectMake(CGRectGetMidX(b) - side * 0.5, CGRectGetMidY(b) - side * 0.5, side, side);
}

- (CGFloat)radius
{
  return MAX(1.0, [self discRect].size.width * 0.5 - 1.0);
}

- (CGPoint)center_point
{
  const CGRect r = [self discRect];
  return CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
}

/* Blender's `hsvcircle_vals_from_pos` (y flipped: UIKit's y goes down). */
- (void)valsFromPoint:(CGPoint)p hue:(CGFloat *)r_hue dist:(CGFloat *)r_dist
{
  const CGPoint c = [self center_point];
  const CGFloat radius = [self radius];
  const CGFloat dx = p.x - c.x;
  const CGFloat dy = -(p.y - c.y);
  const CGFloat dist_sq = dx * dx + dy * dy;
  *r_dist = (dist_sq < radius * radius) ? sqrt(dist_sq) / radius : 1.0;
  *r_hue = atan2(dx, dy) / (2.0 * M_PI) + 0.5;
}

/* Blender's `hsvcircle_pos_from_vals`. */
- (CGPoint)pointForHue:(CGFloat)hue saturation:(CGFloat)sat
{
  const CGPoint c = [self center_point];
  const CGFloat ang = 2.0 * M_PI * hue + M_PI_2;
  const CGFloat t = _cubicSaturation ? (1.0 - pow(1.0 - sat, 3.0)) : sat;
  const CGFloat rad = SKClamp(t, 0.0, 1.0) * [self radius];
  return CGPointMake(c.x + cos(-ang) * rad, c.y - sin(-ang) * rad);
}

- (UIColor *)color
{
  return hsv_color(_hue, _saturation, _value, 1.0);
}

- (void)setHue:(CGFloat)hue
{
  [self setHue:hue saturation:_saturation value:_value];
}

- (void)setSaturation:(CGFloat)saturation
{
  [self setHue:_hue saturation:saturation value:_value];
}

- (void)setValue:(CGFloat)value
{
  [self setHue:_hue saturation:_saturation value:value];
}

- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value
{
  _hue = SKClamp(hue, 0.0, 1.0);
  _saturation = SKClamp(saturation, 0.0, 1.0);
  _value = MAX(0.0, value);
  [self updateShadeAndCursor:NO];
}

- (void)setCubicSaturation:(BOOL)cubicSaturation
{
  _cubicSaturation = cubicSaturation;
  [self setNeedsLayout];
}

- (void)setLockValue:(BOOL)lockValue
{
  _lockValue = lockValue;
  [self updateShadeAndCursor:NO];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _content.frame = self.bounds;
  const CGRect disc = [self discRect];
  _disc.frame = disc;
  const CGFloat px = MIN(1024.0, ceil(disc.size.width * self.traitCollection.displayScale));
  if (px != _disc_pixels || _disc_cubic != _cubicSaturation) {
    _disc_pixels = px;
    _disc_cubic = _cubicSaturation;
    CGImageRef image = [self newDiscImage:(size_t)px];
    _disc.contents = (__bridge id)image;
    CGImageRelease(image);
  }
  UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(disc, 0.5, 0.5)];
  _shade.path = circle.CGPath;
  _rim.path = circle.CGPath;
  [CATransaction commit];
  [self updateAppearance];
}

/** The disc at full value: hue around, saturation out, antialiased edge. */
- (CGImageRef)newDiscImage:(size_t)n CF_RETURNS_RETAINED
{
  const BOOL cubic = _cubicSaturation;
  return SKCreateImage(n, n, ^(uint8_t *pixels, size_t bpr) {
    const CGFloat half = n * 0.5;
    for (size_t y = 0; y < n; y++) {
      uint8_t *row = pixels + y * bpr;
      for (size_t x = 0; x < n; x++) {
        const CGFloat dx = (x + 0.5) - half;
        const CGFloat dy = (y + 0.5) - half;
        const CGFloat d = sqrt(dx * dx + dy * dy);
        const CGFloat cover = SKClamp(half - d + 0.5, 0.0, 1.0);
        uint8_t *p = row + x * 4;
        if (cover <= 0.0) {
          p[0] = p[1] = p[2] = p[3] = 0;
          continue;
        }
        const CGFloat t = MIN(d / half, 1.0);
        const CGFloat s = cubic ? (1.0 - cbrt(1.0 - t)) : t;
        const CGFloat h = atan2(dx, -dy) / (2.0 * M_PI) + 0.5;
        CGFloat r, g, b;
        SKHSVToRGB(h, s, 1.0, &r, &g, &b);
        p[0] = (uint8_t)lround(r * cover * 255.0);
        p[1] = (uint8_t)lround(g * cover * 255.0);
        p[2] = (uint8_t)lround(b * cover * 255.0);
        p[3] = (uint8_t)lround(cover * 255.0);
      }
    }
  });
}

- (void)updateShadeAndCursor:(BOOL)animate
{
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _shade.opacity = _lockValue ? 0.0f : (float)(1.0 - SKClamp(_value, 0.0, 1.0));
  [CATransaction commit];

  const CGFloat unit = SKDrawnUnit(self.traitCollection);
  const CGFloat radius = (_active ? 18.0 : 11.0) * unit;
  place_round_cursor(_cursor,
                     [self pointForHue:_hue saturation:_saturation],
                     radius,
                     MAX(2.0, 2.5 * unit),
                     hsv_color(_hue, _saturation, MIN(_value, 1.0), 1.0),
                     animate);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  [self updateAppearance];
}

- (void)updateAppearance
{
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _content.opacity = (float)[self sk_contentAlpha];
  UIColor *tint = self.stateTint;
  _rim.strokeColor = (tint ?: (SKTheme.increaseContrast ? UIColor.whiteColor :
                                                          SKTheme.separator))
                         .CGColor;
  _rim.lineWidth = tint ? 2.0 : 1.0;
  [CATransaction commit];
  [self updateShadeAndCursor:NO];
}

/* Tracking: Blender's `numedit_but_HSVCIRCLE`. */

- (void)applyDragTo:(CGPoint)p modifiers:(SKModifierFlags)mods
{
  if (mods & SKModifierShift) {
    _drag.relative.x += (p.x - _drag.last.x) * k_precision_factor;
    _drag.relative.y += (p.y - _drag.last.y) * k_precision_factor;
    const CGPoint c = [self center_point];
    const CGFloat radius = [self radius];
    const CGFloat len = hypot(_drag.relative.x - c.x, _drag.relative.y - c.y);
    if (len > radius) {
      _drag.relative.x = c.x + (_drag.relative.x - c.x) * radius / len;
      _drag.relative.y = c.y + (_drag.relative.y - c.y) * radius / len;
    }
  }
  else {
    _drag.relative = p;
  }
  _drag.last = p;

  CGFloat hue, dist;
  [self valsFromPoint:_drag.relative hue:&hue dist:&dist];
  CGFloat sat = _cubicSaturation ? (1.0 - cbrt(1.0 - dist)) : dist;
  const NSInteger steps = hue_snap_steps(mods);
  if (steps) {
    hue = hue_snap(hue, steps);
    const NSInteger index = lround(hue * steps);
    if (index != _drag.snap_index) {
      _drag.snap_index = index;
      [self sk_playHaptic:SKHapticEventAlignment];
    }
  }
  else {
    _drag.snap_index = NSIntegerMin;
  }
  if (hue >= 1.0) {
    hue -= 1.0;
  }
  sat = SKClamp(sat, 0.0, 1.0);
  if (hue != _hue || sat != _saturation) {
    _hue = hue;
    _saturation = sat;
    [self updateShadeAndCursor:NO];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  _drag = (SKColorDrag){};
  _drag.orig[0] = _hue;
  _drag.orig[1] = _saturation;
  _drag.orig[2] = _value;
  _drag.start = _drag.last = p;
  _drag.snap_index = NSIntegerMin;
  /* Shift at the start: keep editing from the current color, not the touch point. */
  _drag.relative = (mods & SKModifierShift) ? [self pointForHue:_hue saturation:_saturation] : p;
  _active = YES;
  [self updateShadeAndCursor:YES];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self applyDragTo:p modifiers:mods];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_drag.picked_up && hypot(p.x - _drag.start.x, p.y - _drag.start.y) > k_drag_slop) {
    _drag.picked_up = YES;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  [self applyDragTo:p modifiers:[self sk_modifiersForEvent:event]];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  _active = NO;
  [self updateShadeAndCursor:YES];
  if (_drag.picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _active = NO;
  [self setHue:_drag.orig[0] saturation:_drag.orig[1] value:_drag.orig[2]];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  [SKModifiers.shared consumeLatched];
}

/* VoiceOver: Hue and Saturation, each adjustable. */

- (void)setupAccessibility
{
  __weak SKColorWheel *weak = self;
  _ax_hue = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
  _ax_hue.accessibilityLabel = @"Hue";
  _ax_hue.frameProvider = ^CGRect {
    return [weak discRect];
  };
  _ax_hue.valueProvider = ^NSString * {
    return degrees(weak.hue);
  };
  _ax_hue.onIncrement = ^{
    SKColorWheel *w = weak;
    w.hue = fmod(hue_snap(w.hue, 24) + 1.0 / 24.0, 1.0);
    send_single_edit(w);
  };
  _ax_hue.onDecrement = ^{
    SKColorWheel *w = weak;
    w.hue = fmod(hue_snap(w.hue, 24) - 1.0 / 24.0 + 1.0, 1.0);
    send_single_edit(w);
  };

  _ax_sat = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
  _ax_sat.accessibilityLabel = @"Saturation";
  _ax_sat.frameProvider = ^CGRect {
    const CGRect d = [weak discRect];
    return CGRectInset(d, d.size.width * 0.25, d.size.height * 0.25);
  };
  _ax_sat.valueProvider = ^NSString * {
    return percent(weak.saturation);
  };
  _ax_sat.onIncrement = ^{
    SKColorWheel *w = weak;
    w.saturation = MIN(1.0, round(w.saturation * 20.0 + 1.0) / 20.0);
    send_single_edit(w);
  };
  _ax_sat.onDecrement = ^{
    SKColorWheel *w = weak;
    w.saturation = MAX(0.0, round(w.saturation * 20.0 - 1.0) / 20.0);
    send_single_edit(w);
  };
}

- (NSArray *)accessibilityElements
{
  _ax_hue.accessibilityHint = self.tooltip;
  _ax_sat.accessibilityHint = self.tooltip;
  return @[ _ax_hue, _ax_sat ];
}

@end

/* -------------------------------------------------------------------- */
/* Color square. */

@implementation SKColorSquare {
  CAShapeLayer *_cursor;
  CAShapeLayer *_frame_layer;
  BOOL _active;
  SKColorDrag _drag;
  SKDrawnAXElement *_ax_x;
  SKDrawnAXElement *_ax_y;
}

- (BOOL)sk_claimsTouchesFromScrollView
{
  return YES;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _value = 1.0;
  _saturation = 1.0;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = NO;
  _frame_layer = [CAShapeLayer layer];
  _frame_layer.fillColor = nil;
  [self.layer addSublayer:_frame_layer];
  _cursor = make_cursor_layer();
  [self.layer addSublayer:_cursor];
  [self setupAccessibility];
  return self;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(180.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(side, side);
}

- (UIColor *)color
{
  return hsv_color(_hue, _saturation, _value, 1.0);
}

- (void)setKind:(SKColorSquareKind)kind
{
  _kind = kind;
  [self setNeedsDisplay];
  [self updateCursor:NO];
}

- (void)setHue:(CGFloat)hue
{
  [self setHue:hue saturation:_saturation value:_value];
}

- (void)setSaturation:(CGFloat)saturation
{
  [self setHue:_hue saturation:saturation value:_value];
}

- (void)setValue:(CGFloat)value
{
  [self setHue:_hue saturation:_saturation value:value];
}

- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value
{
  hue = SKClamp(hue, 0.0, 1.0);
  saturation = SKClamp(saturation, 0.0, 1.0);
  value = SKClamp(value, 0.0, 1.0);
  /* Redraw the gradient only when the component it shows changes. */
  const BOOL redraw = (_kind == SKColorSquareSV && hue != _hue) ||
                      (_kind == SKColorSquareHS && value != _value) ||
                      (_kind == SKColorSquareHV && saturation != _saturation);
  _hue = hue;
  _saturation = saturation;
  _value = value;
  if (redraw) {
    [self setNeedsDisplay];
  }
  [self updateCursor:NO];
}

- (CGFloat)cornerRadius
{
  return SKTheme.fieldCornerRadius;
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect r = self.bounds;
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:[self cornerRadius]] addClip];
  const CGFloat clear_white[4] = {1, 1, 1, 0};
  const CGFloat clear_black[4] = {0, 0, 0, 0};
  switch (_kind) {
    case SKColorSquareSV: {
      /* White → pure hue across, then black rising from the bottom: v × mix(white, hue, s). */
      const CGFloat white[4] = {1, 1, 1, 1};
      CGFloat pure[4] = {0, 0, 0, 1};
      SKHSVToRGB(_hue, 1.0, 1.0, &pure[0], &pure[1], &pure[2]);
      draw_linear(ctx, r, NO, white, pure);
      const CGFloat black[4] = {0, 0, 0, 1};
      draw_linear(ctx, r, YES, black, clear_black);
      break;
    }
    case SKColorSquareHS: {
      draw_hue(ctx, r, NO);
      const CGFloat white[4] = {1, 1, 1, 1};
      draw_linear(ctx, r, YES, white, clear_white);
      CGContextSetRGBFillColor(ctx, 0, 0, 0, 1.0 - _value);
      CGContextFillRect(ctx, r);
      break;
    }
    case SKColorSquareHV: {
      draw_hue(ctx, r, NO);
      CGContextSetRGBFillColor(ctx, 1, 1, 1, 1.0 - _saturation);
      CGContextFillRect(ctx, r);
      const CGFloat black[4] = {0, 0, 0, 1};
      draw_linear(ctx, r, YES, black, clear_black);
      break;
    }
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _frame_layer.frame = self.bounds;
  _frame_layer.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 0.5, 0.5)
                                                 cornerRadius:[self cornerRadius]]
                          .CGPath;
  [CATransaction commit];
  [self updateCursor:NO];
}

/* Blender's `hsvcube_pos_from_vals`, y up. */
- (CGPoint)unitPosition
{
  switch (_kind) {
    case SKColorSquareSV:
      return CGPointMake(_saturation, _value);
    case SKColorSquareHS:
      return CGPointMake(_hue, _saturation);
    case SKColorSquareHV:
      return CGPointMake(_hue, _value);
  }
  return CGPointZero;
}

- (CGPoint)pointForUnit:(CGPoint)u
{
  const CGRect r = self.bounds;
  return CGPointMake(r.origin.x + u.x * r.size.width, CGRectGetMaxY(r) - u.y * r.size.height);
}

- (void)updateCursor:(BOOL)animate
{
  const CGFloat unit = SKDrawnUnit(self.traitCollection);
  CGPoint p = [self pointForUnit:[self unitPosition]];
  const CGFloat margin = 4.0 * unit;
  const CGRect r = self.bounds;
  p.x = SKClamp(p.x, r.origin.x + margin, CGRectGetMaxX(r) - margin);
  p.y = SKClamp(p.y, r.origin.y + margin, CGRectGetMaxY(r) - margin);
  place_round_cursor(_cursor,
                     p,
                     (_active ? 18.0 : 11.0) * unit,
                     MAX(2.0, 2.5 * unit),
                     self.color,
                     animate);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UIColor *tint = self.stateTint;
  _frame_layer.strokeColor = (tint ?: (SKTheme.increaseContrast ? UIColor.whiteColor :
                                                                 SKTheme.separator))
                                 .CGColor;
  _frame_layer.lineWidth = tint ? 2.0 : 1.0;
  _cursor.opacity = (float)[self sk_contentAlpha];
  [self updateCursor:NO];
}

/* Tracking: Blender's `numedit_but_HSVCUBE`. */

- (void)applyDragTo:(CGPoint)p modifiers:(SKModifierFlags)mods
{
  const CGRect r = self.bounds;
  if (mods & SKModifierShift) {
    _drag.relative.x += (p.x - _drag.last.x) * k_precision_factor;
    _drag.relative.y += (p.y - _drag.last.y) * k_precision_factor;
    _drag.relative.x = SKClamp(_drag.relative.x, r.origin.x, CGRectGetMaxX(r));
    _drag.relative.y = SKClamp(_drag.relative.y, r.origin.y, CGRectGetMaxY(r));
  }
  else {
    _drag.relative = p;
  }
  _drag.last = p;
  const CGFloat x = SKClamp((_drag.relative.x - r.origin.x) / MAX(1.0, r.size.width), 0.0, 1.0);
  const CGFloat y = SKClamp((CGRectGetMaxY(r) - _drag.relative.y) / MAX(1.0, r.size.height),
                            0.0,
                            1.0);
  CGFloat h = _hue, s = _saturation, v = _value;
  switch (_kind) {
    case SKColorSquareSV:
      s = x;
      v = y;
      break;
    case SKColorSquareHS:
      h = x;
      s = y;
      break;
    case SKColorSquareHV:
      h = x;
      v = y;
      break;
  }
  const NSInteger steps = (_kind == SKColorSquareSV) ? 0 : hue_snap_steps(mods);
  if (steps) {
    h = hue_snap(h, steps);
    const NSInteger index = lround(h * steps);
    if (index != _drag.snap_index) {
      _drag.snap_index = index;
      [self sk_playHaptic:SKHapticEventAlignment];
    }
  }
  if (h != _hue || s != _saturation || v != _value) {
    [self setHue:h saturation:s value:v];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  _drag = (SKColorDrag){};
  _drag.orig[0] = _hue;
  _drag.orig[1] = _saturation;
  _drag.orig[2] = _value;
  _drag.start = _drag.last = p;
  _drag.snap_index = NSIntegerMin;
  _drag.relative = (mods & SKModifierShift) ? [self pointForUnit:[self unitPosition]] : p;
  _active = YES;
  [self updateCursor:YES];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self applyDragTo:p modifiers:mods];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_drag.picked_up && hypot(p.x - _drag.start.x, p.y - _drag.start.y) > k_drag_slop) {
    _drag.picked_up = YES;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  [self applyDragTo:p modifiers:[self sk_modifiersForEvent:event]];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  _active = NO;
  [self updateCursor:YES];
  if (_drag.picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _active = NO;
  [self setHue:_drag.orig[0] saturation:_drag.orig[1] value:_drag.orig[2]];
  [self updateCursor:YES];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  [SKModifiers.shared consumeLatched];
}

/* VoiceOver: the two components the square edits. */

typedef NS_ENUM(NSInteger, SKComponent) { SKComponentHue, SKComponentSat, SKComponentVal };

- (SKComponent)componentForAxis:(int)axis
{
  switch (_kind) {
    case SKColorSquareSV:
      return axis == 0 ? SKComponentSat : SKComponentVal;
    case SKColorSquareHS:
      return axis == 0 ? SKComponentHue : SKComponentSat;
    case SKColorSquareHV:
      return axis == 0 ? SKComponentHue : SKComponentVal;
  }
  return SKComponentHue;
}

- (void)stepComponent:(SKComponent)c by:(int)dir
{
  CGFloat h = _hue, s = _saturation, v = _value;
  switch (c) {
    case SKComponentHue:
      h = fmod(hue_snap(h, 24) + dir / 24.0 + 1.0, 1.0);
      break;
    case SKComponentSat:
      s = SKClamp(round(s * 20.0 + dir) / 20.0, 0.0, 1.0);
      break;
    case SKComponentVal:
      v = SKClamp(round(v * 20.0 + dir) / 20.0, 0.0, 1.0);
      break;
  }
  [self setHue:h saturation:s value:v];
  send_single_edit(self);
}

- (SKDrawnAXElement *)elementForAxis:(int)axis
{
  __weak SKColorSquare *weak = self;
  SKDrawnAXElement *e = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
  e.frameProvider = ^CGRect {
    return weak.bounds;
  };
  e.valueProvider = ^NSString * {
    SKColorSquare *s = weak;
    switch ([s componentForAxis:axis]) {
      case SKComponentHue:
        return degrees(s.hue);
      case SKComponentSat:
        return percent(s.saturation);
      case SKComponentVal:
        return percent(s.value);
    }
    return nil;
  };
  e.onIncrement = ^{
    SKColorSquare *s = weak;
    [s stepComponent:[s componentForAxis:axis] by:1];
  };
  e.onDecrement = ^{
    SKColorSquare *s = weak;
    [s stepComponent:[s componentForAxis:axis] by:-1];
  };
  return e;
}

- (void)setupAccessibility
{
  _ax_x = [self elementForAxis:0];
  _ax_y = [self elementForAxis:1];
}

- (NSArray *)accessibilityElements
{
  static NSString *const names[3] = {@"Hue", @"Saturation", @"Value"};
  _ax_x.accessibilityLabel = names[[self componentForAxis:0]];
  _ax_y.accessibilityLabel = names[[self componentForAxis:1]];
  _ax_x.accessibilityHint = self.tooltip;
  _ax_y.accessibilityHint = self.tooltip;
  return @[ _ax_x, _ax_y ];
}

@end

/* -------------------------------------------------------------------- */
/* Color strip. */

@implementation SKColorStrip {
  CAShapeLayer *_thumb;
  CAShapeLayer *_frame_layer;
  BOOL _active;
  SKColorDrag _drag;
}

- (BOOL)sk_claimsTouchesFromScrollView
{
  return YES;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _saturation = 1.0;
  _value = 1.0;
  _colorAlpha = 1.0;
  _valueMax = 1.0;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitAdjustable;
  _frame_layer = [CAShapeLayer layer];
  _frame_layer.fillColor = nil;
  [self.layer addSublayer:_frame_layer];
  _thumb = [CAShapeLayer layer];
  _thumb.strokeColor = UIColor.whiteColor.CGColor;
  _thumb.shadowColor = UIColor.blackColor.CGColor;
  _thumb.shadowOpacity = 0.5f;
  _thumb.shadowRadius = 1.5;
  _thumb.shadowOffset = CGSizeMake(0.0, 0.5);
  [self.layer addSublayer:_thumb];
  [self updateHugging];
  return self;
}

- (CGFloat)thickness
{
  return round(24.0 * SKDrawnUnit(self.traitCollection));
}

- (CGSize)intrinsicContentSize
{
  return _vertical ? CGSizeMake([self thickness], UIViewNoIntrinsicMetric) :
                     CGSizeMake(UIViewNoIntrinsicMetric, [self thickness]);
}

- (void)updateHugging
{
  /* Keep the strip at its thickness across; let it stretch along. */
  const UILayoutConstraintAxis thin = _vertical ? UILayoutConstraintAxisHorizontal :
                                                  UILayoutConstraintAxisVertical;
  const UILayoutConstraintAxis along = _vertical ? UILayoutConstraintAxisVertical :
                                                   UILayoutConstraintAxisHorizontal;
  [self setContentHuggingPriority:UILayoutPriorityDefaultHigh + 10 forAxis:thin];
  [self setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:along];
}

- (void)setVertical:(BOOL)vertical
{
  _vertical = vertical;
  [self updateHugging];
  [self invalidateIntrinsicContentSize];
  [self setNeedsDisplay];
  [self setNeedsLayout];
}

- (void)setKind:(SKColorStripKind)kind
{
  _kind = kind;
  [self setNeedsDisplay];
  [self updateThumb:NO];
}

- (void)setValueMax:(CGFloat)valueMax
{
  _valueMax = MAX(valueMax, 1e-3);
  [self updateThumb:NO];
}

/** Whether the gradient depends on the color (so a color change redraws it). */
- (BOOL)gradientDependsOnColor
{
  switch (_kind) {
    case SKColorStripValue:
      return !_vertical; /* `GRAD_V` shows the hue; the vertical `GRAD_V_ALT` is grey. */
    case SKColorStripLightness:
    case SKColorStripHue:
      return NO;
    case SKColorStripSaturation:
    case SKColorStripAlpha:
      return YES;
  }
  return YES;
}

- (void)setHue:(CGFloat)hue
{
  [self setHue:hue saturation:_saturation value:_value];
}

- (void)setSaturation:(CGFloat)saturation
{
  [self setHue:_hue saturation:saturation value:_value];
}

- (void)setValue:(CGFloat)value
{
  [self setHue:_hue saturation:_saturation value:value];
}

- (void)setHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value
{
  const BOOL changed = (hue != _hue || saturation != _saturation || value != _value);
  _hue = SKClamp(hue, 0.0, 1.0);
  _saturation = SKClamp(saturation, 0.0, 1.0);
  _value = MAX(0.0, value);
  if (changed && [self gradientDependsOnColor]) {
    [self setNeedsDisplay];
  }
  [self updateThumb:NO];
}

- (void)setColorAlpha:(CGFloat)alpha
{
  _colorAlpha = SKClamp(alpha, 0.0, 1.0);
  [self updateThumb:NO];
}

- (CGFloat)stripValue
{
  switch (_kind) {
    case SKColorStripValue:
    case SKColorStripLightness:
      return _value;
    case SKColorStripHue:
      return _hue;
    case SKColorStripSaturation:
      return _saturation;
    case SKColorStripAlpha:
      return _colorAlpha;
  }
  return 0.0;
}

- (void)setStripValue:(CGFloat)v
{
  switch (_kind) {
    case SKColorStripValue:
      [self setHue:_hue saturation:_saturation value:SKClamp(v, 0.0, _valueMax)];
      break;
    case SKColorStripLightness:
      [self setHue:_hue saturation:_saturation value:SKClamp(v, 0.0, 1.0)];
      break;
    case SKColorStripHue:
      [self setHue:v saturation:_saturation value:_value];
      break;
    case SKColorStripSaturation:
      [self setHue:_hue saturation:v value:_value];
      break;
    case SKColorStripAlpha:
      self.colorAlpha = v;
      break;
  }
}

/** Position along the strip, 0–1 (Blender's `hsvcube_pos_from_vals` for strips). */
- (CGFloat)unitPosition
{
  const CGFloat range = (_kind == SKColorStripValue) ? _valueMax : 1.0;
  return SKClamp([self stripValue] / range, 0.0, 1.0);
}

- (CGFloat)cornerRadius
{
  const CGRect r = self.bounds;
  return MIN(SKTheme.fieldCornerRadius, MIN(r.size.width, r.size.height) * 0.5);
}

/** The color the strip shows at position `t` (also the thumb's fill). */
- (UIColor *)colorAt:(CGFloat)t
{
  switch (_kind) {
    case SKColorStripValue:
      if (_vertical) {
        return [UIColor colorWithWhite:t alpha:1.0];
      }
      return hsv_color(_hue, 1.0, t, 1.0);
    case SKColorStripLightness:
      return [UIColor colorWithWhite:t alpha:1.0];
    case SKColorStripHue:
      return hsv_color(t, 1.0, 1.0, 1.0);
    case SKColorStripSaturation:
      return hsv_color(_hue, t, 1.0, 1.0);
    case SKColorStripAlpha: {
      CGFloat r, g, b;
      SKHSVToRGB(_hue, _saturation, MIN(_value, 1.0), &r, &g, &b);
      return rgb_color(r, g, b, t);
    }
  }
  return UIColor.blackColor;
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect r = self.bounds;
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:[self cornerRadius]] addClip];
  switch (_kind) {
    case SKColorStripValue:
    case SKColorStripLightness: {
      CGFloat lo[4] = {0, 0, 0, 1};
      CGFloat hi[4] = {1, 1, 1, 1};
      if (_kind == SKColorStripValue && !_vertical) {
        SKHSVToRGB(_hue, 1.0, 1.0, &hi[0], &hi[1], &hi[2]);
      }
      draw_linear(ctx, r, _vertical, lo, hi);
      break;
    }
    case SKColorStripHue:
      draw_hue(ctx, r, _vertical);
      break;
    case SKColorStripSaturation: {
      const CGFloat lo[4] = {1, 1, 1, 1};
      CGFloat hi[4] = {0, 0, 0, 1};
      SKHSVToRGB(_hue, 1.0, 1.0, &hi[0], &hi[1], &hi[2]);
      draw_linear(ctx, r, _vertical, lo, hi);
      break;
    }
    case SKColorStripAlpha: {
      SKDrawCheckerboard(ctx, r, round(MIN(r.size.width, r.size.height) / 3.0));
      CGFloat hi[4] = {0, 0, 0, 1};
      SKHSVToRGB(_hue, _saturation, MIN(_value, 1.0), &hi[0], &hi[1], &hi[2]);
      const CGFloat lo[4] = {hi[0], hi[1], hi[2], 0.0};
      draw_linear(ctx, r, _vertical, lo, hi);
      break;
    }
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _frame_layer.frame = self.bounds;
  _frame_layer.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 0.5, 0.5)
                                                 cornerRadius:[self cornerRadius]]
                          .CGPath;
  [CATransaction commit];
  [self updateThumb:NO];
}

/** The thumb: Blender's indicator (0.7 × the strip's thickness long), drawn as a capsule. */
- (void)updateThumb:(BOOL)animate
{
  const CGRect r = self.bounds;
  const CGFloat unit = SKDrawnUnit(self.traitCollection);
  const CGFloat thick = _vertical ? r.size.width : r.size.height;
  const CGFloat along = MAX(thick * 0.35 * 2.0, 8.0 * unit) + (_active ? 4.0 * unit : 0.0);
  const CGFloat across = thick + (_active ? 6.0 : 4.0) * unit;
  const CGFloat t = [self unitPosition];
  const CGFloat margin = along * 0.5;
  CGPoint c;
  CGSize size;
  if (_vertical) {
    const CGFloat y = SKClamp(CGRectGetMaxY(r) - t * r.size.height,
                              r.origin.y + margin,
                              CGRectGetMaxY(r) - margin);
    c = CGPointMake(CGRectGetMidX(r), y);
    size = CGSizeMake(across, along);
  }
  else {
    const CGFloat x = SKClamp(r.origin.x + t * r.size.width,
                              r.origin.x + margin,
                              CGRectGetMaxX(r) - margin);
    c = CGPointMake(x, CGRectGetMidY(r));
    size = CGSizeMake(along, across);
  }
  const CGFloat ring = MAX(2.0, 2.5 * unit);
  [CATransaction begin];
  if (animate && !SKTheme.reduceMotion) {
    [CATransaction setAnimationDuration:0.15];
  }
  else {
    [CATransaction setDisableActions:YES];
  }
  const CGRect bounds = {CGPointZero, size};
  const CGFloat radius = MIN(size.width, size.height) * 0.5;
  _thumb.bounds = bounds;
  _thumb.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, ring * 0.5, ring * 0.5)
                                           cornerRadius:radius]
                    .CGPath;
  _thumb.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
  _thumb.lineWidth = ring;
  [CATransaction commit];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _thumb.position = c;
  _thumb.fillColor = [[self colorAt:t] colorWithAlphaComponent:1.0].CGColor;
  [CATransaction commit];
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UIColor *tint = self.stateTint;
  _frame_layer.strokeColor = (tint ?: (SKTheme.increaseContrast ? UIColor.whiteColor :
                                                                 SKTheme.separator))
                                 .CGColor;
  _frame_layer.lineWidth = tint ? 2.0 : 1.0;
  _thumb.opacity = (float)[self sk_contentAlpha];
  [self updateThumb:NO];
}

/* Tracking: Blender's `numedit_but_HSVCUBE` for the strip gradient types. */

- (void)applyDragTo:(CGPoint)p modifiers:(SKModifierFlags)mods
{
  const CGRect r = self.bounds;
  if (mods & SKModifierShift) {
    _drag.relative.x += (p.x - _drag.last.x) * k_precision_factor;
    _drag.relative.y += (p.y - _drag.last.y) * k_precision_factor;
    _drag.relative.x = SKClamp(_drag.relative.x, r.origin.x, CGRectGetMaxX(r));
    _drag.relative.y = SKClamp(_drag.relative.y, r.origin.y, CGRectGetMaxY(r));
  }
  else {
    _drag.relative = p;
  }
  _drag.last = p;
  const CGFloat t_raw = _vertical ?
                            (CGRectGetMaxY(r) - _drag.relative.y) / MAX(1.0, r.size.height) :
                            (_drag.relative.x - r.origin.x) / MAX(1.0, r.size.width);
  CGFloat t = SKClamp(t_raw, 0.0, 1.0);

  /* Limit haptic once per crossing of either end. */
  const NSInteger side = (t_raw <= 0.0) ? -1 : (t_raw >= 1.0 ? 1 : 0);
  if (side != 0 && side != _drag.limit_side && _drag.picked_up) {
    [self sk_playHaptic:SKHapticEventLimit];
  }
  _drag.limit_side = side;

  if (_kind == SKColorStripHue) {
    const NSInteger steps = hue_snap_steps(mods);
    if (steps) {
      t = hue_snap(t, steps);
      const NSInteger index = lround(t * steps);
      if (index != _drag.snap_index) {
        _drag.snap_index = index;
        [self sk_playHaptic:SKHapticEventAlignment];
      }
    }
  }
  const CGFloat v = (_kind == SKColorStripValue) ? t * _valueMax : t;
  if (v != [self stripValue]) {
    self.stripValue = v;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  _drag = (SKColorDrag){};
  _drag.orig[0] = _hue;
  _drag.orig[1] = _saturation;
  _drag.orig[2] = _value;
  _drag.orig[3] = _colorAlpha;
  _drag.start = _drag.last = p;
  _drag.snap_index = NSIntegerMin;
  if (mods & SKModifierShift) {
    const CGRect r = self.bounds;
    const CGFloat t = [self unitPosition];
    _drag.relative = _vertical ? CGPointMake(p.x, CGRectGetMaxY(r) - t * r.size.height) :
                                 CGPointMake(r.origin.x + t * r.size.width, p.y);
  }
  else {
    _drag.relative = p;
  }
  _active = YES;
  [self updateThumb:YES];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self applyDragTo:p modifiers:mods];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_drag.picked_up && hypot(p.x - _drag.start.x, p.y - _drag.start.y) > k_drag_slop) {
    _drag.picked_up = YES;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  [self applyDragTo:p modifiers:[self sk_modifiersForEvent:event]];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  _active = NO;
  [self updateThumb:YES];
  if (_drag.picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _active = NO;
  [self setHue:_drag.orig[0] saturation:_drag.orig[1] value:_drag.orig[2]];
  self.colorAlpha = _drag.orig[3];
  [self updateThumb:YES];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  [SKModifiers.shared consumeLatched];
}

/* VoiceOver: one adjustable element. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  switch (_kind) {
    case SKColorStripValue:
      return @"Value";
    case SKColorStripLightness:
      return @"Lightness";
    case SKColorStripHue:
      return @"Hue";
    case SKColorStripSaturation:
      return @"Saturation";
    case SKColorStripAlpha:
      return @"Alpha";
  }
  return nil;
}

- (NSString *)accessibilityValue
{
  if (_kind == SKColorStripHue) {
    return degrees(_hue);
  }
  if (_kind == SKColorStripValue && _valueMax > 1.0) {
    return [NSString stringWithFormat:@"%.3f", _value];
  }
  return percent([self stripValue]);
}

- (void)accessibilityStep:(int)dir
{
  const CGFloat range = (_kind == SKColorStripValue) ? _valueMax : 1.0;
  const CGFloat steps = (_kind == SKColorStripHue) ? 24.0 : 20.0;
  CGFloat t = round([self unitPosition] * steps + dir) / steps;
  if (_kind == SKColorStripHue) {
    t = fmod(t + 1.0, 1.0);
  }
  self.stripValue = SKClamp(t, 0.0, 1.0) * range;
  send_single_edit(self);
}

- (void)accessibilityIncrement
{
  [self accessibilityStep:1];
}

- (void)accessibilityDecrement
{
  [self accessibilityStep:-1];
}

@end

/* -------------------------------------------------------------------- */
/* Color swatch. */

/** Blender's `SWATCH_KEYED_BORDER`. */
static const CGFloat k_swatch_state_border = 3.0;

@interface SKColorSwatch () <UIDragInteractionDelegate, UIDropInteractionDelegate>
@end

@implementation SKColorSwatch {
  UIDragInteraction *_drag_interaction;
  UIDropInteraction *_drop_interaction;
  BOOL _drop_hover;
  BOOL _moved;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _color = UIColor.whiteColor;
  _allowsDrag = YES;
  _allowsDrop = YES;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitButton;

  _drag_interaction = [[UIDragInteraction alloc] initWithDelegate:self];
  _drag_interaction.enabled = YES;
  [self addInteraction:_drag_interaction];
  _drop_interaction = [[UIDropInteraction alloc] initWithDelegate:self];
  [self addInteraction:_drop_interaction];

  self.contextMenuProvider = ^UIMenu *(SKColorSwatch *swatch) {
    return [UIMenu menuWithTitle:@"" children:[swatch colorMenuElements]];
  };
  return self;
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, [SKTheme controlHeightForTraits:self.traitCollection]);
}

- (void)setColor:(UIColor *)color
{
  _color = [color copy] ?: UIColor.blackColor;
  [self setNeedsDisplay];
}

- (void)setShowsAlpha:(BOOL)showsAlpha
{
  _showsAlpha = showsAlpha;
  [self setNeedsDisplay];
}

- (void)setPaletteActive:(BOOL)paletteActive
{
  _paletteActive = paletteActive;
  [self setNeedsDisplay];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGRect r = self.bounds;
  const CGFloat radius = MIN(SKTheme.fieldCornerRadius, MIN(r.size.width, r.size.height) * 0.5);
  const BOOL mixed = (self.propertyState & SKPropertyStateIndeterminate) != 0;
  UIColor *tint = self.stateTint;
  CGFloat c[4];
  SKColorGetRGBA(_color, c);
  if (mixed) {
    c[0] = c[1] = c[2] = c[3] = 0.5;
  }
  if (!_showsAlpha) {
    c[3] = 1.0;
  }

  /* State border (keyed, animated, driven, overridden, changed, red alert). */
  if (tint) {
    [tint setFill];
    [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:radius] fill];
    r = CGRectInset(r, k_swatch_state_border, k_swatch_state_border);
  }
  const CGFloat inner_radius = tint ? MAX(2.0, radius - k_swatch_state_border) : radius;
  UIBezierPath *shape = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:inner_radius];

  CGContextSaveGState(ctx);
  [shape addClip];
  const CGFloat content_alpha = [self sk_contentAlpha];
  if (c[3] < 1.0) {
    /* As Blender: the left half opaque, the right half with alpha over the checkerboard. */
    const CGRect left = CGRectMake(r.origin.x, r.origin.y, r.size.width * 0.5, r.size.height);
    const CGRect right = CGRectMake(
        CGRectGetMidX(r), r.origin.y, r.size.width - left.size.width, r.size.height);
    SKDrawCheckerboard(ctx, right, MAX(4.0, round(r.size.height / 4.0)));
    CGContextSetRGBFillColor(ctx, c[0], c[1], c[2], content_alpha);
    CGContextFillRect(ctx, left);
    CGContextSetRGBFillColor(ctx, c[0], c[1], c[2], c[3] * content_alpha);
    CGContextFillRect(ctx, right);
  }
  else {
    CGContextSetRGBFillColor(ctx, c[0], c[1], c[2], content_alpha);
    CGContextFillRect(ctx, r);
  }

  /* Palette's active color: Blender's corner triangle in a contrasting grey. */
  if (_paletteActive) {
    CGFloat bw = SKLuma(c[0], c[1], c[2]);
    bw += (bw < 0.5) ? 0.5 : -0.5;
    CGContextSetRGBFillColor(ctx, bw, bw, bw, 1.0);
    const CGFloat w = r.size.width, h = r.size.height;
    CGContextMoveToPoint(ctx, r.origin.x + 0.1 * w, r.origin.y + 0.1 * h);
    CGContextAddLineToPoint(ctx, r.origin.x + 0.1 * w, r.origin.y + 0.5 * h);
    CGContextAddLineToPoint(ctx, r.origin.x + 0.5 * w, r.origin.y + 0.1 * h);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
  }
  if (self.highlighted) {
    CGContextSetRGBFillColor(ctx, 0, 0, 0, 0.18);
    CGContextFillRect(ctx, r);
  }
  CGContextRestoreGState(ctx);

  /* Mixed values: "–". */
  if (mixed) {
    NSDictionary *attrs = @{
      NSFontAttributeName : [SKTheme bodyFontForTraits:self.traitCollection],
      NSForegroundColorAttributeName : UIColor.whiteColor,
    };
    const CGSize s = [@"–" sizeWithAttributes:attrs];
    [@"–" drawAtPoint:CGPointMake(CGRectGetMidX(r) - s.width * 0.5,
                                  CGRectGetMidY(r) - s.height * 0.5)
       withAttributes:attrs];
  }

  /* Hairline, a light one under Increase Contrast; the drop target ring while hovering. */
  if (_drop_hover) {
    [SKTheme.accent setStroke];
    UIBezierPath *ring = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 1, 1)
                                                    cornerRadius:radius];
    ring.lineWidth = 2.0;
    [ring stroke];
  }
  else if (!tint) {
    [(SKTheme.increaseContrast ? [UIColor colorWithWhite:1.0 alpha:0.6] : SKTheme.separator)
        setStroke];
    UIBezierPath *line = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, 0.5, 0.5)
                                                    cornerRadius:inner_radius];
    line.lineWidth = 1.0;
    [line stroke];
  }
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  _drag_interaction.enabled = _allowsDrag && self.enabled;
}

- (void)setAllowsDrag:(BOOL)allowsDrag
{
  _allowsDrag = allowsDrag;
  _drag_interaction.enabled = allowsDrag && self.enabled;
}

/* Tap: `PrimaryActionTriggered` when the finger lifts inside without having moved away. */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  _moved = NO;
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  if (![self pointInside:[touch locationInView:self] withEvent:event]) {
    _moved = YES;
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (touch && !_moved && [self pointInside:[touch locationInView:self] withEvent:event]) {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
}

/* Copy and paste. */

- (void)takeColor:(UIColor *)color
{
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  self.color = color;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (NSArray<UIMenuElement *> *)colorMenuElements
{
  __weak SKColorSwatch *weak = self;
  UIAction *copy = [UIAction actionWithTitle:@"Copy Color"
                                       image:[SKIcons symbol:@"doc.on.doc" size:17.0]
                                  identifier:nil
                                     handler:^(UIAction *action) {
                                       SKColorSwatch *s = weak;
                                       if (s) {
                                         UIPasteboard.generalPasteboard.color = s.color;
                                       }
                                     }];
  UIAction *paste = [UIAction actionWithTitle:@"Paste Color"
                                        image:[SKIcons symbol:@"doc.on.clipboard" size:17.0]
                                   identifier:nil
                                      handler:^(UIAction *action) {
                                        SKColorSwatch *s = weak;
                                        UIColor *c = UIPasteboard.generalPasteboard.color;
                                        if (s && c) {
                                          [s takeColor:c];
                                        }
                                      }];
  if (!UIPasteboard.generalPasteboard.hasColors || !self.enabled) {
    paste.attributes = UIMenuElementAttributesDisabled;
  }
  return @[ copy, paste ];
}

/* Drag out (hold then drag). */

- (NSArray<UIDragItem *> *)dragInteraction:(UIDragInteraction *)interaction
                  itemsForBeginningSession:(id<UIDragSession>)session
{
  if (!_allowsDrag || !self.enabled) {
    return @[];
  }
  UIColor *color = _color;
  if (!_showsAlpha) {
    color = [color colorWithAlphaComponent:1.0];
  }
  UIDragItem *item = [[UIDragItem alloc]
      initWithItemProvider:[[NSItemProvider alloc] initWithObject:color]];
  item.localObject = self;
  return @[ item ];
}

- (UITargetedDragPreview *)dragInteraction:(UIDragInteraction *)interaction
                     previewForLiftingItem:(UIDragItem *)item
                                   session:(id<UIDragSession>)session
{
  UIDragPreviewParameters *params = [[UIDragPreviewParameters alloc] init];
  params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:self.bounds
                                                  cornerRadius:SKTheme.fieldCornerRadius];
  return [[UITargetedDragPreview alloc] initWithView:self parameters:params];
}

- (void)dragInteraction:(UIDragInteraction *)interaction
    willAnimateLiftWithAnimator:(id<UIDragAnimating>)animator
                        session:(id<UIDragSession>)session
{
  [self sk_playHaptic:SKHapticEventPickUp];
}

/* Drop in. */

- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session
{
  return _allowsDrop && self.enabled && [session canLoadObjectsOfClass:UIColor.class];
}

- (BOOL)sessionIsFromSelf:(id<UIDropSession>)session
{
  for (UIDragItem *item in session.items) {
    if (item.localObject == self) {
      return YES;
    }
  }
  return NO;
}

- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction
                   sessionDidUpdate:(id<UIDropSession>)session
{
  if ([self sessionIsFromSelf:session]) {
    return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCancel];
  }
  return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction *)interaction sessionDidEnter:(id<UIDropSession>)session
{
  _drop_hover = ![self sessionIsFromSelf:session];
  [self setNeedsDisplay];
}

- (void)dropInteraction:(UIDropInteraction *)interaction sessionDidExit:(id<UIDropSession>)session
{
  _drop_hover = NO;
  [self setNeedsDisplay];
}

- (void)dropInteraction:(UIDropInteraction *)interaction sessionDidEnd:(id<UIDropSession>)session
{
  _drop_hover = NO;
  [self setNeedsDisplay];
}

- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session
{
  const CGPoint at = [session locationInView:self];
  __weak SKColorSwatch *weak = self;
  [session loadObjectsOfClass:UIColor.class
                   completion:^(NSArray<__kindof id<NSItemProviderReading>> *objects) {
                     SKColorSwatch *s = weak;
                     if (s == nil) {
                       return;
                     }
                     UIColor *c = objects.firstObject;
                     if ([c isKindOfClass:UIColor.class]) {
                       [s takeColor:c];
                       [SKHaptics play:SKHapticEventDrop inView:s at:at];
                     }
                     else {
                       [SKHaptics play:SKHapticEventError inView:s at:at];
                     }
                   }];
}

/* VoiceOver. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Color";
}

- (NSString *)accessibilityValue
{
  if (self.propertyState & SKPropertyStateIndeterminate) {
    return @"Mixed";
  }
  return SKColorAccessibilityValue(_color, _showsAlpha);
}

- (NSArray<UIAccessibilityLocationDescriptor *> *)accessibilityDragSourceDescriptors
{
  if (!_allowsDrag) {
    return nil;
  }
  return @[ [[UIAccessibilityLocationDescriptor alloc] initWithName:@"Drag color" view:self] ];
}

- (NSArray<UIAccessibilityLocationDescriptor *> *)accessibilityDropPointDescriptors
{
  if (!_allowsDrop) {
    return nil;
  }
  return @[ [[UIAccessibilityLocationDescriptor alloc] initWithName:@"Drop color" view:self] ];
}

@end

/* -------------------------------------------------------------------- */
/* Inline color picker. */

static void sk_rgb_to_hsv(CGFloat r, CGFloat g, CGFloat b, CGFloat *h, CGFloat *s, CGFloat *v)
{
  const CGFloat mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b)), d = mx - mn;
  *v = mx;
  *s = mx > 0.0 ? d / mx : 0.0;
  if (d <= 0.0) {
    *h = 0.0;
    return;
  }
  CGFloat hh = mx == r ? (g - b) / d : (mx == g ? 2.0 + (b - r) / d : 4.0 + (r - g) / d);
  hh /= 6.0;
  *h = hh < 0.0 ? hh + 1.0 : hh;
}

static void sk_hsv_to_rgb(CGFloat h, CGFloat s, CGFloat v, CGFloat *r, CGFloat *g, CGFloat *b)
{
  const CGFloat hh = fmod(MAX(h, 0.0), 1.0) * 6.0;
  const int i = (int)floor(hh);
  const CGFloat f = hh - i, p = v * (1.0 - s), q = v * (1.0 - s * f), t = v * (1.0 - s * (1.0 - f));
  switch (i % 6) {
    case 0: *r = v; *g = t; *b = p; break;
    case 1: *r = q; *g = v; *b = p; break;
    case 2: *r = p; *g = v; *b = t; break;
    case 3: *r = p; *g = q; *b = v; break;
    case 4: *r = t; *g = p; *b = v; break;
    default: *r = v; *g = p; *b = q; break;
  }
}

/** What Blender's `lock_luminosity` keeps: the color's length as a vector (`len_v3` in
 * `template_color_picker`, `normalize_v3_length` in the wheel's handler). */
static CGFloat sk_luminance(CGFloat r, CGFloat g, CGFloat b)
{
  return sqrt(r * r + g * g + b * b);
}

/** The inline wheel's largest side. */
static const CGFloat k_wheel_cap = 220.0;

@implementation SKInlineColorPicker {
  SKColorWheel *_wheel;
  SKColorStrip *_strip;
  CGFloat _h, _s, _v;
  CGFloat _r, _g, _b;
  CGFloat _edit_luminance;
  NSInteger _edits;
  CGFloat _sk_laid_width;
}

- (instancetype)initWithSwatch:(SKColorSwatch *)swatch
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _swatch = swatch;
  _valueMax = 1.0;
  _wheel = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  _wheel.accessibilityLabel = NSLocalizedString(@"Hue and saturation", nil);
  _strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  _strip.kind = SKColorStripValue;
  _strip.vertical = YES;
  _strip.accessibilityLabel = NSLocalizedString(@"Value", nil);
  for (SKControl *c in @[ _wheel, _strip ]) {
    __weak SKInlineColorPicker *weak_self = self;
    __weak SKControl *weak_c = c;
    [c addAction:[UIAction actionWithHandler:^(UIAction *action) {
         [weak_self sk_begin];
       }]
        forControlEvents:UIControlEventEditingDidBegin];
    [c addAction:[UIAction actionWithHandler:^(UIAction *action) {
         [weak_self sk_changed:weak_c];
       }]
        forControlEvents:UIControlEventValueChanged];
    [c addAction:[UIAction actionWithHandler:^(UIAction *action) {
         [weak_self sk_end];
       }]
        forControlEvents:UIControlEventEditingDidEnd | SKControlEventEditingCancelled];
  }
  /* -=S=- (12-09) A spacer takes the room past the wheel's 220 pt, so its cap always holds
   * (without it a wider panel stretched the wheel past the cap, beyond the height the picker
   * asked for, and the wheel rode up over the row above). */
  UIView *rest = [[UIView alloc] init];
  [rest setContentHuggingPriority:UILayoutPriorityDefaultLow
                          forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView *disc = [[UIStackView alloc] initWithArrangedSubviews:@[ _wheel, _strip, rest ]];
  disc.axis = UILayoutConstraintAxisHorizontal;
  disc.spacing = 12.0;
  [disc setCustomSpacing:0.0 afterView:_strip]; /* (The spacer adds no gap of its own.) */
  disc.alignment = UIStackViewAlignmentFill;
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[ disc, swatch ]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 8.0;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:stack];
  NSLayoutConstraint *square = [_wheel.heightAnchor constraintEqualToAnchor:_wheel.widthAnchor];
  NSLayoutConstraint *cap = [_wheel.widthAnchor constraintLessThanOrEqualToConstant:k_wheel_cap];
  /* (As large as the cap allows; less where the panel is narrower.) */
  NSLayoutConstraint *want = [_wheel.widthAnchor constraintEqualToConstant:k_wheel_cap];
  want.priority = UILayoutPriorityDefaultHigh - 1;
  [NSLayoutConstraint activateConstraints:@[
    [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
    [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    square,
    cap,
    want,
    [_strip.widthAnchor constraintEqualToConstant:28.0],
    [swatch.heightAnchor constraintGreaterThanOrEqualToConstant:44.0],
  ]];
  /* -=S=- (12-08): its height comes from its width (#intrinsicContentSize), so a row that sizes
   * itself by what it holds is as tall as the wheel; given less, the wheel spread over the rows
   * around it (the user's picture: Grease Pencil's Color in the Tool tab). */
  [self setContentCompressionResistancePriority:UILayoutPriorityRequired
                                        forAxis:UILayoutConstraintAxisVertical];
  [self setContentHuggingPriority:UILayoutPriorityDefaultHigh
                          forAxis:UILayoutConstraintAxisVertical];
  return self;
}

/** The wheel as wide as the room beside the value strip allows (220 pt at most), and the
 * colour's row (44 pt) under it. */
- (CGSize)intrinsicContentSize
{
  const CGFloat width = self.bounds.size.width > 1.0 ? self.bounds.size.width : 268.0;
  const CGFloat wheel = MIN(k_wheel_cap, MAX(60.0, width - 28.0 - 12.0));
  return CGSizeMake(UIViewNoIntrinsicMetric, wheel + 8.0 + 44.0);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  if (fabs(self.bounds.size.width - _sk_laid_width) > 0.5) {
    _sk_laid_width = self.bounds.size.width;
    [self invalidateIntrinsicContentSize];
  }
}

- (void)setEnabled:(BOOL)enabled
{
  [super setEnabled:enabled];
  _wheel.enabled = enabled;
  _strip.enabled = enabled;
  _swatch.enabled = enabled;
}

- (BOOL)isEditingColor
{
  return _edits > 0;
}

- (void)setValueMax:(CGFloat)valueMax
{
  _valueMax = MAX(valueMax, 1.0);
  _strip.valueMax = _valueMax;
}

- (void)setCubicSaturation:(BOOL)cubicSaturation
{
  _cubicSaturation = cubicSaturation;
  _wheel.cubicSaturation = cubicSaturation;
}

- (void)sk_sync
{
  [_wheel setHue:_h saturation:_s value:MIN(_v, 1.0)];
  [_strip setHue:_h saturation:_s value:_v];
}

- (void)setRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
{
  if (_edits > 0 || (r == _r && g == _g && b == _b)) {
    return;
  }
  _r = r;
  _g = g;
  _b = b;
  CGFloat h, s, v;
  sk_rgb_to_hsv(r, g, b, &h, &s, &v);
  /* Grey or black has no hue (or saturation): keep the last, as Blender does. */
  if (v > 0.0 && s > 0.0) {
    _h = h;
  }
  if (v > 0.0) {
    _s = s;
  }
  _v = v;
  [self sk_sync];
}

- (void)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b
{
  *r = _r;
  *g = _g;
  *b = _b;
}

- (void)sk_begin
{
  if (_edits++ == 0) {
    _edit_luminance = sk_luminance(_r, _g, _b);
    [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  }
}

- (void)sk_changed:(SKControl *)source
{
  if (source == _wheel) {
    _h = _wheel.hue;
    _s = _wheel.saturation;
  }
  else {
    _v = _strip.value;
  }
  CGFloat r, g, b;
  sk_hsv_to_rgb(_h, _s, _v, &r, &g, &b);
  if (_lockLuminosity && source == _wheel) {
    const CGFloat l = sk_luminance(r, g, b);
    if (l > 1e-6 && _edit_luminance > 0.0) {
      const CGFloat k = _edit_luminance / l;
      r *= k;
      g *= k;
      b *= k;
      CGFloat h2, s2;
      sk_rgb_to_hsv(r, g, b, &h2, &s2, &_v);
    }
  }
  _r = r;
  _g = g;
  _b = b;
  [self sk_sync];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)simulateEditHue:(CGFloat)hue saturation:(CGFloat)saturation value:(CGFloat)value
{
  [self sk_begin];
  [_wheel setHue:hue saturation:saturation value:MIN(_v, 1.0)];
  [self sk_changed:_wheel];
  if (value >= 0.0) {
    [_strip setHue:_h saturation:_s value:value];
    [self sk_changed:_strip];
  }
  [self sk_end];
}

- (void)sk_end
{
  if (_edits > 0 && --_edits == 0) {
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
}

@end

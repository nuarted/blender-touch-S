/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKPuckControls.h"

#import "SKGlass.h"
#import "SKHaptics.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** The shoulder buttons' row (HIG: 44 pt at least) and the gap to the stick. */
static const CGFloat k_button_height = 48.0;
static const CGFloat k_row_gap = 10.0;
/** The thumb's diameter, a share of the stick's. */
static const CGFloat k_thumb_share = 0.42;

/** (12-07) The lit look, the tool in use's (`sharit_touch_layout.mm` #SHToolGlow): the accent
 * filled, a 1 pt accent edge, the accent's glow (0.8 at 6 pt). Hidden until lit. */
static CALayer *lit_layer()
{
  CALayer *l = [CALayer layer];
  l.backgroundColor = SKTheme.accent.CGColor;
  l.borderColor = SKTheme.accent.CGColor;
  l.borderWidth = 1.0;
  l.shadowColor = SKTheme.accent.CGColor;
  l.shadowOpacity = 0.8f;
  l.shadowRadius = 6.0;
  l.shadowOffset = CGSizeZero;
  l.hidden = YES;
  return l;
}

/** Shows or hides a lit layer at once (no implicit fade: at most a frame behind the controller). */
static void set_lit(CALayer *l, const BOOL lit)
{
  if (l.hidden == !lit) {
    return;
  }
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  l.hidden = !lit;
  [CATransaction commit];
}

/* -------------------------------------------------------------------- */
/** \name The stick
 * \{ */

@interface SKPuckStick : UIView
@property(nonatomic, copy) void (^moved)(void);
@property(nonatomic, readonly) CGPoint value;
@property(nonatomic, readonly) BOOL touched;
@property(nonatomic, readonly) BOOL lit;
- (void)releaseStick;
/** (12-07) The controller's stick shown (while no finger is on this one) and lit. */
- (void)mirror:(CGPoint)value lit:(BOOL)lit;
- (CGRect)thumbFrame;
@end

@implementation SKPuckStick {
  SKGlassView *_ring;
  SKGlassView *_thumb;
  __weak UITouch *_touch;
  BOOL _at_rim;
  /* (12-07) Where the thumb shows (the finger's value, or the controller's), and its lit look. */
  CGPoint _shown;
  BOOL _mirror_lit;
  CALayer *_lit;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _ring = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCircle];
  _ring.userInteractionEnabled = NO;
  [self addSubview:_ring];
  _thumb = [[SKGlassView alloc] initWithStyle:SKGlassStyleOverlay shape:SKGlassShapeCircle];
  _thumb.userInteractionEnabled = NO;
  _thumb.tint = [UIColor colorWithWhite:1.0 alpha:0.18];
  [self addSubview:_thumb];
  _lit = lit_layer();
  [_thumb.layer addSublayer:_lit];
  self.multipleTouchEnabled = NO;
  self.isAccessibilityElement = YES;
  self.accessibilityLabel = NSLocalizedString(@"Left stick", nil);
  self.accessibilityHint = NSLocalizedString(@"Drag to orbit the view, as a controller's stick",
                                             nil);
  self.accessibilityTraits = UIAccessibilityTraitAllowsDirectInteraction;
  return self;
}

- (CGPoint)sk_middle
{
  return CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

/** How far the thumb's middle travels from the stick's middle. */
- (CGFloat)sk_travel
{
  const CGFloat r = MIN(self.bounds.size.width, self.bounds.size.height) * 0.5;
  return r * (1.0 - k_thumb_share);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat d = MIN(self.bounds.size.width, self.bounds.size.height);
  const CGPoint c = [self sk_middle];
  _ring.frame = CGRectMake(c.x - d * 0.5, c.y - d * 0.5, d, d);
  const CGFloat t = d * k_thumb_share;
  _thumb.bounds = CGRectMake(0, 0, t, t);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _lit.frame = _thumb.bounds;
  _lit.cornerRadius = t * 0.5;
  _lit.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_thumb.bounds].CGPath;
  [CATransaction commit];
  [self sk_placeThumb];
}

- (void)sk_placeThumb
{
  const CGPoint c = [self sk_middle];
  const CGFloat travel = [self sk_travel];
  /* (The value's y is up; the screen's is down.) */
  _thumb.center = CGPointMake(c.x + _shown.x * travel, c.y - _shown.y * travel);
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGPoint c = [self sk_middle];
  const CGFloat r = MIN(self.bounds.size.width, self.bounds.size.height) * 0.5;
  return hypot(point.x - c.x, point.y - c.y) <= MAX(r, SKTheme.minimumHitSize * 0.5);
}

- (void)sk_follow:(CGPoint)p
{
  const CGPoint c = [self sk_middle];
  const CGFloat travel = MAX([self sk_travel], 1.0);
  CGFloat x = (p.x - c.x) / travel;
  CGFloat y = (c.y - p.y) / travel;
  const CGFloat len = hypot(x, y);
  const BOOL rim = len >= 1.0;
  if (rim) {
    x /= len;
    y /= len;
  }
  if (rim && !_at_rim) {
    [SKHaptics play:SKHapticEventLimit inView:self at:p];
  }
  _at_rim = rim;
  _value = CGPointMake(x, y);
  _shown = _value;
  [self sk_placeThumb];
  [self sk_updateLit];
  if (self.moved) {
    self.moved();
  }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch) {
    return;
  }
  UITouch *touch = touches.anyObject;
  _touch = touch;
  _touched = YES;
  _at_rim = NO;
  const CGPoint p = [touch locationInView:self];
  [SKHaptics play:SKHapticEventPickUp inView:self at:p];
  [self sk_follow:p];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch && [touches containsObject:_touch]) {
    [self sk_follow:[_touch locationInView:self]];
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch && [touches containsObject:_touch]) {
    [self releaseStick];
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self touchesEnded:touches withEvent:event];
}

/** Lift: the thumb springs back to the middle, the value at once. */
- (void)releaseStick
{
  const BOOL was = _touched || _value.x != 0.0 || _value.y != 0.0;
  _touch = nil;
  _touched = NO;
  _at_rim = NO;
  _value = CGPointZero;
  _shown = CGPointZero;
  [self sk_updateLit];
  [UIView animateWithDuration:0.25
                        delay:0.0
       usingSpringWithDamping:0.6
        initialSpringVelocity:0.0
                      options:UIViewAnimationOptionBeginFromCurrentState |
                              UIViewAnimationOptionAllowUserInteraction
                   animations:^{
                     [self sk_placeThumb];
                   }
                   completion:nil];
  if (was && self.moved) {
    self.moved();
  }
}

- (BOOL)lit
{
  return _touched || _mirror_lit;
}

- (void)sk_updateLit
{
  set_lit(_lit, self.lit);
}

- (void)mirror:(CGPoint)value lit:(BOOL)lit
{
  _mirror_lit = lit;
  if (!_touched && !CGPointEqualToPoint(value, _shown)) {
    _shown = value;
    [UIView performWithoutAnimation:^{
      [self.layer removeAllAnimations];
      [self->_thumb.layer removeAllAnimations];
      [self sk_placeThumb];
    }];
  }
  [self sk_updateLit];
}

- (CGRect)thumbFrame
{
  return _thumb.frame;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name A shoulder button
 * \{ */

@interface SKPuckShoulder : UIView
@property(nonatomic, copy) void (^changed)(void);
@property(nonatomic, readonly, getter=isHeld) BOOL held;
/** (12-07) Held on the controller: lit, as held by a finger (the shown look only). */
@property(nonatomic) BOOL mirrorHeld;
@property(nonatomic, readonly) BOOL lit;
- (instancetype)initWithName:(NSString *)name;
- (void)releaseButton;
@end

@implementation SKPuckShoulder {
  SKGlassView *_glass;
  UILabel *_label;
  NSMutableSet<UITouch *> *_touches;
  BOOL _voiceover_held;
  CALayer *_fill;
}

- (instancetype)initWithName:(NSString *)name
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _touches = [NSMutableSet set];
  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];
  _fill = lit_layer();
  [self.layer addSublayer:_fill];
  _label = [[UILabel alloc] init];
  _label.text = name;
  _label.textAlignment = NSTextAlignmentCenter;
  _label.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
  _label.adjustsFontForContentSizeCategory = NO;
  [self addSubview:_label];
  self.multipleTouchEnabled = NO;
  self.isAccessibilityElement = YES;
  self.accessibilityLabel = name;
  self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton;
  [self sk_update];
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _glass.frame = self.bounds;
  _label.frame = self.bounds;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _fill.frame = self.bounds;
  _fill.cornerRadius = self.bounds.size.height * 0.5;
  _fill.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds
                                                cornerRadius:self.bounds.size.height * 0.5]
                         .CGPath;
  [CATransaction commit];
  [self bringSubviewToFront:_label];
}

- (BOOL)lit
{
  return _held || _mirrorHeld;
}

- (void)sk_update
{
  const BOOL lit = self.lit;
  set_lit(_fill, lit);
  _label.textColor = lit ? UIColor.whiteColor : SKTheme.labelPrimary;
  self.accessibilityValue = _held ? NSLocalizedString(@"Held", nil) : nil;
}

- (void)setMirrorHeld:(BOOL)mirrorHeld
{
  if (_mirrorHeld == mirrorHeld) {
    return;
  }
  _mirrorHeld = mirrorHeld;
  [self sk_update];
}

- (void)sk_setHeld:(BOOL)held at:(CGPoint)p
{
  if (_held == held) {
    return;
  }
  _held = held;
  [SKHaptics play:held ? SKHapticEventPickUp : SKHapticEventDrop inView:self at:p];
  [self sk_update];
  if (self.changed) {
    self.changed();
  }
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGFloat grow = MAX(0.0, (SKTheme.minimumHitSize - self.bounds.size.height) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, -grow, -grow), point);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [_touches unionSet:touches];
  [self sk_setHeld:YES at:[touches.anyObject locationInView:self]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *t in touches) {
    [_touches removeObject:t];
  }
  if (_touches.count == 0 && !_voiceover_held) {
    [self sk_setHeld:NO at:[touches.anyObject locationInView:self]];
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self touchesEnded:touches withEvent:event];
}

- (BOOL)accessibilityActivate
{
  _voiceover_held = !_voiceover_held;
  [self sk_setHeld:_voiceover_held || _touches.count > 0 at:[self sk_middle]];
  return YES;
}

- (CGPoint)sk_middle
{
  return CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

- (void)releaseButton
{
  [_touches removeAllObjects];
  _voiceover_held = NO;
  [self sk_setHeld:NO at:[self sk_middle]];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The controls
 * \{ */

@implementation SKPuckControls {
  SKPuckStick *_stick;
  SKPuckShoulder *_l1;
  SKPuckShoulder *_l2;
  BOOL _sent_on;
}

+ (CGFloat)heightForWidth:(CGFloat)width
{
  return k_button_height + k_row_gap + width;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.multipleTouchEnabled = YES;
  _stick = [[SKPuckStick alloc] initWithFrame:CGRectZero];
  /* L2 on the left, L1 on the right (the user). */
  _l2 = [[SKPuckShoulder alloc] initWithName:@"L2"];
  _l1 = [[SKPuckShoulder alloc] initWithName:@"L1"];
  __weak SKPuckControls *weak = self;
  void (^send)(void) = ^{
    [weak sk_send];
  };
  _stick.moved = send;
  _l1.changed = send;
  _l2.changed = send;
  for (UIView *v in @[ _stick, _l2, _l1 ]) {
    [self addSubview:v];
  }
  self.accessibilityElements = @[ _l2, _l1, _stick ];
  return self;
}

- (CGSize)sizeThatFits:(CGSize)size
{
  return CGSizeMake(size.width, [SKPuckControls heightForWidth:size.width]);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat w = self.bounds.size.width;
  const CGFloat bw = MAX(SKTheme.minimumHitSize, (w - k_row_gap) * 0.5);
  _l2.frame = CGRectMake(w * 0.5 - k_row_gap * 0.5 - bw, 0.0, bw, k_button_height);
  _l1.frame = CGRectMake(w * 0.5 + k_row_gap * 0.5, 0.0, bw, k_button_height);
  _stick.frame = CGRectMake(0.0, k_button_height + k_row_gap, w, w);
}

/* Touches between the buttons and the stick (the gaps) go through to what is under. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  for (UIView *v in @[ _stick, _l1, _l2 ]) {
    if ([v pointInside:[self convertPoint:point toView:v] withEvent:event]) {
      return YES;
    }
  }
  return NO;
}

- (CGPoint)stick
{
  return _stick.value;
}

- (BOOL)l1
{
  return _l1.held;
}

- (BOOL)l2
{
  return _l2.held;
}

- (void)sk_send
{
  const BOOL on = _stick.touched || _l1.held || _l2.held;
  if (!on && !_sent_on) {
    return;
  }
  _sent_on = on;
  if (self.changed) {
    self.changed(on, _stick.value, _l1.held, _l2.held);
  }
}

- (void)mirrorStick:(CGPoint)stick l1:(BOOL)l1 l2:(BOOL)l2 click:(BOOL)click
{
  [_stick mirror:stick lit:click || hypot(stick.x, stick.y) > 0.1];
  _l1.mirrorHeld = l1;
  _l2.mirrorHeld = l2;
}

- (NSArray<NSString *> *)litNamesForCheck
{
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  if (_l2.lit) {
    [out addObject:@"L2"];
  }
  if (_l1.lit) {
    [out addObject:@"L1"];
  }
  if (_stick.lit) {
    [out addObject:@"stick"];
  }
  return out;
}

- (void)releaseAll
{
  [_stick releaseStick];
  [_l1 releaseButton];
  [_l2 releaseButton];
  [self sk_send];
}

- (NSDictionary<NSString *, NSValue *> *)framesInWindowForCheck
{
  [self layoutIfNeeded];
  NSMutableDictionary *out = [NSMutableDictionary dictionary];
  out[@"stick"] = [NSValue valueWithCGRect:[_stick convertRect:_stick.bounds toView:nil]];
  out[@"l1"] = [NSValue valueWithCGRect:[_l1 convertRect:_l1.bounds toView:nil]];
  out[@"l2"] = [NSValue valueWithCGRect:[_l2 convertRect:_l2.bounds toView:nil]];
  out[@"thumb"] = [NSValue valueWithCGRect:[_stick convertRect:[_stick thumbFrame] toView:nil]];
  const CGFloat d = _stick.bounds.size.width;
  out[@"travel"] = [NSValue valueWithCGPoint:CGPointMake(d * 0.5 * (1.0 - k_thumb_share), 0.0)];
  return out;
}

@end

/** \} */

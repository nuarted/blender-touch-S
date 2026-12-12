/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKPuckControls.h"

#import "SKGlass.h"
#import "SKHaptics.h"
#import "SKItems.h" /* (#SKIcons: the Frame key's symbol.) */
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
  UITraitCollection *traits = UITraitCollection.currentTraitCollection;
  l.backgroundColor = [SKTheme.accentFill resolvedColorWithTraitCollection:traits].CGColor;
  l.borderColor = [SKTheme.highlight resolvedColorWithTraitCollection:traits].CGColor;
  l.borderWidth = 1.0;
  l.shadowColor = [SKTheme.highlight resolvedColorWithTraitCollection:traits].CGColor;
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

NSNotificationName const SKPuckControlsStickTappedNotification =
    @"SKPuckControlsStickTappedNotification";

/* -------------------------------------------------------------------- */
/** \name The stick
 * \{ */

/* (-=S=- sculpt, 12-09, the user: "if you tap the analog stick it should bring up the pie menus
 * like when use a gamepad") A tap on the stick is the controller's stick click: a finger that
 * goes down and comes up again within #k_tap_time, having moved no further than #k_tap_travel
 * from where it went down. Until a touch is past one of the two it is not a push yet and the
 * stick's value stays in the middle, so a tap, wherever on the stick it lands, never turns the
 * view or moves the pie's pointer; past either it is a push, as before, and never a tap. A
 * finger that moves is a push at once; one that rests off the middle starts pushing after
 * #k_tap_time. */
static const CGFloat k_tap_travel = 8.0;
static const CFTimeInterval k_tap_time = 0.3;

@interface SKPuckStick : UIView
@property(nonatomic, copy) void (^moved)(void);
/** A tap (see #k_tap_time), after the stick was let go. */
@property(nonatomic, copy) void (^tapped)(void);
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
  /* (12-09) The tap: where and when the finger went down, whether it is a push by now, and a
   * count that tells a waiting "still there?" look that its touch is over. */
  CGPoint _down;
  CFTimeInterval _down_time;
  BOOL _pushing;
  NSUInteger _touch_serial;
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
  /* (12-09) The stick's click for VoiceOver: what a tap does. */
  self.accessibilityCustomActions = @[ [[UIAccessibilityCustomAction alloc]
      initWithName:NSLocalizedString(@"Open Pie", nil)
            target:self
          selector:@selector(sk_openPie:)] ];
  return self;
}

- (BOOL)sk_openPie:(UIAccessibilityCustomAction *)action
{
  if (self.tapped == nil) {
    return NO;
  }
  self.tapped();
  return YES;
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
  /* (12-09) The thumb is under the finger from the start; the value follows once the touch is
   * a push (see #k_tap_time). */
  _shown = CGPointMake(x, y);
  _value = _pushing ? _shown : CGPointZero;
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
  _down = p;
  _down_time = CACurrentMediaTime();
  _pushing = NO;
  [SKHaptics play:SKHapticEventPickUp inView:self at:p];
  [self sk_follow:p];
  /* A finger that rests is a push once a tap's time is over (no move tells of it). */
  const NSUInteger serial = ++_touch_serial;
  __weak SKPuckStick *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(k_tap_time * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   [weak sk_pushIfStillDown:serial];
                 });
}

- (void)sk_pushIfStillDown:(NSUInteger)serial
{
  UITouch *touch = _touch;
  if (serial != _touch_serial || touch == nil || _pushing) {
    return;
  }
  _pushing = YES;
  [self sk_follow:[touch locationInView:self]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch && [touches containsObject:_touch]) {
    const CGPoint p = [_touch locationInView:self];
    if (!_pushing && hypot(p.x - _down.x, p.y - _down.y) > k_tap_travel) {
      _pushing = YES;
    }
    [self sk_follow:p];
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_touch && [touches containsObject:_touch]) {
    const BOOL tap = !_pushing && CACurrentMediaTime() - _down_time <= k_tap_time;
    [self releaseStick];
    if (tap && self.tapped) {
      self.tapped();
    }
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  /* (A touch the system took away is no tap.) */
  if (_touch && [touches containsObject:_touch]) {
    [self releaseStick];
  }
}

/** Lift: the thumb springs back to the middle, the value at once. */
- (void)releaseStick
{
  const BOOL was = _touched || _value.x != 0.0 || _value.y != 0.0;
  _touch = nil;
  _touched = NO;
  _at_rim = NO;
  _pushing = NO;
  _touch_serial++;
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
  _label.textColor = lit ? SKTheme.accentContent : SKTheme.labelPrimary;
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
/** \name The axis puck
 *
 * (-=S=- editors, 12-10, the user) While a transform runs the stick shows as a second puck, the
 * bottom puck's look (`SKPuck`: its glass circle, four wedges round a dark centre, the dividers):
 * up Z, right Y, down X, each its name in the theme's axis color; left Frame (the selection
 * framed with room round it, the transform going on). A finger down on an axis is the axis key's
 * press (Blender's own keys: the same axis again goes to the next orientation, then off); the axis
 * locked is lit in its color. Several fingers at once work. A tap on the dark centre is the stick's
 * tap (decision 41: a transform running, it confirms it).
 * \{ */

enum { k_axis_q_z = 0, k_axis_q_y = 1, k_axis_q_x = 2, k_axis_q_frame = 3, k_axis_centre = 4 };
/* (A centre touch is a tap: up within this long, and this near where it went down.) */
static const NSTimeInterval k_centre_tap_s = 0.5;
static const CGFloat k_centre_tap_slop = 12.0;

@interface SKPuckAxisElement : UIAccessibilityElement
@property(nonatomic, copy) BOOL (^activate)(void);
@end

@implementation SKPuckAxisElement
- (BOOL)accessibilityActivate
{
  return _activate ? _activate() : NO;
}
@end

@interface SKPuckAxis : UIView
@property(nonatomic, copy) void (^axisPressed)(NSInteger axis);
@property(nonatomic, copy) void (^framePressed)(void);
@property(nonatomic, copy) void (^centreTapped)(void);
/** Blender's state: the axis locked (0..2, -1 none), its orientation, no Z. */
- (void)setLockedAxis:(NSInteger)axis
          orientation:(nullable NSString *)orientation
                  noZ:(BOOL)no_z
               colors:(NSArray<UIColor *> *)colors;
- (void)releaseAxis;
- (NSArray<NSString *> *)litNamesForCheck;
/** The quadrants' labels (where a finger goes), in the window: "X", "Y", "Z", "Frame". */
- (NSDictionary<NSString *, NSValue *> *)framesInWindowForCheck;
@end

@implementation SKPuckAxis {
  SKGlassView *_glass;
  CAShapeLayer *_fills[4];
  CAShapeLayer *_dividers;
  UILabel *_labels[4];
  UIImageView *_frame_icon;
  UIView *_center_view;
  UILabel *_center_label;
  NSMapTable<UITouch *, NSNumber *> *_touches;
  BOOL _pressed[4];
  NSInteger _axis;
  BOOL _no_z;
  NSString *_orientation;
  NSArray<UIColor *> *_colors;
  NSArray<SKPuckAxisElement *> *_elements;
  UITouch *_centre_touch;
  NSTimeInterval _centre_began;
  CGPoint _centre_at;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _axis = -1;
  _touches = [NSMapTable strongToStrongObjectsMapTable];
  _colors = @[
    [UIColor colorWithRed:1.0 green:0.2 blue:0.32 alpha:1.0],
    [UIColor colorWithRed:0.55 green:0.86 blue:0.0 alpha:1.0],
    [UIColor colorWithRed:0.16 green:0.56 blue:1.0 alpha:1.0],
  ];
  self.multipleTouchEnabled = YES;
  self.backgroundColor = UIColor.clearColor;
  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCircle];
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];
  for (int q = 0; q < 4; q++) {
    _fills[q] = [CAShapeLayer layer];
    _fills[q].fillColor = UIColor.clearColor.CGColor;
    [self.layer addSublayer:_fills[q]];
  }
  _dividers = [CAShapeLayer layer];
  _dividers.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
  _dividers.lineWidth = 2.0;
  _dividers.fillColor = UIColor.clearColor.CGColor;
  [self.layer addSublayer:_dividers];
  for (int q = 0; q < 4; q++) {
    _labels[q] = [[UILabel alloc] init];
    _labels[q].textAlignment = NSTextAlignmentCenter;
    _labels[q].numberOfLines = 1;
    _labels[q].adjustsFontSizeToFitWidth = YES;
    _labels[q].minimumScaleFactor = 0.7;
    _labels[q].userInteractionEnabled = NO;
    [self addSubview:_labels[q]];
  }
  _frame_icon = [[UIImageView alloc] init];
  _frame_icon.contentMode = UIViewContentModeCenter;
  _frame_icon.userInteractionEnabled = NO;
  [self addSubview:_frame_icon];
  _center_view = [[UIView alloc] init];
  _center_view.userInteractionEnabled = NO;
  _center_view.backgroundColor = [UIColor colorWithRed:28 / 255.0
                                                 green:28 / 255.0
                                                  blue:32 / 255.0
                                                 alpha:0.9];
  _center_view.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
  _center_view.layer.borderWidth = 1.0;
  [self addSubview:_center_view];
  _center_label = [[UILabel alloc] init];
  _center_label.textAlignment = NSTextAlignmentCenter;
  _center_label.adjustsFontSizeToFitWidth = YES;
  _center_label.minimumScaleFactor = 0.6;
  _center_label.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
  [_center_view addSubview:_center_label];
  [self sk_buildElements];
  [self sk_update];
  return self;
}

- (CGFloat)sk_radius
{
  return MIN(self.bounds.size.width, self.bounds.size.height) * 0.5;
}

- (CGPoint)sk_middle
{
  return CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

/** (`SKPuck` #sk_centerRadius: the prototype's 33 of 85.) */
- (CGFloat)sk_centerRadius
{
  return round([self sk_radius] * 0.39);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGPoint c = [self sk_middle];
  const CGFloat r_out = [self sk_radius];
  _glass.frame = CGRectMake(c.x - r_out, c.y - r_out, r_out * 2.0, r_out * 2.0);
  const CGFloat rc = [self sk_centerRadius];
  _center_view.frame = CGRectMake(c.x - rc, c.y - rc, rc * 2.0, rc * 2.0);
  _center_view.layer.cornerRadius = rc;
  _center_label.frame = CGRectInset(_center_view.bounds, 6.0, 0.0);
  const CGFloat r_in = rc + 3.0;
  const CGFloat r_key = r_out - 3.0;
  static const double centers[4] = {-90.0, 0.0, 90.0, 180.0};
  const double gap = 2.0;
  UIFont *small = [SKTheme smallFontForTraits:self.traitCollection];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (int q = 0; q < 4; q++) {
    const double a0 = (centers[q] - 45.0 + gap) * M_PI / 180.0;
    const double a1 = (centers[q] + 45.0 - gap) * M_PI / 180.0;
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:c
                                                        radius:r_key
                                                    startAngle:a0
                                                      endAngle:a1
                                                     clockwise:YES];
    [path addArcWithCenter:c radius:r_in startAngle:a1 endAngle:a0 clockwise:NO];
    [path closePath];
    _fills[q].frame = b;
    _fills[q].path = path.CGPath;
    const double mid = centers[q] * M_PI / 180.0;
    const CGFloat rm = (r_in + r_key) * 0.5;
    const CGPoint lc = CGPointMake(c.x + rm * cos(mid), c.y + rm * sin(mid));
    const CGFloat lw = (q == 1 || q == 3) ? (r_key - r_in) - 4.0 : (r_key - r_in) * 1.6;
    const CGFloat lh = 28.0;
    _labels[q].frame = CGRectMake(lc.x - lw * 0.5, lc.y - lh * 0.5, lw, lh);
    /* An axis's letter large (it is the key); Frame as the bottom puck's names, its symbol
     * above it. */
    _labels[q].font = [UIFont systemFontOfSize:q == k_axis_q_frame ? small.pointSize :
                                                                     small.pointSize * 1.5
                                        weight:UIFontWeightBold];
    if (q == k_axis_q_frame) {
      _frame_icon.image = [SKIcons symbol:@"viewfinder" size:small.pointSize * 1.3];
      const CGSize is = _frame_icon.image.size;
      _frame_icon.frame = CGRectMake(lc.x - is.width * 0.5, lc.y - lh * 0.5 - is.height + 4.0,
                                     is.width, is.height);
      _labels[q].frame = CGRectOffset(_labels[q].frame, 0.0, is.height * 0.4);
    }
  }
  _center_label.font = [UIFont systemFontOfSize:small.pointSize * 0.85
                                         weight:UIFontWeightSemibold];
  UIBezierPath *lines = [UIBezierPath bezierPath];
  for (int k = 0; k < 4; k++) {
    const double a = (45.0 + 90.0 * k) * M_PI / 180.0;
    [lines moveToPoint:CGPointMake(c.x + r_in * cos(a), c.y + r_in * sin(a))];
    [lines addLineToPoint:CGPointMake(c.x + r_key * cos(a), c.y + r_key * sin(a))];
  }
  _dividers.frame = b;
  _dividers.path = lines.CGPath;
  [CATransaction commit];
  for (int q = 0; q < 4; q++) {
    _elements[q].accessibilityFrameInContainerSpace = CGRectInset(_labels[q].frame, -10.0, -10.0);
  }
  _elements[4].accessibilityFrameInContainerSpace = _center_view.frame;
  [self sk_update];
}

/** The quadrant's axis (0 X, 1 Y, 2 Z; -1 Frame). */
static NSInteger axis_for_quadrant(const int q)
{
  switch (q) {
    case k_axis_q_z:
      return 2;
    case k_axis_q_y:
      return 1;
    case k_axis_q_x:
      return 0;
    default:
      return -1;
  }
}

static NSString *axis_name(const NSInteger axis)
{
  return axis == 0 ? @"X" : (axis == 1 ? @"Y" : @"Z");
}

- (void)sk_update
{
  UITraitCollection *traits = self.traitCollection;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (int q = 0; q < 4; q++) {
    const NSInteger axis = axis_for_quadrant(q);
    const BOOL off = axis == 2 && _no_z;
    UIColor *color = axis >= 0 ? _colors[axis] :
                                 [SKTheme.accentFill resolvedColorWithTraitCollection:traits];
    /* Lit: the axis locked, in its color (Frame: while a finger is on it, in the accent); a
     * finger on an axis shows too. */
    const BOOL lit = axis >= 0 ? (axis == _axis && !off) : _pressed[q];
    const BOOL touched = _pressed[q] && !off;
    _fills[q].fillColor = lit ? color.CGColor :
                                (touched ? [color colorWithAlphaComponent:0.35].CGColor :
                                           UIColor.clearColor.CGColor);
    _fills[q].strokeColor = color.CGColor;
    _fills[q].lineWidth = lit ? 1.0 : 0.0;
    _fills[q].shadowColor = color.CGColor;
    _fills[q].shadowOffset = CGSizeZero;
    _fills[q].shadowRadius = 6.0;
    _fills[q].shadowOpacity = lit ? 0.8f : 0.0f;
    _labels[q].text = axis >= 0 ? axis_name(axis) : NSLocalizedString(@"Frame", nil);
    /* The letter in its axis's color (and its name: never the color alone); white when lit. */
    _labels[q].textColor = lit ? UIColor.whiteColor : (axis >= 0 ? color : SKTheme.labelPrimary);
    _labels[q].alpha = off ? 0.3 : 1.0;
    if (q == k_axis_q_frame) {
      _frame_icon.tintColor = lit ? UIColor.whiteColor : SKTheme.labelPrimary;
    }
  }
  [CATransaction commit];
  _center_label.text = _axis >= 0 ? _orientation : nil;
  for (int q = 0; q < 3; q++) {
    const NSInteger axis = axis_for_quadrant(q);
    SKPuckAxisElement *e = _elements[q];
    e.accessibilityValue = axis == _axis ?
                               [NSString stringWithFormat:NSLocalizedString(@"Locked, %@", nil),
                                                          _orientation ?: @""] :
                               nil;
    e.accessibilityTraits = UIAccessibilityTraitButton |
                            (axis == _axis ? UIAccessibilityTraitSelected : 0) |
                            (axis == 2 && _no_z ? UIAccessibilityTraitNotEnabled : 0);
  }
}

- (void)sk_buildElements
{
  NSMutableArray *out = [NSMutableArray array];
  __weak SKPuckAxis *weak = self;
  for (int q = 0; q < 4; q++) {
    SKPuckAxisElement *e = [[SKPuckAxisElement alloc] initWithAccessibilityContainer:self];
    const NSInteger axis = axis_for_quadrant(q);
    if (axis >= 0) {
      e.accessibilityLabel = [NSString
          stringWithFormat:NSLocalizedString(@"Lock to %@ axis", nil), axis_name(axis)];
      e.activate = ^BOOL {
        return [weak sk_pressAxis:axis];
      };
    }
    else {
      e.accessibilityLabel = NSLocalizedString(@"Frame selection", nil);
      e.accessibilityTraits = UIAccessibilityTraitButton;
      e.activate = ^BOOL {
        SKPuckAxis *s = weak;
        if (s == nil || s.framePressed == nil) {
          return NO;
        }
        s.framePressed();
        return YES;
      };
    }
    [out addObject:e];
  }
  /* The centre: the stick's tap (decision 41: confirms the transform running). */
  SKPuckAxisElement *centre = [[SKPuckAxisElement alloc] initWithAccessibilityContainer:self];
  centre.accessibilityLabel = NSLocalizedString(@"Confirm", nil);
  centre.accessibilityTraits = UIAccessibilityTraitButton;
  centre.activate = ^BOOL {
    SKPuckAxis *s = weak;
    if (s == nil || s.centreTapped == nil) {
      return NO;
    }
    s.centreTapped();
    return YES;
  };
  [out addObject:centre];
  /* Read in the order Z, Y, X, Frame (top, right, bottom, left), then the centre. */
  _elements = out;
  self.isAccessibilityElement = NO;
  self.accessibilityElements = out;
}

- (BOOL)sk_pressAxis:(NSInteger)axis
{
  if (axis == 2 && _no_z) {
    return NO;
  }
  if (self.axisPressed) {
    self.axisPressed(axis);
  }
  return YES;
}

/** The quadrant (0..3) under `p`, #k_axis_centre on the centre, or -1 (outside). */
- (int)sk_quadrantAt:(CGPoint)p
{
  const CGPoint c = [self sk_middle];
  const CGFloat dx = p.x - c.x, dy = p.y - c.y;
  const CGFloat d = hypot(dx, dy);
  if (d < [self sk_centerRadius]) {
    return k_axis_centre;
  }
  if (d > MAX([self sk_radius], SKTheme.minimumHitSize * 0.5)) {
    return -1;
  }
  if (fabs(dx) > fabs(dy)) {
    return dx > 0 ? 1 : 3;
  }
  return dy > 0 ? 2 : 0;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGPoint c = [self sk_middle];
  return hypot(point.x - c.x, point.y - c.y) <= MAX([self sk_radius], SKTheme.minimumHitSize * 0.5);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *touch in touches) {
    const CGPoint p = [touch locationInView:self];
    const int q = [self sk_quadrantAt:p];
    if (q == k_axis_centre) {
      _centre_touch = touch;
      _centre_began = touch.timestamp;
      _centre_at = p;
      continue;
    }
    [_touches setObject:@(q) forKey:touch];
    if (q < 0) {
      continue;
    }
    _pressed[q] = YES;
    [SKHaptics play:SKHapticEventPickUp inView:self at:p];
    /* The key's press: at once, as a key goes down. */
    const NSInteger axis = axis_for_quadrant(q);
    if (axis >= 0) {
      [self sk_pressAxis:axis];
    }
    else if (self.framePressed) {
      self.framePressed();
    }
  }
  [self sk_update];
}

- (void)sk_touchesOver:(NSSet<UITouch *> *)touches
{
  for (UITouch *touch in touches) {
    [_touches removeObjectForKey:touch];
  }
  for (int q = 0; q < 4; q++) {
    _pressed[q] = NO;
  }
  for (UITouch *touch in _touches) {
    const int q = [[_touches objectForKey:touch] intValue];
    if (q >= 0) {
      _pressed[q] = YES;
    }
  }
  [self sk_update];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_centre_touch && [touches containsObject:_centre_touch]) {
    const CGPoint p = [_centre_touch locationInView:self];
    const BOOL tap = _centre_touch.timestamp - _centre_began <= k_centre_tap_s &&
                     hypot(p.x - _centre_at.x, p.y - _centre_at.y) <= k_centre_tap_slop;
    _centre_touch = nil;
    if (tap && self.centreTapped) {
      self.centreTapped();
    }
  }
  [self sk_touchesOver:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_centre_touch && [touches containsObject:_centre_touch]) {
    _centre_touch = nil;
  }
  [self sk_touchesOver:touches];
}

- (void)setLockedAxis:(NSInteger)axis
          orientation:(NSString *)orientation
                  noZ:(BOOL)no_z
               colors:(NSArray<UIColor *> *)colors
{
  const BOOL same = axis == _axis && no_z == _no_z &&
                    (orientation == _orientation || [orientation isEqualToString:_orientation]) &&
                    [colors isEqualToArray:_colors];
  if (same) {
    return;
  }
  _axis = axis;
  _no_z = no_z;
  _orientation = [orientation copy];
  if (colors.count == 3) {
    _colors = [colors copy];
  }
  [self sk_update];
}

- (void)releaseAxis
{
  _centre_touch = nil;
  [_touches removeAllObjects];
  for (int q = 0; q < 4; q++) {
    _pressed[q] = NO;
  }
  [self sk_update];
}

- (NSArray<NSString *> *)litNamesForCheck
{
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  if (_axis >= 0 && !(_axis == 2 && _no_z)) {
    [out addObject:axis_name(_axis)];
  }
  return out;
}

- (NSDictionary<NSString *, NSValue *> *)framesInWindowForCheck
{
  [self layoutIfNeeded];
  NSMutableDictionary *out = [NSMutableDictionary dictionary];
  for (int q = 0; q < 4; q++) {
    const NSInteger axis = axis_for_quadrant(q);
    NSString *key = axis >= 0 ? axis_name(axis) : @"Frame";
    out[key] = [NSValue valueWithCGRect:[self convertRect:_labels[q].frame toView:nil]];
  }
  return out;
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
  /* (12-10) The axis puck, in the stick's place while a transform runs. */
  SKPuckAxis *_axis;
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
  _stick.tapped = ^{
    [weak tapStick];
  };
  _l1.changed = send;
  _l2.changed = send;
  _axis = [[SKPuckAxis alloc] initWithFrame:CGRectZero];
  _axis.hidden = YES;
  _axis.axisPressed = ^(NSInteger axis) {
    SKPuckControls *s = weak;
    if (s.axisPressed) {
      s.axisPressed(axis);
    }
  };
  _axis.centreTapped = ^{
    [weak tapStick];
  };
  _axis.framePressed = ^{
    SKPuckControls *s = weak;
    if (s.framePressed) {
      s.framePressed();
    }
  };
  for (UIView *v in @[ _stick, _axis, _l2, _l1 ]) {
    [self addSubview:v];
  }
  self.accessibilityElements = @[ _l2, _l1, _stick ];
  /* (12-10) The Frame fill's slider is gone (its value fixed, `WM_ios_transform_frame`): its
   * kept setting with it. */
  [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SKPuckFrameFill"];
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
  _axis.frame = _stick.frame;
}

/* Touches between the buttons and the stick (the gaps) go through to what is under. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  for (UIView *v in @[ _stick, _axis, _l1, _l2 ]) {
    if (!v.hidden && [v pointInside:[self convertPoint:point toView:v] withEvent:event]) {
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

- (void)tapStick
{
  [NSNotificationCenter.defaultCenter postNotificationName:SKPuckControlsStickTappedNotification
                                                    object:self];
}

- (void)mirrorStick:(CGPoint)stick l1:(BOOL)l1 l2:(BOOL)l2 click:(BOOL)click
{
  [_stick mirror:stick lit:click || hypot(stick.x, stick.y) > 0.1];
  _l1.mirrorHeld = l1;
  _l2.mirrorHeld = l2;
}

- (BOOL)axisPuckShown
{
  return !_axis.hidden;
}

- (void)showAxisPuck:(BOOL)shown
          lockedAxis:(NSInteger)axis
         orientation:(NSString *)orientation
                 noZ:(BOOL)no_z
              colors:(NSArray<UIColor *> *)colors
{
  [_axis setLockedAxis:axis orientation:orientation noZ:no_z colors:colors];
  if (shown == !_axis.hidden) {
    return;
  }
  if (shown) {
    /* A person never orbits while transforming: the stick lets go (its value to the middle). */
    [_stick releaseStick];
  }
  else {
    [_axis releaseAxis];
  }
  _stick.hidden = shown;
  _axis.hidden = !shown;
  self.accessibilityElements = shown ? @[ _l2, _l1, _axis ] : @[ _l2, _l1, _stick ];
  UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

- (NSArray<NSString *> *)litNamesForCheck
{
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  if (!_axis.hidden) {
    [out addObjectsFromArray:[_axis litNamesForCheck]];
  }
  if (_l2.lit) {
    [out addObject:@"L2"];
  }
  if (_l1.lit) {
    [out addObject:@"L1"];
  }
  if (_stick.lit && !_stick.hidden) {
    [out addObject:@"stick"];
  }
  return out;
}

- (void)releaseAll
{
  [_axis releaseAxis];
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
  if (!_axis.hidden) {
    [out addEntriesFromDictionary:[_axis framesInWindowForCheck]];
  }
  return out;
}

@end

/** \} */

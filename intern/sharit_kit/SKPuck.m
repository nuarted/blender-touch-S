/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import <GameController/GameController.h>

#import "SKGlass.h"
#import "SKItems.h"
#import "SKPuck.h"
#import "SKPuckControls.h" /* (#accessoryView's `releaseAll`.) */

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* (-=S=- editors, 12-07, the user: "the top should be Shift, the right should be Control, the
 * bottom should be Alt, and then the left still stay quick menu". A game controller's D-pad
 * matches it, `wm_ios_native_ui.cc` #gamepad_tick.) */
const SKPuckLayout SKPuckLayoutPrototype = {
    SKPuckKeyShift, SKPuckKeyCtrl, SKPuckKeyAlt, SKPuckKeyQuickMenu};

/** Hold longer than this and a key works like a held key. */
static const NSTimeInterval k_hold_time = 0.35;
/** Two taps within this make a double-tap (lock). */
static const NSTimeInterval k_double_tap_time = 0.3;
/** Movement that turns a center tap into a drag. */
static const CGFloat k_drag_slop = 8.0;
/** The dot the puck shrinks to (visible size; the hit area is 44 pt). */
static const CGFloat k_dot_diameter = 30.0;
/** Distance kept from the safe area's edges. */
static const CGFloat k_edge_margin = 8.0;
/** The gap between the puck's circle and the accessory above it. */
static const CGFloat k_accessory_gap = 12.0;

enum { k_part_none = -1, k_part_center = 4 };

static SKModifierFlags flag_for_key(SKPuckKey key)
{
  switch (key) {
    case SKPuckKeyShift:
      return SKModifierShift;
    case SKPuckKeyCtrl:
      return SKModifierCtrl;
    case SKPuckKeyAlt:
      return SKModifierAlt;
    default:
      return SKModifierNone;
  }
}

static NSString *name_for_key(SKPuckKey key)
{
  switch (key) {
    case SKPuckKeyShift:
      return NSLocalizedString(@"Shift", nil);
    case SKPuckKeyCtrl:
      return NSLocalizedString(@"Ctrl", nil);
    case SKPuckKeyAlt:
      return NSLocalizedString(@"Alt", nil);
    default:
      return NSLocalizedString(@"Quick Menu", nil);
  }
}

/** The label drawn on a key: Blender's glyph and name, stacked on the side quadrants. */
static NSString *label_for_key(SKPuckKey key, BOOL side)
{
  NSString *sep = side ? @"\n" : @" ";
  switch (key) {
    case SKPuckKeyShift:
      return [NSString stringWithFormat:@"⇧%@%@", sep, name_for_key(key)];
    case SKPuckKeyCtrl:
      return [NSString stringWithFormat:@"⌃%@%@", sep, name_for_key(key)];
    case SKPuckKeyAlt:
      return [NSString stringWithFormat:@"⌥%@%@", sep, name_for_key(key)];
    default:
      return side ? NSLocalizedString(@"Quick\nMenu", nil) : NSLocalizedString(@"Quick Menu", nil);
  }
}

/* -------------------------------------------------------------------- */
/** \name Touch records and accessibility elements
 * \{ */

@interface SKPuckTouch : NSObject
@property(nonatomic) NSInteger part; /* Quadrant 0–3 (top, right, bottom, left) or center. */
@property(nonatomic) CGPoint start;  /* In the superview. */
@property(nonatomic) CGPoint startOffset;
@property(nonatomic, strong, nullable) NSTimer *timer;
@property(nonatomic) BOOL held;
@property(nonatomic) BOOL moved;
/** The centre finger of a resize: it ends neither as a move nor as a fold. */
@property(nonatomic) BOOL resized;
@end

@implementation SKPuckTouch
@end

@interface SKPuckElement : UIAccessibilityElement
@property(nonatomic, copy) void (^activate)(void);
@end

@implementation SKPuckElement
- (BOOL)accessibilityActivate
{
  if (_activate) {
    _activate();
  }
  return YES;
}
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The puck
 * \{ */

@implementation SKPuck {
  SKGlassView *_glass;
  UIView *_keys_view;
  CAShapeLayer *_fills[4];
  CAShapeLayer *_dividers;
  UILabel *_labels[4];
  UIImageView *_locks[4];
  UIView *_center_view;
  UIImageView *_grip;
  NSMapTable<UITouch *, SKPuckTouch *> *_touches;
  BOOL _pressed[5];
  CFTimeInterval _last_tap[4];
  BOOL _last_tap_turned_on[4];
  NSArray<SKPuckElement *> *_elements;
  /* The user's move: a translation from where the host placed the puck (frame or Auto Layout),
   * so the host's layout is never fought. */
  CGPoint _offset;
  __weak UIView *_observed_superview;
  /* The resize: the held centre finger, the second finger, the starting distance and size. */
  __weak UITouch *_resize_anchor;
  __weak UITouch *_resize_finger;
  BOOL _resizing;
  CGFloat _resize_d0, _resize_size0;
  int _resize_limit; /* -1 at the minimum, 1 at the maximum, 0 between. */
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _layout = SKPuckLayoutPrototype;
  _diameter = 170.0;
  _positionDefaultsKey = @"SKPuckPosition";
  _hidesWithHardwareKeyboard = YES;
  _touches = [NSMapTable strongToStrongObjectsMapTable];
  self.multipleTouchEnabled = YES;
  self.isAccessibilityElement = NO;
  self.bounds = CGRectMake(0, 0, _diameter, _diameter);
  self.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                          UIViewAutoresizingFlexibleRightMargin |
                          UIViewAutoresizingFlexibleTopMargin |
                          UIViewAutoresizingFlexibleBottomMargin;
  self.backgroundColor = UIColor.clearColor;

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCircle];
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];

  _keys_view = [[UIView alloc] init];
  _keys_view.userInteractionEnabled = NO;
  [self addSubview:_keys_view];
  for (int q = 0; q < 4; q++) {
    _fills[q] = [CAShapeLayer layer];
    _fills[q].fillColor = UIColor.clearColor.CGColor;
    [_keys_view.layer addSublayer:_fills[q]];
  }
  _dividers = [CAShapeLayer layer];
  _dividers.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
  _dividers.lineWidth = 2.0;
  _dividers.fillColor = UIColor.clearColor.CGColor;
  [_keys_view.layer addSublayer:_dividers];
  for (int q = 0; q < 4; q++) {
    _labels[q] = [[UILabel alloc] init];
    _labels[q].textAlignment = NSTextAlignmentCenter;
    _labels[q].numberOfLines = 2;
    _labels[q].adjustsFontSizeToFitWidth = YES;
    _labels[q].minimumScaleFactor = 0.7;
    [_keys_view addSubview:_labels[q]];
    _locks[q] = [[UIImageView alloc] init];
    _locks[q].contentMode = UIViewContentModeCenter;
    _locks[q].hidden = YES;
    [_keys_view addSubview:_locks[q]];
  }

  _center_view = [[UIView alloc] init];
  _center_view.userInteractionEnabled = NO;
  _center_view.backgroundColor = [UIColor colorWithRed:28 / 255.0
                                                 green:28 / 255.0
                                                  blue:32 / 255.0
                                                 alpha:0.9];
  _center_view.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
  _center_view.layer.borderWidth = 1.0;
  [self addSubview:_center_view];
  _grip = [[UIImageView alloc] init];
  _grip.contentMode = UIViewContentModeCenter;
  _grip.tintColor = [UIColor colorWithWhite:1.0 alpha:0.55];
  [_center_view addSubview:_grip];

  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_modifiersChanged)
                                             name:SKModifiersDidChangeNotification
                                           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_keyboardChanged)
                                             name:GCKeyboardDidConnectNotification
                                           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_keyboardChanged)
                                             name:GCKeyboardDidDisconnectNotification
                                           object:nil];
  [self sk_traitsDidChange];
  [self sk_keyboardChanged];
  return self;
}

- (void)dealloc
{
  [self sk_stopObservingSuperview];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  for (SKPuckTouch *t in _touches.objectEnumerator) {
    [t.timer invalidate];
  }
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UIFont *small = [SKTheme smallFontForTraits:self.traitCollection];
  UIFont *font = [UIFont systemFontOfSize:small.pointSize weight:UIFontWeightSemibold];
  for (int q = 0; q < 4; q++) {
    _labels[q].font = font;
    _locks[q].image = [SKIcons symbol:@"lock.fill" size:small.pointSize * 0.9];
  }
  _grip.image = [SKIcons symbol:@"arrow.up.and.down.and.arrow.left.and.right"
                           size:small.pointSize * 1.4];
  [self sk_updateKeys];
}

/* Layout. */

- (SKPuckKey)sk_keyForQuadrant:(NSInteger)q
{
  switch (q) {
    case 0:
      return _layout.top;
    case 1:
      return _layout.right;
    case 2:
      return _layout.bottom;
    default:
      return _layout.left;
  }
}

- (void)setLayout:(SKPuckLayout)layout
{
  _layout = layout;
  [self setNeedsLayout];
  [self sk_updateKeys];
}

- (CGFloat)sk_centerRadius
{
  return round(_diameter * 0.5 * 0.39); /* The prototype: 33 of 85. */
}

static const CGFloat k_default_diameter = 170.0;

- (CGFloat)minimumDiameter
{
  return 132.0; /* Every key at least 44 pt deep, its label readable. */
}

- (CGFloat)maximumDiameter
{
  CGFloat max = k_default_diameter * 2.0;
  UIView *sv = self.superview;
  if (sv && !CGRectIsEmpty(sv.bounds)) {
    const CGRect safe = UIEdgeInsetsInsetRect(sv.bounds, sv.safeAreaInsets);
    max = MIN(max, MIN(safe.size.width, safe.size.height) - 2.0 * 16.0);
  }
  return MAX(self.minimumDiameter, max);
}

- (NSString *)sk_diameterKey
{
  return _positionDefaultsKey.length ? [_positionDefaultsKey stringByAppendingString:@".diameter"] :
                                       nil;
}

- (void)setDiameterAndSave:(CGFloat)diameter
{
  self.diameter = MAX(self.minimumDiameter, MIN(self.maximumDiameter, diameter));
  [self keepOnScreenAnimated:NO];
  NSString *key = [self sk_diameterKey];
  if (key) {
    [NSUserDefaults.standardUserDefaults setDouble:_diameter forKey:key];
  }
  self.accessibilityValue = [NSString stringWithFormat:@"%.0f%%", 100.0 * _diameter / k_default_diameter];
}

- (BOOL)capturesTouches
{
  if (_collapsed || _resizing) {
    return _resizing;
  }
  for (UITouch *touch in _touches) {
    SKPuckTouch *t = [_touches objectForKey:touch];
    if (t.part == k_part_center && !t.moved) {
      return YES;
    }
  }
  return NO;
}

/** The puck's centre in its superview (where it shows). */
- (CGPoint)sk_shownCenter
{
  return CGPointMake(self.center.x + _offset.x, self.center.y + _offset.y);
}

- (void)sk_resizeBeginWithDistance:(CGFloat)d
{
  _resizing = YES;
  _resize_d0 = MAX(d, 1.0);
  _resize_size0 = _diameter;
  _resize_limit = 0;
  [self sk_haptic:SKHapticEventPickUp at:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds))];
}

- (void)sk_resizeToScale:(CGFloat)scale
{
  const CGFloat want = _resize_size0 * scale;
  const CGFloat lo = self.minimumDiameter, hi = self.maximumDiameter;
  const CGFloat size = MAX(lo, MIN(hi, want));
  const int limit = want <= lo ? -1 : (want >= hi ? 1 : 0);
  if (limit != 0 && limit != _resize_limit) {
    [self sk_haptic:SKHapticEventLimit at:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds))];
  }
  _resize_limit = limit;
  if (fabs(size - _diameter) > 0.25) {
    self.diameter = size;
  }
}

- (void)sk_resizeEnd
{
  if (!_resizing) {
    return;
  }
  _resizing = NO;
  _resize_anchor = nil;
  _resize_finger = nil;
  [self setDiameterAndSave:_diameter];
  [self sk_haptic:SKHapticEventDrop at:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds))];
}

- (void)resizeBeginForCheck
{
  [self sk_resizeBeginWithDistance:100.0];
}

- (void)resizeScaleForCheck:(CGFloat)scale
{
  [self sk_resizeToScale:scale];
}

- (void)resizeEndForCheck
{
  [self sk_resizeEnd];
}

- (void)setDiameter:(CGFloat)diameter
{
  _diameter = MAX(132.0, diameter); /* Keeps every key at least 44 pt deep. */
  const CGPoint c = self.center;
  self.bounds = CGRectMake(0, 0, _diameter, _diameter);
  self.center = c;
  [self invalidateIntrinsicContentSize];
  [self sk_layoutChanged];
}

- (CGSize)intrinsicContentSize
{
  /* The view keeps its size when it shrinks to a dot, so the host's layout never changes. */
  return CGSizeMake(_diameter, _diameter);
}

/** Radius of what is drawn (the dot when collapsed). */
- (CGFloat)sk_visibleRadius
{
  return _collapsed ? k_dot_diameter * 0.5 :
                      MIN(self.bounds.size.width, self.bounds.size.height) * 0.5;
}

- (CGFloat)sk_accessoryHeight
{
  if (_accessoryView == nil) {
    return 0.0;
  }
  const CGFloat w = MIN(self.bounds.size.width, self.bounds.size.height);
  return [_accessoryView sizeThatFits:CGSizeMake(w, CGFLOAT_MAX)].height;
}

- (void)setAccessoryView:(UIView *)accessoryView
{
  if (_accessoryView == accessoryView) {
    return;
  }
  [_accessoryView removeFromSuperview];
  _accessoryView = accessoryView;
  if (accessoryView) {
    accessoryView.alpha = _collapsed ? 0.0 : 1.0;
    accessoryView.userInteractionEnabled = !_collapsed;
    [self insertSubview:accessoryView atIndex:0];
  }
  [self setNeedsLayout];
  [self layoutIfNeeded];
  [self keepOnScreenAnimated:NO];
  [self sk_updateAccessibilityValues];
}

- (BOOL)accessoryShown
{
  return _accessoryView != nil && !_collapsed && !self.hidden;
}

/** How far above the circle's middle the puck shows (the accessory, while expanded). */
- (CGFloat)sk_extentAbove
{
  const CGFloat r = [self sk_visibleRadius];
  if (_accessoryView == nil || _collapsed) {
    return r;
  }
  return r + k_accessory_gap + [self sk_accessoryHeight];
}

- (CGRect)visibleFrame
{
  const CGPoint v = [self sk_visibleCenter];
  const CGFloat r = [self sk_visibleRadius];
  const CGFloat up = [self sk_extentAbove];
  return CGRectMake(v.x - r, v.y - up, r * 2.0, up + r);
}

- (void)sk_releaseAccessory
{
  if ([_accessoryView respondsToSelector:@selector(releaseAll)]) {
    [(SKPuckControls *)_accessoryView releaseAll];
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGPoint c = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
  const CGFloat r_out = MIN(b.size.width, b.size.height) * 0.5;
  const CGFloat r_vis = [self sk_visibleRadius];
  _glass.frame = CGRectMake(c.x - r_vis, c.y - r_vis, r_vis * 2.0, r_vis * 2.0);
  _keys_view.frame = b;

  const CGFloat rc = _collapsed ? r_vis : [self sk_centerRadius];
  _center_view.frame = CGRectMake(c.x - rc, c.y - rc, rc * 2.0, rc * 2.0);
  _center_view.layer.cornerRadius = rc;
  _grip.frame = _center_view.bounds;
  if (_accessoryView) {
    const CGFloat ah = [self sk_accessoryHeight];
    _accessoryView.frame = CGRectMake(c.x - r_out, c.y - r_out - k_accessory_gap - ah, r_out * 2.0,
                                      ah);
  }

  if (_collapsed) {
    return;
  }
  const CGFloat r_in = rc + 3.0;
  const CGFloat r_key = r_out - 3.0;
  static const double centers[4] = {-90.0, 0.0, 90.0, 180.0};
  const double gap = 2.0;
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
    const BOOL side = (q == 1 || q == 3);
    const CGFloat lw = side ? (r_key - r_in) - 4.0 : (r_key - r_in) * 1.6;
    const CGFloat lh = side ? 40.0 : 22.0;
    _labels[q].frame = CGRectMake(lc.x - lw * 0.5, lc.y - lh * 0.5, lw, lh);
    const CGSize ls = _locks[q].image.size;
    _locks[q].frame = CGRectMake(lc.x - ls.width * 0.5,
                                 side ? CGRectGetMaxY(_labels[q].frame) :
                                        (q == 0 ? CGRectGetMinY(_labels[q].frame) - ls.height :
                                                  CGRectGetMaxY(_labels[q].frame)),
                                 ls.width,
                                 ls.height);
  }
  UIBezierPath *lines = [UIBezierPath bezierPath];
  for (int k = 0; k < 4; k++) {
    const double a = (45.0 + 90.0 * k) * M_PI / 180.0;
    [lines moveToPoint:CGPointMake(c.x + r_in * cos(a), c.y + r_in * sin(a))];
    [lines addLineToPoint:CGPointMake(c.x + r_key * cos(a), c.y + r_key * sin(a))];
  }
  _dividers.frame = b;
  _dividers.path = lines.CGPath;
  [self sk_updateKeys];
  [self sk_updateAccessibilityFrames];
}

/* Key appearance. */

- (void)sk_updateKeys
{
  SKModifiers *mods = SKModifiers.shared;
  const SKModifierFlags active = mods.active;
  const SKModifierFlags locked = mods.locked;
  for (int q = 0; q < 4; q++) {
    const SKPuckKey key = [self sk_keyForQuadrant:q];
    const SKModifierFlags flag = flag_for_key(key);
    /* (12-07) Lit: on, a finger on it, or the controller holding it; one look for all of them,
     * the tool in use's (`sharit_touch_layout.mm` #SHToolGlow): the accent filled, a 1 pt
     * accent edge, the accent's glow around it, the label white. */
    const BOOL on = (flag && (active & flag)) || _pressed[q] || ((_padKeys >> key) & 1);
    UITraitCollection *traits = self.traitCollection;
    _fills[q].fillColor =
        (on ? [SKTheme.accentFill resolvedColorWithTraitCollection:traits] : UIColor.clearColor)
            .CGColor;
    _fills[q].strokeColor = [SKTheme.highlight resolvedColorWithTraitCollection:traits].CGColor;
    _fills[q].lineWidth = on ? 1.0 : 0.0;
    _fills[q].shadowColor = [SKTheme.highlight resolvedColorWithTraitCollection:traits].CGColor;
    _fills[q].shadowOffset = CGSizeZero;
    _fills[q].shadowRadius = 6.0;
    _fills[q].shadowOpacity = on ? 0.8f : 0.0f;
    _labels[q].text = label_for_key(key, q == 1 || q == 3);
    _labels[q].textColor = on ? SKTheme.accentContent : SKTheme.labelPrimary;
    _locks[q].hidden = !(flag && (locked & flag));
    _locks[q].tintColor = UIColor.whiteColor;
  }
  _center_view.backgroundColor = _pressed[k_part_center] ?
                                     [UIColor colorWithRed:48 / 255.0
                                                     green:48 / 255.0
                                                      blue:54 / 255.0
                                                     alpha:0.95] :
                                     [UIColor colorWithRed:28 / 255.0
                                                     green:28 / 255.0
                                                      blue:32 / 255.0
                                                     alpha:0.9];
  [self sk_updateAccessibilityValues];
}

- (void)setPadKeys:(NSUInteger)padKeys
{
  if (_padKeys == padKeys) {
    return;
  }
  _padKeys = padKeys;
  [CATransaction begin];
  [CATransaction setDisableActions:YES]; /* (At once: a frame behind the controller at most.) */
  [self sk_updateKeys];
  [CATransaction commit];
}

- (NSArray<NSString *> *)litKeyNamesForCheck
{
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (int q = 0; q < 4; q++) {
    if (_fills[q].lineWidth > 0.0) {
      [out addObject:name_for_key([self sk_keyForQuadrant:q])];
    }
  }
  return out;
}

- (void)sk_modifiersChanged
{
  [self sk_updateKeys];
}

- (void)sk_keyboardChanged
{
  const BOOL keyboard = GCKeyboard.coalescedKeyboard != nil;
  const BOOL hide = (_hidesWithHardwareKeyboard && keyboard) || _userHidden;
  if (hide && !self.hidden) {
    [SKModifiers.shared reset];
    [self sk_releaseAccessory];
  }
  if (self.hidden != hide) {
    self.hidden = hide;
    [self sk_layoutChanged];
  }
}

- (void)setUserHidden:(BOOL)userHidden
{
  if (_userHidden == userHidden) {
    return;
  }
  _userHidden = userHidden;
  [self sk_keyboardChanged];
}

- (void)setHidesWithHardwareKeyboard:(BOOL)hides
{
  _hidesWithHardwareKeyboard = hides;
  [self sk_keyboardChanged];
}

/* Trackpad and Pencil hover: highlight the visible circle (or dot), not the square bounds. */

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction
                        styleForRegion:(UIPointerRegion *)region
{
  UITargetedPreview *preview = [[UITargetedPreview alloc] initWithView:_glass];
  UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:_glass.frame
                                                  cornerRadius:_glass.frame.size.width * 0.5];
  return [UIPointerStyle styleWithEffect:[UIPointerHighlightEffect effectWithPreview:preview]
                                   shape:shape];
}

/* Hit testing: the circle, at least 44 pt across. */

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (self.hidden || self.alpha < 0.01) {
    return NO;
  }
  if (_accessoryView && !_collapsed &&
      [_accessoryView pointInside:[self convertPoint:point toView:_accessoryView] withEvent:event])
  {
    return YES;
  }
  const CGPoint c = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
  const CGFloat r = MAX([self sk_visibleRadius] + 4.0, SKTheme.minimumHitSize * 0.5);
  return hypot(point.x - c.x, point.y - c.y) <= r;
}

- (NSInteger)sk_partAtPoint:(CGPoint)p
{
  const CGPoint c = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
  const CGFloat d = hypot(p.x - c.x, p.y - c.y);
  if (_collapsed || d <= [self sk_centerRadius] + 2.0) {
    return k_part_center;
  }
  const double a = atan2(p.y - c.y, p.x - c.x) * 180.0 / M_PI; /* Screen: down is +90. */
  if (a >= -135.0 && a < -45.0) {
    return 0;
  }
  if (a >= -45.0 && a < 45.0) {
    return 1;
  }
  if (a >= 45.0 && a < 135.0) {
    return 2;
  }
  return 3;
}

/* Touches. */

- (void)sk_haptic:(SKHapticEvent)event at:(CGPoint)p
{
  [SKHaptics play:event inView:self at:p];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *touch in touches) {
    /* A second finger while the centre is held still: the resize (no key for it). */
    if (!_resizing && !_collapsed) {
      UITouch *anchor = nil;
      for (UITouch *other in _touches) {
        SKPuckTouch *ot = [_touches objectForKey:other];
        if (ot.part == k_part_center && !ot.moved) {
          anchor = other;
        }
      }
      if (anchor) {
        _resize_anchor = anchor;
        _resize_finger = touch;
        const CGPoint c = [self sk_shownCenter];
        const CGPoint q = [touch locationInView:self.superview];
        [self sk_resizeBeginWithDistance:hypot(q.x - c.x, q.y - c.y)];
        continue;
      }
    }
    if (_resizing) {
      continue; /* (A third finger during a resize: nothing.) */
    }
    const CGPoint p = [touch locationInView:self];
    SKPuckTouch *t = [[SKPuckTouch alloc] init];
    t.part = [self sk_partAtPoint:p];
    t.start = [touch locationInView:self.superview];
    t.startOffset = _offset;
    [_touches setObject:t forKey:touch];
    _pressed[t.part] = YES;
    if (t.part != k_part_center) {
      __weak SKPuck *weak_self = self;
      __weak SKPuckTouch *weak_t = t;
      __weak UITouch *weak_touch = touch;
      t.timer = [NSTimer scheduledTimerWithTimeInterval:k_hold_time
                                                repeats:NO
                                                  block:^(NSTimer *timer) {
                                                    [weak_self sk_holdFired:weak_t
                                                                      touch:weak_touch];
                                                  }];
    }
  }
  [self sk_updateKeys];
}

- (void)sk_holdFired:(SKPuckTouch *)t touch:(UITouch *)touch
{
  if (t == nil || t.held) {
    return;
  }
  t.held = YES;
  const SKPuckKey key = [self sk_keyForQuadrant:t.part];
  const CGPoint p = touch ? [touch locationInView:self] :
                            CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
  if (key == SKPuckKeyQuickMenu) {
    if (_quickMenuHoldHandler) {
      _quickMenuHoldHandler(self, [self convertPoint:p toView:nil]);
    }
    return;
  }
  [SKModifiers.shared setKey:flag_for_key(key) held:YES];
  [self sk_haptic:SKHapticEventSelection at:p];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  if (_resizing) {
    /* The second finger's distance from the centre sets the size; the centre stays put. */
    for (UITouch *touch in touches) {
      if (touch == _resize_finger) {
        const CGPoint c = [self sk_shownCenter];
        const CGPoint q = [touch locationInView:self.superview];
        [self sk_resizeToScale:hypot(q.x - c.x, q.y - c.y) / _resize_d0];
      }
    }
    return;
  }
  for (UITouch *touch in touches) {
    SKPuckTouch *t = [_touches objectForKey:touch];
    if (t == nil) {
      continue;
    }
    const CGPoint p = [touch locationInView:self.superview];
    if (t.part == k_part_center) {
      if (!t.moved && hypot(p.x - t.start.x, p.y - t.start.y) > k_drag_slop) {
        t.moved = YES;
        /* -=S=- (interface, 12-09) From the drag's start: the host's placements stop now, not at
         * the lift (a placement made during the drag pulled the puck back from under the
         * finger). */
        _movedByPerson = YES;
        [self sk_haptic:SKHapticEventPickUp at:[touch locationInView:self]];
      }
      if (t.moved) {
        [self sk_setOffset:CGPointMake(t.startOffset.x + p.x - t.start.x,
                                       t.startOffset.y + p.y - t.start.y)];
      }
      continue;
    }
    if (t.held && [self sk_keyForQuadrant:t.part] == SKPuckKeyQuickMenu) {
      if (_quickMenuDragHandler) {
        _quickMenuDragHandler([touch locationInView:nil], NO);
      }
    }
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self sk_finishTouches:touches cancelled:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self sk_finishTouches:touches cancelled:YES];
}

- (void)sk_finishTouches:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled
{
  for (UITouch *touch in touches) {
    if (_resizing && (touch == _resize_finger || touch == _resize_anchor)) {
      /* Either finger lifted: the resize ends; the centre's touch neither moves nor folds. */
      SKPuckTouch *anchor_t = _resize_anchor ? [_touches objectForKey:_resize_anchor] : nil;
      if (anchor_t) {
        anchor_t.resized = YES;
      }
      [self sk_resizeEnd];
    }
    SKPuckTouch *t = [_touches objectForKey:touch];
    if (t == nil) {
      continue;
    }
    if (t.resized) {
      [_touches removeObjectForKey:touch];
      [t.timer invalidate];
      _pressed[t.part] = NO;
      continue;
    }
    [_touches removeObjectForKey:touch];
    [t.timer invalidate];
    _pressed[t.part] = NO;
    const CGPoint p = [touch locationInView:self];
    if (t.part == k_part_center) {
      if (t.moved) {
        _movedByPerson = YES;
        [self keepOnScreenAnimated:YES];
        [self sk_savePosition];
        [self sk_haptic:SKHapticEventDrop at:p];
      }
      else if (!cancelled) {
        [self setCollapsed:!_collapsed animated:YES];
      }
      continue;
    }
    const SKPuckKey key = [self sk_keyForQuadrant:t.part];
    if (key == SKPuckKeyQuickMenu) {
      if (t.held) {
        if (_quickMenuDragHandler) {
          _quickMenuDragHandler([touch locationInView:nil], YES);
        }
      }
      else if (!cancelled && _quickMenuHandler) {
        _quickMenuHandler(self);
      }
      continue;
    }
    const SKModifierFlags flag = flag_for_key(key);
    if (t.held) {
      [SKModifiers.shared setKey:flag held:NO];
      continue;
    }
    if (cancelled) {
      continue;
    }
    [self sk_tapKeyInQuadrant:t.part at:p];
  }
  [self sk_updateKeys];
}

/** Tap: latch; a second tap soon after one that turned the key on locks it. */
- (void)sk_tapKeyInQuadrant:(NSInteger)q at:(CGPoint)p
{
  const SKModifierFlags flag = flag_for_key([self sk_keyForQuadrant:q]);
  if (flag == SKModifierNone) {
    return;
  }
  SKModifiers *mods = SKModifiers.shared;
  const CFTimeInterval now = CACurrentMediaTime();
  if (now - _last_tap[q] < k_double_tap_time && _last_tap_turned_on[q]) {
    [mods lockKey:flag];
    _last_tap[q] = 0.0;
    _last_tap_turned_on[q] = NO;
  }
  else {
    [mods tapKey:flag];
    _last_tap[q] = now;
    _last_tap_turned_on[q] = (mods.latched & flag) != 0;
  }
  [self sk_haptic:SKHapticEventSelection at:p];
}

/* Collapse. */

- (void)setCollapsed:(BOOL)collapsed
{
  [self setCollapsed:collapsed animated:NO];
}

- (void)setCollapsed:(BOOL)collapsed animated:(BOOL)animated
{
  if (_collapsed == collapsed) {
    return;
  }
  _collapsed = collapsed;
  if (collapsed) {
    [self sk_releaseAccessory];
  }
  _accessoryView.userInteractionEnabled = !collapsed;
  void (^apply)(void) = ^{
    self->_keys_view.alpha = collapsed ? 0.0 : 1.0;
    self->_accessoryView.alpha = collapsed ? 0.0 : 1.0;
    [self setNeedsLayout];
    [self layoutIfNeeded];
  };
  if (animated) {
    [SKTheme animate:apply
          completion:^(BOOL finished) {
            [self keepOnScreenAnimated:YES];
          }];
  }
  else {
    apply();
    [self keepOnScreenAnimated:NO];
  }
  [self sk_updateAccessibilityValues];
  [self sk_layoutChanged];
}

/* Position. */

- (void)sk_setOffset:(CGPoint)offset
{
  _offset = offset;
  self.transform = CGAffineTransformMakeTranslation(offset.x, offset.y);
  [self sk_layoutChanged];
}

- (void)sk_layoutChanged
{
  if (_layoutChanged) {
    _layoutChanged(self);
  }
}

/** Where the puck shows, in the superview (its laid-out center plus the user's move). */
- (CGPoint)sk_visibleCenter
{
  return CGPointMake(self.center.x + _offset.x, self.center.y + _offset.y);
}

- (void)moveToCenter:(CGPoint)point animated:(BOOL)animated
{
  [self sk_setOffset:CGPointMake(point.x - self.center.x, point.y - self.center.y)];
  [self keepOnScreenAnimated:animated];
  [self sk_savePosition];
}

- (void)keepOnScreenAnimated:(BOOL)animated
{
  UIView *sv = self.superview;
  if (sv == nil || CGRectIsEmpty(sv.bounds)) {
    return;
  }
  const CGRect safe = CGRectInset(UIEdgeInsetsInsetRect(sv.bounds, sv.safeAreaInsets),
                                  k_edge_margin,
                                  k_edge_margin);
  const CGFloat r = [self sk_visibleRadius];
  const CGPoint v = [self sk_visibleCenter];
  CGPoint c = v;
  c.x = MAX(CGRectGetMinX(safe) + r, MIN(c.x, CGRectGetMaxX(safe) - r));
  c.y = MAX(CGRectGetMinY(safe) + [self sk_extentAbove], MIN(c.y, CGRectGetMaxY(safe) - r));
  if (CGPointEqualToPoint(c, v)) {
    return;
  }
  const CGPoint offset = CGPointMake(c.x - self.center.x, c.y - self.center.y);
  if (animated) {
    [SKTheme animate:^{
      [self sk_setOffset:offset];
    }
          completion:nil];
  }
  else {
    [self sk_setOffset:offset];
  }
}

- (void)sk_savePosition
{
  UIView *sv = self.superview;
  if (_positionDefaultsKey.length == 0 || sv == nil || CGRectIsEmpty(sv.bounds)) {
    return;
  }
  /* Stored as a fraction of the superview, so it survives rotation and resizing. */
  const CGPoint v = [self sk_visibleCenter];
  const CGPoint n = CGPointMake(v.x / sv.bounds.size.width, v.y / sv.bounds.size.height);
  [NSUserDefaults.standardUserDefaults setObject:NSStringFromCGPoint(n)
                                          forKey:_positionDefaultsKey];
}

- (void)sk_restorePosition
{
  UIView *sv = self.superview;
  if (sv == nil || CGRectIsEmpty(sv.bounds)) {
    return;
  }
  /* The user's size first (the position is kept inside the window with it). */
  NSString *size_key = [self sk_diameterKey];
  const double saved_size = size_key ? [NSUserDefaults.standardUserDefaults doubleForKey:size_key] : 0.0;
  if (saved_size > 0.0) {
    self.diameter = MAX(self.minimumDiameter, MIN(self.maximumDiameter, saved_size));
  }
  NSString *saved = _positionDefaultsKey.length ?
                        [NSUserDefaults.standardUserDefaults stringForKey:_positionDefaultsKey] :
                        nil;
  if (saved) {
    const CGPoint n = CGPointFromString(saved);
    [self sk_setOffset:CGPointMake(n.x * sv.bounds.size.width - self.center.x,
                                   n.y * sv.bounds.size.height - self.center.y)];
  }
  else if (self.translatesAutoresizingMaskIntoConstraints &&
           CGPointEqualToPoint(self.frame.origin, CGPointZero))
  {
    /* Not placed by the host: the prototype's place, bottom left above the asset shelf. */
    const CGRect safe = UIEdgeInsetsInsetRect(sv.bounds, sv.safeAreaInsets);
    self.center = CGPointMake(CGRectGetMinX(safe) + 24.0 + _diameter * 0.5,
                              CGRectGetMaxY(safe) - 24.0 - _diameter * 0.5);
  }
  [self keepOnScreenAnimated:NO];
}

/* The superview's size changes (rotation, split view): back to the remembered place. */

- (void)sk_stopObservingSuperview
{
  UIView *sv = _observed_superview;
  if (sv) {
    [sv removeObserver:self forKeyPath:@"bounds" context:(__bridge void *)SKPuck.class];
  }
  _observed_superview = nil;
}

- (void)observeValueForKeyPath:(NSString *)key_path
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context
{
  if (context != (__bridge void *)SKPuck.class) {
    [super observeValueForKeyPath:key_path ofObject:object change:change context:context];
    return;
  }
  const CGSize old_size = [change[NSKeyValueChangeOldKey] CGRectValue].size;
  const CGSize new_size = [change[NSKeyValueChangeNewKey] CGRectValue].size;
  if (!CGSizeEqualToSize(old_size, new_size)) {
    /* After the host's layout has placed the puck for the new size. */
    dispatch_async(dispatch_get_main_queue(), ^{
      [self sk_restorePosition];
    });
  }
}

- (void)willMoveToSuperview:(UIView *)superview
{
  [super willMoveToSuperview:superview];
  [self sk_stopObservingSuperview];
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  UIView *sv = self.superview;
  if (sv == nil) {
    return;
  }
  [sv addObserver:self
       forKeyPath:@"bounds"
          options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew
          context:(__bridge void *)SKPuck.class];
  _observed_superview = sv;
  /* After the host's first layout pass. */
  dispatch_async(dispatch_get_main_queue(), ^{
    [self sk_restorePosition];
  });
}

/* VoiceOver: each key a toggle button. */

- (void)sk_buildElements
{
  if (_elements) {
    return;
  }
  NSMutableArray<SKPuckElement *> *elements = [NSMutableArray array];
  __weak SKPuck *weak_self = self;
  for (int q = 0; q < 5; q++) {
    SKPuckElement *e = [[SKPuckElement alloc] initWithAccessibilityContainer:self];
    const NSInteger part = q;
    e.activate = ^{
      [weak_self sk_accessibilityActivatePart:part];
    };
    [elements addObject:e];
  }
  _elements = elements;
}

- (void)sk_accessibilityActivatePart:(NSInteger)part
{
  const CGPoint c = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
  if (part == k_part_center) {
    [self setCollapsed:!_collapsed animated:YES];
    return;
  }
  if ([self sk_keyForQuadrant:part] == SKPuckKeyQuickMenu) {
    if (_quickMenuHandler) {
      _quickMenuHandler(self);
    }
    return;
  }
  [self sk_tapKeyInQuadrant:part at:c];
  [self sk_updateKeys];
}

- (void)sk_updateAccessibilityValues
{
  [self sk_buildElements];
  SKModifiers *mods = SKModifiers.shared;
  NSMutableArray *visible = [NSMutableArray array];
  for (int q = 0; q < 4; q++) {
    SKPuckElement *e = _elements[q];
    const SKPuckKey key = [self sk_keyForQuadrant:q];
    const SKModifierFlags flag = flag_for_key(key);
    e.accessibilityLabel = name_for_key(key);
    if (key == SKPuckKeyQuickMenu) {
      e.accessibilityTraits = UIAccessibilityTraitButton;
      e.accessibilityValue = nil;
      e.accessibilityHint = NSLocalizedString(@"Opens Quick Favorites", nil);
      __weak SKPuck *weak_self = self;
      UIAccessibilityCustomAction *pie = [[UIAccessibilityCustomAction alloc]
           initWithName:NSLocalizedString(@"Pie menu", nil)
          actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            SKPuck *puck = weak_self;
            if (puck.quickMenuHoldHandler) {
              puck.quickMenuHoldHandler(puck,
                                        [puck convertPoint:CGPointMake(CGRectGetMidX(puck.bounds),
                                                                       CGRectGetMidY(puck.bounds))
                                                    toView:nil]);
            }
            return YES;
          }];
      e.accessibilityCustomActions = @[ pie ];
    }
    else {
      e.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton;
      NSString *value = NSLocalizedString(@"Off", nil);
      if (mods.locked & flag) {
        value = NSLocalizedString(@"Locked", nil);
      }
      else if (mods.held & flag) {
        value = NSLocalizedString(@"Held", nil);
      }
      else if (mods.latched & flag) {
        value = NSLocalizedString(@"On for the next touch", nil);
      }
      e.accessibilityValue = value;
      e.accessibilityHint = NSLocalizedString(@"Double-tap to latch for the next touch", nil);
      const BOOL locked = (mods.locked & flag) != 0;
      UIAccessibilityCustomAction *lock = [[UIAccessibilityCustomAction alloc]
           initWithName:locked ? NSLocalizedString(@"Unlock", nil) : NSLocalizedString(@"Lock",
                                                                                       nil)
          actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            if (SKModifiers.shared.locked & flag) {
              [SKModifiers.shared tapKey:flag];
            }
            else {
              [SKModifiers.shared lockKey:flag];
            }
            return YES;
          }];
      e.accessibilityCustomActions = @[ lock ];
    }
    if (!_collapsed) {
      [visible addObject:e];
    }
  }
  SKPuckElement *center = _elements[k_part_center];
  center.accessibilityLabel = NSLocalizedString(@"Puck", nil);
  center.accessibilityTraits = UIAccessibilityTraitButton;
  center.accessibilityValue = _collapsed ? NSLocalizedString(@"Shrunk", nil) : nil;
  center.accessibilityHint = _collapsed ? NSLocalizedString(@"Shows the modifier keys", nil) :
                                          NSLocalizedString(@"Shrinks the puck to a dot", nil);
  [visible insertObject:center atIndex:0];
  if (_accessoryView && !_collapsed) {
    /* (Top to bottom: the accessory over the puck first.) */
    [visible insertObject:_accessoryView atIndex:0];
  }
  self.accessibilityElements = visible;
}

- (void)sk_updateAccessibilityFrames
{
  [self sk_buildElements];
  for (int q = 0; q < 4; q++) {
    _elements[q].accessibilityFrameInContainerSpace = CGRectInset(_labels[q].frame, -6.0, -8.0);
  }
  _elements[k_part_center].accessibilityFrameInContainerSpace = _center_view.frame;
}

@end

/** \} */

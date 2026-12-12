/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKGlass.h"
#import "SKHaptics.h"
#import "SKMenus.h"
#import "SKPieMenu.h"
#import "SKPopover.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Angle of each direction in degrees (counter-clockwise from east), in `pie_dir` order. */
static const double k_dir_angle[8] = {180.0, 0.0, 270.0, 90.0, 135.0, 45.0, 225.0, 315.0};
/** A touch this far off a direction still points at it (wider than 22.5° so pies with four
 * items cover the whole circle). */
static const double k_point_tolerance = 67.5;
/** Movement that turns a tap into a drag. */
static const CGFloat k_tap_slop = 10.0;

static double angle_distance(double a, double b)
{
  double d = fmod(fabs(a - b), 360.0);
  return d > 180.0 ? 360.0 - d : d;
}

/* -------------------------------------------------------------------- */
/** \name Item capsule
 * \{ */

@interface SKPieCapsule : UIView
@property(nonatomic, strong) SKEnumItem *item;
@property(nonatomic) SKPieDirection direction;
@property(nonatomic, getter=isPointed) BOOL pointed;
- (CGSize)sk_sizeForTraits:(UITraitCollection *)traits;
@end

@implementation SKPieCapsule {
  SKGlassView *_glass;
  UIImageView *_icon;
  UILabel *_label;
  UIImageView *_more;
}

- (instancetype)initWithItem:(SKEnumItem *)item
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _item = item;
  self.userInteractionEnabled = NO; /* The pie handles touches. */
  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleOverlay shape:SKGlassShapeCapsule];
  _glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self addSubview:_glass];
  _icon = [[UIImageView alloc] init];
  _icon.contentMode = UIViewContentModeCenter;
  [_glass.contentView addSubview:_icon];
  _label = [[UILabel alloc] init];
  _label.text = item.name;
  [_glass.contentView addSubview:_label];
  if (item.children.count) {
    _more = [[UIImageView alloc] init];
    _more.contentMode = UIViewContentModeCenter;
    [_glass.contentView addSubview:_more];
  }
  self.alpha = item.enabled ? 1.0 : 0.4;
  return self;
}

- (CGFloat)sk_height:(UITraitCollection *)traits
{
  return [SKTheme controlHeightForTraits:traits] + 4.0;
}

- (CGSize)sk_sizeForTraits:(UITraitCollection *)traits
{
  const CGFloat h = [self sk_height:traits];
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  UIFont *font = [SKTheme bodyFontForTraits:traits];
  CGFloat w = [_item.name sizeWithAttributes:@{NSFontAttributeName : font}].width + h;
  if (_item.icon.length) {
    w += icon + 6.0;
  }
  if (_more) {
    w += icon * 0.8 + 4.0;
  }
  return CGSizeMake(MAX(h * 2.2, MIN(ceil(w), 240.0)), h);
}

- (void)setPointed:(BOOL)pointed
{
  if (_pointed == pointed) {
    return;
  }
  _pointed = pointed;
  [self sk_updateLook];
}

- (void)sk_updateLook
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  _glass.tint = _pointed ? SKTheme.accentFill : nil;
  UIColor *color = _pointed ? SKTheme.accentContent :
                   (_item.checked ? SKTheme.accent : SKTheme.labelPrimary);
  _label.font = [SKTheme bodyFontForTraits:traits];
  _label.textColor = color;
  _icon.image = [SKIcons icon:_item.icon size:icon];
  _icon.tintColor = color;
  _more.image = [SKIcons symbol:@"chevron.right" size:icon * 0.8];
  _more.tintColor = color;
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _glass.frame = self.bounds;
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  const CGRect b = _glass.contentView.bounds;
  CGFloat x = b.size.height * 0.5;
  CGFloat right = b.size.width - b.size.height * 0.5;
  if (_icon.image) {
    _icon.frame = CGRectMake(x, 0, icon, b.size.height);
    x += icon + 6.0;
  }
  if (_more) {
    _more.frame = CGRectMake(right - icon * 0.8, 0, icon * 0.8, b.size.height);
    right -= icon * 0.8 + 4.0;
  }
  _label.frame = CGRectMake(x, 0, MAX(0.0, right - x), b.size.height);
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  [self sk_updateLook];
}

@end

/** VoiceOver element for one item. */
@interface SKPieAccessibilityElement : UIAccessibilityElement
@property(nonatomic, copy) void (^activate)(void);
@end

@implementation SKPieAccessibilityElement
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
/** \name The pie
 * \{ */

@implementation SKPieMenu {
  NSArray<SKEnumItem *> *_items;
  NSString *_title;
  NSMutableArray *_slots; /* SKPieCapsule or NSNull, 8 entries. */
  CAShapeLayer *_ring;
  CAShapeLayer *_pointer;
  UILabel *_title_label;
  CGPoint _touch_start;
  BOOL _tracking;
  BOOL _moved;
  BOOL _picked;
  double _pointer_angle;
}

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items title:(NSString *)title
{
  if (!(self = [super initWithFrame:CGRectMake(0, 0, 400, 400)])) {
    return nil;
  }
  _items = [items copy];
  _title = [title copy];
  _pointedDirection = SKPieDirectionNone;
  self.backgroundColor = UIColor.clearColor;
  self.multipleTouchEnabled = NO;

  _ring = [CAShapeLayer layer];
  _ring.fillColor = [UIColor colorWithWhite:0.0 alpha:0.30].CGColor;
  _ring.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
  _ring.lineWidth = 5.0;
  [self.layer addSublayer:_ring];
  _pointer = [CAShapeLayer layer];
  _pointer.fillColor = UIColor.clearColor.CGColor;
  _pointer.strokeColor = SKTheme.accent.CGColor;
  _pointer.lineWidth = 5.0;
  _pointer.lineCap = kCALineCapRound;
  _pointer.hidden = YES;
  [self.layer addSublayer:_pointer];

  _title_label = [[UILabel alloc] init];
  _title_label.text = title;
  _title_label.textAlignment = NSTextAlignmentCenter;
  _title_label.numberOfLines = 2;
  _title_label.adjustsFontSizeToFitWidth = YES;
  _title_label.minimumScaleFactor = 0.7;
  _title_label.textColor = SKTheme.labelSecondary;
  _title_label.layer.shadowColor = UIColor.blackColor.CGColor;
  _title_label.layer.shadowOpacity = 0.6f;
  _title_label.layer.shadowRadius = 2.0;
  _title_label.layer.shadowOffset = CGSizeZero;
  [self addSubview:_title_label];

  _slots = [NSMutableArray array];
  NSInteger slot = 0;
  for (SKEnumItem *item in items) {
    if (slot >= 8) {
      break;
    }
    if (item.separator) {
      [_slots addObject:NSNull.null];
    }
    else {
      SKPieCapsule *capsule = [[SKPieCapsule alloc] initWithItem:item];
      capsule.direction = (SKPieDirection)slot;
      [self addSubview:capsule];
      [_slots addObject:capsule];
    }
    slot++;
  }
  while (_slots.count < 8) {
    [_slots addObject:NSNull.null];
  }
  self.accessibilityLabel = SKSpoken(title);
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  return self;
}

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(NSString *)title
                     atPoint:(CGPoint)point
                      inView:(UIView *)view
                     handler:(void (^)(SKEnumItem *))handler
{
  SKPieMenu *pie = [[SKPieMenu alloc] initWithItems:items title:title];
  pie.handler = handler;
  [pie sk_setDensity:[SKTheme densityForTraits:view.traitCollection]];
  pie.traitOverrides.preferredContentSizeCategory =
      view.traitCollection.preferredContentSizeCategory;
  __weak SKPieMenu *weak_pie = pie;
  [SKPopover presentContent:pie
              preferredSize:[pie preferredSize]
                   fromRect:CGRectMake(point.x - 1.0, point.y - 1.0, 2.0, 2.0)
                     inView:view
                    options:SKPopoverOptionNoGlass | SKPopoverOptionCentered
                  onDismiss:^(SKPopoverDismissReason reason) {
                    SKPieMenu *p = weak_pie;
                    if (p && !p->_picked && p.onCancel) {
                      p.onCancel();
                    }
                  }];
  return pie;
}

- (void)sk_traitsChanged
{
  [self setNeedsLayout];
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[self preferredSize] animated:NO];
  }
}

/* Geometry. */

- (CGFloat)sk_controlHeight
{
  return [SKTheme controlHeightForTraits:self.traitCollection];
}

- (CGFloat)sk_ringRadius
{
  return round([self sk_controlHeight] * 1.1);
}

- (CGFloat)sk_itemRadius
{
  return round([self sk_controlHeight] * 3.2 + 10.0);
}

/** A capsule's frame relative to the pie's center: the end nearest the center sits on the item
 * circle, as Blender aligns left items right and right items left. */
- (CGRect)sk_frameForSlot:(NSInteger)slot size:(CGSize)size
{
  const double a = k_dir_angle[slot] * M_PI / 180.0;
  const CGFloat r = [self sk_itemRadius];
  const CGPoint anchor = CGPointMake(r * cos(a), -r * sin(a));
  CGFloat cx = anchor.x;
  const double c = cos(a);
  if (c > 0.3) {
    cx += size.width * 0.5 - size.height * 0.5;
  }
  else if (c < -0.3) {
    cx -= size.width * 0.5 - size.height * 0.5;
  }
  return CGRectMake(cx - size.width * 0.5, anchor.y - size.height * 0.5, size.width, size.height);
}

- (CGSize)preferredSize
{
  const CGFloat ring = [self sk_ringRadius];
  CGFloat max_x = ring, max_y = ring;
  for (NSInteger s = 0; s < 8; s++) {
    SKPieCapsule *capsule = _slots[s] == NSNull.null ? nil : _slots[s];
    if (capsule == nil) {
      continue;
    }
    const CGRect f = [self sk_frameForSlot:s size:[capsule sk_sizeForTraits:self.traitCollection]];
    max_x = MAX(max_x, MAX(fabs(CGRectGetMinX(f)), fabs(CGRectGetMaxX(f))));
    max_y = MAX(max_y, MAX(fabs(CGRectGetMinY(f)), fabs(CGRectGetMaxY(f))));
  }
  const CGFloat margin = 24.0;
  return CGSizeMake(ceil(2.0 * (max_x + margin)), ceil(2.0 * (max_y + margin)));
}

- (CGPoint)sk_center
{
  return CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGPoint c = [self sk_center];
  const CGFloat ring = [self sk_ringRadius];
  _ring.frame = self.bounds;
  _ring.path = [UIBezierPath bezierPathWithArcCenter:c
                                              radius:ring
                                          startAngle:0
                                            endAngle:2.0 * M_PI
                                           clockwise:YES]
                   .CGPath;
  _pointer.frame = self.bounds;
  _title_label.font = [SKTheme smallFontForTraits:self.traitCollection];
  _title_label.frame = CGRectMake(c.x - ring * 0.8, c.y - ring * 0.6, ring * 1.6, ring * 1.2);

  NSMutableArray *elements = [NSMutableArray array];
  if (_title.length) {
    UIAccessibilityElement *title = [[UIAccessibilityElement alloc]
        initWithAccessibilityContainer:self];
    title.accessibilityLabel = SKSpoken(_title);
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    title.accessibilityFrameInContainerSpace = _title_label.frame;
    [elements addObject:title];
  }
  for (NSInteger s = 0; s < 8; s++) {
    SKPieCapsule *capsule = _slots[s] == NSNull.null ? nil : _slots[s];
    if (capsule == nil) {
      continue;
    }
    CGRect f = [self sk_frameForSlot:s size:[capsule sk_sizeForTraits:self.traitCollection]];
    capsule.frame = CGRectOffset(f, c.x, c.y);
    SKPieAccessibilityElement *e = [[SKPieAccessibilityElement alloc]
        initWithAccessibilityContainer:self];
    e.accessibilityLabel = SKSpoken(capsule.item.name);
    e.accessibilityHint = capsule.item.itemDescription;
    UIAccessibilityTraits t = UIAccessibilityTraitButton;
    if (!capsule.item.enabled) {
      t |= UIAccessibilityTraitNotEnabled;
    }
    if (capsule.item.checked) {
      t |= UIAccessibilityTraitSelected;
    }
    e.accessibilityTraits = t;
    e.accessibilityFrameInContainerSpace = capsule.frame;
    __weak SKPieMenu *weak_self = self;
    const NSInteger slot = s;
    e.activate = ^{
      [weak_self sk_pickSlot:slot haptic:YES];
    };
    [elements addObject:e];
  }
  self.accessibilityElements = elements;
}

/* Pointing. */

- (SKPieDirection)sk_directionForPoint:(CGPoint)p
{
  const CGPoint c = [self sk_center];
  const CGFloat dx = p.x - c.x, dy = p.y - c.y;
  if (hypot(dx, dy) < [self sk_ringRadius] * 0.7) {
    return SKPieDirectionNone;
  }
  double angle = atan2(-dy, dx) * 180.0 / M_PI;
  if (angle < 0.0) {
    angle += 360.0;
  }
  _pointer_angle = angle;
  NSInteger best = -1;
  double best_d = k_point_tolerance;
  for (NSInteger s = 0; s < 8; s++) {
    if (_slots[s] == NSNull.null) {
      continue;
    }
    const double d = angle_distance(angle, k_dir_angle[s]);
    if (d <= best_d) {
      best_d = d;
      best = s;
    }
  }
  return (SKPieDirection)best;
}

- (void)sk_setPointed:(SKPieDirection)dir showPointer:(BOOL)show_pointer
{
  if (show_pointer && dir != SKPieDirectionNone) {
    const CGPoint c = [self sk_center];
    const double a = -_pointer_angle * M_PI / 180.0;
    _pointer.path = [UIBezierPath bezierPathWithArcCenter:c
                                                   radius:[self sk_ringRadius]
                                               startAngle:a - 0.38
                                                 endAngle:a + 0.38
                                                clockwise:YES]
                        .CGPath;
    _pointer.strokeColor = SKTheme.accent.CGColor;
    _pointer.hidden = NO;
  }
  else {
    _pointer.hidden = YES;
  }
  if (dir == _pointedDirection) {
    return;
  }
  _pointedDirection = dir;
  for (NSInteger s = 0; s < 8; s++) {
    SKPieCapsule *capsule = _slots[s] == NSNull.null ? nil : _slots[s];
    capsule.pointed = (s == dir);
  }
  if (dir != SKPieDirectionNone) {
    SKPieCapsule *capsule = _slots[dir];
    [SKHaptics play:SKHapticEventSelection
             inView:self
                 at:CGPointMake(CGRectGetMidX(capsule.frame), CGRectGetMidY(capsule.frame))];
  }
}

- (void)sk_pointAt:(CGPoint)p
{
  [self sk_setPointed:[self sk_directionForPoint:p] showPointer:YES];
}

- (void)sk_pickSlot:(NSInteger)slot haptic:(BOOL)haptic
{
  if (slot < 0 || slot >= 8 || _slots[slot] == NSNull.null || _picked) {
    return;
  }
  SKPieCapsule *capsule = _slots[slot];
  SKEnumItem *item = capsule.item;
  if (!item.enabled) {
    [SKHaptics play:SKHapticEventError
             inView:self
                 at:CGPointMake(CGRectGetMidX(capsule.frame), CGRectGetMidY(capsule.frame))];
    return;
  }
  if (haptic) {
    [SKHaptics play:SKHapticEventSelection
             inView:self
                 at:CGPointMake(CGRectGetMidX(capsule.frame), CGRectGetMidY(capsule.frame))];
  }
  _picked = YES;
  void (^handler)(SKEnumItem *) = _handler;
  if (item.children.count) {
    /* A submenu: replaces the pie (one overlay at a time). */
    UIView *host = self.superview;
    const CGRect rect = [host convertRect:capsule.frame fromView:self];
    [SKMenuPopover presentItems:item.children
                          title:item.name
                       fromRect:rect
                         inView:host
                        handler:^(SKEnumItem *sub) {
                          if (handler) {
                            handler(sub);
                          }
                        }];
    return;
  }
  [SKPopover dismissCurrentAnimated:YES];
  if (handler) {
    handler(item);
  }
}

- (void)sk_cancel
{
  if (SKPopover.currentContent == self) {
    [SKPopover dismissCurrentAnimated:YES];
  }
}

/* Touches. */

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  const CGPoint p = [touches.anyObject locationInView:self];
  _touch_start = p;
  _tracking = YES;
  _moved = NO;
  [self sk_pointAt:p];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  const CGPoint p = [touches.anyObject locationInView:self];
  if (hypot(p.x - _touch_start.x, p.y - _touch_start.y) > k_tap_slop) {
    _moved = YES;
  }
  [self sk_pointAt:p];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self sk_releaseAt:[touches.anyObject locationInView:self]];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  _tracking = NO;
  [self sk_setPointed:SKPieDirectionNone showPointer:NO];
}

- (void)sk_releaseAt:(CGPoint)p
{
  _tracking = NO;
  const SKPieDirection dir = [self sk_directionForPoint:p];
  if (_moved) {
    /* Press-drag-release: the pointed item, or stay open when released in the center. */
    if (dir != SKPieDirectionNone) {
      [self sk_pickSlot:dir haptic:NO];
    }
    return;
  }
  /* A tap: on an item picks it (44 pt tall hit area), in the center closes, in a direction
   * picks that direction's item, far outside closes. */
  for (NSInteger s = 0; s < 8; s++) {
    SKPieCapsule *capsule = _slots[s] == NSNull.null ? nil : _slots[s];
    if (capsule == nil) {
      continue;
    }
    const CGFloat dy = MAX(0.0, (SKTheme.minimumHitSize - capsule.frame.size.height) * 0.5);
    if (CGRectContainsPoint(CGRectInset(capsule.frame, -4.0, -dy), p)) {
      [self sk_pickSlot:s haptic:(_pointedDirection != s)];
      return;
    }
  }
  const CGPoint c = [self sk_center];
  const CGFloat dist = hypot(p.x - c.x, p.y - c.y);
  if (dir == SKPieDirectionNone || dist > [self sk_itemRadius] + 90.0) {
    [self sk_cancel];
    return;
  }
  [self sk_pickSlot:dir haptic:NO];
}

- (void)trackPointInWindow:(CGPoint)point
{
  const CGPoint p = [self convertPoint:point fromView:nil];
  if (!_tracking) {
    _tracking = YES;
    _touch_start = [self sk_center];
  }
  if (hypot(p.x - _touch_start.x, p.y - _touch_start.y) > k_tap_slop) {
    _moved = YES;
  }
  [self sk_pointAt:p];
}

- (void)releaseAtPointInWindow:(CGPoint)point
{
  if (!_tracking) {
    return;
  }
  const CGPoint p = [self convertPoint:point fromView:nil];
  _tracking = NO;
  const SKPieDirection dir = [self sk_directionForPoint:p];
  if (_moved && dir != SKPieDirectionNone) {
    [self sk_pickSlot:dir haptic:NO];
  }
  /* Released in the center: the pie stays open for a tap (click-click). */
}

/* Keyboard. */

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  for (UIPress *press in presses) {
    UIKey *key = press.key;
    if (key == nil) {
      continue;
    }
    SKPieDirection dir = SKPieDirectionNone;
    switch (key.keyCode) {
      case UIKeyboardHIDUsageKeyboardUpArrow:
        dir = SKPieDirectionN;
        break;
      case UIKeyboardHIDUsageKeyboardDownArrow:
        dir = SKPieDirectionS;
        break;
      case UIKeyboardHIDUsageKeyboardLeftArrow:
        dir = SKPieDirectionW;
        break;
      case UIKeyboardHIDUsageKeyboardRightArrow:
        dir = SKPieDirectionE;
        break;
      case UIKeyboardHIDUsageKeyboardReturnOrEnter:
      case UIKeyboardHIDUsageKeypadEnter:
      case UIKeyboardHIDUsageKeyboardSpacebar:
        if (_pointedDirection != SKPieDirectionNone) {
          [self sk_pickSlot:_pointedDirection haptic:NO];
        }
        return;
      default:
        break;
    }
    if (dir == SKPieDirectionNone) {
      /* Blender's number-pad layout. */
      static const SKPieDirection digits[10] = {SKPieDirectionNone,
                                                SKPieDirectionSW,
                                                SKPieDirectionS,
                                                SKPieDirectionSE,
                                                SKPieDirectionW,
                                                SKPieDirectionNone,
                                                SKPieDirectionE,
                                                SKPieDirectionNW,
                                                SKPieDirectionN,
                                                SKPieDirectionNE};
      NSString *chars = key.charactersIgnoringModifiers;
      if (chars.length == 1) {
        const unichar ch = [chars characterAtIndex:0];
        if (ch >= '1' && ch <= '9') {
          const SKPieDirection d = digits[ch - '0'];
          if (d != SKPieDirectionNone) {
            [self sk_pickSlot:d haptic:YES];
          }
          return;
        }
      }
      [super pressesBegan:presses withEvent:event];
      return;
    }
    if (_slots[dir] != NSNull.null) {
      _pointer_angle = k_dir_angle[dir];
      [self sk_setPointed:dir showPointer:YES];
    }
    return;
  }
  [super pressesBegan:presses withEvent:event];
}

@end

/** \} */

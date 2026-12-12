/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Shared helpers
 * \{ */

UIBezierPath *SKFieldPath(CGRect rect, UIRectCorner corners)
{
  const CGFloat r = MIN(SKTheme.fieldCornerRadius, MIN(rect.size.width, rect.size.height) * 0.5);
  if (corners == UIRectCornerAllCorners) {
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:r];
    return path;
  }
  return [UIBezierPath bezierPathWithRoundedRect:rect
                               byRoundingCorners:corners
                                     cornerRadii:CGSizeMake(r, r)];
}

void SKDrawFieldBackground(CGRect rect, UIRectCorner corners, UIColor *fill)
{
  UIBezierPath *path = SKFieldPath(rect, corners);
  [fill setFill];
  [path fill];
  if (SKTheme.increaseContrast) {
    UIBezierPath *border = SKFieldPath(CGRectInset(rect, 0.5, 0.5), corners);
    border.lineWidth = 1.0;
    [[UIColor colorWithWhite:1.0 alpha:0.45] setStroke];
    [border stroke];
  }
}

UIColor *SKTextColorOnColor(UIColor *background)
{
  CGFloat r = 0.0, g = 0.0, b = 0.0, a = 0.0;
  if (![background getRed:&r green:&g blue:&b alpha:&a]) {
    CGFloat w = 0.0;
    if ([background getWhite:&w alpha:&a]) {
      r = g = b = w;
    }
  }
  /* Relative luminance (Rec. 709 weights on the sRGB values, close enough for a choice of two). */
  const CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  return (lum * a > 0.6) ? UIColor.blackColor : UIColor.whiteColor;
}

SKModifierFlags SKModifiersForGesture(UIGestureRecognizer *gesture)
{
  SKModifierFlags flags = SKModifiers.shared.active;
  if (SKModifiers.shared.fingerCount >= 2) {
    flags |= SKModifierShift; /* G2: a second finger resting while dragging. */
  }
  if (gesture) {
    const UIKeyModifierFlags hw = gesture.modifierFlags;
    if (hw & UIKeyModifierShift) {
      flags |= SKModifierShift;
    }
    if (hw & UIKeyModifierControl) {
      flags |= SKModifierCtrl;
    }
    if (hw & UIKeyModifierAlternate) {
      flags |= SKModifierAlt;
    }
    if (hw & UIKeyModifierCommand) {
      flags |= SKModifierCmd;
    }
  }
  return flags;
}

void SKDismissContextMenus(UIView *view)
{
  for (id<UIInteraction> interaction in view.interactions) {
    if ([(NSObject *)interaction isKindOfClass:UIContextMenuInteraction.class]) {
      [(UIContextMenuInteraction *)interaction dismissMenu];
    }
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Scroll view
 * \{ */

@implementation SKScrollView

/** At rest the list shows its content as far as it goes. UIKit keeps a scroll view's offset when
 * its content gets shorter (a card deleted, a section folded, another tab's rows put in), until
 * a finger next moves it: scrolled 700 pt down a list that had become 90 pt long, a panel showed
 * nothing at all (11-29: the Modifiers tab chosen from far down the Object tab came up empty).
 * Not while a finger has it or it is coasting or bouncing back: those are the scroll view's. */
- (void)sk_restWithinContent
{
  if (self.tracking || self.dragging || self.decelerating) {
    return;
  }
  const UIEdgeInsets inset = self.adjustedContentInset;
  const CGSize content = self.contentSize;
  const CGSize room = self.bounds.size;
  if (room.width < 1.0 || room.height < 1.0) {
    return;
  }
  const CGFloat max_x = MAX(-inset.left, content.width - room.width + inset.right);
  const CGFloat max_y = MAX(-inset.top, content.height - room.height + inset.bottom);
  const CGPoint at = self.contentOffset;
  if (at.x > max_x + 0.5 || at.y > max_y + 0.5) {
    self.contentOffset = CGPointMake(MIN(at.x, max_x), MIN(at.y, max_y));
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self sk_restWithinContent];
}

- (void)setContentSize:(CGSize)contentSize
{
  [super setContentSize:contentSize];
  [self sk_restWithinContent];
}

/** -=S=- (12-09, the user: the Color section's wheel and value bar "scrolls the whole bar ...
 * very erratic"): a drag that began on a control that claims its touches (#SKTouchClaiming) is
 * the control's from touch-down: the scroll's pan does not begin for it, also when the finger
 * moves at once (before the scroll view hands the touch to the control at all). A drag that
 * began anywhere else scrolls as before. */
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture == self.panGestureRecognizer) {
    UIPanGestureRecognizer *pan = self.panGestureRecognizer;
    const CGPoint now = [pan locationInView:self];
    const CGPoint moved = [pan translationInView:self];
    const CGPoint start = CGPointMake(now.x - moved.x, now.y - moved.y);
    for (UIView *v = [self hitTest:start withEvent:nil]; v && v != self; v = v.superview) {
      if (![v conformsToProtocol:@protocol(SKTouchClaiming)]) {
        continue;
      }
      id<SKTouchClaiming> claimer = (id<SKTouchClaiming>)v;
      if (![claimer sk_claimsTouchesFromScrollView]) {
        break;
      }
      if ([claimer respondsToSelector:@selector(sk_claimsTouchAtPoint:)] &&
          ![claimer sk_claimsTouchAtPoint:[self convertPoint:start toView:v]])
      {
        break;
      }
      return NO;
    }
  }
  return [super gestureRecognizerShouldBegin:gesture];
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view
{
  for (UIView *v = view; v && v != self; v = v.superview) {
    if ([v conformsToProtocol:@protocol(SKTouchClaiming)] &&
        [(id<SKTouchClaiming>)v sk_claimsTouchesFromScrollView])
    {
      return NO;
    }
  }
  return YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Separators
 * \{ */

@implementation SKSeparator

+ (instancetype)separatorWithKind:(SKSeparatorKind)kind axis:(UILayoutConstraintAxis)axis
{
  SKSeparator *sep = [[SKSeparator alloc] initWithFrame:CGRectZero];
  sep.kind = kind;
  sep.axis = axis;
  return sep;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.isAccessibilityElement = NO;
  self.accessibilityElementsHidden = YES;
  self.userInteractionEnabled = NO;
  self.contentMode = UIViewContentModeRedraw;
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_updatePriorities];
  return self;
}

- (void)sk_traitsChanged
{
  [self invalidateIntrinsicContentSize];
  [self setNeedsDisplay];
}

- (void)sk_updatePriorities
{
  const UILayoutPriority along = (_kind == SKSeparatorKindFlexible) ? 1.0 :
                                                                      UILayoutPriorityRequired;
  [self setContentHuggingPriority:along forAxis:_axis];
  [self setContentCompressionResistancePriority:(_kind == SKSeparatorKindFlexible) ?
                                                    1.0 :
                                                    UILayoutPriorityDefaultHigh
                                        forAxis:_axis];
}

- (void)setKind:(SKSeparatorKind)kind
{
  _kind = kind;
  [self sk_updatePriorities];
  [self sk_traitsChanged];
}

- (void)setAxis:(UILayoutConstraintAxis)axis
{
  _axis = axis;
  [self sk_updatePriorities];
  [self sk_traitsChanged];
}

- (void)setLength:(CGFloat)length
{
  _length = length;
  [self sk_traitsChanged];
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat scale = [SKTheme scaleForTraits:traits];
  const CGFloat pad = [SKTheme paddingForDensity:[SKTheme densityForTraits:traits]];
  CGFloat extent = UIViewNoIntrinsicMetric;
  switch (_kind) {
    case SKSeparatorKindSpace:
      extent = round(((_length > 0.0) ? _length : pad) * scale);
      break;
    case SKSeparatorKindLine:
      extent = round(pad * scale);
      break;
    case SKSeparatorKindFlexible:
      extent = UIViewNoIntrinsicMetric;
      break;
  }
  return (_axis == UILayoutConstraintAxisHorizontal) ?
             CGSizeMake(extent, UIViewNoIntrinsicMetric) :
             CGSizeMake(UIViewNoIntrinsicMetric, extent);
}

- (void)drawRect:(CGRect)rect
{
  if (_kind != SKSeparatorKindLine) {
    return;
  }
  const CGFloat px = 1.0 / MAX(1.0, self.traitCollection.displayScale);
  const CGRect b = self.bounds;
  CGRect line;
  if (_axis == UILayoutConstraintAxisHorizontal) {
    /* A vertical line between items of a row, inset like a menu bar divider. */
    const CGFloat inset = b.size.height * 0.2;
    line = CGRectMake(round(CGRectGetMidX(b)), inset, px, b.size.height - 2.0 * inset);
  }
  else {
    line = CGRectMake(0.0, round(CGRectGetMidY(b)), b.size.width, px);
  }
  [SKTheme.separator setFill];
  UIRectFill(line);
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Grip
 * \{ */

@implementation SKGrip {
  CGFloat _start_y;
  CGFloat _last_y;
  BOOL _moved;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityLabel = NSLocalizedString(@"Resize list", nil);
  self.accessibilityTraits = UIAccessibilityTraitAdjustable;
  [self setContentHuggingPriority:UILayoutPriorityDefaultLow
                          forAxis:UILayoutConstraintAxisHorizontal];
  return self;
}

- (BOOL)sk_claimsTouchesFromScrollView
{
  return YES;
}

- (void)setStyle:(SKGripStyle)style
{
  _style = style;
  if (style == SKGripStyleCorner &&
      [self.accessibilityLabel isEqualToString:NSLocalizedString(@"Resize list", nil)])
  {
    self.accessibilityLabel = NSLocalizedString(@"Resize text box", nil);
  }
  [self sk_traitsDidChange];
}

- (CGSize)intrinsicContentSize
{
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  if (_style == SKGripStyleCorner) {
    return CGSizeMake(round(16.0 * scale), round(16.0 * scale));
  }
  return CGSizeMake(UIViewNoIntrinsicMetric, round(12.0 * scale));
}

- (void)drawRect:(CGRect)rect
{
  const CGRect b = self.bounds;
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  UIColor *color = (_dragging || self.highlighted) ? SKTheme.labelSecondary :
                                                     SKTheme.labelTertiary;
  color = [color colorWithAlphaComponent:CGColorGetAlpha(color.CGColor) * self.sk_contentAlpha];
  [color set];
  if (_style == SKGripStyleCorner) {
    /* Three diagonal strokes in the corner, like a window's resize corner. */
    const CGFloat s = MIN(b.size.width, b.size.height);
    UIBezierPath *path = [UIBezierPath bezierPath];
    path.lineWidth = 1.5 * scale;
    path.lineCapStyle = kCGLineCapRound;
    for (int i = 1; i <= 3; i++) {
      const CGFloat d = s * (CGFloat)i / 3.6;
      [path moveToPoint:CGPointMake(CGRectGetMaxX(b) - d, CGRectGetMaxY(b) - 2.0 * scale)];
      [path addLineToPoint:CGPointMake(CGRectGetMaxX(b) - 2.0 * scale, CGRectGetMaxY(b) - d)];
    }
    [path stroke];
    return;
  }
  const CGFloat w = round(36.0 * scale);
  const CGFloat h = MAX(3.0, round(4.0 * scale));
  const CGRect bar = CGRectMake(
      round(CGRectGetMidX(b) - w * 0.5), round(CGRectGetMidY(b) - h * 0.5), w, h);
  [[UIBezierPath bezierPathWithRoundedRect:bar cornerRadius:h * 0.5] fill];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  /* Window coordinates: the grip moves while the list it resizes grows. */
  _start_y = _last_y = [touch locationInView:nil].y;
  _moved = NO;
  _delta = 0.0;
  _translation = 0.0;
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGFloat y = [touch locationInView:nil].y;
  if (!_moved) {
    if (fabs(y - _start_y) < 3.0) {
      return YES;
    }
    _moved = YES;
    _dragging = YES;
    _last_y = y;
    [self sk_playHaptic:SKHapticEventPickUp];
    [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
    [self setNeedsDisplay];
  }
  _delta = y - _last_y;
  _translation += _delta;
  _last_y = y;
  if (_delta != 0.0) {
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_moved) {
    _dragging = NO;
    [self sk_playHaptic:SKHapticEventDrop];
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
    [self setNeedsDisplay];
  }
  _moved = NO;
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  if (_moved) {
    /* Undo the whole drag in one step so the host is back where it started. */
    _delta = -_translation;
    _translation = 0.0;
    _dragging = NO;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
    [self setNeedsDisplay];
  }
  _moved = NO;
}

- (void)sk_accessibilityStep:(CGFloat)sign
{
  _delta = sign * [SKTheme rowHeightForTraits:self.traitCollection];
  _translation = _delta;
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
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

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Progress
 * \{ */

@implementation SKProgressView {
  CAShapeLayer *_track;
  CAShapeLayer *_fill;
  UILabel *_label_view;
}

- (instancetype)initWithStyle:(SKProgressStyle)style
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _style = style;
  _progressColor = SKTheme.highlight; /* (-=S=- 12-09: the lit row's blue, not the yellow.) */
  self.backgroundColor = UIColor.clearColor;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;

  _track = [CAShapeLayer layer];
  _track.fillColor = nil;
  _track.lineCap = kCALineCapRound;
  [self.layer addSublayer:_track];
  _fill = [CAShapeLayer layer];
  _fill.fillColor = nil;
  _fill.lineCap = kCALineCapRound;
  _fill.strokeEnd = 0.0;
  [self.layer addSublayer:_fill];

  _label_view = [[UILabel alloc] init];
  _label_view.textColor = SKTheme.labelSecondary;
  _label_view.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:_label_view];

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_restartAnimations)
                                             name:UIAccessibilityReduceMotionStatusDidChangeNotification
                                           object:nil];
  [self sk_traitsChanged];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithStyle:SKProgressStyleBar];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
  return [self initWithStyle:SKProgressStyleBar];
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)sk_traitsChanged
{
  _label_view.font = [SKTheme smallFontForTraits:self.traitCollection];
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

- (void)setStyle:(SKProgressStyle)style
{
  _style = style;
  [self sk_traitsChanged];
  [self sk_restartAnimations];
}

- (void)setProgress:(double)progress
{
  _progress = isfinite(progress) ? MAX(0.0, MIN(1.0, progress)) : 0.0;
  if (!_indeterminate) {
    _fill.strokeEnd = (CGFloat)_progress;
  }
  [self sk_updateAccessibility];
}

- (void)setIndeterminate:(BOOL)indeterminate
{
  if (_indeterminate == indeterminate) {
    return;
  }
  _indeterminate = indeterminate;
  [self sk_restartAnimations];
  [self sk_updateAccessibility];
}

- (void)setLabel:(NSString *)label
{
  _label = [label copy];
  _label_view.text = label;
  [self sk_updateAccessibility];
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

- (void)setProgressColor:(UIColor *)progressColor
{
  _progressColor = progressColor ? [progressColor copy] : SKTheme.highlight;
  [self setNeedsLayout];
}

- (void)sk_updateAccessibility
{
  self.accessibilityLabel = _label.length ? _label : NSLocalizedString(@"Progress", nil);
  if (_indeterminate) {
    self.accessibilityValue = NSLocalizedString(@"In progress", nil);
  }
  else {
    self.accessibilityValue = [NSNumberFormatter
        localizedStringFromNumber:@(_progress)
                      numberStyle:NSNumberFormatterPercentStyle];
  }
}

- (CGFloat)sk_indicatorExtent
{
  /* Ring diameter, or bar thickness. */
  UITraitCollection *traits = self.traitCollection;
  if (_style == SKProgressStyleRing) {
    return [SKTheme iconSizeForTraits:traits];
  }
  return MAX(3.0, round(4.0 * [SKTheme scaleForTraits:traits]));
}

- (CGSize)intrinsicContentSize
{
  const CGFloat ind = [self sk_indicatorExtent];
  const CGSize text = _label.length ? [_label_view intrinsicContentSize] : CGSizeZero;
  const CGFloat gap = _label.length ? round(8.0 * [SKTheme scaleForTraits:self.traitCollection]) :
                                      0.0;
  const CGFloat h = MAX(ind, text.height);
  if (_style == SKProgressStyleRing) {
    return CGSizeMake(ind + gap + text.width, h);
  }
  return CGSizeMake(UIViewNoIntrinsicMetric, h);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat ind = [self sk_indicatorExtent];
  const CGFloat gap = _label.length ? round(8.0 * [SKTheme scaleForTraits:self.traitCollection]) :
                                      0.0;
  const CGSize text = _label.length ? [_label_view intrinsicContentSize] : CGSizeZero;

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _track.strokeColor = SKTheme.fieldFillActive.CGColor;
  _fill.strokeColor = _progressColor.CGColor;
  if (_style == SKProgressStyleRing) {
    const CGFloat lw = MAX(2.0, round(ind * 0.18));
    const CGRect ring = CGRectMake(0.0, round((b.size.height - ind) * 0.5), ind, ind);
    UIBezierPath *path = [UIBezierPath
        bezierPathWithArcCenter:CGPointMake(ind * 0.5, ind * 0.5)
                         radius:(ind - lw) * 0.5
                     startAngle:-M_PI_2
                       endAngle:-M_PI_2 + 2.0 * M_PI
                      clockwise:YES];
    for (CAShapeLayer *layer in @[ _track, _fill ]) {
      layer.frame = ring;
      layer.path = path.CGPath;
      layer.lineWidth = lw;
    }
    _label_view.frame = CGRectMake(ind + gap,
                                   round((b.size.height - text.height) * 0.5),
                                   MAX(0.0, b.size.width - ind - gap),
                                   text.height);
  }
  else {
    const CGFloat label_w = MIN(text.width, b.size.width * 0.5);
    const CGFloat bar_w = MAX(0.0, b.size.width - (label_w > 0.0 ? label_w + gap : 0.0));
    const CGRect bar = CGRectMake(0.0, round((b.size.height - ind) * 0.5), bar_w, ind);
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(ind * 0.5, ind * 0.5)];
    [path addLineToPoint:CGPointMake(MAX(ind * 0.5, bar_w - ind * 0.5), ind * 0.5)];
    for (CAShapeLayer *layer in @[ _track, _fill ]) {
      layer.frame = bar;
      layer.path = path.CGPath;
      layer.lineWidth = ind;
    }
    _label_view.frame = CGRectMake(
        bar_w + gap, round((b.size.height - text.height) * 0.5), label_w, text.height);
  }
  [CATransaction commit];
  _label_view.alpha = _label.length ? 1.0 : 0.0;
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  [self sk_restartAnimations];
}

- (void)sk_restartAnimations
{
  [_fill removeAllAnimations];
  _fill.opacity = 1.0f;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _fill.transform = CATransform3DIdentity;
  if (!_indeterminate) {
    _fill.strokeStart = 0.0;
    _fill.strokeEnd = (CGFloat)_progress;
    [CATransaction commit];
    return;
  }
  [CATransaction commit];
  if (self.window == nil) {
    return;
  }

  if (SKTheme.reduceMotion) {
    /* No travel: a slow pulse of a full track. */
    _fill.strokeStart = 0.0;
    _fill.strokeEnd = 1.0;
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.35;
    pulse.duration = 1.0;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [_fill addAnimation:pulse forKey:@"sk_indeterminate"];
    return;
  }

  if (_style == SKProgressStyleRing) {
    _fill.strokeStart = 0.0;
    _fill.strokeEnd = 0.28;
    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.fromValue = @0.0;
    spin.toValue = @(2.0 * M_PI);
    spin.duration = 0.9;
    spin.repeatCount = HUGE_VALF;
    [_fill addAnimation:spin forKey:@"sk_indeterminate"];
    return;
  }

  /* A segment that runs along the bar, the tail following the head. */
  _fill.strokeStart = 0.0;
  _fill.strokeEnd = 0.0;
  CABasicAnimation *head = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
  head.fromValue = @0.0;
  head.toValue = @1.0;
  head.duration = 1.0;
  head.timingFunction = [CAMediaTimingFunction
      functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
  head.fillMode = kCAFillModeBoth;
  CABasicAnimation *tail = [CABasicAnimation animationWithKeyPath:@"strokeStart"];
  tail.fromValue = @0.0;
  tail.toValue = @1.0;
  tail.beginTime = 0.4;
  tail.duration = 1.0;
  tail.timingFunction = head.timingFunction;
  tail.fillMode = kCAFillModeBoth;
  CAAnimationGroup *group = [CAAnimationGroup animation];
  group.animations = @[ head, tail ];
  group.duration = 1.4;
  group.repeatCount = HUGE_VALF;
  [_fill addAnimation:group forKey:@"sk_indeterminate"];
}

@end

/** \} */

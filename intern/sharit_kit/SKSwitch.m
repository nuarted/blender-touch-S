/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKSwitch.h"

#import "SKItems.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** -=S=- (12-09) A switch that is on: the full blue on the dark interface; over the light
 * canvas r3's orange fill, unchanged (it follows the canvas's trait). */
static UIColor *switch_on_fill(void)
{
  static UIColor *color = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      /* (Over a light canvas the same, the user 12-09: the 2D view as modeling.) */
      return [SKTheme.highlight resolvedColorWithTraitCollection:traits];
    }];
  });
  return color;
}

@implementation SKSwitch {
  UILabel *_label_view;
  UIView *_track;
  UIView *_knob;
  UIView *_dash; /* Mixed: a dash on the centered knob. */
  UIImageView *_check_view;
  CGPoint _touch_start;
  BOOL _knob_dragging;
  BOOL _knob_side_on; /* While sliding the knob: the side it is on. */
  /** The label's lines at the width it last had: 1, or 2 when it doesn't fit on one (HIG: labels
   * whole, never cut off; the row grows for the second line). */
  NSInteger _label_lines;
}

+ (instancetype)switchWithLabel:(NSString *)label style:(SKCheckStyle)style
{
  SKSwitch *sw = [[SKSwitch alloc] initWithFrame:CGRectZero];
  sw.style = style;
  sw.label = label;
  return sw;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;

  _label_view = [[UILabel alloc] init];
  _label_view.lineBreakMode = NSLineBreakByWordWrapping;
  _label_view.numberOfLines = 2; /* Words wrap to a second line before anything is cut off. */
  _label_view.userInteractionEnabled = NO;
  _label_lines = 1;
  [self addSubview:_label_view];

  _track = [[UIView alloc] init];
  _track.userInteractionEnabled = NO;
  [self addSubview:_track];

  _knob = [[UIView alloc] init];
  _knob.userInteractionEnabled = NO;
  _knob.backgroundColor = UIColor.whiteColor;
  _knob.layer.shadowColor = UIColor.blackColor.CGColor;
  _knob.layer.shadowOpacity = 0.25f;
  _knob.layer.shadowRadius = 2.0;
  _knob.layer.shadowOffset = CGSizeMake(0.0, 1.0);
  [self addSubview:_knob];

  _dash = [[UIView alloc] init];
  _dash.userInteractionEnabled = NO;
  _dash.backgroundColor = UIColor.darkGrayColor;
  [_knob addSubview:_dash];

  _check_view = [[UIImageView alloc] init];
  _check_view.contentMode = UIViewContentModeCenter;
  _check_view.userInteractionEnabled = NO;
  [self addSubview:_check_view];

  self.dragToggleEnabled = YES;
  [self sk_traitsDidChange];
  return self;
}

/* -------------------------------------------------------------------- */
/* Properties. */

- (BOOL)isOn
{
  return _value != _inverted;
}

- (void)setValue:(BOOL)value
{
  [self setValue:value animated:NO];
}

- (void)setValue:(BOOL)value animated:(BOOL)animated
{
  if (_value == value) {
    return;
  }
  _value = value;
  [self sk_stateChangedAnimated:animated];
}

- (void)setInverted:(BOOL)inverted
{
  _inverted = inverted;
  [self sk_stateChangedAnimated:NO];
}

- (void)setStyle:(SKCheckStyle)style
{
  _style = style;
  [self sk_traitsDidChange];
}

- (void)setLabel:(NSString *)label
{
  _label = [label copy];
  _label_view.text = label;
  [self sk_traitsDidChange];
}

- (void)setDragToggleEnabled:(BOOL)dragToggleEnabled
{
  _dragToggleEnabled = dragToggleEnabled;
  if (dragToggleEnabled) {
    [SKDragToggle installOnControl:self];
  }
  else {
    [SKDragToggle uninstallFromControl:self];
  }
}

- (void)setHighlighted:(BOOL)highlighted
{
  const BOOL changed = (highlighted != self.highlighted);
  [super setHighlighted:highlighted];
  if (changed) {
    [self sk_stateChangedAnimated:YES];
  }
}

- (BOOL)sk_isMixed
{
  return (self.propertyState & SKPropertyStateIndeterminate) != 0;
}

/* -------------------------------------------------------------------- */
/* Measuring. */

- (CGSize)sk_trackSize
{
  /* iPadOS 26 proportions (63 × 28 at Balanced), following density and pinch scale. */
  const CGFloat h = round([SKTheme iconSizeForTraits:self.traitCollection] * 1.75);
  return CGSizeMake(round(h * 2.25), h);
}

- (CGFloat)sk_gap
{
  return round(8.0 * [SKTheme scaleForTraits:self.traitCollection]);
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat control_h = [SKTheme controlHeightForTraits:traits];
  const CGFloat label_w = _label.length ? ceil([_label_view intrinsicContentSize].width) : 0.0;
  /* Two lines of label: their height and the row's usual padding. */
  const CGFloat label_h = (_label.length && _label_lines > 1) ?
                              ceil(_label_view.font.lineHeight) * 2.0 + 8.0 :
                              0.0;
  if (_style == SKCheckStyleCheckmark) {
    const CGFloat icon = [SKTheme iconSizeForTraits:traits];
    return CGSizeMake(icon + (label_w > 0.0 ? [self sk_gap] + label_w : 0.0),
                      MAX(control_h, label_h));
  }
  const CGSize track = [self sk_trackSize];
  return CGSizeMake(track.width + (label_w > 0.0 ? [self sk_gap] + label_w : 0.0),
                    MAX(MAX(control_h, track.height), label_h));
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  _label_view.font = [SKTheme bodyFontForTraits:traits];
  _track.hidden = _knob.hidden = (_style != SKCheckStyleSwitch);
  _check_view.hidden = (_style != SKCheckStyleCheckmark);
  [self sk_stateChangedAnimated:NO];
}

/* -------------------------------------------------------------------- */
/* Appearance. */

- (void)sk_stateChangedAnimated:(BOOL)animated
{
  [self sk_updateColors];
  [self sk_updateAccessibility];
  if (animated && self.window) {
    [SKTheme animate:^{
      [self sk_updateColors];
      [self setNeedsLayout];
      [self layoutIfNeeded];
    }
          completion:nil];
  }
  else {
    [self setNeedsLayout];
  }
}

- (BOOL)sk_shownOn
{
  return _knob_dragging ? _knob_side_on : self.on;
}

- (void)sk_updateColors
{
  const CGFloat alpha = self.sk_contentAlpha;
  UIColor *tint = self.stateTint;
  const BOOL on = [self sk_shownOn];
  const BOOL mixed = [self sk_isMixed] && !_knob_dragging;

  _label_view.textColor = SKTheme.labelPrimary;
  _label_view.alpha = alpha;

  UIColor *track;
  if (mixed) {
    track = [(tint ?: SKTheme.highlight) colorWithAlphaComponent:0.5];
  }
  else if (tint) {
    track = on ? tint : [tint colorWithAlphaComponent:0.45];
  }
  else {
    /* -=S=- (12-09): on, the full blue as Apple's switch, on the dark interface (the lit glass's 0.26 is 1.15:1 against
     * the off track; this is 2.43:1, 3.13:1 with Increase Contrast), with the knob's place. */
    track = on ? switch_on_fill() : SKTheme.fieldFillActive;
  }
  _track.backgroundColor = track;
  _track.alpha = alpha;
  _knob.alpha = alpha;
  _dash.hidden = !mixed;
  if (SKTheme.increaseContrast) {
    _track.layer.borderWidth = 1.0;
    _track.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
  }
  else {
    _track.layer.borderWidth = 0.0;
  }

  if (_style == SKCheckStyleCheckmark) {
    const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
    NSString *name = mixed ? @"minus" : @"checkmark";
    _check_view.image = [SKIcons symbol:name size:icon];
    _check_view.tintColor = tint ?: SKTheme.accent;
    _check_view.alpha = (mixed || on) ? alpha : 0.0;
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat gap = [self sk_gap];

  if (_style == SKCheckStyleCheckmark) {
    const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
    _check_view.frame = CGRectMake(0.0, round((b.size.height - icon) * 0.5), icon, icon);
    const CGFloat avail = MAX(0.0, b.size.width - icon - gap);
    const CGFloat h = [self sk_labelHeightForWidth:avail];
    _label_view.frame = CGRectMake(icon + gap, round((b.size.height - h) * 0.5), avail, h);
    return;
  }

  const CGSize ts = [self sk_trackSize];
  /* The switch sits at the trailing edge of a row, as in Settings. */
  const CGRect track = CGRectMake(
      b.size.width - ts.width, round((b.size.height - ts.height) * 0.5), ts.width, ts.height);
  _track.frame = track;
  _track.layer.cornerRadius = ts.height * 0.5;
  _track.layer.cornerCurve = kCACornerCurveContinuous;

  const CGFloat inset = MAX(2.0, round(ts.height * 0.07));
  const CGFloat kh = ts.height - 2.0 * inset;
  CGFloat kw = round(kh * 1.55);
  if (self.highlighted || _knob_dragging) {
    /* The knob stretches under the finger. */
    kw = round(kw * 1.15);
  }
  CGFloat kx;
  if ([self sk_isMixed] && !_knob_dragging) {
    kx = CGRectGetMidX(track) - kw * 0.5;
  }
  else if ([self sk_shownOn]) {
    kx = CGRectGetMaxX(track) - inset - kw;
  }
  else {
    kx = track.origin.x + inset;
  }
  _knob.frame = CGRectMake(round(kx), track.origin.y + inset, kw, kh);
  _knob.layer.cornerRadius = kh * 0.5;
  _knob.layer.cornerCurve = kCACornerCurveContinuous;
  const CGFloat dw = round(kh * 0.45);
  const CGFloat dh = MAX(2.0, round(kh * 0.1));
  _dash.frame = CGRectMake(round((kw - dw) * 0.5), round((kh - dh) * 0.5), dw, dh);
  _dash.layer.cornerRadius = dh * 0.5;

  const CGFloat avail = MAX(0.0, track.origin.x - gap);
  const CGFloat h = [self sk_labelHeightForWidth:avail];
  _label_view.frame = CGRectMake(0.0, round((b.size.height - h) * 0.5), avail, h);
}

/** The label's height at `width`: one line, or two when the words don't fit on one. A change in
 * lines changes this control's height and its row's (asked again once laid out). */
- (CGFloat)sk_labelHeightForWidth:(CGFloat)width
{
  const CGFloat line = ceil(_label_view.font.lineHeight);
  if (_label.length == 0 || width < 1.0) {
    return line;
  }
  /* A word is never broken: one wider than the room is drawn smaller (down to 70 %) instead. */
  UIFont *body = [SKTheme bodyFontForTraits:self.traitCollection];
  CGFloat widest = 0.0;
  for (NSString *word in [_label componentsSeparatedByCharactersInSet:
                                     NSCharacterSet.whitespaceAndNewlineCharacterSet])
  {
    widest = MAX(widest, ceil([word sizeWithAttributes:@{NSFontAttributeName : body}].width));
  }
  const CGFloat scale = widest > width ? MAX(0.7, floor(width / widest * 100.0) / 100.0) : 1.0;
  UIFont *font = scale < 1.0 ? [body fontWithSize:body.pointSize * scale] : body;
  if (![_label_view.font isEqual:font]) {
    _label_view.font = font;
  }
  const CGFloat one_line = ceil([_label_view intrinsicContentSize].width);
  const NSInteger lines = one_line <= width + 0.5 ? 1 : 2;
  if (lines != _label_lines) {
    _label_lines = lines;
    [self invalidateIntrinsicContentSize];
    [self.superview invalidateIntrinsicContentSize];
    [self.superview setNeedsLayout];
  }
  return line * (CGFloat)lines;
}

/* -------------------------------------------------------------------- */
/* Touch. */

- (void)sk_userSetOn:(BOOL)on
{
  if (self.on == on && ![self sk_isMixed]) {
    [self sk_stateChangedAnimated:YES];
    return;
  }
  _value = (on != _inverted);
  [self sk_stateChangedAnimated:YES];
  [self sk_playHaptic:SKHapticEventSelection];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  _touch_start = [touch locationInView:self];
  _knob_dragging = NO;
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  if (_style != SKCheckStyleSwitch) {
    return YES;
  }
  const CGPoint p = [touch locationInView:self];
  if (!_knob_dragging && fabs(p.x - _touch_start.x) > 8.0 &&
      fabs(p.x - _touch_start.x) > fabs(p.y - _touch_start.y))
  {
    _knob_dragging = YES;
    _knob_side_on = self.on;
  }
  if (_knob_dragging) {
    /* Slide the knob: its side follows the finger relative to the track's middle. */
    const BOOL side = p.x > CGRectGetMidX(_track.frame);
    if (side != _knob_side_on) {
      _knob_side_on = side;
      [self sk_stateChangedAnimated:YES];
    }
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_knob_dragging) {
    _knob_dragging = NO;
    [self sk_userSetOn:_knob_side_on];
    return;
  }
  if (touch == nil) {
    return;
  }
  const CGPoint p = [touch locationInView:self];
  if ([self pointInside:p withEvent:event] ||
      CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), p))
  {
    [self sk_userSetOn:[self sk_isMixed] ? YES : !self.on];
  }
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  if (_knob_dragging) {
    _knob_dragging = NO;
    [self sk_stateChangedAnimated:YES];
  }
}

/* -------------------------------------------------------------------- */
/* Drag-toggle. */

- (BOOL)sk_dragToggleState
{
  return self.on;
}

- (void)sk_setDragToggleState:(BOOL)state
{
  [self sk_userSetOn:state];
}

- (BOOL)sk_acceptsDragToggle
{
  return _dragToggleEnabled;
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : _label;
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  if ([self sk_isMixed]) {
    self.accessibilityValue = NSLocalizedString(@"Mixed", nil);
  }
  else {
    self.accessibilityValue = self.on ? @"1" : @"0";
  }
}

- (BOOL)accessibilityActivate
{
  if (!self.enabled) {
    return NO;
  }
  [self sk_userSetOn:[self sk_isMixed] ? YES : !self.on];
  return YES;
}

@end

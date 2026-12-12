/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKButton.h"

#import <QuartzCore/QuartzCore.h>

#import "SKGlass.h"
#import "SKItems.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** How far a finger may leave the button before a release no longer counts (Apple's buttons
 * allow about this much). */
static const CGFloat k_release_slop = 24.0;

/* -------------------------------------------------------------------- */
/** \name Push button
 * \{ */

@interface SKButton () <UIGestureRecognizerDelegate>
/** Shown state for subclasses: on, and drawn as on (accent). */
- (BOOL)sk_tintOn;
/** Icon name for the current state. */
- (nullable NSString *)sk_currentIconName;
/** Tap (or VoiceOver activate). */
- (void)sk_activate;
- (void)sk_updateAppearance;
@end

@implementation SKButton {
  SKGlassView *_glass;
  UIImageView *_icon_view;
  UILabel *_title_label;
  CAShapeLayer *_hold_layer;
  UILongPressGestureRecognizer *_hold_gesture;
  BOOL _direct_touch;
  CFTimeInterval _hold_fired_time;
  /** #titleWraps: the width the title's lines were last measured for. */
  CGFloat _wrap_width;
}

+ (instancetype)buttonWithTitle:(NSString *)title icon:(NSString *)icon style:(SKButtonStyle)style
{
  SKButton *button = [[self alloc] initWithFrame:CGRectZero];
  button.style = style;
  button.title = title;
  button.icon = icon;
  return button;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitButton;

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];

  _icon_view = [[UIImageView alloc] init];
  _icon_view.contentMode = UIViewContentModeCenter;
  _icon_view.userInteractionEnabled = NO;
  [self addSubview:_icon_view];

  _title_label = [[UILabel alloc] init];
  _title_label.lineBreakMode = NSLineBreakByTruncatingTail;
  _title_label.userInteractionEnabled = NO;
  [self addSubview:_title_label];

  _hold_layer = [CAShapeLayer layer];
  _hold_layer.zPosition = 1.0;
  _hold_layer.hidden = YES;
  [self.layer addSublayer:_hold_layer];

  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_traitsDidChange)
                                             name:UIAccessibilityButtonShapesEnabledStatusDidChangeNotification
                                           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_traitsDidChange)
                                             name:UIAccessibilityReduceMotionStatusDidChangeNotification
                                           object:nil];
  /* -=S=- (12-08): the accent and the content on it follow a light canvas. */
  [self registerForTraitChanges:@[ SKLightCanvasTrait.class ]
                     withAction:@selector(sk_updateAppearance)];
  [self sk_traitsDidChange];
  return self;
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

/* -------------------------------------------------------------------- */
/* Properties. */

- (void)setStyle:(SKButtonStyle)style
{
  _style = style;
  [self sk_traitsDidChange];
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  _title_label.text = title;
  [self sk_traitsDidChange];
}

- (void)setIcon:(NSString *)icon
{
  _icon = [icon copy];
  [self sk_traitsDidChange];
}

- (void)setSymbol:(NSString *)symbol
{
  _symbol = [symbol copy];
  [self sk_traitsDidChange];
}

- (void)setDestructive:(BOOL)destructive
{
  _destructive = destructive;
  [self sk_updateAppearance];
}

- (void)setIconTemplate:(BOOL)iconTemplate
{
  if (_iconTemplate == iconTemplate) {
    return;
  }
  _iconTemplate = iconTemplate;
  [self sk_updateIconImage];
}

- (void)setIconColor:(UIColor *)iconColor
{
  _iconColor = [iconColor copy];
  [self sk_updateAppearance];
}

- (void)setHoldAction:(void (^)(SKButton *))holdAction
{
  _holdAction = [holdAction copy];
  if (holdAction) {
    self.holdEnabled = YES;
  }
}

- (void)setHoldEnabled:(BOOL)holdEnabled
{
  _holdEnabled = holdEnabled;
  if (holdEnabled && _hold_gesture == nil) {
    _hold_gesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                  action:@selector(sk_hold:)];
    /* (The system's own long-press duration: -=S=- 12-05, Apple's HIG; it was 0.4 s.) */
    _hold_gesture.delegate = self;
    [self addGestureRecognizer:_hold_gesture];
  }
  _hold_gesture.enabled = holdEnabled;
  [self setNeedsLayout];
}

- (void)setHighlighted:(BOOL)highlighted
{
  const BOOL changed = (highlighted != self.highlighted);
  [super setHighlighted:highlighted];
  if (!changed) {
    return;
  }
  [self sk_updateAppearance];
  /* Glass grows a little under the finger (Liquid Glass press response); none under Reduce
   * Motion. */
  if ((_style == SKButtonStyleGlass || _style == SKButtonStyleProminent) && !SKTheme.reduceMotion)
  {
    const CGAffineTransform t = highlighted ? CGAffineTransformMakeScale(1.05, 1.05) :
                                              CGAffineTransformIdentity;
    [SKTheme animate:^{
      self->_glass.transform = t;
    }
          completion:nil];
  }
  if (_style == SKButtonStyleBareIcon) {
    [SKTheme animate:^{
      [self sk_updateGlassAlpha];
    }
          completion:nil];
  }
}

- (void)setSelected:(BOOL)selected
{
  [super setSelected:selected];
  [self sk_updateAppearance];
}

/* -------------------------------------------------------------------- */
/* State for subclasses. */

- (BOOL)sk_tintOn
{
  return NO;
}

- (NSString *)sk_currentIconName
{
  return _icon;
}

- (BOOL)sk_isToggle
{
  return NO;
}

/* -------------------------------------------------------------------- */
/* Measuring. */

- (CGFloat)sk_visibleHeight
{
  UITraitCollection *traits = self.traitCollection;
  switch (_style) {
    case SKButtonStyleGlass:
    case SKButtonStyleProminent:
      return round([SKTheme floatingButtonSizeForDensity:[SKTheme densityForTraits:traits]] *
                   [SKTheme scaleForTraits:traits]);
    case SKButtonStyleField:
    case SKButtonStyleBareIcon:
    case SKButtonStyleLink:
      return [SKTheme controlHeightForTraits:traits];
  }
  return [SKTheme controlHeightForTraits:traits];
}

- (CGFloat)sk_horizontalPadding
{
  const CGFloat h = [self sk_visibleHeight];
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  switch (_style) {
    case SKButtonStyleGlass:
    case SKButtonStyleProminent:
      return round(h * 0.4);
    case SKButtonStyleField:
      return round(10.0 * scale);
    case SKButtonStyleBareIcon:
      return round((h - [SKTheme iconSizeForTraits:self.traitCollection]) * 0.5);
    case SKButtonStyleLink:
      return 0.0;
  }
  return 0.0;
}

- (BOOL)sk_hasIcon
{
  return _icon_view.image != nil;
}

- (void)setTitleWraps:(BOOL)titleWraps
{
  if (_titleWraps == titleWraps) {
    return;
  }
  _titleWraps = titleWraps;
  _title_label.numberOfLines = titleWraps ? 0 : 1;
  _title_label.lineBreakMode = titleWraps ? NSLineBreakByWordWrapping :
                                            NSLineBreakByTruncatingTail;
  _wrap_width = 0.0;
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

/** (#titleWraps) The width the title has beside the icon in a button \a width wide. */
- (CGFloat)sk_titleWidthIn:(CGFloat)width
{
  const CGFloat icon = [self sk_hasIcon] ? [SKTheme iconSizeForTraits:self.traitCollection] *
                                               (_iconScale > 0.0 ? _iconScale : 1.0) :
                                           0.0;
  const CGFloat gap = (icon > 0.0 && _title.length) ?
                          round(6.0 * [SKTheme scaleForTraits:self.traitCollection]) :
                          0.0;
  return MAX(0.0, width - 2.0 * [self sk_horizontalPadding] - icon - gap);
}

/** (#titleWraps) The title's height on its lines in \a text_w, at least one line's. */
- (CGFloat)sk_titleHeightIn:(CGFloat)text_w
{
  const CGFloat line = ceil(_title_label.font.lineHeight);
  if (!_titleWraps || _title.length == 0 || text_w <= 0.0) {
    return line;
  }
  return MAX(line, ceil([_title_label sizeThatFits:CGSizeMake(text_w, CGFLOAT_MAX)].height));
}

- (CGSize)intrinsicContentSize
{
  const CGFloat h = [self sk_visibleHeight];
  const CGFloat icon = [self sk_hasIcon] ? [SKTheme iconSizeForTraits:self.traitCollection] *
                                               (_iconScale > 0.0 ? _iconScale : 1.0) :
                                           0.0;
  if (_title.length == 0) {
    return CGSizeMake((_style == SKButtonStyleLink) ? MAX(icon, 1.0) : h, h);
  }
  const CGFloat gap = (icon > 0.0) ? round(6.0 * [SKTheme scaleForTraits:self.traitCollection]) :
                                     0.0;
  const CGFloat text = ceil([_title_label intrinsicContentSize].width);
  const CGFloat width = ceil(2.0 * [self sk_horizontalPadding] + icon + gap + text);
  if (_titleWraps && _wrap_width > 0.0) {
    /* As tall as the lines the title takes in the width the layout gave it (one line's padding
     * above and below them). */
    const CGFloat line = ceil(_title_label.font.lineHeight);
    const CGFloat lines = [self sk_titleHeightIn:[self sk_titleWidthIn:_wrap_width]];
    return CGSizeMake(width, MAX(h, ceil(h - line + lines)));
  }
  return CGSizeMake(width, h);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  _title_label.font = (_style == SKButtonStyleProminent) ? [SKTheme titleFontForTraits:traits] :
                                                           [SKTheme bodyFontForTraits:traits];
  [self sk_updateIconImage];
  [self sk_updateAppearance];
}

- (void)setIconScale:(CGFloat)iconScale
{
  if (_iconScale != iconScale) {
    _iconScale = iconScale;
    [self sk_updateIconImage];
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
  }
}

- (void)sk_updateIconImage
{
  const CGFloat size = [SKTheme iconSizeForTraits:self.traitCollection] *
                       (_iconScale > 0.0 ? _iconScale : 1.0);
  NSString *name = [self sk_currentIconName];
  UIImage *image = nil;
  if (name.length) {
    image = [SKIcons icon:name size:[name hasPrefix:@"tool:"] ? size * 1.45 : size];
  }
  else if (_symbol.length) {
    image = [SKIcons symbol:_symbol size:size];
  }
  /* Blender's toolbar icons ("tool:<id>") and icons the provider gives in their own colours (the
   * app's mark) keep them; every other icon is a template tinted with the content colour. */
  const BOOL own_colours = !_iconTemplate &&
                           ([name hasPrefix:@"tool:"] ||
                            image.renderingMode == UIImageRenderingModeAlwaysOriginal);
  _icon_view.image = [image imageWithRenderingMode:own_colours ? UIImageRenderingModeAlwaysOriginal :
                                                                 UIImageRenderingModeAlwaysTemplate];
}

- (void)setSectionShaped:(BOOL)sectionShaped
{
  _sectionShaped = sectionShaped;
  [self sk_applyGlassShape];
}

/** -=S=- (12-09) The glass's corners: a capsule; its own group's (#sectionShaped); or, inside a
 * #SKGlassShapeSection group, concentric with it: the group's radius less the glass's distance
 * from the group's nearest edge (Apple's concentric rule, as the tool sits in its section), so no
 * full-round lit shape stands in a squared group. */
- (void)sk_applyGlassShape
{
  if (_glass == nil) {
    return;
  }
  if (_sectionShaped) {
    _glass.shape = SKGlassShapeSection;
    return;
  }
  SKGlassView *group = nil;
  for (UIView *v = self.superview; v != nil; v = v.superview) {
    if ([v isKindOfClass:SKGlassView.class]) {
      group = (SKGlassView *)v;
      break;
    }
    if ([v isKindOfClass:SKButton.class]) {
      break;
    }
  }
  if (group == nil || group.shape != SKGlassShapeSection) {
    _glass.shape = SKGlassShapeCapsule;
    return;
  }
  const CGRect r = [_glass convertRect:_glass.bounds toView:group];
  const CGRect g = group.bounds;
  const CGFloat inset = MAX(0.0, MIN(MIN(CGRectGetMinX(r) - CGRectGetMinX(g),
                                         CGRectGetMaxX(g) - CGRectGetMaxX(r)),
                                     MIN(CGRectGetMinY(r) - CGRectGetMinY(g),
                                         CGRectGetMaxY(g) - CGRectGetMaxY(r))));
  const CGFloat radius = MIN(MAX(SKSectionCornerRadius - round(inset * 2.0) * 0.5, 4.0),
                             MIN(r.size.width, r.size.height) * 0.5);
  _glass.minimumCornerRadius = radius;
  _glass.shape = SKGlassShapeFixed;
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  if (_titleWraps && b.size.width > 0.0 && b.size.width != _wrap_width) {
    /* The lines depend on the width: measured again, the height follows. */
    _wrap_width = b.size.width;
    [self invalidateIntrinsicContentSize];
  }
  const CGFloat one_line = ceil(_title_label.font.lineHeight);
  const CGFloat wrapped = _titleWraps ? [self sk_titleHeightIn:[self sk_titleWidthIn:b.size.width]] :
                                        one_line;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight] - one_line + wrapped);
  const CGRect visible = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  _glass.bounds = CGRectMake(0.0, 0.0, visible.size.width, visible.size.height);
  _glass.center = CGPointMake(CGRectGetMidX(visible), CGRectGetMidY(visible));
  [self sk_applyGlassShape];

  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  const CGFloat icon = [self sk_hasIcon] ? [SKTheme iconSizeForTraits:self.traitCollection] *
                                               (_iconScale > 0.0 ? _iconScale : 1.0) :
                                           0.0;
  const CGFloat gap = (icon > 0.0 && _title.length) ? round(6.0 * scale) : 0.0;
  const CGFloat pad = [self sk_horizontalPadding];
  const CGFloat avail = MAX(0.0, b.size.width - 2.0 * pad);
  const CGFloat text_w = _title.length ?
                             MIN(ceil([_title_label intrinsicContentSize].width),
                                 MAX(0.0, avail - icon - gap)) :
                             0.0;
  const CGFloat content_w = icon + gap + text_w;
  CGFloat x = pad;
  switch (self.effectiveContentHorizontalAlignment) {
    case UIControlContentHorizontalAlignmentLeft:
    case UIControlContentHorizontalAlignmentLeading:
    case UIControlContentHorizontalAlignmentFill:
      break;
    case UIControlContentHorizontalAlignmentRight:
    case UIControlContentHorizontalAlignmentTrailing:
      x = b.size.width - pad - content_w;
      break;
    case UIControlContentHorizontalAlignmentCenter:
      x = round((b.size.width - content_w) * 0.5);
      break;
  }
  const CGFloat mid = CGRectGetMidY(visible);
  _icon_view.frame = CGRectMake(x, round(mid - icon * 0.5), icon, icon);
  const CGFloat line = _titleWraps ? MIN(wrapped, h) : one_line;
  _title_label.frame = CGRectMake(x + icon + gap, round(mid - line * 0.5), text_w, line);

  /* Hold triangle in the bottom-right corner, as Blender draws on tools with variants. */
  _hold_layer.hidden = !_holdEnabled;
  if (_holdEnabled) {
    const CGFloat t = round(5.0 * scale);
    const CGFloat inset = round(h * 0.18);
    const CGFloat rx = CGRectGetMaxX(visible) - inset;
    const CGFloat ry = CGRectGetMaxY(visible) - inset;
    UIBezierPath *tri = [UIBezierPath bezierPath];
    [tri moveToPoint:CGPointMake(rx, ry - t)];
    [tri addLineToPoint:CGPointMake(rx, ry)];
    [tri addLineToPoint:CGPointMake(rx - t, ry)];
    [tri closePath];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _hold_layer.frame = self.bounds;
    _hold_layer.path = tri.CGPath;
    [CATransaction commit];
  }
}

/* -------------------------------------------------------------------- */
/* Appearance. */

- (BOOL)sk_isMixed
{
  return (self.propertyState & SKPropertyStateIndeterminate) != 0;
}

- (void)sk_updateGlassAlpha
{
  switch (_style) {
    case SKButtonStyleGlass:
    case SKButtonStyleProminent:
      _glass.alpha = self.sk_contentAlpha;
      break;
    case SKButtonStyleBareIcon:
      _glass.alpha = self.highlighted ? 1.0 : 0.0;
      break;
    case SKButtonStyleField:
    case SKButtonStyleLink:
      _glass.alpha = 0.0;
      break;
  }
}

/** Fill for the field style and the Button Shapes capsule, nil for none. */
- (nullable UIColor *)sk_fieldFill
{
  UIColor *tint = self.stateTint;
  if (_style == SKButtonStyleField) {
    if (tint) {
      return tint;
    }
    if ([self sk_isMixed] && [self sk_isToggle]) {
      return [SKTheme.highlight colorWithAlphaComponent:0.4];
    }
    if ([self sk_tintOn]) {
      return self.highlighted ? [SKTheme.highlight colorWithAlphaComponent:0.4] : SKTheme.accentFill;
    }
    return self.highlighted ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  }
  if (_style == SKButtonStyleBareIcon && SKTheme.buttonShapes) {
    return SKTheme.fieldFill;
  }
  return nil;
}

- (UIColor *)sk_contentColor
{
  UIColor *tint = self.stateTint;
  switch (_style) {
    case SKButtonStyleProminent:
      return SKTheme.accentContent;
    case SKButtonStyleLink:
      return SKTheme.accent;
    case SKButtonStyleField: {
      UIColor *fill = [self sk_fieldFill];
      if (tint) {
        return SKTextColorOnColor(fill);
      }
      if ([self sk_tintOn]) {
        return SKTheme.accentContent;
      }
      return SKTheme.labelPrimary;
    }
    case SKButtonStyleGlass:
      if (tint) {
        return SKTextColorOnColor(tint);
      }
      return [self sk_tintOn] ? SKTheme.accentContent : SKTheme.labelPrimary;
    case SKButtonStyleBareIcon:
      /* Emboss None-or-status: a bare icon still shows the property state by its color. */
      if (tint) {
        return tint;
      }
      if ([self sk_isToggle] && !self.highlighted) {
        if ([self sk_tintOn]) {
          return SKTheme.accent;
        }
        return [self sk_tintsWhenOnForAppearance] ? SKTheme.labelSecondary : SKTheme.labelPrimary;
      }
      return SKTheme.labelPrimary;
  }
  return SKTheme.labelPrimary;
}

- (BOOL)sk_tintsWhenOnForAppearance
{
  return NO;
}

- (void)sk_updateAppearance
{
  UIColor *tint = self.stateTint;
  switch (_style) {
    case SKButtonStyleGlass:
      _glass.hidden = NO;
      _glass.tint = tint ?: ([self sk_tintOn]  ? SKTheme.accentFill :
                             [self sk_isMixed] ? [SKTheme.highlight colorWithAlphaComponent:0.4] :
                                                 nil);
      [self sk_applyGlassShape];
      break;
    case SKButtonStyleProminent:
      _glass.hidden = NO;
      _glass.tint = SKTheme.accentFill;
      [self sk_applyGlassShape];
      break;
    case SKButtonStyleBareIcon:
      _glass.hidden = NO;
      _glass.tint = nil;
      [self sk_applyGlassShape];
      break;
    case SKButtonStyleField:
    case SKButtonStyleLink:
      _glass.hidden = YES;
      break;
  }
  [self sk_updateGlassAlpha];

  UIColor *content = [self sk_contentColor];
  if (_destructive && ![self sk_tintOn] && tint == nil) {
    content = UIColor.systemRedColor;
  }
  const CGFloat alpha = self.sk_contentAlpha *
                        ((_style == SKButtonStyleLink && self.highlighted) ? 0.5 : 1.0);
  _title_label.textColor = content;
  _icon_view.tintColor = (_iconColor && ![self sk_tintOn] && tint == nil) ? _iconColor : content;
  _title_label.alpha = alpha;
  _icon_view.alpha = alpha;
  _hold_layer.fillColor = [content colorWithAlphaComponent:0.8].CGColor;
  _hold_layer.opacity = (float)alpha;
  [self sk_updateAccessibility];
  [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect
{
  UIColor *fill = [self sk_fieldFill];
  if (fill == nil) {
    return;
  }
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  const CGRect visible = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  if (_style == SKButtonStyleBareIcon) {
    /* Button Shapes capsule. */
    [fill setFill];
    [[UIBezierPath bezierPathWithRoundedRect:visible cornerRadius:h * 0.5] fill];
  }
  else {
    SKDrawFieldBackground(visible, UIRectCornerAllCorners, fill);
  }
  CGContextRestoreGState(ctx);
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : _title;
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
}

- (BOOL)accessibilityActivate
{
  if (!self.enabled) {
    return NO;
  }
  [self sk_activate];
  return YES;
}

/* -------------------------------------------------------------------- */
/* Touch. */

- (void)sk_activate
{
  [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  _direct_touch = (touches.anyObject.type != UITouchTypeIndirectPointer);
  [super touchesBegan:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  _direct_touch = NO;
  [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  _direct_touch = NO;
  [super touchesCancelled:touches withEvent:event];
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (touch == nil) {
    return;
  }
  const CGPoint p = [touch locationInView:self];
  const CGRect slop = CGRectInset(self.bounds, -k_release_slop, -k_release_slop);
  if (CGRectContainsPoint(slop, p) || [self pointInside:p withEvent:event]) {
    [self sk_activate];
  }
}

- (void)sk_hold:(UILongPressGestureRecognizer *)gesture
{
  if (gesture.state != UIGestureRecognizerStateBegan) {
    return;
  }
  _hold_fired_time = CACurrentMediaTime();
  self.highlighted = NO;
  [self sk_playHaptic:SKHapticEventPickUp];
  [self sendActionsForControlEvents:SKControlEventHoldTriggered];
  if (_holdAction) {
    _holdAction(self);
  }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture == _hold_gesture) {
    return self.enabled && _holdEnabled;
  }
  return [super gestureRecognizerShouldBegin:gesture];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  /* A held finger runs the hold action; the context menu stays for secondary clicks. */
  if (_holdEnabled && interaction != self.contextMenuInteraction) {
    if (_direct_touch || CACurrentMediaTime() - _hold_fired_time < 1.0) {
      return nil;
    }
  }
  return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Drag-toggle
 * \{ */

/** One running drag-toggle (at most one at a time: one finger drags). */
@interface SKDragToggleSession : NSObject
@property(nonatomic) BOOL started;
@property(nonatomic) BOOL state;
@property(nonatomic) CGPoint start;
@property(nonatomic) CGPoint last;
@property(nonatomic, strong) NSMutableArray<SKControl<SKDragToggling> *> *visited;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *original;
@end

@implementation SKDragToggleSession
@end

static SKDragToggleSession *g_drag_session = nil;

/** The hold-then-drag recognizer installed on each participating control. */
@interface SKDragToggleRecognizer : UILongPressGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation SKDragToggleRecognizer

- (instancetype)initWithTarget:(id)target action:(SEL)action
{
  if (!(self = [super initWithTarget:target action:action])) {
    return nil;
  }
  self.minimumPressDuration = 0.3;
  self.allowableMovement = 10.0;
  /* The control's own tap must not flip it again when the finger lifts. */
  self.cancelsTouchesInView = YES;
  self.delegate = self;
  return self;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  UIControl *control = (UIControl *)self.view;
  return g_drag_session == nil && [control isKindOfClass:UIControl.class] && control.enabled &&
         !control.hidden;
}

/** Runs alongside the control's own long-press (context menu); excludes everything else, so an
 * enclosing scroll view can't scroll once the hold is recognized. */
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return other.view == self.view && ![other isKindOfClass:SKDragToggleRecognizer.class];
}

@end

static SKControl<SKDragToggling> *drag_toggle_find(UIView *view)
{
  for (UIView *v = view; v; v = v.superview) {
    if ([v isKindOfClass:SKControl.class] && [v conformsToProtocol:@protocol(SKDragToggling)]) {
      SKControl<SKDragToggling> *control = (SKControl<SKDragToggling> *)v;
      if (!control.enabled || control.hidden) {
        return nil;
      }
      if ([control respondsToSelector:@selector(sk_acceptsDragToggle)] &&
          ![control sk_acceptsDragToggle])
      {
        return nil;
      }
      return control;
    }
  }
  return nil;
}

@implementation SKDragToggle

+ (BOOL)isActive
{
  return g_drag_session.started;
}

+ (void)installOnControl:(SKControl<SKDragToggling> *)control
{
  for (UIGestureRecognizer *gesture in control.gestureRecognizers) {
    if ([gesture isKindOfClass:SKDragToggleRecognizer.class]) {
      return;
    }
  }
  /* The class is the target: it outlives every recognizer. */
  SKDragToggleRecognizer *gesture = [[SKDragToggleRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_handleGesture:)];
  [control addGestureRecognizer:gesture];
}

+ (void)uninstallFromControl:(SKControl *)control
{
  for (UIGestureRecognizer *gesture in [control.gestureRecognizers copy]) {
    if ([gesture isKindOfClass:SKDragToggleRecognizer.class]) {
      [control removeGestureRecognizer:gesture];
    }
  }
}

+ (void)sk_visit:(SKControl<SKDragToggling> *)control session:(SKDragToggleSession *)session
{
  if ([session.visited containsObject:control]) {
    return;
  }
  [session.visited addObject:control];
  [session.original addObject:@(control.sk_dragToggleState)];
  [control sendActionsForControlEvents:UIControlEventEditingDidBegin];
  if (control.sk_dragToggleState != session.state) {
    [control sk_setDragToggleState:session.state];
  }
}

+ (void)sk_handleGesture:(SKDragToggleRecognizer *)gesture
{
  SKControl<SKDragToggling> *origin = (SKControl<SKDragToggling> *)gesture.view;
  UIWindow *window = origin.window;
  const CGPoint p = [gesture locationInView:nil];

  switch (gesture.state) {
    case UIGestureRecognizerStateBegan: {
      g_drag_session = [[SKDragToggleSession alloc] init];
      g_drag_session.start = p;
      g_drag_session.last = p;
      g_drag_session.visited = [NSMutableArray array];
      g_drag_session.original = [NSMutableArray array];
      break;
    }
    case UIGestureRecognizerStateChanged: {
      SKDragToggleSession *session = g_drag_session;
      if (session == nil || window == nil) {
        break;
      }
      if (!session.started) {
        if (hypot(p.x - session.start.x, p.y - session.start.y) < 6.0) {
          break;
        }
        /* The hold became a drag: it is not a context menu any more. */
        session.started = YES;
        session.state = !origin.sk_dragToggleState;
        SKDismissContextMenus(origin);
        [SKHaptics play:SKHapticEventPickUp
                 inView:origin
                     at:[gesture locationInView:origin]];
        [self sk_visit:origin session:session];
      }
      /* Sample the path so a quick swipe down a column still catches every row. */
      const CGPoint a = session.last;
      const CGFloat dist = hypot(p.x - a.x, p.y - a.y);
      const NSInteger steps = MAX(1, (NSInteger)ceil(dist / 6.0));
      for (NSInteger i = 1; i <= steps; i++) {
        const CGFloat t = (CGFloat)i / (CGFloat)steps;
        const CGPoint q = CGPointMake(a.x + (p.x - a.x) * t, a.y + (p.y - a.y) * t);
        SKControl<SKDragToggling> *hit = drag_toggle_find([window hitTest:q withEvent:nil]);
        if (hit) {
          [self sk_visit:hit session:session];
        }
      }
      session.last = p;
      break;
    }
    case UIGestureRecognizerStateEnded: {
      SKDragToggleSession *session = g_drag_session;
      g_drag_session = nil;
      if (session.started) {
        for (SKControl *control in session.visited) {
          [control sendActionsForControlEvents:UIControlEventEditingDidEnd];
        }
        [SKHaptics play:SKHapticEventDrop inView:origin at:[gesture locationInView:origin]];
      }
      break;
    }
    case UIGestureRecognizerStateCancelled:
    case UIGestureRecognizerStateFailed: {
      SKDragToggleSession *session = g_drag_session;
      g_drag_session = nil;
      if (session.started) {
        [session.visited enumerateObjectsUsingBlock:^(SKControl<SKDragToggling> *control,
                                                      NSUInteger i,
                                                      BOOL *stop) {
          const BOOL old = session.original[i].boolValue;
          if (control.sk_dragToggleState != old) {
            [control sk_setDragToggleState:old];
          }
          [control sendActionsForControlEvents:SKControlEventEditingCancelled];
        }];
      }
      break;
    }
    case UIGestureRecognizerStatePossible:
      break;
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Toggle button
 * \{ */

@implementation SKToggleButton

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _showsOnState = YES;
  _tintsWhenOn = YES;
  self.dragToggleEnabled = YES;
  [self sk_updateAppearance];
  return self;
}

- (BOOL)isOn
{
  return _value != _inverted;
}

- (void)setValue:(BOOL)value
{
  if (_value == value) {
    return;
  }
  _value = value;
  [self sk_updateIconImage];
  [self sk_updateAppearance];
}

- (void)setInverted:(BOOL)inverted
{
  _inverted = inverted;
  [self sk_updateIconImage];
  [self sk_updateAppearance];
}

- (void)setOnIcon:(NSString *)onIcon
{
  _onIcon = [onIcon copy];
  [self sk_updateIconImage];
}

- (void)setShowsOnState:(BOOL)showsOnState
{
  _showsOnState = showsOnState;
  [self sk_updateAppearance];
}

- (void)setTintsWhenOn:(BOOL)tintsWhenOn
{
  _tintsWhenOn = tintsWhenOn;
  [self sk_updateAppearance];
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

- (BOOL)sk_isToggle
{
  return _showsOnState;
}

- (BOOL)sk_tintOn
{
  return _showsOnState && _tintsWhenOn && self.on;
}

- (BOOL)sk_tintsWhenOnForAppearance
{
  return _tintsWhenOn;
}

- (NSString *)sk_currentIconName
{
  if (self.on && _onIcon.length) {
    return _onIcon;
  }
  return self.icon;
}

- (void)sk_activate
{
  self.value = !_value;
  [self sk_playHaptic:SKHapticEventSelection];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (_showsOnState) {
    traits |= UIAccessibilityTraitToggleButton;
  }
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  if (!_showsOnState) {
    self.accessibilityValue = nil;
  }
  else if (self.propertyState & SKPropertyStateIndeterminate) {
    self.accessibilityValue = NSLocalizedString(@"Mixed", nil);
  }
  else {
    /* With the toggle trait VoiceOver reads "1"/"0" as on/off, as for a switch. */
    self.accessibilityValue = self.on ? @"1" : @"0";
  }
}

/* SKDragToggling. */

- (BOOL)sk_dragToggleState
{
  return self.on;
}

- (void)sk_setDragToggleState:(BOOL)state
{
  if (self.on == state) {
    return;
  }
  self.value = (state != _inverted);
  [self sk_playHaptic:SKHapticEventSelection];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (BOOL)sk_acceptsDragToggle
{
  return _dragToggleEnabled && _showsOnState;
}

@end

/** \} */

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKImageViews.h"
#import "SKDrawnCommon.h"
#import "SKItems.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/* Image. */

@implementation SKImageView

- (void)sk_setup
{
  self.contentMode = UIViewContentModeScaleAspectFit;
  self.clipsToBounds = YES;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitImage;
  self.layer.cornerCurve = kCACornerCurveContinuous;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  [self sk_setup];
  return self;
}

- (instancetype)initWithImage:(UIImage *)image
{
  if (!(self = [super initWithImage:image])) {
    return nil;
  }
  [self sk_setup];
  return self;
}

- (void)setCornerRadius:(CGFloat)cornerRadius
{
  _cornerRadius = cornerRadius;
  self.layer.cornerRadius = cornerRadius;
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Image";
}

@end

/* -------------------------------------------------------------------- */
/* Render preview. */

@implementation SKRenderPreview {
  UIActivityIndicatorView *_spinner;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _showsCheckerboard = YES;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitImage;
  _spinner = [[UIActivityIndicatorView alloc]
      initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  _spinner.color = UIColor.whiteColor;
  _spinner.hidesWhenStopped = YES;
  [self addSubview:_spinner];
  [self sk_registerForKitTraitChanges:@selector(traitsChanged)];
  return self;
}

- (void)traitsChanged
{
  [self invalidateIntrinsicContentSize];
  [self setNeedsDisplay];
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(128.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(side, side);
}

- (void)setImage:(UIImage *)image
{
  _image = image;
  [self setNeedsDisplay];
}

- (void)setShowsCheckerboard:(BOOL)showsCheckerboard
{
  _showsCheckerboard = showsCheckerboard;
  [self setNeedsDisplay];
}

- (void)setRendering:(BOOL)rendering
{
  _rendering = rendering;
  if (rendering) {
    [_spinner startAnimating];
  }
  else {
    [_spinner stopAnimating];
  }
}

- (void)setTooltip:(NSString *)tooltip
{
  _tooltip = [tooltip copy];
  self.accessibilityHint = _tooltip;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _spinner.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  /* Blender's `widget_draw_extra_mask`: the preview behind a rounded mask. */
  UIBezierPath *mask = [UIBezierPath bezierPathWithRoundedRect:b
                                                  cornerRadius:SKTheme.fieldCornerRadius];
  CGContextSaveGState(ctx);
  [mask addClip];
  if (_showsCheckerboard) {
    SKDrawCheckerboard(ctx, b, MAX(6.0, round(b.size.width / 16.0)));
  }
  else {
    [SKTheme.contentCard setFill];
    CGContextFillRect(ctx, b);
  }
  if (_image) {
    /* Aspect fill. */
    const CGSize s = _image.size;
    const CGFloat f = MAX(b.size.width / MAX(1.0, s.width), b.size.height / MAX(1.0, s.height));
    const CGSize d = CGSizeMake(s.width * f, s.height * f);
    [_image drawInRect:CGRectMake(CGRectGetMidX(b) - d.width * 0.5,
                                  CGRectGetMidY(b) - d.height * 0.5,
                                  d.width,
                                  d.height)];
  }
  else {
    /* Placeholder: the viewport gradient and a material icon. */
    const CGFloat comps[8] = {0.28, 0.28, 0.30, 1, 0.15, 0.15, 0.16, 1};
    CGGradientRef g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), comps, NULL, 2);
    CGContextDrawLinearGradient(ctx, g, b.origin, CGPointMake(b.origin.x, CGRectGetMaxY(b)), 0);
    CGGradientRelease(g);
    UIImage *icon = [SKIcons icon:@"MATERIAL" size:round(b.size.width * 0.3)];
    if (icon) {
      const CGSize s = icon.size;
      [[icon imageWithTintColor:SKTheme.labelTertiary]
          drawInRect:CGRectMake(CGRectGetMidX(b) - s.width * 0.5,
                                CGRectGetMidY(b) - s.height * 0.5,
                                s.width,
                                s.height)];
    }
  }
  if (_rendering) {
    CGContextSetRGBFillColor(ctx, 0, 0, 0, 0.25);
    CGContextFillRect(ctx, b);
  }
  CGContextRestoreGState(ctx);
  [(SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator) setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.5, 0.5)
                                                   cornerRadius:SKTheme.fieldCornerRadius];
  [frame stroke];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Preview";
}

- (NSString *)accessibilityValue
{
  if (_rendering) {
    return @"Rendering";
  }
  return _image ? nil : @"Empty";
}

@end

/* -------------------------------------------------------------------- */
/* Track preview. */

@implementation SKTrackPreview {
  CGPoint _orig;
  CGPoint _last;
  CGPoint _start;
  BOOL _picked_up;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _patchSize = CGSizeMake(31.0, 31.0);
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitImage;
  [self setupAccessibility];
  return self;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(140.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(UIViewNoIntrinsicMetric, side);
}

- (void)setImage:(UIImage *)image
{
  _image = image;
  [self setNeedsDisplay];
}

- (void)setMarkerPosition:(CGPoint)markerPosition
{
  _markerPosition = markerPosition;
  [self setNeedsDisplay];
}

- (void)setPatchSize:(CGSize)patchSize
{
  _patchSize = CGSizeMake(MAX(3.0, patchSize.width), MAX(3.0, patchSize.height));
  [self setNeedsDisplay];
}

- (void)setMarkerDisabled:(BOOL)markerDisabled
{
  _markerDisabled = markerDisabled;
  [self setNeedsDisplay];
}

/** View points per image pixel (uniform, the patch fits the view). */
- (CGFloat)zoom
{
  const CGRect b = self.bounds;
  return MIN(b.size.width / _patchSize.width, b.size.height / _patchSize.height);
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  const CGFloat u = SKDrawnUnit(self.traitCollection);
  const CGFloat radius = SKTheme.fieldCornerRadius;
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  CGContextSaveGState(ctx);
  [[UIBezierPath bezierPathWithRoundedRect:b cornerRadius:radius] addClip];
  [UIColor.blackColor setFill];
  CGContextFillRect(ctx, b);

  CGImageRef cg = _image.CGImage;
  const CGPoint center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
  if (cg) {
    /* Crop a whole-pixel region around the marker and place it so the marker's sub-pixel
     * position sits exactly under the cross. */
    const CGFloat zoom = [self zoom];
    const CGFloat half_w = b.size.width / zoom * 0.5 + 1.0;
    const CGFloat half_h = b.size.height / zoom * 0.5 + 1.0;
    CGRect src = CGRectMake(floor(_markerPosition.x - half_w),
                            floor(_markerPosition.y - half_h),
                            ceil(half_w * 2.0) + 1.0,
                            ceil(half_h * 2.0) + 1.0);
    src = CGRectIntersection(
        src, CGRectMake(0, 0, CGImageGetWidth(cg), CGImageGetHeight(cg)));
    if (!CGRectIsEmpty(src)) {
      CGImageRef crop = CGImageCreateWithImageInRect(cg, src);
      if (crop) {
        const CGRect dst = CGRectMake(center.x + (src.origin.x - _markerPosition.x) * zoom,
                                      center.y + (src.origin.y - _markerPosition.y) * zoom,
                                      src.size.width * zoom,
                                      src.size.height * zoom);
        /* Pixels stay pixels: trackers judge the pattern at pixel level. */
        CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
        [[UIImage imageWithCGImage:crop] drawInRect:dst];
        CGImageRelease(crop);
      }
    }
    if (_markerDisabled) {
      CGContextSetRGBFillColor(ctx, 0, 0, 0, 0.45);
      CGContextFillRect(ctx, b);
    }
  }
  else {
    NSDictionary *attrs = @{
      NSFontAttributeName : [SKTheme smallFontForTraits:self.traitCollection],
      NSForegroundColorAttributeName : SKTheme.labelTertiary,
    };
    NSString *text = @"No marker";
    const CGSize s = [text sizeWithAttributes:attrs];
    [text drawAtPoint:CGPointMake(center.x - s.width * 0.5, center.y - s.height * 0.5)
        withAttributes:attrs];
  }

  /* The cross through the marker (dark under light, a gap at the marker itself). */
  const CGFloat gap = 4.0 * u;
  const CGPoint segs[8] = {CGPointMake(b.origin.x, center.y),
                           CGPointMake(center.x - gap, center.y),
                           CGPointMake(center.x + gap, center.y),
                           CGPointMake(CGRectGetMaxX(b), center.y),
                           CGPointMake(center.x, b.origin.y),
                           CGPointMake(center.x, center.y - gap),
                           CGPointMake(center.x, center.y + gap),
                           CGPointMake(center.x, CGRectGetMaxY(b))};
  CGContextSetRGBStrokeColor(ctx, 0, 0, 0, 0.55);
  CGContextSetLineWidth(ctx, 3.0);
  CGContextStrokeLineSegments(ctx, segs, 8);
  if (_markerDisabled) {
    CGContextSetRGBStrokeColor(ctx, 1.0, 0.35, 0.35, 0.9);
  }
  else {
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, _locked ? 0.5 : 0.9);
  }
  CGContextSetLineWidth(ctx, 1.0);
  CGContextStrokeLineSegments(ctx, segs, 8);
  CGContextRestoreGState(ctx);

  UIColor *tint = _markerDisabled ? SKTheme.statusError : self.stateTint;
  [(tint ?: (SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator))
      setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.5, 0.5)
                                                   cornerRadius:radius];
  frame.lineWidth = tint ? 2.0 : 1.0;
  [frame stroke];
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* Drag: Blender's `numedit_but_TRACKPREVIEW` (the picture follows the finger). */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  if (_locked || _image == nil) {
    return NO;
  }
  _orig = _markerPosition;
  _start = _last = [touch locationInView:self];
  _picked_up = NO;
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_picked_up) {
    if (hypot(p.x - _start.x, p.y - _start.y) <= 4.0) {
      return YES;
    }
    _picked_up = YES;
    _last = p;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  CGFloat dx = p.x - _last.x, dy = p.y - _last.y;
  _last = p;
  if ([self sk_modifiersForEvent:event] & SKModifierShift) {
    dx /= 5.0;
    dy /= 5.0;
  }
  const CGFloat zoom = [self zoom];
  self.markerPosition = CGPointMake(_markerPosition.x - dx / zoom, _markerPosition.y - dy / zoom);
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  self.markerPosition = _orig;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  [SKModifiers.shared consumeLatched];
}

/* VoiceOver: value in pixels; nudge by half a pixel. */

- (void)setupAccessibility
{
  __weak SKTrackPreview *weak = self;
  UIAccessibilityCustomAction * (^nudge)(NSString *, CGFloat, CGFloat) =
      ^UIAccessibilityCustomAction *(NSString *name, CGFloat dx, CGFloat dy) {
        return [[UIAccessibilityCustomAction alloc]
             initWithName:name
            actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
              SKTrackPreview *t = weak;
              if (t == nil || t.locked) {
                return NO;
              }
              [t sendActionsForControlEvents:UIControlEventEditingDidBegin];
              t.markerPosition = CGPointMake(t.markerPosition.x + dx, t.markerPosition.y + dy);
              [t sendActionsForControlEvents:UIControlEventValueChanged];
              [t sendActionsForControlEvents:UIControlEventEditingDidEnd];
              return YES;
            }];
      };
  self.accessibilityCustomActions = @[
    nudge(@"Move marker left half a pixel", -0.5, 0),
    nudge(@"Move marker right half a pixel", 0.5, 0),
    nudge(@"Move marker up half a pixel", 0, -0.5),
    nudge(@"Move marker down half a pixel", 0, 0.5),
  ];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Track preview";
}

- (NSString *)accessibilityValue
{
  return [NSString stringWithFormat:@"Marker at %.1f, %.1f pixels%@%@",
                                    _markerPosition.x,
                                    _markerPosition.y,
                                    _locked ? @", locked" : @"",
                                    _markerDisabled ? @", disabled" : @""];
}

@end

/* -------------------------------------------------------------------- */
/* Preview tile. */

@interface SKPreviewTile () <UIDragInteractionDelegate>
@end

@implementation SKPreviewTile {
  CAGradientLayer *_shimmer;
  UIDragInteraction *_drag_interaction;
  BOOL _moved;
}

+ (CGSize)tileSizeForTraits:(UITraitCollection *)traits
{
  const CGFloat u = SKDrawnUnit(traits);
  const CGFloat thumb = round(96.0 * u);
  const CGFloat caption = ceil([SKTheme smallFontForTraits:traits].lineHeight * 2.0);
  return CGSizeMake(thumb + 8.0 * u, thumb + caption + 14.0 * u);
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _placeholderIcon = @"FILE_BLANK";
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitButton;

  _shimmer = [CAGradientLayer layer];
  _shimmer.startPoint = CGPointMake(0.0, 0.5);
  _shimmer.endPoint = CGPointMake(1.0, 0.5);
  _shimmer.colors = @[
    (id)[UIColor colorWithWhite:1 alpha:0.0].CGColor,
    (id)[UIColor colorWithWhite:1 alpha:0.10].CGColor,
    (id)[UIColor colorWithWhite:1 alpha:0.0].CGColor,
  ];
  _shimmer.locations = @[ @0.0, @0.5, @1.0 ];
  _shimmer.hidden = YES;
  _shimmer.masksToBounds = YES;
  [self.layer addSublayer:_shimmer];
  return self;
}

- (CGSize)intrinsicContentSize
{
  return [SKPreviewTile tileSizeForTraits:self.traitCollection];
}

- (void)setImage:(UIImage *)image
{
  _image = image;
  [self setNeedsDisplay];
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  [self setNeedsDisplay];
}

- (void)setPlaceholderIcon:(NSString *)placeholderIcon
{
  _placeholderIcon = [placeholderIcon copy];
  [self setNeedsDisplay];
}

- (void)setSelected:(BOOL)selected
{
  [super setSelected:selected];
  [self setNeedsDisplay];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (void)setLoading:(BOOL)loading
{
  _loading = loading;
  _shimmer.hidden = !loading;
  [_shimmer removeAllAnimations];
  if (loading && !SKTheme.reduceMotion) {
    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"locations"];
    anim.fromValue = @[ @-1.0, @-0.5, @0.0 ];
    anim.toValue = @[ @1.0, @1.5, @2.0 ];
    anim.duration = 1.4;
    anim.repeatCount = HUGE_VALF;
    [_shimmer addAnimation:anim forKey:@"shimmer"];
  }
  [self setNeedsDisplay];
}

- (void)setDragItemsProvider:(NSArray<UIDragItem *> * (^)(SKPreviewTile *))provider
{
  _dragItemsProvider = [provider copy];
  if (_dragItemsProvider && _drag_interaction == nil) {
    _drag_interaction = [[UIDragInteraction alloc] initWithDelegate:self];
    _drag_interaction.enabled = YES;
    [self addInteraction:_drag_interaction];
  }
  else if (_dragItemsProvider == nil && _drag_interaction) {
    [self removeInteraction:_drag_interaction];
    _drag_interaction = nil;
  }
}

- (CGRect)thumbRect
{
  const CGFloat u = SKDrawnUnit(self.traitCollection);
  const CGRect b = self.bounds;
  const CGFloat side = MIN(b.size.width - 8.0 * u,
                           b.size.height - ceil([SKTheme smallFontForTraits:self.traitCollection]
                                                    .lineHeight *
                                                2.0) -
                               14.0 * u);
  return CGRectMake(CGRectGetMidX(b) - side * 0.5, 4.0 * u, MAX(1.0, side), MAX(1.0, side));
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _shimmer.frame = [self thumbRect];
  _shimmer.cornerRadius = SKTheme.fieldCornerRadius;
  [CATransaction commit];
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  _shimmer.opacity = (float)[self sk_contentAlpha];
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGFloat u = SKDrawnUnit(self.traitCollection);
  const CGRect thumb = [self thumbRect];
  const CGFloat radius = SKTheme.fieldCornerRadius;
  const BOOL selected = self.selected;
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);

  UIBezierPath *thumb_path = [UIBezierPath bezierPathWithRoundedRect:thumb cornerRadius:radius];
  CGContextSaveGState(ctx);
  [thumb_path addClip];
  [SKTheme.section setFill];
  CGContextFillRect(ctx, thumb);
  if (_image) {
    /* Aspect fit, as Blender's preview icons. */
    const CGSize s = _image.size;
    const CGFloat f = MIN(thumb.size.width / MAX(1.0, s.width),
                          thumb.size.height / MAX(1.0, s.height));
    const CGSize d = CGSizeMake(s.width * f, s.height * f);
    [_image drawInRect:CGRectMake(CGRectGetMidX(thumb) - d.width * 0.5,
                                  CGRectGetMidY(thumb) - d.height * 0.5,
                                  d.width,
                                  d.height)];
  }
  else {
    UIImage *icon = [SKIcons icon:_placeholderIcon size:round(thumb.size.width * 0.32)];
    if (icon) {
      const CGSize s = icon.size;
      [[icon imageWithTintColor:SKTheme.labelTertiary]
          drawInRect:CGRectMake(CGRectGetMidX(thumb) - s.width * 0.5,
                                CGRectGetMidY(thumb) - s.height * 0.5,
                                s.width,
                                s.height)];
    }
  }
  if (self.highlighted) {
    CGContextSetRGBFillColor(ctx, 0, 0, 0, 0.2);
    CGContextFillRect(ctx, thumb);
  }
  CGContextRestoreGState(ctx);

  /* Selection ring (accent), state tint, or a hairline. */
  UIColor *tint = self.stateTint;
  if (selected) {
    [SKTheme.highlight setStroke]; /* (-=S=- 12-09: the lit row's blue.) */
    UIBezierPath *ring = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(thumb, -1.5, -1.5)
                                                    cornerRadius:radius + 1.5];
    ring.lineWidth = 2.5;
    [ring stroke];
  }
  else {
    [(tint ?: SKTheme.separator) setStroke];
    UIBezierPath *line = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(thumb, 0.5, 0.5)
                                                    cornerRadius:radius];
    line.lineWidth = tint ? 2.0 : 1.0;
    [line stroke];
  }

  /* Caption: two lines, centered; on an accent capsule when selected (Finder-like). */
  if (_title.length) {
    UIFont *font = [SKTheme smallFontForTraits:self.traitCollection];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.alignment = NSTextAlignmentCenter;
    para.lineBreakMode = NSLineBreakByWordWrapping;
    NSDictionary *attrs = @{
      NSFontAttributeName : font,
      /* -=S=- (12-09): on the lit fill, the lit row's content (yellow, ~7.7:1 on the blue over
       * the dark glass): white on the yellow was 1.8:1. */
      NSForegroundColorAttributeName : selected ? SKTheme.accentContent : SKTheme.labelPrimary,
      NSParagraphStyleAttributeName : para,
    };
    const CGFloat top = CGRectGetMaxY(thumb) + 5.0 * u;
    const CGRect area = CGRectMake(
        self.bounds.origin.x + 2.0 * u, top, self.bounds.size.width - 4.0 * u, font.lineHeight * 2.0 + 1.0);
    const CGRect used = [_title boundingRectWithSize:area.size
                                             options:NSStringDrawingUsesLineFragmentOrigin |
                                                     NSStringDrawingTruncatesLastVisibleLine
                                          attributes:attrs
                                             context:nil];
    if (selected) {
      const CGFloat w = MIN(area.size.width, ceil(used.size.width) + 10.0 * u);
      const CGRect pill = CGRectMake(CGRectGetMidX(area) - w * 0.5,
                                     top - 1.0,
                                     w,
                                     MIN(area.size.height, ceil(used.size.height)) + 2.0);
      [SKTheme.accentFill setFill];
      [[UIBezierPath bezierPathWithRoundedRect:pill cornerRadius:MIN(6.0 * u, pill.size.height * 0.5)]
          fill];
    }
    [_title drawWithRect:area
                 options:NSStringDrawingUsesLineFragmentOrigin |
                         NSStringDrawingTruncatesLastVisibleLine
              attributes:attrs
                 context:nil];
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* Tap: select (haptic once) and send the primary action. */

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
  if (touch == nil || _moved || ![self pointInside:[touch locationInView:self] withEvent:event]) {
    return;
  }
  if (!self.selected) {
    self.selected = YES;
    [self sk_playHaptic:SKHapticEventSelection];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
}

/* Drag out. */

- (NSArray<UIDragItem *> *)dragInteraction:(UIDragInteraction *)interaction
                  itemsForBeginningSession:(id<UIDragSession>)session
{
  if (!self.enabled || _dragItemsProvider == nil) {
    return @[];
  }
  return _dragItemsProvider(self) ?: @[];
}

- (UITargetedDragPreview *)dragInteraction:(UIDragInteraction *)interaction
                     previewForLiftingItem:(UIDragItem *)item
                                   session:(id<UIDragSession>)session
{
  UIDragPreviewParameters *params = [[UIDragPreviewParameters alloc] init];
  params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:[self thumbRect]
                                                  cornerRadius:SKTheme.fieldCornerRadius];
  return [[UITargetedDragPreview alloc] initWithView:self parameters:params];
}

- (void)dragInteraction:(UIDragInteraction *)interaction
    willAnimateLiftWithAnimator:(id<UIDragAnimating>)animator
                        session:(id<UIDragSession>)session
{
  [self sk_playHaptic:SKHapticEventPickUp];
}

/* VoiceOver. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : _title;
}

- (NSString *)accessibilityValue
{
  return _loading ? @"Loading" : nil;
}

- (UIAccessibilityTraits)accessibilityTraits
{
  UIAccessibilityTraits traits = [super accessibilityTraits] | UIAccessibilityTraitButton;
  if (self.selected) {
    traits |= UIAccessibilityTraitSelected;
  }
  return traits;
}

- (NSArray<UIAccessibilityLocationDescriptor *> *)accessibilityDragSourceDescriptors
{
  if (_dragItemsProvider == nil) {
    return nil;
  }
  return @[ [[UIAccessibilityLocationDescriptor alloc]
      initWithName:[NSString stringWithFormat:@"Drag %@", _title ?: @"item"]
              view:self] ];
}

@end

/* -------------------------------------------------------------------- */
/* Preview tile cell. */

@implementation SKPreviewTileCell {
  NSUInteger _load_token;
}

+ (NSString *)reuseIdentifier
{
  return @"SKPreviewTileCell";
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _tile = [[SKPreviewTile alloc] initWithFrame:self.contentView.bounds];
  _tile.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _tile.userInteractionEnabled = NO; /* The collection view selects, drags and opens menus. */
  [self.contentView addSubview:_tile];
  self.isAccessibilityElement = YES;
  return self;
}

- (void)prepareForReuse
{
  [super prepareForReuse];
  _load_token++;
  _tile.image = nil;
  _tile.title = nil;
  _tile.loading = NO;
  _tile.selected = NO;
}

- (void)setSelected:(BOOL)selected
{
  [super setSelected:selected];
  _tile.selected = selected;
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  _tile.highlighted = highlighted;
}

- (void)configureWithTitle:(NSString *)title
                     image:(UIImage *)image
                    loader:(void (^)(void (^)(UIImage *)))loader
{
  const NSUInteger token = ++_load_token;
  _tile.title = title;
  _tile.image = image;
  _tile.loading = (image == nil && loader != nil);
  if (image || loader == nil) {
    return;
  }
  __weak SKPreviewTileCell *weak = self;
  loader(^(UIImage *loaded) {
    void (^apply)(void) = ^{
      SKPreviewTileCell *cell = weak;
      if (cell == nil || cell->_load_token != token) {
        return; /* Reused for another item. */
      }
      SKPreviewTile *tile = cell.tile;
      tile.loading = NO;
      if (SKTheme.reduceMotion) {
        tile.image = loaded;
        return;
      }
      [UIView transitionWithView:tile
                        duration:0.2
                         options:UIViewAnimationOptionTransitionCrossDissolve
                      animations:^{
                        tile.image = loaded;
                      }
                      completion:nil];
    };
    if (NSThread.isMainThread) {
      apply();
    }
    else {
      dispatch_async(dispatch_get_main_queue(), apply);
    }
  });
}

- (NSString *)accessibilityLabel
{
  return _tile.title;
}

- (NSString *)accessibilityValue
{
  return _tile.loading ? @"Loading" : nil;
}

- (UIAccessibilityTraits)accessibilityTraits
{
  return UIAccessibilityTraitButton | (self.selected ? UIAccessibilityTraitSelected : 0);
}

@end

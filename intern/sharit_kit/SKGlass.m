/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKGlass.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

const CGFloat SKSectionCornerRadius = 15.0;

/** A shape's radius drawn as a layer's (before iPadOS 26, and the overlay's shadow). */
static CGFloat sk_layer_radius(SKGlassShape shape, CGFloat minimum_corner_radius, CGRect bounds)
{
  switch (shape) {
    case SKGlassShapeConcentric:
    case SKGlassShapeFixed:
      return minimum_corner_radius;
    case SKGlassShapeSection:
      return SKSectionCornerRadius;
    case SKGlassShapeCapsule:
    case SKGlassShapeCircle:
      break;
  }
  return MIN(bounds.size.width, bounds.size.height) * 0.5;
}

void SKApplyShape(UIView *view, SKGlassShape shape, CGFloat minimum_corner_radius)
{
  if (@available(iOS 26.0, *)) {
    switch (shape) {
      case SKGlassShapeCapsule:
      case SKGlassShapeCircle:
        view.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
        break;
      case SKGlassShapeSection:
      case SKGlassShapeFixed:
        view.cornerConfiguration = [UICornerConfiguration
            configurationWithUniformRadius:[UICornerRadius
                                               fixedRadius:shape == SKGlassShapeSection ?
                                                               SKSectionCornerRadius :
                                                               minimum_corner_radius]];
        break;
      case SKGlassShapeConcentric:
        view.cornerConfiguration = [UICornerConfiguration
            configurationWithUniformRadius:[UICornerRadius
                                               containerConcentricRadiusWithMinimum:
                                                   minimum_corner_radius]];
        break;
    }
    return;
  }
  view.layer.cornerRadius = sk_layer_radius(shape, minimum_corner_radius, view.bounds);
  view.layer.cornerCurve = kCACornerCurveContinuous;
}

@implementation SKGlassView {
  UIVisualEffectView *_effect_view;
  UIView *_opaque_view; /* Reduce Transparency. */
  UIView *_opaque_tint_view; /* Over it: the tint at its own alpha (#solidKeepsTintAlpha). */
  UIView *_dim_view;
  UIView *_content;
}

- (instancetype)initWithStyle:(SKGlassStyle)style shape:(SKGlassShape)shape
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _style = style;
  _shape = shape;
  _minimumCornerRadius = 12.0;
  _materialized = YES;
  self.backgroundColor = UIColor.clearColor;

  _effect_view = [[UIVisualEffectView alloc] initWithEffect:nil];
  _effect_view.frame = self.bounds;
  _effect_view.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                  UIViewAutoresizingFlexibleHeight;
  _effect_view.clipsToBounds = YES;
  [self addSubview:_effect_view];

  _opaque_view = [[UIView alloc] initWithFrame:self.bounds];
  _opaque_view.autoresizingMask = _effect_view.autoresizingMask;
  _opaque_view.backgroundColor = [SKTheme.section colorWithAlphaComponent:0.98];
  _opaque_view.userInteractionEnabled = NO;
  _opaque_view.clipsToBounds = YES;
  [self insertSubview:_opaque_view belowSubview:_effect_view];
  _opaque_tint_view = [[UIView alloc] initWithFrame:_opaque_view.bounds];
  _opaque_tint_view.autoresizingMask = _effect_view.autoresizingMask;
  _opaque_tint_view.userInteractionEnabled = NO;
  _opaque_tint_view.hidden = YES;
  [_opaque_view addSubview:_opaque_tint_view];

  _dim_view = [[UIView alloc] initWithFrame:self.bounds];
  _dim_view.autoresizingMask = _effect_view.autoresizingMask;
  _dim_view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
  _dim_view.userInteractionEnabled = NO;
  _dim_view.hidden = YES;
  [_effect_view.contentView addSubview:_dim_view];

  _content = [[UIView alloc] initWithFrame:self.bounds];
  _content.autoresizingMask = _effect_view.autoresizingMask;
  [_effect_view.contentView addSubview:_content];

  if (style == SKGlassStyleOverlay) {
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.35f;
    self.layer.shadowRadius = 18.0;
    self.layer.shadowOffset = CGSizeMake(0, 8);
  }

  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_accessibilityChanged)
                                             name:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_accessibilityChanged)
                                             name:UIAccessibilityDarkerSystemColorsStatusDidChangeNotification
                                           object:nil];
  /* -=S=- (12-08): over a light canvas the glass is pinned dark (#SKTheme.lightCanvas). */
  [self registerForTraitChanges:@[ SKLightCanvasTrait.class ]
                     withAction:@selector(sk_rebuildEffect)];
  [self sk_rebuildEffect];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
  return [self initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIView *)contentView
{
  return _content;
}

- (void)sk_accessibilityChanged
{
  [self sk_rebuildEffect];
}

- (void)sk_rebuildEffect
{
  const BOOL opaque = SKTheme.reduceTransparency;
  _opaque_view.hidden = !opaque;
  _opaque_view.alpha = _materialized ? 1.0 : 0.0;
  if (!_materialized) {
    _effect_view.effect = nil;
    _effect_view.backgroundColor = nil;
  }
  else if (opaque) {
    _effect_view.effect = nil;
    const BOOL layered = _tint != nil && _solidKeepsTintAlpha;
    _opaque_view.backgroundColor = (_tint && !layered) ?
                                       [_tint colorWithAlphaComponent:0.9] :
                                       [SKTheme.section colorWithAlphaComponent:0.98];
    _opaque_tint_view.hidden = !layered;
    _opaque_tint_view.backgroundColor = layered ? _tint : nil;
  }
  else if (@available(iOS 26.0, *)) {
    UIGlassEffect *glass = [UIGlassEffect
        effectWithStyle:(_style == SKGlassStyleClear) ? UIGlassEffectStyleClear :
                                                        UIGlassEffectStyleRegular];
    glass.interactive = _interactive;
    /* -=S=- (12-08): over a light canvas (Grease Pencil's white one) regular glass turns light
     * with what is behind it, and the kit's white labels and icons vanished on it. There the
     * glass is pinned dark with its own features: a near-black tint when it has none, and the
     * dark style for its material ("obsidian", the user's word). Elsewhere the system's. */
    const BOOL obsidian = SKTheme.lightCanvas;
    glass.tintColor = _tint ?: SKTheme.obsidianTint;
    _effect_view.overrideUserInterfaceStyle = obsidian ? UIUserInterfaceStyleDark :
                                                         UIUserInterfaceStyleUnspecified;
    _effect_view.effect = glass;
  }
  else {
    _effect_view.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    _effect_view.backgroundColor = _tint ? [_tint colorWithAlphaComponent:0.5] : nil;
  }
  _dim_view.hidden = !(_dimmed && _style == SKGlassStyleClear) || opaque;

  if (SKTheme.increaseContrast && _materialized) {
    _effect_view.layer.borderWidth = 1.0;
    _effect_view.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
  }
  else {
    _effect_view.layer.borderWidth = 0.0;
  }
  [self setNeedsLayout];
}

- (void)setMaterialized:(BOOL)materialized animated:(BOOL)animated
{
  if (_materialized == materialized) {
    return;
  }
  _materialized = materialized;
  if (animated && self.window && !SKTheme.reduceMotion) {
    [UIView animateWithDuration:0.2
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                       [self sk_rebuildEffect];
                     }
                     completion:nil];
  }
  else {
    [self sk_rebuildEffect];
  }
}

- (void)setSolidKeepsTintAlpha:(BOOL)keeps
{
  _solidKeepsTintAlpha = keeps;
  [self sk_rebuildEffect];
}

- (void)setInteractive:(BOOL)interactive
{
  _interactive = interactive;
  [self sk_rebuildEffect];
}

- (void)setTint:(UIColor *)tint
{
  _tint = [tint copy];
  [self sk_rebuildEffect];
}

- (void)setDimmed:(BOOL)dimmed
{
  _dimmed = dimmed;
  [self sk_rebuildEffect];
}

- (void)setShape:(SKGlassShape)shape
{
  if (_shape == shape) {
    return;
  }
  _shape = shape;
  [self setNeedsLayout];
}

- (CGFloat)effectiveCornerRadius
{
  if (@available(iOS 26.0, *)) {
    return [_effect_view effectiveRadiusForCorner:UIRectCornerTopLeft];
  }
  return _effect_view.layer.cornerRadius;
}

- (void)setMinimumCornerRadius:(CGFloat)minimumCornerRadius
{
  if (_minimumCornerRadius == minimumCornerRadius) {
    return;
  }
  _minimumCornerRadius = minimumCornerRadius;
  [self setNeedsLayout];
}

- (void)setClipsContentToShape:(BOOL)clipsContentToShape
{
  _clipsContentToShape = clipsContentToShape;
  _content.clipsToBounds = clipsContentToShape;
  if (!clipsContentToShape) {
    _content.layer.cornerRadius = 0.0;
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  if (_clipsContentToShape) {
    /* (The content view fills the glass, so the glass's own corners fit it.) */
    SKApplyShape(_content, _shape, _minimumCornerRadius);
  }
  SKApplyShape(_effect_view, _shape, _minimumCornerRadius);
  SKApplyShape(_opaque_view, _shape, _minimumCornerRadius);
  if (@available(iOS 26.0, *)) {
    /* Corner configuration handles it. */
  }
  else {
    _effect_view.layer.cornerRadius = sk_layer_radius(_shape, _minimumCornerRadius,
                                                      self.bounds);
    _opaque_view.layer.cornerRadius = _effect_view.layer.cornerRadius;
  }
  if (_style == SKGlassStyleOverlay) {
    const CGFloat r = sk_layer_radius(_shape, _minimumCornerRadius, self.bounds);
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:r]
                                .CGPath;
  }
}

@end

@implementation SKGlassContainer {
  UIVisualEffectView *_effect_view;
}

- (instancetype)initWithSpacing:(CGFloat)spacing
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  UIVisualEffect *effect = nil;
  if (@available(iOS 26.0, *)) {
    UIGlassContainerEffect *container = [[UIGlassContainerEffect alloc] init];
    container.spacing = spacing;
    effect = container;
  }
  _effect_view = [[UIVisualEffectView alloc] initWithEffect:effect];
  _effect_view.frame = self.bounds;
  _effect_view.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                  UIViewAutoresizingFlexibleHeight;
  [self addSubview:_effect_view];
  return self;
}

- (UIView *)contentView
{
  return _effect_view.contentView;
}

@end

const CGFloat SKLitRowTintAlpha = 0.26;

SKGlassView *SKMakeHighlightGlass(void)
{
  SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                    shape:SKGlassShapeConcentric];
  glass.minimumCornerRadius = 10.0;
  glass.tint = SKTheme.accentFill;
  glass.interactive = YES;
  glass.solidKeepsTintAlpha = YES;
  glass.userInteractionEnabled = NO;
  return glass;
}

SKGlassView *SKMakeLitRowGlass(void)
{
  SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                    shape:SKGlassShapeConcentric];
  glass.minimumCornerRadius = 10.0;
  glass.tint = [SKTheme.highlight colorWithAlphaComponent:SKLitRowTintAlpha];
  glass.interactive = YES;
  /* Reduce Transparency: the same faint blue, solid (the label keeps its contrast). */
  glass.solidKeepsTintAlpha = YES;
  glass.userInteractionEnabled = NO;
  return glass;
}

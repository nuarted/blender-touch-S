/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKTheme.h"
#import "SKGlass.h" /* (SKLitRowTintAlpha) */

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static UIColor *rgb(int r, int g, int b, CGFloat a)
{
  return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

static UIColor *hex(uint32_t rgba)
{
  return rgb((rgba >> 24) & 0xff, (rgba >> 16) & 0xff, (rgba >> 8) & 0xff, (rgba & 0xff) / 255.0);
}

@implementation SKScaleTrait
+ (CGFloat)defaultValue
{
  return 1.0;
}
+ (NSString *)name
{
  return @"SKScale";
}
+ (NSString *)identifier
{
  return @"org.sharit.kit.scale";
}
+ (BOOL)affectsColorAppearance
{
  return NO;
}
@end

@implementation SKDensityTrait
+ (NSInteger)defaultValue
{
  return SKDensityTouch;
}
+ (NSString *)name
{
  return @"SKDensity";
}
+ (NSString *)identifier
{
  return @"org.sharit.kit.density";
}
+ (BOOL)affectsColorAppearance
{
  return NO;
}
@end

@implementation SKLightCanvasTrait
+ (NSInteger)defaultValue
{
  return 0;
}
+ (NSString *)name
{
  return @"SKLightCanvas";
}
+ (NSString *)identifier
{
  return @"org.sharit.kit.light_canvas";
}
+ (BOOL)affectsColorAppearance
{
  return YES;
}
@end

static BOOL g_light_canvas = NO;
/* (-=S=- 12-09: the light canvas's orange fill, #C45E11 (12-08), is gone: the user asked for the
 * 2D view lit as modeling, the lit row's blue glass and yellow, on its dark glass.) */

@implementation SKTheme

+ (UIColor *)appBackground
{
  return UIColor.blackColor;
}
+ (UIColor *)contentCard
{
  return rgb(0x1c, 0x1c, 0x1e, 1.0);
}
+ (UIColor *)section
{
  return rgb(0x2c, 0x2c, 0x2e, 1.0);
}
+ (UIColor *)fieldFill
{
  return rgb(118, 118, 128, 0.24);
}
+ (UIColor *)fieldFillActive
{
  return rgb(118, 118, 128, 0.40);
}
+ (UIColor *)accent
{
  static UIColor *color = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      (void)traits;
      /* -=S=- (12-09, the user: "anything selected with blue ... I want it to be that yellow"):
       * on the dark interface the accent as a colour of its own (a lit toggle's icon, a check,
       * a link) is the lit menu row's yellow; tints and fills take #highlight's blue. */
      /* (-=S=- 12-09, the user: the 2D Animation view as modeling, "just with the darker
       * interface elements": the same over a light canvas, whose glass stays dark.) */
      return SKTheme.menuHighlightContent;
    }];
  });
  return color;
}
+ (UIColor *)highlight
{
  static UIColor *color = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      /* (The same over a light canvas, the user 12-09: no orange there any more.) */
      return [UIColor.systemBlueColor resolvedColorWithTraitCollection:traits];
    }];
  });
  return color;
}
+ (UIColor *)accentFill
{
  static UIColor *color = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      /* -=S=- (12-09, the user: the lit menu row's "subdued" blue everywhere): on the dark
       * interface the fill is the lit menu row's, the blue at #SKLitRowTintAlpha over what is
       * behind it. */
      /* (Increase Contrast: stronger, 0.42, so "on" stands out from the dark glass beside it.) */
      const BOOL high = traits.accessibilityContrast == UIAccessibilityContrastHigh;
      /* (The same over a light canvas, on its dark glass: the user 12-09.) */
      return [[UIColor.systemBlueColor resolvedColorWithTraitCollection:traits]
          colorWithAlphaComponent:high ? 0.42 : SKLitRowTintAlpha];
    }];
  });
  return color;
}
+ (UIColor *)accentContent
{
  static UIColor *color = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      /* (On the dark interface the lit menu row's yellow, as its label.) */
      return SKTheme.menuHighlightContent; /* (Over a light canvas too: the user 12-09.) */
    }];
  });
  return color;
}
+ (UIColor *)markOrange
{
  return rgb(0xee, 0x6e, 0x0e, 1.0);
}
+ (BOOL)lightCanvas
{
  return g_light_canvas;
}
+ (UIColor *)obsidianTint
{
  /* A near-black with a cool cast, part opaque: the glass keeps its depth and refraction, but
   * its material reads dark whatever is behind it. */
  return g_light_canvas ? rgb(0x0e, 0x0e, 0x12, 0.62) : nil;
}
+ (void)setLightCanvas:(BOOL)light
{
  if (g_light_canvas == light) {
    return;
  }
  g_light_canvas = light;
  /* Every window of the app (the controls' windows, the sheets', the overlays'): the trait,
   * then the kit's views follow (dynamic colours resolve again, registered views update). */
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      [window.traitOverrides setNSIntegerValue:light ? 1 : 0
                                      forTrait:SKLightCanvasTrait.class];
    }
  }
}
+ (UIColor *)menuHighlightContent
{
  /* Read from Blender's tool icon data (`release/datafiles/icons/ops.generic.select_box.dat`:
   * 378 of its 384 vertex colours are 255, 176, 43; the other tool icons use the same). It is
   * not Blender's theme colour for object icons (225, 150, 88). The one place to change it. */
  return rgb(255, 176, 43, 1.0);
}
+ (UIColor *)separator
{
  return rgb(84, 84, 88, 0.6);
}
+ (UIColor *)labelPrimary
{
  return UIColor.labelColor;
}
+ (UIColor *)labelSecondary
{
  return self.increaseContrast ? UIColor.labelColor : UIColor.secondaryLabelColor;
}
+ (UIColor *)labelTertiary
{
  return UIColor.tertiaryLabelColor;
}
+ (UIColor *)viewportTop
{
  return rgb(0x48, 0x48, 0x4c, 1.0);
}
+ (UIColor *)viewportBottom
{
  return rgb(0x26, 0x26, 0x29, 1.0);
}

+ (UIColor *)axisColor:(NSInteger)axis
{
  /* Blender's default theme: axis_x/y/z/w. */
  switch (axis) {
    case 0:
      return hex(0xff3352ff);
    case 1:
      return hex(0x8bdc00ff);
    case 2:
      return hex(0x2890ffff);
    default:
      return hex(0xffffffff);
  }
}

+ (UIColor *)tintForState:(SKPropertyState)state selected:(BOOL)selected
{
  /* Blender's default `wcol_state`, in its priority order (`widget_color_blend_from_flags`). */
  if (state & SKPropertyStateRedAlert) {
    return UIColor.systemRedColor;
  }
  if (state & SKPropertyStateDriven) {
    return selected ? hex(0x9900e6ff) : hex(0x9000ccff);
  }
  if (state & SKPropertyStateChanged) {
    return selected ? hex(0xd26400ff) : hex(0xcc7529ff);
  }
  if (state & SKPropertyStateKeyed) {
    return selected ? hex(0xb29700ff) : hex(0xb3ae36ff);
  }
  if (state & SKPropertyStateAnimated) {
    return selected ? hex(0x38a600ff) : hex(0x53992eff);
  }
  if (state & SKPropertyStateOverridden) {
    return selected ? hex(0x118f8fff) : hex(0x00c3c3ff);
  }
  return nil;
}

+ (UIColor *)statusError
{
  return UIColor.systemRedColor;
}
+ (UIColor *)statusWarning
{
  return UIColor.systemOrangeColor;
}
+ (UIColor *)statusInfo
{
  return UIColor.systemBlueColor;
}
+ (UIColor *)statusSuccess
{
  return UIColor.systemGreenColor;
}

+ (CGFloat)minimumHitSize
{
  return 44.0;
}

static const CGFloat k_row[3] = {28.0, 36.0, 44.0};
static const CGFloat k_control[3] = {26.0, 32.0, 44.0};
static const CGFloat k_floating[3] = {40.0, 44.0, 50.0};
static const CGFloat k_padding[3] = {8.0, 10.0, 12.0};
static const CGFloat k_body[3] = {13.0, 14.0, 15.0};
static const CGFloat k_small[3] = {11.0, 12.0, 13.0};
static const CGFloat k_icon[3] = {14.0, 16.0, 18.0};

static NSInteger density_index(SKDensity density)
{
  return MAX(0, MIN(2, (NSInteger)density));
}

+ (CGFloat)rowHeightForDensity:(SKDensity)density scale:(CGFloat)scale
{
  return round(k_row[density_index(density)] * scale);
}
+ (CGFloat)controlHeightForDensity:(SKDensity)density scale:(CGFloat)scale
{
  return round(k_control[density_index(density)] * scale);
}
+ (CGFloat)floatingButtonSizeForDensity:(SKDensity)density
{
  return k_floating[density_index(density)];
}
+ (CGFloat)paddingForDensity:(SKDensity)density
{
  return k_padding[density_index(density)];
}
+ (CGFloat)iconSizeForDensity:(SKDensity)density scale:(CGFloat)scale
{
  return round(k_icon[density_index(density)] * scale);
}

+ (CGFloat)fieldCornerRadius
{
  return 8.0;
}
+ (CGFloat)sectionCornerRadius
{
  return 12.0;
}
+ (CGFloat)cardCornerRadius
{
  return 10.0;
}

+ (SKDensity)densityForTraits:(UITraitCollection *)traits
{
  return (SKDensity)[traits valueForNSIntegerTrait:SKDensityTrait.class];
}
+ (CGFloat)scaleForTraits:(UITraitCollection *)traits
{
  return [self clampScale:[traits valueForCGFloatTrait:SKScaleTrait.class]];
}

/** Dynamic Type grows text (and rows) up to two steps past the Touch density. */
static CGFloat dynamic_type_factor(UITraitCollection *traits)
{
  const CGFloat base = 17.0;
  UIFontMetrics *metrics = [UIFontMetrics metricsForTextStyle:UIFontTextStyleBody];
  const CGFloat scaled = [metrics scaledValueForValue:base compatibleWithTraitCollection:traits];
  /* Touch body is 15 pt; two Dynamic Type steps past it is about 17.5 pt, 1.25 × Balanced. */
  return MAX(1.0, MIN(scaled / base, 1.25));
}

+ (CGFloat)rowHeightForTraits:(UITraitCollection *)traits
{
  return [self rowHeightForDensity:[self densityForTraits:traits]
                             scale:[self scaleForTraits:traits] * dynamic_type_factor(traits)];
}
+ (CGFloat)controlHeightForTraits:(UITraitCollection *)traits
{
  return [self controlHeightForDensity:[self densityForTraits:traits]
                                 scale:[self scaleForTraits:traits] * dynamic_type_factor(traits)];
}
+ (CGFloat)iconSizeForTraits:(UITraitCollection *)traits
{
  return [self iconSizeForDensity:[self densityForTraits:traits]
                            scale:[self scaleForTraits:traits]];
}

static CGFloat font_size(const CGFloat table[3], UITraitCollection *traits)
{
  return round(table[density_index([SKTheme densityForTraits:traits])] *
               [SKTheme scaleForTraits:traits] * dynamic_type_factor(traits) * 2.0) /
         2.0;
}

static BOOL bold_text(void)
{
  return UIAccessibilityIsBoldTextEnabled();
}

+ (UIFont *)bodyFontForTraits:(UITraitCollection *)traits
{
  return [UIFont systemFontOfSize:font_size(k_body, traits)
                           weight:bold_text() ? UIFontWeightSemibold : UIFontWeightRegular];
}
+ (UIFont *)smallFontForTraits:(UITraitCollection *)traits
{
  return [UIFont systemFontOfSize:font_size(k_small, traits)
                           weight:bold_text() ? UIFontWeightSemibold : UIFontWeightRegular];
}
+ (UIFont *)titleFontForTraits:(UITraitCollection *)traits
{
  return [UIFont systemFontOfSize:font_size(k_body, traits)
                           weight:bold_text() ? UIFontWeightBold : UIFontWeightSemibold];
}
+ (UIFont *)numberFontForTraits:(UITraitCollection *)traits
{
  return [UIFont monospacedDigitSystemFontOfSize:font_size(k_body, traits)
                                          weight:bold_text() ? UIFontWeightSemibold :
                                                               UIFontWeightRegular];
}
+ (UIFont *)monoFontForTraits:(UITraitCollection *)traits
{
  return [UIFont monospacedSystemFontOfSize:font_size(k_small, traits)
                                     weight:bold_text() ? UIFontWeightSemibold :
                                                          UIFontWeightRegular];
}

+ (CGFloat)clampScale:(CGFloat)scale
{
  if (!(scale > 0.0)) {
    return 1.0;
  }
  return MAX(0.75, MIN(2.0, scale));
}

static NSInteger g_reduce_transparency_bench = -1;

+ (BOOL)reduceTransparency
{
  if (g_reduce_transparency_bench >= 0) {
    return g_reduce_transparency_bench != 0;
  }
  return UIAccessibilityIsReduceTransparencyEnabled();
}
+ (void)setReduceTransparencyForBench:(NSInteger)state
{
  g_reduce_transparency_bench = state < 0 ? -1 : (state ? 1 : 0);
  /* (What the system posts when the setting changes: the glass views listen for it.) */
  [NSNotificationCenter.defaultCenter
      postNotificationName:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                    object:nil];
}
+ (BOOL)increaseContrast
{
  return UIAccessibilityDarkerSystemColorsEnabled();
}
+ (BOOL)reduceMotion
{
  return UIAccessibilityIsReduceMotionEnabled();
}
+ (BOOL)buttonShapes
{
  return UIAccessibilityButtonShapesEnabled();
}

+ (void)animate:(void (^)(void))animations completion:(void (^)(BOOL))completion
{
  if (self.reduceMotion) {
    [UIView animateWithDuration:0.2
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
    return;
  }
  [UIView animateWithDuration:0.35
                          delay:0.0
         usingSpringWithDamping:1.0
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:completion];
}

@end

@implementation UIView (SKTraits)

- (void)sk_registerForKitTraitChanges:(SEL)action
{
  [self registerForTraitChanges:@[
    SKScaleTrait.class,
    SKDensityTrait.class,
    UITraitPreferredContentSizeCategory.class,
    UITraitLegibilityWeight.class,
    UITraitAccessibilityContrast.class,
    SKLightCanvasTrait.class,
  ]
                     withAction:action];
}

- (void)sk_setScale:(CGFloat)scale
{
  [self.traitOverrides setCGFloatValue:[SKTheme clampScale:scale] forTrait:SKScaleTrait.class];
}

- (void)sk_setDensity:(SKDensity)density
{
  [self.traitOverrides setNSIntegerValue:density forTrait:SKDensityTrait.class];
}

@end

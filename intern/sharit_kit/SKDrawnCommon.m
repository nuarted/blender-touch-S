/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKDrawnCommon.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/* Color math: `hsv_to_rgb`, `rgb_to_hsv`, `hsl_to_rgb`, `rgb_to_hsl` from `math_color.cc`. */

static CGFloat hue_wrap(CGFloat h)
{
  h = fmod(h, 1.0);
  return h < 0.0 ? h + 1.0 : h;
}

void SKHSVToRGB(CGFloat h, CGFloat s, CGFloat v, CGFloat *r_r, CGFloat *r_g, CGFloat *r_b)
{
  h = (h == 1.0) ? 1.0 : hue_wrap(h);
  const CGFloat nr = SKClamp(fabs(h * 6.0 - 3.0) - 1.0, 0.0, 1.0);
  const CGFloat ng = SKClamp(2.0 - fabs(h * 6.0 - 2.0), 0.0, 1.0);
  const CGFloat nb = SKClamp(2.0 - fabs(h * 6.0 - 4.0), 0.0, 1.0);
  *r_r = ((nr - 1.0) * s + 1.0) * v;
  *r_g = ((ng - 1.0) * s + 1.0) * v;
  *r_b = ((nb - 1.0) * s + 1.0) * v;
}

void SKRGBToHSV(CGFloat r, CGFloat g, CGFloat b, CGFloat *r_h, CGFloat *r_s, CGFloat *r_v)
{
  CGFloat k = 0.0;
  if (g < b) {
    const CGFloat t = g;
    g = b;
    b = t;
    k = -1.0;
  }
  CGFloat min_gb = b;
  if (r < g) {
    const CGFloat t = r;
    r = g;
    g = t;
    k = -2.0 / 6.0 - k;
    min_gb = MIN(g, b);
  }
  const CGFloat chroma = r - min_gb;
  *r_h = fabs(k + (g - b) / (6.0 * chroma + 1e-20));
  *r_s = chroma / (r + 1e-20);
  *r_v = r;
}

void SKHSLToRGB(CGFloat h, CGFloat s, CGFloat l, CGFloat *r_r, CGFloat *r_g, CGFloat *r_b)
{
  h = (h == 1.0) ? 1.0 : hue_wrap(h);
  const CGFloat nr = SKClamp(fabs(h * 6.0 - 3.0) - 1.0, 0.0, 1.0);
  const CGFloat ng = SKClamp(2.0 - fabs(h * 6.0 - 2.0), 0.0, 1.0);
  const CGFloat nb = SKClamp(2.0 - fabs(h * 6.0 - 4.0), 0.0, 1.0);
  const CGFloat chroma = (1.0 - fabs(2.0 * l - 1.0)) * s;
  *r_r = (nr - 0.5) * chroma + l;
  *r_g = (ng - 0.5) * chroma + l;
  *r_b = (nb - 0.5) * chroma + l;
}

void SKRGBToHSL(CGFloat r, CGFloat g, CGFloat b, CGFloat *r_h, CGFloat *r_s, CGFloat *r_l)
{
  const CGFloat cmax = MAX(r, MAX(g, b));
  const CGFloat cmin = MIN(r, MIN(g, b));
  CGFloat h, s;
  const CGFloat l = MIN(1.0, (cmax + cmin) / 2.0);
  if (cmax == cmin) {
    h = s = 0.0;
  }
  else {
    const CGFloat d = cmax - cmin;
    s = l > 0.5 ? d / (2.0 - cmax - cmin) : d / (cmax + cmin);
    if (cmax == r) {
      h = (g - b) / d + (g < b ? 6.0 : 0.0);
    }
    else if (cmax == g) {
      h = (b - r) / d + 2.0;
    }
    else {
      h = (r - g) / d + 4.0;
    }
  }
  *r_h = h / 6.0;
  *r_s = s;
  *r_l = l;
}

void SKColorGetRGBA(UIColor *color, CGFloat rgba[4])
{
  if (![color getRed:&rgba[0] green:&rgba[1] blue:&rgba[2] alpha:&rgba[3]]) {
    CGFloat white = 0.0;
    if ([color getWhite:&white alpha:&rgba[3]]) {
      rgba[0] = rgba[1] = rgba[2] = white;
    }
    else {
      rgba[0] = rgba[1] = rgba[2] = 0.0;
      rgba[3] = 1.0;
    }
  }
}

CGFloat SKLuma(CGFloat r, CGFloat g, CGFloat b)
{
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

NSString *SKColorHexString(UIColor *color)
{
  CGFloat c[4];
  SKColorGetRGBA(color, c);
  return [NSString stringWithFormat:@"%02X%02X%02X",
                                    (int)lround(SKClamp(c[0], 0.0, 1.0) * 255.0),
                                    (int)lround(SKClamp(c[1], 0.0, 1.0) * 255.0),
                                    (int)lround(SKClamp(c[2], 0.0, 1.0) * 255.0)];
}

NSString *SKColorAccessibilityValue(UIColor *color, BOOL with_alpha)
{
  CGFloat c[4];
  SKColorGetRGBA(color, c);
  if (with_alpha) {
    return [NSString stringWithFormat:@"R %.3f, G %.3f, B %.3f, A %.2f, hex %@",
                                      c[0], c[1], c[2], c[3], SKColorHexString(color)];
  }
  return [NSString stringWithFormat:@"R %.3f, G %.3f, B %.3f, hex %@",
                                    c[0], c[1], c[2], SKColorHexString(color)];
}

/* -------------------------------------------------------------------- */
/* Drawing. */

CGColorSpaceRef SKDrawnColorSpace(void)
{
  static CGColorSpaceRef space = NULL;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  });
  return space;
}

void SKDrawCheckerboard(CGContextRef ctx, CGRect rect, CGFloat cell)
{
  CGContextSaveGState(ctx);
  CGContextClipToRect(ctx, rect);
  CGContextSetRGBFillColor(ctx, 100.0 / 255.0, 100.0 / 255.0, 100.0 / 255.0, 1.0);
  CGContextFillRect(ctx, rect);
  CGContextSetRGBFillColor(ctx, 160.0 / 255.0, 160.0 / 255.0, 160.0 / 255.0, 1.0);
  const NSInteger cols = (NSInteger)ceil(rect.size.width / cell);
  const NSInteger rows = (NSInteger)ceil(rect.size.height / cell);
  for (NSInteger y = 0; y < rows; y++) {
    for (NSInteger x = (y & 1); x < cols; x += 2) {
      CGContextFillRect(ctx,
                        CGRectMake(rect.origin.x + x * cell, rect.origin.y + y * cell, cell, cell));
    }
  }
  CGContextRestoreGState(ctx);
}

CGImageRef SKCreateImage(size_t width,
                         size_t height,
                         void (^fill)(uint8_t *pixels, size_t bytes_per_row))
{
  if (width == 0 || height == 0) {
    return NULL;
  }
  const size_t bpr = width * 4;
  CGContextRef ctx = CGBitmapContextCreate(NULL,
                                           width,
                                           height,
                                           8,
                                           bpr,
                                           SKDrawnColorSpace(),
                                           (CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                               kCGBitmapByteOrder32Big);
  if (ctx == NULL) {
    return NULL;
  }
  uint8_t *data = CGBitmapContextGetData(ctx);
  fill(data, CGBitmapContextGetBytesPerRow(ctx));
  CGImageRef image = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  return image;
}

CGFloat SKDrawnUnit(UITraitCollection *traits)
{
  return [SKTheme iconSizeForTraits:traits] / 16.0;
}

/* -------------------------------------------------------------------- */
/* Accessibility element. */

@implementation SKDrawnAXElement

- (CGRect)accessibilityFrameInContainerSpace
{
  return _frameProvider ? _frameProvider() : CGRectZero;
}

- (CGRect)accessibilityFrame
{
  id container = self.accessibilityContainer;
  if (_frameProvider && [container isKindOfClass:UIView.class]) {
    return UIAccessibilityConvertFrameToScreenCoordinates(_frameProvider(), (UIView *)container);
  }
  return [super accessibilityFrame];
}

- (NSString *)accessibilityValue
{
  return _valueProvider ? _valueProvider() : [super accessibilityValue];
}

- (UIAccessibilityTraits)accessibilityTraits
{
  UIAccessibilityTraits traits = [super accessibilityTraits];
  if (_onIncrement) {
    traits |= UIAccessibilityTraitAdjustable;
  }
  return traits;
}

- (void)accessibilityIncrement
{
  if (_onIncrement) {
    _onIncrement();
  }
}

- (void)accessibilityDecrement
{
  if (_onDecrement) {
    _onDecrement();
  }
}

- (BOOL)accessibilityActivate
{
  return _onActivate ? _onActivate() : NO;
}

@end

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Drawing: the histogram is Core Graphics paths over 256 bins. The waveform and vectorscope
 * splat the downsampled points into a density buffer at the view's pixel size and turn it into
 * one bitmap, rebuilt only when the data, mode, scale or size change. Blender draws every pixel
 * of the image as a point on the GPU; Blender-size images will move to Metal later, and this CPU
 * path stays for the gallery and small previews.
 */

#import "SKScopes.h"
#import "SKDrawnCommon.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/* Shared helpers. */

/** `rgb_to_yuv`, `BLI_YUV_ITU_BT709`. */
static void rgb_to_yuv709(CGFloat r, CGFloat g, CGFloat b, CGFloat *y, CGFloat *u, CGFloat *v)
{
  *y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  *u = -0.09991 * r - 0.33609 * g + 0.436 * b;
  *v = 0.615 * r - 0.55861 * g - 0.05639 * b;
}

/** `yuv_to_rgb`, `BLI_YUV_ITU_BT709`. */
static void yuv709_to_rgb(CGFloat y, CGFloat u, CGFloat v, CGFloat *r, CGFloat *g, CGFloat *b)
{
  *r = y + 1.28033 * v;
  *g = y - 0.21482 * u - 0.38059 * v;
  *b = y + 2.12798 * u;
}

static NSString *hue_name(CGFloat hue)
{
  static NSString *const names[12] = {@"red",
                                      @"orange",
                                      @"yellow",
                                      @"yellow-green",
                                      @"green",
                                      @"spring green",
                                      @"cyan",
                                      @"azure",
                                      @"blue",
                                      @"violet",
                                      @"magenta",
                                      @"rose"};
  const NSInteger i = ((NSInteger)lround(hue * 12.0)) % 12;
  return names[i];
}

static void draw_scope_backdrop(CGRect r)
{
  [UIColor.blackColor setFill];
  [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:SKTheme.fieldCornerRadius] fill];
}

static void draw_scope_frame(CGRect r, UIColor *_Nullable tint)
{
  [(tint ?: (SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator))
      setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, 0.5, 0.5)
                                                   cornerRadius:SKTheme.fieldCornerRadius];
  frame.lineWidth = tint ? 2.0 : 1.0;
  [frame stroke];
}

static void draw_placeholder(CGRect r, UITraitCollection *traits)
{
  NSDictionary *attrs = @{
    NSFontAttributeName : [SKTheme smallFontForTraits:traits],
    NSForegroundColorAttributeName : SKTheme.labelTertiary,
  };
  NSString *text = @"No image";
  const CGSize s = [text sizeWithAttributes:attrs];
  [text drawAtPoint:CGPointMake(CGRectGetMidX(r) - s.width * 0.5, CGRectGetMidY(r) - s.height * 0.5)
      withAttributes:attrs];
}

static void draw_bitmap(CGImageRef image, CGRect r)
{
  [[UIImage imageWithCGImage:image] drawInRect:r];
}

/* -------------------------------------------------------------------- */
/* Data. */

static NSInteger g_max_side = 256;

@implementation SKScopeData {
  uint8_t *_rgba; /* Straight RGBA8, sampleWidth × sampleHeight. */
  @public
  float _hist[5][256]; /* R, G, B, A, luma. */
}

+ (NSInteger)maximumSampleSide
{
  return g_max_side;
}

+ (void)setMaximumSampleSide:(NSInteger)side
{
  g_max_side = MAX(16, side);
}

- (void)dealloc
{
  free(_rgba);
}

static void sample_size(NSInteger w, NSInteger h, NSInteger *r_w, NSInteger *r_h)
{
  const CGFloat f = MIN(1.0, (CGFloat)g_max_side / MAX(w, h));
  *r_w = MAX(1, (NSInteger)lround(w * f));
  *r_h = MAX(1, (NSInteger)lround(h * f));
}

+ (instancetype)dataWithImage:(CGImageRef)image
{
  const NSInteger w = (NSInteger)CGImageGetWidth(image), h = (NSInteger)CGImageGetHeight(image);
  if (w <= 0 || h <= 0) {
    return nil;
  }
  NSInteger sw, sh;
  sample_size(w, h, &sw, &sh);
  CGContextRef ctx = CGBitmapContextCreate(NULL,
                                           (size_t)sw,
                                           (size_t)sh,
                                           8,
                                           (size_t)sw * 4,
                                           SKDrawnColorSpace(),
                                           (CGBitmapInfo)kCGImageAlphaPremultipliedLast |
                                               kCGBitmapByteOrder32Big);
  if (ctx == NULL) {
    return nil;
  }
  CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
  CGContextDrawImage(ctx, CGRectMake(0, 0, sw, sh), image);
  uint8_t *src = CGBitmapContextGetData(ctx);
  const size_t bpr = CGBitmapContextGetBytesPerRow(ctx);
  SKScopeData *data = [[SKScopeData alloc] init];
  data->_sampleWidth = sw;
  data->_sampleHeight = sh;
  data->_rgba = malloc((size_t)(sw * sh * 4));
  for (NSInteger y = 0; y < sh; y++) {
    for (NSInteger x = 0; x < sw; x++) {
      const uint8_t *p = src + y * bpr + x * 4;
      uint8_t *q = data->_rgba + (y * sw + x) * 4;
      const int a = p[3];
      for (int c = 0; c < 3; c++) {
        q[c] = (a == 0) ? 0 : (uint8_t)MIN(255, (p[c] * 255 + a / 2) / a); /* Un-premultiply. */
      }
      q[3] = (uint8_t)a;
    }
  }
  CGContextRelease(ctx);
  [data computeStatistics];
  return data;
}

+ (instancetype)dataWithRGBA:(const uint8_t *)pixels
                       width:(NSInteger)width
                      height:(NSInteger)height
                 bytesPerRow:(NSInteger)bytes_per_row
{
  if (pixels == NULL || width <= 0 || height <= 0) {
    return nil;
  }
  NSInteger sw, sh;
  sample_size(width, height, &sw, &sh);
  SKScopeData *data = [[SKScopeData alloc] init];
  data->_sampleWidth = sw;
  data->_sampleHeight = sh;
  data->_rgba = malloc((size_t)(sw * sh * 4));
  /* Nearest sample per cell: O(samples), whatever the source size. */
  for (NSInteger y = 0; y < sh; y++) {
    const NSInteger sy = MIN(height - 1, (NSInteger)((y + 0.5) * height / sh));
    for (NSInteger x = 0; x < sw; x++) {
      const NSInteger sx = MIN(width - 1, (NSInteger)((x + 0.5) * width / sw));
      memcpy(data->_rgba + (y * sw + x) * 4, pixels + sy * bytes_per_row + sx * 4, 4);
    }
  }
  [data computeStatistics];
  return data;
}

- (const uint8_t *)samples
{
  return _rgba;
}

- (void)computeStatistics
{
  const NSInteger n = _sampleWidth * _sampleHeight;
  memset(_hist, 0, sizeof(_hist));
  double sum_l = 0.0, sum_s = 0.0;
  NSInteger lo = 0, hi = 0;
  CGFloat min_l = 1.0, max_l = 0.0;
  double hue_w[36] = {0};
  for (NSInteger i = 0; i < n; i++) {
    const uint8_t *p = _rgba + i * 4;
    const CGFloat r = p[0] / 255.0, g = p[1] / 255.0, b = p[2] / 255.0;
    const CGFloat l = SKLuma(r, g, b);
    _hist[0][p[0]] += 1.0f;
    _hist[1][p[1]] += 1.0f;
    _hist[2][p[2]] += 1.0f;
    _hist[3][p[3]] += 1.0f;
    _hist[4][(int)lround(SKClamp(l, 0.0, 1.0) * 255.0)] += 1.0f;
    sum_l += l;
    min_l = MIN(min_l, l);
    max_l = MAX(max_l, l);
    if (l <= 1.0 / 255.0) {
      lo++;
    }
    if (l >= 254.0 / 255.0) {
      hi++;
    }
    CGFloat h, s, v;
    SKRGBToHSV(r, g, b, &h, &s, &v);
    sum_s += s;
    hue_w[((NSInteger)(h * 36.0)) % 36] += s * v;
  }
  _meanLuma = n ? sum_l / n : 0.0;
  _minLuma = n ? min_l : 0.0;
  _maxLuma = n ? max_l : 0.0;
  _clippedShadows = n ? (CGFloat)lo / n : 0.0;
  _clippedHighlights = n ? (CGFloat)hi / n : 0.0;
  _meanSaturation = n ? sum_s / n : 0.0;
  NSInteger best = 0;
  double total = 0.0;
  for (int i = 0; i < 36; i++) {
    total += hue_w[i];
    if (hue_w[i] > hue_w[best]) {
      best = i;
    }
  }
  _dominantHue = (n && total / n > 0.02) ? (best + 0.5) / 36.0 : -1.0;
}

@end

/* -------------------------------------------------------------------- */
/* Shared vertical-drag scaling (histogram `ymax`, waveform `wavefrm_yfac`). */

typedef struct SKScopeDrag {
  CGFloat orig;
  CGFloat last_y;
  CGFloat start_y;
  BOOL picked_up;
  int limit_side;
} SKScopeDrag;

/* -------------------------------------------------------------------- */
/* Histogram. */

@implementation SKHistogramView {
  SKScopeDrag _drag;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _yScale = 1.0;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitImage | UIAccessibilityTraitAdjustable;
  return self;
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, round(120.0 * SKDrawnUnit(self.traitCollection)));
}

- (void)setData:(SKScopeData *)data
{
  _data = data;
  [self setNeedsDisplay];
}

- (void)setMode:(SKHistogramMode)mode
{
  _mode = mode;
  [self setNeedsDisplay];
}

- (void)setShowsLines:(BOOL)showsLines
{
  _showsLines = showsLines;
  [self setNeedsDisplay];
}

- (void)setLogarithmic:(BOOL)logarithmic
{
  _logarithmic = logarithmic;
  [self setNeedsDisplay];
}

- (void)setYScale:(CGFloat)yScale
{
  _yScale = SKClamp(yScale, 0.1, 100.0);
  [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  draw_scope_backdrop(b);
  const CGRect r = CGRectInset(b, 1.0, 1.0);

  /* Grid: 4 lines each way (`HISTOGRAM_TOT_GRID_LINES`). */
  CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.08);
  CGContextSetLineWidth(ctx, 1.0);
  for (int i = 1; i < 4; i++) {
    const CGFloat x = r.origin.x + r.size.width * i / 4.0;
    const CGFloat y = r.origin.y + r.size.height * i / 4.0;
    CGContextMoveToPoint(ctx, x, r.origin.y);
    CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(r));
    CGContextMoveToPoint(ctx, r.origin.x, y);
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(r), y);
  }
  CGContextStrokePath(ctx);

  SKScopeData *data = _data;
  if (data == nil) {
    draw_placeholder(r, self.traitCollection);
  }
  else {
    int channels[3];
    CGFloat colors[3][4];
    int count = 0;
    switch (_mode) {
      case SKHistogramModeLuma:
        channels[count] = 4;
        memcpy(colors[count++], (CGFloat[4]){1, 1, 1, 0.75}, sizeof(CGFloat[4]));
        break;
      case SKHistogramModeRGB:
      case SKHistogramModeR:
      case SKHistogramModeG:
      case SKHistogramModeB:
        for (int c = 0; c < 3; c++) {
          if (_mode != SKHistogramModeRGB && _mode != SKHistogramModeR + c) {
            continue;
          }
          channels[count] = c;
          CGFloat col[4] = {c == 0, c == 1, c == 2, 0.75};
          memcpy(colors[count++], col, sizeof(col));
        }
        break;
      case SKHistogramModeAlpha:
        channels[count] = 3;
        memcpy(colors[count++], (CGFloat[4]){1, 1, 1, 0.5}, sizeof(CGFloat[4]));
        break;
    }
    /* Normalize all shown channels by the same maximum so they compare. */
    float max = 1.0f;
    for (int k = 0; k < count; k++) {
      for (int i = 0; i < 256; i++) {
        max = MAX(max, data->_hist[channels[k]][i]);
      }
    }
    CGContextSaveGState(ctx);
    [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:SKTheme.fieldCornerRadius] addClip];
    for (int k = 0; k < count; k++) {
      CGMutablePathRef line = CGPathCreateMutable();
      for (int i = 0; i < 256; i++) {
        CGFloat v = data->_hist[channels[k]][i] / max;
        if (_logarithmic) {
          v = log1p(99.0 * v) / log(100.0);
        }
        const CGFloat x = r.origin.x + r.size.width * i / 255.0;
        const CGFloat y = CGRectGetMaxY(r) - v * r.size.height * _yScale;
        if (i == 0) {
          CGPathMoveToPoint(line, NULL, x, y);
        }
        else {
          CGPathAddLineToPoint(line, NULL, x, y);
        }
      }
      CGContextSetRGBFillColor(ctx, colors[k][0], colors[k][1], colors[k][2], colors[k][3]);
      CGContextSetRGBStrokeColor(ctx, colors[k][0], colors[k][1], colors[k][2], colors[k][3]);
      if (_showsLines) {
        CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
        CGContextAddPath(ctx, line);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextStrokePath(ctx);
      }
      else {
        /* Additive fill (as Blender), then a faint dark outline. */
        CGMutablePathRef fill = CGPathCreateMutableCopy(line);
        CGPathAddLineToPoint(fill, NULL, CGRectGetMaxX(r), CGRectGetMaxY(r));
        CGPathAddLineToPoint(fill, NULL, r.origin.x, CGRectGetMaxY(r));
        CGPathCloseSubpath(fill);
        CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
        CGContextAddPath(ctx, fill);
        CGContextFillPath(ctx);
        CGPathRelease(fill);
        CGContextSetBlendMode(ctx, kCGBlendModeNormal);
        CGContextAddPath(ctx, line);
        CGContextSetRGBStrokeColor(ctx, 0, 0, 0, 0.25);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextStrokePath(ctx);
      }
      CGContextSetBlendMode(ctx, kCGBlendModeNormal);
      CGPathRelease(line);
    }
    CGContextRestoreGState(ctx);
  }
  draw_scope_frame(b, self.stateTint);
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* Vertical drag: Blender's `numedit_but_HISTOGRAM`. */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  _drag = (SKScopeDrag){_yScale, p.y, p.y, NO, 0};
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_drag.picked_up) {
    if (fabs(p.y - _drag.start_y) <= 4.0) {
      return YES;
    }
    _drag.picked_up = YES;
    _drag.last_y = p.y;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  const CGFloat dy = -(p.y - _drag.last_y); /* Up is positive, as Blender's y. */
  _drag.last_y = p.y;
  const CGFloat yfac = MIN(_yScale * _yScale, 1.0) * 0.5;
  const CGFloat raw = _yScale + dy * 0.1 * yfac;
  const int side = raw <= 0.1 ? -1 : (raw >= 100.0 ? 1 : 0);
  if (side != 0 && side != _drag.limit_side) {
    [self sk_playHaptic:SKHapticEventLimit];
  }
  _drag.limit_side = side;
  self.yScale = raw;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_drag.picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  self.yScale = _drag.orig;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
}

/* VoiceOver. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  static NSString *const modes[6] = {@"Luma", @"RGB", @"Red", @"Green", @"Blue", @"Alpha"};
  return [NSString stringWithFormat:@"%@ histogram", modes[MAX(0, MIN(5, _mode))]];
}

- (NSString *)accessibilityValue
{
  SKScopeData *d = _data;
  if (d == nil) {
    return @"No image";
  }
  return [NSString stringWithFormat:@"Mean luma %.0f%%, %.0f%% clipped shadows, %.0f%% clipped "
                                    @"highlights, scale %.2f",
                                    d.meanLuma * 100.0,
                                    d.clippedShadows * 100.0,
                                    d.clippedHighlights * 100.0,
                                    _yScale];
}

- (void)accessibilityIncrement
{
  self.yScale = _yScale * 1.25;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)accessibilityDecrement
{
  self.yScale = _yScale / 1.25;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

@end

/* -------------------------------------------------------------------- */
/* Density splatting shared by the waveform and vectorscope. */

typedef struct SKPointCloud {
  NSInteger w, h;
  float *acc; /* 4 floats per pixel: r, g, b weights and the hit count. */
} SKPointCloud;

static SKPointCloud density_new(NSInteger w, NSInteger h)
{
  SKPointCloud d = {w, h, calloc((size_t)(w * h * 4), sizeof(float))};
  return d;
}

/** Bilinear splat of one point (pixel coordinates) with a color. */
static void density_splat(SKPointCloud *d, CGFloat x, CGFloat y, float r, float g, float b)
{
  const NSInteger x0 = (NSInteger)floor(x - 0.5), y0 = (NSInteger)floor(y - 0.5);
  const float fx = (float)(x - 0.5 - x0), fy = (float)(y - 0.5 - y0);
  const float w[4] = {(1 - fx) * (1 - fy), fx * (1 - fy), (1 - fx) * fy, fx * fy};
  const NSInteger xs[4] = {x0, x0 + 1, x0, x0 + 1};
  const NSInteger ys[4] = {y0, y0, y0 + 1, y0 + 1};
  for (int k = 0; k < 4; k++) {
    if (xs[k] < 0 || ys[k] < 0 || xs[k] >= d->w || ys[k] >= d->h) {
      continue;
    }
    float *p = d->acc + (ys[k] * d->w + xs[k]) * 4;
    p[0] += r * w[k];
    p[1] += g * w[k];
    p[2] += b * w[k];
    p[3] += w[k];
  }
}

/** Density to an image: color = average color × (1 − e^(−hits × gain)). */
static CGImageRef density_image(const SKPointCloud *d, float gain) CF_RETURNS_RETAINED
{
  return SKCreateImage((size_t)d->w, (size_t)d->h, ^(uint8_t *pixels, size_t bpr) {
    for (NSInteger y = 0; y < d->h; y++) {
      for (NSInteger x = 0; x < d->w; x++) {
        const float *p = d->acc + (y * d->w + x) * 4;
        uint8_t *q = pixels + y * bpr + x * 4;
        if (p[3] <= 0.0f) {
          q[0] = q[1] = q[2] = q[3] = 0;
          continue;
        }
        const float a = 1.0f - expf(-p[3] * gain);
        for (int c = 0; c < 3; c++) {
          /* Additive channel weights can exceed the hit count (overlaid RGB): keep them. */
          const float v = MIN(1.0f, p[c] / p[3]);
          q[c] = (uint8_t)lroundf(v * a * 255.0f);
        }
        q[3] = (uint8_t)lroundf(a * 255.0f);
      }
    }
  });
}

/* -------------------------------------------------------------------- */
/* Waveform. */

@implementation SKWaveformView {
  CGImageRef _cloud;
  CGSize _cloud_size;
  BOOL _cloud_dirty;
  SKScopeDrag _drag;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _yScale = 1.0;
  _pointAlpha = 0.3;
  _cloud_dirty = YES;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.accessibilityTraits = UIAccessibilityTraitImage | UIAccessibilityTraitAdjustable;
  return self;
}

- (void)dealloc
{
  CGImageRelease(_cloud);
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, round(140.0 * SKDrawnUnit(self.traitCollection)));
}

- (void)invalidate
{
  _cloud_dirty = YES;
  [self setNeedsDisplay];
}

- (void)setData:(SKScopeData *)data
{
  _data = data;
  [self invalidate];
}

- (void)setMode:(SKWaveformMode)mode
{
  _mode = mode;
  [self invalidate];
}

- (void)setPointAlpha:(CGFloat)pointAlpha
{
  _pointAlpha = SKClamp(pointAlpha, 0.0, 1.0);
  [self invalidate];
}

- (void)setYScale:(CGFloat)yScale
{
  _yScale = SKClamp(yScale, 0.5, 2.0);
  [self invalidate];
}

- (CGRect)plotRect
{
  const CGFloat u = SKDrawnUnit(self.traitCollection);
  const CGFloat left = round(26.0 * u); /* Room for the 0 / 0.5 / 1 labels. */
  const CGRect b = CGRectInset(self.bounds, 4.0 * u, 6.0 * u);
  return CGRectMake(b.origin.x + left, b.origin.y, MAX(1.0, b.size.width - left), b.size.height);
}

- (int)sectionCount
{
  return (_mode == SKWaveformModeRGBParade || _mode == SKWaveformModeYCbCrParade) ? 3 : 1;
}

- (void)rebuildCloud
{
  CGImageRelease(_cloud);
  _cloud = NULL;
  SKScopeData *data = _data;
  if (data == nil) {
    return;
  }
  const CGRect plot = [self plotRect];
  const CGFloat scale = MIN(2.0, self.traitCollection.displayScale);
  const NSInteger sw = data.sampleWidth, sh = data.sampleHeight;
  const uint8_t *px = [data samples];
  const int sections = [self sectionCount];
  /* At most one buffer column per sample column (no gaps between columns); the bitmap is
   * stretched across the plot with smoothing. Full vertical resolution. */
  const NSInteger W = MAX(8, MIN((NSInteger)(plot.size.width * scale), sw * sections));
  const NSInteger H = MAX(8, MIN((NSInteger)(plot.size.height * scale), 1024));
  SKPointCloud d = density_new(W, H);
  const CGFloat section_w = (CGFloat)W / sections;
  const CGFloat yfac = _yScale;
  static const float k_rgb[3][3] = {{1.0f, 0.25f, 0.2f}, {0.3f, 1.0f, 0.3f}, {0.3f, 0.45f, 1.0f}};
  static const float k_ycc[3][3] = {{1.0f, 1.0f, 1.0f}, {0.35f, 0.55f, 1.0f}, {1.0f, 0.45f, 0.3f}};
  for (NSInteger y = 0; y < sh; y++) {
    for (NSInteger x = 0; x < sw; x++) {
      const uint8_t *p = px + (y * sw + x) * 4;
      const CGFloat r = p[0] / 255.0, g = p[1] / 255.0, b = p[2] / 255.0;
      const CGFloat fx = (x + 0.5) / sw;
      CGFloat vals[3];
      int nvals = 1;
      switch (_mode) {
        case SKWaveformModeLuma:
          vals[0] = SKLuma(r, g, b);
          break;
        case SKWaveformModeRGBParade:
        case SKWaveformModeRGB:
          vals[0] = r;
          vals[1] = g;
          vals[2] = b;
          nvals = 3;
          break;
        case SKWaveformModeYCbCrParade: {
          CGFloat yy, u, v;
          rgb_to_yuv709(r, g, b, &yy, &u, &v);
          vals[0] = yy;
          vals[1] = u / 0.872 + 0.5; /* Cb, Cr centered at 0.5 like Blender's parade. */
          vals[2] = v / 1.23 + 0.5;
          nvals = 3;
          break;
        }
      }
      /* Half a code value of dither so 8-bit levels do not show as bands. */
      const uint32_t hash = (uint32_t)(x * 73856093u) ^ (uint32_t)(y * 19349663u);
      const CGFloat dither = ((hash & 1023u) / 1023.0 - 0.5) / 255.0;
      for (int c = 0; c < nvals; c++) {
        const CGFloat sx = (sections == 3 ? c * section_w : 0.0) + fx * section_w;
        const CGFloat sy = H - (vals[c] + dither) * yfac * H;
        const float *col = (_mode == SKWaveformModeLuma) ?
                               (const float[3]){1.0f, 1.0f, 1.0f} :
                               (_mode == SKWaveformModeYCbCrParade ? k_ycc[c] : k_rgb[c]);
        density_splat(&d, sx, sy, col[0], col[1], col[2]);
      }
    }
  }
  /* Gain from the sample density so a small image does not look faint at a large size. */
  const float per_px = (float)(sw * sh * (_mode == SKWaveformModeLuma ? 1 : 3)) / (float)(W * H);
  const float gain = (float)_pointAlpha * 6.0f / MAX(0.15f, per_px * 4.0f);
  _cloud = density_image(&d, gain);
  free(d.acc);
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  const CGRect plot = [self plotRect];
  if (_cloud_dirty || !CGSizeEqualToSize(_cloud_size, plot.size)) {
    _cloud_size = plot.size;
    _cloud_dirty = NO;
    [self rebuildCloud];
  }
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  draw_scope_backdrop(b);

  /* Graticule every 0.1, stronger at 0 and 1, labels at 0, 0.5 and 1. */
  UIFont *font = [SKTheme smallFontForTraits:self.traitCollection];
  NSDictionary *attrs = @{
    NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:font.pointSize * 0.85
                                                           weight:UIFontWeightRegular],
    NSForegroundColorAttributeName : SKTheme.labelTertiary,
  };
  for (int i = 0; i <= 10; i++) {
    const CGFloat v = i / 10.0;
    const CGFloat y = round(CGRectGetMaxY(plot) - v * _yScale * plot.size.height) + 0.5;
    if (y < plot.origin.y - 0.5) {
      break;
    }
    const BOOL strong = (i == 0 || i == 10);
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, strong ? 0.22 : 0.07);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextMoveToPoint(ctx, plot.origin.x, y);
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(plot), y);
    CGContextStrokePath(ctx);
    if (i == 0 || i == 5 || i == 10) {
      NSString *text = (i == 0) ? @"0" : (i == 5 ? @"0.5" : @"1");
      const CGSize s = [text sizeWithAttributes:attrs];
      [text drawAtPoint:CGPointMake(plot.origin.x - s.width - 4.0, y - s.height * 0.5)
          withAttributes:attrs];
    }
  }
  const int sections = [self sectionCount];
  for (int k = 1; k < sections; k++) {
    const CGFloat x = round(plot.origin.x + plot.size.width * k / sections) + 0.5;
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.15);
    CGContextMoveToPoint(ctx, x, plot.origin.y);
    CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(plot));
    CGContextStrokePath(ctx);
  }
  if (_cloud) {
    CGContextSaveGState(ctx);
    CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
    draw_bitmap(_cloud, plot);
    CGContextRestoreGState(ctx);
  }
  else {
    draw_placeholder(plot, self.traitCollection);
  }
  draw_scope_frame(b, self.stateTint);
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  _cloud_dirty = YES;
}

/* Vertical drag: Blender's `numedit_but_WAVEFORM`. */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  _drag = (SKScopeDrag){_yScale, p.y, p.y, NO, 0};
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  if (!_drag.picked_up) {
    if (fabs(p.y - _drag.start_y) <= 4.0) {
      return YES;
    }
    _drag.picked_up = YES;
    _drag.last_y = p.y;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  const CGFloat dy = -(p.y - _drag.last_y);
  _drag.last_y = p.y;
  const CGFloat raw = _yScale + dy / 200.0;
  const int side = raw <= 0.5 ? -1 : (raw >= 2.0 ? 1 : 0);
  if (side != 0 && side != _drag.limit_side) {
    [self sk_playHaptic:SKHapticEventLimit];
  }
  _drag.limit_side = side;
  self.yScale = raw;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_drag.picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  self.yScale = _drag.orig;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  static NSString *const modes[4] = {@"Luma", @"RGB parade", @"YCbCr parade", @"RGB"};
  return [NSString stringWithFormat:@"%@ waveform", modes[MAX(0, MIN(3, _mode))]];
}

- (NSString *)accessibilityValue
{
  SKScopeData *d = _data;
  if (d == nil) {
    return @"No image";
  }
  return [NSString stringWithFormat:@"Luma from %.0f%% to %.0f%%, scale %.2f",
                                    d.minLuma * 100.0,
                                    d.maxLuma * 100.0,
                                    _yScale];
}

- (void)accessibilityIncrement
{
  self.yScale = _yScale + 0.1;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)accessibilityDecrement
{
  self.yScale = _yScale - 0.1;
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

@end

/* -------------------------------------------------------------------- */
/* Vectorscope. */

@implementation SKVectorscopeView {
  CGImageRef _disc;
  CGImageRef _cloud;
  CGFloat _built_side;
  BOOL _cloud_dirty;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _pointAlpha = 0.3;
  _cloud_dirty = YES;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitImage;
  [self sk_registerForKitTraitChanges:@selector(traitsChanged)];
  return self;
}

- (void)dealloc
{
  CGImageRelease(_disc);
  CGImageRelease(_cloud);
}

- (void)traitsChanged
{
  [self invalidateIntrinsicContentSize];
  _cloud_dirty = YES;
  [self setNeedsDisplay];
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(180.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(side, side);
}

- (void)setTooltip:(NSString *)tooltip
{
  _tooltip = [tooltip copy];
  self.accessibilityHint = _tooltip;
}

- (void)setData:(SKScopeData *)data
{
  _data = data;
  _cloud_dirty = YES;
  [self setNeedsDisplay];
}

- (void)setMode:(SKVectorscopeMode)mode
{
  _mode = mode;
  CGImageRelease(_disc);
  _disc = NULL;
  _cloud_dirty = YES;
  [self setNeedsDisplay];
}

- (void)setPointAlpha:(CGFloat)pointAlpha
{
  _pointAlpha = SKClamp(pointAlpha, 0.0, 1.0);
  _cloud_dirty = YES;
  [self setNeedsDisplay];
}

- (CGRect)scopeSquare
{
  const CGRect b = self.bounds;
  const CGFloat side = MIN(b.size.width, b.size.height);
  return CGRectMake(CGRectGetMidX(b) - side * 0.5, CGRectGetMidY(b) - side * 0.5, side, side);
}

- (void)rebuild:(CGFloat)side
{
  const NSInteger n = MAX(8, (NSInteger)(side * MIN(2.0, self.traitCollection.displayScale)));
  const CGFloat diam = n * 0.9;
  const CGFloat c = n * 0.5;
  if (_disc == NULL || _built_side != side) {
    CGImageRelease(_disc);
    const BOOL luma = (_mode == SKVectorscopeModeLuma);
    /* Blender: a hue-tinted disc in Luma mode, a grey one in RGB mode. */
    _disc = SKCreateImage((size_t)n, (size_t)n, ^(uint8_t *pixels, size_t bpr) {
      for (NSInteger y = 0; y < n; y++) {
        for (NSInteger x = 0; x < n; x++) {
          const CGFloat dx = (x + 0.5 - c) / diam, dy = -(y + 0.5 - c) / diam;
          const CGFloat d = sqrt(dx * dx + dy * dy);
          const CGFloat cover = SKClamp((0.5 - d) * diam + 0.5, 0.0, 1.0);
          uint8_t *q = pixels + y * bpr + x * 4;
          if (cover <= 0.0) {
            q[0] = q[1] = q[2] = q[3] = 0;
            continue;
          }
          CGFloat r = 0.2, g = 0.2, b = 0.2;
          if (luma) {
            yuv709_to_rgb(0.5, dx, dy, &r, &g, &b);
            r = SKClamp(r, 0.0, 1.0) * 0.2;
            g = SKClamp(g, 0.0, 1.0) * 0.2;
            b = SKClamp(b, 0.0, 1.0) * 0.2;
          }
          const CGFloat a = 0.8 * cover;
          q[0] = (uint8_t)lround(r * a * 255.0);
          q[1] = (uint8_t)lround(g * a * 255.0);
          q[2] = (uint8_t)lround(b * a * 255.0);
          q[3] = (uint8_t)lround(a * 255.0);
        }
      }
    });
  }
  _built_side = side;
  CGImageRelease(_cloud);
  _cloud = NULL;
  SKScopeData *data = _data;
  if (data == nil) {
    return;
  }
  SKPointCloud d = density_new(n, n);
  const NSInteger count = data.sampleWidth * data.sampleHeight;
  const uint8_t *px = [data samples];
  const BOOL rgb = (_mode == SKVectorscopeModeRGB);
  for (NSInteger i = 0; i < count; i++) {
    const uint8_t *p = px + i * 4;
    const CGFloat r = p[0] / 255.0, g = p[1] / 255.0, b = p[2] / 255.0;
    CGFloat y, u, v;
    rgb_to_yuv709(r, g, b, &y, &u, &v);
    density_splat(&d,
                  c + u * diam,
                  c - v * diam,
                  rgb ? (float)r : 1.0f,
                  rgb ? (float)g : 1.0f,
                  rgb ? (float)b : 1.0f);
  }
  const float per_px = (float)count / (float)(n * n);
  const float gain = (float)_pointAlpha * 6.0f / MAX(0.15f, per_px * 4.0f);
  _cloud = density_image(&d, gain);
  free(d.acc);
}

static CGPoint polar(CGPoint center, CGFloat diam, CGFloat ampli, CGFloat angle)
{
  /* Blender's `polar_to_x/y`, with UIKit's y down. */
  return CGPointMake(center.x + diam * ampli * cos(angle), center.y - diam * ampli * sin(angle));
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  const CGRect sq = [self scopeSquare];
  if (_cloud_dirty || _built_side != sq.size.width || _disc == NULL) {
    _cloud_dirty = NO;
    [self rebuild:sq.size.width];
  }
  draw_scope_backdrop(b);
  if (_disc) {
    draw_bitmap(_disc, sq);
  }
  const CGPoint center = CGPointMake(CGRectGetMidX(sq), CGRectGetMidY(sq));
  const CGFloat diam = sq.size.width * 0.9;

  /* Hue ring at amplitude 0.5, colored by the chroma it marks. */
  CGContextSetLineWidth(ctx, 1.5);
  for (int a = 0; a < 360; a += 3) {
    const CGFloat a0 = a * M_PI / 180.0, a1 = (a + 3) * M_PI / 180.0;
    CGFloat r, g, bb;
    yuv709_to_rgb(0.5, 0.5 * cos(a0), 0.5 * sin(a0), &r, &g, &bb);
    CGContextSetRGBStrokeColor(
        ctx, SKClamp(r, 0, 1), SKClamp(g, 0, 1), SKClamp(bb, 0, 1), 0.8);
    const CGPoint p0 = polar(center, diam, 0.5, a0), p1 = polar(center, diam, 0.5, a1);
    CGContextMoveToPoint(ctx, p0.x, p0.y);
    CGContextAddLineToPoint(ctx, p1.x, p1.y);
    CGContextStrokePath(ctx);
  }
  /* Cross. */
  CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.1);
  CGContextSetLineWidth(ctx, 1.0);
  CGContextMoveToPoint(ctx, center.x - diam * 0.5, center.y);
  CGContextAddLineToPoint(ctx, center.x + diam * 0.5, center.y);
  CGContextMoveToPoint(ctx, center.x, center.y - diam * 0.5);
  CGContextAddLineToPoint(ctx, center.x, center.y + diam * 0.5);
  CGContextStrokePath(ctx);
  /* Skin tone line at 123°. */
  const CGPoint skin = polar(center, diam, 0.5, 123.0 * M_PI / 180.0);
  CGContextSetRGBStrokeColor(ctx, 1.0, 0.6, 0.45, 0.45);
  CGContextMoveToPoint(ctx, center.x, center.y);
  CGContextAddLineToPoint(ctx, skin.x, skin.y);
  CGContextStrokePath(ctx);

  /* Points. */
  if (_cloud) {
    CGContextSaveGState(ctx);
    CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
    draw_bitmap(_cloud, sq);
    CGContextRestoreGState(ctx);
  }
  else if (_data == nil) {
    draw_placeholder(sq, self.traitCollection);
  }

  /* Targets at 75% (`vectorscope_draw_target`): a small box ±2.5° and ±2.5 IRE, and a letter. */
  static const CGFloat targets[6][3] = {{0.75, 0, 0},
                                        {0.75, 0.75, 0},
                                        {0, 0.75, 0},
                                        {0, 0.75, 0.75},
                                        {0, 0, 0.75},
                                        {0.75, 0, 0.75}};
  static const char labels[6] = {'R', 'Y', 'G', 'C', 'B', 'M'};
  NSDictionary *attrs = @{
    NSFontAttributeName : [SKTheme smallFontForTraits:self.traitCollection],
    NSForegroundColorAttributeName : [UIColor colorWithWhite:1.0 alpha:0.35],
  };
  for (int i = 0; i < 6; i++) {
    CGFloat y, u, v;
    rgb_to_yuv709(targets[i][0], targets[i][1], targets[i][2], &y, &u, &v);
    const CGFloat ang = atan2(v, u), amp = sqrt(u * u + v * v);
    const CGFloat da = 2.5 * M_PI / 180.0, dm = 2.5 / 200.0;
    const CGPoint q[4] = {polar(center, diam, amp + dm, ang + da),
                          polar(center, diam, amp - dm, ang + da),
                          polar(center, diam, amp - dm, ang - da),
                          polar(center, diam, amp + dm, ang - da)};
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.3);
    CGContextAddLines(ctx, q, 4);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);
    const CGPoint at = polar(center, diam, amp, ang);
    NSString *text = [NSString stringWithFormat:@"%c", labels[i]];
    const CGSize s = [text sizeWithAttributes:attrs];
    [text drawAtPoint:CGPointMake(at.x + 5.0, at.y - s.height * 0.5) withAttributes:attrs];
  }
  [(SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator) setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.5, 0.5)
                                                   cornerRadius:SKTheme.fieldCornerRadius];
  [frame stroke];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Vectorscope";
}

- (NSString *)accessibilityValue
{
  SKScopeData *d = _data;
  if (d == nil) {
    return @"No image";
  }
  if (d.dominantHue < 0.0) {
    return [NSString stringWithFormat:@"Mostly grey, average saturation %.0f%%",
                                      d.meanSaturation * 100.0];
  }
  return [NSString stringWithFormat:@"Average saturation %.0f%%, strongest hue %@",
                                    d.meanSaturation * 100.0,
                                    hue_name(d.dominantHue)];
}

@end

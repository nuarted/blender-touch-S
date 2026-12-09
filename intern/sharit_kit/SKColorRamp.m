/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The gradient is evaluated once per pixel column into two one-row bitmaps (with and without
 * alpha, Blender's two bands) and cached until the model or the width changes.
 */

#import "SKColorRamp.h"
#import "SKDrawnCommon.h"
#import "SKItems.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

NSNotificationName const SKColorRampModelDidChangeNotification =
    @"SKColorRampModelDidChangeNotification";

/* -------------------------------------------------------------------- */
/* Stop. */

@implementation SKColorRampStop

+ (instancetype)stopWithPosition:(CGFloat)position
                             red:(CGFloat)red
                           green:(CGFloat)green
                            blue:(CGFloat)blue
                           alpha:(CGFloat)alpha
{
  SKColorRampStop *stop = [[self alloc] init];
  stop->_position = SKClamp(position, 0.0, 1.0);
  stop->_red = red;
  stop->_green = green;
  stop->_blue = blue;
  stop->_alpha = alpha;
  return stop;
}

+ (instancetype)stopWithPosition:(CGFloat)position color:(UIColor *)color
{
  CGFloat c[4];
  SKColorGetRGBA(color, c);
  return [self stopWithPosition:position red:c[0] green:c[1] blue:c[2] alpha:c[3]];
}

- (UIColor *)color
{
  return [UIColor colorWithRed:_red green:_green blue:_blue alpha:_alpha];
}

- (SKColorRampStop *)stopWithPosition:(CGFloat)position
{
  return [SKColorRampStop stopWithPosition:position
                                       red:_red
                                     green:_green
                                      blue:_blue
                                     alpha:_alpha];
}

@end

/* -------------------------------------------------------------------- */
/* Evaluation: `BKE_colorband_evaluate` and `colorband_hue_interp`, ported. */

typedef struct SKCBData {
  CGFloat pos, r, g, b, a;
} SKCBData;

static CGFloat hue_mod(CGFloat h)
{
  return (h < 1.0) ? h : h - 1.0;
}

static CGFloat hue_interp(
    SKColorRampHueInterpolation mode_in, CGFloat mfac, CGFloat fac, CGFloat h1, CGFloat h2)
{
  int mode = 0;
  h1 = hue_mod(h1);
  h2 = hue_mod(h2);
  switch (mode_in) {
    case SKColorRampHueNear:
      if ((h1 < h2) && (h2 - h1) > +0.5) {
        mode = 1;
      }
      else if ((h1 > h2) && (h2 - h1) < -0.5) {
        mode = 2;
      }
      break;
    case SKColorRampHueFar:
      if (h1 == h2) {
        mode = 1;
      }
      else if ((h1 < h2) && (h2 - h1) < +0.5) {
        mode = 1;
      }
      else if ((h1 > h2) && (h2 - h1) > -0.5) {
        mode = 2;
      }
      break;
    case SKColorRampHueCounterClockwise:
      mode = (h1 > h2) ? 2 : 0;
      break;
    case SKColorRampHueClockwise:
      mode = (h1 < h2) ? 1 : 0;
      break;
  }
  switch (mode) {
    case 1:
      return hue_mod(mfac * (h1 + 1.0) + fac * h2);
    case 2:
      return hue_mod(mfac * h1 + fac * (h2 + 1.0));
    default:
      return mfac * h1 + fac * h2;
  }
}

/** `key_curve_position_weights` for `KEY_BSPLINE` and `KEY_CARDINAL`. */
static void key_weights(CGFloat t, CGFloat data[4], BOOL cardinal)
{
  const CGFloat t2 = t * t, t3 = t2 * t;
  if (cardinal) {
    const CGFloat fc = 0.71;
    data[0] = -fc * t3 + 2.0 * fc * t2 - fc * t;
    data[1] = (2.0 - fc) * t3 + (fc - 3.0) * t2 + 1.0;
    data[2] = (fc - 2.0) * t3 + (3.0 - 2.0 * fc) * t2 + fc * t;
    data[3] = fc * t3 - fc * t2;
  }
  else {
    data[0] = -0.16666666 * t3 + 0.5 * t2 - 0.5 * t + 0.16666666;
    data[1] = 0.5 * t3 - t2 + 0.66666666;
    data[2] = -0.5 * t3 + 0.5 * t2 + 0.5 * t + 0.16666666;
    data[3] = 0.16666666 * t3;
  }
}

static void copy_out(const SKCBData *d, CGFloat out[4])
{
  out[0] = d->r;
  out[1] = d->g;
  out[2] = d->b;
  out[3] = d->a;
}

static void colorband_evaluate(const SKCBData *data,
                               int tot,
                               SKColorRampInterpolation ipotype_in,
                               SKColorRampColorMode color_mode,
                               SKColorRampHueInterpolation hue_mode,
                               CGFloat in,
                               CGFloat out[4])
{
  if (tot == 0) {
    out[0] = out[1] = out[2] = out[3] = 0.0;
    return;
  }
  const SKCBData *cbd1 = data;
  const SKColorRampInterpolation ipotype = (color_mode == SKColorRampColorModeRGB) ?
                                               ipotype_in :
                                               SKColorRampInterpolationLinear;
  const BOOL simple = (ipotype == SKColorRampInterpolationLinear ||
                       ipotype == SKColorRampInterpolationEase ||
                       ipotype == SKColorRampInterpolationConstant);
  if (tot == 1) {
    copy_out(cbd1, out);
    return;
  }
  if (in <= cbd1->pos && simple) {
    copy_out(cbd1, out);
    return;
  }
  SKCBData left, right;
  const SKCBData *cbd2, *cbd0, *cbd3;
  int a;
  for (a = 0; a < tot; a++, cbd1++) {
    if (cbd1->pos > in) {
      break;
    }
  }
  if (a == tot) {
    cbd2 = cbd1 - 1;
    right = *cbd2;
    right.pos = 1.0;
    cbd1 = &right;
  }
  else if (a == 0) {
    left = *cbd1;
    left.pos = 0.0;
    cbd2 = &left;
  }
  else {
    cbd2 = cbd1 - 1;
  }

  if ((a == tot && simple) || ipotype == SKColorRampInterpolationConstant) {
    copy_out(cbd2, out);
    return;
  }
  CGFloat fac;
  if (cbd2->pos != cbd1->pos) {
    fac = (in - cbd1->pos) / (cbd2->pos - cbd1->pos);
  }
  else {
    fac = (a != tot) ? 0.0 : 1.0;
  }
  if (ipotype == SKColorRampInterpolationBSpline || ipotype == SKColorRampInterpolationCardinal) {
    CGFloat t[4];
    cbd0 = (a >= tot - 1) ? cbd1 : cbd1 + 1;
    cbd3 = (a < 2) ? cbd2 : cbd2 - 1;
    fac = SKClamp(fac, 0.0, 1.0);
    key_weights(fac, t, ipotype == SKColorRampInterpolationCardinal);
    out[0] = t[3] * cbd3->r + t[2] * cbd2->r + t[1] * cbd1->r + t[0] * cbd0->r;
    out[1] = t[3] * cbd3->g + t[2] * cbd2->g + t[1] * cbd1->g + t[0] * cbd0->g;
    out[2] = t[3] * cbd3->b + t[2] * cbd2->b + t[1] * cbd1->b + t[0] * cbd0->b;
    out[3] = t[3] * cbd3->a + t[2] * cbd2->a + t[1] * cbd1->a + t[0] * cbd0->a;
    for (int i = 0; i < 4; i++) {
      out[i] = SKClamp(out[i], 0.0, 1.0);
    }
    return;
  }
  if (ipotype == SKColorRampInterpolationEase) {
    const CGFloat fac2 = fac * fac;
    fac = 3.0 * fac2 - 2.0 * fac2 * fac;
  }
  const CGFloat mfac = 1.0 - fac;
  if (color_mode == SKColorRampColorModeHSV || color_mode == SKColorRampColorModeHSL) {
    CGFloat c1[3], c2[3];
    const BOOL hsv = (color_mode == SKColorRampColorModeHSV);
    if (hsv) {
      SKRGBToHSV(cbd1->r, cbd1->g, cbd1->b, &c1[0], &c1[1], &c1[2]);
      SKRGBToHSV(cbd2->r, cbd2->g, cbd2->b, &c2[0], &c2[1], &c2[2]);
    }
    else {
      SKRGBToHSL(cbd1->r, cbd1->g, cbd1->b, &c1[0], &c1[1], &c1[2]);
      SKRGBToHSL(cbd2->r, cbd2->g, cbd2->b, &c2[0], &c2[1], &c2[2]);
    }
    const CGFloat h = hue_interp(hue_mode, mfac, fac, c1[0], c2[0]);
    const CGFloat s = mfac * c1[1] + fac * c2[1];
    const CGFloat v = mfac * c1[2] + fac * c2[2];
    if (hsv) {
      SKHSVToRGB(h, s, v, &out[0], &out[1], &out[2]);
    }
    else {
      SKHSLToRGB(h, s, v, &out[0], &out[1], &out[2]);
    }
    out[3] = mfac * cbd1->a + fac * cbd2->a;
    return;
  }
  out[0] = mfac * cbd1->r + fac * cbd2->r;
  out[1] = mfac * cbd1->g + fac * cbd2->g;
  out[2] = mfac * cbd1->b + fac * cbd2->b;
  out[3] = mfac * cbd1->a + fac * cbd2->a;
}

/* -------------------------------------------------------------------- */
/* Model. */

@implementation SKColorRampModel {
  NSArray<SKColorRampStop *> *_stops;
  SKCBData *_data;
  int _tot;
}

+ (NSInteger)maximumStops
{
  return 32;
}

- (instancetype)init
{
  if (!(self = [super init])) {
    return nil;
  }
  [self resetStops];
  return self;
}

- (void)dealloc
{
  free(_data);
}

- (void)resetStops
{
  _stops = @[
    [SKColorRampStop stopWithPosition:0.0 red:0 green:0 blue:0 alpha:1],
    [SKColorRampStop stopWithPosition:1.0 red:1 green:1 blue:1 alpha:1],
  ];
  _activeIndex = 0;
  [self rebuildData];
}

- (void)rebuildData
{
  free(_data);
  _tot = (int)_stops.count;
  _data = calloc(MAX(1, _tot), sizeof(SKCBData));
  for (int i = 0; i < _tot; i++) {
    SKColorRampStop *s = _stops[i];
    _data[i] = (SKCBData){s.position, s.red, s.green, s.blue, s.alpha};
  }
}

- (void)changed
{
  [self rebuildData];
  [NSNotificationCenter.defaultCenter postNotificationName:SKColorRampModelDidChangeNotification
                                                    object:self];
}

/** Sorts (stable) and keeps the active index on `active`. */
- (void)setSortedStops:(NSArray<SKColorRampStop *> *)stops active:(nullable SKColorRampStop *)active
{
  _stops = [stops sortedArrayWithOptions:NSSortStable
                         usingComparator:^NSComparisonResult(SKColorRampStop *a,
                                                             SKColorRampStop *b) {
                           if (a.position < b.position) {
                             return NSOrderedAscending;
                           }
                           return (a.position > b.position) ? NSOrderedDescending :
                                                              NSOrderedSame;
                         }];
  const NSUInteger index = active ? [_stops indexOfObjectIdenticalTo:active] : NSNotFound;
  _activeIndex = (index == NSNotFound) ? MIN(MAX(_activeIndex, 0), (NSInteger)_stops.count - 1) :
                                         (NSInteger)index;
  [self changed];
}

- (NSArray<SKColorRampStop *> *)stops
{
  return _stops;
}

- (void)setStops:(NSArray<SKColorRampStop *> *)stops
{
  SKColorRampStop *active = [self activeStop];
  [self setSortedStops:stops.count ? stops : @[] active:active];
}

- (void)setActiveIndex:(NSInteger)activeIndex
{
  _activeIndex = MIN(MAX(activeIndex, 0), (NSInteger)_stops.count - 1);
  [self changed];
}

- (SKColorRampStop *)activeStop
{
  if (_activeIndex < 0 || _activeIndex >= (NSInteger)_stops.count) {
    return nil;
  }
  return _stops[_activeIndex];
}

- (void)setInterpolation:(SKColorRampInterpolation)interpolation
{
  _interpolation = interpolation;
  [self changed];
}

- (void)setColorMode:(SKColorRampColorMode)colorMode
{
  _colorMode = colorMode;
  [self changed];
}

- (void)setHueInterpolation:(SKColorRampHueInterpolation)hueInterpolation
{
  _hueInterpolation = hueInterpolation;
  [self changed];
}

- (NSInteger)addStopAtPosition:(CGFloat)position
{
  if ((NSInteger)_stops.count >= SKColorRampModel.maximumStops) {
    return -1;
  }
  position = SKClamp(position, 0.0, 1.0);
  CGFloat c[4] = {0, 0, 0, 0};
  if (_stops.count) {
    [self evaluateAt:position rgba:c];
  }
  SKColorRampStop *stop = [SKColorRampStop stopWithPosition:position
                                                        red:c[0]
                                                      green:c[1]
                                                       blue:c[2]
                                                      alpha:c[3]];
  [self setSortedStops:[_stops arrayByAddingObject:stop] active:stop];
  return _activeIndex;
}

- (BOOL)removeStopAtIndex:(NSInteger)index
{
  if (_stops.count < 2 || index < 0 || index >= (NSInteger)_stops.count) {
    return NO;
  }
  NSMutableArray *m = [_stops mutableCopy];
  [m removeObjectAtIndex:index];
  /* As Blender: the active index steps back when it was at or after the removed one. */
  if (_activeIndex > 0 && _activeIndex >= index) {
    _activeIndex--;
  }
  [self setSortedStops:m active:nil];
  return YES;
}

- (NSInteger)moveStopAtIndex:(NSInteger)index toPosition:(CGFloat)position
{
  if (index < 0 || index >= (NSInteger)_stops.count) {
    return index;
  }
  const BOOL was_active = (index == _activeIndex);
  SKColorRampStop *active = [self activeStop];
  SKColorRampStop *moved = [_stops[index] stopWithPosition:position];
  NSMutableArray *m = [_stops mutableCopy];
  m[index] = moved;
  [self setSortedStops:m active:was_active ? moved : active];
  return (NSInteger)[_stops indexOfObjectIdenticalTo:moved];
}

- (void)setColor:(UIColor *)color forStopAtIndex:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_stops.count) {
    return;
  }
  SKColorRampStop *active = [self activeStop];
  SKColorRampStop *stop = [SKColorRampStop stopWithPosition:_stops[index].position color:color];
  NSMutableArray *m = [_stops mutableCopy];
  m[index] = stop;
  [self setSortedStops:m active:(active == _stops[index]) ? stop : active];
}

- (void)flip
{
  NSMutableArray *m = [NSMutableArray arrayWithCapacity:_stops.count];
  SKColorRampStop *active = nil;
  for (SKColorRampStop *s in _stops.reverseObjectEnumerator) {
    SKColorRampStop *f = [s stopWithPosition:1.0 - s.position];
    if (s == [self activeStop]) {
      active = f;
    }
    [m addObject:f];
  }
  [self setSortedStops:m active:active];
}

- (void)distributeWithDivisor:(NSInteger)divisor
{
  if (_stops.count < 2) {
    return;
  }
  NSMutableArray *m = [NSMutableArray arrayWithCapacity:_stops.count];
  SKColorRampStop *active = nil;
  NSInteger i = 0;
  for (SKColorRampStop *s in _stops) {
    SKColorRampStop *d = [s stopWithPosition:(CGFloat)i / divisor];
    if (s == [self activeStop]) {
      active = d;
    }
    [m addObject:d];
    i++;
  }
  [self setSortedStops:m active:active];
}

- (void)distributeFromLeft
{
  [self distributeWithDivisor:(NSInteger)_stops.count];
}

- (void)distributeEvenly
{
  [self distributeWithDivisor:(NSInteger)_stops.count - 1];
}

- (void)reset
{
  [self resetStops];
  _interpolation = SKColorRampInterpolationLinear;
  _colorMode = SKColorRampColorModeRGB;
  _hueInterpolation = SKColorRampHueNear;
  [self changed];
}

- (void)evaluateAt:(CGFloat)position rgba:(CGFloat[4])r_rgba
{
  colorband_evaluate(
      _data, _tot, _interpolation, _colorMode, _hueInterpolation, position, r_rgba);
}

- (UIColor *)colorAt:(CGFloat)position
{
  CGFloat c[4];
  [self evaluateAt:position rgba:c];
  return [UIColor colorWithRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
}

@end

/* -------------------------------------------------------------------- */
/* View. */

/** Half the 44 pt handle: how far from a stop a touch still picks it. */
static const CGFloat k_stop_pick = 22.0;

@interface SKColorRamp () <UIGestureRecognizerDelegate>
@end

@implementation SKColorRamp {
  SKContextMenuProvider _default_menu;
  CGPoint _menu_location;
  CGImageRef _band_alpha;
  CGImageRef _band_opaque;
  size_t _band_pixels;
  UILongPressGestureRecognizer *_hold;
  NSArray<SKDrawnAXElement *> *_ax_stops;
  /* Drag. */
  NSInteger _drag_index;
  CGFloat _drag_orig_pos;
  CGFloat _drag_pos;
  CGFloat _drag_last_x;
  CGFloat _drag_start_x;
  BOOL _drag_picked_up;
  NSInteger _drag_limit_side;
  NSInteger _drag_snap_index;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = NO;
  _drag_index = -1;

  _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHold:)];
  _hold.minimumPressDuration = 0.5;
  _hold.delegate = self;
  [self addGestureRecognizer:_hold];

  _default_menu = ^UIMenu *(SKColorRamp *ramp) {
    return [UIMenu menuWithTitle:@"" children:[ramp rampMenuElementsAtPoint:[ramp menuLocation]]];
  };
  self.contextMenuProvider = _default_menu;
  self.model = [[SKColorRampModel alloc] init];
  return self;
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
  CGImageRelease(_band_alpha);
  CGImageRelease(_band_opaque);
}

- (void)setModel:(SKColorRampModel *)model
{
  if (_model) {
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:SKColorRampModelDidChangeNotification
                                                object:_model];
  }
  _model = model ?: [[SKColorRampModel alloc] init];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(modelDidChange:)
                                             name:SKColorRampModelDidChangeNotification
                                           object:_model];
  [self modelDidChange:nil];
}

- (void)modelDidChange:(NSNotification *)note
{
  _band_pixels = 0; /* Re-evaluate the band. */
  [self setNeedsDisplay];
  if (_ax_stops.count != _model.stops.count) {
    _ax_stops = nil;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
  }
}

/* Geometry. */

- (CGFloat)unit
{
  return SKDrawnUnit(self.traitCollection);
}

- (CGFloat)laneHeight
{
  return round(22.0 * [self unit]);
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, round(30.0 * [self unit]) + [self laneHeight]);
}

- (CGRect)trackRect
{
  const CGRect b = self.bounds;
  const CGFloat inset = round(9.0 * [self unit]);
  return CGRectMake(
      b.origin.x + inset, b.origin.y, MAX(1.0, b.size.width - inset * 2.0),
      MAX(1.0, b.size.height - [self laneHeight]));
}

- (CGFloat)xForPosition:(CGFloat)pos
{
  const CGRect t = [self trackRect];
  return t.origin.x + pos * t.size.width;
}

- (NSInteger)stopIndexAtPoint:(CGPoint)p
{
  /* Blender picks the nearest stop within its distance, with a small handicap for the active
   * one so a stop under it can be picked. */
  NSInteger best = -1;
  CGFloat best_d = MAX(k_stop_pick, 14.0 * [self unit]);
  NSInteger i = 0;
  for (SKColorRampStop *s in _model.stops) {
    CGFloat d = fabs([self xForPosition:s.position] - p.x);
    if (i == _model.activeIndex) {
      d += 5.0;
    }
    if (d < best_d) {
      best_d = d;
      best = i;
    }
    i++;
  }
  return best;
}

- (CGFloat)positionForX:(CGFloat)x
{
  const CGRect t = [self trackRect];
  return SKClamp((x - t.origin.x) / t.size.width, 0.0, 1.0);
}

/* Drawing. */

- (void)rebuildBandIfNeeded:(size_t)px
{
  if (px == _band_pixels && _band_alpha) {
    return;
  }
  _band_pixels = px;
  CGImageRelease(_band_alpha);
  CGImageRelease(_band_opaque);
  SKColorRampModel *model = _model;
  CGFloat *cols = malloc(sizeof(CGFloat) * 4 * px);
  for (size_t i = 0; i < px; i++) {
    [model evaluateAt:(px > 1) ? (CGFloat)i / (px - 1) : 0.0 rgba:&cols[i * 4]];
  }
  _band_alpha = SKCreateImage(px, 1, ^(uint8_t *pixels, size_t bpr) {
    for (size_t i = 0; i < px; i++) {
      const CGFloat a = SKClamp(cols[i * 4 + 3], 0.0, 1.0);
      for (int c = 0; c < 3; c++) {
        pixels[i * 4 + c] = (uint8_t)lround(SKClamp(cols[i * 4 + c], 0.0, 1.0) * a * 255.0);
      }
      pixels[i * 4 + 3] = (uint8_t)lround(a * 255.0);
    }
  });
  _band_opaque = SKCreateImage(px, 1, ^(uint8_t *pixels, size_t bpr) {
    for (size_t i = 0; i < px; i++) {
      for (int c = 0; c < 3; c++) {
        pixels[i * 4 + c] = (uint8_t)lround(SKClamp(cols[i * 4 + c], 0.0, 1.0) * 255.0);
      }
      pixels[i * 4 + 3] = 255;
    }
  });
  free(cols);
}

- (void)drawStopAtIndex:(NSInteger)index context:(CGContextRef)ctx
{
  SKColorRampStop *s = _model.stops[index];
  const BOOL active = (index == _model.activeIndex);
  const CGFloat u = [self unit];
  const CGRect t = [self trackRect];
  const CGFloat x = round([self xForPosition:s.position] * 2.0) / 2.0;

  /* The stop line across the band (Blender's dashed line, here a light line with a dark edge). */
  CGContextSetRGBStrokeColor(ctx, 0, 0, 0, 0.55);
  CGContextSetLineWidth(ctx, 3.0);
  CGContextStrokeLineSegments(
      ctx, (CGPoint[]){CGPointMake(x, t.origin.y), CGPointMake(x, CGRectGetMaxY(t))}, 2);
  if (active) {
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 1);
  }
  else {
    CGContextSetRGBStrokeColor(ctx, 0.7, 0.7, 0.7, 1);
  }
  CGContextSetLineWidth(ctx, 1.0);
  CGContextStrokeLineSegments(
      ctx, (CGPoint[]){CGPointMake(x, t.origin.y), CGPointMake(x, CGRectGetMaxY(t))}, 2);

  /* The handle: Blender's triangle on a color box, under the band. */
  const BOOL lifted = active && _drag_picked_up;
  const CGFloat side = (lifted ? 18.0 : (active ? 15.0 : 13.0)) * u;
  const CGFloat lane_mid = CGRectGetMaxY(t) + [self laneHeight] * 0.58;
  const CGRect box = CGRectMake(x - side * 0.5, lane_mid - side * 0.5, side, side);
  const CGFloat tri = 4.0 * u;
  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeMake(0, 0.5), 1.5, [UIColor colorWithWhite:0 alpha:0.6].CGColor);
  CGContextMoveToPoint(ctx, x - tri, box.origin.y + 0.5);
  CGContextAddLineToPoint(ctx, x, box.origin.y - tri);
  CGContextAddLineToPoint(ctx, x + tri, box.origin.y + 0.5);
  CGContextClosePath(ctx);
  CGContextSetGrayFillColor(ctx, active ? 220.0 / 255.0 : 96.0 / 255.0, 1.0);
  CGContextFillPath(ctx);
  UIBezierPath *chip = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:3.0 * u];
  CGContextSetGrayFillColor(ctx, active ? 1.0 : 0.5, 1.0);
  [chip fill];
  CGContextRestoreGState(ctx);
  const CGFloat ring = (active ? 2.0 : 1.5) * u;
  UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(box, ring, ring)
                                                   cornerRadius:MAX(1.0, 3.0 * u - ring)];
  CGContextSetRGBFillColor(ctx,
                           SKClamp(s.red, 0.0, 1.0),
                           SKClamp(s.green, 0.0, 1.0),
                           SKClamp(s.blue, 0.0, 1.0),
                           1.0);
  [inner fill];
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect t = [self trackRect];
  const size_t px = (size_t)MAX(2.0, ceil(t.size.width * self.traitCollection.displayScale));
  [self rebuildBandIfNeeded:px];

  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);

  const CGFloat radius = MIN(SKTheme.fieldCornerRadius, t.size.height * 0.5);
  CGContextSaveGState(ctx);
  [[UIBezierPath bezierPathWithRoundedRect:t cornerRadius:radius] addClip];
  /* Blender's two bands: the upper 3/4 with alpha over the checkerboard, the lower 1/4 opaque. */
  const CGFloat solid = round(t.size.height * 0.25);
  const CGRect upper = CGRectMake(t.origin.x, t.origin.y, t.size.width, t.size.height - solid);
  const CGRect lower = CGRectMake(t.origin.x, CGRectGetMaxY(upper), t.size.width, solid);
  SKDrawCheckerboard(ctx, upper, MAX(4.0, round(8.0 * [self unit])));
  CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
  if (_band_alpha) {
    CGContextDrawImage(ctx, upper, _band_alpha);
  }
  if (_band_opaque) {
    CGContextDrawImage(ctx, lower, _band_opaque);
  }
  CGContextRestoreGState(ctx);

  UIColor *tint = self.stateTint;
  [(tint ?: (SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator))
      setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(t, 0.5, 0.5)
                                                   cornerRadius:radius];
  frame.lineWidth = tint ? 2.0 : 1.0;
  [frame stroke];

  /* Inactive stops first, the active one on top. */
  const NSInteger count = (NSInteger)_model.stops.count;
  for (NSInteger i = 0; i < count; i++) {
    if (i != _model.activeIndex) {
      [self drawStopAtIndex:i context:ctx];
    }
  }
  if (_model.activeIndex >= 0 && _model.activeIndex < count) {
    [self drawStopAtIndex:_model.activeIndex context:ctx];
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* Editing helpers. */

- (void)singleEdit:(void (^)(void))change
{
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  change();
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (void)addStopAtX:(CGFloat)x
{
  const CGFloat pos = [self positionForX:x];
  if ((NSInteger)_model.stops.count >= SKColorRampModel.maximumStops) {
    [self sk_playHaptic:SKHapticEventError];
    return;
  }
  [self singleEdit:^{
    [self.model addStopAtPosition:pos];
  }];
  [self sk_playHaptic:SKHapticEventSelection];
}

/* Tracking: Blender's `do_but_COLORBAND`. */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  _drag_index = -1;
  _drag_picked_up = NO;
  if (mods & SKModifierCtrl) {
    /* Ctrl+click adds a stop under the pointer. */
    [self addStopAtX:p.x];
    [SKModifiers.shared consumeLatched];
    return NO;
  }
  const NSInteger index = [self stopIndexAtPoint:p];
  if (index < 0) {
    return YES; /* Empty track: a hold adds a stop (see handleHold:). */
  }
  if (index != _model.activeIndex) {
    _model.activeIndex = index;
    [self sk_playHaptic:SKHapticEventSelection];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  _drag_index = index;
  _drag_orig_pos = _model.stops[index].position;
  _drag_pos = _drag_orig_pos;
  _drag_last_x = _drag_start_x = p.x;
  _drag_limit_side = 0;
  _drag_snap_index = NSIntegerMin;
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  if (_drag_index < 0) {
    return YES;
  }
  const CGPoint p = [touch locationInView:self];
  if (!_drag_picked_up) {
    if (fabs(p.x - _drag_start_x) <= 4.0) {
      return YES;
    }
    _drag_picked_up = YES;
    [self sk_playHaptic:SKHapticEventPickUp];
    _drag_last_x = p.x;
  }
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  const CGFloat factor = (mods & SKModifierShift) ? 0.1 : 1.0;
  _drag_pos += (p.x - _drag_last_x) / [self trackRect].size.width * factor;
  _drag_last_x = p.x;
  const NSInteger side = (_drag_pos <= 0.0) ? -1 : (_drag_pos >= 1.0 ? 1 : 0);
  if (side != 0 && side != _drag_limit_side) {
    [self sk_playHaptic:SKHapticEventLimit];
  }
  _drag_limit_side = side;
  _drag_pos = SKClamp(_drag_pos, 0.0, 1.0);
  CGFloat pos = _drag_pos;
  if (mods & SKModifierCtrl) {
    pos = round(pos * 20.0) / 20.0;
    const NSInteger snap = lround(pos * 20.0);
    if (snap != _drag_snap_index) {
      _drag_snap_index = snap;
      [self sk_playHaptic:SKHapticEventAlignment];
    }
  }
  if (pos != _model.stops[_drag_index].position) {
    _drag_index = [_model moveStopAtIndex:_drag_index toPosition:pos];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_drag_index >= 0) {
    if (_drag_picked_up) {
      [self sk_playHaptic:SKHapticEventDrop];
    }
    _drag_index = -1;
    _drag_picked_up = NO;
    [self setNeedsDisplay];
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  if (_drag_index >= 0) {
    if (_drag_picked_up) {
      [_model moveStopAtIndex:_drag_index toPosition:_drag_orig_pos];
      [self sendActionsForControlEvents:UIControlEventValueChanged];
      [self sendActionsForControlEvents:SKControlEventEditingCancelled];
    }
    else {
      /* A hold on a stop (its menu) cancels the touch: nothing moved, nothing to restore. */
      [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
    }
    _drag_index = -1;
    _drag_picked_up = NO;
    [self setNeedsDisplay];
  }
  [SKModifiers.shared consumeLatched];
}

/* Hold on empty track: add a stop there. */

- (void)handleHold:(UILongPressGestureRecognizer *)gesture
{
  if (gesture.state != UIGestureRecognizerStateBegan || !self.enabled) {
    return;
  }
  const CGPoint p = [gesture locationInView:self];
  if ([self stopIndexAtPoint:p] >= 0) {
    return; /* The stop's context menu handles it. */
  }
  [self addStopAtX:p.x];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture == _hold) {
    return [self stopIndexAtPoint:[gesture locationInView:self]] < 0;
  }
  return [super gestureRecognizerShouldBegin:gesture];
}

/* Menu: Blender's color ramp specials, plus Delete for the stop under the finger. */

- (CGPoint)menuLocation
{
  return _menu_location;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  _menu_location = location;
  /* The built-in menu only opens on a stop, so holding the empty track adds a stop instead. */
  if (self.contextMenuProvider == _default_menu && [self stopIndexAtPoint:location] < 0) {
    return nil;
  }
  return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

- (NSArray<UIMenuElement *> *)rampMenuElementsAtPoint:(CGPoint)point
{
  __weak SKColorRamp *weak = self;
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  const NSInteger index = [self stopIndexAtPoint:point];
  if (index >= 0) {
    UIAction *del = [UIAction actionWithTitle:@"Delete Color Stop"
                                        image:[SKIcons symbol:@"trash" size:17.0]
                                   identifier:nil
                                      handler:^(UIAction *action) {
                                        SKColorRamp *r = weak;
                                        [r singleEdit:^{
                                          [r.model removeStopAtIndex:index];
                                        }];
                                      }];
    del.attributes = UIMenuElementAttributesDestructive |
                     (_model.stops.count < 2 ? UIMenuElementAttributesDisabled : 0);
    [items addObject:[UIMenu menuWithTitle:@""
                                     image:nil
                                identifier:nil
                                   options:UIMenuOptionsDisplayInline
                                  children:@[ del ]]];
  }
  UIAction * (^special)(NSString *, NSString *, void (^)(SKColorRampModel *)) =
      ^UIAction *(NSString *title, NSString *symbol, void (^op)(SKColorRampModel *)) {
        return [UIAction actionWithTitle:title
                                   image:symbol ? [SKIcons symbol:symbol size:17.0] : nil
                              identifier:nil
                                 handler:^(UIAction *action) {
                                   SKColorRamp *r = weak;
                                   [r singleEdit:^{
                                     op(r.model);
                                   }];
                                 }];
      };
  [items addObject:special(@"Flip Color Ramp", @"arrow.left.and.right", ^(SKColorRampModel *m) {
           [m flip];
         })];
  [items addObject:special(@"Distribute Stops from Left", nil, ^(SKColorRampModel *m) {
           [m distributeFromLeft];
         })];
  [items addObject:special(@"Distribute Stops Evenly", nil, ^(SKColorRampModel *m) {
           [m distributeEvenly];
         })];
  [items addObject:special(@"Reset Color Ramp", @"arrow.counterclockwise", ^(SKColorRampModel *m) {
           [m reset];
         })];
  return items;
}

/* VoiceOver: one adjustable element per stop. */

- (NSArray *)accessibilityElements
{
  if (_ax_stops == nil) {
    NSMutableArray *elements = [NSMutableArray array];
    const NSInteger count = (NSInteger)_model.stops.count;
    __weak SKColorRamp *weak = self;
    for (NSInteger i = 0; i < count; i++) {
      SKDrawnAXElement *e = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
      e.accessibilityLabel = [NSString stringWithFormat:@"Color stop %ld of %ld",
                                                        (long)(i + 1),
                                                        (long)count];
      e.frameProvider = ^CGRect {
        SKColorRamp *r = weak;
        if (r == nil || i >= (NSInteger)r.model.stops.count) {
          return CGRectZero;
        }
        const CGFloat x = [r xForPosition:r.model.stops[i].position];
        return CGRectMake(x - k_stop_pick, 0, k_stop_pick * 2.0, r.bounds.size.height);
      };
      e.valueProvider = ^NSString * {
        SKColorRamp *r = weak;
        if (r == nil || i >= (NSInteger)r.model.stops.count) {
          return nil;
        }
        SKColorRampStop *s = r.model.stops[i];
        return [NSString stringWithFormat:@"%@position %.2f, %@",
                                          (i == r.model.activeIndex) ? @"Active, " : @"",
                                          s.position,
                                          SKColorAccessibilityValue(s.color, YES)];
      };
      void (^step)(CGFloat) = ^(CGFloat delta) {
        SKColorRamp *r = weak;
        if (r == nil || i >= (NSInteger)r.model.stops.count) {
          return;
        }
        [r singleEdit:^{
          r.model.activeIndex = i;
          [r.model moveStopAtIndex:i toPosition:r.model.stops[i].position + delta];
        }];
      };
      e.onIncrement = ^{
        step(0.01);
      };
      e.onDecrement = ^{
        step(-0.01);
      };
      e.onActivate = ^BOOL {
        SKColorRamp *r = weak;
        r.model.activeIndex = i;
        [r sendActionsForControlEvents:UIControlEventValueChanged];
        return YES;
      };
      e.accessibilityCustomActions = @[ [[UIAccessibilityCustomAction alloc]
          initWithName:@"Delete color stop"
         actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
           SKColorRamp *r = weak;
           __block BOOL ok = NO;
           [r singleEdit:^{
             ok = [r.model removeStopAtIndex:i];
           }];
           return ok;
         }] ];
      e.accessibilityHint = self.tooltip;
      [elements addObject:e];
    }
    _ax_stops = elements;
  }
  return _ax_stops;
}

@end

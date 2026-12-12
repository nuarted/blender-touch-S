/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The model recomputes handles and the sampled polyline once per change (a few hundred points);
 * the canvas draws paths from them with Core Graphics. Only the view rectangle changes during a
 * pinch or pan, so those redraw without touching the model's math.
 */

#import "SKCurveView.h"
#import "SKDrawnCommon.h"
#import "SKItems.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

NSNotificationName const SKCurveModelDidChangeNotification = @"SKCurveModelDidChangeNotification";

/** Blender's `CM_RESOL`: samples per Bézier segment. */
static const int k_resol = 32;

static CGPoint pt_add(CGPoint a, CGPoint b)
{
  return CGPointMake(a.x + b.x, a.y + b.y);
}

static CGPoint pt_sub(CGPoint a, CGPoint b)
{
  return CGPointMake(a.x - b.x, a.y - b.y);
}

static CGPoint pt_mul(CGPoint a, CGFloat f)
{
  return CGPointMake(a.x * f, a.y * f);
}

static CGFloat pt_len(CGPoint a)
{
  return hypot(a.x, a.y);
}

/* -------------------------------------------------------------------- */
/* Point. */

@implementation SKCurvePoint

+ (instancetype)pointWithLocation:(CGPoint)location handleType:(SKCurveHandleType)type
{
  SKCurvePoint *p = [[self alloc] init];
  p->_location = location;
  p->_handleType = type;
  p->_handle1 = location;
  p->_handle2 = location;
  p->_tag = -1;
  return p;
}

+ (instancetype)pointWithLocation:(CGPoint)location
                       handleType:(SKCurveHandleType)type
                          handle1:(CGPoint)handle1
                          handle2:(CGPoint)handle2
                         selected:(BOOL)selected
                              tag:(NSInteger)tag
{
  SKCurvePoint *p = [[self alloc] init];
  p->_location = location;
  p->_handleType = type;
  p->_handle1 = handle1;
  p->_handle2 = handle2;
  p->_selected = selected;
  p->_tag = tag;
  return p;
}

- (SKCurvePoint *)copyWith:(void (^)(SKCurvePoint *p))change
{
  SKCurvePoint *p = [[SKCurvePoint alloc] init];
  p->_location = _location;
  p->_handleType = _handleType;
  p->_selected = _selected;
  p->_handle1 = _handle1;
  p->_handle2 = _handle2;
  p->_tag = _tag;
  change(p);
  return p;
}

- (SKCurvePoint *)withLocation:(CGPoint)location
{
  return [self copyWith:^(SKCurvePoint *p) {
    /* Stored handles travel with their point. */
    const CGPoint d = pt_sub(location, p->_location);
    p->_location = location;
    p->_handle1 = pt_add(p->_handle1, d);
    p->_handle2 = pt_add(p->_handle2, d);
  }];
}

- (SKCurvePoint *)withSelected:(BOOL)selected
{
  return [self copyWith:^(SKCurvePoint *p) {
    p->_selected = selected;
  }];
}

- (SKCurvePoint *)withHandleType:(SKCurveHandleType)type h1:(CGPoint)h1 h2:(CGPoint)h2
{
  return [self copyWith:^(SKCurvePoint *p) {
    p->_handleType = type;
    p->_handle1 = h1;
    p->_handle2 = h2;
  }];
}

@end

/* -------------------------------------------------------------------- */
/* Handle math: `calchandle_curvemap`, ported. */

static BOOL is_auto(SKCurveHandleType t)
{
  return t == SKCurveHandleAuto || t == SKCurveHandleAutoClamped;
}

static void calc_handle(CGPoint p2,
                        const CGPoint *prev,
                        const CGPoint *next,
                        SKCurveHandleType type,
                        CGPoint *r_h1,
                        CGPoint *r_h2)
{
  if (type == SKCurveHandleFree || type == SKCurveHandleAligned) {
    return; /* Stored handles. */
  }
  CGPoint p1, p3;
  if (prev == NULL) {
    p3 = *next;
    p1 = CGPointMake(2.0 * p2.x - p3.x, 2.0 * p2.y - p3.y);
  }
  else {
    p1 = *prev;
  }
  if (next == NULL) {
    p3 = CGPointMake(2.0 * p2.x - p1.x, 2.0 * p2.y - p1.y);
  }
  else {
    p3 = *next;
  }
  const CGPoint dvec_a = pt_sub(p2, p1);
  const CGPoint dvec_b = pt_sub(p3, p2);
  CGFloat len_a = pt_len(dvec_a);
  CGFloat len_b = pt_len(dvec_b);
  if (len_a == 0.0) {
    len_a = 1.0;
  }
  if (len_b == 0.0) {
    len_b = 1.0;
  }
  *r_h1 = *r_h2 = p2;
  if (is_auto(type)) {
    const CGPoint tvec = CGPointMake(dvec_b.x / len_b + dvec_a.x / len_a,
                                     dvec_b.y / len_b + dvec_a.y / len_a);
    const CGFloat len = pt_len(tvec) * 2.5614;
    if (len != 0.0) {
      *r_h1 = pt_sub(p2, pt_mul(tvec, len_a / len));
      *r_h2 = pt_add(p2, pt_mul(tvec, len_b / len));
      if (type == SKCurveHandleAutoClamped && next && prev) {
        /* Keep horizontal at extremes; elsewhere not beyond the neighbors' heights. */
        const CGFloat ydiff1 = prev->y - p2.y;
        const CGFloat ydiff2 = next->y - p2.y;
        if ((ydiff1 <= 0.0 && ydiff2 <= 0.0) || (ydiff1 >= 0.0 && ydiff2 >= 0.0)) {
          r_h1->y = p2.y;
          r_h2->y = p2.y;
        }
        else if (ydiff1 <= 0.0) {
          r_h1->y = MAX(prev->y, r_h1->y);
          r_h2->y = MIN(next->y, r_h2->y);
        }
        else {
          r_h1->y = MIN(prev->y, r_h1->y);
          r_h2->y = MAX(next->y, r_h2->y);
        }
      }
    }
  }
  else if (type == SKCurveHandleVector) {
    *r_h1 = pt_sub(p2, pt_mul(dvec_a, 1.0 / 3.0));
    *r_h2 = pt_add(p2, pt_mul(dvec_b, 1.0 / 3.0));
  }
}

static CGPoint bezier(CGPoint p0, CGPoint p1, CGPoint p2, CGPoint p3, CGFloat t)
{
  const CGFloat mt = 1.0 - t;
  const CGFloat a = mt * mt * mt, b = 3.0 * mt * mt * t, c = 3.0 * mt * t * t, d = t * t * t;
  return CGPointMake(a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                     a * p0.y + b * p1.y + c * p2.y + d * p3.y);
}

static CGFloat dist_to_segment(CGPoint p, CGPoint a, CGPoint b)
{
  const CGPoint ab = pt_sub(b, a);
  const CGFloat l2 = ab.x * ab.x + ab.y * ab.y;
  CGFloat t = l2 > 0.0 ? ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2 : 0.0;
  t = SKClamp(t, 0.0, 1.0);
  return pt_len(pt_sub(p, pt_add(a, pt_mul(ab, t))));
}

/* -------------------------------------------------------------------- */
/* Model. */

@interface SKCurveModel ()
- (void)setPoints:(NSArray<SKCurvePoint *> *)points active:(nullable SKCurvePoint *)active;
- (CGPoint)clip:(CGPoint)p;
- (const CGPoint *)polyPoints:(NSInteger *)r_count;
@end

@implementation SKCurveModel {
  NSArray<SKCurvePoint *> *_points;
  CGPoint *_h1;
  CGPoint *_h2;
  CGPoint *_poly;
  NSInteger _poly_count;
  CGPoint _ext_in;
  CGPoint _ext_out;
}

- (instancetype)initWithKind:(SKCurveKind)kind
{
  if (!(self = [super init])) {
    return nil;
  }
  _kind = kind;
  _clipping = YES;
  _clipRect = CGRectMake(0, 0, 1, 1);
  _viewRect = _clipRect;
  _activeIndex = -1;
  [self resetPointsQuiet];
  return self;
}

- (instancetype)init
{
  return [self initWithKind:SKCurveKindMapping];
}

- (void)dealloc
{
  free(_h1);
  free(_h2);
  free(_poly);
}

- (void)resetPointsQuiet
{
  if (_kind == SKCurveKindMapping) {
    _points = @[
      [SKCurvePoint pointWithLocation:CGPointMake(0, 0) handleType:SKCurveHandleAuto],
      [SKCurvePoint pointWithLocation:CGPointMake(1, 1) handleType:SKCurveHandleAuto],
    ];
    _activeIndex = -1;
    [self recompute];
  }
  else {
    [self buildPreset:_preset];
  }
}

/* Profile presets: `BKE_curveprofile_reset`. */
- (void)buildPreset:(SKCurveProfilePreset)preset
{
  NSMutableArray<SKCurvePoint *> *m = [NSMutableArray array];
  void (^add)(CGFloat, CGFloat, SKCurveHandleType) = ^(CGFloat x, CGFloat y, SKCurveHandleType t) {
    [m addObject:[SKCurvePoint pointWithLocation:CGPointMake(x, y) handleType:t]];
  };
  const SKCurveHandleType V = SKCurveHandleVector, A = SKCurveHandleAuto;
  switch (preset) {
    case SKCurveProfilePresetLine:
      add(1.0, 0.0, A);
      add(0.0, 1.0, A);
      break;
    case SKCurveProfilePresetSupports: {
      /* `curveprofile_build_supports`, index for index: the arc overwrites the (1, 0.5) point
       * and the vector point at (0.5, 1) overwrites the arc's last one. */
      const NSInteger n = (_segments < 4) ? 5 : _segments + 1;
      CGPoint *pts = calloc((size_t)n, sizeof(CGPoint));
      SKCurveHandleType *types = calloc((size_t)n, sizeof(SKCurveHandleType));
      pts[0] = CGPointMake(1.0, 0.0);
      types[0] = V;
      pts[1] = CGPointMake(1.0, 0.5);
      types[1] = V;
      for (NSInteger i = 1; i < n - 2; i++) {
        const CGFloat f = (CGFloat)i / (CGFloat)(n - 3);
        pts[i] = CGPointMake(1.0 - 0.5 * (1.0 - cos(f * M_PI_2)), 0.5 + 0.5 * sin(f * M_PI_2));
        types[i] = A;
      }
      pts[n - 2] = CGPointMake(0.5, 1.0);
      types[n - 2] = V;
      pts[n - 1] = CGPointMake(0.0, 1.0);
      types[n - 1] = V;
      for (NSInteger i = 0; i < n; i++) {
        add(pts[i].x, pts[i].y, types[i]);
      }
      free(pts);
      free(types);
      break;
    }
    case SKCurveProfilePresetCornice: {
      const CGFloat pts[13][2] = {{1.0, 0.0},
                                  {1.0, 0.125},
                                  {0.92, 0.16},
                                  {0.875, 0.25},
                                  {0.8, 0.25},
                                  {0.733, 0.433},
                                  {0.582, 0.522},
                                  {0.4, 0.6},
                                  {0.289, 0.727},
                                  {0.25, 0.925},
                                  {0.175, 0.925},
                                  {0.175, 1.0},
                                  {0.0, 1.0}};
      const BOOL autos[13] = {0, 0, 1, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0};
      for (int i = 0; i < 13; i++) {
        add(pts[i][0], pts[i][1], autos[i] ? A : V);
      }
      break;
    }
    case SKCurveProfilePresetCrown: {
      const CGFloat pts[11][2] = {{1.0, 0.0},
                                  {1.0, 0.25},
                                  {0.75, 0.25},
                                  {0.75, 0.325},
                                  {0.925, 0.4},
                                  {0.975, 0.5},
                                  {0.94, 0.65},
                                  {0.85, 0.75},
                                  {0.75, 0.875},
                                  {0.7, 1.0},
                                  {0.0, 1.0}};
      const BOOL autos[11] = {0, 0, 0, 0, 1, 1, 1, 1, 1, 0, 0};
      for (int i = 0; i < 11; i++) {
        add(pts[i][0], pts[i][1], autos[i] ? A : V);
      }
      break;
    }
    case SKCurveProfilePresetSteps: {
      const NSInteger n = (_segments == 0) ? 17 : _segments + 1;
      if (n <= 2) {
        add(1.0, 0.0, V);
        add(0.0, 1.0, V);
        break;
      }
      const CGFloat steps_x = (n % 2 == 0) ? n : (n - 1);
      const CGFloat steps_y = (n % 2 == 0) ? (n - 2) : (n - 1);
      for (NSInteger i = 0; i < n; i++) {
        const NSInteger sx = (i + 1) / 2, sy = i / 2;
        add(1.0 - (2.0 * sx) / steps_x, (2.0 * sy) / steps_y, V);
      }
      break;
    }
  }
  _preset = preset;
  _points = m;
  _activeIndex = -1;
  [self recompute];
}

/* Handles and the sampled polyline. */

- (void)recompute
{
  const NSInteger n = (NSInteger)_points.count;
  free(_h1);
  free(_h2);
  free(_poly);
  _h1 = calloc(MAX(1, n), sizeof(CGPoint));
  _h2 = calloc(MAX(1, n), sizeof(CGPoint));
  CGPoint *p = calloc(MAX(1, n), sizeof(CGPoint));
  for (NSInteger i = 0; i < n; i++) {
    p[i] = _points[i].location;
    _h1[i] = _points[i].handle1;
    _h2[i] = _points[i].handle2;
  }
  if (n >= 2) {
    for (NSInteger i = 0; i < n; i++) {
      calc_handle(p[i],
                  i > 0 ? &p[i - 1] : NULL,
                  i < n - 1 ? &p[i + 1] : NULL,
                  _points[i].handleType,
                  &_h1[i],
                  &_h2[i]);
    }
    /* Mapping: end handles point at their neighbor's handle (`curvemap_make_table`). */
    if (_kind == SKCurveKindMapping && n > 2) {
      if (_points[0].handleType == SKCurveHandleAuto) {
        const CGFloat hlen = pt_len(pt_sub(p[0], _h2[0]));
        CGPoint v = _h1[1];
        v.x = MAX(v.x, p[0].x);
        v = pt_sub(v, p[0]);
        const CGFloat nlen = pt_len(v);
        if (nlen > FLT_EPSILON) {
          v = pt_mul(v, hlen / nlen);
          _h2[0] = pt_add(p[0], v);
          _h1[0] = pt_sub(p[0], v);
        }
      }
      const NSInteger a = n - 1;
      if (_points[a].handleType == SKCurveHandleAuto) {
        const CGFloat hlen = pt_len(pt_sub(p[a], _h1[a]));
        CGPoint v = _h2[a - 1];
        v.x = MIN(v.x, p[a].x);
        v = pt_sub(v, p[a]);
        const CGFloat nlen = pt_len(v);
        if (nlen > FLT_EPSILON) {
          v = pt_mul(v, hlen / nlen);
          _h1[a] = pt_add(p[a], v);
          _h2[a] = pt_sub(p[a], v);
        }
      }
    }
    _ext_in = pt_sub(_h1[0], p[0]);
    _ext_out = pt_sub(p[n - 1], _h2[n - 1]);
  }
  else {
    _ext_in = _ext_out = CGPointZero;
  }

  _poly_count = (n >= 2) ? (n - 1) * k_resol + 1 : n;
  _poly = calloc(MAX(1, _poly_count), sizeof(CGPoint));
  if (n >= 2) {
    NSInteger k = 0;
    for (NSInteger i = 0; i < n - 1; i++) {
      for (int s = 0; s < k_resol; s++) {
        _poly[k++] = bezier(p[i], _h2[i], _h1[i + 1], p[i + 1], (CGFloat)s / k_resol);
      }
    }
    _poly[k] = p[n - 1];
  }
  else if (n == 1) {
    _poly[0] = p[0];
  }
  free(p);
}

- (void)changed
{
  [self recompute];
  [NSNotificationCenter.defaultCenter postNotificationName:SKCurveModelDidChangeNotification
                                                    object:self];
}

- (NSArray<SKCurvePoint *> *)points
{
  return _points;
}

- (void)setPoints:(NSArray<SKCurvePoint *> *)points active:(SKCurvePoint *)active
{
  if (_kind == SKCurveKindMapping) {
    points = [points sortedArrayWithOptions:NSSortStable
                            usingComparator:^NSComparisonResult(SKCurvePoint *a, SKCurvePoint *b) {
                              if (a.location.x < b.location.x) {
                                return NSOrderedAscending;
                              }
                              return (a.location.x > b.location.x) ? NSOrderedDescending :
                                                                     NSOrderedSame;
                            }];
  }
  _points = [points copy];
  const NSUInteger index = active ? [_points indexOfObjectIdenticalTo:active] : NSNotFound;
  _activeIndex = (index == NSNotFound) ? -1 : (NSInteger)index;
  [self changed];
}

- (void)setPoints:(NSArray<SKCurvePoint *> *)points
{
  SKCurvePoint *active = (_activeIndex >= 0 && _activeIndex < (NSInteger)points.count) ?
                             points[_activeIndex] :
                             nil;
  [self setPoints:points active:active];
}

- (void)setActiveIndex:(NSInteger)activeIndex
{
  _activeIndex = (activeIndex >= 0 && activeIndex < (NSInteger)_points.count) ? activeIndex : -1;
  [self changed];
}

- (void)setClipping:(BOOL)clipping
{
  _clipping = clipping;
  [self changed];
}

- (void)setClipRect:(CGRect)clipRect
{
  _clipRect = clipRect;
  [self changed];
}

- (void)setExtend:(SKCurveExtend)extend
{
  _extend = extend;
  [self changed];
}

- (void)setSegments:(NSInteger)segments
{
  _segments = MAX(0, segments);
  [self changed];
}

- (void)setPreset:(SKCurveProfilePreset)preset
{
  _preset = preset;
  [self changed];
}

- (CGPoint)clip:(CGPoint)p
{
  if (!_clipping) {
    return p;
  }
  return CGPointMake(SKClamp(p.x, CGRectGetMinX(_clipRect), CGRectGetMaxX(_clipRect)),
                     SKClamp(p.y, CGRectGetMinY(_clipRect), CGRectGetMaxY(_clipRect)));
}

- (NSArray<SKCurvePoint *> *)deselectedPoints
{
  NSMutableArray *m = [NSMutableArray arrayWithCapacity:_points.count];
  for (SKCurvePoint *p in _points) {
    [m addObject:p.selected ? [p withSelected:NO] : p];
  }
  return m;
}

- (NSInteger)insertPointAt:(CGPoint)location
{
  location = [self clip:location];
  NSMutableArray *m = [[self deselectedPoints] mutableCopy];
  SKCurvePoint *added;
  if (_kind == SKCurveKindMapping) {
    added = [[SKCurvePoint pointWithLocation:location handleType:SKCurveHandleAuto]
        withSelected:YES];
    [m addObject:added];
  }
  else {
    /* `BKE_curveprofile_insert`: into the segment nearest the location; vector handles when both
     * neighbors have them. */
    NSInteger best = 0;
    CGFloat best_d = CGFLOAT_MAX;
    for (NSInteger i = 0; i + 1 < (NSInteger)m.count; i++) {
      const CGFloat d = dist_to_segment(
          location, ((SKCurvePoint *)m[i]).location, ((SKCurvePoint *)m[i + 1]).location);
      if (d < best_d) {
        best_d = d;
        best = i;
      }
    }
    const BOOL vect = ((SKCurvePoint *)m[best]).handleType == SKCurveHandleVector &&
                      ((SKCurvePoint *)m[best + 1]).handleType == SKCurveHandleVector;
    added = [[SKCurvePoint pointWithLocation:location
                                  handleType:vect ? SKCurveHandleVector : SKCurveHandleAuto]
        withSelected:YES];
    [m insertObject:added atIndex:best + 1];
  }
  [self setPoints:m active:added];
  return _activeIndex;
}

- (BOOL)canRemovePointAtIndex:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_points.count || _points.count <= 2) {
    return NO;
  }
  if (_kind == SKCurveKindProfile && (index == 0 || index == (NSInteger)_points.count - 1)) {
    return NO;
  }
  return YES;
}

- (BOOL)removePointAtIndex:(NSInteger)index
{
  if (![self canRemovePointAtIndex:index]) {
    return NO;
  }
  NSMutableArray *m = [_points mutableCopy];
  [m removeObjectAtIndex:index];
  [self setPoints:m active:nil];
  return YES;
}

- (void)removeSelectedPoints
{
  NSMutableArray *m = [NSMutableArray array];
  const NSInteger n = (NSInteger)_points.count;
  for (NSInteger i = 0; i < n; i++) {
    SKCurvePoint *p = _points[i];
    const BOOL keep_end = (_kind == SKCurveKindProfile) && (i == 0 || i == n - 1);
    if (!p.selected || keep_end) {
      [m addObject:p];
    }
  }
  while (m.count < 2 && m.count < _points.count) {
    /* Never fewer than two points. */
    for (SKCurvePoint *p in _points) {
      if (![m containsObject:p]) {
        [m addObject:p];
        break;
      }
    }
  }
  [self setPoints:m active:nil];
}

- (NSInteger)movePointAtIndex:(NSInteger)index to:(CGPoint)location
{
  if (index < 0 || index >= (NSInteger)_points.count) {
    return index;
  }
  SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
  SKCurvePoint *moved = [_points[index] withLocation:[self clip:location]];
  NSMutableArray *m = [_points mutableCopy];
  m[index] = moved;
  [self setPoints:m active:(active == _points[index]) ? moved : active];
  return (NSInteger)[_points indexOfObjectIdenticalTo:moved];
}

- (void)moveHandle:(int)which ofPointAtIndex:(NSInteger)index to:(CGPoint)location
{
  if (index < 0 || index >= (NSInteger)_points.count) {
    return;
  }
  SKCurvePoint *p = _points[index];
  if (p.handleType != SKCurveHandleFree && p.handleType != SKCurveHandleAligned) {
    return;
  }
  CGPoint h1 = p.handle1, h2 = p.handle2;
  if (which == 1) {
    h1 = location;
  }
  else {
    h2 = location;
  }
  if (p.handleType == SKCurveHandleAligned) {
    /* Keep the other handle opposite, at its own length. */
    const CGPoint moved = pt_sub(which == 1 ? h1 : h2, p.location);
    const CGFloat ml = pt_len(moved);
    if (ml > 1e-6) {
      const CGFloat ol = pt_len(pt_sub(which == 1 ? h2 : h1, p.location));
      const CGPoint opp = pt_sub(p.location, pt_mul(moved, ol / ml));
      if (which == 1) {
        h2 = opp;
      }
      else {
        h1 = opp;
      }
    }
  }
  SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
  SKCurvePoint *changed = [p withHandleType:p.handleType h1:h1 h2:h2];
  NSMutableArray *m = [_points mutableCopy];
  m[index] = changed;
  [self setPoints:m active:(active == p) ? changed : active];
}

- (void)setSelected:(BOOL)selected forPointAtIndex:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_points.count) {
    return;
  }
  SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
  SKCurvePoint *p = [_points[index] withSelected:selected];
  NSMutableArray *m = [_points mutableCopy];
  m[index] = p;
  if (selected) {
    active = p;
  }
  else if (active == _points[index]) {
    active = nil;
  }
  [self setPoints:m active:active];
}

- (void)selectOnly:(NSInteger)index
{
  NSMutableArray *m = [[self deselectedPoints] mutableCopy];
  SKCurvePoint *active = nil;
  if (index >= 0 && index < (NSInteger)m.count) {
    active = [m[index] withSelected:YES];
    m[index] = active;
  }
  [self setPoints:m active:active];
}

- (void)setHandleTypeOfSelection:(SKCurveHandleType)type
{
  if (_kind == SKCurveKindMapping && (type == SKCurveHandleFree || type == SKCurveHandleAligned)) {
    type = SKCurveHandleAuto;
  }
  if (_kind == SKCurveKindProfile && type == SKCurveHandleAutoClamped) {
    type = SKCurveHandleAuto;
  }
  NSMutableArray *m = [_points mutableCopy];
  SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
  for (NSInteger i = 0; i < (NSInteger)m.count; i++) {
    SKCurvePoint *p = m[i];
    if (!p.selected) {
      continue;
    }
    /* Free and aligned start from the handles as they are drawn now. */
    SKCurvePoint *q = [p withHandleType:type h1:_h1[i] h2:_h2[i]];
    if (p == active) {
      active = q;
    }
    m[i] = q;
  }
  [self setPoints:m active:active];
}

- (void)removeDoubles
{
  /* `BKE_curvemapping_changed(..., true)`: points closer than 1% of the clip width merge. */
  const CGFloat thresh = 0.01 * _clipRect.size.width;
  NSMutableArray<SKCurvePoint *> *m = [_points mutableCopy];
  BOOL removed = NO;
  for (NSInteger a = 0; a + 1 < (NSInteger)m.count && m.count > 2; a++) {
    const CGFloat d = pt_len(pt_sub(m[a].location, m[a + 1].location));
    if (d < thresh) {
      if (_kind == SKCurveKindProfile && (a + 1 == (NSInteger)m.count - 1)) {
        [m removeObjectAtIndex:a];
      }
      else {
        [m removeObjectAtIndex:(a == 0) ? a + 1 : a];
      }
      removed = YES;
      a--;
    }
  }
  if (removed) {
    SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
    [self setPoints:m active:active];
  }
}

- (void)resetCurve
{
  [self resetPointsQuiet];
  [self changed];
}

- (void)resetView
{
  _viewRect = _clipRect;
  [self changed];
}

- (void)applyPreset:(SKCurveProfilePreset)preset
{
  [self buildPreset:preset];
  [self changed];
}

- (void)reversePath
{
  /* `BKE_curveprofile_reverse`: reversed order, x and y swapped (mirror across the diagonal). */
  NSMutableArray *m = [NSMutableArray arrayWithCapacity:_points.count];
  SKCurvePoint *active = (_activeIndex >= 0) ? _points[_activeIndex] : nil;
  SKCurvePoint *new_active = nil;
  for (SKCurvePoint *p in _points.reverseObjectEnumerator) {
    SKCurvePoint *q = [[p withLocation:CGPointMake(p.location.y, p.location.x)]
        withHandleType:p.handleType
                    h1:CGPointMake(p.handle2.y, p.handle2.x)
                    h2:CGPointMake(p.handle1.y, p.handle1.x)];
    if (p == active) {
      new_active = q;
    }
    [m addObject:q];
  }
  [self setPoints:m active:new_active];
}

/* Evaluation. */

- (CGFloat)evaluate:(CGFloat)x
{
  if (_poly_count == 0) {
    return x;
  }
  const CGPoint first = _poly[0], last = _poly[_poly_count - 1];
  if (x <= first.x) {
    if (_extend == SKCurveExtendHorizontal || _ext_in.x == 0.0) {
      return first.y;
    }
    return first.y + _ext_in.y * (x - first.x) / _ext_in.x;
  }
  if (x >= last.x) {
    if (_extend == SKCurveExtendHorizontal || _ext_out.x == 0.0) {
      return last.y;
    }
    return last.y - _ext_out.y * (last.x - x) / _ext_out.x;
  }
  for (NSInteger i = 1; i < _poly_count; i++) {
    if (_poly[i].x >= x) {
      const CGPoint a = _poly[i - 1], b = _poly[i];
      const CGFloat d = b.x - a.x;
      const CGFloat f = d > FLT_EPSILON ? (x - a.x) / d : 0.0;
      return a.y + (b.y - a.y) * f;
    }
  }
  return last.y;
}

- (NSArray<NSValue *> *)polyline
{
  NSMutableArray *m = [NSMutableArray arrayWithCapacity:_poly_count];
  for (NSInteger i = 0; i < _poly_count; i++) {
    [m addObject:[NSValue valueWithCGPoint:_poly[i]]];
  }
  return m;
}

- (const CGPoint *)polyPoints:(NSInteger *)r_count
{
  *r_count = _poly_count;
  return _poly;
}

- (CGPoint)extensionIn
{
  return _ext_in;
}

- (CGPoint)extensionOut
{
  return _ext_out;
}

- (void)handlesForPointAtIndex:(NSInteger)index handle1:(CGPoint *)r_h1 handle2:(CGPoint *)r_h2
{
  if (index < 0 || index >= (NSInteger)_points.count) {
    *r_h1 = *r_h2 = CGPointZero;
    return;
  }
  *r_h1 = _h1[index];
  *r_h2 = _h2[index];
}

@end

/* -------------------------------------------------------------------- */
/* Canvas. */

typedef NS_ENUM(NSInteger, SKCurveDragKind) {
  SKCurveDragNone,
  SKCurveDragPoints,
  SKCurveDragHandle,
  SKCurveDragEmpty,
};

@interface SKCurveView () <UIGestureRecognizerDelegate>
@end

@implementation SKCurveView {
  SKContextMenuProvider _default_menu;
  CGPoint _menu_location;
  CGFloat *_histogram;
  NSInteger _histogram_count;
  UIPinchGestureRecognizer *_pinch;
  UIPanGestureRecognizer *_pan2;
  CGRect _gesture_view_start;
  CGPoint _pinch_anchor;
  NSArray *_ax_elements;
  /* Drag. */
  SKCurveDragKind _drag;
  NSArray<SKCurvePoint *> *_drag_orig;
  NSInteger _drag_orig_active;
  NSInteger _drag_handle_point;
  int _drag_handle;
  CGPoint _drag_start;
  CGPoint _drag_last;
  CGPoint _drag_delta; /* Curve space, accumulated (Shift scales the finger's motion). */
  BOOL _drag_moved;
  BOOL _drag_picked_up;
  BOOL _drag_inserted;
  NSInteger _snap_key;
}

- (instancetype)initWithKind:(SKCurveKind)kind
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  [self setupWithKind:kind];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  [self setupWithKind:SKCurveKindMapping];
  return self;
}

- (void)setupWithKind:(SKCurveKind)kind
{
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = NO;
  self.clipsToBounds = NO;
  _sampleX = NAN;

  _pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
  _pinch.delegate = self;
  [self addGestureRecognizer:_pinch];
  _pan2 = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan2:)];
  _pan2.minimumNumberOfTouches = 2;
  _pan2.maximumNumberOfTouches = 2;
  _pan2.delegate = self;
  [self addGestureRecognizer:_pan2];

  _default_menu = ^UIMenu *(SKCurveView *view) {
    return [UIMenu menuWithTitle:@"" children:[view curveMenuElementsAtPoint:[view menuLocation]]];
  };
  self.contextMenuProvider = _default_menu;
  self.model = [[SKCurveModel alloc] initWithKind:kind];
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
  free(_histogram);
}

- (void)setModel:(SKCurveModel *)model
{
  if (_model) {
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:SKCurveModelDidChangeNotification
                                                object:_model];
  }
  _model = model ?: [[SKCurveModel alloc] initWithKind:SKCurveKindMapping];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(modelDidChange:)
                                             name:SKCurveModelDidChangeNotification
                                           object:_model];
  [self modelDidChange:nil];
}

- (void)modelDidChange:(NSNotification *)note
{
  [self setNeedsDisplay];
  if (_ax_elements.count != _model.points.count + 1) {
    _ax_elements = nil;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
  }
}

- (void)setCurveColor:(UIColor *)curveColor
{
  _curveColor = [curveColor copy];
  [self setNeedsDisplay];
}

- (void)setShowsHueBackground:(BOOL)showsHueBackground
{
  _showsHueBackground = showsHueBackground;
  [self setNeedsDisplay];
}

- (void)setSampleX:(CGFloat)sampleX
{
  _sampleX = sampleX;
  [self setNeedsDisplay];
}

- (void)setHistogram:(const CGFloat *)bins count:(NSInteger)count
{
  free(_histogram);
  _histogram = NULL;
  _histogram_count = 0;
  if (bins && count > 0) {
    _histogram = malloc(sizeof(CGFloat) * count);
    memcpy(_histogram, bins, sizeof(CGFloat) * count);
    _histogram_count = count;
  }
  [self setNeedsDisplay];
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(200.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(UIViewNoIntrinsicMetric, side);
}

/* Mapping between curve space and the canvas. */

- (CGFloat)unit
{
  return SKDrawnUnit(self.traitCollection);
}

- (CGRect)canvasRect
{
  const CGFloat pad = round(7.0 * [self unit]);
  return CGRectInset(self.bounds, pad, pad);
}

- (CGPoint)toView:(CGPoint)p
{
  const CGRect c = [self canvasRect];
  const CGRect v = _model.viewRect;
  return CGPointMake(c.origin.x + (p.x - v.origin.x) / v.size.width * c.size.width,
                     CGRectGetMaxY(c) - (p.y - v.origin.y) / v.size.height * c.size.height);
}

- (CGPoint)toCurve:(CGPoint)p
{
  const CGRect c = [self canvasRect];
  const CGRect v = _model.viewRect;
  return CGPointMake(v.origin.x + (p.x - c.origin.x) / c.size.width * v.size.width,
                     v.origin.y + (CGRectGetMaxY(c) - p.y) / c.size.height * v.size.height);
}

/** View-space motion → curve-space motion. */
- (CGPoint)curveDelta:(CGPoint)d
{
  const CGRect c = [self canvasRect];
  const CGRect v = _model.viewRect;
  return CGPointMake(d.x / c.size.width * v.size.width, -d.y / c.size.height * v.size.height);
}

- (CGFloat)pickRadius
{
  return MAX(22.0, 14.0 * [self unit]);
}

- (NSInteger)pointIndexAt:(CGPoint)p
{
  NSInteger best = -1;
  CGFloat best_d = [self pickRadius];
  NSInteger i = 0;
  for (SKCurvePoint *pt in _model.points) {
    const CGPoint q = [self toView:pt.location];
    const CGFloat d = hypot(q.x - p.x, q.y - p.y);
    if (d < best_d) {
      best_d = d;
      best = i;
    }
    i++;
  }
  return best;
}

- (BOOL)handleIsEditable:(SKCurvePoint *)p
{
  return _model.kind == SKCurveKindProfile &&
         (p.handleType == SKCurveHandleFree || p.handleType == SKCurveHandleAligned);
}

/** Free or aligned handles of selected profile points under `p`: returns the point index. */
- (NSInteger)handleAt:(CGPoint)p which:(int *)r_which
{
  if (_model.kind != SKCurveKindProfile) {
    return -1;
  }
  NSInteger best = -1;
  CGFloat best_d = [self pickRadius] * 0.8;
  for (NSInteger i = 0; i < (NSInteger)_model.points.count; i++) {
    SKCurvePoint *pt = _model.points[i];
    if (!pt.selected || ![self handleIsEditable:pt]) {
      continue;
    }
    CGPoint h1, h2;
    [_model handlesForPointAtIndex:i handle1:&h1 handle2:&h2];
    const CGPoint hs[2] = {[self toView:h1], [self toView:h2]};
    for (int k = 0; k < 2; k++) {
      const CGFloat d = hypot(hs[k].x - p.x, hs[k].y - p.y);
      if (d < best_d) {
        best_d = d;
        best = i;
        *r_which = k + 1;
      }
    }
  }
  return best;
}

/* Drawing. */

- (UIColor *)lineColor
{
  return _curveColor ?: [UIColor colorWithWhite:0.92 alpha:1.0];
}

- (void)strokeGridStep:(CGFloat)step alpha:(CGFloat)alpha context:(CGContextRef)ctx
{
  const CGRect b = self.bounds;
  const CGPoint lo = [self toCurve:CGPointMake(b.origin.x, CGRectGetMaxY(b))];
  const CGPoint hi = [self toCurve:CGPointMake(CGRectGetMaxX(b), b.origin.y)];
  if (step <= 0.0 || (hi.x - lo.x) / step > 400.0 || (hi.y - lo.y) / step > 400.0) {
    return;
  }
  const CGFloat hair = 1.0 / MAX(1.0, self.traitCollection.displayScale);
  CGContextSetRGBStrokeColor(ctx, 1, 1, 1, alpha);
  CGContextSetLineWidth(ctx, hair);
  for (CGFloat x = ceil(lo.x / step) * step; x <= hi.x; x += step) {
    const CGFloat vx = [self toView:CGPointMake(x, 0)].x;
    CGContextMoveToPoint(ctx, vx, b.origin.y);
    CGContextAddLineToPoint(ctx, vx, CGRectGetMaxY(b));
  }
  for (CGFloat y = ceil(lo.y / step) * step; y <= hi.y; y += step) {
    const CGFloat vy = [self toView:CGPointMake(0, y)].y;
    CGContextMoveToPoint(ctx, b.origin.x, vy);
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(b), vy);
  }
  CGContextStrokePath(ctx);
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  const CGFloat u = [self unit];
  const CGFloat radius = SKTheme.fieldCornerRadius;
  SKCurveModel *model = _model;

  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);
  CGContextSaveGState(ctx);
  [[UIBezierPath bezierPathWithRoundedRect:b cornerRadius:radius] addClip];

  /* Backdrop. */
  [SKTheme.contentCard setFill];
  CGContextFillRect(ctx, b);

  if (_showsHueBackground) {
    /* Hue Correct: the hue strip over the unit square, a 1/6 grid in black. */
    const CGPoint p0 = [self toView:CGPointMake(0, 0)];
    const CGPoint p1 = [self toView:CGPointMake(1, 1)];
    const CGRect hue = CGRectMake(p0.x, p1.y, p1.x - p0.x, p0.y - p1.y);
    CGFloat comps[7 * 4], locs[7];
    for (int i = 0; i < 7; i++) {
      SKHSVToRGB(i / 6.0, 1.0, 1.0, &comps[i * 4], &comps[i * 4 + 1], &comps[i * 4 + 2]);
      comps[i * 4 + 3] = 1.0;
      locs[i] = i / 6.0;
    }
    CGGradientRef g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), comps, locs, 7);
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, hue);
    CGContextDrawLinearGradient(
        ctx, g, CGPointMake(hue.origin.x, 0), CGPointMake(CGRectGetMaxX(hue), 0), 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(g);
    CGContextSetRGBStrokeColor(ctx, 0, 0, 0, 48.0 / 255.0);
    CGContextSetLineWidth(ctx, 1.0);
    for (int i = 0; i <= 6; i++) {
      const CGFloat x = [self toView:CGPointMake(i / 6.0, 0)].x;
      const CGFloat y = [self toView:CGPointMake(0, i / 6.0)].y;
      CGContextMoveToPoint(ctx, x, b.origin.y);
      CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(b));
      CGContextMoveToPoint(ctx, b.origin.x, y);
      CGContextAddLineToPoint(ctx, CGRectGetMaxX(b), y);
    }
    CGContextStrokePath(ctx);
  }
  else {
    /* Grid every 0.25 and every 1.0 (Blender's two alphas), then the axes. */
    [self strokeGridStep:0.25 alpha:64.0 / 255.0 * 0.45 context:ctx];
    [self strokeGridStep:1.0 alpha:92.0 / 255.0 * 0.6 context:ctx];
    const CGPoint origin = [self toView:CGPointZero];
    CGContextSetLineWidth(ctx, 1.0);
    CGContextSetStrokeColorWithColor(ctx, [[SKTheme axisColor:0] colorWithAlphaComponent:0.5].CGColor);
    CGContextMoveToPoint(ctx, b.origin.x, origin.y);
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(b), origin.y);
    CGContextStrokePath(ctx);
    CGContextSetStrokeColorWithColor(ctx, [[SKTheme axisColor:1] colorWithAlphaComponent:0.5].CGColor);
    CGContextMoveToPoint(ctx, origin.x, b.origin.y);
    CGContextAddLineToPoint(ctx, origin.x, CGRectGetMaxY(b));
    CGContextStrokePath(ctx);
  }

  /* Histogram behind. */
  if (_histogram_count > 1) {
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 0.14);
    const CGPoint base = [self toView:CGPointMake(0, 0)];
    CGContextMoveToPoint(ctx, base.x, base.y);
    for (NSInteger i = 0; i < _histogram_count; i++) {
      const CGPoint q = [self toView:CGPointMake((CGFloat)i / (_histogram_count - 1),
                                                 SKClamp(_histogram[i], 0.0, 1.0))];
      CGContextAddLineToPoint(ctx, q.x, q.y);
    }
    CGContextAddLineToPoint(ctx, [self toView:CGPointMake(1, 0)].x, base.y);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
  }

  /* Clipping rectangle outline. */
  if (model.clipping) {
    const CGPoint c0 = [self toView:model.clipRect.origin];
    const CGPoint c1 = [self toView:CGPointMake(CGRectGetMaxX(model.clipRect),
                                                CGRectGetMaxY(model.clipRect))];
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.22);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextStrokeRect(ctx, CGRectMake(c0.x, c1.y, c1.x - c0.x, c0.y - c1.y));
  }

  /* Sample line. */
  if (!isnan(_sampleX)) {
    const CGFloat x = [self toView:CGPointMake(_sampleX, 0)].x;
    CGContextSetRGBStrokeColor(ctx, 240.0 / 255.0, 240.0 / 255.0, 240.0 / 255.0, 0.9);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextMoveToPoint(ctx, x, b.origin.y);
    CGContextAddLineToPoint(ctx, x, CGRectGetMaxY(b));
    CGContextStrokePath(ctx);
  }

  NSInteger poly_count = 0;
  const CGPoint *poly = [model polyPoints:&poly_count];
  UIColor *line = [self lineColor];
  if (poly_count >= 2) {
    CGMutablePathRef path = CGPathCreateMutable();
    if (model.kind == SKCurveKindMapping) {
      /* Extend to the canvas edges as the curve is evaluated. */
      const CGFloat left = [self toCurve:CGPointMake(b.origin.x - 2.0, 0)].x;
      const CGFloat right = [self toCurve:CGPointMake(CGRectGetMaxX(b) + 2.0, 0)].x;
      const CGPoint start = [self toView:CGPointMake(left, [model evaluate:left])];
      CGPathMoveToPoint(path, NULL, start.x, start.y);
      for (NSInteger i = 0; i < poly_count; i++) {
        const CGPoint q = [self toView:poly[i]];
        CGPathAddLineToPoint(path, NULL, q.x, q.y);
      }
      const CGPoint end = [self toView:CGPointMake(right, [model evaluate:right])];
      CGPathAddLineToPoint(path, NULL, end.x, end.y);

      /* Fill under the curve. */
      CGMutablePathRef fill = CGPathCreateMutableCopy(path);
      CGPathAddLineToPoint(fill, NULL, end.x, CGRectGetMaxY(b) + 2.0);
      CGPathAddLineToPoint(fill, NULL, start.x, CGRectGetMaxY(b) + 2.0);
      CGPathCloseSubpath(fill);
      CGContextAddPath(ctx, fill);
      CGContextSetFillColorWithColor(ctx, [line colorWithAlphaComponent:0.1].CGColor);
      CGContextFillPath(ctx);
      CGPathRelease(fill);
    }
    else {
      const CGPoint q0 = [self toView:poly[0]];
      CGPathMoveToPoint(path, NULL, q0.x, q0.y);
      for (NSInteger i = 1; i < poly_count; i++) {
        const CGPoint q = [self toView:poly[i]];
        CGPathAddLineToPoint(path, NULL, q.x, q.y);
      }
      /* The profile's fill closes through the clipping rectangle's lower left corner. */
      CGMutablePathRef fill = CGPathCreateMutableCopy(path);
      const CGPoint corner = [self toView:model.clipRect.origin];
      CGPathAddLineToPoint(fill, NULL, corner.x, corner.y);
      CGPathCloseSubpath(fill);
      CGContextAddPath(ctx, fill);
      CGContextSetFillColorWithColor(ctx, [line colorWithAlphaComponent:0.14].CGColor);
      CGContextFillPath(ctx);
      CGPathRelease(fill);
    }
    CGContextAddPath(ctx, path);
    CGContextSetStrokeColorWithColor(ctx, line.CGColor);
    CGContextSetLineWidth(ctx, MAX(1.5, 1.5 * u));
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextStrokePath(ctx);
    CGPathRelease(path);
  }

  /* Profile: sampled segment positions along the path. */
  if (model.kind == SKCurveKindProfile && model.segments > 0 && poly_count >= 2) {
    CGFloat total = 0.0;
    for (NSInteger i = 1; i < poly_count; i++) {
      total += pt_len(pt_sub(poly[i], poly[i - 1]));
    }
    CGContextSetFillColorWithColor(ctx, [SKTheme.highlight colorWithAlphaComponent:0.9].CGColor);
    const CGFloat r = 2.5 * u;
    NSInteger seg = 0;
    CGFloat walked = 0.0;
    for (NSInteger k = 0; k <= model.segments; k++) {
      const CGFloat target = total * k / model.segments;
      while (seg < poly_count - 2 &&
             walked + pt_len(pt_sub(poly[seg + 1], poly[seg])) < target) {
        walked += pt_len(pt_sub(poly[seg + 1], poly[seg]));
        seg++;
      }
      const CGFloat sl = pt_len(pt_sub(poly[seg + 1], poly[seg]));
      const CGFloat f = sl > 0.0 ? SKClamp((target - walked) / sl, 0.0, 1.0) : 0.0;
      const CGPoint q = [self toView:pt_add(poly[seg], pt_mul(pt_sub(poly[seg + 1], poly[seg]), f))];
      CGContextFillEllipseInRect(ctx, CGRectMake(q.x - r, q.y - r, r * 2.0, r * 2.0));
    }
  }
  CGContextRestoreGState(ctx); /* Points may sit on the rounded edge: draw them unclipped. */

  /* Profile handles of selected points. */
  if (model.kind == SKCurveKindProfile) {
    for (NSInteger i = 0; i < (NSInteger)model.points.count; i++) {
      SKCurvePoint *pt = model.points[i];
      if (!pt.selected) {
        continue;
      }
      CGPoint h1, h2;
      [model handlesForPointAtIndex:i handle1:&h1 handle2:&h2];
      const CGPoint c = [self toView:pt.location];
      const BOOL editable = [self handleIsEditable:pt];
      const CGFloat alpha = editable ? 0.95 : 0.45;
      CGContextSetRGBStrokeColor(ctx, 1, 1, 1, alpha);
      CGContextSetLineWidth(ctx, 1.0);
      const CGPoint vh[2] = {[self toView:h1], [self toView:h2]};
      for (int k = 0; k < 2; k++) {
        if ((i == 0 && k == 0) || (i == (NSInteger)model.points.count - 1 && k == 1)) {
          continue;
        }
        CGContextMoveToPoint(ctx, c.x, c.y);
        CGContextAddLineToPoint(ctx, vh[k].x, vh[k].y);
        CGContextStrokePath(ctx);
        const CGFloat r = 3.5 * u;
        CGContextSetRGBFillColor(ctx, 1, 1, 1, alpha);
        CGContextFillRect(ctx, CGRectMake(vh[k].x - r, vh[k].y - r, r * 2.0, r * 2.0));
      }
    }
  }

  /* Points: unselected, selected, then the active one. */
  const NSInteger count = (NSInteger)model.points.count;
  for (int pass = 0; pass < 3; pass++) {
    for (NSInteger i = 0; i < count; i++) {
      SKCurvePoint *pt = model.points[i];
      const BOOL active = (i == model.activeIndex);
      if ((pass == 0 && pt.selected) || (pass == 1 && (!pt.selected || active)) ||
          (pass == 2 && !active))
      {
        continue;
      }
      const CGPoint c = [self toView:pt.location];
      const CGFloat r = (active ? (_drag_picked_up ? 7.0 : 5.5) : (pt.selected ? 5.0 : 4.5)) * u;
      const CGRect dot = CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0);
      CGContextSaveGState(ctx);
      CGContextSetShadowWithColor(
          ctx, CGSizeMake(0, 0.5), 1.5, [UIColor colorWithWhite:0 alpha:0.6].CGColor);
      if (pt.selected) {
        CGContextSetFillColorWithColor(ctx, SKTheme.accent.CGColor);
      }
      else {
        CGContextSetRGBFillColor(ctx, 0.9, 0.9, 0.9, 1.0);
      }
      CGContextFillEllipseInRect(ctx, dot);
      CGContextRestoreGState(ctx);
      CGContextSetRGBStrokeColor(ctx, pt.selected ? 1.0 : 0.1, pt.selected ? 1.0 : 0.1,
                                 pt.selected ? 1.0 : 0.1, 1.0);
      CGContextSetLineWidth(ctx, MAX(1.0, (active ? 2.0 : 1.0) * u));
      CGContextStrokeEllipseInRect(ctx, CGRectInset(dot, 0.5, 0.5));
    }
  }

  /* Frame. */
  UIColor *tint = self.stateTint;
  [(tint ?: (SKTheme.increaseContrast ? [UIColor colorWithWhite:1 alpha:0.6] : SKTheme.separator))
      setStroke];
  UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.5, 0.5)
                                                   cornerRadius:radius];
  frame.lineWidth = tint ? 2.0 : 1.0;
  [frame stroke];

  /* While dragging: the active point's coordinates, above the finger. */
  if (_drag_picked_up && model.activeIndex >= 0 && _drag == SKCurveDragPoints) {
    SKCurvePoint *pt = model.points[model.activeIndex];
    UIFont *font = [UIFont
        monospacedDigitSystemFontOfSize:[SKTheme smallFontForTraits:self.traitCollection].pointSize
                                 weight:UIFontWeightMedium];
    NSString *text = [NSString stringWithFormat:@"%.3f, %.3f", pt.location.x, pt.location.y];
    NSDictionary *attrs = @{
      NSFontAttributeName : font,
      NSForegroundColorAttributeName : UIColor.whiteColor
    };
    const CGSize s = [text sizeWithAttributes:attrs];
    const CGPoint c = [self toView:pt.location];
    CGRect bubble = CGRectMake(
        c.x - s.width * 0.5 - 6.0 * u, c.y - 30.0 * u - s.height, s.width + 12.0 * u, s.height + 6.0 * u);
    bubble.origin.x = SKClamp(bubble.origin.x, b.origin.x + 2.0, CGRectGetMaxX(b) - bubble.size.width - 2.0);
    if (bubble.origin.y < b.origin.y + 2.0) {
      bubble.origin.y = c.y + 18.0 * u;
    }
    [[UIColor colorWithWhite:0.0 alpha:0.72] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:bubble cornerRadius:bubble.size.height * 0.5] fill];
    [text drawAtPoint:CGPointMake(bubble.origin.x + 6.0 * u, bubble.origin.y + 3.0 * u)
        withAttributes:attrs];
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* View changes (pinch, pans, zoom buttons). */

- (void)setViewRect:(CGRect)v
{
  SKCurveModel *model = _model;
  const CGRect clip = model.clipRect;
  const CGFloat min_w = clip.size.width / 16.0, min_h = clip.size.height / 16.0;
  const CGFloat max_w = model.clipping ? clip.size.width : clip.size.width * 4.0;
  const CGFloat max_h = model.clipping ? clip.size.height : clip.size.height * 4.0;
  const CGFloat cx = CGRectGetMidX(v), cy = CGRectGetMidY(v);
  v.size.width = SKClamp(v.size.width, min_w, max_w);
  v.size.height = SKClamp(v.size.height, min_h, max_h);
  v.origin.x = cx - v.size.width * 0.5;
  v.origin.y = cy - v.size.height * 0.5;
  if (model.clipping) {
    v.origin.x = SKClamp(v.origin.x, clip.origin.x, CGRectGetMaxX(clip) - v.size.width);
    v.origin.y = SKClamp(v.origin.y, clip.origin.y, CGRectGetMaxY(clip) - v.size.height);
  }
  if (CGRectEqualToRect(v, model.viewRect)) {
    return;
  }
  model.viewRect = v;
  [self setNeedsDisplay];
  if (_viewDidChange) {
    _viewDidChange(self);
  }
}

- (void)zoomBy:(CGFloat)factor
{
  if (factor <= 0.0) {
    return;
  }
  CGRect v = _model.viewRect;
  const CGFloat cx = CGRectGetMidX(v), cy = CGRectGetMidY(v);
  v.size.width /= factor;
  v.size.height /= factor;
  v.origin.x = cx - v.size.width * 0.5;
  v.origin.y = cy - v.size.height * 0.5;
  [self setViewRect:v];
}

- (void)panBy:(CGPoint)view_delta
{
  const CGPoint d = [self curveDelta:view_delta];
  CGRect v = _model.viewRect;
  v.origin.x -= d.x;
  v.origin.y -= d.y;
  [self setViewRect:v];
}

- (void)handlePinch:(UIPinchGestureRecognizer *)pinch
{
  const CGPoint at = [pinch locationInView:self];
  if (pinch.state == UIGestureRecognizerStateBegan) {
    _gesture_view_start = _model.viewRect;
    _pinch_anchor = [self toCurve:at];
    return;
  }
  if (pinch.state != UIGestureRecognizerStateChanged) {
    return;
  }
  const CGRect c = [self canvasRect];
  const CGFloat scale = MAX(0.05, pinch.scale);
  CGRect v = _gesture_view_start;
  v.size.width /= scale;
  v.size.height /= scale;
  const CGRect clip = _model.clipRect;
  v.size.width = SKClamp(v.size.width,
                         clip.size.width / 16.0,
                         _model.clipping ? clip.size.width : clip.size.width * 4.0);
  v.size.height = SKClamp(v.size.height,
                          clip.size.height / 16.0,
                          _model.clipping ? clip.size.height : clip.size.height * 4.0);
  /* Keep the curve point under the fingers in place. */
  v.origin.x = _pinch_anchor.x - (at.x - c.origin.x) / c.size.width * v.size.width;
  v.origin.y = _pinch_anchor.y - (CGRectGetMaxY(c) - at.y) / c.size.height * v.size.height;
  [self setViewRect:v];
}

- (void)handlePan2:(UIPanGestureRecognizer *)pan
{
  if (pan.state == UIGestureRecognizerStateChanged) {
    [self panBy:[pan translationInView:self]];
    [pan setTranslation:CGPointZero inView:self];
  }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return (gesture == _pinch && other == _pan2) || (gesture == _pan2 && other == _pinch);
}

/* Tracking: Blender's `do_but_CURVE` / `do_but_CURVEPROFILE`, touch-adapted. */

- (void)singleEdit:(void (^)(void))change
{
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  change();
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  _drag_start = _drag_last = p;
  _drag_delta = CGPointZero;
  _drag_moved = NO;
  _drag_picked_up = NO;
  _drag_inserted = NO;
  _snap_key = NSIntegerMin;
  _drag_orig = _model.points;
  _drag_orig_active = _model.activeIndex;

  int which = 0;
  const NSInteger handle_point = [self handleAt:p which:&which];
  if (handle_point >= 0) {
    _drag = SKCurveDragHandle;
    _drag_handle_point = handle_point;
    _drag_handle = which;
    [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
    return YES;
  }

  NSInteger index = [self pointIndexAt:p];
  if (index < 0 && (mods & SKModifierCtrl)) {
    /* Ctrl+click inserts a point there and drags it. */
    [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
    index = [_model insertPointAt:[self toCurve:p]];
    _drag_inserted = YES;
    _drag_orig = _model.points;
    _drag_orig_active = _model.activeIndex;
    [self sk_playHaptic:SKHapticEventSelection];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    _drag = SKCurveDragPoints;
    return YES;
  }
  if (index < 0) {
    _drag = SKCurveDragEmpty;
    return YES;
  }
  /* Select: Shift toggles, otherwise only this one. */
  const NSInteger before = _model.activeIndex;
  if (mods & SKModifierShift) {
    [_model setSelected:!_model.points[index].selected forPointAtIndex:index];
  }
  else if (!_model.points[index].selected || _model.activeIndex != index) {
    [_model selectOnly:index];
  }
  if (_model.activeIndex != before) {
    [self sk_playHaptic:SKHapticEventSelection];
  }
  _drag_orig = _model.points;
  _drag_orig_active = _model.activeIndex;
  _drag = SKCurveDragPoints;
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  return YES;
}

- (void)applyPointDrag:(SKModifierFlags)mods
{
  BOOL snap = (mods & SKModifierCtrl) != 0;
  if (hypot(_drag_last.x - _drag_start.x, _drag_last.y - _drag_start.y) < 3.0) {
    snap = NO; /* As Blender: no snapping in the first few points of motion. */
  }
  NSMutableArray<SKCurvePoint *> *m = [NSMutableArray arrayWithCapacity:_drag_orig.count];
  SKCurvePoint *active = nil;
  NSInteger key = 0;
  for (NSInteger i = 0; i < (NSInteger)_drag_orig.count; i++) {
    SKCurvePoint *p = _drag_orig[i];
    if (!p.selected) {
      [m addObject:p];
      continue;
    }
    CGPoint loc = pt_add(p.location, _drag_delta);
    if (snap) {
      loc.x = 0.125 * round(8.0 * loc.x);
      loc.y = 0.125 * round(8.0 * loc.y);
      key = key * 131 + (NSInteger)lround(loc.x * 8.0) * 17 + (NSInteger)lround(loc.y * 8.0);
    }
    loc = [_model clip:loc];
    SKCurvePoint *q = [p withLocation:loc];
    if (i == _drag_orig_active) {
      active = q;
    }
    [m addObject:q];
  }
  if (snap) {
    if (key != _snap_key) {
      _snap_key = key;
      [self sk_playHaptic:SKHapticEventAlignment];
    }
  }
  else {
    _snap_key = NSIntegerMin;
  }
  [_model setPoints:m active:active];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  if (!_drag_moved && hypot(p.x - _drag_start.x, p.y - _drag_start.y) > 4.0) {
    _drag_moved = YES;
    _drag_last = p; /* Start from here so the slop does not jump the point. */
    if (_drag == SKCurveDragPoints || _drag == SKCurveDragHandle) {
      _drag_picked_up = YES;
      [self sk_playHaptic:SKHapticEventPickUp];
    }
    return YES;
  }
  if (!_drag_moved) {
    return YES;
  }
  const CGPoint d = CGPointMake(p.x - _drag_last.x, p.y - _drag_last.y);
  _drag_last = p;
  switch (_drag) {
    case SKCurveDragPoints: {
      const CGFloat factor = (mods & SKModifierShift) ? 0.05 : 1.0;
      const CGPoint cd = [self curveDelta:d];
      _drag_delta.x += cd.x * factor;
      _drag_delta.y += cd.y * factor;
      [self applyPointDrag:mods];
      break;
    }
    case SKCurveDragHandle: {
      CGPoint h1, h2;
      [_model handlesForPointAtIndex:_drag_handle_point handle1:&h1 handle2:&h2];
      const CGFloat factor = (mods & SKModifierShift) ? 0.05 : 1.0;
      const CGPoint cd = pt_mul([self curveDelta:d], factor);
      [_model moveHandle:_drag_handle
          ofPointAtIndex:_drag_handle_point
                      to:pt_add(_drag_handle == 1 ? h1 : h2, cd)];
      [self sendActionsForControlEvents:UIControlEventValueChanged];
      break;
    }
    case SKCurveDragEmpty:
      [self panBy:d];
      break;
    case SKCurveDragNone:
      break;
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  const CGPoint p = touch ? [touch locationInView:self] : _drag_last;
  switch (_drag) {
    case SKCurveDragPoints:
    case SKCurveDragHandle:
      if (_drag_picked_up) {
        if (_drag == SKCurveDragPoints) {
          [_model removeDoubles];
        }
        [self sk_playHaptic:SKHapticEventDrop];
        [self sendActionsForControlEvents:UIControlEventValueChanged];
      }
      [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
      break;
    case SKCurveDragEmpty:
      if (!_drag_moved) {
        /* Tap on empty space: add a point there. */
        __block NSInteger added = -1;
        [self singleEdit:^{
          added = [self.model insertPointAt:[self toCurve:p]];
        }];
        if (added >= 0) {
          [self sk_playHaptic:SKHapticEventSelection];
        }
      }
      break;
    case SKCurveDragNone:
      break;
  }
  _drag = SKCurveDragNone;
  _drag_picked_up = NO;
  [self setNeedsDisplay];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  if (_drag == SKCurveDragPoints || _drag == SKCurveDragHandle) {
    if (_drag_picked_up || _drag_inserted) {
      [_model setPoints:_drag_orig
                 active:(_drag_orig_active >= 0 && _drag_orig_active < (NSInteger)_drag_orig.count) ?
                            _drag_orig[_drag_orig_active] :
                            nil];
      [self sendActionsForControlEvents:UIControlEventValueChanged];
      [self sendActionsForControlEvents:SKControlEventEditingCancelled];
    }
    else {
      /* A hold for the menu, or a second finger for pinch: nothing moved. */
      [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
    }
  }
  _drag = SKCurveDragNone;
  _drag_picked_up = NO;
  [self setNeedsDisplay];
  [SKModifiers.shared consumeLatched];
}

/* Menu. */

- (CGPoint)menuLocation
{
  return _menu_location;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  _menu_location = location;
  return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

- (NSArray<UIMenuElement *> *)curveMenuElementsAtPoint:(CGPoint)point
{
  __weak SKCurveView *weak = self;
  SKCurveModel *model = _model;
  const BOOL profile = (model.kind == SKCurveKindProfile);
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  const NSInteger index = [self pointIndexAt:point];

  if (index >= 0) {
    /* Point menu: act on the selection, selecting the held point first if needed. */
    void (^ensure)(SKCurveView *) = ^(SKCurveView *v) {
      if (index < (NSInteger)v.model.points.count && !v.model.points[index].selected) {
        [v.model selectOnly:index];
      }
    };
    UIAction *del = [UIAction actionWithTitle:@"Delete Points"
                                        image:[SKIcons symbol:@"trash" size:17.0]
                                   identifier:nil
                                      handler:^(UIAction *action) {
                                        SKCurveView *v = weak;
                                        [v singleEdit:^{
                                          ensure(v);
                                          [v.model removeSelectedPoints];
                                        }];
                                      }];
    del.attributes = UIMenuElementAttributesDestructive |
                     ([model canRemovePointAtIndex:index] ? 0 : UIMenuElementAttributesDisabled);
    NSMutableArray *types = [NSMutableArray array];
    const SKCurveHandleType current = model.points[index].handleType;
    NSArray *names = profile ? @[ @"Auto", @"Vector", @"Free", @"Aligned" ] :
                               @[ @"Auto Handle", @"Auto Clamped Handle", @"Vector Handle" ];
    const SKCurveHandleType values_profile[4] = {
        SKCurveHandleAuto, SKCurveHandleVector, SKCurveHandleFree, SKCurveHandleAligned};
    const SKCurveHandleType values_mapping[3] = {
        SKCurveHandleAuto, SKCurveHandleAutoClamped, SKCurveHandleVector};
    for (NSUInteger k = 0; k < names.count; k++) {
      const SKCurveHandleType t = profile ? values_profile[k] : values_mapping[k];
      UIAction *a = [UIAction actionWithTitle:names[k]
                                        image:nil
                                   identifier:nil
                                      handler:^(UIAction *action) {
                                        SKCurveView *v = weak;
                                        [v singleEdit:^{
                                          ensure(v);
                                          [v.model setHandleTypeOfSelection:t];
                                        }];
                                        [v sk_playHaptic:SKHapticEventSelection];
                                      }];
      a.state = (t == current) ? UIMenuElementStateOn : UIMenuElementStateOff;
      [types addObject:a];
    }
    [items addObject:[UIMenu menuWithTitle:@"Handle Type"
                                     image:nil
                                identifier:nil
                                   options:0
                                  children:types]];
    [items addObject:[UIMenu menuWithTitle:@""
                                     image:nil
                                identifier:nil
                                   options:UIMenuOptionsDisplayInline
                                  children:@[ del ]]];
    return items;
  }

  /* Canvas menu: Blender's curve tools / profile tools. */
  [items addObject:[UIAction actionWithTitle:@"Reset View"
                                       image:[SKIcons symbol:@"arrow.up.left.and.down.right.magnifyingglass"
                                                        size:17.0]
                                  identifier:nil
                                     handler:^(UIAction *action) {
                                       SKCurveView *v = weak;
                                       [v setViewRect:v.model.clipRect];
                                     }]];
  if (!profile) {
    UIAction *horizontal = [UIAction actionWithTitle:@"Extend Horizontal"
                                               image:nil
                                          identifier:nil
                                             handler:^(UIAction *action) {
                                               SKCurveView *v = weak;
                                               [v singleEdit:^{
                                                 v.model.extend = SKCurveExtendHorizontal;
                                               }];
                                             }];
    UIAction *extrapolated = [UIAction actionWithTitle:@"Extend Extrapolated"
                                                 image:nil
                                            identifier:nil
                                               handler:^(UIAction *action) {
                                                 SKCurveView *v = weak;
                                                 [v singleEdit:^{
                                                   v.model.extend = SKCurveExtendExtrapolated;
                                                 }];
                                               }];
    horizontal.state = (model.extend == SKCurveExtendHorizontal) ? UIMenuElementStateOn :
                                                                   UIMenuElementStateOff;
    extrapolated.state = (model.extend == SKCurveExtendExtrapolated) ? UIMenuElementStateOn :
                                                                       UIMenuElementStateOff;
    [items addObject:[UIMenu menuWithTitle:@""
                                     image:nil
                                identifier:nil
                                   options:UIMenuOptionsDisplayInline
                                  children:@[ horizontal, extrapolated ]]];
  }
  else {
    NSArray *preset_names = @[ @"Line", @"Support Loops", @"Cornice Molding", @"Crown Molding",
                               @"Steps" ];
    NSMutableArray *presets = [NSMutableArray array];
    for (NSUInteger k = 0; k < preset_names.count; k++) {
      UIAction *a = [UIAction actionWithTitle:preset_names[k]
                                        image:nil
                                   identifier:nil
                                      handler:^(UIAction *action) {
                                        SKCurveView *v = weak;
                                        [v singleEdit:^{
                                          [v.model applyPreset:(SKCurveProfilePreset)k];
                                        }];
                                        [v sk_playHaptic:SKHapticEventSelection];
                                      }];
      a.state = ((NSUInteger)model.preset == k) ? UIMenuElementStateOn : UIMenuElementStateOff;
      [presets addObject:a];
    }
    [items addObject:[UIMenu menuWithTitle:@"Preset"
                                     image:nil
                                identifier:nil
                                   options:0
                                  children:presets]];
    [items addObject:[UIAction actionWithTitle:@"Reverse Path"
                                         image:[SKIcons symbol:@"arrow.left.arrow.right" size:17.0]
                                    identifier:nil
                                       handler:^(UIAction *action) {
                                         SKCurveView *v = weak;
                                         [v singleEdit:^{
                                           [v.model reversePath];
                                         }];
                                       }]];
  }
  [items addObject:[UIMenu menuWithTitle:@""
                                   image:nil
                              identifier:nil
                                 options:UIMenuOptionsDisplayInline
                                children:@[ [UIAction
                                             actionWithTitle:profile ? @"Reset Profile" :
                                                                       @"Reset Curve"
                                                       image:[SKIcons symbol:@"arrow.counterclockwise"
                                                                        size:17.0]
                                                  identifier:nil
                                                     handler:^(UIAction *action) {
                                                       SKCurveView *v = weak;
                                                       [v singleEdit:^{
                                                         [v.model resetCurve];
                                                       }];
                                                     }] ]]];
  return items;
}

/* VoiceOver: a summary element, then one adjustable element per point. */

- (NSArray *)accessibilityElements
{
  if (_ax_elements) {
    return _ax_elements;
  }
  __weak SKCurveView *weak = self;
  NSMutableArray *elements = [NSMutableArray array];

  SKDrawnAXElement *summary = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
  summary.accessibilityLabel = self.accessibilityLabel.length ?
                                   self.accessibilityLabel :
                                   (_model.kind == SKCurveKindProfile ? @"Profile" : @"Curve");
  summary.accessibilityHint = self.tooltip;
  summary.frameProvider = ^CGRect {
    return weak.bounds;
  };
  summary.valueProvider = ^NSString * {
    return [NSString stringWithFormat:@"%lu points", (unsigned long)weak.model.points.count];
  };
  summary.accessibilityCustomActions = @[
    [[UIAccessibilityCustomAction alloc]
         initWithName:@"Add point"
        actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
          SKCurveView *v = weak;
          /* In the middle of the widest gap, on the curve. */
          NSArray<SKCurvePoint *> *pts = v.model.points;
          NSInteger gap = 0;
          CGFloat widest = -1.0;
          for (NSInteger i = 0; i + 1 < (NSInteger)pts.count; i++) {
            const CGFloat w = pt_len(pt_sub(pts[i + 1].location, pts[i].location));
            if (w > widest) {
              widest = w;
              gap = i;
            }
          }
          if (pts.count < 2) {
            return NO;
          }
          CGPoint mid = pt_mul(pt_add(pts[gap].location, pts[gap + 1].location), 0.5);
          if (v.model.kind == SKCurveKindMapping) {
            mid.y = [v.model evaluate:mid.x];
          }
          [v singleEdit:^{
            [v.model insertPointAt:mid];
          }];
          return YES;
        }],
    [[UIAccessibilityCustomAction alloc]
         initWithName:@"Reset view"
        actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
          SKCurveView *v = weak;
          [v setViewRect:v.model.clipRect];
          return YES;
        }],
  ];
  [elements addObject:summary];

  const NSInteger count = (NSInteger)_model.points.count;
  for (NSInteger i = 0; i < count; i++) {
    SKDrawnAXElement *e = [[SKDrawnAXElement alloc] initWithAccessibilityContainer:self];
    e.accessibilityLabel = [NSString stringWithFormat:@"Point %ld of %ld",
                                                      (long)(i + 1),
                                                      (long)count];
    e.accessibilityHint = @"Swipe up or down to change Y.";
    e.frameProvider = ^CGRect {
      SKCurveView *v = weak;
      if (v == nil || i >= (NSInteger)v.model.points.count) {
        return CGRectZero;
      }
      const CGPoint c = [v toView:v.model.points[i].location];
      const CGFloat r = [v pickRadius];
      return CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0);
    };
    e.valueProvider = ^NSString * {
      SKCurveView *v = weak;
      if (v == nil || i >= (NSInteger)v.model.points.count) {
        return nil;
      }
      SKCurvePoint *p = v.model.points[i];
      return [NSString stringWithFormat:@"%@X %.2f, Y %.2f",
                                        p.selected ? @"Selected, " : @"",
                                        p.location.x,
                                        p.location.y];
    };
    void (^move)(CGPoint) = ^(CGPoint d) {
      SKCurveView *v = weak;
      if (v == nil || i >= (NSInteger)v.model.points.count) {
        return;
      }
      [v singleEdit:^{
        [v.model movePointAtIndex:i to:pt_add(v.model.points[i].location, d)];
      }];
    };
    e.onIncrement = ^{
      move(CGPointMake(0, 0.01));
    };
    e.onDecrement = ^{
      move(CGPointMake(0, -0.01));
    };
    e.onActivate = ^BOOL {
      SKCurveView *v = weak;
      [v.model selectOnly:i];
      [v sendActionsForControlEvents:UIControlEventValueChanged];
      return YES;
    };
    e.accessibilityCustomActions = @[
      [[UIAccessibilityCustomAction alloc] initWithName:@"Move left"
                                          actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                                            move(CGPointMake(-0.01, 0));
                                            return YES;
                                          }],
      [[UIAccessibilityCustomAction alloc] initWithName:@"Move right"
                                          actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                                            move(CGPointMake(0.01, 0));
                                            return YES;
                                          }],
      [[UIAccessibilityCustomAction alloc]
           initWithName:@"Delete point"
          actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
            SKCurveView *v = weak;
            __block BOOL ok = NO;
            [v singleEdit:^{
              ok = [v.model removePointAtIndex:i];
            }];
            return ok;
          }],
    ];
    [elements addObject:e];
  }
  _ax_elements = elements;
  return _ax_elements;
}

@end

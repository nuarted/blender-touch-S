/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Shapes follow `gpu_shader_node_socket`: the square and diamond have the circle's area, the
 * line is a tall bar, the grid four cells, the list three bars; the "dot" variants put a dot in
 * the outline color in the middle. The glyph is half the view's height, as `widget_nodesocket`.
 */

#import "SKNodeSocket.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

@implementation SKNodeSocket

+ (UIColor *)colorForSocketType:(SKSocketType)type
{
  /* `std_node_socket_colors` in drawnode.cc. */
  static const CGFloat colors[][3] = {
      [SKSocketTypeFloat] = {0.63, 0.63, 0.63},
      [SKSocketTypeInt] = {0.35, 0.55, 0.36},
      [SKSocketTypeBool] = {0.80, 0.65, 0.84},
      [SKSocketTypeVector] = {0.39, 0.39, 0.78},
      [SKSocketTypeRotation] = {0.65, 0.39, 0.78},
      [SKSocketTypeMatrix] = {0.72, 0.20, 0.52},
      [SKSocketTypeColor] = {0.78, 0.78, 0.16},
      [SKSocketTypeString] = {0.44, 0.70, 1.00},
      [SKSocketTypeShader] = {0.39, 0.78, 0.39},
      [SKSocketTypeGeometry] = {0.00, 0.84, 0.64},
      [SKSocketTypeObject] = {0.93, 0.62, 0.36},
      [SKSocketTypeCollection] = {0.96, 0.96, 0.96},
      [SKSocketTypeImage] = {0.39, 0.22, 0.39},
      [SKSocketTypeTexture] = {0.62, 0.31, 0.64},
      [SKSocketTypeMaterial] = {0.92, 0.46, 0.51},
      [SKSocketTypeMenu] = {0.40, 0.40, 0.40},
      [SKSocketTypeBundle] = {0.30, 0.50, 0.50},
      [SKSocketTypeClosure] = {0.49, 0.49, 0.23},
  };
  const NSInteger n = (NSInteger)(sizeof(colors) / sizeof(colors[0]));
  const NSInteger i = (type >= 0 && type < n) ? type : 0;
  return [UIColor colorWithRed:colors[i][0] green:colors[i][1] blue:colors[i][2] alpha:1.0];
}

+ (instancetype)socketWithType:(SKSocketType)type shape:(SKSocketShape)shape
{
  SKNodeSocket *socket = [[self alloc] initWithFrame:CGRectZero];
  socket.socketColor = [self colorForSocketType:type];
  socket.shape = shape;
  return socket;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _socketColor = [SKNodeSocket colorForSocketType:SKSocketTypeFloat];
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.userInteractionEnabled = NO;
  /* Decorative: the row's label says what the input is. */
  self.isAccessibilityElement = NO;
  self.accessibilityElementsHidden = YES;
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
  const CGFloat side = [SKTheme iconSizeForTraits:self.traitCollection] + 4.0;
  return CGSizeMake(side, side);
}

- (void)setShape:(SKSocketShape)shape
{
  _shape = shape;
  [self setNeedsDisplay];
}

- (void)setSocketColor:(UIColor *)socketColor
{
  _socketColor = [socketColor copy] ?: UIColor.grayColor;
  [self setNeedsDisplay];
}

- (void)setDashed:(BOOL)dashed
{
  _dashed = dashed;
  [self setNeedsDisplay];
}

/** The glyph's path for a diameter `d` around `c`. */
- (UIBezierPath *)pathForShape:(SKSocketShape)shape center:(CGPoint)c diameter:(CGFloat)d
{
  /* Equal area to the circle: half side = r × sqrt(π / 2) × √½. */
  const CGFloat r = d * 0.5;
  const CGFloat sq = r * sqrt(M_PI / 2.0) * M_SQRT1_2;
  switch (shape) {
    case SKSocketShapeCircle:
    case SKSocketShapeCircleDot:
      return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, d, d)];
    case SKSocketShapeSquare:
    case SKSocketShapeSquareDot:
      return [UIBezierPath bezierPathWithRect:CGRectMake(c.x - sq, c.y - sq, sq * 2, sq * 2)];
    case SKSocketShapeDiamond:
    case SKSocketShapeDiamondDot: {
      const CGFloat k = sq * M_SQRT2;
      UIBezierPath *p = [UIBezierPath bezierPath];
      [p moveToPoint:CGPointMake(c.x, c.y - k)];
      [p addLineToPoint:CGPointMake(c.x + k, c.y)];
      [p addLineToPoint:CGPointMake(c.x, c.y + k)];
      [p addLineToPoint:CGPointMake(c.x - k, c.y)];
      [p closePath];
      return p;
    }
    case SKSocketShapeLine: {
      const CGFloat w = sq * 0.75, h = sq * 1.4;
      return [UIBezierPath bezierPathWithRoundedRect:CGRectMake(c.x - w, c.y - h, w * 2, h * 2)
                                        cornerRadius:w * 0.3];
    }
    case SKSocketShapeVolumeGrid: {
      UIBezierPath *p = [UIBezierPath bezierPath];
      const CGFloat cell = sq * 0.9, gap = sq * 0.2;
      for (int i = 0; i < 4; i++) {
        const CGFloat x = (i % 2) ? c.x + gap * 0.5 : c.x - gap * 0.5 - cell;
        const CGFloat y = (i / 2) ? c.y + gap * 0.5 : c.y - gap * 0.5 - cell;
        [p appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(x, y, cell, cell)]];
      }
      return p;
    }
    case SKSocketShapeList: {
      UIBezierPath *p = [UIBezierPath bezierPath];
      const CGFloat w = sq * 1.1, bar = sq * 0.45, gap = sq * 0.22;
      for (int i = -1; i <= 1; i++) {
        const CGFloat y = c.y + i * (bar + gap) - bar * 0.5;
        [p appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(c.x - w, y, w * 2, bar)]];
      }
      return p;
    }
  }
  return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, d, d)];
}

- (void)drawRect:(CGRect)rect
{
  const CGRect b = self.bounds;
  const CGFloat d = MIN(b.size.width, b.size.height) * 0.62;
  const CGPoint c = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
  UIBezierPath *path = [self pathForShape:_shape center:c diameter:d];
  [_socketColor setFill];
  [path fill];
  /* Outline: the node editor's wire color (black by default). */
  [[UIColor colorWithWhite:0.0 alpha:0.9] setStroke];
  path.lineWidth = MAX(1.0, d * 0.1);
  if (_dashed) {
    const CGFloat dash[2] = {MAX(2.0, d * 0.32), MAX(1.2, d * 0.16)};
    [path setLineDash:dash count:2 phase:0];
  }
  [path stroke];
  if (_shape == SKSocketShapeCircleDot || _shape == SKSocketShapeSquareDot ||
      _shape == SKSocketShapeDiamondDot)
  {
    const CGFloat r = d * 0.16;
    [[UIColor colorWithWhite:0.0 alpha:0.9] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, r * 2, r * 2)] fill];
  }
}

@end

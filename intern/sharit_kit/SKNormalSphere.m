/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * The lit ball is a bitmap shaded per pixel (Lambert, as Blender's simple lighting shader, with a
 * little ambient so the dark side still reads on a dark card), rebuilt only when the direction
 * or the size changes.
 */

#import "SKNormalSphere.h"
#import "SKDrawnCommon.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

@implementation SKNormalSphere {
  CGImageRef _ball;
  size_t _ball_pixels;
  CGFloat _ball_vec[3];
  /* Drag. */
  CGFloat _orig[3];
  CGPoint _start;
  CGPoint _virtual;
  CGPoint _last;
  BOOL _picked_up;
  BOOL _active;
  NSInteger _snap_key;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _z = 1.0;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  [self setupAccessibility];
  return self;
}

- (void)dealloc
{
  CGImageRelease(_ball);
}

- (CGSize)intrinsicContentSize
{
  const CGFloat side = round(110.0 * SKDrawnUnit(self.traitCollection));
  return CGSizeMake(side, side);
}

- (void)setX:(CGFloat)x
{
  [self setX:x y:_y z:_z];
}

- (void)setY:(CGFloat)y
{
  [self setX:_x y:y z:_z];
}

- (void)setZ:(CGFloat)z
{
  [self setX:_x y:_y z:z];
}

- (void)setX:(CGFloat)x y:(CGFloat)y z:(CGFloat)z
{
  const CGFloat len = sqrt(x * x + y * y + z * z);
  if (len > 1e-8) {
    _x = x / len;
    _y = y / len;
    _z = z / len;
  }
  [self setNeedsDisplay];
}

/* Geometry. */

- (CGRect)ballRect
{
  const CGRect b = self.bounds;
  const CGFloat inset = round(6.0 * SKDrawnUnit(self.traitCollection));
  const CGFloat side = MAX(1.0, MIN(b.size.width, b.size.height) - inset * 2.0);
  return CGRectMake(CGRectGetMidX(b) - side * 0.5, CGRectGetMidY(b) - side * 0.5, side, side);
}

/* Drawing. */

- (void)rebuildBall:(size_t)n
{
  if (_ball && n == _ball_pixels && _ball_vec[0] == _x && _ball_vec[1] == _y &&
      _ball_vec[2] == _z)
  {
    return;
  }
  CGImageRelease(_ball);
  _ball_pixels = n;
  _ball_vec[0] = _x;
  _ball_vec[1] = _y;
  _ball_vec[2] = _z;
  const CGFloat lx = _x, ly = _y, lz = _z;
  _ball = SKCreateImage(n, n, ^(uint8_t *pixels, size_t bpr) {
    const CGFloat half = n * 0.5;
    for (size_t py = 0; py < n; py++) {
      uint8_t *row = pixels + py * bpr;
      for (size_t px = 0; px < n; px++) {
        const CGFloat dx = ((px + 0.5) - half) / half;
        const CGFloat dy = -((py + 0.5) - half) / half; /* y up */
        const CGFloat d2 = dx * dx + dy * dy;
        const CGFloat cover = SKClamp((1.0 - sqrt(d2)) * half + 0.5, 0.0, 1.0);
        uint8_t *p = row + px * 4;
        if (cover <= 0.0) {
          p[0] = p[1] = p[2] = p[3] = 0;
          continue;
        }
        const CGFloat nz = sqrt(MAX(0.0, 1.0 - d2));
        const CGFloat diffuse = MAX(0.0, dx * lx + dy * ly + nz * lz);
        const CGFloat shade = SKClamp(0.07 + 0.93 * diffuse, 0.0, 1.0);
        const uint8_t c = (uint8_t)lround(shade * cover * 255.0);
        p[0] = p[1] = p[2] = c;
        p[3] = (uint8_t)lround(cover * 255.0);
      }
    }
  });
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGFloat unit = SKDrawnUnit(self.traitCollection);
  const CGRect b = self.bounds;
  const CGRect ball = [self ballRect];
  const size_t n = (size_t)MIN(768.0, ceil(ball.size.width * self.traitCollection.displayScale));
  [self rebuildBall:n];

  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, [self sk_contentAlpha]);
  CGContextBeginTransparencyLayer(ctx, NULL);

  /* Backdrop: the field fill (Blender's `wcol->inner` round box). */
  UIColor *tint = self.stateTint;
  [(_active ? SKTheme.fieldFillActive : SKTheme.fieldFill) setFill];
  const CGFloat radius = SKTheme.fieldCornerRadius;
  [[UIBezierPath bezierPathWithRoundedRect:b cornerRadius:radius] fill];
  if (tint || SKTheme.increaseContrast) {
    [(tint ?: [UIColor colorWithWhite:1 alpha:0.6]) setStroke];
    UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.5, 0.5)
                                                     cornerRadius:radius];
    frame.lineWidth = tint ? 2.0 : 1.0;
    [frame stroke];
  }

  if (_ball) {
    CGContextSaveGState(ctx);
    /* CGContextDrawImage draws y-up; flip so the bitmap's top row is at the top. */
    CGContextTranslateCTM(ctx, 0, CGRectGetMaxY(ball) + ball.origin.y);
    CGContextScaleCTM(ctx, 1, -1);
    CGContextDrawImage(ctx, ball, _ball);
    CGContextRestoreGState(ctx);
  }
  /* Rim (Blender's AA circle). */
  CGContextSetStrokeColorWithColor(ctx, SKTheme.separator.CGColor);
  CGContextSetLineWidth(ctx, 1.0);
  CGContextStrokeEllipseInRect(ctx, CGRectInset(ball, 0.5, 0.5));

  /* Where the direction meets the surface: solid in front, hollow behind. */
  const CGFloat r = ball.size.width * 0.5;
  const CGPoint c = CGPointMake(CGRectGetMidX(ball) + _x * r, CGRectGetMidY(ball) - _y * r);
  const CGFloat dot = (_active ? 6.0 : 4.5) * unit;
  const CGRect dot_rect = CGRectMake(c.x - dot, c.y - dot, dot * 2.0, dot * 2.0);
  CGContextSetShadowWithColor(ctx, CGSizeMake(0, 0.5), 1.5, [UIColor colorWithWhite:0 alpha:0.7].CGColor);
  if (_z >= 0.0) {
    CGContextSetFillColorWithColor(ctx, SKTheme.accent.CGColor);
    CGContextFillEllipseInRect(ctx, dot_rect);
    CGContextSetShadowWithColor(ctx, CGSizeZero, 0, NULL);
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 1);
    CGContextSetLineWidth(ctx, MAX(1.5, 1.5 * unit));
    CGContextStrokeEllipseInRect(ctx, dot_rect);
  }
  else {
    CGContextSetStrokeColorWithColor(ctx, SKTheme.accent.CGColor);
    CGContextSetLineWidth(ctx, MAX(1.5, 2.0 * unit));
    CGContextStrokeEllipseInRect(ctx, CGRectInset(dot_rect, unit, unit));
  }
  CGContextEndTransparencyLayer(ctx);
  CGContextRestoreGState(ctx);
}

/* Tracking: Blender's `numedit_but_UNITVEC`. */

- (void)applyDrag:(SKModifierFlags)mods
{
  const CGFloat rad = [self ballRect].size.width;
  const CGFloat radsq = rad * rad;
  const CGFloat *fp = _orig;
  CGFloat mdx, mdy;
  if (fp[2] > 0.0) {
    mdx = rad * fp[0];
    mdy = rad * fp[1];
  }
  else if (fp[2] > -1.0) {
    const CGFloat mrad = rad / sqrt(fp[0] * fp[0] + fp[1] * fp[1]);
    mdx = 2.0 * mrad * fp[0] - (rad * fp[0]);
    mdy = 2.0 * mrad * fp[1] - (rad * fp[1]);
  }
  else {
    mdx = mdy = 0.0;
  }
  CGFloat dx = (_virtual.x - _start.x) + mdx;
  CGFloat dy = -(_virtual.y - _start.y) + mdy; /* y up */
  CGFloat v[3] = {_x, _y, _z};
  CGFloat mrad = dx * dx + dy * dy;
  if (mrad < radsq) {
    v[0] = dx;
    v[1] = dy;
    v[2] = sqrt(radsq - dx * dx - dy * dy);
  }
  else {
    mrad = rad / sqrt(mrad);
    dx *= (2.0 * mrad - 1.0);
    dy *= (2.0 * mrad - 1.0);
    mrad = dx * dx + dy * dy;
    if (mrad < radsq) {
      v[0] = dx;
      v[1] = dy;
      v[2] = -sqrt(radsq - dx * dx - dy * dy);
    }
  }
  CGFloat len = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  if (len < 1e-8) {
    return;
  }
  for (int i = 0; i < 3; i++) {
    v[i] /= len;
  }
  if (mods & SKModifierCtrl) {
    /* 45° steps with Ctrl, 15° with Ctrl+Shift, per axis in angle space. */
    const int steps = (mods & SKModifierShift) ? 12 : 4;
    const CGFloat step = M_PI / steps;
    NSInteger key = 0;
    for (int i = 0; i < 3; i++) {
      const CGFloat a = round(asin(SKClamp(v[i], -1.0, 1.0)) / step);
      v[i] = sin(a * step);
      key = key * 64 + (NSInteger)a + 32;
    }
    len = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    for (int i = 0; i < 3; i++) {
      v[i] /= len;
    }
    if (key != _snap_key) {
      _snap_key = key;
      [self sk_playHaptic:SKHapticEventAlignment];
    }
  }
  else {
    _snap_key = NSIntegerMin;
  }
  if (v[0] != _x || v[1] != _y || v[2] != _z) {
    [self setX:v[0] y:v[1] z:v[2]];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
  }
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  _orig[0] = _x;
  _orig[1] = _y;
  _orig[2] = _z;
  _start = _virtual = _last = [touch locationInView:self];
  _picked_up = NO;
  _active = YES;
  _snap_key = NSIntegerMin;
  [self setNeedsDisplay];
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const CGPoint p = [touch locationInView:self];
  const SKModifierFlags mods = [self sk_modifiersForEvent:event];
  /* Shift: fine rotation (the finger moves the virtual pointer at 0.1×). */
  const CGFloat factor = (mods & SKModifierShift) && !(mods & SKModifierCtrl) ? 0.1 : 1.0;
  _virtual.x += (p.x - _last.x) * factor;
  _virtual.y += (p.y - _last.y) * factor;
  _last = p;
  if (!_picked_up && hypot(p.x - _start.x, p.y - _start.y) > 4.0) {
    _picked_up = YES;
    [self sk_playHaptic:SKHapticEventPickUp];
  }
  if (_picked_up) {
    [self applyDrag:mods];
  }
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  _active = NO;
  [self setNeedsDisplay];
  if (_picked_up) {
    [self sk_playHaptic:SKHapticEventDrop];
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
  [SKModifiers.shared consumeLatched];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _active = NO;
  [self setX:_orig[0] y:_orig[1] z:_orig[2]];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  [SKModifiers.shared consumeLatched];
}

/* VoiceOver: value x, y, z; custom actions tilt by 15°. */

- (void)rotateAboutAxis:(int)axis degrees:(CGFloat)deg
{
  const CGFloat a = deg * M_PI / 180.0, c = cos(a), s = sin(a);
  CGFloat x = _x, y = _y, z = _z;
  if (axis == 0) { /* about X: tilt up/down */
    const CGFloat ny = y * c - z * s, nz = y * s + z * c;
    y = ny;
    z = nz;
  }
  else { /* about Y: tilt left/right */
    const CGFloat nx = x * c + z * s, nz = -x * s + z * c;
    x = nx;
    z = nz;
  }
  [self sendActionsForControlEvents:UIControlEventEditingDidBegin];
  [self setX:x y:y z:z];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}

- (void)setupAccessibility
{
  __weak SKNormalSphere *weak = self;
  UIAccessibilityCustomAction * (^tilt)(NSString *, int, CGFloat) =
      ^UIAccessibilityCustomAction *(NSString *name, int axis, CGFloat deg) {
        return [[UIAccessibilityCustomAction alloc]
             initWithName:name
            actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
              [weak rotateAboutAxis:axis degrees:deg];
              return YES;
            }];
      };
  self.accessibilityCustomActions = @[
    tilt(@"Tilt up 15 degrees", 0, -15.0),
    tilt(@"Tilt down 15 degrees", 0, 15.0),
    tilt(@"Tilt left 15 degrees", 1, -15.0),
    tilt(@"Tilt right 15 degrees", 1, 15.0),
  ];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : @"Direction";
}

- (NSString *)accessibilityValue
{
  return [NSString stringWithFormat:@"X %.2f, Y %.2f, Z %.2f", _x, _y, _z];
}

@end

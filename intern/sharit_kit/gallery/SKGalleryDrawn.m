/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Gallery page for Part B, the own-drawn kinds: every one of Blender's 16 specially drawn
 * button types, with Blender's names and values, every property state somewhere, and a live
 * status line. Sample images (the render for the scopes, the material preview, the tracking
 * patch, the thumbnails) are made procedurally here; the page loads no files.
 */

#import <objc/message.h>
#import <objc/runtime.h>

#import "../SKColorRamp.h"
#import "../SKColorViews.h"
#import "../SKCurveView.h"
#import "../SKDrawnCommon.h"
#import "../SKImageViews.h"
#import "../SKNodeSocket.h"
#import "../SKNormalSphere.h"
#import "../SKScopes.h"
#import "../SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

UIView *SKGalleryBuildDrawn(UIViewController *host);

/* -------------------------------------------------------------------- */
/* Page helpers: labels that follow density and pinch scale, events into the status line. */

typedef NS_ENUM(NSInteger, SKGDTextStyle) {
  SKGDTextTitle,
  SKGDTextBody,
  SKGDTextSmall,
  SKGDTextMono,
};

@interface SKGDLabel : UILabel
@property(nonatomic) SKGDTextStyle style;
@end

@implementation SKGDLabel

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.numberOfLines = 0;
  [self sk_registerForKitTraitChanges:@selector(updateFont)];
  return self;
}

- (void)setStyle:(SKGDTextStyle)style
{
  _style = style;
  [self updateFont];
}

- (void)updateFont
{
  UITraitCollection *t = self.traitCollection;
  switch (_style) {
    case SKGDTextTitle:
      self.font = [SKTheme titleFontForTraits:t];
      self.textColor = SKTheme.labelPrimary;
      break;
    case SKGDTextBody:
      self.font = [SKTheme bodyFontForTraits:t];
      self.textColor = SKTheme.labelPrimary;
      break;
    case SKGDTextSmall:
      self.font = [SKTheme smallFontForTraits:t];
      self.textColor = SKTheme.labelSecondary;
      break;
    case SKGDTextMono:
      self.font = [SKTheme monoFontForTraits:t];
      self.textColor = SKTheme.labelSecondary;
      break;
  }
}

@end

static SKGDLabel *label(NSString *text, SKGDTextStyle style)
{
  SKGDLabel *l = [[SKGDLabel alloc] initWithFrame:CGRectZero];
  l.text = text;
  l.style = style;
  return l;
}

/** Target-action holder kept alive by its control. */
@interface SKGDObserver : NSObject
@property(nonatomic, copy) void (^handler)(UIControl *control, NSString *event);
@end

@implementation SKGDObserver
- (void)valueChanged:(UIControl *)c
{
  _handler(c, @"ValueChanged");
}
- (void)began:(UIControl *)c
{
  _handler(c, @"EditingDidBegin");
}
- (void)ended:(UIControl *)c
{
  _handler(c, @"EditingDidEnd");
}
- (void)cancelled:(UIControl *)c
{
  _handler(c, @"EditingCancelled");
}
- (void)primary:(UIControl *)c
{
  _handler(c, @"PrimaryActionTriggered");
}
@end

static void observe(UIControl *control, void (^handler)(UIControl *control, NSString *event))
{
  SKGDObserver *o = [[SKGDObserver alloc] init];
  o.handler = handler;
  [control addTarget:o action:@selector(valueChanged:) forControlEvents:UIControlEventValueChanged];
  [control addTarget:o action:@selector(began:) forControlEvents:UIControlEventEditingDidBegin];
  [control addTarget:o action:@selector(ended:) forControlEvents:UIControlEventEditingDidEnd];
  [control addTarget:o action:@selector(cancelled:) forControlEvents:SKControlEventEditingCancelled];
  [control addTarget:o
                action:@selector(primary:)
      forControlEvents:UIControlEventPrimaryActionTriggered];
  objc_setAssociatedObject(control, (__bridge const void *)o, o, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIStackView *stack(UILayoutConstraintAxis axis, CGFloat spacing, NSArray<UIView *> *views)
{
  UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
  s.axis = axis;
  s.spacing = spacing;
  s.alignment = (axis == UILayoutConstraintAxisVertical) ? UIStackViewAlignmentFill :
                                                           UIStackViewAlignmentCenter;
  return s;
}

/** A demo: "Title (ButtonType)", one line of what it is in Blender, then the content, on a
 * section card. */
static UIView *section(NSString *title, NSString *note, UIView *content)
{
  UIStackView *s = stack(UILayoutConstraintAxisVertical,
                         10.0,
                         @[ label(title, SKGDTextTitle), label(note, SKGDTextSmall), content ]);
  s.layoutMarginsRelativeArrangement = YES;
  s.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 12, 14, 12);
  UIView *card = [[UIView alloc] init];
  card.backgroundColor = SKTheme.section;
  card.layer.cornerRadius = SKTheme.sectionCornerRadius;
  card.layer.cornerCurve = kCACornerCurveContinuous;
  s.translatesAutoresizingMaskIntoConstraints = NO;
  [card addSubview:s];
  [NSLayoutConstraint activateConstraints:@[
    [s.topAnchor constraintEqualToAnchor:card.topAnchor],
    [s.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
    [s.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
    [s.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
  ]];
  return card;
}

/** A control with a caption under it. */
static UIView *captioned(UIView *view, NSString *caption)
{
  UIStackView *s = stack(UILayoutConstraintAxisVertical, 6.0, @[ view, label(caption, SKGDTextSmall) ]);
  s.alignment = UIStackViewAlignmentCenter;
  return s;
}

static void square_size(UIView *view)
{
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [view.widthAnchor constraintEqualToAnchor:view.heightAnchor].active = YES;
}

static UISegmentedControl *segments(NSArray<NSString *> *items, NSInteger selected)
{
  /* A plain system segmented control: the page only switches demo modes with it. */
  UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:items];
  seg.selectedSegmentIndex = selected;
  return seg;
}

static void on_segment(UISegmentedControl *seg, void (^handler)(NSInteger index))
{
  observe(seg, ^(UIControl *c, NSString *event) {
    if ([event isEqualToString:@"ValueChanged"]) {
      handler(((UISegmentedControl *)c).selectedSegmentIndex);
    }
  });
}

/* -------------------------------------------------------------------- */
/* Procedural images. */

/** A small "render": sky, ground, sun and three colored balls (for the scopes and thumbnails). */
static UIImage *make_render(CGSize size, CGFloat hue_shift)
{
  UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
  format.scale = 1.0;
  format.opaque = YES;
  UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
  return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
    CGContextRef ctx = rc.CGContext;
    const CGFloat w = size.width, h = size.height;
    const CGFloat sky[8] = {0.20, 0.42, 0.78, 1, 0.86, 0.78, 0.62, 1};
    CGGradientRef g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), sky, NULL, 2);
    CGContextDrawLinearGradient(ctx, g, CGPointZero, CGPointMake(0, h * 0.62), 0);
    CGGradientRelease(g);
    const CGFloat ground[8] = {0.30, 0.26, 0.20, 1, 0.08, 0.07, 0.06, 1};
    g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), ground, NULL, 2);
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, CGRectMake(0, h * 0.62, w, h * 0.38));
    CGContextDrawLinearGradient(ctx, g, CGPointMake(0, h * 0.62), CGPointMake(0, h), 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(g);
    /* Sun with a soft glow. */
    const CGFloat sun[8] = {1, 0.97, 0.85, 1, 1, 0.85, 0.5, 0};
    g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), sun, NULL, 2);
    CGContextDrawRadialGradient(
        ctx, g, CGPointMake(w * 0.78, h * 0.25), w * 0.03, CGPointMake(w * 0.78, h * 0.25), w * 0.16, 0);
    CGGradientRelease(g);
    /* Balls: shaded discs in three hues. */
    const CGFloat hues[3] = {0.0, 0.33, 0.6};
    for (int i = 0; i < 3; i++) {
      const CGFloat cx = w * (0.22 + i * 0.22), cy = h * 0.68, rad = h * 0.16;
      CGFloat r0, g0, b0, r1, g1, b1;
      SKHSVToRGB(fmod(hues[i] + hue_shift, 1.0), 0.75, 1.0, &r0, &g0, &b0);
      SKHSVToRGB(fmod(hues[i] + hue_shift, 1.0), 0.9, 0.25, &r1, &g1, &b1);
      const CGFloat c[8] = {r0, g0, b0, 1, r1, g1, b1, 1};
      g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), c, NULL, 2);
      CGContextSaveGState(ctx);
      CGContextAddEllipseInRect(ctx, CGRectMake(cx - rad, cy - rad, rad * 2, rad * 2));
      CGContextClip(ctx);
      CGContextDrawRadialGradient(ctx,
                                  g,
                                  CGPointMake(cx - rad * 0.35, cy - rad * 0.4),
                                  rad * 0.05,
                                  CGPointMake(cx, cy),
                                  rad * 1.1,
                                  kCGGradientDrawsAfterEndLocation);
      CGContextRestoreGState(ctx);
      CGGradientRelease(g);
    }
  }];
}

/** A material preview: a lit sphere on transparency (for the render preview). */
static UIImage *make_material_preview(CGFloat hue, CGFloat metallic)
{
  const size_t n = 192;
  CGImageRef img = SKCreateImage(n, n, ^(uint8_t *pixels, size_t bpr) {
    CGFloat base[3];
    SKHSVToRGB(hue, 0.7, 0.85, &base[0], &base[1], &base[2]);
    for (size_t y = 0; y < n; y++) {
      for (size_t x = 0; x < n; x++) {
        const CGFloat dx = (x + 0.5) / n * 2.0 - 1.0, dy = -((y + 0.5) / n * 2.0 - 1.0);
        const CGFloat d2 = (dx * dx + dy * dy) / 0.81;
        uint8_t *p = pixels + y * bpr + x * 4;
        const CGFloat cover = SKClamp((1.0 - sqrt(d2)) * n * 0.45 + 0.5, 0.0, 1.0);
        if (cover <= 0.0) {
          p[0] = p[1] = p[2] = p[3] = 0;
          continue;
        }
        const CGFloat nx = dx / 0.9, ny = dy / 0.9, nz = sqrt(MAX(0.0, 1.0 - nx * nx - ny * ny));
        const CGFloat lx = -0.45, ly = 0.6, lz = 0.66;
        const CGFloat diff = MAX(0.0, nx * lx + ny * ly + nz * lz);
        const CGFloat hz = nz + 1.0, hl = sqrt(lx * lx + ly * ly + hz * hz);
        const CGFloat spec = pow(MAX(0.0, (nx * lx + ny * ly + nz * hz) / hl), 40.0);
        for (int c = 0; c < 3; c++) {
          const CGFloat v = base[c] * (0.08 + 0.92 * diff) * (1.0 - metallic * 0.5) +
                            spec * (0.4 + metallic * 0.6);
          p[c] = (uint8_t)lround(SKClamp(v, 0.0, 1.0) * cover * 255.0);
        }
        p[3] = (uint8_t)lround(cover * 255.0);
      }
    }
  });
  UIImage *image = [UIImage imageWithCGImage:img];
  CGImageRelease(img);
  return image;
}

/** A tracking frame: value noise with a high-contrast corner feature at (118.5, 86.0). */
static UIImage *make_track_frame(void)
{
  const size_t w = 240, h = 180;
  CGImageRef img = SKCreateImage(w, h, ^(uint8_t *pixels, size_t bpr) {
    uint32_t seed = 12345u;
    float noise[24][32];
    for (int j = 0; j < 24; j++) {
      for (int i = 0; i < 32; i++) {
        seed = seed * 1664525u + 1013904223u;
        noise[j][i] = (float)((seed >> 8) & 0xffff) / 65535.0f;
      }
    }
    for (size_t y = 0; y < h; y++) {
      for (size_t x = 0; x < w; x++) {
        const float fx = x / 8.0f, fy = y / 8.0f;
        const int ix = (int)fx, iy = (int)fy;
        const float tx = fx - ix, ty = fy - iy;
        const float a = noise[iy % 24][ix % 32], b = noise[iy % 24][(ix + 1) % 32];
        const float c = noise[(iy + 1) % 24][ix % 32], d = noise[(iy + 1) % 24][(ix + 1) % 32];
        float v = 0.25f + 0.35f * ((a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty);
        /* The feature: a bright L-shaped corner. */
        const float rx = (float)x - 118.5f, ry = (float)y - 86.0f;
        if ((rx >= 0 && rx < 10 && ry >= -1.5f && ry < 1.5f) ||
            (ry >= 0 && ry < 10 && rx >= -1.5f && rx < 1.5f))
        {
          v = 0.95f;
        }
        uint8_t *p = pixels + y * bpr + x * 4;
        p[0] = (uint8_t)(v * 235.0f);
        p[1] = (uint8_t)(v * 228.0f);
        p[2] = (uint8_t)(v * 210.0f);
        p[3] = 255;
      }
    }
  });
  UIImage *image = [UIImage imageWithCGImage:img];
  CGImageRelease(img);
  return image;
}

/** The splash-like banner for the Image kind. */
static UIImage *make_banner(void)
{
  UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
  UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(480, 200)
                                                                      format:format];
  return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
    CGContextRef ctx = rc.CGContext;
    const CGFloat c[12] = {0.09, 0.10, 0.18, 1, 0.35, 0.18, 0.45, 1, 0.95, 0.55, 0.25, 1};
    const CGFloat locs[3] = {0, 0.6, 1};
    CGGradientRef g = CGGradientCreateWithColorComponents(SKDrawnColorSpace(), c, locs, 3);
    CGContextDrawLinearGradient(ctx, g, CGPointMake(0, 0), CGPointMake(480, 200), 0);
    CGGradientRelease(g);
    for (int i = 0; i < 14; i++) {
      CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.05 + i * 0.01);
      CGContextSetLineWidth(ctx, 1.0);
      CGContextAddArc(ctx, 380, 230, 60 + i * 14, M_PI, M_PI * 1.6, 0);
      CGContextStrokePath(ctx);
    }
    NSDictionary *attrs = @{
      NSFontAttributeName : [UIFont systemFontOfSize:40 weight:UIFontWeightHeavy],
      NSForegroundColorAttributeName : UIColor.whiteColor,
    };
    [@"SHARiT 5.3" drawAtPoint:CGPointMake(28, 128) withAttributes:attrs];
  }];
}

/* -------------------------------------------------------------------- */
/* Tile grid for `PreviewTile` (a collection view with deferred thumbnails). */

@interface SKGDTileGrid : UIView <UICollectionViewDataSource, UICollectionViewDelegate>
@property(nonatomic, copy) void (^onSelect)(NSString *name);
@end

@implementation SKGDTileGrid {
  UICollectionView *_collection;
  UICollectionViewFlowLayout *_layout;
  NSLayoutConstraint *_height;
  NSArray<NSString *> *_names;
  NSMutableDictionary<NSNumber *, UIImage *> *_cache;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _names = @[ @"Brick Wall", @"Rusty Metal", @"Oak Planks", @"Marble Tiles", @"Car Paint",
              @"Velvet", @"Concrete Floor", @"Copper", @"Moss", @"Glass" ];
  _cache = [NSMutableDictionary dictionary];
  _layout = [[UICollectionViewFlowLayout alloc] init];
  _layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
  _layout.minimumLineSpacing = 8.0;
  _collection = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_layout];
  _collection.backgroundColor = UIColor.clearColor;
  _collection.showsHorizontalScrollIndicator = NO;
  _collection.dataSource = self;
  _collection.delegate = self;
  [_collection registerClass:SKPreviewTileCell.class
      forCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier];
  _collection.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_collection];
  _height = [self.heightAnchor constraintEqualToConstant:100.0];
  [NSLayoutConstraint activateConstraints:@[
    [_collection.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_collection.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    [_collection.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_collection.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    _height,
  ]];
  [self sk_registerForKitTraitChanges:@selector(relayout)];
  [self relayout];
  return self;
}

- (void)relayout
{
  const CGSize tile = [SKPreviewTile tileSizeForTraits:self.traitCollection];
  _layout.itemSize = tile;
  _height.constant = tile.height;
  [_layout invalidateLayout];
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section
{
  return (NSInteger)_names.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv
                  cellForItemAtIndexPath:(NSIndexPath *)index_path
{
  SKPreviewTileCell *cell = [cv dequeueReusableCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier
                                                          forIndexPath:index_path];
  NSNumber *key = @(index_path.item);
  UIImage *cached = _cache[key];
  __weak SKGDTileGrid *weak = self;
  const NSInteger item = index_path.item;
  [cell configureWithTitle:_names[item]
                     image:cached
                    loader:^(void (^deliver)(UIImage *)) {
                      /* Deferred loading: thumbnails arrive later, off the main thread. */
                      const double delay = 0.4 + 0.15 * (item % 5);
                      dispatch_after(
                          dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                          dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                          ^{
                            UIImage *img = make_material_preview(item / 10.0, (item % 3) * 0.4);
                            dispatch_async(dispatch_get_main_queue(), ^{
                              SKGDTileGrid *grid = weak;
                              if (grid) {
                                grid->_cache[key] = img;
                              }
                            });
                            deliver(img);
                          });
                    }];
  cell.tile.placeholderIcon = @"MATERIAL";
  return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)index_path
{
  SKPreviewTileCell *cell = (SKPreviewTileCell *)[cv cellForItemAtIndexPath:index_path];
  [SKHaptics play:SKHapticEventSelection
           inView:cell ?: cv
               at:CGPointMake(CGRectGetMidX(cell.bounds), CGRectGetMidY(cell.bounds))];
  if (_onSelect) {
    _onSelect(_names[index_path.item]);
  }
}

@end

/* -------------------------------------------------------------------- */
/* The page. */

UIView *SKGalleryBuildDrawn(UIViewController *host)
{
  UIStackView *page = stack(UILayoutConstraintAxisVertical, 16.0, @[]);

  /* Status line: the last event of any control on this page. */
  SKGDLabel *status = label(@"Status: touch a control.", SKGDTextMono);
  status.numberOfLines = 2;
  status.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
  [page addArrangedSubview:status];
  void (^report)(NSString *, NSString *, NSString *) = ^(NSString *what,
                                                         NSString *value,
                                                         NSString *event) {
    status.text = [NSString stringWithFormat:@"%@ · %@\n%@", what, event, value];
  };

  /* ------------------------------------------------------------------ */
  /* Color: wheel, value strip, alpha strip, squares, strips (one shared color). */

  __block CGFloat H = 0.08, S = 0.72, V = 0.86, A = 0.8;
  SKColorWheel *wheel = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  wheel.accessibilityLabel = @"Base Color hue and saturation";
  wheel.tooltip = @"Hue and saturation of the Base Color";
  square_size(wheel);
  SKColorStrip *value_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  value_strip.kind = SKColorStripValue;
  value_strip.vertical = YES;
  value_strip.accessibilityLabel = @"Value";
  SKColorStrip *light_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  light_strip.kind = SKColorStripLightness;
  light_strip.vertical = YES;
  light_strip.accessibilityLabel = @"Lightness";
  SKColorSwatch *preview = [[SKColorSwatch alloc] initWithFrame:CGRectZero];
  preview.showsAlpha = YES;
  preview.accessibilityLabel = @"Base Color";
  SKGDLabel *hex = label(@"", SKGDTextMono);

  SKColorSquare *sv = [[SKColorSquare alloc] initWithFrame:CGRectZero];
  sv.kind = SKColorSquareSV;
  SKColorSquare *hs = [[SKColorSquare alloc] initWithFrame:CGRectZero];
  hs.kind = SKColorSquareHS;
  SKColorSquare *hv = [[SKColorSquare alloc] initWithFrame:CGRectZero];
  hv.kind = SKColorSquareHV;
  for (SKColorSquare *sq in @[ sv, hs, hv ]) {
    square_size(sq);
  }
  SKColorStrip *hue_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  hue_strip.kind = SKColorStripHue;
  SKColorStrip *sat_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  sat_strip.kind = SKColorStripSaturation;
  SKColorStrip *val_strip_h = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  val_strip_h.kind = SKColorStripValue;
  SKColorStrip *alpha_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  alpha_strip.kind = SKColorStripAlpha;

  void (^sync)(void) = ^{
    [wheel setHue:H saturation:S value:V];
    for (SKColorSquare *sq in @[ sv, hs, hv ]) {
      [sq setHue:H saturation:S value:V];
    }
    for (SKColorStrip *st in @[ value_strip, hue_strip, sat_strip, val_strip_h, alpha_strip ]) {
      [st setHue:H saturation:S value:V];
    }
    alpha_strip.colorAlpha = A;
    CGFloat r, g, b, hl, sl, l;
    SKHSVToRGB(H, S, V, &r, &g, &b);
    SKRGBToHSL(r, g, b, &hl, &sl, &l);
    [light_strip setHue:hl saturation:sl value:l];
    preview.color = [UIColor colorWithRed:r green:g blue:b alpha:A];
    hex.text = [NSString stringWithFormat:@"#%@  A %.2f", SKColorHexString(preview.color), A];
  };
  sync();

  void (^color_event)(NSString *, NSString *) = ^(NSString *what, NSString *event) {
    report(what,
           [NSString stringWithFormat:@"H %.0f°  S %.0f%%  V %.0f%%  A %.2f",
                                      H * 360.0, S * 100.0, V * 100.0, A],
           event);
  };
  observe(wheel, ^(UIControl *c, NSString *event) {
    H = wheel.hue;
    S = wheel.saturation;
    sync();
    color_event(@"HsvCircle (color wheel)", event);
  });
  for (SKColorSquare *sq in @[ sv, hs, hv ]) {
    observe(sq, ^(UIControl *c, NSString *event) {
      SKColorSquare *s = (SKColorSquare *)c;
      H = s.hue;
      S = s.saturation;
      V = s.value;
      sync();
      static NSString *const names[3] = {@"SV", @"HS", @"HV"};
      color_event([NSString stringWithFormat:@"HsvCube (%@ square)", names[s.kind]], event);
    });
  }
  for (SKColorStrip *st in @[ value_strip, hue_strip, sat_strip, val_strip_h, alpha_strip ]) {
    observe(st, ^(UIControl *c, NSString *event) {
      SKColorStrip *s = (SKColorStrip *)c;
      H = s.hue;
      S = s.saturation;
      V = s.value;
      if (s.kind == SKColorStripAlpha) {
        A = s.colorAlpha;
      }
      sync();
      color_event([NSString stringWithFormat:@"HsvCube (%@ strip)", s.accessibilityLabel], event);
    });
  }
  observe(light_strip, ^(UIControl *c, NSString *event) {
    CGFloat r, g, b;
    SKHSLToRGB(light_strip.hue, light_strip.saturation, light_strip.value, &r, &g, &b);
    SKRGBToHSV(r, g, b, &H, &S, &V);
    H = light_strip.hue; /* Keep the hue for greys. */
    sync();
    color_event(@"HsvCube (lightness strip, HSL)", event);
  });
  observe(preview, ^(UIControl *c, NSString *event) {
    if ([event isEqualToString:@"PrimaryActionTriggered"]) {
      report(@"Color (swatch)", @"Tap: the host opens the color picker", event);
      return;
    }
    CGFloat rgba[4];
    SKColorGetRGBA(preview.color, rgba);
    SKRGBToHSV(rgba[0], rgba[1], rgba[2], &H, &S, &V);
    A = rgba[3];
    sync();
    color_event(@"Color (swatch, dropped)", event);
  });

  UIStackView *picker_right = stack(UILayoutConstraintAxisVertical, 8.0, @[ preview, hex ]);
  picker_right.alignment = UIStackViewAlignmentFill;
  [preview.widthAnchor constraintEqualToConstant:120.0].active = YES;
  [preview.heightAnchor constraintEqualToConstant:56.0].active = YES;
  UIView *picker_spacer = [[UIView alloc] init];
  [picker_spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1
                                   forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView *picker_row = stack(UILayoutConstraintAxisHorizontal,
                                  14.0,
                                  @[ wheel, value_strip, light_strip, picker_right, picker_spacer ]);
  picker_row.alignment = UIStackViewAlignmentTop;
  [value_strip.heightAnchor constraintEqualToAnchor:wheel.heightAnchor].active = YES;
  [light_strip.heightAnchor constraintEqualToAnchor:wheel.heightAnchor].active = YES;

  UIStackView *strips = stack(UILayoutConstraintAxisVertical,
                              10.0,
                              @[ captioned(hue_strip, @"Hue (GRAD_H)"),
                                 captioned(sat_strip, @"Saturation (GRAD_S)"),
                                 captioned(val_strip_h, @"Value (GRAD_V)"),
                                 captioned(alpha_strip, @"Alpha") ]);
  for (UIView *v in strips.arrangedSubviews) {
    ((UIStackView *)v).alignment = UIStackViewAlignmentFill;
  }
  hue_strip.accessibilityLabel = @"Hue";
  sat_strip.accessibilityLabel = @"Saturation";
  val_strip_h.accessibilityLabel = @"Value";
  alpha_strip.accessibilityLabel = @"Alpha";

  UIStackView *squares = stack(UILayoutConstraintAxisHorizontal,
                               12.0,
                               @[ captioned(sv, @"SV (square picker)"),
                                  captioned(hs, @"HS"),
                                  captioned(hv, @"HV") ]);
  squares.distribution = UIStackViewDistributionFillEqually;
  squares.alignment = UIStackViewAlignmentTop;

  /* States on wheels: disabled and red alert (an invalid color). */
  SKColorWheel *wheel_disabled = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  [wheel_disabled setHue:0.6 saturation:0.5 value:0.9];
  wheel_disabled.enabled = NO;
  SKColorWheel *wheel_cubic = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  [wheel_cubic setHue:0.75 saturation:0.4 value:0.5];
  wheel_cubic.cubicSaturation = YES;
  wheel_cubic.lockValue = YES;
  wheel_cubic.accessibilityLabel = @"Hue Correct hue";
  SKColorWheel *wheel_alert = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  [wheel_alert setHue:0.0 saturation:1.0 value:1.0];
  wheel_alert.propertyState = SKPropertyStateRedAlert;
  for (SKColorWheel *w in @[ wheel_disabled, wheel_cubic, wheel_alert ]) {
    square_size(w);
    [w.widthAnchor constraintEqualToConstant:96.0].active = YES;
    observe(w, ^(UIControl *c, NSString *event) {
      SKColorWheel *x = (SKColorWheel *)c;
      report(@"HsvCircle",
             [NSString stringWithFormat:@"H %.0f°  S %.0f%%", x.hue * 360.0, x.saturation * 100.0],
             event);
    });
  }
  UIStackView *wheel_states = stack(UILayoutConstraintAxisHorizontal,
                                    16.0,
                                    @[ captioned(wheel_cubic, @"Cubic, value locked"),
                                       captioned(wheel_alert, @"Red alert"),
                                       captioned(wheel_disabled, @"Disabled") ]);
  wheel_states.alignment = UIStackViewAlignmentTop;

  [page addArrangedSubview:section(
                               @"Color wheel (HsvCircle) and value strip (HsvCube GRAD_V_ALT)",
                               @"Blender's color picker: red at the bottom, saturation outward. "
                               @"Shift: fine (0.05×). Ctrl: hue snaps to 12 steps "
                               @"(Ctrl+Shift: 24). All color controls here edit one color.",
                               stack(UILayoutConstraintAxisVertical,
                                     14.0,
                                     @[ picker_row, wheel_states ]))];
  [page addArrangedSubview:section(@"Color square and strips (HsvCube)",
                                   @"The SV, HS and HV canvases and the H, S, V and alpha strips.",
                                   stack(UILayoutConstraintAxisVertical,
                                         14.0,
                                         @[ squares, strips ]))];

  /* ------------------------------------------------------------------ */
  /* Color swatches: every property state, drag and drop between them. */

  struct {
    NSString *name;
    CGFloat r, g, b, a;
    SKPropertyState state;
    BOOL alpha, disabled, palette;
  } const wells[] = {
      {@"Base Color", 0.80, 0.80, 0.80, 1.0, SKPropertyStateNone, NO, NO, NO},
      {@"Emission (alpha)", 1.00, 0.55, 0.10, 0.5, SKPropertyStateNone, YES, NO, NO},
      {@"Keyed", 0.25, 0.55, 0.95, 1.0, SKPropertyStateKeyed, NO, NO, NO},
      {@"Animated", 0.25, 0.75, 0.40, 1.0, SKPropertyStateAnimated, NO, NO, NO},
      {@"Driven", 0.90, 0.30, 0.30, 1.0, SKPropertyStateDriven, NO, NO, NO},
      {@"Overridden", 0.95, 0.85, 0.30, 1.0, SKPropertyStateOverridden, NO, NO, NO},
      {@"Changed", 0.60, 0.30, 0.80, 1.0, SKPropertyStateChanged, NO, NO, NO},
      {@"Red alert", 0.10, 0.10, 0.10, 1.0, SKPropertyStateRedAlert, NO, NO, NO},
      {@"Inactive", 0.35, 0.65, 0.70, 1.0, SKPropertyStateInactive, NO, NO, NO},
      {@"Disabled", 0.70, 0.45, 0.35, 1.0, SKPropertyStateNone, NO, YES, NO},
      {@"Mixed", 0.50, 0.50, 0.50, 1.0, SKPropertyStateIndeterminate, NO, NO, NO},
      {@"Palette (active)", 0.95, 0.45, 0.60, 1.0, SKPropertyStateNone, NO, NO, YES},
  };
  UIStackView *row1 = stack(UILayoutConstraintAxisHorizontal, 12.0, @[]);
  UIStackView *row2 = stack(UILayoutConstraintAxisHorizontal, 12.0, @[]);
  row1.alignment = row2.alignment = UIStackViewAlignmentTop;
  row1.distribution = row2.distribution = UIStackViewDistributionFillEqually;
  __weak UIViewController *weak_host = host;
  for (size_t i = 0; i < sizeof(wells) / sizeof(wells[0]); i++) {
    SKColorSwatch *sw = [[SKColorSwatch alloc] initWithFrame:CGRectZero];
    sw.color = [UIColor colorWithRed:wells[i].r green:wells[i].g blue:wells[i].b alpha:wells[i].a];
    sw.showsAlpha = wells[i].alpha;
    sw.propertyState = wells[i].state;
    sw.enabled = !wells[i].disabled;
    sw.paletteActive = wells[i].palette;
    sw.accessibilityLabel = wells[i].name;
    sw.tooltip = @"Color of the surface. Hold then drag to drop it on another swatch";
    NSString *name = wells[i].name;
    observe(sw, ^(UIControl *c, NSString *event) {
      SKColorSwatch *s = (SKColorSwatch *)c;
      if ([event isEqualToString:@"PrimaryActionTriggered"]) {
        /* Part C's picker, when it is linked into the gallery (no compile-time dependency). */
        Class picker = NSClassFromString(@"SKColorPicker");
        SEL present = NSSelectorFromString(@"presentFromSwatch:");
        if (picker && [picker respondsToSelector:present] && weak_host) {
          ((id(*)(id, SEL, id))objc_msgSend)(picker, present, s);
        }
      }
      report([NSString stringWithFormat:@"Color (swatch) “%@”", name],
             SKColorAccessibilityValue(s.color, s.showsAlpha),
             event);
    });
    [(i < 6 ? row1 : row2) addArrangedSubview:captioned(sw, name)];
    [sw.widthAnchor constraintGreaterThanOrEqualToConstant:64.0].active = YES;
  }
  [page addArrangedSubview:section(
                               @"Color swatch (Color)",
                               @"Tap opens the picker; hold then drag a color onto another "
                               @"swatch; hold for Copy / Paste. Blender's 3 pt state border, the "
                               @"alpha half over the checkerboard, the palette's active corner.",
                               stack(UILayoutConstraintAxisVertical, 12.0, @[ row1, row2 ]))];

  /* ------------------------------------------------------------------ */
  /* Color ramp. */

  SKColorRamp *ramp = [[SKColorRamp alloc] initWithFrame:CGRectZero];
  ramp.accessibilityLabel = @"Color Ramp";
  ramp.tooltip = @"Map values to colors with the use of a gradient";
  ramp.model.stops = @[
    [SKColorRampStop stopWithPosition:0.0 red:0.02 green:0.02 blue:0.05 alpha:1.0],
    [SKColorRampStop stopWithPosition:0.35 red:0.55 green:0.10 blue:0.45 alpha:1.0],
    [SKColorRampStop stopWithPosition:0.62 red:1.0 green:0.45 blue:0.10 alpha:0.7],
    [SKColorRampStop stopWithPosition:1.0 red:1.0 green:0.95 blue:0.70 alpha:0.0],
  ];
  ramp.model.activeIndex = 2;
  UISegmentedControl *interp = segments(
      @[ @"Linear", @"Ease", @"B-Spline", @"Cardinal", @"Constant" ], 0);
  UISegmentedControl *mode = segments(@[ @"RGB", @"HSV", @"HSL" ], 0);
  SKColorSwatch *stop_color = [[SKColorSwatch alloc] initWithFrame:CGRectZero];
  stop_color.showsAlpha = YES;
  stop_color.accessibilityLabel = @"Active stop color";
  [stop_color.widthAnchor constraintEqualToConstant:72.0].active = YES;
  SKGDLabel *stop_pos = label(@"", SKGDTextMono);
  void (^ramp_sync)(void) = ^{
    SKColorRampStop *s = ramp.model.activeStop;
    if (s) {
      stop_color.color = s.color;
      stop_pos.text = [NSString stringWithFormat:@"Pos %.3f", s.position];
    }
  };
  ramp_sync();
  observe(ramp, ^(UIControl *c, NSString *event) {
    ramp_sync();
    SKColorRampStop *s = ramp.model.activeStop;
    report(@"ColorBand (color ramp)",
           [NSString stringWithFormat:@"%lu stops, active %ld at %.3f",
                                      (unsigned long)ramp.model.stops.count,
                                      (long)ramp.model.activeIndex,
                                      s.position],
           event);
  });
  observe(stop_color, ^(UIControl *c, NSString *event) {
    if ([event isEqualToString:@"ValueChanged"]) {
      [ramp.model setColor:stop_color.color forStopAtIndex:ramp.model.activeIndex];
    }
    report(@"ColorBand active stop color", SKColorAccessibilityValue(stop_color.color, YES), event);
  });
  on_segment(interp, ^(NSInteger index) {
    ramp.model.interpolation = (SKColorRampInterpolation)index;
    report(@"ColorBand", interp.selectedSegmentIndex >= 0 ?
                             [interp titleForSegmentAtIndex:index] :
                             @"",
           @"Interpolation");
  });
  on_segment(mode, ^(NSInteger index) {
    ramp.model.colorMode = (SKColorRampColorMode)index;
  });
  SKColorRamp *ramp_keyed = [[SKColorRamp alloc] initWithFrame:CGRectZero];
  ramp_keyed.propertyState = SKPropertyStateKeyed;
  ramp_keyed.accessibilityLabel = @"Color Ramp (keyed)";
  SKColorRamp *ramp_inactive = [[SKColorRamp alloc] initWithFrame:CGRectZero];
  ramp_inactive.propertyState = SKPropertyStateInactive;
  [ramp_inactive.model addStopAtPosition:0.5];
  ramp_inactive.model.interpolation = SKColorRampInterpolationConstant;
  ramp_inactive.accessibilityLabel = @"Color Ramp (inactive)";

  UIStackView *ramp_controls = stack(UILayoutConstraintAxisHorizontal,
                                     12.0,
                                     @[ interp, mode, stop_color, stop_pos ]);
  [page addArrangedSubview:section(
                               @"Color ramp (ColorBand)",
                               @"Tap a stop to make it active, drag it (Shift: fine, Ctrl: 0.05 "
                               @"steps); hold empty track to add a stop; hold a stop for Delete, "
                               @"Flip, Distribute, Reset. Drop a color on the stop swatch.",
                               stack(UILayoutConstraintAxisVertical,
                                     12.0,
                                     @[ ramp, ramp_controls,
                                        captioned(ramp_keyed, @"Keyed"),
                                        captioned(ramp_inactive, @"Inactive, Constant") ]))];
  for (UIView *v in @[ ramp_keyed, ramp_inactive ]) {
    ((UIStackView *)v.superview).alignment = UIStackViewAlignmentFill;
  }

  /* ------------------------------------------------------------------ */
  /* Normal sphere. */

  SKNormalSphere *normal = [[SKNormalSphere alloc] initWithFrame:CGRectZero];
  [normal setX:0.3 y:0.45 z:0.84];
  normal.accessibilityLabel = @"Normal";
  normal.tooltip = @"Direction of the Normal node's output";
  SKNormalSphere *normal_driven = [[SKNormalSphere alloc] initWithFrame:CGRectZero];
  [normal_driven setX:-0.5 y:-0.2 z:-0.84];
  normal_driven.propertyState = SKPropertyStateDriven;
  SKNormalSphere *normal_disabled = [[SKNormalSphere alloc] initWithFrame:CGRectZero];
  normal_disabled.enabled = NO;
  for (SKNormalSphere *n in @[ normal, normal_driven, normal_disabled ]) {
    observe(n, ^(UIControl *c, NSString *event) {
      SKNormalSphere *s = (SKNormalSphere *)c;
      report(@"Unitvec (normal sphere)",
             [NSString stringWithFormat:@"X %.3f  Y %.3f  Z %.3f", s.x, s.y, s.z],
             event);
    });
  }
  UIStackView *normals = stack(UILayoutConstraintAxisHorizontal,
                               20.0,
                               @[ captioned(normal, @"Normal"),
                                  captioned(normal_driven, @"Driven, facing away"),
                                  captioned(normal_disabled, @"Disabled") ]);
  normals.alignment = UIStackViewAlignmentTop;
  [page addArrangedSubview:section(@"Normal sphere (Unitvec)",
                                   @"Drag to rotate the direction; past the rim it turns to the "
                                   @"back (hollow marker). Ctrl: 45° steps, Ctrl+Shift: 15°.",
                                   normals)];

  /* ------------------------------------------------------------------ */
  /* Curves: RGB Curves with a histogram, Hue Correct, and a bevel profile. */

  UIImage *render = make_render(CGSizeMake(320, 200), 0.0);
  SKScopeData *scope_data = [SKScopeData dataWithImage:render.CGImage];

  NSArray<SKCurveModel *> *channels = @[
    [[SKCurveModel alloc] initWithKind:SKCurveKindMapping],
    [[SKCurveModel alloc] initWithKind:SKCurveKindMapping],
    [[SKCurveModel alloc] initWithKind:SKCurveKindMapping],
    [[SKCurveModel alloc] initWithKind:SKCurveKindMapping],
  ];
  channels[0].points = @[
    [SKCurvePoint pointWithLocation:CGPointMake(0, 0) handleType:SKCurveHandleAuto],
    [SKCurvePoint pointWithLocation:CGPointMake(0.25, 0.18) handleType:SKCurveHandleAuto],
    [SKCurvePoint pointWithLocation:CGPointMake(0.7, 0.82) handleType:SKCurveHandleAuto],
    [SKCurvePoint pointWithLocation:CGPointMake(1, 1) handleType:SKCurveHandleAuto],
  ];
  SKCurveView *curve = [[SKCurveView alloc] initWithKind:SKCurveKindMapping];
  curve.model = channels[0];
  curve.accessibilityLabel = @"RGB Curves, Combined";
  curve.tooltip = @"Curve mapping: tap to add a point, pinch to zoom";
  {
    /* Luma histogram behind the curve, from the sample render. */
    CGFloat bins[64] = {0};
    const NSInteger w = 64;
    CGFloat max = 0.0;
    for (NSInteger i = 0; i < w; i++) {
      const CGFloat x = (CGFloat)i / (w - 1);
      /* A smooth stand-in built from the scope data's mean and range. */
      const CGFloat m = scope_data.meanLuma;
      bins[i] = exp(-pow((x - m) / 0.22, 2.0)) + 0.4 * exp(-pow((x - 0.15) / 0.08, 2.0));
      max = MAX(max, bins[i]);
    }
    for (NSInteger i = 0; i < w; i++) {
      bins[i] /= max;
    }
    [curve setHistogram:bins count:w];
  }
  UISegmentedControl *channel = segments(@[ @"C", @"R", @"G", @"B" ], 0);
  channel.accessibilityLabel = @"Curve channel";
  on_segment(channel, ^(NSInteger index) {
    curve.model = channels[index];
    curve.curveColor = index == 0 ? nil : [SKTheme axisColor:index - 1];
    static NSString *const names[4] = {@"Combined", @"Red", @"Green", @"Blue"};
    curve.accessibilityLabel = [NSString stringWithFormat:@"RGB Curves, %@", names[index]];
  });
  observe(curve, ^(UIControl *c, NSString *event) {
    SKCurveModel *m = curve.model;
    NSString *active = @"none";
    if (m.activeIndex >= 0) {
      const CGPoint p = m.points[m.activeIndex].location;
      active = [NSString stringWithFormat:@"%.3f, %.3f", p.x, p.y];
    }
    report(@"Curve (RGB Curves)",
           [NSString stringWithFormat:@"%lu points, active %@, f(0.5) = %.3f",
                                      (unsigned long)m.points.count,
                                      active,
                                      [m evaluate:0.5]],
           event);
  });
  curve.viewDidChange = ^(SKCurveView *v) {
    const CGRect r = v.model.viewRect;
    report(@"Curve view",
           [NSString stringWithFormat:@"x %.2f–%.2f, y %.2f–%.2f",
                                      CGRectGetMinX(r), CGRectGetMaxX(r), CGRectGetMinY(r),
                                      CGRectGetMaxY(r)],
           @"Zoom / pan");
  };

  SKCurveView *hue_curve = [[SKCurveView alloc] initWithKind:SKCurveKindMapping];
  hue_curve.showsHueBackground = YES;
  hue_curve.accessibilityLabel = @"Hue Correct";
  {
    NSMutableArray *pts = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
      [pts addObject:[SKCurvePoint pointWithLocation:CGPointMake(i * 0.25, i == 2 ? 0.7 : 0.5)
                                          handleType:SKCurveHandleAutoClamped]];
    }
    hue_curve.model.points = pts;
  }
  hue_curve.sampleX = 0.08;
  observe(hue_curve, ^(UIControl *c, NSString *event) {
    report(@"Curve (Hue Correct)",
           [NSString stringWithFormat:@"%lu points", (unsigned long)hue_curve.model.points.count],
           event);
  });

  SKCurveView *profile = [[SKCurveView alloc] initWithKind:SKCurveKindProfile];
  profile.accessibilityLabel = @"Custom Profile";
  profile.model.segments = 8;
  [profile.model applyPreset:SKCurveProfilePresetSupports];
  UISegmentedControl *preset = segments(
      @[ @"Line", @"Support Loops", @"Cornice", @"Crown", @"Steps" ], 1);
  on_segment(preset, ^(NSInteger index) {
    [profile.model applyPreset:(SKCurveProfilePreset)index];
    report(@"CurveProfile", [preset titleForSegmentAtIndex:index], @"Preset");
  });
  observe(profile, ^(UIControl *c, NSString *event) {
    report(@"CurveProfile (Bevel Custom Profile)",
           [NSString stringWithFormat:@"%lu points, %ld segments",
                                      (unsigned long)profile.model.points.count,
                                      (long)profile.model.segments],
           event);
  });
  SKCurveView *curve_animated = [[SKCurveView alloc] initWithKind:SKCurveKindMapping];
  curve_animated.propertyState = SKPropertyStateAnimated;
  curve_animated.accessibilityLabel = @"Falloff (animated)";
  SKCurveView *curve_disabled = [[SKCurveView alloc] initWithKind:SKCurveKindMapping];
  curve_disabled.enabled = NO;
  curve_disabled.accessibilityLabel = @"Falloff (disabled)";
  UIStackView *small_curves = stack(UILayoutConstraintAxisHorizontal,
                                    12.0,
                                    @[ captioned(hue_curve, @"Hue Correct (auto clamped)"),
                                       captioned(curve_animated, @"Animated"),
                                       captioned(curve_disabled, @"Disabled") ]);
  small_curves.distribution = UIStackViewDistributionFillEqually;
  small_curves.alignment = UIStackViewAlignmentTop;
  for (UIView *v in small_curves.arrangedSubviews) {
    ((UIStackView *)v).alignment = UIStackViewAlignmentFill;
  }
  [page addArrangedSubview:section(
                               @"Curve mapping (Curve)",
                               @"Tap empty space to add a point; drag points (Shift: fine, "
                               @"Ctrl: 0.125 grid); pinch to zoom, two fingers to pan; hold for "
                               @"Delete, Handle Type, Extend, Reset.",
                               stack(UILayoutConstraintAxisVertical,
                                     12.0,
                                     @[ channel, curve, small_curves ]))];
  [page addArrangedSubview:section(
                               @"Curve profile (CurveProfile)",
                               @"Bevel's custom profile: select a point to see its handles; "
                               @"free and aligned handles drag. Dots are the 8 segments.",
                               stack(UILayoutConstraintAxisVertical, 12.0, @[ preset, profile ]))];

  /* ------------------------------------------------------------------ */
  /* Scopes. */

  SKImageView *source = [[SKImageView alloc] initWithImage:render];
  source.cornerRadius = SKTheme.fieldCornerRadius;
  source.accessibilityLabel = @"Scope source render";
  [source.widthAnchor constraintEqualToConstant:200.0].active = YES;
  [source.heightAnchor constraintEqualToConstant:125.0].active = YES;
  SKHistogramView *histogram = [[SKHistogramView alloc] initWithFrame:CGRectZero];
  histogram.data = scope_data;
  histogram.mode = SKHistogramModeRGB;
  SKWaveformView *waveform = [[SKWaveformView alloc] initWithFrame:CGRectZero];
  waveform.data = scope_data;
  SKVectorscopeView *vectorscope = [[SKVectorscopeView alloc] initWithFrame:CGRectZero];
  vectorscope.data = scope_data;
  vectorscope.tooltip = @"Chroma of the image against the 75% color targets";
  square_size(vectorscope);
  for (SKControl *scope in @[ histogram, waveform ]) {
    observe(scope, ^(UIControl *c, NSString *event) {
      const BOOL is_hist = (c == histogram);
      report(is_hist ? @"Histogram" : @"Waveform",
             [NSString stringWithFormat:@"Scale %.2f",
                                        is_hist ? histogram.yScale : waveform.yScale],
             event);
    });
  }
  UISegmentedControl *hist_mode = segments(@[ @"Luma", @"RGB", @"R", @"G", @"B", @"A" ], 1);
  UISegmentedControl *hist_scale = segments(@[ @"Linear", @"Log", @"Lines" ], 0);
  on_segment(hist_mode, ^(NSInteger index) {
    histogram.mode = (SKHistogramMode)index;
  });
  on_segment(hist_scale, ^(NSInteger index) {
    histogram.logarithmic = (index == 1);
    histogram.showsLines = (index == 2);
  });
  UISegmentedControl *wave_mode = segments(@[ @"Luma", @"RGB Parade", @"YCbCr", @"RGB" ], 0);
  on_segment(wave_mode, ^(NSInteger index) {
    waveform.mode = (SKWaveformMode)index;
  });
  UISegmentedControl *vec_mode = segments(@[ @"RGB", @"Luma" ], 0);
  on_segment(vec_mode, ^(NSInteger index) {
    vectorscope.mode = (SKVectorscopeMode)index;
  });
  UISegmentedControl *source_pick = segments(@[ @"Warm", @"Shifted hues" ], 0);
  on_segment(source_pick, ^(NSInteger index) {
    UIImage *img = make_render(CGSizeMake(320, 200), index ? 0.45 : 0.0);
    source.image = img;
    SKScopeData *d = [SKScopeData dataWithImage:img.CGImage];
    histogram.data = d;
    waveform.data = d;
    vectorscope.data = d;
  });
  UIStackView *scope_top = stack(UILayoutConstraintAxisHorizontal,
                                 14.0,
                                 @[ captioned(source, @"Sample render (procedural)"),
                                    stack(UILayoutConstraintAxisVertical,
                                          8.0,
                                          @[ source_pick, vec_mode, vectorscope ]) ]);
  scope_top.alignment = UIStackViewAlignmentTop;
  [vectorscope.widthAnchor constraintEqualToConstant:220.0].active = YES;
  [page addArrangedSubview:section(
                               @"Scopes (Histogram, Waveform, Vectorscope)",
                               @"Drag up or down on the histogram or waveform to scale it. "
                               @"The vectorscope shows the 75% targets and the skin tone line.",
                               stack(UILayoutConstraintAxisVertical,
                                     10.0,
                                     @[ scope_top, hist_mode, hist_scale, histogram, wave_mode,
                                        waveform ]))];

  /* ------------------------------------------------------------------ */
  /* Image, render preview, track preview. */

  SKImageView *banner = [[SKImageView alloc] initWithImage:make_banner()];
  banner.cornerRadius = SKTheme.fieldCornerRadius;
  banner.accessibilityLabel = @"Splash image";
  [banner.heightAnchor constraintEqualToConstant:110.0].active = YES;
  [banner.widthAnchor constraintEqualToConstant:264.0].active = YES;

  SKRenderPreview *mat = [[SKRenderPreview alloc] initWithFrame:CGRectZero];
  mat.image = make_material_preview(0.02, 0.0);
  mat.accessibilityLabel = @"Material preview";
  SKRenderPreview *mat_rendering = [[SKRenderPreview alloc] initWithFrame:CGRectZero];
  mat_rendering.image = make_material_preview(0.55, 1.0);
  mat_rendering.rendering = YES;
  SKRenderPreview *mat_empty = [[SKRenderPreview alloc] initWithFrame:CGRectZero];
  mat_empty.showsCheckerboard = NO;

  SKTrackPreview *track = [[SKTrackPreview alloc] initWithFrame:CGRectZero];
  track.image = make_track_frame();
  track.markerPosition = CGPointMake(118.5, 86.0);
  track.patchSize = CGSizeMake(25, 25);
  track.accessibilityLabel = @"Track Preview, Track.001";
  square_size(track);
  SKTrackPreview *track_locked = [[SKTrackPreview alloc] initWithFrame:CGRectZero];
  track_locked.image = track.image;
  track_locked.markerPosition = CGPointMake(60.0, 40.0);
  track_locked.locked = YES;
  track_locked.markerDisabled = YES;
  square_size(track_locked);
  for (SKTrackPreview *t in @[ track, track_locked ]) {
    observe(t, ^(UIControl *c, NSString *event) {
      SKTrackPreview *tp = (SKTrackPreview *)c;
      report(@"TrackPreview",
             [NSString stringWithFormat:@"Marker %.2f, %.2f px",
                                        tp.markerPosition.x,
                                        tp.markerPosition.y],
             event);
    });
  }
  UIStackView *images = stack(UILayoutConstraintAxisHorizontal,
                              16.0,
                              @[ captioned(banner, @"Image (splash)"),
                                 captioned(mat, @"Extra: material preview"),
                                 captioned(mat_rendering, @"Rendering"),
                                 captioned(mat_empty, @"Empty") ]);
  images.alignment = UIStackViewAlignmentTop;
  UIStackView *tracks = stack(UILayoutConstraintAxisHorizontal,
                              16.0,
                              @[ captioned(track, @"Drag slides the marker (Shift 1/5)"),
                                 captioned(track_locked, @"Locked, disabled marker") ]);
  tracks.alignment = UIStackViewAlignmentTop;
  [page addArrangedSubview:section(@"Image (Image), render preview (Extra), track preview "
                                   @"(TrackPreview)",
                                   @"Display images, and a tracking marker's patch: the picture "
                                   @"follows the finger and the marker moves the other way.",
                                   stack(UILayoutConstraintAxisVertical,
                                         14.0,
                                         @[ images, tracks ]))];

  /* ------------------------------------------------------------------ */
  /* Preview tiles. */

  SKGDTileGrid *grid = [[SKGDTileGrid alloc] initWithFrame:CGRectZero];
  grid.onSelect = ^(NSString *name) {
    report(@"PreviewTile (grid cell)", name, @"Selected");
  };
  SKPreviewTile *tile_sel = [[SKPreviewTile alloc] initWithFrame:CGRectZero];
  tile_sel.title = @"Ocean Wave Displacement";
  tile_sel.image = make_render(CGSizeMake(160, 160), 0.5);
  tile_sel.selected = YES;
  tile_sel.dragItemsProvider = ^NSArray<UIDragItem *> *(SKPreviewTile *t) {
    NSItemProvider *p = [[NSItemProvider alloc] initWithObject:t.title ?: @""];
    return @[ [[UIDragItem alloc] initWithItemProvider:p] ];
  };
  SKPreviewTile *tile_plain = [[SKPreviewTile alloc] initWithFrame:CGRectZero];
  tile_plain.title = @"Studio Light";
  tile_plain.image = make_material_preview(0.12, 0.3);
  tile_plain.dragItemsProvider = tile_sel.dragItemsProvider;
  tile_plain.contextMenuProvider = ^UIMenu *(SKControl *c) {
    return [UIMenu menuWithTitle:@""
                        children:@[ [UIAction actionWithTitle:@"Open Blend File"
                                                        image:nil
                                                   identifier:nil
                                                      handler:^(UIAction *a){
                                                      }],
                                    [UIAction actionWithTitle:@"Mark as Asset"
                                                        image:nil
                                                   identifier:nil
                                                      handler:^(UIAction *a){
                                                      }] ]];
  };
  SKPreviewTile *tile_loading = [[SKPreviewTile alloc] initWithFrame:CGRectZero];
  tile_loading.title = @"Loading…";
  tile_loading.placeholderIcon = @"FILE_BLEND";
  tile_loading.loading = YES;
  SKPreviewTile *tile_disabled = [[SKPreviewTile alloc] initWithFrame:CGRectZero];
  tile_disabled.title = @"Missing Library";
  tile_disabled.enabled = NO;
  tile_disabled.placeholderIcon = @"LIBRARY_DATA_BROKEN";
  for (SKPreviewTile *t in @[ tile_sel, tile_plain, tile_loading, tile_disabled ]) {
    observe(t, ^(UIControl *c, NSString *event) {
      SKPreviewTile *tile = (SKPreviewTile *)c;
      if ([event isEqualToString:@"ValueChanged"]) {
        for (SKPreviewTile *other in @[ tile_sel, tile_plain, tile_loading ]) {
          if (other != tile) {
            other.selected = NO; /* The host keeps a grid's selection exclusive. */
          }
        }
      }
      report(@"PreviewTile", tile.title ?: @"", event);
    });
  }
  UIView *tiles_spacer = [[UIView alloc] init];
  [tiles_spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1
                                  forAxis:UILayoutConstraintAxisHorizontal];
  for (SKPreviewTile *t in @[ tile_sel, tile_plain, tile_loading, tile_disabled ]) {
    [t setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  }
  UIStackView *tiles = stack(UILayoutConstraintAxisHorizontal,
                             12.0,
                             @[ tile_sel, tile_plain, tile_loading, tile_disabled, tiles_spacer ]);
  tiles.alignment = UIStackViewAlignmentTop;
  [page addArrangedSubview:section(
                               @"Preview tile (PreviewTile)",
                               @"Asset grid with deferred thumbnails (a collection view of tile "
                               @"cells), and single tiles: selected (drag it out), with a menu, "
                               @"loading, disabled.",
                               stack(UILayoutConstraintAxisVertical, 12.0, @[ grid, tiles ]))];

  /* ------------------------------------------------------------------ */
  /* Node sockets. */

  struct {
    NSString *name;
    SKSocketType type;
    SKSocketShape shape;
    BOOL dashed;
  } const sockets[] = {
      {@"Geometry", SKSocketTypeGeometry, SKSocketShapeCircle, NO},
      {@"Selection (field)", SKSocketTypeBool, SKSocketShapeDiamondDot, YES},
      {@"Count", SKSocketTypeInt, SKSocketShapeCircle, NO},
      {@"Offset (field)", SKSocketTypeVector, SKSocketShapeDiamond, YES},
      {@"Rotation", SKSocketTypeRotation, SKSocketShapeCircle, NO},
      {@"Matrix", SKSocketTypeMatrix, SKSocketShapeSquare, NO},
      {@"Color", SKSocketTypeColor, SKSocketShapeCircleDot, NO},
      {@"Name", SKSocketTypeString, SKSocketShapeSquareDot, NO},
      {@"Density Grid", SKSocketTypeFloat, SKSocketShapeVolumeGrid, NO},
      {@"Values (list)", SKSocketTypeFloat, SKSocketShapeList, NO},
      {@"Bundle", SKSocketTypeBundle, SKSocketShapeLine, NO},
      {@"Material", SKSocketTypeMaterial, SKSocketShapeCircle, NO},
  };
  UIStackView *socket_rows = stack(UILayoutConstraintAxisVertical, 6.0, @[]);
  UIStackView *socket_row = nil;
  for (size_t i = 0; i < sizeof(sockets) / sizeof(sockets[0]); i++) {
    if (i % 4 == 0) {
      socket_row = stack(UILayoutConstraintAxisHorizontal, 12.0, @[]);
      socket_row.distribution = UIStackViewDistributionFillEqually;
      [socket_rows addArrangedSubview:socket_row];
    }
    SKNodeSocket *glyph = [SKNodeSocket socketWithType:sockets[i].type shape:sockets[i].shape];
    glyph.dashed = sockets[i].dashed;
    [glyph setContentHuggingPriority:UILayoutPriorityRequired
                             forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *cell = stack(UILayoutConstraintAxisHorizontal,
                              6.0,
                              @[ glyph, label(sockets[i].name, SKGDTextBody) ]);
    [socket_row addArrangedSubview:cell];
  }
  [page addArrangedSubview:section(@"Node socket (NodeSocket)",
                                   @"The socket glyph beside Geometry Nodes modifier inputs: "
                                   @"Blender's shapes and socket colors; dashed for fields. "
                                   @"Decorative, hidden from VoiceOver.",
                                   socket_rows)];

  return page;
}

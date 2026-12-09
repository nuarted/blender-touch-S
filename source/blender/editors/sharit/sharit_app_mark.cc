/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The S on SHARiT's app menu, as the user drew it (2026-11-19): the S mark's silhouette filled
 * with the logo's orange gradient, a darker outline, and a darker line tracing the S. Drawn with
 * Core Graphics at the size it is shown, so its edges stay sharp.
 *
 * Coordinates are on a 256 x 256 artboard, y down, measured from the user's 256 px drawing; the
 * shape is symmetric under a half turn about the centre (128, 128).
 */

#include <initializer_list>

#include <CoreGraphics/CoreGraphics.h>

#include "ED_sharit_mark.hh"

namespace blender::ed::sharit {

/* The logo's gradient (#FBB03B at the top to #EC7A12 at the bottom), and the outline's: the same
 * colours at 58 %, as in the user's drawing. */
static const CGFloat fill_top[4] = {0xFB / 255.0, 0xB0 / 255.0, 0x3B / 255.0, 1.0};
static const CGFloat fill_bottom[4] = {0xEC / 255.0, 0x7A / 255.0, 0x12 / 255.0, 1.0};
static constexpr CGFloat dark = 0.58;

static constexpr CGFloat apex_y = 9.4;     /* Top tip; the bottom tip mirrors it. */
static constexpr CGFloat side_l = 64.75;   /* Left side; the right side mirrors it. */
static constexpr CGFloat shoulder_y = 59.9; /* Where the top edges meet the sides. */
static constexpr CGFloat notch_y0 = 113.3;  /* The waist notch starts... */
static constexpr CGFloat notch_x = 83.2;    /* ...goes in to here at y = 128... */
static constexpr CGFloat outline_w = 6.2;   /* Outline, inside the silhouette. */
static constexpr CGFloat line_w = 6.4;      /* The line tracing the S. */
static constexpr CGFloat corner_r = 3.6;    /* The S mark's rounded outer corners. */

static CGPoint half_turn(CGPoint p)
{
  return CGPointMake(256.0 - p.x, 256.0 - p.y);
}

static CGPathRef silhouette_path()
{
  const CGFloat r = 256.0 - side_l;
  const CGPoint pts[12] = {
      {128.0, apex_y},
      {r, shoulder_y},
      {r, notch_y0},
      {256.0 - notch_x, 128.0},
      {r, 256.0 - notch_y0},
      {r, 256.0 - shoulder_y},
      {128.0, 256.0 - apex_y},
      {side_l, 256.0 - shoulder_y},
      {side_l, 256.0 - notch_y0},
      {notch_x, 128.0},
      {side_l, notch_y0},
      {side_l, shoulder_y},
  };
  CGMutablePathRef path = CGPathCreateMutable();
  /* Start halfway along the last edge so every corner gets its rounding. */
  CGPathMoveToPoint(path,
                    nullptr,
                    (pts[11].x + pts[0].x) / 2.0,
                    (pts[11].y + pts[0].y) / 2.0);
  for (int i = 0; i < 12; i++) {
    const CGPoint c = pts[i];
    const CGPoint n = pts[(i + 1) % 12];
    /* The notch tips are inner corners: rounded less. */
    const CGFloat radius = (i == 3 || i == 9) ? 1.5 : corner_r;
    CGPathAddArcToPoint(path, nullptr, c.x, c.y, n.x, n.y, radius);
  }
  CGPathCloseSubpath(path);
  return path;
}

/** The line tracing the S: down the upper stem, then to the right notch; and its half turn. */
static CGPathRef line_path()
{
  /* It ends at the notch's tip, where its round end falls inside the outline. */
  const CGPoint upper[3] = {{128.0, 66.0}, {128.0, 100.0}, {256.0 - notch_x, 128.0}};
  CGMutablePathRef path = CGPathCreateMutable();
  CGPathAddLines(path, nullptr, upper, 3);
  const CGPoint lower[3] = {half_turn(upper[0]), half_turn(upper[1]), half_turn(upper[2])};
  CGPathAddLines(path, nullptr, lower, 3);
  return path;
}

static void fill_gradient(CGContextRef ctx, CGColorSpaceRef cs, const CGFloat scale)
{
  const CGFloat comps[8] = {fill_top[0] * scale,
                            fill_top[1] * scale,
                            fill_top[2] * scale,
                            1.0,
                            fill_bottom[0] * scale,
                            fill_bottom[1] * scale,
                            fill_bottom[2] * scale,
                            1.0};
  const CGFloat locs[2] = {0.0, 1.0};
  CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
  CGContextDrawLinearGradient(ctx,
                              g,
                              CGPointMake(0, apex_y),
                              CGPointMake(0, 256.0 - apex_y),
                              kCGGradientDrawsBeforeStartLocation |
                                  kCGGradientDrawsAfterEndLocation);
  CGGradientRelease(g);
}

void app_mark_render(const int size, uint8_t *rgba)
{
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(
      rgba, size, size, 8, size_t(size) * 4, cs, uint32_t(kCGImageAlphaPremultipliedLast));
  CGContextClearRect(ctx, CGRectMake(0, 0, size, size));
  CGContextSetShouldAntialias(ctx, true);
  /* Artboard y down onto the bitmap. The bitmap's first row is its top; with no flip here the
   * artboard's top lands in the last row, which is what bottom-row-first drawing wants. */
  CGContextScaleCTM(ctx, size / 256.0, size / 256.0);

  CGPathRef silhouette = silhouette_path();
  CGPathRef line = line_path();

  /* The fill. */
  CGContextSaveGState(ctx);
  CGContextAddPath(ctx, silhouette);
  CGContextClip(ctx);
  fill_gradient(ctx, cs, 1.0);
  CGContextRestoreGState(ctx);

  /* The outline (the inner half of a stroke twice as wide) and the line, in the darker gradient,
   * both kept inside the silhouette. */
  CGPathRef ring = CGPathCreateCopyByStrokingPath(
      silhouette, nullptr, outline_w * 2.0, kCGLineCapButt, kCGLineJoinRound, 10.0);
  CGPathRef stroke = CGPathCreateCopyByStrokingPath(
      line, nullptr, line_w, kCGLineCapRound, kCGLineJoinRound, 10.0);
  for (CGPathRef ink : {ring, stroke}) {
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, silhouette);
    CGContextClip(ctx);
    CGContextAddPath(ctx, ink);
    CGContextClip(ctx);
    fill_gradient(ctx, cs, dark);
    CGContextRestoreGState(ctx);
  }

  CGPathRelease(ring);
  CGPathRelease(stroke);
  CGPathRelease(line);
  CGPathRelease(silhouette);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
}

}  // namespace blender::ed::sharit

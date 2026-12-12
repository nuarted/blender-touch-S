/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The S on -=S=-'s app menu: the mark as made official 2026-12-09 (the rounded S, solid
 * #FFB02B), drawn with Core Graphics at the size it is shown, so its edges stay sharp.
 *
 * The geometry is the mark's own (the numbers of `release/ios/branding/s_mark.svg`): two
 * strokes of one width with round ends, each a circle for its loop, a larger arc that runs into
 * the middle, a rounded corner and a straight stem. The lower stroke is the upper one turned
 * half a turn about the centre. Units are the mark's, y down, centre at 0.
 */

#include <cmath>

#include <CoreGraphics/CoreGraphics.h>

#include "ED_sharit_mark.hh"

namespace blender::ed::sharit {

/* The interface's yellow (SKTheme menuHighlightContent). */
static const CGFloat mark_yellow[4] = {1.0, 0xB0 / 255.0, 0x2B / 255.0, 1.0};

static constexpr CGFloat line_w = 58.0;   /* Stroke width. */
static constexpr CGFloat loop_r = 305.0;  /* Loop radius (centre line). */
static constexpr CGFloat loop_cy = 258.0; /* Loop centre, above the middle. */
static constexpr CGFloat loop_cx = 20.0;  /* Loop centre, left of the stem. */
static constexpr CGFloat stem_end = 340.0;
static constexpr CGFloat corner_r = 64.0;        /* The corner where the arc meets the stem. */
static constexpr CGFloat bend_r = 500.0;         /* The arc from the loop into the stem. */
static constexpr CGFloat hand_over = 150.0;      /* Degrees: where the loop hands over to it. */
static constexpr CGFloat loop_end = 6.832388980; /* Radians: the loop's open end (by the gap). */
static constexpr CGFloat mark_h = 1184.111539;   /* Height of the whole mark. */
/* On the 256 x 256 artboard the menu has always used: the mark's height there. */
static constexpr CGFloat artboard_h = 237.2;

static CGMutablePathRef upper_stroke()
{
  const CGFloat th_l = hand_over * M_PI / 180.0;
  const CGPoint c = CGPointMake(-loop_cx, -loop_cy);
  const CGPoint l = CGPointMake(c.x + loop_r * std::cos(th_l), c.y + loop_r * std::sin(th_l));
  const CGPoint c2 = CGPointMake(l.x - bend_r * std::cos(th_l), l.y - bend_r * std::sin(th_l));
  /* The corner's circle: touches the stem (x = 0) and lies outside the big arc. */
  const CGFloat dx = -corner_r - c2.x;
  const CGFloat dy = std::sqrt((bend_r + corner_r) * (bend_r + corner_r) - dx * dx);
  const CGPoint f = CGPointMake(-corner_r, c2.y + dy);
  const CGFloat ang_t2 = std::atan2(f.y - c2.y, f.x - c2.x);
  const CGFloat ang_ft2 = std::atan2(c2.y - f.y, c2.x - f.x);

  CGMutablePathRef p = CGPathCreateMutable();
  CGPathMoveToPoint(p, nullptr, 0.0, stem_end);
  CGPathAddLineToPoint(p, nullptr, 0.0, f.y);
  CGPathAddArc(p, nullptr, f.x, f.y, corner_r, 0.0, ang_ft2, true);
  CGPathAddArc(p, nullptr, c2.x, c2.y, bend_r, ang_t2, th_l, false);
  CGPathAddArc(p, nullptr, c.x, c.y, loop_r, th_l, loop_end, false);
  return p;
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
  CGContextTranslateCTM(ctx, 128.0, 128.0);
  const CGFloat k = artboard_h / mark_h;
  CGContextScaleCTM(ctx, k, k);

  CGMutablePathRef upper = upper_stroke();
  const CGAffineTransform half_turn = CGAffineTransformMakeScale(-1.0, -1.0);
  CGMutablePathRef both = CGPathCreateMutableCopy(upper);
  CGPathAddPath(both, &half_turn, upper);

  CGContextSetStrokeColorSpace(ctx, cs);
  CGContextSetStrokeColor(ctx, mark_yellow);
  CGContextSetLineWidth(ctx, line_w);
  CGContextSetLineCap(ctx, kCGLineCapRound);
  CGContextSetLineJoin(ctx, kCGLineJoinRound);
  CGContextAddPath(ctx, both);
  CGContextStrokePath(ctx);

  CGPathRelease(both);
  CGPathRelease(upper);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
}

}  // namespace blender::ed::sharit

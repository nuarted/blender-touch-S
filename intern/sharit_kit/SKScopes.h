/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Scopes (interface_drawing.md section 4 kinds 7–9): histogram (`draw_but_HISTOGRAM`), waveform
 * (`draw_but_WAVEFORM`) and vectorscope (`draw_but_VECTORSCOPE`), built from an image the host
 * gives (a `CGImage` or a raw RGBA8 buffer). The image is downsampled once into #SKScopeData,
 * which the three views share.
 *
 * Values are the display sRGB of the image as given (Blender's scopes read the display-referred
 * buffer; color management is the host's job).
 *
 * Touch: a vertical drag on the histogram or waveform scales it (Blender's `ymax` and
 * `wavefrm_yfac`), with pick-up, drop and limit haptics; the vectorscope is display only.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/** A downsampled copy of an image and its statistics. Immutable; build a new one per frame. */
@interface SKScopeData : NSObject

/** Longest side of the downsampled copy (default 256). Blender-size images will move to Metal
 * later; until then the scopes draw from this many samples. */
@property(class, nonatomic) NSInteger maximumSampleSide;

+ (nullable instancetype)dataWithImage:(CGImageRef)image;
/** Straight (not premultiplied) RGBA8, rows top to bottom. */
+ (nullable instancetype)dataWithRGBA:(const uint8_t *)pixels
                                width:(NSInteger)width
                               height:(NSInteger)height
                          bytesPerRow:(NSInteger)bytes_per_row;

@property(nonatomic, readonly) NSInteger sampleWidth, sampleHeight;
/** Statistics (0–1) for VoiceOver summaries and hosts. */
@property(nonatomic, readonly) CGFloat meanLuma, minLuma, maxLuma;
@property(nonatomic, readonly) CGFloat clippedShadows, clippedHighlights; /* Fraction of pixels. */
@property(nonatomic, readonly) CGFloat meanSaturation;
/** Hue (0–1) carrying the most chroma, or -1 for a grey image. */
@property(nonatomic, readonly) CGFloat dominantHue;

@end

/* -------------------------------------------------------------------- */
/* Histogram. */

/** Blender's `HISTO_MODE_*` (same values). */
typedef NS_ENUM(NSInteger, SKHistogramMode) {
  SKHistogramModeLuma = 0,
  SKHistogramModeRGB = 1,
  SKHistogramModeR = 2,
  SKHistogramModeG = 3,
  SKHistogramModeB = 4,
  SKHistogramModeAlpha = 5,
};

@interface SKHistogramView : SKControl
@property(nonatomic, nullable, strong) SKScopeData *data;
@property(nonatomic) SKHistogramMode mode;
/** Blender's "Show Line" (`HISTO_FLAG_LINE`): outlines instead of filled areas. */
@property(nonatomic) BOOL showsLines;
/** Log scale for the counts. */
@property(nonatomic) BOOL logarithmic;
/** Blender's `ymax`: height multiplier, 0.1–100 (default 1); a vertical drag changes it. */
@property(nonatomic) CGFloat yScale;
@end

/* -------------------------------------------------------------------- */
/* Waveform. */

typedef NS_ENUM(NSInteger, SKWaveformMode) {
  SKWaveformModeLuma = 0,
  SKWaveformModeRGBParade = 1,
  SKWaveformModeYCbCrParade = 2, /* Rec. 709. */
  SKWaveformModeRGB = 3,         /* The three channels overlaid. */
};

@interface SKWaveformView : SKControl
@property(nonatomic, nullable, strong) SKScopeData *data;
@property(nonatomic) SKWaveformMode mode;
/** Blender's `wavefrm_alpha`: point opacity (default 0.3). */
@property(nonatomic) CGFloat pointAlpha;
/** Blender's `wavefrm_yfac`: 0.5–2 (default 1); a vertical drag changes it. */
@property(nonatomic) CGFloat yScale;
@end

/* -------------------------------------------------------------------- */
/* Vectorscope. */

/** Blender's `SCOPES_VECSCOPE_*`. */
typedef NS_ENUM(NSInteger, SKVectorscopeMode) {
  SKVectorscopeModeRGB = 0,  /* Points in their own color. */
  SKVectorscopeModeLuma = 1, /* White points over a hue-tinted disc. */
};

/** Display only (Blender's vectorscope has no input), so a plain view. */
@interface SKVectorscopeView : UIView
@property(nonatomic, nullable, strong) SKScopeData *data;
@property(nonatomic) SKVectorscopeMode mode;
/** Blender's `vecscope_alpha` (default 0.3). */
@property(nonatomic) CGFloat pointAlpha;
@property(nonatomic, nullable, copy) NSString *tooltip;
@end

NS_ASSUME_NONNULL_END

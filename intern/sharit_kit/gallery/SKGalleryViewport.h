/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * A moving stand-in for Blender's 3D view behind the gallery's glass: Blender's grey gradient,
 * a grid floor and a few shaded objects with an orbiting camera, drawn with Metal at the
 * display's rate. It measures what the glass on top costs: frame-to-frame present intervals and
 * missed frames (the system composites the glass, so its cost shows as late presents, not in
 * this view's own GPU time, which is reported separately).
 */

#pragma once

#import <MetalKit/MetalKit.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKViewportLook) {
  SKViewportLookDark = 0,   /* Blender's default grey gradient. */
  SKViewportLookBright = 1, /* A bright scene, to judge clear glass and its dimming. */
};

@interface SKGalleryViewport : MTKView

- (instancetype)initWithFrame:(CGRect)frame;

@property(nonatomic) SKViewportLook look;
@property(nonatomic, getter=isMoving) BOOL moving; /* Default YES. */
/** Heavier fragment work (more objects, soft shadows), to load the GPU like a real scene. */
@property(nonatomic) BOOL heavy;

/** Rolling statistics over the last 2 s. */
@property(nonatomic, readonly) double averagePresentIntervalMs;
@property(nonatomic, readonly) double worstPresentIntervalMs;
@property(nonatomic, readonly) double averageGPUTimeMs;
/** Presents later than 1.5 × the display interval, since the last reset. */
@property(nonatomic, readonly) NSUInteger missedFrames;
@property(nonatomic, readonly) NSUInteger presentedFrames;
- (void)resetStatistics;

@end

NS_ASSUME_NONNULL_END

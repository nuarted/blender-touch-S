/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Curve mapping (`Curve`) and curve profile (`CurveProfile`), interface_drawing.md section 4
 * kinds 5 and 6: one shared canvas (`draw_but_CURVE`, `draw_but_CURVEPROFILE`) over a small model
 * a host binds to a `CurveMap` or a `CurveProfile`.
 *
 * Curve math: Blender's own. Handles are `calchandle_curvemap` ported (auto, auto clamped,
 * vector; end handles pointing at their neighbor's handle), segments are cubic Béziers sampled
 * 32 times each as `curvemap_make_table` does, and the mapping is read off that polyline with
 * Blender's horizontal or extrapolated extension. Profiles add free and aligned handles; their
 * auto handles use the same formula (Blender's `BKE_nurb_handle_calc` gives the same tangent
 * direction; its handle lengths can differ slightly).
 *
 * Touch: tap empty space adds a point there (Blender's Ctrl+click; a profile inserts it into the
 * nearest segment); touch a point to select it (Shift adds to the selection) and drag to move
 * every selected point (Shift: 0.05×; Ctrl: snap to the 0.125 grid with an alignment haptic);
 * drag a free or aligned handle of a selected profile point; drag empty space with one finger or
 * two to pan, pinch to zoom (the view stays inside the clipping rectangle while clipping is on).
 * Hold opens the menu: on a point, Delete and Handle Type; elsewhere Reset View, Extend (mapping),
 * Presets and Reverse (profile), Reset Curve.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SKCurveKind) {
  SKCurveKindMapping = 0, /* `CurveMapping`: y as a function of x, points sorted by x. */
  SKCurveKindProfile = 1, /* `CurveProfile`: a path from (1, 0) to (0, 1). */
};

typedef NS_ENUM(NSInteger, SKCurveHandleType) {
  SKCurveHandleAuto = 0,        /* `HD_AUTO` */
  SKCurveHandleAutoClamped = 1, /* `HD_AUTO_ANIM` (mapping only: no overshoot at extremes). */
  SKCurveHandleVector = 2,      /* `HD_VECT` */
  SKCurveHandleFree = 3,        /* `HD_FREE` (profile only). */
  SKCurveHandleAligned = 4,     /* `HD_ALIGN` (profile only). */
};

typedef NS_ENUM(NSInteger, SKCurveExtend) {
  SKCurveExtendHorizontal = 0,   /* Blender's default. */
  SKCurveExtendExtrapolated = 1, /* `CUMA_EXTEND_EXTRAPOLATE` */
};

/** Blender's `PROF_PRESET_*` (same values). */
typedef NS_ENUM(NSInteger, SKCurveProfilePreset) {
  SKCurveProfilePresetLine = 0,
  SKCurveProfilePresetSupports = 1,
  SKCurveProfilePresetCornice = 2,
  SKCurveProfilePresetCrown = 3,
  SKCurveProfilePresetSteps = 4,
};

/** One control point (immutable; the model replaces points when they change). */
@interface SKCurvePoint : NSObject
+ (instancetype)pointWithLocation:(CGPoint)location handleType:(SKCurveHandleType)type;
/** A point as a host reads it from Blender's data: its stored handles (free and aligned profile
 * handles; ignored for the others), its selection, and a host's tag for it. */
+ (instancetype)pointWithLocation:(CGPoint)location
                       handleType:(SKCurveHandleType)type
                          handle1:(CGPoint)handle1
                          handle2:(CGPoint)handle2
                         selected:(BOOL)selected
                              tag:(NSInteger)tag;
@property(nonatomic, readonly) CGPoint location;
@property(nonatomic, readonly) SKCurveHandleType handleType;
@property(nonatomic, readonly, getter=isSelected) BOOL selected;
/** Profile handles (absolute curve coordinates). Stored for free and aligned handles, computed
 * for the others (read them from #SKCurveModel handlesForPointAtIndex:). */
@property(nonatomic, readonly) CGPoint handle1, handle2;
/** The host's tag (which of its points this one is): kept by every edit of the point (move,
 * select, handle type, reverse); -1 for a point the model made (insert, preset, reset). */
@property(nonatomic, readonly) NSInteger tag;
@end

/** Posted (object: the model) after any change of points or settings. */
extern NSNotificationName const SKCurveModelDidChangeNotification;

@interface SKCurveModel : NSObject

/** Mapping: (0, 0) to (1, 1). Profile: the Line preset. */
- (instancetype)initWithKind:(SKCurveKind)kind;
@property(nonatomic, readonly) SKCurveKind kind;

@property(nonatomic, copy) NSArray<SKCurvePoint *> *points;
/** The active point (Blender's `CUMA_ACTIVE` / `PROF_ACTIVE`), -1 for none. */
@property(nonatomic) NSInteger activeIndex;

/** Clipping (`CUMA_DO_CLIP`, `PROF_USE_CLIP`) and its rectangle (`clipr`, default 0–1). */
@property(nonatomic) BOOL clipping;
@property(nonatomic) CGRect clipRect;
/** The visible region in curve space (`curr` / `view_rect`). Changing it posts no notification;
 * the view reports it through its `viewDidChange` block. */
@property(nonatomic) CGRect viewRect;
/** Mapping only. */
@property(nonatomic) SKCurveExtend extend;
/** Profile only: the preset Reset Curve rebuilds, and the bevel segment count (sample dots;
 * also the point count of the Supports and Steps presets, as Blender). */
@property(nonatomic) SKCurveProfilePreset preset;
@property(nonatomic) NSInteger segments;

/** Inserts a point (mapping: at the location; profile: into the nearest segment), selects only
 * it and makes it active. Returns its index. */
- (NSInteger)insertPointAt:(CGPoint)location;
/** Removes a point; a mapping keeps two points, a profile keeps its two end points. */
- (BOOL)canRemovePointAtIndex:(NSInteger)index;
- (BOOL)removePointAtIndex:(NSInteger)index;
- (void)removeSelectedPoints;
/** Moves a point (clipped while clipping is on; a mapping re-sorts). Returns its new index. */
- (NSInteger)movePointAtIndex:(NSInteger)index to:(CGPoint)location;
/** Moves a profile handle (1 or 2) of a free or aligned point; aligned keeps the other handle
 * opposite. */
- (void)moveHandle:(int)which ofPointAtIndex:(NSInteger)index to:(CGPoint)location;
- (void)setSelected:(BOOL)selected forPointAtIndex:(NSInteger)index;
- (void)selectOnly:(NSInteger)index;
/** Sets the handle type of every selected point. */
- (void)setHandleTypeOfSelection:(SKCurveHandleType)type;
/** Blender's `remove doubles` after a drag. */
- (void)removeDoubles;

- (void)resetCurve;
- (void)resetView;
/** Profile: rebuilds the points from `preset` (and `segments`). */
- (void)applyPreset:(SKCurveProfilePreset)preset;
/** Profile: Blender's Reverse Path (mirror across the diagonal). */
- (void)reversePath;

/** Mapping: y for x (Blender's table lookup with extension). */
- (CGFloat)evaluate:(CGFloat)x;
/** The evaluated curve as a polyline in curve space (32 samples per segment). */
- (NSArray<NSValue *> *)polyline;
/** Handles of a point as drawn and evaluated (computed for auto and vector). */
- (void)handlesForPointAtIndex:(NSInteger)index
                       handle1:(CGPoint *)r_h1
                       handle2:(CGPoint *)r_h2;

@end

@interface SKCurveView : SKControl

- (instancetype)initWithKind:(SKCurveKind)kind;
@property(nonatomic, strong) SKCurveModel *model;

/** Curve line color (RGB curves tint the R, G, B channels); nil uses the label color. */
@property(nonatomic, nullable, copy) UIColor *curveColor;
/** Histogram behind the curve: `count` bin heights 0–1 over x 0–1 (nil clears). */
- (void)setHistogram:(nullable const CGFloat *)bins count:(NSInteger)count;
/** Hue Correct's background (`GRAD_H` in Blender): a hue strip with a 1/6 grid. */
@property(nonatomic) BOOL showsHueBackground;
/** Blender's sample line (`CUMA_DRAW_SAMPLE`), NAN for none (default). */
@property(nonatomic) CGFloat sampleX;

/** Called when pinch or pan changes `model.viewRect`. */
@property(nonatomic, nullable, copy) void (^viewDidChange)(SKCurveView *view);
/** Zoom about the center, as Blender's zoom buttons (factor > 1 zooms in). */
- (void)zoomBy:(CGFloat)factor;

/** The canvas's own menu items at a point, for merging into a host's #contextMenuProvider. */
- (NSArray<UIMenuElement *> *)curveMenuElementsAtPoint:(CGPoint)point;

@end

NS_ASSUME_NONNULL_END

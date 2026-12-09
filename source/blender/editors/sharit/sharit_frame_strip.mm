/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native frame strip of a canvas: see `sharit_frame_strip.hh`.
 *
 * The look (Apple's interface guidelines, a media scrubber over a picture): one thin track in a
 * clear-glass capsule along the canvas's bottom. On the track, the cached frames in the system
 * tint; under it a thinner lane of marks (the active track's markers in yellow, brighter where one
 * is a keyframe or the frame's own, the solve's failed frames in red and its two keyframes in
 * green, a mask's shape keys in orange). The current frame is a thumb across the track with its number in a small capsule above
 * it. The whole view takes touches (44 points high); VoiceOver reads it as an adjustable value.
 *
 * The ruler form: no track; the frame numbers of the editor's view as ticks along the capsule,
 * each where the view has that frame across the canvas (the strip's superview), the current
 * frame a thin thumb at its place with its number above.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>

#import "SKGlass.h"

#include "sharit_frame_strip.hh"

using blender::ed::sharit::canvas::FrameStrip;
using blender::ed::sharit::canvas::FrameStripKind;
using blender::ed::sharit::canvas::FrameStripMarker;
using blender::ed::sharit::canvas::FrameStripRange;

static const CGFloat kTouchHeight = 44.0;
static const CGFloat kSideInset = 16.0;   /* The glass capsule's distance from the view's sides. */
static const CGFloat kTrackInset = 14.0;  /* The track's distance from the capsule's ends. */
static const CGFloat kCapsuleHeight = 22.0;
static const CGFloat kCapsuleBottom = 8.0;
static const CGFloat kTrackHeight = 5.0;
static const CGFloat kMarkHeight = 3.0;
static const CGFloat kThumbHeight = 16.0;

/** The lanes and the thumb, drawn inside the glass capsule. */
@interface SHFrameStripLanes : UIView {
 @public
  FrameStrip _strip;
  /* The ruler form: the canvas view (the strip's superview), whose width the view's frames span. */
  __weak UIView *_canvas;
  /* A drag from a mark, until Blender has the move: which marks go along (Blender's: the selected
   * ones when the mark taken is selected, else that one alone) and by how many frames. */
  std::vector<bool> _moving;
  int _movingFrames;
}
- (double)timeAtX:(CGFloat)x;
- (CGFloat)xOfTime:(double)time;
- (double)markerTime:(int)index;
- (CGFloat)xOfFrame:(int)frame;
- (CGFloat)trackWidth;
- (int)frameCount;
@end

@implementation SHFrameStripLanes

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}

- (CGFloat)trackWidth
{
  return MAX(self.bounds.size.width - 2.0 * kTrackInset, 1.0);
}

- (int)frameCount
{
  return std::max(_strip.efra - _strip.sfra + 1, 1);
}

/** The ruler form: where a place in time (frames, not whole) lies along the lanes: where the
 * editor's view has it across the canvas. */
- (CGFloat)xOfTime:(double)time
{
  UIView *canvas = _canvas;
  const CGFloat width = canvas ? canvas.bounds.size.width : self.bounds.size.width;
  const CGFloat origin = canvas ? [self convertPoint:CGPointZero toView:canvas].x : 0.0;
  const double span = double(_strip.view_to) - double(_strip.view_from);
  return CGFloat((time - double(_strip.view_from)) / span) * width - origin;
}

/** The ruler form: the time at `x` along the lanes. */
- (double)timeAtX:(CGFloat)x
{
  UIView *canvas = _canvas;
  const CGFloat width = canvas ? canvas.bounds.size.width : self.bounds.size.width;
  const CGFloat origin = canvas ? [self convertPoint:CGPointZero toView:canvas].x : 0.0;
  const double span = double(_strip.view_to) - double(_strip.view_from);
  return double(_strip.view_from) + double((x + origin) / MAX(width, 1.0)) * span;
}

/** The left edge of `frame` on the track (the ruler form: of the frame's cell, half a frame
 * before its place on the axis, so a frame's middle is its place). */
- (CGFloat)xOfFrame:(int)frame
{
  if (_strip.is_ruler()) {
    return [self xOfTime:double(frame) - 0.5];
  }
  return kTrackInset + CGFloat(frame - _strip.sfra) / CGFloat([self frameCount]) * [self trackWidth];
}

/** The ruler form's ticks: the frame numbers (or seconds) of the view, at least 56 points apart,
 * in steps of 1, 2 or 5 times a power of ten. */
- (void)drawTicks
{
  const double per_pt = (double(_strip.view_to) - double(_strip.view_from)) /
                        MAX(double(_canvas ? _canvas.bounds.size.width : self.bounds.size.width), 1.0);
  const double unit = (_strip.seconds && _strip.fps > 0.0f) ? double(_strip.fps) : 1.0;
  /* The step between numbers, in frames or seconds: the least that keeps them 56 points apart,
   * rounded up to 1, 2 or 5 times a power of ten (whole frames at least). */
  const double least = MAX(56.0 * per_pt / unit, _strip.seconds ? 1e-6 : 1.0);
  const double base = std::pow(10.0, std::floor(std::log10(least)));
  double step = base * 10.0;
  for (const double mult : {1.0, 2.0, 5.0}) {
    if (base * mult >= least) {
      step = base * mult;
      break;
    }
  }
  const double first = [self timeAtX:0.0] / unit, last = [self timeAtX:self.bounds.size.width] / unit;
  NSDictionary *attributes = @{
    NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium],
    NSForegroundColorAttributeName : UIColor.secondaryLabelColor,
  };
  const CGFloat height = self.bounds.size.height;
  [[UIColor.labelColor colorWithAlphaComponent:0.35] setFill];
  for (double tick = std::ceil(first / step) * step; tick <= last; tick += step) {
    const CGFloat x = [self xOfTime:tick * unit];
    NSString *text = _strip.seconds ? [NSString stringWithFormat:@"%gs", tick] :
                                      [NSString stringWithFormat:@"%.0f", tick];
    const CGSize size = [text sizeWithAttributes:attributes];
    if (x - size.width * 0.5 < 6.0 || x + size.width * 0.5 > self.bounds.size.width - 6.0) {
      continue; /* (Not across the capsule's round ends.) */
    }
    UIRectFill(CGRectMake(x - 0.5, 0.0, 1.0, 3.0));
    UIRectFill(CGRectMake(x - 0.5, height - 3.0, 1.0, 3.0));
    [text drawAtPoint:CGPointMake(x - size.width * 0.5, (height - size.height) * 0.5)
        withAttributes:attributes];
  }
}

/** The ruler form: the frame mark `index` shows at (moved along while a drag from a mark goes). */
- (double)markerTime:(int)index
{
  const bool moving = index < int(_moving.size()) && _moving[index];
  return double(_strip.markers[index].frame + (moving ? _movingFrames : 0));
}

/** Blender's markers: a small triangle pointing down from the capsule's top at each one's frame
 * (as Blender's own marker row draws them), the selected ones in the label colour and larger,
 * the others in the secondary colour. (No names: the capsule's middle holds the frame numbers.) */
- (void)drawMarkers
{
  for (int pass = 0; pass < 2; pass++) {
    /* (The selected ones last, over the others.) */
    for (int i = 0; i < int(_strip.markers.size()); i++) {
      const FrameStripMarker &marker = _strip.markers[i];
      if (marker.selected != (pass == 1)) {
        continue;
      }
      const CGFloat x = [self xOfTime:[self markerTime:i]];
      if (x < 2.0 || x > self.bounds.size.width - 2.0) {
        continue;
      }
      const CGFloat half = marker.selected ? 5.0 : 4.0;
      UIBezierPath *triangle = [UIBezierPath bezierPath];
      [triangle moveToPoint:CGPointMake(x - half, 0.0)];
      [triangle addLineToPoint:CGPointMake(x + half, 0.0)];
      [triangle addLineToPoint:CGPointMake(x, half * 1.4)];
      [triangle closePath];
      [(marker.selected ? UIColor.labelColor : UIColor.secondaryLabelColor) setFill];
      [triangle fill];
    }
  }
}

- (void)drawRect:(CGRect)rect
{
  const CGFloat mid = CGRectGetMidY(self.bounds);
  const bool ruler = _strip.is_ruler();
  const CGRect track = ruler ? CGRectMake(0.0, 2.0, self.bounds.size.width, 3.0) :
                               CGRectMake(kTrackInset,
                                          mid - kTrackHeight * 0.5 - 1.0,
                                          [self trackWidth],
                                          kTrackHeight);
  if (ruler) {
    [self drawTicks];
  }
  else {
    [[UIColor.labelColor colorWithAlphaComponent:0.18] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:track cornerRadius:kTrackHeight * 0.5] fill];
  }

  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  [[UIBezierPath bezierPathWithRoundedRect:track cornerRadius:kTrackHeight * 0.5] addClip];
  for (const FrameStripRange &range : _strip.ranges) {
    if (range.kind != FrameStripKind::Cached) {
      continue;
    }
    const CGFloat x0 = [self xOfFrame:range.from], x1 = [self xOfFrame:range.to + 1];
    [[UIColor.systemBlueColor colorWithAlphaComponent:0.75] setFill];
    UIRectFill(CGRectMake(x0, track.origin.y, MAX(x1 - x0, 1.0), track.size.height));
  }
  CGContextRestoreGState(ctx);

  const CGFloat marks_y = ruler ? self.bounds.size.height - 5.0 : CGRectGetMaxY(track) + 1.5;
  for (const FrameStripRange &range : _strip.ranges) {
    UIColor *color = nil;
    switch (range.kind) {
      case FrameStripKind::Cached:
        break;
      case FrameStripKind::TrackedHeld:
        color = [UIColor.systemYellowColor colorWithAlphaComponent:0.35];
        break;
      case FrameStripKind::Tracked:
        color = [UIColor.systemYellowColor colorWithAlphaComponent:0.7];
        break;
      case FrameStripKind::Keyframe:
        color = UIColor.systemYellowColor;
        break;
      case FrameStripKind::Failed:
        color = [UIColor.systemRedColor colorWithAlphaComponent:0.8];
        break;
      case FrameStripKind::SolveKey:
        color = UIColor.systemGreenColor;
        break;
      case FrameStripKind::MaskKey:
        color = UIColor.systemOrangeColor;
        break;
    }
    if (color == nil) {
      continue;
    }
    const CGFloat x0 = [self xOfFrame:range.from], x1 = [self xOfFrame:range.to + 1];
    [color setFill];
    UIRectFill(CGRectMake(x0, marks_y, MAX(x1 - x0, 1.5), kMarkHeight));
  }

  if (ruler) {
    [self drawMarkers];
  }

  /* The current frame: a thumb across the track, as wide as a frame but never thinner than 3. */
  const CGFloat x0 = [self xOfFrame:_strip.cfra], x1 = [self xOfFrame:_strip.cfra + 1];
  const CGFloat width = ruler ? 2.5 : MAX(x1 - x0, 3.0);
  const CGFloat thumb_height = ruler ? self.bounds.size.height : kThumbHeight;
  const CGRect thumb = CGRectMake(
      (x0 + x1) * 0.5 - width * 0.5, mid - thumb_height * 0.5, width, thumb_height);
  [UIColor.labelColor setFill];
  [[UIBezierPath bezierPathWithRoundedRect:thumb cornerRadius:MIN(width, 3.0) * 0.5] fill];
}

@end

@interface SHFrameStripView () <UIGestureRecognizerDelegate>
@end

@implementation SHFrameStripView {
  SKGlassView *_glass;
  SHFrameStripLanes *_lanes;
  SKGlassView *_numberGlass;
  UILabel *_number;
  int _lastScrubbed;
  UILongPressGestureRecognizer *_hold;
  /* A drag from a mark: the mark (-1: the drag scrubs) and where along it began. */
  int _dragMarker;
  CGFloat _dragFromX;
  /* The last tap on a mark, for a second tap on it (the window's double tap: 0.35 s, 40 points). */
  int _tapMarker;
  CFTimeInterval _tapTime;
  CGFloat _tapX;
}

+ (CGFloat)touchHeight
{
  return kTouchHeight;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    _lastScrubbed = INT_MIN;
    _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleClear shape:SKGlassShapeCapsule];
    _glass.dimmed = YES;
    _glass.userInteractionEnabled = NO;
    [self addSubview:_glass];
    _lanes = [[SHFrameStripLanes alloc] initWithFrame:CGRectZero];
    [_glass.contentView addSubview:_lanes];
    _numberGlass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                shape:SKGlassShapeCapsule];
    _numberGlass.userInteractionEnabled = NO;
    [self addSubview:_numberGlass];
    _number = [[UILabel alloc] init];
    _number.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    _number.textColor = UIColor.labelColor;
    _number.textAlignment = NSTextAlignmentCenter;
    [_numberGlass.contentView addSubview:_number];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(onPan:)];
    pan.maximumNumberOfTouches = 1;
    [self addGestureRecognizer:pan];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(onTap:)];
    [self addGestureRecognizer:tap];
    /* A long press on a mark only (elsewhere a held finger scrubs once it moves). */
    _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onHold:)];
    _hold.delegate = self;
    [self addGestureRecognizer:_hold];
    [tap requireGestureRecognizerToFail:_hold];
    _dragMarker = -1;
    _tapMarker = -1;

    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Frame";
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  _glass.frame = CGRectMake(kSideInset,
                            size.height - kCapsuleBottom - kCapsuleHeight,
                            MAX(size.width - 2.0 * kSideInset, 2.0 * kTrackInset + 1.0),
                            kCapsuleHeight);
  _lanes.frame = _glass.contentView.bounds;
  _lanes->_canvas = self.superview;
  [self placeNumber];
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  _lanes->_canvas = self.superview;
}

/** The ruler form follows the canvas: where the strip lies in it decides where each frame is. */
- (void)setFrame:(CGRect)frame
{
  const CGRect before = self.frame;
  [super setFrame:frame];
  if (!CGRectEqualToRect(before, frame) && _lanes != nil && _lanes->_strip.is_ruler()) {
    [self layoutIfNeeded];
    [_lanes setNeedsDisplay];
    [self placeNumber];
  }
}

/** The number's capsule: over the thumb, kept inside the view. */
- (void)placeNumber
{
  const FrameStrip &strip = _lanes->_strip;
  _number.text = [NSString stringWithFormat:@"%d", strip.cfra];
  const CGFloat width = MAX(ceil([_number sizeThatFits:CGSizeMake(200, 16)].width) + 16.0, 34.0);
  const CGFloat mid = _glass.frame.origin.x +
                      ([_lanes xOfFrame:strip.cfra] + [_lanes xOfFrame:strip.cfra + 1]) * 0.5;
  const CGFloat x = MIN(MAX(mid - width * 0.5, 4.0), MAX(self.bounds.size.width - width - 4.0, 4.0));
  /* (Above the glass capsule when there is room in the 44 points; else inside its top.) */
  const CGFloat height = 18.0;
  _numberGlass.frame = CGRectMake(x, MAX(_glass.frame.origin.y - height + 4.0, 0.0), width, height);
  /* (The ruler form: no number when the current frame is outside the stretch that shows.) */
  const CGFloat in_lanes = mid - _glass.frame.origin.x;
  _numberGlass.hidden = strip.is_ruler() && (in_lanes < 0.0 || in_lanes > _lanes.bounds.size.width);
  _number.frame = _numberGlass.contentView.bounds;
  self.accessibilityValue = _number.text;
}

- (void)setStrip:(const FrameStrip &)strip
{
  if (strip.markers != _lanes->_strip.markers && _dragMarker < 0) {
    /* (Blender has the move, or the marks changed otherwise: they are drawn where it says.) */
    _lanes->_moving.clear();
    _lanes->_movingFrames = 0;
  }
  if (_dragMarker >= int(strip.markers.size())) {
    _dragMarker = -1;
    _lanes->_moving.clear();
    _lanes->_movingFrames = 0;
  }
  _lanes->_strip = strip;
  [_lanes setNeedsDisplay];
  [self placeNumber];
}

- (int)frameAtX:(CGFloat)x
{
  const FrameStrip &strip = _lanes->_strip;
  if (strip.is_ruler()) {
    /* The frame nearest the finger on the view's axis (as Blender's time ruler: no frame under 0). */
    return std::max(int(lround([_lanes timeAtX:x - _glass.frame.origin.x])), 0);
  }
  const CGFloat in_lanes = x - _glass.frame.origin.x - kTrackInset;
  const int count = [_lanes frameCount];
  const int index = int(floor(in_lanes / [_lanes trackWidth] * CGFloat(count)));
  return strip.sfra + std::min(std::max(index, 0), count - 1);
}

- (void)scrubToX:(CGFloat)x
{
  const int frame = [self frameAtX:x];
  if (frame == _lastScrubbed) {
    return;
  }
  _lastScrubbed = frame;
  if (self.onScrub) {
    self.onScrub(frame);
  }
}

- (CGFloat)xOfMarker:(int)index
{
  [self layoutIfNeeded];
  if (index < 0 || index >= int(_lanes->_strip.markers.size())) {
    return 0.0;
  }
  return _glass.frame.origin.x + [_lanes xOfTime:[_lanes markerTime:index]];
}

- (int)markerAtX:(CGFloat)x
{
  const FrameStrip &strip = _lanes->_strip;
  if (!strip.is_ruler()) {
    return -1;
  }
  /* A finger's reach: half of Apple's 44-point target (SHARiT's, as the canvases' reach). */
  CGFloat best = 22.0;
  int found = -1;
  for (int i = 0; i < int(strip.markers.size()); i++) {
    const CGFloat distance = std::fabs([self xOfMarker:i] - x);
    /* (On a tie the selected one, as Blender's pick cycles from it; else the first.) */
    if (distance < best || (distance == best && found >= 0 && strip.markers[i].selected &&
                            !strip.markers[found].selected))
    {
      best = distance;
      found = i;
    }
  }
  return found;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch
{
  if (recognizer == _hold) {
    return [self markerAtX:[touch locationInView:self].x] >= 0;
  }
  return YES;
}

- (void)markerDragEnd:(BOOL)apply
{
  const int index = _dragMarker;
  const int frames = _lanes->_movingFrames;
  _dragMarker = -1;
  if (!apply || frames == 0 || index >= int(_lanes->_strip.markers.size())) {
    _lanes->_moving.clear();
    _lanes->_movingFrames = 0;
    [_lanes setNeedsDisplay];
    return;
  }
  /* (The marks stay where the finger left them until Blender's list says where they are.) */
  if (self.onMarker) {
    self.onMarker(SHFrameStripMarkerMove, index, _lanes->_strip.markers[index].frame, frames);
  }
}

- (void)onPan:(UIPanGestureRecognizer *)pan
{
  const FrameStrip &strip = _lanes->_strip;
  if (pan.state == UIGestureRecognizerStateBegan) {
    _lastScrubbed = INT_MIN;
    /* Where the finger went down (the pan begins some points on). */
    const CGFloat from = [pan locationInView:self].x - [pan translationInView:self].x;
    _dragMarker = strip.markers_locked ? -1 : [self markerAtX:from];
    if (_dragMarker >= 0) {
      /* Blender's left drag from a marker (`marker.move` with "tweak", after `marker.select` on the
       * press): the selected ones go along when it is selected, else it alone. */
      _dragFromX = from;
      const bool selected = strip.markers[_dragMarker].selected;
      _lanes->_moving.assign(strip.markers.size(), false);
      for (int i = 0; i < int(strip.markers.size()); i++) {
        _lanes->_moving[i] = selected ? strip.markers[i].selected : (i == _dragMarker);
      }
      _lanes->_movingFrames = 0;
    }
  }
  if (_dragMarker >= 0) {
    switch (pan.state) {
      case UIGestureRecognizerStateBegan:
      case UIGestureRecognizerStateChanged: {
        const CGFloat x = [pan locationInView:self].x;
        const double from = [_lanes timeAtX:_dragFromX - _glass.frame.origin.x];
        const double to = [_lanes timeAtX:x - _glass.frame.origin.x];
        const int frames = int(lround(to - from));
        if (frames != _lanes->_movingFrames) {
          _lanes->_movingFrames = frames;
          [_lanes setNeedsDisplay];
        }
        break;
      }
      case UIGestureRecognizerStateEnded:
        [self markerDragEnd:YES];
        break;
      default:
        [self markerDragEnd:NO];
        break;
    }
    return;
  }
  if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
    [self scrubToX:[pan locationInView:self].x];
  }
}

- (void)onTap:(UITapGestureRecognizer *)tap
{
  const CGFloat x = [tap locationInView:self].x;
  const int marker = [self markerAtX:x];
  if (marker >= 0) {
    const CFTimeInterval now = CACurrentMediaTime();
    const bool second = marker == _tapMarker && now - _tapTime < 0.35 && std::fabs(x - _tapX) < 40.0;
    _tapMarker = second ? -1 : marker;
    _tapTime = now;
    _tapX = x;
    if (self.onMarker) {
      self.onMarker(second ? SHFrameStripMarkerRename : SHFrameStripMarkerSelect,
                    marker,
                    _lanes->_strip.markers[marker].frame,
                    0);
    }
    return;
  }
  _tapMarker = -1;
  _lastScrubbed = INT_MIN;
  [self scrubToX:x];
}

- (void)onHold:(UILongPressGestureRecognizer *)hold
{
  if (hold.state != UIGestureRecognizerStateBegan) {
    return;
  }
  const int marker = [self markerAtX:[hold locationInView:self].x];
  if (marker >= 0 && self.onMarker && !_lanes->_strip.marker_menu.empty()) {
    self.onMarker(SHFrameStripMarkerMenu, marker, _lanes->_strip.markers[marker].frame, 0);
  }
}

- (void)accessibilityIncrement
{
  const FrameStrip &strip = _lanes->_strip;
  if (self.onScrub && strip.cfra < strip.efra) {
    self.onScrub(strip.cfra + 1);
  }
}

- (void)accessibilityDecrement
{
  const FrameStrip &strip = _lanes->_strip;
  if (self.onScrub && strip.cfra > strip.sfra) {
    self.onScrub(strip.cfra - 1);
  }
}

- (CGRect)trackFrame
{
  [self layoutIfNeeded];
  if (_lanes->_strip.is_ruler()) {
    return CGRectMake(_glass.frame.origin.x, 0.0, _glass.frame.size.width, self.bounds.size.height);
  }
  return CGRectMake(_glass.frame.origin.x + kTrackInset,
                    0.0,
                    [_lanes trackWidth],
                    self.bounds.size.height);
}

- (NSString *)devState
{
  const FrameStrip &strip = _lanes->_strip;
  NSString *state = [NSString stringWithFormat:@"frames %d-%d at %d, %d ranges",
                                               strip.sfra,
                                               strip.efra,
                                               strip.cfra,
                                               int(strip.ranges.size())];
  if (strip.is_ruler()) {
    state = [state stringByAppendingFormat:@", ruler %.1f-%.1f", strip.view_from, strip.view_to];
  }
  if (!strip.markers.empty()) {
    int selected = 0;
    for (const FrameStripMarker &marker : strip.markers) {
      selected += marker.selected ? 1 : 0;
    }
    state = [state stringByAppendingFormat:@", markers %d (%d selected)%s",
                                           int(strip.markers.size()),
                                           selected,
                                           strip.markers_locked ? " locked" : ""];
  }
  return state;
}

@end

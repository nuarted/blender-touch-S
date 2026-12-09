/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKHaptics.h"
#import "SKPinchScaleHost.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Scale steps applied while pinching: fonts round to half points anyway, and fewer steps mean
 * fewer re-layouts of a large panel. */
static const CGFloat k_scale_step = 0.025;

@interface SKPinchScaleHost () <UIGestureRecognizerDelegate>
@end

@implementation SKPinchScaleHost {
  UIPinchGestureRecognizer *_pinch;
  CGFloat _start_scale;
  CGFloat _anchor_host_y; /* The fingers' point, in this view, when the pinch began. */
  CGFloat _start_height;
  BOOL _at_limit;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _scale = 1.0;
  _pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(sk_pinch:)];
  _pinch.delegate = self;
  _pinch.cancelsTouchesInView = YES; /* A pinch is not also a tap on a control below. */
  [self addGestureRecognizer:_pinch];
  return self;
}

- (UIPinchGestureRecognizer *)pinchGestureRecognizer
{
  return _pinch;
}

- (void)setScale:(CGFloat)scale
{
  _scale = [SKTheme clampScale:scale];
  [self sk_setScale:_scale];
}

- (UIScrollView *)sk_scrollView
{
  if (_scrollView) {
    return _scrollView;
  }
  for (UIView *v = self.superview; v; v = v.superview) {
    if ([v isKindOfClass:UIScrollView.class]) {
      return (UIScrollView *)v;
    }
  }
  return nil;
}

/* Gestures. */

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr
{
  if (gr != _pinch) {
    return YES;
  }
  /* Two fingers on the screen, or a trackpad pinch (no touches). Never while the scroll view
   * is already scrolling: the first gesture wins. */
  UIScrollView *scroll = [self sk_scrollView];
  if (scroll && (scroll.isDragging || scroll.isDecelerating)) {
    return NO;
  }
  return gr.numberOfTouches == 0 || gr.numberOfTouches == 2;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return NO;
}

- (void)sk_pinch:(UIPinchGestureRecognizer *)gr
{
  switch (gr.state) {
    case UIGestureRecognizerStateBegan:
      _start_scale = _scale;
      _anchor_host_y = [gr locationInView:self].y;
      _start_height = MAX(1.0, self.bounds.size.height);
      _at_limit = NO;
      break;
    case UIGestureRecognizerStateChanged: {
      const CGFloat raw = _start_scale * gr.scale;
      CGFloat s = [SKTheme clampScale:round(raw / k_scale_step) * k_scale_step];
      /* A limit tick, once each time the pinch runs into either end. */
      const BOOL limit = raw <= [SKTheme clampScale:0.0001] || raw >= [SKTheme clampScale:1e6];
      if (limit && !_at_limit) {
        [SKHaptics play:SKHapticEventLimit inView:self at:[gr locationInView:self]];
      }
      _at_limit = limit;
      if (fabs(s - _scale) < 0.001) {
        break;
      }
      [self sk_applyScale:s anchorAt:gr];
      break;
    }
    case UIGestureRecognizerStateEnded:
      if (fabs(_scale - _start_scale) > 0.001 && _onScaleChanged) {
        _onScaleChanged(_scale);
      }
      break;
    default:
      if (fabs(_scale - _start_scale) > 0.001) {
        [self sk_applyScale:_start_scale anchorAt:nil];
      }
      break;
  }
}

- (void)sk_applyScale:(CGFloat)s anchorAt:(UIPinchGestureRecognizer *)gr
{
  UIScrollView *scroll = [self sk_scrollView];
  /* Where the fingers are now, in the scroll view's visible area. */
  const CGFloat finger_visible_y = (scroll && gr) ?
                                       [gr locationInView:scroll].y - scroll.contentOffset.y :
                                       0.0;
  _scale = s;
  [self sk_setScale:s];
  [self updateTraitsIfNeeded];
  if (scroll == nil || gr == nil) {
    [self layoutIfNeeded];
    return;
  }
  [scroll layoutIfNeeded];

  /* The content that was under the fingers moved with the scale: put it back under them. */
  const CGFloat ratio = self.bounds.size.height / _start_height;
  const CGPoint anchor_now = [scroll convertPoint:CGPointMake(0, _anchor_host_y * ratio)
                                         fromView:self];
  const UIEdgeInsets inset = scroll.adjustedContentInset;
  const CGFloat lo = -inset.top;
  const CGFloat hi = MAX(lo, scroll.contentSize.height + inset.bottom - scroll.bounds.size.height);
  CGPoint off = scroll.contentOffset;
  off.y = MAX(lo, MIN(hi, anchor_now.y - finger_visible_y));
  scroll.contentOffset = off;
}

@end

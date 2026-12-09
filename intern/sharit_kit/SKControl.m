/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKControl.h"
#import "SKPanel.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

@interface SKControl () <UIContextMenuInteractionDelegate, UIPointerInteractionDelegate>
@end

@implementation SKControl {
  UIContextMenuInteraction *_menu_interaction;
  UIToolTipInteraction *_tooltip_interaction;
  BOOL _has_touch;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.isAccessibilityElement = YES;
  [self sk_registerForKitTraitChanges:@selector(sk_traitsDidChange)];
  [self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
  return self;
}

- (void)sk_traitsDidChange
{
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
  [self setNeedsDisplay];
}

- (void)setPropertyState:(SKPropertyState)propertyState
{
  if (_propertyState == propertyState) {
    return;
  }
  _propertyState = propertyState;
  [self sk_traitsDidChange];
}

- (UIColor *)stateTint
{
  return [SKTheme tintForState:_propertyState selected:(self.highlighted || self.selected)];
}

- (CGFloat)sk_contentAlpha
{
  if (!self.enabled) {
    return 0.35;
  }
  if (_propertyState & (SKPropertyStateInactive | SKPropertyStateSearchMiss)) {
    return 0.5;
  }
  return 1.0;
}

- (void)setEnabled:(BOOL)enabled
{
  [super setEnabled:enabled];
  [self sk_traitsDidChange];
}

- (CGFloat)sk_fittingWidth
{
  const CGFloat w = self.intrinsicContentSize.width;
  return (w > 0.0 && w != UIViewNoIntrinsicMetric) ? ceil(w) : 0.0;
}

/** (editors, 12-07: F5 "cut") A property row lays its control out by frames and decides from the
 * control's content whether the label goes above it: when the content changes (a pull-down's
 * value, a data-block's name), the row holding it (the control, or a stack of controls) lays out
 * again. */
- (void)invalidateIntrinsicContentSize
{
  [super invalidateIntrinsicContentSize];
  UIView *v = self.superview;
  for (int depth = 0; v != nil && depth < 3; depth++, v = v.superview) {
    if ([v isKindOfClass:[SKPropertyRow class]]) {
      [v setNeedsLayout];
      break;
    }
  }
}

/* -------------------------------------------------------------------- */
/* Hit area. */

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (self.hidden || self.alpha < 0.01) {
    return NO;
  }
  const CGSize size = self.bounds.size;
  const CGFloat min = SKTheme.minimumHitSize;
  const CGFloat dx = MAX(0.0, (min - size.width) * 0.5);
  const CGFloat dy = MAX(0.0, (min - size.height) * 0.5);
  CGRect hit = CGRectInset(self.bounds, -dx, -dy);
  hit = UIEdgeInsetsInsetRect(hit,
                              UIEdgeInsetsMake(-_extraHitInsets.top,
                                               -_extraHitInsets.left,
                                               -_extraHitInsets.bottom,
                                               -_extraHitInsets.right));
  return CGRectContainsPoint(hit, point);
}

/* -------------------------------------------------------------------- */
/* Touch tracking (location for haptics). */

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  _lastTouchLocation = [touch locationInView:self];
  _has_touch = YES;
  return [super beginTrackingWithTouch:touch withEvent:event];
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  _lastTouchLocation = [touch locationInView:self];
  return [super continueTrackingWithTouch:touch withEvent:event];
}

- (void)sk_playHaptic:(SKHapticEvent)event
{
  const CGPoint p = _has_touch ? _lastTouchLocation :
                                 CGPointMake(CGRectGetMidX(self.bounds),
                                             CGRectGetMidY(self.bounds));
  [SKHaptics play:event inView:self at:p];
}

- (SKModifierFlags)sk_modifiersForEvent:(UIEvent *)event
{
  return [SKModifiers.shared flagsForEvent:event];
}

/* -------------------------------------------------------------------- */
/* Tooltip and context menu. */

- (void)setTooltip:(NSString *)tooltip
{
  _tooltip = [tooltip copy];
  if (_tooltip.length && _tooltip_interaction == nil) {
    _tooltip_interaction = [[UIToolTipInteraction alloc] initWithDefaultToolTip:_tooltip];
    [self addInteraction:_tooltip_interaction];
  }
  _tooltip_interaction.defaultToolTip = _tooltip;
  self.accessibilityHint = _tooltip;
}

- (void)setContextMenuProvider:(SKContextMenuProvider)provider
{
  _contextMenuProvider = [provider copy];
  if (_contextMenuProvider && _menu_interaction == nil) {
    _menu_interaction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
    [self addInteraction:_menu_interaction];
  }
  else if (_contextMenuProvider == nil && _menu_interaction) {
    [self removeInteraction:_menu_interaction];
    _menu_interaction = nil;
  }
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  if (_contextMenuProvider == nil) {
    return nil;
  }
  /* Built now, so a provider that returns nil means no menu at all (a hold on an empty color
   * ramp track adds a stop instead). The tooltip text heads the menu, since a finger can't
   * hover. */
  UIMenu *menu = _contextMenuProvider(self);
  if (menu == nil) {
    return nil;
  }
  if (_tooltip.length && menu.title.length == 0) {
    menu = [UIMenu menuWithTitle:_tooltip
                           image:nil
                      identifier:nil
                         options:UIMenuOptionsDisplayInline
                        children:menu.children];
  }
  return [UIContextMenuConfiguration
      configurationWithIdentifier:nil
                  previewProvider:nil
                   actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
                     return menu;
                   }];
}

/* -------------------------------------------------------------------- */
/* Pointer (trackpad, Pencil hover). */

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction
                        styleForRegion:(UIPointerRegion *)region
{
  if (!self.enabled) {
    return nil;
  }
  UITargetedPreview *preview = [[UITargetedPreview alloc] initWithView:self];
  const BOOL small = self.bounds.size.width <= 48.0 && self.bounds.size.height <= 48.0;
  UIPointerEffect *effect = small ? [UIPointerLiftEffect effectWithPreview:preview] :
                                    [UIPointerHighlightEffect effectWithPreview:preview];
  return [UIPointerStyle styleWithEffect:effect shape:nil];
}

@end

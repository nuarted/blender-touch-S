/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * Native iOS interface (Preferences > Interface > Interface Style > Native iOS).
 *
 * UIKit controls drawn over the main window's Metal view: a top bar, a floating tool palette,
 * a brush panel and an Apple Pencil tool picker. Blender describes what to show as JSON
 * (#GHOST_ISystem::setNativeUIState, from `bl_operators/ios_native_ui.py`) and polls the
 * controls' actions back as JSON commands (#GHOST_ISystem::popNativeUICommand).
 *
 * The controls live in a pass-through container beside the Metal view (not inside it), so the
 * Metal view's gesture recognizers never see touches on a control and every other touch still
 * reaches Blender.
 *
 * Compiled with ARC.
 */

#include "GHOST_ISystem.hh"

#import <CoreText/CoreText.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>
#include <vector>
#include <cstring>

#if !__has_feature(objc_arc)
#  error "GHOST_NativeUIIOS.mm must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Pass-Through Container
 * \{ */

/** Lets touches that miss every control fall through to the views below. */
@interface GHOSTNativePassthroughView : UIView
@end

@implementation GHOSTNativePassthroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  return (hit == self) ? nil : hit;
}
@end

/**
 * Takes the Pencil (hover and touches) while a quick meter is up: Blender hears nothing, so the
 * brush cursor stays where it was and nothing is sculpted. The Pencil's movement goes to the meter.
 */
/* (-=S=- editors, 12-07) Touch's on-screen controller (the stick and L1 / L2 over the puck,
 * `SKPuckControls`): the host says which screen points are on it, so the capture below leaves
 * them to it. A person holds L1 on the screen, the Size meter comes up, and the thumb then goes
 * to the stick: the capture, over everything while the meter is up, would take that touch. */
static bool (*g_touch_pad_contains)(double x, double y) = nullptr;

extern "C" void GHOST_iosTouchPadHitTest(bool (*contains)(double x, double y))
{
  g_touch_pad_contains = contains;
}

@interface GHOSTQuickMeterCapture : UIView
/** `restart`: a new hover or touch began (measure from here, don't jump). */
@property(nonatomic, copy) void (^onPencil)(CGPoint point, BOOL restart);
@end

@implementation GHOSTQuickMeterCapture
- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = UIColor.clearColor;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(handleHover:)];
    [self addGestureRecognizer:hover];
  }
  return self;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (g_touch_pad_contains && self.window) {
    const CGPoint p = [self convertPoint:point toCoordinateSpace:self.window.screen.coordinateSpace];
    if (g_touch_pad_contains(p.x, p.y)) {
      return NO;
    }
  }
  return [super pointInside:point withEvent:event];
}

- (void)report:(CGPoint)point restart:(BOOL)restart
{
  if (self.onPencil) {
    self.onPencil(point, restart);
  }
}

- (void)handleHover:(UIHoverGestureRecognizer *)hover
{
  if (hover.state == UIGestureRecognizerStateBegan) {
    [self report:[hover locationInView:self] restart:YES];
  }
  else if (hover.state == UIGestureRecognizerStateChanged) {
    [self report:[hover locationInView:self] restart:NO];
  }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  UITouch *touch = touches.anyObject;
  if (touch.phase == UITouchPhaseBegan) {
    [self report:[touch locationInView:self] restart:YES];
  }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  UITouch *touch = touches.anyObject;
  if (touch.phase == UITouchPhaseMoved) {
    [self report:[touch locationInView:self] restart:NO];
  }
}
@end

/** A dark radial gradient (the canvas look), covering the screen while Blender starts. */
@interface GHOSTNativeLaunchCover : UIView
@end

@implementation GHOSTNativeLaunchCover
+ (Class)layerClass
{
  return [CAGradientLayer class];
}
- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    CAGradientLayer *gradient = (CAGradientLayer *)self.layer;
    gradient.type = kCAGradientLayerRadial;
    gradient.colors = @[
      (id)[UIColor colorWithWhite:0.15 alpha:1.0].CGColor,
      (id)[UIColor colorWithWhite:0.05 alpha:1.0].CGColor,
    ];
    gradient.startPoint = CGPointMake(0.5, 0.5);
    gradient.endPoint = CGPointMake(1.0, 1.0);
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.userInteractionEnabled = YES; /* Nothing under it is ready yet. */
  }
  return self;
}
@end

/**
 * The native controls' own window, just above Blender's. A touch that misses every control
 * falls through to Blender's window below (UIKit asks the next window when this one returns nil).
 */
@interface GHOSTNativeOverlayWindow : UIWindow
@end

@implementation GHOSTNativeOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  /* -=S=- (12-08, GitHub issue 1): on iPadOS 26 UIKit puts a plain UIView between the window's
   * drop-shadow view and the root view controller's view (iPadOS 27 has none). The root view lets
   * a touch through by answering nil, so the hit is then that wrapper: neither the window nor the
   * root view, and this window kept every touch meant for the window below. The app took no touch
   * outside a native control ("it freezes when the welcome sheet closes"). Whatever the root view
   * sits in is the window's own wrapping, never a control: all of it lets the touch through.
   * (`isDescendantOfView:` holds for the view itself.) */
  UIView *root = self.rootViewController.view;
  if (hit == self || (hit != nil && root != nil && [root isDescendantOfView:hit])) {
    return nil;
  }
  return hit;
}
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Sculpt Pie
 *
 * A radial palette of brushes and tools at the Apple Pencil tip (squeeze in Sculpt Mode).
 * Each slot has a main entry and up to three alternates, fanned out when the slot is hovered
 * (Pencil) or touched. The center switches palettes (tap) and edits them (long press).
 * \{ */

/* Frame pacing (GHOST_SystemIOS.mm). */
extern "C" void GHOST_iosPerfWake();

/* Liquid Glass helpers (defined with the overlay's views below). */
static UIVisualEffect *glass_effect(BOOL interactive, UIColor *tint);
static UIVisualEffectView *make_glass_container(CGFloat spacing);

/** The accent orange: highlights, the active brush ring, accents. */
static UIColor *sbrush_orange()
{
  return [UIColor colorWithRed:0.969 green:0.627 blue:0.118 alpha:1.0];
}

struct GHOSTPieGeometry {
  CGFloat radius;    /* Ring radius (center to main slots). */
  CGFloat slot;      /* Main slot diameter. */
  CGFloat alternate; /* Alternate diameter. */
};

static GHOSTPieGeometry pie_geometry(NSString *size)
{
  if ([size isEqualToString:@"S"]) {
    return {92.0, 52.0, 42.0};
  }
  if ([size isEqualToString:@"L"]) {
    return {148.0, 72.0, 56.0};
  }
  return {118.0, 62.0, 48.0};
}

/** One brush or tool in the pie: a material circle with a symbol, its name below. */
/* -=S=- (sculpt, 12-09): the app's own pictures by name (#GHOST_iosNativeUISetImage). */
static UIImage *native_image(NSString *name);

@interface GHOSTPieElement : UIView
@property(nonatomic) NSInteger slot;
@property(nonatomic) NSInteger sub;
@property(nonatomic) BOOL highlighted;
- (instancetype)initWithEntry:(NSDictionary *)entry diameter:(CGFloat)diameter;
@end

@implementation GHOSTPieElement {
  UIVisualEffectView *_disc;
  UIView *_tint;
  UILabel *_label;
  BOOL _active;
}

- (instancetype)initWithEntry:(NSDictionary *)entry diameter:(CGFloat)diameter
{
  self = [super initWithFrame:CGRectMake(0, 0, diameter, diameter)];
  if (self == nil) {
    return nil;
  }
  self.userInteractionEnabled = NO; /* The pie view tracks all touches itself. */
  const BOOL empty = (entry == nil);

  /* Liquid Glass: the active brush's disc tinted with the accent (its background, not its
   * symbol); the others clear glass. */
  _active = [entry[@"active"] boolValue];
  _disc = [[UIVisualEffectView alloc] initWithEffect:[self discEffect:NO]];
  _disc.frame = self.bounds;
  _disc.layer.cornerRadius = diameter * 0.5;
  _disc.layer.cornerCurve = kCACornerCurveContinuous;
  if (@available(iOS 26.0, *)) {
    _disc.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
  }
  else {
    _disc.clipsToBounds = YES;
  }
  [self addSubview:_disc];

  /* Before Liquid Glass: the highlight as a tint over the material. */
  _tint = [[UIView alloc] initWithFrame:self.bounds];
  _tint.backgroundColor = [sbrush_orange() colorWithAlphaComponent:0.28];
  _tint.layer.cornerRadius = diameter * 0.5;
  _tint.alpha = 0.0;
  _tint.userInteractionEnabled = NO;
  if (@available(iOS 26.0, *)) {
    _tint.hidden = YES;
  }
  [self addSubview:_tint];

  NSString *symbol = empty ? @"plus" : ([entry[@"symbol"] isKindOfClass:[NSString class]] ?
                                            entry[@"symbol"] :
                                            @"paintbrush.pointed");
  /* (-=S=- sculpt, 12-09) "app:<name>": a picture of the app's own (the Mask's), drawn by Blender
   * from its SVG, in the box a symbol of that size takes. */
  UIImage *app_image = [symbol hasPrefix:@"app:"] ? native_image([symbol substringFromIndex:4]) :
                                                     nil;
  UIImage *image = app_image ?: ([symbol hasPrefix:@"app:"] ?
                                     [UIImage systemImageNamed:@"circle"] :
                                     ([UIImage systemImageNamed:symbol] ?:
                                          [UIImage systemImageNamed:@"circle"]));
  UIImageView *icon = [[UIImageView alloc] initWithImage:image];
  icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration
      configurationWithPointSize:diameter * 0.36
                          weight:UIImageSymbolWeightMedium];
  icon.tintColor = empty ? UIColor.tertiaryLabelColor : UIColor.labelColor;
  icon.contentMode = UIViewContentModeCenter;
  icon.frame = self.bounds;
  if (app_image) {
    const CGFloat side = diameter * 0.36 * 1.25;
    icon.image = [app_image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.frame = CGRectMake((self.bounds.size.width - side) * 0.5,
                            (self.bounds.size.height - side) * 0.5, side, side);
  }
  [self addSubview:icon];

  if (_active) {
    if (@available(iOS 26.0, *)) {
      /* The tinted glass marks it. */
    }
    else {
      self.layer.borderColor = sbrush_orange().CGColor;
      self.layer.borderWidth = 2.5;
      self.layer.cornerRadius = diameter * 0.5;
    }
  }
  self.accessibilityLabel = empty ? @"Add" :
                                     ([entry[@"label"] isKindOfClass:[NSString class]] ?
                                          entry[@"label"] :
                                          @"");
  self.isAccessibilityElement = YES;

  _label = [[UILabel alloc] init];
  _label.text = empty ? @"" : ([entry[@"label"] isKindOfClass:[NSString class]] ? entry[@"label"] :
                                                                                  @"");
  _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
  _label.textAlignment = NSTextAlignmentCenter;
  _label.numberOfLines = 2;
  _label.textColor = UIColor.labelColor;
  _label.layer.shadowColor = UIColor.systemBackgroundColor.CGColor;
  _label.layer.shadowOpacity = 1.0;
  _label.layer.shadowRadius = 2.0;
  _label.layer.shadowOffset = CGSizeZero;
  const CGFloat label_width = MAX(diameter * 1.7, 76.0);
  _label.frame = CGRectMake((diameter - label_width) * 0.5, diameter + 2, label_width, 30);
  /* Symbols only; the name shows on the one hovered (and stays for VoiceOver). */
  _label.alpha = 0.0;
  [self addSubview:_label];
  return self;
}

- (UIVisualEffect *)discEffect:(BOOL)highlighted
{
  if (@available(iOS 26.0, *)) {
    UIColor *tint = _active ? [sbrush_orange() colorWithAlphaComponent:highlighted ? 0.75 : 0.55] :
                    highlighted ? [UIColor colorWithWhite:1.0 alpha:0.22] :
                                  nil;
    return glass_effect(NO, tint);
  }
  return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
}

- (void)setHighlighted:(BOOL)highlighted
{
  if (_highlighted == highlighted) {
    return;
  }
  _highlighted = highlighted;
  /* Reduce Motion: no growing, the glass and the name change alone. */
  const BOOL scale = !UIAccessibilityIsReduceMotionEnabled();
  [UIView animateWithDuration:0.12
                   animations:^{
                     if (scale) {
                       self.transform = highlighted ? CGAffineTransformMakeScale(1.14, 1.14) :
                                                      CGAffineTransformIdentity;
                     }
                     self->_tint.alpha = highlighted ? 1.0 : 0.0;
                     self->_disc.effect = [self discEffect:highlighted];
                     self->_label.alpha = highlighted ? 1.0 : 0.0;
                   }];
}
@end

/** A step the game controller stick moved the pie's focus. */
typedef NS_ENUM(NSInteger, GHOSTPieStep) {
  GHOSTPieStepNone,
  GHOSTPieStepRadial, /* In or out: center, slot, alternates. */
  GHOSTPieStepAround, /* Along the ring of slots or alternates. */
};

@interface GHOSTSculptPieView : UIView
/** Sends a command (JSON-able dictionary) to Blender. */
@property(nonatomic, copy) void (^onCommand)(NSDictionary *command);
@property(nonatomic, copy) void (^onClose)(void);
@property(nonatomic, weak) UIViewController *presenter;
- (instancetype)initWithFrame:(CGRect)frame pie:(NSDictionary *)pie center:(CGPoint)center;
- (void)updatePie:(NSDictionary *)pie;
/** Pencil hover (in this view's coordinates). */
- (void)hoverAt:(CGPoint)point;
/** The squeeze was released: pick what is highlighted. Returns YES if something was picked. */
- (BOOL)pickHighlighted;
- (void)close;
/** Game controller left stick (-1..1, up positive): moves the focus one step per push. */
- (void)gamepadStickX:(CGFloat)x y:(CGFloat)y;
/** Game controller B: alternate -> its slot -> the center -> close. */
- (void)gamepadBack;
/** Game controller select (A, stick click): pick the highlighted entry, or switch palette. */
- (void)gamepadSelect;
- (void)nextPalette;
- (void)previousPalette;
@end

@implementation GHOSTSculptPieView {
  /** Liquid Glass: the discs render together and merge as they come apart. */
  UIVisualEffectView *_glassHost;
  NSDictionary *_pie;
  CGPoint _requestedCenter;
  CGPoint _center;
  GHOSTPieGeometry _geometry;
  NSInteger _expandedSlot;
  NSMutableArray<GHOSTPieElement *> *_elements;
  GHOSTPieElement *_highlightedElement;
  UIButton *_centerButton;
  UISelectionFeedbackGenerator *_haptic;
  NSTimer *_longPressTimer;
  BOOL _longPressFired;
  BOOL _touchBeganOutside;
  /** The stick came back to the middle since the last push (the next push is a new one). */
  BOOL _padArmed;
  /** The center (palette name) is highlighted; the pie opens with it highlighted. */
  BOOL _centerHighlighted;
  /** The step the current stick push took, and when a held push along the ring repeats. */
  GHOSTPieStep _padLastStep;
  CGFloat _padHoldAngle;
  CFTimeInterval _padNextRepeat;
}

- (instancetype)initWithFrame:(CGRect)frame pie:(NSDictionary *)pie center:(CGPoint)center
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.06];
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _requestedCenter = center;
    _expandedSlot = -1;
    _centerHighlighted = YES;
    _elements = [NSMutableArray array];
    _haptic = [[UISelectionFeedbackGenerator alloc] init];
    UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(handleHover:)];
    [self addGestureRecognizer:hover];
    _glassHost = make_glass_container(10.0);
    _glassHost.translatesAutoresizingMaskIntoConstraints = YES;
    _glassHost.frame = self.bounds;
    _glassHost.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                  UIViewAutoresizingFlexibleHeight;
    _glassHost.userInteractionEnabled = NO;
    [self addSubview:_glassHost];
    [self updatePie:pie];
    if (UIAccessibilityIsReduceMotionEnabled()) {
      /* Reduce Motion: a fade, nothing flies. */
      self.alpha = 0.0;
      [UIView animateWithDuration:0.16 animations:^{ self.alpha = 1.0; }];
    }
    else {
      /* Liquid Glass: the discs come out of the press point and merge apart on the way. */
      NSMutableArray<NSValue *> *targets = [NSMutableArray array];
      for (GHOSTPieElement *element in _elements) {
        [targets addObject:[NSValue valueWithCGPoint:element.center]];
        element.center = _center;
        element.transform = CGAffineTransformMakeScale(0.4, 0.4);
      }
      self.alpha = 0.0;
      [UIView animateWithDuration:0.34
                            delay:0.0
           usingSpringWithDamping:0.82
            initialSpringVelocity:0.4
                          options:UIViewAnimationOptionAllowUserInteraction
                       animations:^{
                         self.alpha = 1.0;
                         for (NSUInteger k = 0; k < self->_elements.count; k++) {
                           self->_elements[k].center = targets[k].CGPointValue;
                           self->_elements[k].transform = CGAffineTransformIdentity;
                         }
                       }
                       completion:nil];
    }
  }
  return self;
}

- (NSArray *)activeSlots
{
  NSArray *palettes = [_pie[@"palettes"] isKindOfClass:[NSArray class]] ? _pie[@"palettes"] : @[];
  const NSInteger active = [_pie[@"active"] integerValue];
  if (active < 0 || active >= NSInteger(palettes.count)) {
    return @[];
  }
  NSDictionary *palette = palettes[active];
  return [palette[@"slots"] isKindOfClass:[NSArray class]] ? palette[@"slots"] : @[];
}

- (NSString *)activePaletteName
{
  NSArray *palettes = [_pie[@"palettes"] isKindOfClass:[NSArray class]] ? _pie[@"palettes"] : @[];
  const NSInteger active = [_pie[@"active"] integerValue];
  if (active < 0 || active >= NSInteger(palettes.count)) {
    return @"";
  }
  id name = palettes[active][@"name"];
  return [name isKindOfClass:[NSString class]] ? name : @"";
}

- (CGPoint)slotCenter:(NSInteger)slot count:(NSInteger)count
{
  const CGFloat angle = -M_PI_2 + slot * (2.0 * M_PI / MAX(count, 1));
  return CGPointMake(_center.x + _geometry.radius * cos(angle),
                     _center.y + _geometry.radius * sin(angle));
}

- (CGPoint)alternateCenter:(NSInteger)slot
                     count:(NSInteger)count
                     index:(NSInteger)index
                     total:(NSInteger)total
{
  const CGFloat ring = _geometry.radius + _geometry.slot * 0.5 + _geometry.alternate * 0.5 + 16.0;
  const CGFloat step = (_geometry.alternate + 22.0) / ring;
  const CGFloat angle = -M_PI_2 + slot * (2.0 * M_PI / MAX(count, 1)) +
                        (index - (total - 1) * 0.5) * step;
  return CGPointMake(_center.x + ring * cos(angle), _center.y + ring * sin(angle));
}

/** Keep the whole pie (with alternates and names) on screen. */
- (void)clampCenter
{
  const CGFloat extent = _geometry.radius + _geometry.slot * 0.5 + _geometry.alternate + 16.0 +
                         34.0;
  UIEdgeInsets safe = self.safeAreaInsets;
  CGRect area = UIEdgeInsetsInsetRect(self.bounds, safe);
  _center.x = MAX(CGRectGetMinX(area) + extent, MIN(CGRectGetMaxX(area) - extent, _requestedCenter.x));
  _center.y = MAX(CGRectGetMinY(area) + extent, MIN(CGRectGetMaxY(area) - extent, _requestedCenter.y));
}

- (void)updatePie:(NSDictionary *)pie
{
  _pie = pie;
  _geometry = pie_geometry([pie[@"size"] isKindOfClass:[NSString class]] ? pie[@"size"] : @"M");
  [self clampCenter];
  [self rebuild];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  CGPoint before = _center;
  [self clampCenter];
  if (!CGPointEqualToPoint(before, _center)) {
    [self rebuild];
  }
}

- (void)rebuild
{
  /* Keep the focus where it was (same slot / alternate) across palette switches and edits. */
  const NSInteger focus_slot = _highlightedElement ? _highlightedElement.slot : -1;
  const NSInteger focus_sub = _highlightedElement ? _highlightedElement.sub : 0;
  for (UIView *view in _elements) {
    [view removeFromSuperview];
  }
  [_elements removeAllObjects];
  _highlightedElement = nil;
  [_centerButton removeFromSuperview];

  NSArray *slots = [self activeSlots];
  const NSInteger count = slots.count;
  for (NSInteger i = 0; i < count; i++) {
    NSArray *slot = [slots[i] isKindOfClass:[NSArray class]] ? slots[i] : @[];
    NSDictionary *main = slot.count > 0 ? slot[0] : nil;
    GHOSTPieElement *element = [[GHOSTPieElement alloc] initWithEntry:main
                                                             diameter:_geometry.slot];
    element.slot = i;
    element.sub = 0;
    element.center = [self slotCenter:i count:count];
    [_glassHost.contentView addSubview:element];
    [_elements addObject:element];

    const NSInteger alternates = NSInteger(slot.count) - 1;
    for (NSInteger j = 0; j < alternates; j++) {
      GHOSTPieElement *alt = [[GHOSTPieElement alloc] initWithEntry:slot[j + 1]
                                                           diameter:_geometry.alternate];
      alt.slot = i;
      alt.sub = j + 1;
      alt.center = [self alternateCenter:i count:count index:j total:alternates];
      alt.hidden = (i != _expandedSlot);
      [_glassHost.contentView addSubview:alt];
      [_elements addObject:alt];
    }
  }

  /* Center: the palette's name. Tap (or highlight + select) for the next palette, long press to
   * edit. */
  UIButtonConfiguration *config = [UIButtonConfiguration grayButtonConfiguration];
  if (@available(iOS 26.0, *)) {
    config = [UIButtonConfiguration glassButtonConfiguration];
    config.baseForegroundColor = UIColor.labelColor;
  }
  else {
    config.background.visualEffect = [UIBlurEffect
        effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
  }
  config.title = [self activePaletteName];
  config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
  config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  __weak GHOSTSculptPieView *weak_self = self;
  _centerButton = [UIButton buttonWithConfiguration:config
                                      primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                                        [weak_self nextPalette];
                                      }]];
  const CGFloat center_size = MAX(_geometry.radius - _geometry.slot * 0.5 - 10.0, 64.0) * 1.3;
  _centerButton.frame = CGRectMake(0, 0, center_size, center_size * 0.62);
  _centerButton.center = _center;
  _centerButton.menu = [self paletteMenu];
  _centerButton.showsMenuAsPrimaryAction = NO;
  [self addSubview:_centerButton];

  if (focus_slot >= 0) {
    GHOSTPieElement *focus = [self elementForSlot:focus_slot sub:focus_sub] ?:
                                 [self elementForSlot:focus_slot sub:0];
    if (focus != nil) {
      _highlightedElement = focus;
      focus.highlighted = YES;
      [self setExpandedSlot:-1]; /* Force the alternates' visibility to be refreshed. */
      [self setExpandedSlot:focus.slot];
    }
    else {
      _centerHighlighted = YES;
      [self setExpandedSlot:-1];
    }
  }
  [self applyCenterHighlight];
}

- (void)applyCenterHighlight
{
  if (@available(iOS 26.0, *)) {
    /* Highlighted: the accent glass (the one prominent control while the pie is up). */
    UIButtonConfiguration *glass = _centerHighlighted ?
                                       [UIButtonConfiguration prominentGlassButtonConfiguration] :
                                       [UIButtonConfiguration glassButtonConfiguration];
    glass.title = _centerButton.configuration.title;
    glass.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    glass.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    glass.baseBackgroundColor = _centerHighlighted ? sbrush_orange() : nil;
    glass.baseForegroundColor = _centerHighlighted ? UIColor.blackColor : UIColor.labelColor;
    _centerButton.configuration = glass;
    _centerButton.transform = (_centerHighlighted && !UIAccessibilityIsReduceMotionEnabled()) ?
                                  CGAffineTransformMakeScale(1.08, 1.08) :
                                  CGAffineTransformIdentity;
    return;
  }
  UIButtonConfiguration *config = _centerButton.configuration;
  config.baseBackgroundColor = _centerHighlighted ?
                                   [sbrush_orange() colorWithAlphaComponent:0.35] :
                                   nil;
  config.background.visualEffect = _centerHighlighted ?
                                       nil :
                                       [UIBlurEffect
                                           effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
  _centerButton.configuration = config;
  _centerButton.transform = _centerHighlighted ? CGAffineTransformMakeScale(1.08, 1.08) :
                                                 CGAffineTransformIdentity;
}

- (void)highlightCenter
{
  _highlightedElement.highlighted = NO;
  _highlightedElement = nil;
  [self setExpandedSlot:-1];
  if (!_centerHighlighted) {
    _centerHighlighted = YES;
    [self applyCenterHighlight];
    [_haptic selectionChanged];
  }
}

- (void)send:(NSDictionary *)command
{
  if (self.onCommand) {
    self.onCommand(command);
  }
}

- (void)close
{
  [_longPressTimer invalidate];
  _longPressTimer = nil;
  [UIView animateWithDuration:0.12
      animations:^{
        self.alpha = 0.0;
        self.transform = CGAffineTransformMakeScale(0.94, 0.94);
      }
      completion:^(BOOL) {
        [self removeFromSuperview];
      }];
  if (self.onClose) {
    self.onClose();
  }
}

- (void)nextPalette
{
  const NSInteger total = ((NSArray *)_pie[@"palettes"]).count;
  if (total < 2) {
    return;
  }
  [_haptic selectionChanged];
  const NSInteger next = ([_pie[@"active"] integerValue] + 1) % total;
  [self send:@{@"cmd" : @"pie_palette", @"index" : @(next)}];
}

- (void)previousPalette
{
  const NSInteger total = ((NSArray *)_pie[@"palettes"]).count;
  if (total < 2) {
    return;
  }
  [_haptic selectionChanged];
  const NSInteger previous = ([_pie[@"active"] integerValue] + total - 1) % total;
  [self send:@{@"cmd" : @"pie_palette", @"index" : @(previous)}];
}

/* ---- Hit testing and highlight ---- */

- (GHOSTPieElement *)elementAt:(CGPoint)point
{
  GHOSTPieElement *best = nil;
  CGFloat best_distance = CGFLOAT_MAX;
  for (GHOSTPieElement *element in _elements) {
    if (element.hidden) {
      continue;
    }
    const CGFloat reach = element.bounds.size.width * 0.5 + 10.0;
    const CGFloat distance = hypot(point.x - element.center.x, point.y - element.center.y);
    if (distance <= reach && distance < best_distance) {
      best = element;
      best_distance = distance;
    }
  }
  return best;
}

- (void)setExpandedSlot:(NSInteger)slot
{
  if (_expandedSlot == slot) {
    return;
  }
  _expandedSlot = slot;
  for (GHOSTPieElement *element in _elements) {
    if (element.sub > 0) {
      element.hidden = (element.slot != slot);
    }
  }
}

- (void)highlight:(GHOSTPieElement *)element
{
  if (element != nil && _centerHighlighted) {
    _centerHighlighted = NO;
    [self applyCenterHighlight];
  }
  if (element == _highlightedElement) {
    return;
  }
  _highlightedElement.highlighted = NO;
  _highlightedElement = element;
  element.highlighted = YES;
  if (element) {
    [self setExpandedSlot:element.slot];
    [_haptic selectionChanged];
  }
}

- (void)hoverAt:(CGPoint)point
{
  if (CGRectContainsPoint(CGRectInset(_centerButton.frame, -6, -6), point)) {
    [self highlightCenter];
    return;
  }
  GHOSTPieElement *element = [self elementAt:point];
  if (element == nil && _expandedSlot >= 0) {
    /* Between a slot and its alternates: keep the slot open. */
    const CGFloat distance = hypot(point.x - _center.x, point.y - _center.y);
    if (distance < _geometry.radius * 0.5) {
      [self setExpandedSlot:-1];
    }
  }
  [self highlight:element];
}

- (void)handleHover:(UIHoverGestureRecognizer *)hover
{
  if (hover.state == UIGestureRecognizerStateBegan ||
      hover.state == UIGestureRecognizerStateChanged)
  {
    [self hoverAt:[hover locationInView:self]];
  }
}

- (BOOL)pickHighlighted
{
  GHOSTPieElement *element = _highlightedElement;
  if (element == nil) {
    return NO;
  }
  [self pick:element];
  return YES;
}

- (void)pick:(GHOSTPieElement *)element
{
  NSArray *slots = [self activeSlots];
  if (element.slot >= NSInteger(slots.count) ||
      element.sub >= NSInteger(((NSArray *)slots[element.slot]).count))
  {
    return; /* Empty slot: nothing to pick (long press to fill it). */
  }
  [self send:@{
    @"cmd" : @"pie_pick",
    @"palette" : _pie[@"active"] ?: @0,
    @"slot" : @(element.slot),
    @"sub" : @(element.sub),
  }];
  [self close];
}

/* ---- Game controller ----
 *
 * The stick moves the focus one step per push, the way a console menu does, instead of pointing
 * like the Pencil. Three levels: the center (palette name), the ring of slots, and the focused
 * slot's alternates (the arc outside it). A push is read relative to the focused slot:
 * - away from the center: into the slot's alternates (the one most in that direction),
 * - toward the center: alternate -> its slot -> the center,
 * - along the ring: the next slot (or alternate) that way; past the last alternate it carries on
 *   to the neighboring slot.
 * From the center, a push goes straight to the slot in that direction. Holding a push along the
 * ring keeps stepping around it. */

static CGFloat angle_difference(CGFloat a, CGFloat b)
{
  return fabs(fmod(a - b + 3.0 * M_PI, 2.0 * M_PI) - M_PI);
}

- (CGFloat)slotAngle:(NSInteger)slot count:(NSInteger)count
{
  return -M_PI_2 + slot * (2.0 * M_PI / MAX(count, 1));
}

- (GHOSTPieElement *)elementForSlot:(NSInteger)slot sub:(NSInteger)sub
{
  for (GHOSTPieElement *element in _elements) {
    if (element.slot == slot && element.sub == sub) {
      return element;
    }
  }
  return nil;
}

- (NSInteger)alternateCount:(NSInteger)slot
{
  NSArray *slots = [self activeSlots];
  if (slot < 0 || slot >= NSInteger(slots.count) || ![slots[slot] isKindOfClass:[NSArray class]]) {
    return 0;
  }
  return MAX(NSInteger(((NSArray *)slots[slot]).count) - 1, 0);
}

/** Moves the focus one step for a push toward `angle` (screen angle, y down). With `around_only`
 * only steps along the ring are taken (held-stick repeat). Returns the kind of step taken. */
- (GHOSTPieStep)stepFocus:(CGFloat)angle aroundOnly:(BOOL)around_only
{
  const NSInteger count = [self activeSlots].count;
  if (count == 0) {
    return GHOSTPieStepNone;
  }
  GHOSTPieElement *current = _highlightedElement;

  /* The center: straight to the slot in that direction. */
  if (current == nil) {
    if (around_only) {
      return GHOSTPieStepNone;
    }
    NSInteger best_slot = 0;
    CGFloat best_difference = CGFLOAT_MAX;
    for (NSInteger i = 0; i < count; i++) {
      const CGFloat difference = angle_difference(angle, [self slotAngle:i count:count]);
      if (difference < best_difference) {
        best_slot = i;
        best_difference = difference;
      }
    }
    [self highlight:[self elementForSlot:best_slot sub:0]];
    return GHOSTPieStepRadial;
  }

  const CGFloat slot_angle = [self slotAngle:current.slot count:count];
  const CGFloat from_outward = angle_difference(angle, slot_angle);
  const NSInteger alternates = [self alternateCount:current.slot];
  /* Toward the center is a wider target from the alternates (only one way back down). */
  const CGFloat inward_reach = (current.sub > 0) ? M_PI / 3.0 : M_PI_4;

  if (from_outward <= M_PI_4) {
    /* Away from the center: into the alternates; already there, nothing further out. */
    if (around_only || current.sub > 0 || alternates == 0) {
      return GHOSTPieStepNone;
    }
    GHOSTPieElement *best = nil;
    CGFloat best_difference = CGFLOAT_MAX;
    for (NSInteger sub = 1; sub <= alternates; sub++) {
      GHOSTPieElement *element = [self elementForSlot:current.slot sub:sub];
      const CGFloat element_angle = atan2(element.center.y - current.center.y,
                                          element.center.x - current.center.x);
      const CGFloat difference = angle_difference(angle, element_angle);
      if (element != nil && difference < best_difference) {
        best = element;
        best_difference = difference;
      }
    }
    if (best == nil) {
      return GHOSTPieStepNone;
    }
    [self highlight:best];
    return GHOSTPieStepRadial;
  }

  if (from_outward >= M_PI - inward_reach) {
    /* Toward the center: alternate -> its slot -> the center. */
    if (around_only) {
      return GHOSTPieStepNone;
    }
    if (current.sub > 0) {
      [self highlight:[self elementForSlot:current.slot sub:0]];
    }
    else {
      [self highlightCenter];
    }
    return GHOSTPieStepRadial;
  }

  /* Along the ring. Screen angles grow clockwise (y down), and so do slot and alternate indices. */
  const BOOL clockwise = sin(angle - slot_angle) > 0.0;
  if (current.sub > 0) {
    const NSInteger next = current.sub + (clockwise ? 1 : -1);
    if (next >= 1 && next <= alternates) {
      [self highlight:[self elementForSlot:current.slot sub:next]];
      return GHOSTPieStepAround;
    }
  }
  if (count < 2) {
    return GHOSTPieStepNone;
  }
  const NSInteger neighbor = (current.slot + (clockwise ? 1 : count - 1)) % count;
  [self highlight:[self elementForSlot:neighbor sub:0]];
  return GHOSTPieStepAround;
}

- (void)gamepadStickX:(CGFloat)x y:(CGFloat)y
{
  const CGFloat magnitude = hypot(x, y);
  if (magnitude < 0.3) {
    _padArmed = YES; /* Back in the middle: the next push is a new one. */
    _padLastStep = GHOSTPieStepNone;
    return;
  }
  if (magnitude < 0.55) {
    return;
  }
  /* Stick up is screen up (screen y grows downward). */
  const CGFloat angle = atan2(-y, x);
  const CFTimeInterval now = CACurrentMediaTime();
  if (_padArmed) {
    _padArmed = NO;
    _padHoldAngle = angle;
    _padNextRepeat = now + 0.42;
    _padLastStep = [self stepFocus:angle aroundOnly:NO];
    return;
  }
  /* Held along the ring: keep stepping around it. */
  if (_padLastStep == GHOSTPieStepAround && now >= _padNextRepeat &&
      angle_difference(angle, _padHoldAngle) < M_PI_4)
  {
    _padNextRepeat = now + 0.16;
    if ([self stepFocus:angle aroundOnly:YES] != GHOSTPieStepAround) {
      _padLastStep = GHOSTPieStepNone;
    }
  }
}

- (void)gamepadBack
{
  GHOSTPieElement *current = _highlightedElement;
  if (current != nil && current.sub > 0) {
    [self highlight:[self elementForSlot:current.slot sub:0]];
    return;
  }
  if (current != nil) {
    [self highlightCenter];
    return;
  }
  [self close];
}

- (void)gamepadSelect
{
  if (_centerHighlighted) {
    [self nextPalette]; /* The pie stays open, on the next palette. */
    return;
  }
  [self pickHighlighted];
}

/* ---- Touches (finger or Pencil on the glass) ---- */

/* (-=S=- sculpt, 12-09) The on-screen controller keeps its own touches while the pie is up (as
 * under a quick meter, #GHOSTQuickMeterCapture): its stick points in the pie and its tap picks,
 * as a controller's stick and its click do. Else a finger on the stick would be a touch beside
 * the pie's entries, which closes the pie. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (g_touch_pad_contains && self.window) {
    const CGPoint p = [self convertPoint:point toCoordinateSpace:self.window.screen.coordinateSpace];
    if (g_touch_pad_contains(p.x, p.y)) {
      return NO;
    }
  }
  return [super pointInside:point withEvent:event];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  CGPoint point = [touches.anyObject locationInView:self];
  GHOSTPieElement *element = [self elementAt:point];
  _touchBeganOutside = (element == nil);
  _longPressFired = NO;
  [self highlight:element];
  [_longPressTimer invalidate];
  if (element) {
    __weak GHOSTSculptPieView *weak_self = self;
    _longPressTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                      repeats:NO
                                                        block:^(NSTimer *) {
                                                          [weak_self longPress];
                                                        }];
  }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  CGPoint point = [touches.anyObject locationInView:self];
  GHOSTPieElement *element = [self elementAt:point];
  if (element != _highlightedElement) {
    [_longPressTimer invalidate];
    _longPressTimer = nil;
  }
  [self hoverAt:point];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [_longPressTimer invalidate];
  _longPressTimer = nil;
  if (_longPressFired) {
    return;
  }
  CGPoint point = [touches.anyObject locationInView:self];
  GHOSTPieElement *element = [self elementAt:point];
  if (element) {
    [self pick:element];
  }
  else if (_touchBeganOutside) {
    [self close];
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [_longPressTimer invalidate];
  _longPressTimer = nil;
}

/* ---- Editing ---- */

- (void)longPress
{
  _longPressTimer = nil;
  GHOSTPieElement *element = _highlightedElement;
  if (element == nil || self.presenter == nil) {
    return;
  }
  _longPressFired = YES;
  [_haptic selectionChanged];

  NSArray *slots = [self activeSlots];
  NSArray *slot = element.slot < NSInteger(slots.count) ? slots[element.slot] : @[];
  NSString *entry_name = element.sub < NSInteger(slot.count) ? slot[element.sub][@"label"] : nil;
  NSString *current = [_pie[@"current"] isKindOfClass:[NSString class]] ? _pie[@"current"] : @"";
  NSNumber *palette = _pie[@"active"] ?: @0;
  NSNumber *slot_index = @(element.slot);
  NSNumber *sub_index = @(element.sub);

  UIAlertController *sheet = [UIAlertController
      alertControllerWithTitle:entry_name
                       message:nil
                preferredStyle:UIAlertControllerStyleActionSheet];
  __weak GHOSTSculptPieView *weak_self = self;
  if (current.length > 0) {
    [sheet addAction:[UIAlertAction
                         actionWithTitle:[NSString stringWithFormat:@"Put “%@” Here", current]
                                   style:UIAlertActionStyleDefault
                                 handler:^(UIAlertAction *) {
                                   [weak_self send:@{
                                     @"cmd" : @"pie_assign",
                                     @"palette" : palette,
                                     @"slot" : slot_index,
                                     @"sub" : @0,
                                   }];
                                 }]];
    if (slot.count > 0) {
      [sheet
          addAction:[UIAlertAction
                        actionWithTitle:[NSString stringWithFormat:@"Add “%@” as Alternate", current]
                                  style:UIAlertActionStyleDefault
                                handler:^(UIAlertAction *) {
                                  [weak_self send:@{
                                    @"cmd" : @"pie_assign",
                                    @"palette" : palette,
                                    @"slot" : slot_index,
                                    @"sub" : @-1,
                                  }];
                                }]];
    }
  }
  if (entry_name != nil) {
    [sheet addAction:[UIAlertAction
                         actionWithTitle:[NSString stringWithFormat:@"Remove “%@”", entry_name]
                                   style:UIAlertActionStyleDestructive
                                 handler:^(UIAlertAction *) {
                                   [weak_self send:@{
                                     @"cmd" : @"pie_remove",
                                     @"palette" : palette,
                                     @"slot" : slot_index,
                                     @"sub" : sub_index,
                                   }];
                                 }]];
  }
  [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  sheet.popoverPresentationController.sourceView = element;
  sheet.popoverPresentationController.sourceRect = element.bounds;
  [self.presenter presentViewController:sheet animated:YES completion:nil];
}

- (void)askForName:(NSString *)title initial:(NSString *)initial done:(void (^)(NSString *))done
{
  if (self.presenter == nil) {
    return;
  }
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                 message:nil
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
    field.text = initial;
    field.placeholder = @"Palette name";
    field.autocapitalizationType = UITextAutocapitalizationTypeWords;
  }];
  __weak UIAlertController *weak_alert = alert;
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"Save"
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction *) {
                                            NSString *text = weak_alert.textFields.firstObject.text;
                                            if (text.length > 0) {
                                              done(text);
                                            }
                                          }]];
  [self.presenter presentViewController:alert animated:YES completion:nil];
}

- (UIMenu *)paletteMenu
{
  __weak GHOSTSculptPieView *weak_self = self;
  NSArray *palettes = [_pie[@"palettes"] isKindOfClass:[NSArray class]] ? _pie[@"palettes"] : @[];
  const NSInteger active = [_pie[@"active"] integerValue];
  NSNumber *active_number = @(active);

  NSMutableArray<UIMenuElement *> *pick = [NSMutableArray array];
  for (NSInteger i = 0; i < NSInteger(palettes.count); i++) {
    id name = palettes[i][@"name"];
    UIAction *action = [UIAction
        actionWithTitle:[name isKindOfClass:[NSString class]] ? name : @"Palette"
                  image:nil
             identifier:nil
                handler:^(UIAction *) {
                  [weak_self send:@{@"cmd" : @"pie_palette", @"index" : @(i)}];
                }];
    action.state = (i == active) ? UIMenuElementStateOn : UIMenuElementStateOff;
    [pick addObject:action];
  }

  NSString *current_name = [self activePaletteName];
  NSMutableArray<UIMenuElement *> *edit = [NSMutableArray array];
  [edit addObject:[UIAction actionWithTitle:@"New Palette…"
                                      image:[UIImage systemImageNamed:@"plus"]
                                 identifier:nil
                                    handler:^(UIAction *) {
                                      [weak_self askForName:@"New Palette"
                                                    initial:@""
                                                       done:^(NSString *text) {
                                                         [weak_self send:@{
                                                           @"cmd" : @"pie_palette_new",
                                                           @"name" : text
                                                         }];
                                                       }];
                                    }]];
  [edit addObject:[UIAction actionWithTitle:@"Rename…"
                                      image:[UIImage systemImageNamed:@"pencil"]
                                 identifier:nil
                                    handler:^(UIAction *) {
                                      [weak_self askForName:@"Rename Palette"
                                                    initial:current_name
                                                       done:^(NSString *text) {
                                                         [weak_self send:@{
                                                           @"cmd" : @"pie_palette_rename",
                                                           @"palette" : active_number,
                                                           @"name" : text
                                                         }];
                                                       }];
                                    }]];
  if (palettes.count > 1) {
    UIAction *remove = [UIAction actionWithTitle:@"Delete Palette"
                                           image:[UIImage systemImageNamed:@"trash"]
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{
                                             @"cmd" : @"pie_palette_delete",
                                             @"palette" : active_number
                                           }];
                                         }];
    remove.attributes = UIMenuElementAttributesDestructive;
    [edit addObject:remove];
  }

  NSMutableArray<UIMenuElement *> *slot_counts = [NSMutableArray array];
  const NSInteger slot_count = [self activeSlots].count;
  for (NSInteger n = 4; n <= 10; n++) {
    UIAction *action = [UIAction actionWithTitle:[NSString stringWithFormat:@"%ld Slots", long(n)]
                                           image:nil
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{@"cmd" : @"pie_slots", @"count" : @(n)}];
                                         }];
    action.state = (n == slot_count) ? UIMenuElementStateOn : UIMenuElementStateOff;
    [slot_counts addObject:action];
  }
  NSMutableArray<UIMenuElement *> *sizes = [NSMutableArray array];
  NSString *size = [_pie[@"size"] isKindOfClass:[NSString class]] ? _pie[@"size"] : @"M";
  NSArray *size_items = @[ @[ @"S", @"Small" ], @[ @"M", @"Medium" ], @[ @"L", @"Large" ] ];
  for (NSArray *item in size_items) {
    NSString *key = item[0];
    UIAction *action = [UIAction actionWithTitle:item[1]
                                           image:nil
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{@"cmd" : @"pie_size", @"size" : key}];
                                         }];
    action.state = [key isEqualToString:size] ? UIMenuElementStateOn : UIMenuElementStateOff;
    [sizes addObject:action];
  }
  UIAction *reset = [UIAction actionWithTitle:@"Reset to Defaults"
                                        image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                                   identifier:nil
                                      handler:^(UIAction *) {
                                        [weak_self send:@{@"cmd" : @"pie_reset"}];
                                      }];
  reset.attributes = UIMenuElementAttributesDestructive;

  return [UIMenu menuWithTitle:@"Pie"
                      children:@[
                        [UIMenu menuWithTitle:@""
                                        image:nil
                                   identifier:nil
                                      options:UIMenuOptionsDisplayInline
                                     children:pick],
                        [UIMenu menuWithTitle:@""
                                        image:nil
                                   identifier:nil
                                      options:UIMenuOptionsDisplayInline
                                     children:edit],
                        [UIMenu menuWithTitle:@"Slots"
                                        image:[UIImage systemImageNamed:@"circle.grid.cross"]
                                   identifier:nil
                                      options:0
                                     children:slot_counts],
                        [UIMenu menuWithTitle:@"Size"
                                        image:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"]
                                   identifier:nil
                                      options:0
                                     children:sizes],
                        reset,
                      ]];
}
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Sculpt Pie Palettes
 *
 * The sculpt pie's palettes: each slot holds a main entry and up to three alternates; an entry is
 * a brush asset or a toolbar tool. Kept in `<Blender config>/ios_sculpt_pie.json` (the directory
 * comes from Blender, #GHOST_ISystem::setNativeUIConfigDir). Blender only activates what is picked
 * and reports the current brush or tool (the state's `current_entry`).
 * \{ */

static NSString *g_config_dir = nil;

static const NSInteger kPieMaxAlternates = 3; /* Besides the main entry of a slot. */
static const NSInteger kPieMinSlots = 4, kPieMaxSlots = 10;
static NSString *const kEssentialsBrushes = @"brushes/essentials_brushes-mesh_sculpt.blend/Brush/";

static NSMutableDictionary *pie_brush(NSString *name)
{
  return [@{
    @"kind" : @"brush",
    @"name" : name,
    @"library_type" : @"ESSENTIALS",
    @"library_id" : @"",
    @"relative" : [kEssentialsBrushes stringByAppendingString:name],
  } mutableCopy];
}

static NSMutableDictionary *pie_tool(NSString *name, NSString *idname)
{
  return [@{@"kind" : @"tool", @"name" : name, @"idname" : idname} mutableCopy];
}

static NSMutableDictionary *pie_palette(NSString *name, NSArray<NSArray *> *slots)
{
  NSMutableArray *mutable_slots = [NSMutableArray array];
  for (NSArray *slot in slots) {
    [mutable_slots addObject:[slot mutableCopy]];
  }
  return [@{@"name" : name, @"slots" : mutable_slots} mutableCopy];
}

/** A pie slot of brushes: the main one and up to three alternates. */
static NSMutableArray *pie_brush_slot(NSArray<NSString *> *names)
{
  NSMutableArray *entries = [NSMutableArray array];
  for (NSString *name in names) {
    [entries addObject:pie_brush(name)];
  }
  return entries;
}

/**
 * The sculpt pie's palettes, in the order the center steps through them: brushes first (Sculpt,
 * Move, Cloth, Paint), then the tools that pick parts of the mesh or work on all of it (Select,
 * Edit). Every brush of the essentials sculpt library is in one; a slot is a family (its main
 * brush and up to three alternates, on the slot's long press).
 */
static NSArray *pie_layout_palettes()
{
  return @[
    pie_palette(@"Sculpt",
                @[
                  pie_brush_slot(@[ @"Draw", @"Draw Sharp", @"Blob", @"Layer" ]),
                  pie_brush_slot(@[ @"Clay Strips", @"Clay", @"Clay Thumb", @"Scene Project" ]),
                  pie_brush_slot(@[ @"Inflate/Deflate", @"Pinch/Magnify", @"Crease Sharp", @"Crease Polish" ]),
                  pie_brush_slot(@[ @"Flatten/Contrast", @"Fill/Deepen", @"Scrape/Fill", @"Plateau" ]),
                  pie_brush_slot(@[ @"Trim", @"Scrape Multiplane", @"Sharpen", @"Density" ]),
                  pie_brush_slot(@[ @"Smooth", @"Relax Slide", @"Relax Pinch", @"Erase Multires Displacement" ]),
                ]),
    pie_palette(@"Move",
                @[
                  pie_brush_slot(@[ @"Grab", @"Grab 2D", @"Grab Silhouette", @"Elastic Grab" ]),
                  pie_brush_slot(@[ @"Snake Hook", @"Elastic Snake Hook", @"Pull", @"Nudge" ]),
                  pie_brush_slot(@[ @"Thumb", @"Twist" ]),
                  pie_brush_slot(@[ @"Pose", @"Boundary" ]),
                  pie_brush_slot(@[ @"Smear Multires Displacement" ]),
                ]),
    pie_palette(@"Select",
                @[
                  @[ pie_brush(@"Mask"), pie_tool(@"Box Mask", @"builtin.box_mask"),
                     pie_tool(@"Lasso Mask", @"builtin.lasso_mask"), pie_tool(@"Polyline Mask", @"builtin.polyline_mask") ],
                  @[ pie_tool(@"Line Mask", @"builtin.line_mask") ],
                  @[ pie_brush(@"Face Set Paint"), pie_tool(@"Box Face Set", @"builtin.box_face_set"),
                     pie_tool(@"Lasso Face Set", @"builtin.lasso_face_set"), pie_tool(@"Edit Face Set", @"builtin.face_set_edit") ],
                  @[ pie_tool(@"Polyline Face Set", @"builtin.polyline_face_set"), pie_tool(@"Line Face Set", @"builtin.line_face_set") ],
                  @[ pie_tool(@"Box Hide", @"builtin.box_hide"), pie_tool(@"Lasso Hide", @"builtin.lasso_hide"),
                     pie_tool(@"Polyline Hide", @"builtin.polyline_hide"), pie_tool(@"Line Hide", @"builtin.line_hide") ],
                ]),
    pie_palette(@"Edit",
                @[
                  @[ pie_tool(@"Box Trim", @"builtin.box_trim"), pie_tool(@"Lasso Trim", @"builtin.lasso_trim"),
                     pie_tool(@"Polyline Trim", @"builtin.polyline_trim"), pie_tool(@"Line Trim", @"builtin.line_trim") ],
                  @[ pie_tool(@"Line Project", @"builtin.line_project") ],
                  @[ pie_tool(@"Mesh Filter", @"builtin.mesh_filter"), pie_tool(@"Cloth Filter", @"builtin.cloth_filter"),
                     pie_tool(@"Color Filter", @"builtin.color_filter") ],
                  @[ pie_tool(@"Move", @"builtin.move"), pie_tool(@"Rotate", @"builtin.rotate"),
                     pie_tool(@"Scale", @"builtin.scale"), pie_tool(@"Transform", @"builtin.transform") ],
                ]),
    pie_palette(@"Cloth",
                @[
                  /* The library's name has a trailing space. */
                  pie_brush_slot(@[ @"Grab Cloth", @"Grab Planar Cloth ", @"Grab Random Cloth", @"Drag Cloth" ]),
                  pie_brush_slot(@[ @"Push Cloth", @"Inflate Cloth", @"Expand/Contract Cloth" ]),
                  pie_brush_slot(@[ @"Pinch Folds Cloth", @"Pinch Point Cloth" ]),
                  pie_brush_slot(@[ @"Stretch/Move Cloth", @"Bend/Twist Cloth" ]),
                  pie_brush_slot(@[ @"Bend Boundary Cloth", @"Twist Boundary Cloth" ]),
                ]),
    pie_palette(@"Paint",
                @[
                  pie_brush_slot(@[ @"Paint Hard", @"Paint Soft", @"Paint Square", @"Airbrush" ]),
                  pie_brush_slot(@[ @"Paint Hard Pressure", @"Paint Soft Pressure" ]),
                  pie_brush_slot(@[ @"Paint Blend", @"Blend Hard", @"Blend Soft", @"Blend Square" ]),
                  pie_brush_slot(@[ @"Blur" ]),
                  pie_brush_slot(@[ @"Smear" ]),
                ]),
  ];
}

/** The palette layout's version: saved palettes from before it are replaced (once, kept aside). */
static const NSInteger kPieLayout = 3;

/** Puts the saved palettes in the layout's order by name (any others after them, as they were). */
static void pie_reorder_palettes(NSMutableDictionary *config, NSArray *layout)
{
  NSMutableArray *palettes = config[@"palettes"];
  NSMutableArray *ordered = [NSMutableArray array];
  for (NSDictionary *wanted in layout) {
    for (NSMutableDictionary *palette in palettes) {
      if ([palette[@"name"] isEqual:wanted[@"name"]] && ![ordered containsObject:palette]) {
        [ordered addObject:palette];
        break;
      }
    }
  }
  for (NSMutableDictionary *palette in palettes) {
    if (![ordered containsObject:palette]) {
      [ordered addObject:palette];
    }
  }
  config[@"palettes"] = ordered;
}

static NSMutableDictionary *pie_default_config()
{
  return [@{
    @"version" : @1,
    @"layout" : @(kPieLayout),
    @"slot_count" : @6,
    @"size" : @"M",
    @"active" : @0,
    @"palettes" : [pie_layout_palettes() mutableCopy],
  } mutableCopy];
}

static NSMutableDictionary *pie_op(NSString *name, NSString *idname, NSDictionary *props = nil)
{
  NSMutableDictionary *entry = [@{@"kind" : @"op", @"name" : name, @"idname" : idname} mutableCopy];
  if (props) {
    entry[@"props"] = props;
  }
  return entry;
}

/* (-=S=- sculpt, 12-09, the user: "also make a pie menu for grease pencil so when you use it there
 * is a pie menu in like 2d animation or other layouts that use grease pencil") Grease Pencil's
 * pies: the same view and store as the sculpt pie's, a file of the user's changes per mode. What
 * is in them is Blender's own: the brushes its libraries ship for the mode
 * (`assets/brushes/essentials_brushes-gp_*.blend`, every one of them in a slot) and the mode's
 * toolbar (`space_toolsystem_toolbar.py`). `notes/sculpt-1209-gp-pie.md` has the tables. */

/** A brush of one of Blender's Grease Pencil libraries (`gp_draw`, ...), with its own symbol. */
static NSMutableDictionary *pie_gp_brush(NSString *library, NSString *name, NSString *symbol)
{
  return [@{
    @"kind" : @"brush",
    @"name" : name,
    @"symbol" : symbol,
    @"library_type" : @"ESSENTIALS",
    @"library_id" : @"",
    @"relative" : [NSString stringWithFormat:@"brushes/essentials_brushes-%@.blend/Brush/%@", library, name],
  } mutableCopy];
}

static NSMutableDictionary *pie_gp_tool(NSString *name, NSString *idname, NSString *symbol)
{
  NSMutableDictionary *entry = pie_tool(name, idname);
  entry[@"symbol"] = symbol;
  return entry;
}

static NSMutableDictionary *pie_config(NSArray *palettes)
{
  return [@{
    @"version" : @1,
    @"slot_count" : @6,
    @"size" : @"M",
    @"active" : @0,
    @"palettes" : [palettes mutableCopy],
  } mutableCopy];
}

/**
 * Draw Mode: Draw (the pens and, with them, the erasers: drawing and erasing alternate, and the
 * Pencil's double tap then goes between the two), Fill (Fill, Tint, the Eyedropper), Shapes (the
 * toolbar's primitives) and Edit (Trim, Carver, Interpolate, the selects).
 */
static NSMutableDictionary *pie_gpencil_draw_default_config()
{
  NSString *lib = @"gp_draw";
  return pie_config(@[
    pie_palette(@"Draw",
                @[
                  @[ pie_gp_brush(lib, @"Pencil", @"pencil"), pie_gp_brush(lib, @"Pencil Soft", @"pencil.line") ],
                  @[ pie_gp_brush(lib, @"Pen", @"pencil.tip") ],
                  @[ pie_gp_brush(lib, @"Ink Pen", @"paintbrush.pointed"),
                     pie_gp_brush(lib, @"Ink Pen Rough", @"paintbrush.pointed.fill") ],
                  @[ pie_gp_brush(lib, @"Marker Bold", @"highlighter"),
                     pie_gp_brush(lib, @"Marker Chisel", @"pencil.tip.crop.circle") ],
                  @[ pie_gp_brush(lib, @"Airbrush", @"aqi.medium") ],
                  @[ pie_gp_brush(lib, @"Eraser Soft", @"eraser"), pie_gp_brush(lib, @"Eraser Hard", @"eraser.fill"),
                     pie_gp_brush(lib, @"Eraser Stroke", @"eraser.line.dashed") ],
                ]),
    pie_palette(@"Fill",
                @[
                  @[ pie_gp_brush(lib, @"Fill", @"drop.fill") ],
                  @[ pie_gp_brush(lib, @"Tint", @"paintpalette") ],
                  @[ pie_gp_tool(@"Eyedropper", @"builtin.eyedropper", @"eyedropper") ],
                ]),
    pie_palette(@"Shapes",
                @[
                  @[ pie_gp_tool(@"Line", @"builtin.line", @"line.diagonal"),
                     pie_gp_tool(@"Polyline", @"builtin.polyline", @"point.topleft.down.to.point.bottomright.curvepath") ],
                  @[ pie_gp_tool(@"Box", @"builtin.box", @"rectangle") ],
                  @[ pie_gp_tool(@"Circle", @"builtin.circle", @"circle") ],
                  @[ pie_gp_tool(@"Arc", @"builtin.arc", @"circle.bottomhalf.filled"),
                     pie_gp_tool(@"Curve", @"builtin.curve", @"scribble") ],
                ]),
    pie_palette(@"Edit",
                @[
                  @[ pie_gp_tool(@"Trim", @"builtin.trim", @"scissors"),
                     pie_gp_tool(@"Carver", @"builtin.carver", @"scissors.badge.ellipsis") ],
                  @[ pie_gp_tool(@"Interpolate", @"builtin.interpolate", @"arrow.left.and.right") ],
                  @[ pie_gp_tool(@"Tweak", @"builtin.select", @"cursorarrow"),
                     pie_gp_tool(@"Select Box", @"builtin.select_box", @"rectangle.dashed"),
                     pie_gp_tool(@"Select Lasso", @"builtin.select_lasso", @"lasso"),
                     pie_gp_tool(@"Select Circle", @"builtin.select_circle", @"circle.dashed") ],
                ]),
  ]);
}

/** The default palettes of Grease Pencil's pie for `context` ("gpencil_draw", ...), or nil. */
static NSMutableDictionary * (^pie_gpencil_defaults(NSString *context))(void)
{
  if ([context isEqualToString:@"gpencil_draw"]) {
    return ^NSMutableDictionary * {
      return pie_gpencil_draw_default_config();
    };
  }
  return nil;
}

/**
 * The modeling pie (Edit Mesh): a palette per select mode (the pie opens on the one for the
 * current mode), Mesh (any mode: the Mesh menu's operations) and Transform (selection and
 * transform tools). Interactive operations are toolbar tools or start where the Pencil is.
 */
static NSMutableDictionary *pie_model_default_config()
{
  NSArray *palettes = @[
    pie_palette(@"Vertex",
                @[
                  @[ pie_tool(@"Vertex Slide", @"builtin.vertex_slide"),
                     pie_op(@"Smooth Vertices", @"mesh.vertices_smooth"),
                     pie_tool(@"Rip Region", @"builtin.rip_region") ],
                  @[ pie_op(@"Merge at Center", @"mesh.merge", @{@"type" : @"CENTER"}),
                     pie_op(@"Merge at Cursor", @"mesh.merge", @{@"type" : @"CURSOR"}),
                     pie_op(@"Collapse", @"mesh.merge", @{@"type" : @"COLLAPSE"}),
                     pie_op(@"Merge by Distance", @"mesh.remove_doubles") ],
                  @[ pie_op(@"Connect Vertex Path", @"mesh.vert_connect_path"),
                     pie_op(@"Connect Vertices", @"mesh.vert_connect") ],
                  @[ pie_op(@"Extrude Vertices", @"mesh.extrude_vertices_move"),
                     pie_tool(@"Extrude to Cursor", @"builtin.extrude_to_cursor") ],
                  @[ pie_op(@"Dissolve Vertices", @"mesh.dissolve_verts"),
                     pie_op(@"Delete Vertices", @"mesh.delete", @{@"type" : @"VERT"}) ],
                  @[ pie_op(@"Bevel Vertices", @"mesh.bevel", @{@"affect" : @"VERTICES"}) ],
                ]),
    pie_palette(@"Edge",
                @[
                  @[ pie_tool(@"Bevel", @"builtin.bevel"),
                     pie_op(@"Bevel Edges", @"mesh.bevel", @{@"affect" : @"EDGES"}) ],
                  @[ pie_tool(@"Loop Cut", @"builtin.loop_cut"),
                     pie_tool(@"Offset Edge Loop Cut", @"builtin.offset_edge_loop_cut") ],
                  @[ pie_op(@"Bridge Edge Loops", @"mesh.bridge_edge_loops"),
                     pie_op(@"Grid Fill", @"mesh.fill_grid"), pie_op(@"Fill Faces", @"mesh.fill") ],
                  @[ pie_tool(@"Edge Slide", @"builtin.edge_slide"),
                     pie_op(@"Rotate Edge", @"mesh.edge_rotate") ],
                  @[ pie_op(@"Subdivide", @"mesh.subdivide"),
                     pie_op(@"Un-Subdivide", @"mesh.unsubdivide") ],
                  @[ pie_op(@"Dissolve Edges", @"mesh.dissolve_edges"),
                     pie_op(@"Delete Edges", @"mesh.delete", @{@"type" : @"EDGE"}),
                     pie_op(@"Mark Seam", @"mesh.mark_seam"), pie_op(@"Mark Sharp", @"mesh.mark_sharp") ],
                ]),
    pie_palette(@"Face",
                @[
                  @[ pie_tool(@"Extrude Region", @"builtin.extrude_region"),
                     pie_tool(@"Extrude Along Normals", @"builtin.extrude_along_normals"),
                     pie_tool(@"Extrude Individual", @"builtin.extrude_individual"),
                     pie_tool(@"Extrude Manifold", @"builtin.extrude_manifold") ],
                  @[ pie_tool(@"Inset Faces", @"builtin.inset_faces") ],
                  @[ pie_op(@"Poke Faces", @"mesh.poke"),
                     pie_op(@"Triangulate", @"mesh.quads_convert_to_tris"),
                     pie_op(@"Tris to Quads", @"mesh.tris_convert_to_quads") ],
                  @[ pie_op(@"Solidify", @"mesh.solidify"), pie_op(@"Wireframe", @"mesh.wireframe") ],
                  @[ pie_op(@"Dissolve Faces", @"mesh.dissolve_faces"),
                     pie_op(@"Delete Faces", @"mesh.delete", @{@"type" : @"FACE"}) ],
                  @[ pie_op(@"Flip Normals", @"mesh.flip_normals"),
                     pie_op(@"Recalculate Normals", @"mesh.normals_make_consistent", @{@"inside" : @NO}),
                     pie_op(@"Shade Smooth", @"mesh.faces_shade_smooth"),
                     pie_op(@"Shade Flat", @"mesh.faces_shade_flat") ],
                ]),
    pie_palette(@"Mesh",
                @[
                  @[ pie_tool(@"Knife", @"builtin.knife"), pie_tool(@"Bisect", @"builtin.bisect") ],
                  @[ pie_op(@"Duplicate", @"mesh.duplicate_move"),
                     pie_op(@"Separate Selection", @"mesh.separate", @{@"type" : @"SELECTED"}),
                     pie_op(@"Split", @"mesh.split") ],
                  @[ pie_tool(@"Spin", @"builtin.spin"), pie_op(@"Screw", @"mesh.screw") ],
                  @[ pie_op(@"Symmetrize", @"mesh.symmetrize"),
                     pie_op(@"Snap to Symmetry", @"mesh.symmetry_snap") ],
                  @[ pie_op(@"Merge by Distance", @"mesh.remove_doubles"),
                     pie_op(@"Delete Loose", @"mesh.delete_loose") ],
                  @[ pie_tool(@"Poly Build", @"builtin.poly_build"),
                     pie_tool(@"Smooth", @"builtin.smooth"),
                     pie_tool(@"Randomize", @"builtin.randomize"),
                     pie_tool(@"Shrink/Fatten", @"builtin.shrink_fatten") ],
                ]),
    pie_palette(@"Transform",
                @[
                  @[ pie_tool(@"Select Box", @"builtin.select_box"),
                     pie_tool(@"Select Circle", @"builtin.select_circle"),
                     pie_tool(@"Select Lasso", @"builtin.select_lasso"),
                     pie_tool(@"Tweak", @"builtin.select") ],
                  @[ pie_tool(@"Move", @"builtin.move") ],
                  @[ pie_tool(@"Rotate", @"builtin.rotate") ],
                  @[ pie_tool(@"Scale", @"builtin.scale"), pie_tool(@"Scale Cage", @"builtin.scale_cage") ],
                  @[ pie_tool(@"Transform", @"builtin.transform") ],
                  @[ pie_tool(@"Push/Pull", @"builtin.push_pull"), pie_tool(@"Shear", @"builtin.shear"),
                     pie_tool(@"To Sphere", @"builtin.to_sphere") ],
                ]),
  ];
  return [@{
    @"version" : @1,
    @"slot_count" : @6,
    @"size" : @"M",
    @"active" : @0,
    @"palettes" : [palettes mutableCopy],
  } mutableCopy];
}

/** Keyword (in the entry's lower-case name) -> SF Symbol, first match wins. */
static NSString *pie_symbol(NSDictionary *entry)
{
  static NSArray<NSArray<NSString *> *> *table = @[
    /* Modeling. */
    @[ @"extrude", @"arrow.up.square" ], @[ @"inset", @"rectangle.inset.filled" ],
    @[ @"bevel", @"rhombus" ], @[ @"offset edge", @"square.split.1x2" ],
    @[ @"loop cut", @"square.split.2x1" ], @[ @"knife", @"scissors" ], @[ @"bisect", @"line.diagonal" ],
    @[ @"bridge", @"link" ], @[ @"grid fill", @"square.grid.3x3" ], @[ @"fill faces", @"square.fill" ],
    @[ @"merge", @"arrow.triangle.merge" ], @[ @"collapse", @"arrow.down.right.and.arrow.up.left" ],
    @[ @"connect", @"point.3.connected.trianglepath.dotted" ], @[ @"slide", @"arrow.left.and.right" ],
    @[ @"rip", @"bolt" ], @[ @"dissolve", @"circle.dotted" ], @[ @"delete", @"trash" ],
    @[ @"un-subdivide", @"square" ], @[ @"subdivide", @"square.grid.2x2" ],
    @[ @"seam", @"scissors.badge.ellipsis" ], @[ @"sharp", @"triangle" ], @[ @"poke", @"asterisk" ],
    @[ @"triangulate", @"triangle" ], @[ @"tris to quads", @"square" ],
    @[ @"solidify", @"square.stack.3d.down.right" ], @[ @"wireframe", @"cube.transparent" ],
    @[ @"flip normals", @"arrow.up.arrow.down" ], @[ @"recalculate", @"arrow.clockwise" ],
    @[ @"shade smooth", @"circle.fill" ], @[ @"shade flat", @"hexagon" ],
    @[ @"duplicate", @"plus.square.on.square" ], @[ @"separate", @"square.split.diagonal" ],
    @[ @"split", @"square.split.diagonal.2x2" ], @[ @"spin", @"arrow.triangle.2.circlepath" ],
    @[ @"screw", @"tornado" ], @[ @"symmetr", @"arrow.left.and.right.righttriangle.left.righttriangle.right" ],
    @[ @"loose", @"aqi.low" ], @[ @"poly build", @"pencil.and.outline" ], @[ @"randomize", @"dice" ],
    @[ @"shrink", @"arrow.down.right.and.arrow.up.left" ], @[ @"push", @"arrow.left.arrow.right" ],
    @[ @"shear", @"skew" ], @[ @"to sphere", @"globe" ], @[ @"select box", @"rectangle.dashed" ],
    @[ @"select circle", @"circle.dashed" ], @[ @"select lasso", @"lasso" ], @[ @"tweak", @"cursorarrow" ],
    @[ @"scale cage", @"square.dashed" ], @[ @"transform", @"move.3d" ],
    @[ @"smooth vertices", @"drop" ],
    /* Sculpting. */
    @[ @"draw sharp", @"pencil.tip.crop.circle" ], @[ @"draw", @"pencil.tip" ],
    @[ @"sharpen", @"chevron.up" ], @[ @"relax slide", @"wind" ], @[ @"relax pinch", @"wind" ],
    /* (The cloth brushes keep the pictures they had: their action's, the shirt for the rest.) */
    @[ @"grab cloth", @"hand.point.up.left" ], @[ @"grab planar cloth", @"hand.point.up.left" ],
    @[ @"grab random cloth", @"hand.point.up.left" ], @[ @"push cloth", @"arrow.left.arrow.right" ],
    @[ @"boundary cloth", @"tshirt" ], @[ @"cloth filter", @"tshirt" ],
    @[ @"clay strips", @"line.3.horizontal" ], @[ @"clay thumb", @"hand.thumbsup" ],
    @[ @"clay", @"circle.bottomhalf.filled" ], @[ @"layer", @"square.3.layers.3d" ],
    @[ @"inflate", @"circle.circle" ], @[ @"blob", @"circle.fill" ],
    @[ @"crease", @"chevron.down" ], @[ @"pinch", @"arrow.down.right.and.arrow.up.left" ],
    @[ @"snake hook", @"scribble" ], @[ @"elastic", @"arrow.up.and.down.and.arrow.left.and.right" ],
    @[ @"grab", @"hand.point.up.left" ], @[ @"thumb", @"hand.thumbsup" ],
    @[ @"nudge", @"arrow.right" ], @[ @"smooth", @"drop" ], @[ @"relax", @"wind" ],
    @[ @"flatten", @"rectangle.compress.vertical" ], @[ @"scrape", @"rectangle.and.pencil.and.ellipsis" ],
    @[ @"fill", @"arrowtriangle.down.fill" ], @[ @"plateau", @"rectangle" ],
    @[ @"pose", @"figure.arms.open" ], @[ @"cloth", @"tshirt" ], @[ @"boundary", @"square.dashed" ],
    /* (-=S=- 12-09, the user: the Mask is "just a picture of a mask", not a mask and a brush:
     * the app's own, `sharit_mask.svg`. The mask tools show their shapes, as their tool column's.) */
    @[ @"box mask", @"rectangle.dashed" ], @[ @"lasso mask", @"lasso" ],
    @[ @"polyline mask", @"point.3.connected.trianglepath.dotted" ],
    @[ @"line mask", @"line.diagonal" ],
    @[ @"mask", @"app:mask" ], @[ @"face set", @"square.grid.3x3" ],
    @[ @"trim", @"scissors" ], @[ @"multires", @"square.stack.3d.up" ], @[ @"twist", @"tornado" ],
    @[ @"project", @"line.diagonal" ], @[ @"hide", @"eye.slash" ], @[ @"filter", @"slider.horizontal.3" ],
    @[ @"move", @"arrow.up.and.down.and.arrow.left.and.right" ],
    @[ @"rotate", @"arrow.trianglehead.2.clockwise.rotate.90" ],
    @[ @"scale", @"arrow.up.left.and.arrow.down.right" ], @[ @"paint", @"paintbrush" ],
    @[ @"smear", @"hand.draw" ], @[ @"density", @"aqi.medium" ],
  ];
  /* (-=S=- sculpt, 12-09) An entry that names its symbol has it (Grease Pencil's: "Fill" there is
   * not the sculpt brush of that name). */
  if ([entry[@"symbol"] isKindOfClass:[NSString class]] && [entry[@"symbol"] length] > 0 &&
      ([entry[@"symbol"] hasPrefix:@"app:"] || [UIImage systemImageNamed:entry[@"symbol"]] != nil))
  {
    return entry[@"symbol"];
  }
  NSString *name = [entry[@"name"] isKindOfClass:[NSString class]] ? [entry[@"name"] lowercaseString] : @"";
  /* (-=S=- sculpt, 12-09) The LONGEST word of the table found in the name wins, so a brush's own
   * row beats a shorter word inside its name ("clay strips" over the modeling "rip", "draw sharp"
   * over "sharp", "box mask" over "mask"); on equal lengths the first row. */
  NSArray<NSString *> *best = nil;
  for (NSArray<NSString *> *row in table) {
    if ([name containsString:row[0]] && (best == nil || row[0].length > best[0].length)) {
      best = row;
    }
  }
  if (best != nil) {
    return best[1];
  }
  return [entry[@"kind"] isEqual:@"brush"] ? @"paintbrush.pointed" : @"circle";
}

static BOOL pie_same_entry(NSDictionary *a, NSDictionary *b)
{
  if (![a isKindOfClass:[NSDictionary class]] || ![b isKindOfClass:[NSDictionary class]] ||
      ![a[@"kind"] isEqual:b[@"kind"]])
  {
    return NO;
  }
  if ([a[@"kind"] isEqual:@"tool"]) {
    return [a[@"idname"] isEqual:b[@"idname"]];
  }
  if ([a[@"kind"] isEqual:@"op"]) {
    return [a[@"idname"] isEqual:b[@"idname"]] &&
           ((a[@"props"] == nil && b[@"props"] == nil) || [a[@"props"] isEqual:b[@"props"]]);
  }
  return [a[@"relative"] isEqual:b[@"relative"]] && [a[@"library_type"] isEqual:b[@"library_type"]];
}

@interface GHOSTPieStore : NSObject
/** The pie view's state (palettes with labels, symbols and the current entry ringed). */
- (NSDictionary *)pieStateWithCurrent:(NSDictionary *)current;
/** A `pie_*` command from the pie view. Returns the entry to activate (a pick), or nil. */
- (NSDictionary *)handleCommand:(NSDictionary *)command current:(NSDictionary *)current;
/** The entry picked before the current one (Pencil double tap), or nil. */
- (NSDictionary *)pickPrevious;
/** A pie kept in `<config>/file`, starting from `defaults`. */
- (instancetype)initWithFile:(NSString *)file defaults:(NSMutableDictionary * (^)(void))defaults;
/** Shows the palette with this name (no save): the modeling pie opens on its select mode's. */
- (void)showPaletteNamed:(NSString *)name;
/** The name of the palette showing. */
- (NSString *)activePaletteName;
/** -=S=- (12-07): a value kept in the pie's file beside its palettes (the select mode the
 * modeling pie last saw), and kept there. */
- (nullable id)keptValueForKey:(NSString *)key;
- (void)keepValue:(nullable id)value forKey:(NSString *)key;
@end

@implementation GHOSTPieStore {
  NSString *_file;
  NSMutableDictionary * (^_defaults)(void);
  NSMutableDictionary *_config;
  NSArray *_previous; /* @[palette, slot, sub] picked before the current one. */
  NSArray *_current;
}

- (instancetype)initWithFile:(NSString *)file defaults:(NSMutableDictionary * (^)(void))defaults
{
  self = [super init];
  if (self) {
    _file = [file copy];
    _defaults = [defaults copy];
  }
  return self;
}

- (instancetype)init
{
  return [self initWithFile:@"ios_sculpt_pie.json"
                   defaults:^NSMutableDictionary * {
                     return pie_default_config();
                   }];
}

- (id)keptValueForKey:(NSString *)key
{
  return [self config][key];
}

- (void)keepValue:(id)value forKey:(NSString *)key
{
  if ([[self config][key] isEqual:value]) {
    return;
  }
  [self config][key] = value;
  [self save];
}

- (void)showPaletteNamed:(NSString *)name
{
  NSArray *palettes = [self palettes];
  for (NSInteger i = 0; i < NSInteger(palettes.count); i++) {
    if ([palettes[i][@"name"] isEqual:name]) {
      [self config][@"active"] = @(i);
      return;
    }
  }
}

- (NSString *)path
{
  return g_config_dir ? [g_config_dir stringByAppendingPathComponent:_file] : nil;
}

- (NSString *)activePaletteName
{
  id name = [self palette:[self activePalette]][@"name"];
  return [name isKindOfClass:[NSString class]] ? name : @"";
}

- (NSMutableDictionary *)config
{
  if (_config == nil) {
    NSString *path = [self path];
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                       options:NSJSONReadingMutableContainers
                                                         error:nil] :
                       nil;
    if ([parsed isKindOfClass:[NSMutableDictionary class]] &&
        [parsed[@"palettes"] isKindOfClass:[NSArray class]] && [parsed[@"palettes"] count] > 0)
    {
      _config = parsed;
      /* The sculpt pie's palettes from before the current layout: the new layout replaces them (the
       * size and slot count stay), the old file kept beside it. */
      if ([_file isEqualToString:@"ios_sculpt_pie.json"] &&
          [_config[@"layout"] integerValue] < kPieLayout)
      {
        if ([_config[@"layout"] integerValue] == 2) {
          /* Layout 2 had the same palettes in another order: reorder them, keeping their edits. */
          pie_reorder_palettes(_config, pie_layout_palettes());
        }
        else {
          [data writeToFile:[path stringByAppendingString:@".before-layout-2"] atomically:YES];
          _config[@"palettes"] = [pie_layout_palettes() mutableCopy];
          [_config removeObjectForKey:@"all_brushes_added"];
        }
        _config[@"layout"] = @(kPieLayout);
        _config[@"active"] = @0;
        [self save];
      }
    }
    else {
      _config = _defaults();
    }
  }
  return _config;
}

- (void)save
{
  NSString *path = [self path];
  if (path == nil) {
    return;
  }
  [[NSFileManager defaultManager] createDirectoryAtPath:g_config_dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  NSData *data = [NSJSONSerialization dataWithJSONObject:[self config]
                                                 options:NSJSONWritingPrettyPrinted
                                                   error:nil];
  [data writeToFile:path atomically:YES];
}

- (NSMutableArray *)palettes
{
  NSMutableArray *palettes = [self config][@"palettes"];
  if (palettes.count == 0) {
    [palettes addObject:pie_palette(@"Main", @[])];
  }
  return palettes;
}

- (NSInteger)clampPalette:(NSInteger)index
{
  return std::clamp<NSInteger>(index, 0, NSInteger([self palettes].count) - 1);
}

- (NSMutableDictionary *)palette:(NSInteger)index
{
  return [self palettes][[self clampPalette:index]];
}

- (NSInteger)slotCount
{
  return std::clamp<NSInteger>([[self config][@"slot_count"] integerValue] ?: 6, kPieMinSlots, kPieMaxSlots);
}

/** The palette's slots, padded or trimmed to the slot count (the padding is kept). */
- (NSArray<NSMutableArray *> *)slots:(NSMutableDictionary *)palette
{
  NSMutableArray *slots = palette[@"slots"];
  if (![slots isKindOfClass:[NSMutableArray class]]) {
    slots = [NSMutableArray array];
    palette[@"slots"] = slots;
  }
  const NSInteger count = [self slotCount];
  while (NSInteger(slots.count) < count) {
    [slots addObject:[NSMutableArray array]];
  }
  return [slots subarrayWithRange:NSMakeRange(0, count)];
}

- (NSInteger)activePalette
{
  return [self clampPalette:[[self config][@"active"] integerValue]];
}

- (NSDictionary *)pieStateWithCurrent:(NSDictionary *)current
{
  NSMutableArray *palettes = [NSMutableArray array];
  for (NSMutableDictionary *palette in [self palettes]) {
    NSMutableArray *slots = [NSMutableArray array];
    for (NSArray *slot in [self slots:palette]) {
      NSMutableArray *entries = [NSMutableArray array];
      for (NSInteger i = 0; i < MIN(NSInteger(slot.count), 1 + kPieMaxAlternates); i++) {
        NSDictionary *entry = slot[i];
        [entries addObject:@{
          @"label" : [entry[@"name"] isKindOfClass:[NSString class]] ? entry[@"name"] : @"",
          @"symbol" : pie_symbol(entry),
          @"active" : @(pie_same_entry(entry, current)),
        }];
      }
      [slots addObject:entries];
    }
    [palettes addObject:@{@"name" : palette[@"name"] ?: @"", @"slots" : slots}];
  }
  NSString *size = [self config][@"size"];
  if (![@[ @"S", @"M", @"L" ] containsObject:size]) {
    size = @"M";
  }
  /* The current entry's name (a tool's comes from the palettes, Blender doesn't name tools). */
  NSString *current_name = [current[@"name"] isKindOfClass:[NSString class]] ? current[@"name"] : @"";
  if (current_name.length == 0 && current != nil) {
    for (NSMutableDictionary *palette in [self palettes]) {
      for (NSArray *slot in [self slots:palette]) {
        for (NSDictionary *entry in slot) {
          if (pie_same_entry(entry, current)) {
            current_name = entry[@"name"] ?: @"";
          }
        }
      }
    }
  }
  return @{
    @"palettes" : palettes,
    @"active" : @([self activePalette]),
    @"size" : size,
    @"current" : current_name,
  };
}

/** The current entry as a palette entry (a tool gets its name from the palettes when known). */
- (NSMutableDictionary *)entryFromCurrent:(NSDictionary *)current
{
  if (![current isKindOfClass:[NSDictionary class]]) {
    return nil;
  }
  NSMutableDictionary *entry = [current mutableCopy];
  if ([entry[@"kind"] isEqual:@"tool"] && ![entry[@"name"] isKindOfClass:[NSString class]]) {
    NSString *idname = entry[@"idname"];
    NSString *name = [[[idname componentsSeparatedByString:@"."] lastObject]
                         stringByReplacingOccurrencesOfString:@"_"
                                                   withString:@" "]
                         .capitalizedString;
    entry[@"name"] = name ?: @"Tool";
  }
  return entry;
}

- (NSDictionary *)pick:(NSInteger)palette_index slot:(NSInteger)slot_index sub:(NSInteger)sub_index
{
  palette_index = [self clampPalette:palette_index];
  NSArray<NSMutableArray *> *slots = [self slots:[self palette:palette_index]];
  if (slot_index < 0 || slot_index >= NSInteger(slots.count) || sub_index < 0 ||
      sub_index >= NSInteger(slots[slot_index].count))
  {
    return nil;
  }
  NSArray *picked = @[ @(palette_index), @(slot_index), @(sub_index) ];
  if (![_current isEqual:picked]) {
    _previous = _current;
    _current = picked;
  }
  if ([[self config][@"active"] integerValue] != palette_index) {
    [self config][@"active"] = @(palette_index);
    [self save];
  }
  return slots[slot_index][sub_index];
}

- (NSDictionary *)pickPrevious
{
  if (_previous == nil) {
    return nil;
  }
  NSArray *previous = _previous;
  return [self pick:[previous[0] integerValue]
               slot:[previous[1] integerValue]
                sub:[previous[2] integerValue]];
}

- (NSDictionary *)handleCommand:(NSDictionary *)command current:(NSDictionary *)current
{
  NSString *cmd = command[@"cmd"];
  NSMutableDictionary *config = [self config];
  const NSInteger palette_index = command[@"palette"] ? [command[@"palette"] integerValue] :
                                                        [self activePalette];
  if ([cmd isEqual:@"pie_pick"]) {
    return [self pick:palette_index
                 slot:[command[@"slot"] integerValue]
                  sub:[command[@"sub"] integerValue]];
  }
  if ([cmd isEqual:@"pie_palette"]) {
    config[@"active"] = @([self clampPalette:[command[@"index"] integerValue]]);
  }
  else if ([cmd isEqual:@"pie_assign"]) {
    NSMutableDictionary *entry = [self entryFromCurrent:current];
    NSArray<NSMutableArray *> *slots = [self slots:[self palette:palette_index]];
    const NSInteger slot_index = [command[@"slot"] integerValue];
    if (entry == nil || slot_index < 0 || slot_index >= NSInteger(slots.count)) {
      return nil;
    }
    NSMutableArray *slot = slots[slot_index];
    for (NSInteger i = NSInteger(slot.count) - 1; i >= 0; i--) {
      if (pie_same_entry(slot[i], entry)) {
        [slot removeObjectAtIndex:i];
      }
    }
    if ([command[@"sub"] integerValue] < 0) {
      /* As an alternate (after the main entry). */
      if (NSInteger(slot.count) >= 1 + kPieMaxAlternates) {
        [slot removeLastObject];
      }
      [slot addObject:entry];
    }
    else {
      [slot insertObject:entry atIndex:0];
      while (NSInteger(slot.count) > 1 + kPieMaxAlternates) {
        [slot removeLastObject];
      }
    }
  }
  else if ([cmd isEqual:@"pie_remove"]) {
    NSArray<NSMutableArray *> *slots = [self slots:[self palette:palette_index]];
    const NSInteger slot_index = [command[@"slot"] integerValue];
    const NSInteger sub_index = [command[@"sub"] integerValue];
    if (slot_index >= 0 && slot_index < NSInteger(slots.count) && sub_index >= 0 &&
        sub_index < NSInteger(slots[slot_index].count))
    {
      [slots[slot_index] removeObjectAtIndex:sub_index];
    }
  }
  else if ([cmd isEqual:@"pie_palette_new"]) {
    NSString *name = [command[@"name"] isKindOfClass:[NSString class]] ? command[@"name"] : @"";
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    name = name.length ? [name substringToIndex:MIN(name.length, NSUInteger(40))] : @"Palette";
    [[self palettes] addObject:pie_palette(name, @[])];
    config[@"active"] = @(NSInteger([self palettes].count) - 1);
  }
  else if ([cmd isEqual:@"pie_palette_rename"]) {
    NSString *name = [command[@"name"] isKindOfClass:[NSString class]] ? command[@"name"] : @"";
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (name.length) {
      [self palette:palette_index][@"name"] = [name substringToIndex:MIN(name.length, NSUInteger(40))];
    }
  }
  else if ([cmd isEqual:@"pie_palette_delete"]) {
    if ([self palettes].count > 1) {
      [[self palettes] removeObjectAtIndex:[self clampPalette:palette_index]];
      config[@"active"] = @0;
    }
  }
  else if ([cmd isEqual:@"pie_slots"]) {
    config[@"slot_count"] = @(std::clamp<NSInteger>([command[@"count"] integerValue], kPieMinSlots, kPieMaxSlots));
  }
  else if ([cmd isEqual:@"pie_size"]) {
    if ([@[ @"S", @"M", @"L" ] containsObject:command[@"size"]]) {
      config[@"size"] = command[@"size"];
    }
  }
  else if ([cmd isEqual:@"pie_reset"]) {
    _config = _defaults();
  }
  else {
    return nil;
  }
  [self save];
  return nil;
}

@end

static NSURL *files_root();

void GHOST_ISystem::setNativeUIConfigDir(const char *dir)
{
  files_root(); /* The folder Blender may open and save in: its access again, as Blender starts. */
  g_config_dir = dir ? [NSString stringWithUTF8String:dir] : nil;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Viewport Background
 *
 * The 3D Viewport's background while the native interface is on: flat, linear or radial, in
 * two colors. Kept in the app's user defaults (not Blender's theme, which Classic keeps), read
 * by Blender's theme lookup through #GHOST_ISystem::getNativeViewportBackground.
 * \{ */

/** Type: 0 flat, 1 linear (top to bottom), 2 radial (center to edge). Colors: sRGB, 0..1. */
struct GHOSTViewportBackground {
  int type = 2;
  float primary[3] = {92.0f / 255.0f, 92.0f / 255.0f, 92.0f / 255.0f};
  float secondary[3] = {13.0f / 255.0f, 13.0f / 255.0f, 13.0f / 255.0f};
};
static GHOSTViewportBackground g_viewport_background;
static uint32_t g_viewport_background_generation = 1;
static bool g_viewport_background_loaded = false;
static NSString *const kViewportBackgroundKey = @"BlenderNativeViewportBackground";

static void viewport_background_load()
{
  if (g_viewport_background_loaded) {
    return;
  }
  g_viewport_background_loaded = true;
  NSDictionary *saved = [[NSUserDefaults standardUserDefaults]
      dictionaryForKey:kViewportBackgroundKey];
  if (![saved isKindOfClass:[NSDictionary class]]) {
    return;
  }
  NSNumber *type = saved[@"type"];
  if ([type isKindOfClass:[NSNumber class]]) {
    g_viewport_background.type = std::clamp(type.intValue, 0, 2);
  }
  auto read_color = [&](NSString *key, float r_color[3]) {
    NSArray *values = saved[key];
    if (![values isKindOfClass:[NSArray class]] || values.count != 3) {
      return;
    }
    for (int i = 0; i < 3; i++) {
      NSNumber *v = values[i];
      if ([v isKindOfClass:[NSNumber class]]) {
        r_color[i] = std::clamp(v.floatValue, 0.0f, 1.0f);
      }
    }
  };
  read_color(@"primary", g_viewport_background.primary);
  read_color(@"secondary", g_viewport_background.secondary);
}

static void viewport_background_store()
{
  const GHOSTViewportBackground &bg = g_viewport_background;
  NSDictionary *dict = @{
    @"type" : @(bg.type),
    @"primary" : @[ @(bg.primary[0]), @(bg.primary[1]), @(bg.primary[2]) ],
    @"secondary" : @[ @(bg.secondary[0]), @(bg.secondary[1]), @(bg.secondary[2]) ],
  };
  [[NSUserDefaults standardUserDefaults] setObject:dict forKey:kViewportBackgroundKey];
  g_viewport_background_generation++;
}

static UIColor *color_from_rgb(const float rgb[3])
{
  return [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1.0];
}

static void rgb_from_color(UIColor *color, float r_rgb[3])
{
  CGFloat r = 0, g = 0, b = 0, a = 1;
  if (![color getRed:&r green:&g blue:&b alpha:&a]) {
    CGFloat white = 0;
    if ([color getWhite:&white alpha:&a]) {
      r = g = b = white;
    }
  }
  r_rgb[0] = std::clamp(float(r), 0.0f, 1.0f);
  r_rgb[1] = std::clamp(float(g), 0.0f, 1.0f);
  r_rgb[2] = std::clamp(float(b), 0.0f, 1.0f);
}

/** "R 38  G 38  B 38   #262626". */
static NSString *rgb_text(const float rgb[3])
{
  const int r = int(lroundf(rgb[0] * 255.0f));
  const int g = int(lroundf(rgb[1] * 255.0f));
  const int b = int(lroundf(rgb[2] * 255.0f));
  return [NSString stringWithFormat:@"R %d   G %d   B %d     #%02X%02X%02X", r, g, b, r, g, b];
}

@interface GHOSTViewportBackgroundController : UIViewController
@end

@implementation GHOSTViewportBackgroundController {
  UISegmentedControl *_typeControl;
  UILabel *_primaryTitle;
  UILabel *_secondaryTitle;
  UIColorWell *_primaryWell;
  UIColorWell *_secondaryWell;
  UILabel *_primaryValues;
  UILabel *_secondaryValues;
  UIView *_secondaryRow;
  UIView *_preview;
  CAGradientLayer *_previewGradient;
}

- (UILabel *)makeValueLabel
{
  UILabel *label = [[UILabel alloc] init];
  label.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
  label.textColor = UIColor.secondaryLabelColor;
  return label;
}

- (UIView *)rowWithTitle:(UILabel *)title well:(UIColorWell *)well values:(UILabel *)values
{
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
  UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[ title, values ]];
  text.axis = UILayoutConstraintAxisVertical;
  text.spacing = 2;
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ well, text ]];
  row.spacing = 16;
  row.alignment = UIStackViewAlignmentCenter;
  [well.widthAnchor constraintEqualToConstant:44].active = YES;
  [well.heightAnchor constraintEqualToConstant:44].active = YES;
  return row;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  viewport_background_load();
  self.title = @"Viewport Background";
  /* The system sheet's own material (Liquid Glass), not an opaque backdrop of ours. */
  if (@available(iOS 26.0, *)) {
    self.view.backgroundColor = UIColor.clearColor;
  }
  else {
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
  }
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                           target:self
                           action:@selector(done)];

  __weak GHOSTViewportBackgroundController *weak_self = self;

  _typeControl = [[UISegmentedControl alloc] initWithItems:@[ @"Flat", @"Linear", @"Radial" ]];
  [_typeControl addAction:[UIAction actionWithHandler:^(UIAction *) {
                  GHOSTViewportBackgroundController *strong = weak_self;
                  g_viewport_background.type = int(strong->_typeControl.selectedSegmentIndex);
                  viewport_background_store();
                  [strong refresh];
                }]
         forControlEvents:UIControlEventValueChanged];

  _primaryTitle = [[UILabel alloc] init];
  _secondaryTitle = [[UILabel alloc] init];
  _primaryValues = [self makeValueLabel];
  _secondaryValues = [self makeValueLabel];
  _primaryWell = [[UIColorWell alloc] init];
  _primaryWell.supportsAlpha = NO;
  _secondaryWell = [[UIColorWell alloc] init];
  _secondaryWell.supportsAlpha = NO;
  [_primaryWell addAction:[UIAction actionWithHandler:^(UIAction *) {
                  GHOSTViewportBackgroundController *strong = weak_self;
                  rgb_from_color(strong->_primaryWell.selectedColor, g_viewport_background.primary);
                  viewport_background_store();
                  [strong refresh];
                }]
         forControlEvents:UIControlEventValueChanged];
  [_secondaryWell addAction:[UIAction actionWithHandler:^(UIAction *) {
                    GHOSTViewportBackgroundController *strong = weak_self;
                    rgb_from_color(strong->_secondaryWell.selectedColor,
                                   g_viewport_background.secondary);
                    viewport_background_store();
                    [strong refresh];
                  }]
           forControlEvents:UIControlEventValueChanged];

  UIView *primary_row = [self rowWithTitle:_primaryTitle well:_primaryWell values:_primaryValues];
  _secondaryRow = [self rowWithTitle:_secondaryTitle
                                well:_secondaryWell
                              values:_secondaryValues];

  _preview = [[UIView alloc] init];
  _preview.layer.cornerRadius = 12;
  _preview.layer.cornerCurve = kCACornerCurveContinuous;
  _preview.clipsToBounds = YES;
  _previewGradient = [CAGradientLayer layer];
  [_preview.layer addSublayer:_previewGradient];
  [_preview.heightAnchor constraintEqualToConstant:120].active = YES;

  UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem];
  [reset setTitle:@"Reset to Default" forState:UIControlStateNormal];
  [reset addAction:[UIAction actionWithHandler:^(UIAction *) {
           g_viewport_background = GHOSTViewportBackground();
           viewport_background_store();
           [weak_self refresh];
         }]
      forControlEvents:UIControlEventTouchUpInside];

  UIStackView *stack = [[UIStackView alloc]
      initWithArrangedSubviews:@[ _typeControl, _preview, primary_row, _secondaryRow, reset ]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 20;
  stack.alignment = UIStackViewAlignmentFill;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:stack];
  UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:20],
    [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:20],
    [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-20],
  ]];
  [self refresh];
}

- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _previewGradient.frame = _preview.bounds;
  [CATransaction commit];
}

- (void)refresh
{
  const GHOSTViewportBackground &bg = g_viewport_background;
  _typeControl.selectedSegmentIndex = bg.type;
  _primaryWell.selectedColor = color_from_rgb(bg.primary);
  _secondaryWell.selectedColor = color_from_rgb(bg.secondary);
  _primaryValues.text = rgb_text(bg.primary);
  _secondaryValues.text = rgb_text(bg.secondary);
  _primaryTitle.text = bg.type == 0 ? @"Color" : (bg.type == 1 ? @"Top" : @"Center");
  _secondaryTitle.text = bg.type == 1 ? @"Bottom" : @"Edge";
  _secondaryRow.hidden = bg.type == 0;

  UIColor *primary = color_from_rgb(bg.primary);
  UIColor *secondary = bg.type == 0 ? primary : color_from_rgb(bg.secondary);
  _previewGradient.colors = @[ (id)primary.CGColor, (id)secondary.CGColor ];
  if (bg.type == 2) {
    _previewGradient.type = kCAGradientLayerRadial;
    _previewGradient.startPoint = CGPointMake(0.5, 0.5);
    _previewGradient.endPoint = CGPointMake(1.2, 1.2);
  }
  else {
    _previewGradient.type = kCAGradientLayerAxial;
    _previewGradient.startPoint = CGPointMake(0.5, 0.0);
    _previewGradient.endPoint = CGPointMake(0.5, 1.0);
  }
}

- (void)done
{
  [self dismissViewControllerAnimated:YES completion:nil];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Sculpt Look
 *
 * The brush cursor's look (falloff gradient colors, opacity and how much of the surface shading
 * shows through it; the ring's color, opacity and thickness) and the sculpt material's gray,
 * while the native interface is on. Kept in the app's user defaults, read by Blender through
 * #GHOST_ISystem::getNativeSculptLook.
 * \{ */

static GHOST_NativeSculptLook sculpt_look_default()
{
  GHOST_NativeSculptLook look;
  const float center[3] = {255.0f / 255.0f, 106.0f / 255.0f, 0.0f};
  const float edge[3] = {128.0f / 255.0f, 81.0f / 255.0f, 0.0f};
  const float ring[3] = {1.0f, 0.0f, 0.0f};
  for (int i = 0; i < 3; i++) {
    look.falloff_center[i] = center[i];
    look.falloff_edge[i] = edge[i];
    look.ring_color[i] = ring[i];
  }
  look.falloff_opacity = 1.0f;
  look.falloff_shading = 0.0f;
  look.ring_opacity = 0.5f;
  look.ring_width = 4.0f;
  look.material_gray = 0.34f;
  return look;
}

static constexpr float kRingWidthMin = 1.0f, kRingWidthMax = 10.0f;

static GHOST_NativeSculptLook g_sculpt_look = sculpt_look_default();
static uint32_t g_sculpt_look_generation = 1;
static bool g_sculpt_look_loaded = false;
static NSString *const kSculptLookKey = @"BlenderNativeSculptLook";

static void sculpt_look_load()
{
  if (g_sculpt_look_loaded) {
    return;
  }
  g_sculpt_look_loaded = true;
  NSDictionary *saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kSculptLookKey];
  if (![saved isKindOfClass:[NSDictionary class]]) {
    return;
  }
  auto read_color = [&](NSString *key, float r_color[3]) {
    NSArray *values = saved[key];
    if (![values isKindOfClass:[NSArray class]] || values.count != 3) {
      return;
    }
    for (int i = 0; i < 3; i++) {
      NSNumber *v = values[i];
      if ([v isKindOfClass:[NSNumber class]]) {
        r_color[i] = std::clamp(v.floatValue, 0.0f, 1.0f);
      }
    }
  };
  auto read_number = [&](NSString *key, float &r_value, float lo, float hi) {
    NSNumber *v = saved[key];
    if ([v isKindOfClass:[NSNumber class]]) {
      r_value = std::clamp(v.floatValue, lo, hi);
    }
  };
  GHOST_NativeSculptLook &look = g_sculpt_look;
  read_color(@"falloff_center", look.falloff_center);
  read_color(@"falloff_edge", look.falloff_edge);
  read_number(@"falloff_opacity", look.falloff_opacity, 0.0f, 1.0f);
  read_number(@"falloff_shading", look.falloff_shading, 0.0f, 1.0f);
  read_color(@"ring_color", look.ring_color);
  read_number(@"ring_opacity", look.ring_opacity, 0.0f, 1.0f);
  read_number(@"ring_width", look.ring_width, kRingWidthMin, kRingWidthMax);
  read_number(@"material_gray", look.material_gray, 0.0f, 1.0f);
}

static NSArray *color_array(const float rgb[3])
{
  return @[ @(rgb[0]), @(rgb[1]), @(rgb[2]) ];
}

static void sculpt_look_store()
{
  const GHOST_NativeSculptLook &look = g_sculpt_look;
  NSDictionary *dict = @{
    @"falloff_center" : color_array(look.falloff_center),
    @"falloff_edge" : color_array(look.falloff_edge),
    @"falloff_opacity" : @(look.falloff_opacity),
    @"falloff_shading" : @(look.falloff_shading),
    @"ring_color" : color_array(look.ring_color),
    @"ring_opacity" : @(look.ring_opacity),
    @"ring_width" : @(look.ring_width),
    @"material_gray" : @(look.material_gray),
  };
  [[NSUserDefaults standardUserDefaults] setObject:dict forKey:kSculptLookKey];
  g_sculpt_look_generation++;
}

static UILabel *make_value_label()
{
  UILabel *label = [[UILabel alloc] init];
  label.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
  label.textColor = UIColor.secondaryLabelColor;
  return label;
}

static UILabel *make_section_label(NSString *text)
{
  UILabel *label = [[UILabel alloc] init];
  label.text = text.uppercaseString;
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  return label;
}

/** A color well with its title and RGB values beside it. */
static UIView *make_color_row(NSString *title_text, UIColorWell *well, UILabel *values)
{
  UILabel *title = [[UILabel alloc] init];
  title.text = title_text;
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
  UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[ title, values ]];
  text.axis = UILayoutConstraintAxisVertical;
  text.spacing = 2;
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ well, text ]];
  row.spacing = 16;
  row.alignment = UIStackViewAlignmentCenter;
  [well.widthAnchor constraintEqualToConstant:44].active = YES;
  [well.heightAnchor constraintEqualToConstant:44].active = YES;
  return row;
}

/** One slider of the sheet: its title, the slider, the value. */
@interface GHOSTLookSlider : NSObject
@property(nonatomic, strong) UIView *row;
@property(nonatomic, strong) UISlider *slider;
@property(nonatomic, strong) UILabel *value;
@end
@implementation GHOSTLookSlider
@end

@interface GHOSTSculptLookController : UIViewController
@end

@implementation GHOSTSculptLookController {
  UIColorWell *_centerWell;
  UIColorWell *_edgeWell;
  UIColorWell *_ringWell;
  UILabel *_centerValues;
  UILabel *_edgeValues;
  UILabel *_ringValues;
  UIView *_preview;
  CAGradientLayer *_previewGradient;
  CAShapeLayer *_previewRing;
  GHOSTLookSlider *_falloffOpacity;
  GHOSTLookSlider *_falloffShading;
  GHOSTLookSlider *_ringOpacity;
  GHOSTLookSlider *_ringWidth;
  GHOSTLookSlider *_gray;
  UIView *_graySwatch;
}

/** A slider row; `apply` stores the slider's value into the look. */
- (GHOSTLookSlider *)sliderTitled:(NSString *)title
                              min:(float)min
                              max:(float)max
                            apply:(void (^)(float value))apply
{
  GHOSTLookSlider *item = [[GHOSTLookSlider alloc] init];
  UILabel *label = [[UILabel alloc] init];
  label.text = title;
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
  [label.widthAnchor constraintEqualToConstant:96].active = YES;
  item.slider = [[UISlider alloc] init];
  item.slider.minimumValue = min;
  item.slider.maximumValue = max;
  item.value = make_value_label();
  item.value.textAlignment = NSTextAlignmentRight;
  [item.value.widthAnchor constraintEqualToConstant:64].active = YES;
  __weak GHOSTSculptLookController *weak_self = self;
  __weak UISlider *weak_slider = item.slider;
  [item.slider addAction:[UIAction actionWithHandler:^(UIAction *) {
                 apply(weak_slider.value);
                 sculpt_look_store();
                 [weak_self refresh];
               }]
        forControlEvents:UIControlEventValueChanged];
  UIStackView *row = [[UIStackView alloc]
      initWithArrangedSubviews:@[ label, item.slider, item.value ]];
  row.spacing = 12;
  row.alignment = UIStackViewAlignmentCenter;
  item.row = row;
  return item;
}

- (UIColorWell *)colorWellApplying:(float *)target
{
  UIColorWell *well = [[UIColorWell alloc] init];
  well.supportsAlpha = NO;
  __weak GHOSTSculptLookController *weak_self = self;
  __weak UIColorWell *weak_well = well;
  [well addAction:[UIAction actionWithHandler:^(UIAction *) {
          rgb_from_color(weak_well.selectedColor, target);
          sculpt_look_store();
          [weak_self refresh];
        }]
      forControlEvents:UIControlEventValueChanged];
  return well;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  sculpt_look_load();
  self.title = @"Brush & Material";
  if (@available(iOS 26.0, *)) {
    self.view.backgroundColor = UIColor.clearColor;
  }
  else {
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
  }
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                           target:self
                           action:@selector(done)];
  __weak GHOSTSculptLookController *weak_self = self;
  GHOST_NativeSculptLook *look = &g_sculpt_look;

  /* Preview: the gradient and the ring over a gray "surface". */
  _preview = [[UIView alloc] init];
  _preview.layer.cornerRadius = 12;
  _preview.layer.cornerCurve = kCACornerCurveContinuous;
  _preview.clipsToBounds = YES;
  _previewGradient = [CAGradientLayer layer];
  _previewGradient.type = kCAGradientLayerRadial;
  [_preview.layer addSublayer:_previewGradient];
  _previewRing = [CAShapeLayer layer];
  _previewRing.fillColor = UIColor.clearColor.CGColor;
  [_preview.layer addSublayer:_previewRing];
  [_preview.heightAnchor constraintEqualToConstant:120].active = YES;

  /* Falloff gradient. */
  _centerValues = make_value_label();
  _edgeValues = make_value_label();
  _centerWell = [self colorWellApplying:look->falloff_center];
  _edgeWell = [self colorWellApplying:look->falloff_edge];
  _falloffOpacity = [self sliderTitled:@"Opacity"
                                   min:0.0f
                                   max:1.0f
                                 apply:^(float value) {
                                   g_sculpt_look.falloff_opacity = value;
                                 }];
  _falloffShading = [self sliderTitled:@"Shading"
                                   min:0.0f
                                   max:1.0f
                                 apply:^(float value) {
                                   g_sculpt_look.falloff_shading = value;
                                 }];
  UILabel *shading_note = make_value_label();
  shading_note.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  shading_note.numberOfLines = 0;
  shading_note.text = @"Shading: how much of the surface's lights and darks show through the "
                      @"gradient (0% flat color, 100% tinted like a colored light).";

  /* Ring. */
  _ringValues = make_value_label();
  _ringWell = [self colorWellApplying:look->ring_color];
  _ringOpacity = [self sliderTitled:@"Opacity"
                                min:0.0f
                                max:1.0f
                              apply:^(float value) {
                                g_sculpt_look.ring_opacity = value;
                              }];
  _ringWidth = [self sliderTitled:@"Thickness"
                              min:kRingWidthMin
                              max:kRingWidthMax
                            apply:^(float value) {
                              /* Whole pixels (with halves between 1 and 3, where it shows). */
                              g_sculpt_look.ring_width = value < 3.0f ? roundf(value * 2.0f) * 0.5f :
                                                                        roundf(value);
                            }];

  /* Material. */
  _gray = [self sliderTitled:@"Gray"
                         min:0.0f
                         max:1.0f
                       apply:^(float value) {
                         g_sculpt_look.material_gray = value;
                       }];
  _graySwatch = [[UIView alloc] init];
  _graySwatch.layer.cornerRadius = 14;
  _graySwatch.layer.borderWidth = 1;
  _graySwatch.layer.borderColor = UIColor.separatorColor.CGColor;
  [_graySwatch.widthAnchor constraintEqualToConstant:28].active = YES;
  [_graySwatch.heightAnchor constraintEqualToConstant:28].active = YES;
  [(UIStackView *)_gray.row insertArrangedSubview:_graySwatch atIndex:0];

  UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem];
  [reset setTitle:@"Reset to Default" forState:UIControlStateNormal];
  [reset addAction:[UIAction actionWithHandler:^(UIAction *) {
           g_sculpt_look = sculpt_look_default();
           sculpt_look_store();
           [weak_self refresh];
         }]
      forControlEvents:UIControlEventTouchUpInside];

  UIView *center_row = make_color_row(@"Center", _centerWell, _centerValues);
  UIView *edge_row = make_color_row(@"Edge", _edgeWell, _edgeValues);
  UIView *ring_row = make_color_row(@"Color", _ringWell, _ringValues);
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
    _preview,
    make_section_label(@"Brush Falloff Gradient"),
    center_row,
    edge_row,
    _falloffOpacity.row,
    _falloffShading.row,
    shading_note,
    make_section_label(@"Brush Ring"),
    ring_row,
    _ringOpacity.row,
    _ringWidth.row,
    make_section_label(@"Sculpt Material"),
    _gray.row,
    reset,
  ]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 14;
  stack.alignment = UIStackViewAlignmentFill;
  [stack setCustomSpacing:26 afterView:_preview];
  [stack setCustomSpacing:28 afterView:shading_note];
  [stack setCustomSpacing:28 afterView:_ringWidth.row];
  [stack setCustomSpacing:28 afterView:_gray.row];

  UIScrollView *scroll = [[UIScrollView alloc] init];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:stack];
  [self.view addSubview:scroll];
  UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:guide.topAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
    [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
    [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor
                                       constant:-20],
    [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor
                                        constant:20],
    [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor
                                         constant:-20],
  ]];
  [self refresh];
}

- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  [self layoutPreview];
}

- (void)layoutPreview
{
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  const CGRect bounds = _preview.bounds;
  const CGFloat radius = MAX(bounds.size.height * 0.42, 1.0);
  const CGPoint mid = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
  _previewGradient.frame = CGRectMake(mid.x - radius, mid.y - radius, radius * 2, radius * 2);
  _previewGradient.startPoint = CGPointMake(0.5, 0.5);
  _previewGradient.endPoint = CGPointMake(1.0, 1.0);
  _previewRing.frame = bounds;
  _previewRing.path = [UIBezierPath bezierPathWithArcCenter:mid
                                                     radius:radius
                                                 startAngle:0
                                                   endAngle:2 * M_PI
                                                  clockwise:YES]
                          .CGPath;
  [CATransaction commit];
}

- (void)refresh
{
  const GHOST_NativeSculptLook &look = g_sculpt_look;
  _centerWell.selectedColor = color_from_rgb(look.falloff_center);
  _edgeWell.selectedColor = color_from_rgb(look.falloff_edge);
  _ringWell.selectedColor = color_from_rgb(look.ring_color);
  _centerValues.text = rgb_text(look.falloff_center);
  _edgeValues.text = rgb_text(look.falloff_edge);
  _ringValues.text = rgb_text(look.ring_color);

  auto percent = [](float v) { return [NSString stringWithFormat:@"%d%%", int(lroundf(v * 100))]; };
  _falloffOpacity.slider.value = look.falloff_opacity;
  _falloffOpacity.value.text = percent(look.falloff_opacity);
  _falloffShading.slider.value = look.falloff_shading;
  _falloffShading.value.text = percent(look.falloff_shading);
  _ringOpacity.slider.value = look.ring_opacity;
  _ringOpacity.value.text = percent(look.ring_opacity);
  _ringWidth.slider.value = look.ring_width;
  _ringWidth.value.text = [NSString stringWithFormat:@"%g px", look.ring_width];
  _gray.slider.value = look.material_gray;
  _gray.value.text = percent(look.material_gray);
  _graySwatch.backgroundColor = [UIColor colorWithWhite:look.material_gray alpha:1.0];

  /* Preview on the material's gray. */
  _preview.backgroundColor = [UIColor colorWithWhite:MAX(look.material_gray, 0.2f) alpha:1.0];
  UIColor *center = color_from_rgb(look.falloff_center);
  UIColor *edge = color_from_rgb(look.falloff_edge);
  const CGFloat a = look.falloff_opacity;
  _previewGradient.colors = @[
    (id)[center colorWithAlphaComponent:a].CGColor,
    (id)[edge colorWithAlphaComponent:a * 0.5].CGColor,
    (id)[edge colorWithAlphaComponent:0.0].CGColor,
  ];
  _previewGradient.locations = @[ @0.0, @0.6, @1.0 ];
  _previewRing.strokeColor = [color_from_rgb(look.ring_color)
                                 colorWithAlphaComponent:look.ring_opacity]
                                 .CGColor;
  _previewRing.lineWidth = look.ring_width * 0.5; /* Blender's pixels are half points here. */
  [self layoutPreview];
}

- (void)done
{
  [self dismissViewControllerAnimated:YES completion:nil];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Files (iCloud Drive)
 *
 * Opening and saving through the iOS Files picker instead of Blender's own file browser. Saving
 * writes beside the file (a temporary file, then a rename), which needs access to the folder,
 * not just the file: the first time, the user picks the folder Blender may use (iCloud Drive,
 * as a whole); that access is kept (a bookmark) and taken again on every start.
 * \{ */

static NSString *const kFilesRootKey = @"BlenderNativeFilesRoot";
static NSString *const kFilesLastFolderKey = @"BlenderNativeFilesLastFolder";
/** Every URL whose security-scoped access was taken (kept for the session). */
static NSMutableArray<NSURL *> *g_files_accessed = nil;
static NSURL *g_files_root = nil;
static bool g_files_root_loaded = false;

static void files_access(NSURL *url)
{
  if (url == nil) {
    return;
  }
  if (g_files_accessed == nil) {
    g_files_accessed = [NSMutableArray array];
  }
  if ([url startAccessingSecurityScopedResource]) {
    [g_files_accessed addObject:url];
  }
}

/** iCloud Drive's own folder (where the picker starts the first time). */
static NSURL *files_icloud_drive()
{
  return [NSURL fileURLWithPath:@"/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs"
                    isDirectory:YES];
}

/** The folder the user let Blender use (with its access taken), or nil. */
static NSURL *files_root()
{
  if (!g_files_root_loaded) {
    g_files_root_loaded = true;
    NSData *bookmark = [[NSUserDefaults standardUserDefaults] dataForKey:kFilesRootKey];
    if (bookmark) {
      BOOL stale = NO;
      NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark
                                             options:0
                                       relativeToURL:nil
                                 bookmarkDataIsStale:&stale
                                               error:nil];
      if (url) {
        files_access(url);
        g_files_root = url;
        if (stale) {
          NSData *fresh = [url bookmarkDataWithOptions:0
                        includingResourceValuesForKeys:nil
                                         relativeToURL:nil
                                                 error:nil];
          if (fresh) {
            [[NSUserDefaults standardUserDefaults] setObject:fresh forKey:kFilesRootKey];
          }
        }
      }
    }
  }
  return g_files_root;
}

static void files_set_root(NSURL *url)
{
  files_access(url);
  g_files_root = url;
  g_files_root_loaded = true;
  NSData *bookmark = [url bookmarkDataWithOptions:0
                   includingResourceValuesForKeys:nil
                                    relativeToURL:nil
                                            error:nil];
  if (bookmark) {
    [[NSUserDefaults standardUserDefaults] setObject:bookmark forKey:kFilesRootKey];
  }
}

/** Where the picker opens: the last folder used, else the chosen folder, else iCloud Drive. */
static NSURL *files_start_folder()
{
  NSString *last = [[NSUserDefaults standardUserDefaults] stringForKey:kFilesLastFolderKey];
  if (last && [[NSFileManager defaultManager] fileExistsAtPath:last]) {
    return [NSURL fileURLWithPath:last isDirectory:YES];
  }
  return files_root() ?: files_icloud_drive();
}

static void files_remember_folder(NSURL *folder)
{
  if (folder.path) {
    [[NSUserDefaults standardUserDefaults] setObject:folder.path forKey:kFilesLastFolderKey];
  }
}

/** A document picker's answer, as a block. */
@interface GHOSTDocumentPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^onPick)(NSURL *url);
@end

@implementation GHOSTDocumentPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
  if (self.onPick && urls.firstObject) {
    self.onPick(urls.firstObject);
  }
}
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Native Interface
 * \{ */

/**
 * -=S=- (sculpt, 12-09): a bar's menu button (File, the mode, the workspace) is drawn 36 points
 * high and answers a touch 44 high and at least 44 wide, Apple's minimum (the layout check found
 * "File" 60 x 36). The picture stays as it is: only where a touch counts as on it grows, inside
 * the bar's group, which is 48 high.
 */
@interface GHOSTMenuButton : UIButton
@end

@implementation GHOSTMenuButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGRect bounds = self.bounds;
  const CGFloat dx = MIN(0.0, (bounds.size.width - 44.0) * 0.5);
  const CGFloat dy = MIN(0.0, (bounds.size.height - 44.0) * 0.5);
  return CGRectContainsPoint(CGRectInset(bounds, dx, dy), point);
}
@end

/* -=S=- (sculpt, 12-09): pictures Blender draws for the native menus, by name, as templates
 * (Save's floppy disk: the system has no such symbol). Main thread. */
static NSMutableDictionary<NSString *, UIImage *> *g_native_images = nil;

static UIImage *native_image(NSString *name)
{
  return g_native_images[name];
}

extern "C" void GHOST_iosNativeUISetImage(
    const char *name, const unsigned char *rgba, int width, int height, double scale)
{
  if (name == nullptr || rgba == nullptr || width <= 0 || height <= 0 || scale <= 0.0) {
    return;
  }
  @autoreleasepool {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(nullptr,
                                             width,
                                             height,
                                             8,
                                             size_t(width) * 4,
                                             space,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (ctx == nullptr) {
      return;
    }
    uint8_t *dst = static_cast<uint8_t *>(CGBitmapContextGetData(ctx));
    const size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    for (int y = 0; y < height; y++) {
      const uint8_t *s = rgba + size_t(y) * size_t(width) * 4;
      uint8_t *d = dst + size_t(y) * stride;
      for (int x = 0; x < width; x++) {
        const uint8_t a = s[x * 4 + 3];
        d[x * 4 + 0] = uint8_t(s[x * 4 + 0] * a / 255);
        d[x * 4 + 1] = uint8_t(s[x * 4 + 1] * a / 255);
        d[x * 4 + 2] = uint8_t(s[x * 4 + 2] * a / 255);
        d[x * 4 + 3] = a;
      }
    }
    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (cg == nullptr) {
      return;
    }
    UIImage *image = [[UIImage imageWithCGImage:cg scale:scale orientation:UIImageOrientationUp]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    CGImageRelease(cg);
    if (g_native_images == nil) {
      g_native_images = [NSMutableDictionary dictionary];
    }
    g_native_images[@(name)] = image;
  }
}

@interface GHOSTNativeUI : NSObject
+ (GHOSTNativeUI *)shared;
- (void)setHostWindow:(UIWindow *)window;
- (void)setEnabled:(BOOL)enabled;
- (BOOL)isEnabled;
/** The pie system without the style's controls (Touch): see #pieActive. */
- (void)setPieSystem:(BOOL)on;
- (BOOL)pieActive;
- (void)applyStateJSON:(NSString *)json;
- (NSString *)popCommand;
- (void)showPencilToolPickerAt:(CGPoint)point hasPoint:(BOOL)has_point;
- (void)pencilSqueezePhase:(NSInteger)phase at:(CGPoint)point hasPoint:(BOOL)has_point;
- (void)pencilDoubleTap;
- (BOOL)isModal;
- (void)setPencilPoint:(CGPoint)point;
- (BOOL)quickMeterActive;
- (void)quickMeterPencilAt:(CGPoint)point restart:(BOOL)restart source:(int)source;
@end

@implementation GHOSTNativeUI {
  __weak UIWindow *_host;
  /** The SHARiT style's controls are shown (the top bar, the panel) and with them the pie. */
  BOOL _enabled;
  /** The pie system alone (Touch): the pie, the quick meters and the controller, in this
   * window, with none of the style's controls; every other touch passes through. */
  BOOL _pieSystem;
  NSMutableArray<NSString *> *_commands;
  NSDictionary *_state;
  /** The sculpt pie's palettes (native; Blender activates what is picked). */
  GHOSTPieStore *_pieStore;
  /** The modeling pie's palettes (Edit Mesh). */
  GHOSTPieStore *_modelPieStore;
  /** (-=S=- sculpt, 12-09) Grease Pencil's pies, by context ("gpencil_draw", ...). */
  NSMutableDictionary<NSString *, GHOSTPieStore *> *_gpencilPieStores;

  GHOSTNativePassthroughView *_container;
  /** Covers Blender's own interface while it starts, when the last session used this one. */
  GHOSTNativeLaunchCover *_launchCover;
  /** The overlay window and its view controller (buttons show their menus from it). */
  GHOSTNativeOverlayWindow *_overlayWindow;
  UIViewController *_overlayController;
  UIButton *_closeRenderButton;
  /** The top: floating glass groups over the viewport (no bar of its own). */
  GHOSTNativePassthroughView *_topBar;
  UIVisualEffectView *_leftGroup;
  UIVisualEffectView *_closeGroup;
  UIVisualEffectView *_workspaceGroup;
  UIVisualEffectView *_rightGroup;
  /** The gear alone, at the far right (-=S=-, the user, 12-06). */
  UIVisualEffectView *_settingsGroup;
  UIButton *_fileButton;
  UIButton *_undoButton;
  UIButton *_redoButton;
  UIButton *_modeButton;
  UIButton *_workspaceButton;
  UIButton *_brushesButton;
  UIButton *_renderButton;
  UIButton *_settingsButton;
  /** Edit Mesh: proportional editing on / off (and with it the falloff highlight). */
  UIButton *_proportionalButton;
  UIButton *_orientationButton;
  NSString *_orientationShown;
  UIButton *_symmetryButton;
  NSString *_symmetryShown;
  /** -=S=- (12-09) The Symmetry button's taps: how many were taken, whether the app has caught
   * up with the last one (#symmetryTapped:event:), and when it had (the system's uptime). */
  NSInteger _symmetryTap;
  BOOL _symmetrySettling;
  NSTimeInterval _symmetryCaughtUp;
  /** The Files picker showing (its delegate is kept while it shows). */
  GHOSTDocumentPickerDelegate *_pickerDelegate;

  UIVisualEffectView *_toolPalette;
  UIScrollView *_toolScroll;
  UIStackView *_toolStack;
  NSString *_toolsSignature;

  UIVisualEffectView *_brushPanel;
  UIStackView *_sliderStack;
  NSString *_slidersSignature;
  /** The panel's buttons by command key (their enabled state updates in place). */
  NSMutableDictionary<NSString *, UIButton *> *_panelButtons;
  /** The recovery offer is up (or was answered) this launch. */
  NSMutableDictionary<NSString *, UISlider *> *_sliders;
  NSMutableDictionary<NSString *, UILabel *> *_sliderValueLabels;

  UIVisualEffectView *_pencilPicker;
  GHOSTSculptPieView *_pie;
  /** The pie was opened by the squeeze still held: releasing it picks the hovered entry. */
  BOOL _pieFromSqueeze;
  /** Reads the game controller while the interface is on (pie, quick sliders). */
  CADisplayLink *_padLink;
  uint32_t _padButtons;
  /** Last Apple Pencil position (hover or touch), in window points, and when. */
  CGPoint _pencilPoint;
  CFTimeInterval _pencilPointTime;
  /** -=S=- (sculpt, 12-10): where a finger last touched the view (working with fingers, the
   * pie and the quick meters open there when it is later than the Pencil's point). */
  CGPoint _fingerPoint;
  CFTimeInterval _fingerPointTime;
  /**
   * Quick meter under the brush (L1 Size, L2 Strength, D-pad left Falloff), shown while its
   * button is held; the left stick changes the value (and doesn't move the view meanwhile).
   */
  UIVisualEffectView *_quickPanel;
  UIView *_quickBarFill;
  UILabel *_quickTitle;
  UILabel *_quickValue;
  /** Values just set from the meters (key -> @[value, time]): Blender's state can lag behind. */
  NSMutableDictionary<NSString *, NSArray *> *_quickRecent;
  NSString *_quickKey;
  NSDictionary *_quickInfo;
  uint32_t _quickButton;
  double _quickNumber;
  double _quickSent;
  CFTimeInterval _quickTime;
  /** Over the screen while a meter is up: the Pencil changes the value, Blender doesn't hear it. */
  GHOSTQuickMeterCapture *_quickCapture;
  CGPoint _quickPencilLast;
  BOOL _quickPencilValid;
  int _quickPencilSource;

  UISelectionFeedbackGenerator *_selectionHaptic;
  UIImpactFeedbackGenerator *_impactHaptic;
}

+ (GHOSTNativeUI *)shared
{
  static GHOSTNativeUI *shared = nil;
  if (shared == nil) {
    shared = [[GHOSTNativeUI alloc] init];
  }
  return shared;
}

- (instancetype)init
{
  self = [super init];
  if (self) {
    _commands = [NSMutableArray array];
    _sliders = [NSMutableDictionary dictionary];
    _sliderValueLabels = [NSMutableDictionary dictionary];
    _selectionHaptic = [[UISelectionFeedbackGenerator alloc] init];
    _impactHaptic = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleLight];
  }
  return self;
}

static NSString *const last_enabled_key = @"BlenderNativeInterfaceLastEnabled";

/** Above Blender's windows: they are raised to the alert level only after they are created, so
 * never rely on the host's level at the time the overlay is built. */
- (void)raiseOverlayWindow
{
  UIWindow *host = _host;
  const UIWindowLevel blender_level = MAX(UIWindowLevelAlert, host ? host.windowLevel : 0.0);
  _overlayWindow.windowLevel = blender_level + 1.0;
}

- (void)setHostWindow:(UIWindow *)window
{
  if (_host != nil) {
    return;
  }
  _host = window;
  /* Started in the native interface last time: never show Blender's own interface, not even for
   * a frame. Cover the screen until Blender says which interface to show. */
  if ([NSUserDefaults.standardUserDefaults boolForKey:last_enabled_key]) {
    [self buildIfNeeded];
    if (_container != nil) {
      _launchCover = [[GHOSTNativeLaunchCover alloc] initWithFrame:_container.bounds];
      [_container addSubview:_launchCover];
      _overlayWindow.frame = window.frame;
      [self raiseOverlayWindow];
      _overlayWindow.hidden = NO;
    }
  }
}

- (void)removeLaunchCoverAfter:(NSTimeInterval)delay
{
  GHOSTNativeLaunchCover *cover = _launchCover;
  _launchCover = nil;
  if (cover == nil) {
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(delay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   [UIView animateWithDuration:0.2
                       animations:^{
                         cover.alpha = 0.0;
                       }
                       completion:^(BOOL) {
                         [cover removeFromSuperview];
                       }];
                 });
}

- (BOOL)isEnabled
{
  return _enabled;
}

- (BOOL)pieActive
{
  return _enabled || _pieSystem;
}

/* ---- Commands (native -> Blender) ---- */

- (void)send:(NSDictionary *)command
{
  GHOST_iosPerfWake(); /* A control acted: the full refresh rate at once. */
  NSData *data = [NSJSONSerialization dataWithJSONObject:command options:0 error:nil];
  if (data == nil) {
    return;
  }
  NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  /* A slider sends a stream of values: keep only the newest for each slider. */
  if ([command[@"cmd"] isEqualToString:@"slider"]) {
    NSString *key = command[@"key"];
    NSIndexSet *stale = [_commands
        indexesOfObjectsPassingTest:^BOOL(NSString *queued, NSUInteger, BOOL *) {
          NSData *queued_data = [queued dataUsingEncoding:NSUTF8StringEncoding];
          NSDictionary *c = [NSJSONSerialization JSONObjectWithData:queued_data
                                                            options:0
                                                              error:nil];
          return [c[@"cmd"] isEqualToString:@"slider"] && [c[@"key"] isEqualToString:key];
        }];
    [_commands removeObjectsAtIndexes:stale];
  }
  [_commands addObject:json];
}

- (NSString *)popCommand
{
  if (_commands.count == 0) {
    return nil;
  }
  NSString *first = _commands.firstObject;
  [_commands removeObjectAtIndex:0];
  return first;
}

- (void)showSculptLookSettings
{
  [self showSettingsSheet:[[GHOSTSculptLookController alloc] init]];
}

- (void)showViewportBackgroundSettings
{
  [self showSettingsSheet:[[GHOSTViewportBackgroundController alloc] init]];
}

/** A settings sheet that leaves the viewport visible (its changes show live behind it). */
- (void)showSettingsSheet:(UIViewController *)controller
{
  UINavigationController *nav = [[UINavigationController alloc]
      initWithRootViewController:controller];
  nav.modalPresentationStyle = UIModalPresentationFormSheet;
  UISheetPresentationController *sheet = nav.sheetPresentationController;
  if (sheet) {
    sheet.detents = @[ [UISheetPresentationControllerDetent mediumDetent],
                       [UISheetPresentationControllerDetent largeDetent] ];
    /* Keep the viewport visible: the background changes live behind the sheet. */
    sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
    sheet.prefersGrabberVisible = YES;
  }
  [_overlayController presentViewController:nav animated:YES completion:nil];
}

- (void)sendOperator:(NSString *)idname
{
  [self send:@{@"cmd" : @"op", @"id" : idname}];
}

/* ---- Files (iCloud Drive) ---- */

/** Shows the Files picker; `done` gets the picked URL (its access taken). */
- (void)presentPicker:(UIDocumentPickerViewController *)picker done:(void (^)(NSURL *url))done
{
  picker.directoryURL = files_start_folder();
  picker.shouldShowFileExtensions = YES;
  _pickerDelegate = [[GHOSTDocumentPickerDelegate alloc] init];
  __weak GHOSTNativeUI *weak_self = self;
  _pickerDelegate.onPick = ^(NSURL *url) {
    files_access(url);
    done(url);
    GHOSTNativeUI *s = weak_self;
    if (s) {
      s->_pickerDelegate = nil;
    }
  };
  picker.delegate = _pickerDelegate;
  [_overlayController presentViewController:picker animated:YES completion:nil];
}

/** The first time: the user picks the folder Blender may open and save in (iCloud Drive). */
- (void)withFilesAccess:(void (^)(void))then
{
  if (files_root() != nil) {
    then();
    return;
  }
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:@"Allow iCloud Drive"
                       message:@"Choose iCloud Drive (open it and tap Open at its top level) so "
                               @"Blender can open and save files anywhere in it. You only do this "
                               @"once."
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  __weak GHOSTNativeUI *weak_self = self;
  [alert addAction:[UIAlertAction
                       actionWithTitle:@"Choose"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *) {
                                 GHOSTNativeUI *s = weak_self;
                                 UIDocumentPickerViewController *picker =
                                     [[UIDocumentPickerViewController alloc]
                                         initForOpeningContentTypes:@[ UTTypeFolder ]];
                                 [s presentPicker:picker
                                             done:^(NSURL *url) {
                                               files_set_root(url);
                                               files_remember_folder(url);
                                               then();
                                             }];
                               }]];
  [_overlayController presentViewController:alert animated:YES completion:nil];
}

/** Picks a file of these types (made available offline first) and hands over its path. */
- (void)pickFileOfTypes:(NSArray<UTType *> *)types done:(void (^)(NSString *path))done
{
  [self withFilesAccess:^{
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:types
                            asCopy:NO];
    [self presentPicker:picker
                   done:^(NSURL *url) {
                     files_remember_folder(url.URLByDeletingLastPathComponent);
                     /* An iCloud file may still be in the cloud: coordinated reading downloads
                      * it first. */
                     dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                       NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] init];
                       __block NSString *path = nil;
                       [coordinator coordinateReadingItemAtURL:url
                                                       options:0
                                                         error:nil
                                                    byAccessor:^(NSURL *readable) {
                                                      path = readable.path;
                                                    }];
                       dispatch_async(dispatch_get_main_queue(), ^{
                         done(path ?: url.path);
                       });
                     });
                   }];
  }];
}

- (void)openFileFromFiles
{
  /* -=S=- (editors, 12-09): any file, the name checked after the pick. A picker given the
   * .blend types greys out every file whose type as its file provider reports it is not one of
   * them: a third-party provider (Google Drive, Dropbox, OneDrive) types a file by its own MIME
   * type, not by its name, so every .blend there was dimmed. */
  __weak GHOSTNativeUI *weak_self = self;
  [self pickFileOfTypes:@[ UTTypeItem ]
                   done:^(NSString *path) {
                     GHOSTNativeUI *s = weak_self;
                     if (s == nil) {
                       return;
                     }
                     /* A .blend, or one of Blender's backups (.blend1, .blend2, ...), as Open's
                      * own filter takes them; any case. */
                     NSString *ext = path.pathExtension.lowercaseString;
                     NSString *digits = [ext hasPrefix:@"blend"] ? [ext substringFromIndex:5] : nil;
                     const bool is_blend =
                         digits != nil &&
                         [digits stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet]
                                 .length == 0;
                     if (is_blend) {
                       [s send:@{@"cmd" : @"open_file", @"path" : path}];
                       return;
                     }
                     UIAlertController *alert = [UIAlertController
                         alertControllerWithTitle:[NSString stringWithFormat:@"\u201c%@\u201d isn\u2019t a Blender file",
                                                                             path.lastPathComponent]
                                          message:@"Choose a .blend file."
                                   preferredStyle:UIAlertControllerStyleAlert];
                     [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                               style:UIAlertActionStyleCancel
                                                             handler:nil]];
                     UIAlertAction *again = [UIAlertAction
                         actionWithTitle:@"Choose Another\u2026"
                                   style:UIAlertActionStyleDefault
                                 handler:^(UIAlertAction *) {
                                   [weak_self openFileFromFiles];
                                 }];
                     [alert addAction:again];
                     alert.preferredAction = again;
                     [s->_overlayController presentViewController:alert animated:YES completion:nil];
                   }];
}

/** Save As: a folder from the Files picker, then the file's name. */
- (void)saveFileAs
{
  __weak GHOSTNativeUI *weak_self = self;
  [self withFilesAccess:^{
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[ UTTypeFolder ]];
    [weak_self presentPicker:picker
                        done:^(NSURL *folder) {
                          files_remember_folder(folder);
                          [weak_self askFileNameIn:folder];
                        }];
  }];
}

- (void)askFileNameIn:(NSURL *)folder
{
  NSString *current = str(_state[@"file"], @"");
  if (current.length == 0 || [current isEqualToString:@"Untitled"]) {
    current = @"untitled.blend";
  }
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:@"Save As"
                       message:folder.lastPathComponent
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
    field.text = current.stringByDeletingPathExtension;
    field.placeholder = @"Name";
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
  }];
  __weak UIAlertController *weak_alert = alert;
  __weak GHOSTNativeUI *weak_self = self;
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  [alert addAction:[UIAlertAction
                       actionWithTitle:@"Save"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *) {
                                 NSString *name = [weak_alert.textFields.firstObject.text
                                     stringByTrimmingCharactersInSet:NSCharacterSet
                                                                         .whitespaceCharacterSet];
                                 if (name.length == 0) {
                                   return;
                                 }
                                 if (![name.pathExtension.lowercaseString isEqualToString:@"blend"]) {
                                   name = [name stringByAppendingPathExtension:@"blend"];
                                 }
                                 NSString *path = [folder.path stringByAppendingPathComponent:name];
                                 [weak_self saveTo:path];
                               }]];
  [_overlayController presentViewController:alert animated:YES completion:nil];
}

/** Saves to the path, asking first when a file is there already. */
/** The three interfaces (SHARiT's own checked); another one asks first, as Preferences does:
 * the file is saved and the interface restarts in it. */
- (UIMenu *)interfaceMenu
{
  __weak GHOSTNativeUI *weak_self = self;
  NSArray<NSArray<NSString *> *> *styles = @[
    @[ @"CLASSIC", @"Desktop", @"rectangle.on.rectangle" ],
    @[ @"TOUCH", @"Touch", @"hand.tap" ],
    @[ @"NATIVE_IOS", @"-=S=-", @"sparkles.rectangle.stack" ],
  ];
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  for (NSArray<NSString *> *style in styles) {
    NSString *identifier = style[0], *name = style[1];
    UIAction *action = [UIAction actionWithTitle:name
                                           image:[UIImage systemImageNamed:style[2]]
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self askSwitchInterface:identifier name:name];
                                         }];
    if ([identifier isEqualToString:@"NATIVE_IOS"]) {
      action.state = UIMenuElementStateOn;
      action.accessibilityLabel = @"S"; /* -=S=-: VoiceOver says the name, not the dashes. */
    }
    [items addObject:action];
  }
  UIMenu *menu = [UIMenu menuWithTitle:@"Interface"
                                 image:[UIImage systemImageNamed:@"rectangle.3.group"]
                            identifier:nil
                               options:0
                              children:items];
  return menu;
}

- (void)askSwitchInterface:(NSString *)identifier name:(NSString *)name
{
  if ([identifier isEqualToString:@"NATIVE_IOS"]) {
    return; /* Already SHARiT. */
  }
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:[NSString stringWithFormat:@"Switch to %@?", name]
                       message:[NSString stringWithFormat:
                                         @"Your file is saved and the interface restarts in %@.",
                                         name]
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  __weak GHOSTNativeUI *weak_self = self;
  UIAlertAction *restart = [UIAlertAction actionWithTitle:@"Save and Restart"
                                                    style:UIAlertActionStyleDefault
                                                  handler:^(UIAlertAction *) {
                                                    [weak_self send:@{
                                                      @"cmd" : @"interface",
                                                      @"value" : identifier
                                                    }];
                                                  }];
  [alert addAction:restart];
  alert.preferredAction = restart;
  [_overlayController presentViewController:alert animated:YES completion:nil];
}

- (void)saveTo:(NSString *)path
{
  if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
    [self send:@{@"cmd" : @"save_as", @"path" : path}];
    return;
  }
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:[NSString stringWithFormat:@"Replace “%@”?", path.lastPathComponent]
                       message:@"A file with this name is already in the folder."
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  __weak GHOSTNativeUI *weak_self = self;
  [alert addAction:[UIAlertAction actionWithTitle:@"Replace"
                                            style:UIAlertActionStyleDestructive
                                          handler:^(UIAlertAction *) {
                                            [weak_self send:@{@"cmd" : @"save_as", @"path" : path}];
                                          }]];
  [_overlayController presentViewController:alert animated:YES completion:nil];
}

/** Save: where the file is (a new file: Save As). */
- (void)saveFile
{
  NSString *path = str(_state[@"filepath"], @"");
  if (path.length == 0) {
    [self saveFileAs];
    return;
  }
  [self withFilesAccess:^{
    [self sendOperator:@"wm.save_mainfile"];
  }];
}

/* ---- Building the controls ---- */

/** The accent orange. */
static UIColor *accent_color()
{
  return [UIColor colorWithRed:0.969 green:0.627 blue:0.118 alpha:1.0];
}



/**
 * Liquid Glass (iPadOS 26): the controls' layer, floating over the viewport. Regular glass, its
 * corners concentric with the screen's (at least `corner_radius`); before iPadOS 26 the chrome
 * material it replaces.
 */
/** -=S=- (12-08): the canvas behind the controls is light (Grease Pencil's white one): glass
 * with no tint of its own is pinned dark, as the kit's (`SKTheme.lightCanvas`). Set by
 * #GHOST_iosSetLightCanvas. */
static bool g_light_canvas = false;

/** The near-black tint of the kit's dark glass ("obsidian": `SKTheme.obsidianTint`). */
static UIColor *obsidian_tint()
{
  return [UIColor colorWithRed:14.0 / 255.0 green:14.0 / 255.0 blue:18.0 / 255.0 alpha:0.62];
}

/** Glass views made with no tint, by interactive or not: given their effect again when the
 * canvas turns light or dark. */
static NSHashTable<UIVisualEffectView *> *plain_glass_views(BOOL interactive)
{
  static NSHashTable *plain = [NSHashTable weakObjectsHashTable];
  static NSHashTable *plain_interactive = [NSHashTable weakObjectsHashTable];
  return interactive ? plain_interactive : plain;
}

static UIVisualEffect *glass_effect(BOOL interactive, UIColor *tint)
{
  if (@available(iOS 26.0, *)) {
    UIGlassEffect *glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    glass.interactive = interactive;
    glass.tintColor = tint ?: (g_light_canvas ? obsidian_tint() : nil);
    return glass;
  }
  return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
}

/** Corners concentric with the container's (the screen's), never under `minimum`. */
static void set_concentric_corners(UIView *view, CGFloat minimum)
{
  if (@available(iOS 26.0, *)) {
    view.cornerConfiguration = [UICornerConfiguration
        configurationWithUniformRadius:[UICornerRadius
                                           containerConcentricRadiusWithMinimum:minimum]];
    return;
  }
  view.layer.cornerRadius = minimum;
  view.layer.cornerCurve = kCACornerCurveContinuous;
}

/** Capsule corners (a toolbar group, a meter). */
static void set_capsule_corners(UIView *view, CGFloat height)
{
  if (@available(iOS 26.0, *)) {
    view.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
    return;
  }
  view.layer.cornerRadius = height * 0.5;
  view.layer.cornerCurve = kCACornerCurveContinuous;
}

static UIVisualEffectView *make_material_view(CGFloat corner_radius)
{
  UIVisualEffectView *view = [[UIVisualEffectView alloc] initWithEffect:glass_effect(NO, nil)];
  [plain_glass_views(NO) addObject:view];
  view.overrideUserInterfaceStyle = g_light_canvas ? UIUserInterfaceStyleDark :
                                                     UIUserInterfaceStyleUnspecified;
  view.translatesAutoresizingMaskIntoConstraints = NO;
  set_concentric_corners(view, corner_radius);
  view.clipsToBounds = YES;
  return view;
}

/** Glass groups that merge when they come within `spacing` (Apple's glass container). */
static UIVisualEffectView *make_glass_container(CGFloat spacing)
{
  UIVisualEffect *effect = nil;
  if (@available(iOS 26.0, *)) {
    UIGlassContainerEffect *container = [[UIGlassContainerEffect alloc] init];
    container.spacing = spacing;
    effect = container;
  }
  UIVisualEffectView *view = [[UIVisualEffectView alloc] initWithEffect:effect];
  view.translatesAutoresizingMaskIntoConstraints = NO;
  return view;
}

/**
 * A toolbar group: one glass capsule holding a row of plain buttons (Apple's grouped bar items).
 * The symbols take the label color (no accent on glyphs); the group hides when all its buttons
 * do.
 */
static UIVisualEffectView *make_glass_group(NSArray<UIView *> *items)
{
  UIVisualEffectView *group = [[UIVisualEffectView alloc] initWithEffect:glass_effect(YES, nil)];
  [plain_glass_views(YES) addObject:group];
  group.overrideUserInterfaceStyle = g_light_canvas ? UIUserInterfaceStyleDark :
                                                      UIUserInterfaceStyleUnspecified;
  group.translatesAutoresizingMaskIntoConstraints = NO;
  group.tintColor = UIColor.labelColor;
  set_capsule_corners(group, 48.0);
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:items];
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  stack.alignment = UIStackViewAlignmentCenter;
  stack.spacing = 0;
  [group.contentView addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [group.heightAnchor constraintEqualToConstant:48.0],
    [stack.centerYAnchor constraintEqualToAnchor:group.contentView.centerYAnchor],
    [stack.leadingAnchor constraintEqualToAnchor:group.contentView.leadingAnchor constant:4.0],
    [stack.trailingAnchor constraintEqualToAnchor:group.contentView.trailingAnchor constant:-4.0],
  ]];
  return group;
}

/** A group shows while any of its buttons does. */
static void update_group_visibility(UIView *group, NSArray<UIView *> *items)
{
  BOOL any = NO;
  for (UIView *item in items) {
    any |= !item.hidden;
  }
  if (group.hidden == any) {
    group.hidden = !any;
  }
}

static UIButton *make_symbol_button(NSString *symbol, NSString *accessibility_label)
{
  UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
  config.image = [UIImage systemImageNamed:symbol];
  config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration
      configurationWithPointSize:18
                          weight:UIImageSymbolWeightMedium];
  UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
  button.translatesAutoresizingMaskIntoConstraints = NO;
  button.accessibilityLabel = accessibility_label;
  button.pointerInteractionEnabled = YES;
  [button.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
  [button.heightAnchor constraintEqualToConstant:44].active = YES;
  return button;
}

/** A workspace's name as the native interface shows it ("Modeling" is "Model", "Sculpting"
 * "Sculpt"). */
static NSString *workspace_display_name(NSString *name)
{
  if ([name isEqualToString:@"Sculpting"]) {
    return @"Sculpt";
  }
  if ([name isEqualToString:@"Modeling"]) {
    return @"Model";
  }
  return name;
}

static UIButton *make_menu_button(NSString *title, NSString *symbol, BOOL prominent)
{
  UIButtonConfiguration *config = prominent ? [UIButtonConfiguration tintedButtonConfiguration] :
                                              [UIButtonConfiguration plainButtonConfiguration];
  config.title = title;
  if (symbol) {
    config.image = [UIImage systemImageNamed:symbol];
    config.imagePadding = 6;
    config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration
        configurationWithPointSize:15
                            weight:UIImageSymbolWeightMedium];
  }
  config.indicator = UIButtonConfigurationIndicatorPopup;
  config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  UIButton *button = [GHOSTMenuButton buttonWithConfiguration:config primaryAction:nil];
  button.translatesAutoresizingMaskIntoConstraints = NO;
  button.showsMenuAsPrimaryAction = YES;
  button.changesSelectionAsPrimaryAction = NO;
  button.pointerInteractionEnabled = YES;
  [button.heightAnchor constraintEqualToConstant:36].active = YES;
  return button;
}

- (void)buildIfNeeded
{
  UIWindow *host = _host;
  if (_container != nil || host == nil) {
    return;
  }

  UIWindowScene *scene = host.windowScene;
  if (scene == nil) {
    return;
  }

  _container = [[GHOSTNativePassthroughView alloc] initWithFrame:host.bounds];
  _container.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                UIViewAutoresizingFlexibleHeight;
  _container.backgroundColor = UIColor.clearColor;

  /* Buttons show their menus from the view controller that owns them, so the controls get a
   * window and view controller of their own, just above Blender's window. */
  _overlayController = [[UIViewController alloc] init];
  _overlayController.view = _container;
  _overlayWindow = [[GHOSTNativeOverlayWindow alloc] initWithWindowScene:scene];
  _overlayWindow.frame = host.frame;
  _overlayWindow.backgroundColor = UIColor.clearColor;
  [self raiseOverlayWindow];
  _overlayWindow.rootViewController = _overlayController;
  _overlayWindow.hidden = YES;
  /* SBrush look: dark controls with orange accents. */
  _overlayWindow.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  _overlayWindow.tintColor = accent_color();

  [self buildTopBar];
  [self buildToolPalette];
  [self buildBrushPanel];
}

- (void)buildTopBar
{
  /* Liquid Glass: no bar, the viewport runs to the top edge; the controls float over it in
   * groups (File and Undo / Redo, the workspace, the tools and settings). */
  _topBar = [[GHOSTNativePassthroughView alloc] init];
  _topBar.translatesAutoresizingMaskIntoConstraints = NO;
  _topBar.backgroundColor = UIColor.clearColor;
  [_container addSubview:_topBar];

  UILayoutGuide *safe = _container.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [_topBar.topAnchor constraintEqualToAnchor:_container.topAnchor],
    [_topBar.leadingAnchor constraintEqualToAnchor:_container.leadingAnchor],
    [_topBar.trailingAnchor constraintEqualToAnchor:_container.trailingAnchor],
    [_topBar.bottomAnchor constraintEqualToAnchor:safe.topAnchor constant:52],
  ]];

  __weak GHOSTNativeUI *weak_self = self;

  /* Icon only (no words on the native interface). */
  _fileButton = make_menu_button(nil, @"doc", NO);
  _fileButton.accessibilityLabel = @"File";
  _fileButton.toolTip = @"File";
  _undoButton = make_symbol_button(@"arrow.uturn.backward", @"Undo");
  [_undoButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                 [weak_self tapUndo:YES];
               }]
        forControlEvents:UIControlEventTouchUpInside];
  _redoButton = make_symbol_button(@"arrow.uturn.forward", @"Redo");
  [_redoButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                 [weak_self tapUndo:NO];
               }]
        forControlEvents:UIControlEventTouchUpInside];

  /* Apple's Close: the symbol alone, never the word. */
  _closeRenderButton = make_symbol_button(@"xmark", @"Close Render");
  _closeRenderButton.hidden = YES;
  [_closeRenderButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                        [weak_self send:@{@"cmd" : @"render_close"}];
                      }]
               forControlEvents:UIControlEventTouchUpInside];

  _modeButton = make_menu_button(@"Object Mode", @"cube", YES);
  /* Text only: the one place with words (the workspace names). */
  _workspaceButton = make_menu_button(@"Layout", nil, NO);

  _brushesButton = make_symbol_button(@"square.grid.2x2", @"Brushes");
  [_brushesButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                    [weak_self send:@{@"cmd" : @"asset_shelf"}];
                  }]
           forControlEvents:UIControlEventTouchUpInside];
  _renderButton = make_symbol_button(@"camera.aperture", @"Render");
  [_renderButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                   [weak_self send:@{@"cmd" : @"render"}];
                 }]
          forControlEvents:UIControlEventTouchUpInside];
  _proportionalButton = make_symbol_button(@"circle.dotted.circle", @"Proportional Editing");
  _proportionalButton.toolTip = @"Proportional Editing";
  [_proportionalButton addAction:[UIAction actionWithHandler:^(UIAction *) {
                         [weak_self send:@{@"cmd" : @"proportional"}];
                       }]
                forControlEvents:UIControlEventTouchUpInside];
  _proportionalButton.hidden = YES;
  /* The transform orientation, always beside the gear: a menu of Blender's orientations. */
  _orientationButton = make_symbol_button(@"globe", @"Transform Orientation");
  _orientationButton.toolTip = @"Transform Orientation";
  _orientationButton.showsMenuAsPrimaryAction = YES;
  [self updateOrientationMenu:@"GLOBAL"];
  /* Mesh symmetry (sculpt and edit mode mirror by it), beside the orientation. -=S=- (12-09,
   * the user: "if I just tap it, I want it to automatically just go to X symmetry ... if you want
   * to change that, you can hold down the butterfly and then change it to Y or Z or something
   * else"): a tap switches the mesh's mirror (#symmetryTapped:event:), a hold opens the menu of
   * the three axes (the system's own hold: the menu is no longer the button's primary action),
   * which stays open, so several can be turned on in one go. As Touch's Symmetry button. */
  _symmetryButton = make_symbol_button(
      @"arrow.left.and.right.righttriangle.left.righttriangle.right", @"Symmetry");
  _symmetryButton.toolTip = @"Symmetry";
  _symmetryButton.showsMenuAsPrimaryAction = NO;
  [_symmetryButton addTarget:self
                      action:@selector(symmetryTapped:event:)
            forControlEvents:UIControlEventPrimaryActionTriggered];
  if (@available(iOS 17.0, *)) {
    _symmetryButton.accessibilityTraits = UIAccessibilityTraitButton |
                                          UIAccessibilityTraitToggleButton;
  }
  _symmetryButton.accessibilityHint = @"Touch and hold for options.";
  {
    /* VoiceOver reaches the hold's menu without a hold: the three axes as actions. */
    __weak GHOSTNativeUI *weak_ui = self;
    _symmetryButton.accessibilityCustomActions = @[ [[UIAccessibilityCustomAction alloc]
        initWithName:@"Symmetry Options"
        actionHandler:^BOOL(UIAccessibilityCustomAction *) {
          return [weak_ui symmetryOptionsForVoiceOver];
        }] ];
  }
  _symmetryButton.hidden = YES;
  [self updateSymmetryMenu:@""];
  _settingsButton = make_symbol_button(@"gearshape", @"Settings");
  _settingsButton.showsMenuAsPrimaryAction = YES;
  _settingsButton.menu = [UIMenu menuWithChildren:@[
    [UIAction actionWithTitle:@"Preferences"
                        image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                   identifier:nil
                      handler:^(UIAction *) {
                        [weak_self send:@{@"cmd" : @"preferences"}];
                      }],
    [UIAction actionWithTitle:@"Viewport Background"
                        image:[UIImage systemImageNamed:@"circle.lefthalf.filled"]
                   identifier:nil
                      handler:^(UIAction *) {
                        [weak_self showViewportBackgroundSettings];
                      }],
    [UIAction actionWithTitle:@"Brush & Material"
                        image:[UIImage systemImageNamed:@"paintbrush.pointed"]
                   identifier:nil
                      handler:^(UIAction *) {
                        [weak_self showSculptLookSettings];
                      }],
    [self interfaceMenu],
  ]];

  /* Undo and redo are the two- and three-finger taps: no buttons for them. The right holds the
   * transform orientation (and the mode's own toggles), and the gear in a glass of its own at the
   * very right, as in the other interfaces (the user, 12-06). */
  _undoButton.hidden = YES;
  _redoButton.hidden = YES;
  _leftGroup = make_glass_group(@[ _fileButton ]);
  _settingsGroup = make_glass_group(@[ _settingsButton ]);
  _closeGroup = make_glass_group(@[ _closeRenderButton ]);
  /* Words (the workspace name) in a group of their own: never mixed with symbols. */
  _workspaceGroup = make_glass_group(@[ _modeButton, _workspaceButton ]);
  _rightGroup = make_glass_group(@[
    _proportionalButton, _brushesButton, _renderButton, _symmetryButton, _orientationButton
  ]);
  UIVisualEffectView *center_glass = make_glass_container(12.0);
  UIStackView *center = [[UIStackView alloc] initWithArrangedSubviews:@[ _closeGroup, _workspaceGroup ]];
  center.translatesAutoresizingMaskIntoConstraints = NO;
  center.spacing = 8;
  center.alignment = UIStackViewAlignmentCenter;
  [center_glass.contentView addSubview:center];
  [NSLayoutConstraint activateConstraints:@[
    [center.topAnchor constraintEqualToAnchor:center_glass.contentView.topAnchor],
    [center.bottomAnchor constraintEqualToAnchor:center_glass.contentView.bottomAnchor],
    [center.leadingAnchor constraintEqualToAnchor:center_glass.contentView.leadingAnchor],
    [center.trailingAnchor constraintEqualToAnchor:center_glass.contentView.trailingAnchor],
  ]];
  for (UIView *view in @[ _leftGroup, center_glass, _rightGroup, _settingsGroup ]) {
    [_topBar addSubview:view];
    [view.bottomAnchor constraintEqualToAnchor:_topBar.bottomAnchor constant:-2].active = YES;
  }
  [NSLayoutConstraint activateConstraints:@[
    [_leftGroup.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
    [center_glass.centerXAnchor constraintEqualToAnchor:_topBar.centerXAnchor],
    [_settingsGroup.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
    [_rightGroup.trailingAnchor constraintEqualToAnchor:_settingsGroup.leadingAnchor constant:-8],
  ]];
}

- (void)buildToolPalette
{
  _toolPalette = make_material_view(16);
  [_container addSubview:_toolPalette];

  /* Scrolls when a mode has more tools than fit (Sculpt Mode has about twenty). */
  _toolScroll = [[UIScrollView alloc] init];
  _toolScroll.translatesAutoresizingMaskIntoConstraints = NO;
  _toolScroll.showsVerticalScrollIndicator = NO;
  _toolScroll.alwaysBounceVertical = NO;
  [_toolPalette.contentView addSubview:_toolScroll];

  _toolStack = [[UIStackView alloc] init];
  _toolStack.axis = UILayoutConstraintAxisVertical;
  _toolStack.spacing = 2;
  _toolStack.translatesAutoresizingMaskIntoConstraints = NO;
  [_toolScroll addSubview:_toolStack];

  UILayoutGuide *safe = _container.safeAreaLayoutGuide;
  UILayoutGuide *content = _toolScroll.contentLayoutGuide;
  /* As tall as the tools, but never past the screen. */
  NSLayoutConstraint *fit = [_toolScroll.heightAnchor
      constraintEqualToAnchor:_toolStack.heightAnchor];
  fit.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    [_toolPalette.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
    [_toolPalette.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor constant:26],
    [_toolPalette.topAnchor constraintGreaterThanOrEqualToAnchor:_topBar.bottomAnchor constant:12],
    [_toolPalette.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-12],
    [_toolScroll.topAnchor constraintEqualToAnchor:_toolPalette.contentView.topAnchor constant:6],
    [_toolScroll.bottomAnchor constraintEqualToAnchor:_toolPalette.contentView.bottomAnchor
                                             constant:-6],
    [_toolScroll.leadingAnchor constraintEqualToAnchor:_toolPalette.contentView.leadingAnchor
                                              constant:6],
    [_toolScroll.trailingAnchor constraintEqualToAnchor:_toolPalette.contentView.trailingAnchor
                                               constant:-6],
    fit,
    [_toolStack.topAnchor constraintEqualToAnchor:content.topAnchor],
    [_toolStack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    [_toolStack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
    [_toolStack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    [_toolStack.widthAnchor constraintEqualToAnchor:_toolScroll.frameLayoutGuide.widthAnchor],
  ]];
}

- (void)buildBrushPanel
{
  _brushPanel = make_material_view(22);
  [_container addSubview:_brushPanel];
  _sliderStack = [[UIStackView alloc] init];
  _sliderStack.axis = UILayoutConstraintAxisVertical;
  _sliderStack.spacing = 10;
  _sliderStack.translatesAutoresizingMaskIntoConstraints = NO;
  [_brushPanel.contentView addSubview:_sliderStack];

  UILayoutGuide *safe = _container.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [_brushPanel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
    [_brushPanel.topAnchor constraintEqualToAnchor:_topBar.bottomAnchor constant:12],
    [_brushPanel.widthAnchor constraintEqualToConstant:240],
    [_sliderStack.topAnchor constraintEqualToAnchor:_brushPanel.contentView.topAnchor constant:12],
    [_sliderStack.bottomAnchor constraintEqualToAnchor:_brushPanel.contentView.bottomAnchor
                                              constant:-12],
    [_sliderStack.leadingAnchor constraintEqualToAnchor:_brushPanel.contentView.leadingAnchor
                                               constant:14],
    [_sliderStack.trailingAnchor constraintEqualToAnchor:_brushPanel.contentView.trailingAnchor
                                                constant:-14],
  ]];
}

/* ---- Actions ---- */

- (void)tapUndo:(BOOL)undo
{
  [_impactHaptic impactOccurred];
  [self sendOperator:undo ? @"ed.undo" : @"ed.redo"];
}

- (void)selectTool:(NSString *)idname
{
  [_selectionHaptic selectionChanged];
  [self send:@{@"cmd" : @"tool", @"value" : idname}];
}

- (void)pencilDoubleTap
{
  if (![self pieActive]) {
    return;
  }
  [_selectionHaptic selectionChanged];
  if (GHOSTPieStore *store = [self pieStore]) {
    if (NSDictionary *previous = [store pickPrevious]) {
      [self activateEntry:previous];
      return;
    }
  }
  [self send:@{@"cmd" : @"tool_previous"}];
}

/* ---- State (Blender -> native) ---- */

- (void)setEnabled:(BOOL)enabled
{
  [self buildIfNeeded];
  _enabled = enabled;
  [NSUserDefaults.standardUserDefaults setBool:enabled forKey:last_enabled_key];
  /* Blender has hidden its own panels (Focus Mode) by now: give it a few frames to draw them away,
   * then lift the cover. Classic: lift it at once. */
  [self removeLaunchCoverAfter:enabled ? 0.35 : 0.0];
  [self applyShown];
  if (!enabled) {
    [self hidePencilPicker];
  }
}

- (void)setPieSystem:(BOOL)on
{
  if (on == _pieSystem) {
    return;
  }
  [self buildIfNeeded];
  _pieSystem = on;
  [self applyShown];
}

/** The window is up while the style's controls or the pie system are on. With the pie system
 * alone (Touch) the style's controls stay hidden: the window then holds only the pie and the
 * quick meters when they are up, and a touch anywhere else falls through to the windows below
 * (#GHOSTNativeOverlayWindow). Its level stays one above Blender's windows, so above Touch's
 * controls, which sit half a level above them. */
- (void)applyShown
{
  const BOOL active = [self pieActive];
  if (_overlayWindow != nil) {
    UIWindow *host = _host;
    if (host != nil) {
      _overlayWindow.frame = host.frame;
    }
    [self raiseOverlayWindow];
    /* Shown without becoming the key window: Blender's window keeps the keyboard. */
    _overlayWindow.hidden = !active;
  }
  const BOOL chrome_hidden = !_enabled;
  _topBar.hidden = chrome_hidden;
  if (chrome_hidden) {
    /* (Shown again by the state's updates when the style comes back.) */
    _toolPalette.hidden = YES;
    _brushPanel.hidden = YES;
    _closeRenderButton.hidden = YES;
    /* The state's updates build them again when the style's controls come back. */
    _toolsSignature = nil;
    _slidersSignature = nil;
  }
  if (active) {
    if (_padLink == nil) {
      [self startGamepadPolling];
    }
  }
  else {
    [self stopGamepadPolling];
    [self hideQuickSlider];
    [_pie close];
  }
}

static NSString *str(id value, NSString *fallback)
{
  return [value isKindOfClass:[NSString class]] ? (NSString *)value : fallback;
}

static NSArray *arr(id value)
{
  return [value isKindOfClass:[NSArray class]] ? (NSArray *)value : @[];
}

- (void)applyStateJSON:(NSString *)json
{
  NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
  NSDictionary *state = data ? [NSJSONSerialization JSONObjectWithData:data
                                                               options:0
                                                                 error:nil] :
                               nil;
  if (![state isKindOfClass:[NSDictionary class]]) {
    return;
  }
  [self buildIfNeeded];
  _state = state;
  if (![self pieActive]) {
    return;
  }
  if (_enabled) {
    [self updateTopBar];
    [self updateTools];
    [self updateSliders];
  }
  NSDictionary *pie = [self pieState];
  if (_pie != nil) {
    if (pie == nil) {
      [_pie close]; /* Left Sculpt Mode. */
    }
    else {
      [_pie updatePie:pie];
    }
  }
}

/** The pie for what's being done: Sculpt Mode's, Edit Mesh's (modeling) or one of Grease
 * Pencil's, else nil. */
- (GHOSTPieStore *)pieStore
{
  NSString *context = str(_state[@"pie_context"], @"");
  if ([context isEqualToString:@"sculpt"]) {
    if (_pieStore == nil) {
      _pieStore = [[GHOSTPieStore alloc] init];
    }
    return _pieStore;
  }
  if ([context isEqualToString:@"edit_mesh"]) {
    if (_modelPieStore == nil) {
      _modelPieStore = [[GHOSTPieStore alloc] initWithFile:@"ios_model_pie.json"
                                                  defaults:^NSMutableDictionary * {
                                                    return pie_model_default_config();
                                                  }];
    }
    return _modelPieStore;
  }
  /* (-=S=- sculpt, 12-09) Grease Pencil's modes: a pie and a file each. */
  if (NSMutableDictionary * (^defaults)(void) = pie_gpencil_defaults(context)) {
    if (_gpencilPieStores == nil) {
      _gpencilPieStores = [NSMutableDictionary dictionary];
    }
    if (_gpencilPieStores[context] == nil) {
      _gpencilPieStores[context] = [[GHOSTPieStore alloc]
          initWithFile:[NSString stringWithFormat:@"ios_%@_pie.json", context]
              defaults:defaults];
    }
    return _gpencilPieStores[context];
  }
  return nil;
}

/** Modeling: going to the select mode of the palette showing (Vertex, Edge, Face), if not in
 * it already. The Mesh and Transform palettes leave the mode alone. */
- (void)selectModeOfShownPalette
{
  if (![str(_state[@"pie_context"], @"") isEqualToString:@"edit_mesh"]) {
    return;
  }
  NSDictionary *modes = @{@"Vertex" : @"VERT", @"Edge" : @"EDGE", @"Face" : @"FACE"};
  NSString *wanted = modes[[[self pieStore] activePaletteName]];
  if (wanted && ![wanted isEqualToString:str(_state[@"select_mode"], @"")]) {
    [self send:@{@"cmd" : @"select_mode", @"value" : wanted}];
    /* (The pie's own change: it reopens where it was, on this palette.) */
    [[self pieStore] keepValue:wanted forKey:@"select_mode_seen"];
  }
}

/** The pie's state (Sculpt Mode, Edit Mesh), nil when there is no pie. */
- (NSDictionary *)pieState
{
  GHOSTPieStore *store = [self pieStore];
  if (store == nil) {
    return nil;
  }
  NSDictionary *current = [_state[@"current_entry"] isKindOfClass:[NSDictionary class]] ?
                              _state[@"current_entry"] :
                              nil;
  return [store pieStateWithCurrent:current];
}

/** Has Blender activate a palette entry (a brush asset or a tool). */
- (void)activateEntry:(NSDictionary *)entry
{
  if (entry != nil) {
    [self send:@{@"cmd" : @"activate", @"entry" : entry}];
  }
}

/** A command from the pie: palettes change here, a pick activates in Blender. */
- (void)pieCommand:(NSDictionary *)command
{
  if (![command[@"cmd"] hasPrefix:@"pie_"]) {
    [self send:command];
    return;
  }
  GHOSTPieStore *store = [self pieStore];
  if (store == nil) {
    return;
  }
  NSDictionary *current = [_state[@"current_entry"] isKindOfClass:[NSDictionary class]] ?
                              _state[@"current_entry"] :
                              nil;
  NSDictionary *picked = [store handleCommand:command current:current];
  if (picked != nil) {
    /* Modeling: an entry from the Vertex, Edge or Face palette runs in that select mode. */
    [self selectModeOfShownPalette];
  }
  [self activateEntry:picked];
  if (_pie != nil) {
    if (NSDictionary *pie = [self pieState]) {
      [_pie updatePie:pie];
    }
  }
}

- (void)openPie:(NSDictionary *)pie at:(CGPoint)point hasPoint:(BOOL)has_point
{
  /* Every pie opens where it was last used (its palette is kept in its file: -=S=- 12-07, the
   * user: "when I reopen the pie menu, it starts me exactly where I last was"). Modeling: unless
   * the select mode was changed outside the pie since it last opened (a header button, a
   * script): then on that mode's palette (Vertex, Edge, Face; Mesh when more than one is on). */
  if ([str(_state[@"pie_context"], @"") isEqualToString:@"edit_mesh"]) {
    GHOSTPieStore *store = [self pieStore];
    NSString *select_mode = str(_state[@"select_mode"], @"");
    id seen = [store keptValueForKey:@"select_mode_seen"];
    if (![seen isEqual:select_mode]) {
      NSDictionary *names = @{@"VERT" : @"Vertex", @"EDGE" : @"Edge", @"FACE" : @"Face"};
      [store showPaletteNamed:names[select_mode] ?: @"Mesh"];
    }
    [store keepValue:select_mode forKey:@"select_mode_seen"];
    pie = [self pieState] ?: pie;
  }
  [self hidePencilPicker];
  if (!has_point) {
    point = CGPointMake(CGRectGetMidX(_container.bounds), CGRectGetMidY(_container.bounds));
  }
  _pie = [[GHOSTSculptPieView alloc] initWithFrame:_container.bounds pie:pie center:point];
  _pie.presenter = _overlayController;
  __weak GHOSTNativeUI *weak_self = self;
  _pie.onCommand = ^(NSDictionary *command) {
    [weak_self pieCommand:command];
  };
  __weak GHOSTSculptPieView *weak_pie = _pie;
  _pie.onClose = ^{
    GHOSTNativeUI *s = weak_self;
    if (s && s->_pie == weak_pie) {
      s->_pie = nil;
      s->_pieFromSqueeze = NO;
    }
  };
  [_container addSubview:_pie];
  [_selectionHaptic selectionChanged];
  /* Buttons already held when the pie opens don't count as presses. */
  GHOST_GamepadState pad_state;
  _padButtons = GHOST_ISystem::getGamepadState(pad_state) ? pad_state.buttons : 0;
}

- (void)startGamepadPolling
{
  [self stopGamepadPolling];
  /* Buttons already held when the pie opens don't count as presses. */
  GHOST_GamepadState state;
  _padButtons = GHOST_ISystem::getGamepadState(state) ? state.buttons : 0;
  _padLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(pollGamepad)];
  [_padLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stopGamepadPolling
{
  [_padLink invalidate];
  _padLink = nil;
}

- (void)pollGamepad
{
  GHOST_GamepadState state;
  if (![self pieActive] || !GHOST_ISystem::getGamepadState(state)) {
    [self hideQuickSlider];
    _padButtons = 0;
    return;
  }
  /* L2 is an analog trigger: count it as a button when pressed past half way. */
  uint32_t buttons = state.buttons;
  constexpr uint32_t trigger_bit = 1u << 31;
  if (state.left_trigger > 0.5f) {
    buttons |= trigger_bit;
  }
  const uint32_t pressed = buttons & ~_padButtons;
  const uint32_t released = _padButtons & ~buttons;
  _padButtons = buttons;

  GHOSTSculptPieView *pie = _pie;
  if (pie != nil) {
    [pie gamepadStickX:state.left_x y:state.left_y];
    if (pressed & (GHOST_kGamepadButtonA | GHOST_kGamepadButtonLeftStick)) {
      [pie gamepadSelect];
    }
    else if (pressed & GHOST_kGamepadButtonB) {
      [pie gamepadBack];
    }
    /* Pie palettes (Main, Tools, ...): L1 cycles forward, L2 back (RB forward too). */
    else if (pressed & (GHOST_kGamepadButtonLeftShoulder | GHOST_kGamepadButtonRightShoulder)) {
      [pie nextPalette];
    }
    else if (pressed & trigger_bit) {
      [pie previousPalette];
    }
    return;
  }

  /* Quick meters: L1 Size, L2 Falloff, both together Strength. */
  const uint32_t both_bits = GHOST_kGamepadButtonLeftShoulder | trigger_bit;
  const bool both_held = (buttons & both_bits) == both_bits;

  /* Which meter the held shoulder buttons ask for: L1 Size, L2 Falloff, both Strength. */
  const bool l1_held = (buttons & GHOST_kGamepadButtonLeftShoulder) != 0;
  const bool l2_held = (buttons & trigger_bit) != 0;
  NSString *wanted_meter = both_held ? @"strength" :
                           l1_held   ? @"size" :
                           l2_held   ? @"falloff" :
                                       nil;
  (void)released;

  /* A quick meter is up: it follows the held buttons (pressing or letting go of one switches
   * it) and closes only when neither is held; the stick changes its value. */
  if (_quickPanel != nil) {
    if (wanted_meter == nil) {
      [self hideQuickSlider];
      return;
    }
    if (![wanted_meter isEqualToString:_quickKey]) {
      [self showQuickSlider:wanted_meter button:both_bits];
    }
    [self quickMeterStick:state.left_x];
    return;
  }

  /* Knife cutting: the stick click finishes the cut and leaves the knife (Blender's Enter). */
  if ((pressed & GHOST_kGamepadButtonLeftStick) && [_state[@"knife"] boolValue]) {
    [_impactHaptic impactOccurred];
    [self send:@{@"cmd" : @"knife", @"action" : @"confirm"}];
    return;
  }

  /* Decision 41: the stick click commits the tool, as the squeeze does (outside Sculpt Mode). */
  if ((pressed & GHOST_kGamepadButtonLeftStick) && [_state[@"commit"] boolValue] && _pie == nil) {
    [_impactHaptic impactOccurred];
    [self send:@{@"cmd" : @"commit"}];
    return;
  }

  /* Stick click: open the sculpt pie at the Pencil (or the middle of the screen). */
  if (pressed & GHOST_kGamepadButtonLeftStick) {
    NSDictionary *pie_state = [self pieState];
    if (pie_state != nil) {
      CFTimeInterval when = 0.0;
      const CGPoint at = [self handPoint:&when];
      const BOOL recent = when > 0.0 && CACurrentMediaTime() - when < 30.0;
      [self openPie:pie_state at:at hasPoint:recent];
      _pieFromSqueeze = NO;
      return;
    }
  }

  /* Quick meters under the brush, while held: L1 Size, L2 Falloff, both Strength. */
  if ((pressed & both_bits) && wanted_meter != nil) {
    [self showQuickSlider:wanted_meter button:both_bits];
  }
}

/** -=S=- (sculpt, 12-10): where the hand is for what opens at it (the pie, a quick meter): the
 * Pencil's last point, or working with fingers the finger's when that is later. `r_time` is
 * when it was noted (0: never). */
- (CGPoint)handPoint:(CFTimeInterval *)r_time
{
  const BOOL fingers = [str(_state[@"work_with"], @"PENCIL") isEqualToString:@"FINGERS"];
  if (fingers && _fingerPointTime > _pencilPointTime) {
    *r_time = _fingerPointTime;
    return _fingerPoint;
  }
  *r_time = _pencilPointTime;
  return _pencilPoint;
}

- (void)setFingerPoint:(CGPoint)point
{
  if (_quickPanel != nil) {
    return; /* The brush (and the meter under it) stay put while a meter is up. */
  }
  _fingerPoint = point;
  _fingerPointTime = CACurrentMediaTime();
}

- (void)setPencilPoint:(CGPoint)point
{
  if (_quickPanel != nil) {
    return; /* The brush (and the meter under it) stay put while a meter is up. */
  }
  _pencilPoint = point;
  _pencilPointTime = CACurrentMediaTime();
  /* The quick meter stays anchored under the brush as the Pencil hovers around. */
  [self layoutQuickMeter];
}

- (NSDictionary *)sliderState:(NSString *)key
{
  for (NSDictionary *slider in arr(_state[@"sliders"])) {
    if ([slider isKindOfClass:[NSDictionary class]] && [str(slider[@"key"], @"") isEqualToString:key]) {
      return slider;
    }
  }
  return nil;
}

- (void)showQuickSlider:(NSString *)key button:(uint32_t)button
{
  NSDictionary *slider = [self sliderState:key];
  if (slider == nil || _container == nil) {
    return; /* Not painting or sculpting. */
  }
  /* The value just set from this meter, while Blender's state may not show it yet. */
  double value = [slider[@"value"] doubleValue];
  if (NSArray *recent = _quickRecent[key]) {
    if (CACurrentMediaTime() - [recent[1] doubleValue] < 3.0) {
      value = [recent[0] doubleValue];
    }
  }

  if (_quickPanel != nil) {
    /* Another meter is up: switch it in place (no fade, no new panel). */
    _quickKey = key;
    _quickButton = button;
    _quickInfo = [slider copy];
    _quickNumber = value;
    _quickSent = value;
    _quickTitle.text = str(slider[@"label"], key);
    [self updateQuickMeter];
    [self layoutQuickMeter];
    [_selectionHaptic selectionChanged];
    return;
  }

  _quickKey = key;
  _quickButton = button;
  _quickInfo = [slider copy];
  _quickNumber = value;
  _quickSent = _quickNumber;
  _quickTime = CACurrentMediaTime();

  const CGFloat width = 220.0, height = 58.0, inset = 14.0;
  /* Liquid Glass while the value is being set (Apple: a control takes on glass while it is in
   * use), gone after. */
  _quickPanel = make_material_view(22);
  _quickPanel.translatesAutoresizingMaskIntoConstraints = YES;
  /* Only shows the value: the capture layer under it takes the Pencil. */
  _quickPanel.userInteractionEnabled = NO;

  _quickPencilValid = NO;
  _quickPencilSource = 0;
  _quickCapture = [[GHOSTQuickMeterCapture alloc] initWithFrame:_container.bounds];
  __weak GHOSTNativeUI *weak_self = self;
  _quickCapture.onPencil = ^(CGPoint point, BOOL restart) {
    [weak_self quickMeterPencilAt:point restart:restart source:1];
  };
  [_container addSubview:_quickCapture];
  _quickPanel.frame = CGRectMake(0, 0, width, height);

  UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(inset, 9, 110, 20)];
  title.text = str(slider[@"label"], key);
  title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
  _quickTitle = title;
  _quickValue = [[UILabel alloc] initWithFrame:CGRectMake(width - inset - 100, 9, 100, 20)];
  _quickValue.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightMedium];
  _quickValue.textAlignment = NSTextAlignmentRight;
  _quickValue.textColor = UIColor.secondaryLabelColor;

  /* The bar: a thick track that fills up (full = the biggest / strongest / softest). */
  UIView *track = [[UIView alloc] initWithFrame:CGRectMake(inset, 35, width - inset * 2, 12)];
  track.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
  track.layer.cornerRadius = 6;
  track.layer.cornerCurve = kCACornerCurveContinuous;
  track.clipsToBounds = YES;
  _quickBarFill = [[UIView alloc] initWithFrame:CGRectZero];
  _quickBarFill.backgroundColor = accent_color();
  [track addSubview:_quickBarFill];

  [_quickPanel.contentView addSubview:title];
  [_quickPanel.contentView addSubview:_quickValue];
  [_quickPanel.contentView addSubview:track];

  [self updateQuickMeter];
  [self layoutQuickMeter];
  [_container addSubview:_quickPanel];
  if (@available(iOS 26.0, *)) {
    /* The glass materializes (and so dematerializes) rather than fading as a whole. */
    UIVisualEffect *glass = _quickPanel.effect;
    _quickPanel.effect = nil;
    _quickPanel.contentView.alpha = 0.0;
    [UIView animateWithDuration:0.18
                     animations:^{
                       self->_quickPanel.effect = glass;
                       self->_quickPanel.contentView.alpha = 1.0;
                     }];
  }
  else {
    _quickPanel.alpha = 0.0;
    [UIView animateWithDuration:0.12
                     animations:^{
                       self->_quickPanel.alpha = 1.0;
                     }];
  }
  [_selectionHaptic selectionChanged];
}

/** The value and the bar's fill. */
- (void)updateQuickMeter
{
  if (_quickPanel == nil) {
    return;
  }
  const double lo = [_quickInfo[@"min"] doubleValue];
  const double hi = [_quickInfo[@"max"] doubleValue];
  const double fraction = hi > lo ? std::clamp((_quickNumber - lo) / (hi - lo), 0.0, 1.0) : 0.0;
  _quickValue.text = [self formatValue:float(_quickNumber) slider:_quickInfo];
  UIView *track = _quickBarFill.superview;
  _quickBarFill.frame = CGRectMake(0, 0, track.bounds.size.width * fraction, track.bounds.size.height);
}

/** Under the brush ring, centered on the Pencil (above it when there is no room below). */
- (void)layoutQuickMeter
{
  if (_quickPanel == nil || _container == nil) {
    return;
  }
  CFTimeInterval when = 0.0;
  CGPoint point = [self handPoint:&when];
  if (when == 0.0) {
    point = CGPointMake(CGRectGetMidX(_container.bounds), CGRectGetMidY(_container.bounds));
  }
  /* The ring's radius in points (Size is the brush diameter in Blender's pixels). */
  double size_px = 0.0;
  if ([_quickKey isEqualToString:@"size"]) {
    size_px = _quickNumber;
  }
  else if (NSDictionary *size = [self sliderState:@"size"]) {
    size_px = [size[@"value"] doubleValue];
  }
  const CGFloat scale = _container.window.screen.scale > 0 ? _container.window.screen.scale : 2.0;
  const CGFloat gap = CGFloat(size_px) * 0.5 / scale + 14.0;

  CGRect frame = _quickPanel.frame;
  const CGRect area = UIEdgeInsetsInsetRect(_container.bounds, _container.safeAreaInsets);
  frame.origin.x = point.x - frame.size.width * 0.5;
  frame.origin.y = point.y + gap;
  if (CGRectGetMaxY(frame) > CGRectGetMaxY(area) - 8) {
    frame.origin.y = point.y - gap - frame.size.height;
  }
  frame.origin.x = MAX(CGRectGetMinX(area) + 8,
                       MIN(CGRectGetMaxX(area) - frame.size.width - 8, frame.origin.x));
  frame.origin.y = MAX(CGRectGetMinY(area) + 8,
                       MIN(CGRectGetMaxY(area) - frame.size.height - 8, frame.origin.y));
  _quickPanel.frame = frame;
}

/** Left stick sideways: right raises the value, left lowers it, faster the further it's pushed. */
- (void)quickMeterStick:(float)stick_x
{
  const CFTimeInterval now = CACurrentMediaTime();
  const double dt = std::clamp(now - _quickTime, 0.0, 0.1);
  _quickTime = now;

  constexpr float deadzone = 0.15f;
  const float magnitude = fabsf(stick_x);
  if (magnitude <= deadzone) {
    return;
  }
  const double push = std::copysign(
      std::pow(double((magnitude - deadzone) / (1.0f - deadzone)), 1.5), double(stick_x));

  const double lo = [_quickInfo[@"min"] doubleValue];
  const double hi = [_quickInfo[@"max"] doubleValue];
  double value = _quickNumber;
  /* The push alone sets the speed, the same up and down and at any value: a light push creeps,
   * a full push crosses the whole range in a bit over a second. */
  value += push * 0.8 * (hi - lo) * dt;
  [self setQuickValue:value];
}

/** The Pencil (hovering or on the glass) while a meter is up: moving right raises the value,
 * left lowers it. Measured from where the Pencil was, so it never jumps. */
- (void)quickMeterPencilAt:(CGPoint)point restart:(BOOL)restart source:(int)source
{
  if (_quickPanel == nil) {
    return;
  }
  /* The Pencil can be heard by the capture layer (1) and by Blender's view (2): follow only the
   * first one heard while this meter is up, mixing them adds their differences to the value. */
  if (_quickPencilSource == 0) {
    _quickPencilSource = source;
    _quickPencilValid = NO;
  }
  else if (_quickPencilSource != source) {
    return;
  }
  if (restart || !_quickPencilValid) {
    _quickPencilLast = point;
    _quickPencilValid = YES;
    return;
  }
  const double dx = point.x - _quickPencilLast.x;
  _quickPencilLast = point;
  if (dx == 0.0 || std::fabs(dx) > 80.0) {
    return; /* No movement, or a jump (the Pencil came back somewhere else): start from here. */
  }
  const double lo = [_quickInfo[@"min"] doubleValue];
  const double hi = [_quickInfo[@"max"] doubleValue];
  double value = _quickNumber;
  /* Even on the Pencil: the whole range over 260 points of travel, the same speed everywhere. */
  value += dx / 260.0 * (hi - lo);
  [self setQuickValue:value];
}

/** Sets the meter's value (clamped) and sends it to Blender when it changed visibly. */
- (void)setQuickValue:(double)value
{
  const double lo = [_quickInfo[@"min"] doubleValue];
  const double hi = [_quickInfo[@"max"] doubleValue];
  value = std::clamp(value, lo, hi);
  if (value == _quickNumber) {
    return;
  }
  const bool at_limit = (value == lo || value == hi);
  _quickNumber = value;
  [self updateQuickMeter];
  [self layoutQuickMeter];

  /* Send whole pixels for Size, otherwise every visible change. */
  const bool is_size = [_quickKey isEqualToString:@"size"];
  const double send_value = is_size ? std::round(value) : value;
  if (is_size ? send_value != _quickSent : std::fabs(send_value - _quickSent) >= 0.002 || at_limit) {
    _quickSent = send_value;
    [self send:@{@"cmd" : @"slider", @"key" : _quickKey, @"value" : @(send_value)}];
    if (_quickRecent == nil) {
      _quickRecent = [NSMutableDictionary dictionary];
    }
    _quickRecent[_quickKey] = @[ @(send_value), @(CACurrentMediaTime()) ];
    if (at_limit) {
      [_selectionHaptic selectionChanged];
    }
  }
}

- (void)hideQuickSlider
{
  [_quickCapture removeFromSuperview];
  _quickCapture = nil;
  _quickPencilValid = NO;
  _quickPencilSource = 0;
  UIVisualEffectView *panel = _quickPanel;
  _quickPanel = nil;
  _quickBarFill = nil;
  _quickTitle = nil;
  _quickValue = nil;
  _quickKey = nil;
  _quickInfo = nil;
  _quickButton = 0;
  if (panel == nil) {
    return;
  }
  const BOOL glass = [panel.effect isKindOfClass:NSClassFromString(@"UIGlassEffect")];
  [UIView animateWithDuration:glass ? 0.18 : 0.12
      animations:^{
        if (glass) {
          panel.effect = nil; /* The glass dematerializes. */
          panel.contentView.alpha = 0.0;
        }
        else {
          panel.alpha = 0.0;
        }
      }
      completion:^(BOOL) {
        [panel removeFromSuperview];
      }];
}

- (BOOL)quickMeterActive
{
  return _quickPanel != nil;
}

- (BOOL)isModal
{
  return _pie != nil || _quickPanel != nil;
}

- (void)pencilSqueezePhase:(NSInteger)phase at:(CGPoint)point hasPoint:(BOOL)has_point
{
  if (![self pieActive]) {
    return;
  }
  /* Knife cutting: the squeeze ends the cut line being drawn (Blender's right click); with no
   * line being drawn it makes the cuts and leaves the knife, as the stick click does (the user,
   * 12-06). Blender's side decides which (`wm_ios_native_ui.cc`). No pie. */
  if ([_state[@"knife"] boolValue] && _pie == nil) {
    if (phase == 0) {
      [_selectionHaptic selectionChanged];
      [self send:@{@"cmd" : @"knife", @"action" : @"squeeze"}];
    }
    return;
  }
  /* Decision 41 (the user, 12-06): outside Sculpt Mode, a running tool operation is confirmed
   * and the selection tool comes back; with a selection tool active the pie, as before. */
  if ([_state[@"commit"] boolValue] && _pie == nil) {
    if (phase == 0) {
      [_impactHaptic impactOccurred];
      [self send:@{@"cmd" : @"commit"}];
    }
    return;
  }
  NSDictionary *pie = [self pieState];
  if (pie == nil) {
    /* Not sculpting: the tool picker (until other modes get pies of their own). It is one of
     * the style's controls: with the pie system alone nothing opens. */
    if (phase == 2 && _enabled) {
      [self showPencilToolPickerAt:point hasPoint:has_point];
    }
    return;
  }
  if (phase == 0) {
    if (_pie != nil) {
      /* Squeeze again to close. Modeling: closing on the Vertex, Edge or Face palette goes to
       * that select mode. */
      [self selectModeOfShownPalette];
      [_pie close];
      return;
    }
    [self openPie:pie at:point hasPoint:has_point];
    _pieFromSqueeze = YES;
  }
  else if (phase >= 2) {
    if (_pie != nil && _pieFromSqueeze && phase == 2) {
      [_pie pickHighlighted]; /* Released over an entry: pick it. Otherwise stay open. */
    }
    _pieFromSqueeze = NO;
  }
}

- (void)updateTopBar
{
  __weak GHOSTNativeUI *weak_self = self;

  /* File menu. */
  NSMutableArray<UIMenuElement *> *file_items = [NSMutableArray array];
  NSArray *file_entries = @[
    @[ @"New", @"doc.badge.plus", @"wm.read_homefile" ],
    @[ @"Open…", @"folder", @"wm.open_mainfile" ],
    /* -=S=- (sculpt, 12-09): Save's floppy disk, the app's own picture ("app:", #native_image),
     * as Touch's Save; the system's symbol stands in until Blender has sent it. */
    @[ @"Save", @"app:save", @"wm.save_mainfile" ],
    @[ @"Save As…", @"square.and.arrow.down.on.square", @"wm.save_as_mainfile" ],
  ];
  for (NSArray *entry in file_entries) {
    NSString *idname = entry[2];
    NSString *picture = entry[1];
    UIImage *entry_image = [picture hasPrefix:@"app:"] ?
                               (native_image([picture substringFromIndex:4]) ?:
                                    [UIImage systemImageNamed:@"square.and.arrow.down"]) :
                               [UIImage systemImageNamed:picture];
    [file_items addObject:[UIAction actionWithTitle:entry[0]
                                              image:entry_image
                                         identifier:nil
                                            handler:^(UIAction *) {
                                              /* Open and save through the Files picker
                                               * (iCloud Drive), not Blender's file browser. */
                                              GHOSTNativeUI *s = weak_self;
                                              if ([idname isEqualToString:@"wm.open_mainfile"]) {
                                                [s openFileFromFiles];
                                              }
                                              else if ([idname isEqualToString:@"wm.save_mainfile"]) {
                                                [s saveFile];
                                              }
                                              else if ([idname isEqualToString:@"wm.save_as_mainfile"]) {
                                                [s saveFileAs];
                                              }
                                              else {
                                                [s sendOperator:idname];
                                              }
                                            }]];
  }
  /* The copy kept from a session iOS ended (answered "Not Now"), when there is one. */
  NSString *recovery_copy = str(_state[@"recovery_copy"], @"");
  if (recovery_copy.length > 0) {
    [file_items
        addObject:[UIAction actionWithTitle:@"Recover Unsaved Work"
                                      image:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
                                 identifier:nil
                                    handler:^(UIAction *) {
                                      [weak_self send:@{@"cmd" : @"recovery_open"}];
                                    }]];
    file_items.lastObject.subtitle = recovery_copy;
  }
  NSString *file_name = str(_state[@"file"], @"");
  _fileButton.menu = [UIMenu menuWithTitle:file_name children:file_items];

  /* Mode menu. */
  NSString *mode = str(_state[@"mode"], @"OBJECT");
  NSMutableArray<UIMenuElement *> *mode_items = [NSMutableArray array];
  NSString *mode_label = @"Object Mode";
  NSString *mode_symbol = @"cube";
  for (NSArray *entry in arr(_state[@"modes"])) {
    if (entry.count < 3) {
      continue;
    }
    NSString *identifier = entry[0];
    UIAction *action = [UIAction actionWithTitle:entry[1]
                                           image:[UIImage systemImageNamed:entry[2]]
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           GHOSTNativeUI *s = weak_self;
                                           [s->_selectionHaptic selectionChanged];
                                           [s send:@{@"cmd" : @"mode", @"value" : identifier}];
                                         }];
    if ([identifier isEqualToString:mode]) {
      action.state = UIMenuElementStateOn;
      mode_label = entry[1];
      mode_symbol = entry[2];
    }
    [mode_items addObject:action];
  }
  _modeButton.menu = [UIMenu menuWithChildren:mode_items];
  UIButtonConfiguration *mode_config = _modeButton.configuration;
  mode_config.title = mode_label;
  mode_config.image = [UIImage systemImageNamed:mode_symbol];
  _modeButton.configuration = mode_config;
  /* The workspace sets the mode (Sculpting: Sculpt Mode): no separate mode menu. */
  _modeButton.hidden = YES;

  /* Workspace menu. */
  NSString *workspace = str(_state[@"workspace"], @"");
  NSMutableArray<UIMenuElement *> *workspace_items = [NSMutableArray array];
  for (id name in arr(_state[@"workspaces"])) {
    NSString *workspace_name = str(name, @"");
    UIAction *action = [UIAction actionWithTitle:workspace_display_name(workspace_name)
                                           image:nil
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{
                                             @"cmd" : @"workspace",
                                             @"value" : workspace_name
                                           }];
                                         }];
    if ([workspace_name isEqualToString:workspace]) {
      action.state = UIMenuElementStateOn;
    }
    [workspace_items addObject:action];
  }
  /* -=S=- (the user, 12-06): Sculpting only for now. A single workspace is its name alone, not a
   * menu of one (no pop-up indicator, no button): it still says where the person is. */
  const BOOL single_workspace = workspace_items.count <= 1;
  _workspaceButton.menu = single_workspace ? nil : [UIMenu menuWithChildren:workspace_items];
  _workspaceButton.showsMenuAsPrimaryAction = !single_workspace;
  _workspaceButton.userInteractionEnabled = !single_workspace;
  _workspaceButton.accessibilityTraits = single_workspace ? UIAccessibilityTraitStaticText :
                                                            UIAccessibilityTraitButton;
  UIButtonConfiguration *workspace_config = _workspaceButton.configuration;
  workspace_config.title = workspace_display_name(workspace);
  workspace_config.indicator = single_workspace ? UIButtonConfigurationIndicatorNone :
                                                  UIButtonConfigurationIndicatorPopup;
  _workspaceButton.configuration = workspace_config;

  /* Showing a render: only "Done" (back to the 3D Viewport) in the middle. */
  const BOOL render_view = [_state[@"render_view"] boolValue];
  _closeRenderButton.hidden = !render_view;
  _workspaceButton.hidden = render_view;
  if (render_view) {
    _modeButton.hidden = YES;
  }

  _undoButton.enabled = [_state[@"can_undo"] boolValue];
  _redoButton.enabled = [_state[@"can_redo"] boolValue];
  _brushesButton.hidden = ![_state[@"show_brushes"] boolValue];
  /* No Render button in the top bar for now. */
  _renderButton.hidden = YES;
  /* Edit Mesh: proportional editing, filled while on. */
  {
    const BOOL edit_mesh = [_state[@"edit_mesh"] boolValue];
    const BOOL on = [_state[@"proportional"] boolValue];
    _proportionalButton.hidden = !edit_mesh;
    UIButtonConfiguration *config = _proportionalButton.configuration;
    config.image = [UIImage systemImageNamed:on ? @"smallcircle.filled.circle.fill" : @"circle.dotted.circle"];
    /* On: the accent on its background (Apple colors a control's background, not its glyph). */
    config.background.backgroundColor = on ? accent_color() : UIColor.clearColor;
    config.background.cornerRadius = 20.0;
    config.baseForegroundColor = on ? UIColor.blackColor : nil;
    _proportionalButton.configuration = config;
    _proportionalButton.selected = on;
  }
  /* A mesh: its symmetry axes. */
  {
    NSString *axes = [_state[@"symmetry"] isKindOfClass:[NSString class]] ? _state[@"symmetry"] :
                                                                              nil;
    _symmetryButton.hidden = axes == nil;
    /* (Not while a tap's own value is on its way to the mesh: the button shows that value.) */
    if (axes != nil && (!_symmetrySettling || (axes.length > 0) == (_symmetryShown.length > 0))) {
      [self updateSymmetryMenu:axes];
    }
    /* Blender's loop has gone round again after the turn that ran the last tap: once it is back
     * at the run loop, the app has caught up with that tap. */
    if (_symmetrySettling && [_state[@"symmetry_tap"] isKindOfClass:[NSNumber class]] &&
        [_state[@"symmetry_tap"] integerValue] == _symmetryTap)
    {
      const NSInteger tap = _symmetryTap;
      __weak GHOSTNativeUI *weak_ui = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        [weak_ui symmetryCaughtUp:tap];
      });
    }
  }
  update_group_visibility(_leftGroup, @[ _fileButton ]);
  update_group_visibility(_settingsGroup, @[ _settingsButton ]);
  update_group_visibility(_closeGroup, @[ _closeRenderButton ]);
  update_group_visibility(_workspaceGroup, @[ _modeButton, _workspaceButton ]);
  update_group_visibility(_rightGroup, @[
    _proportionalButton, _brushesButton, _renderButton, _symmetryButton, _orientationButton
  ]);
  [self updateOrientationMenu:str(_state[@"orientation"], @"GLOBAL")];
}

/** Blender's transform orientations: identifier, title, symbol. */
static NSArray<NSArray<NSString *> *> *orientation_items()
{
  return @[
    @[ @"GLOBAL", @"Global", @"globe" ],
    @[ @"LOCAL", @"Local", @"cube" ],
    @[ @"NORMAL", @"Normal", @"arrow.up.to.line" ],
    @[ @"GIMBAL", @"Gimbal", @"gyroscope" ],
    @[ @"VIEW", @"View", @"eye" ],
    @[ @"CURSOR", @"Cursor", @"scope" ],
    @[ @"PARENT", @"Parent", @"point.3.connected.trianglepath.dotted" ],
  ];
}

/**
 * -=S=- (12-09): a tap on the Symmetry button switches the mesh's mirror: on is X, or the axes it
 * had when a tap last switched it off (Blender's side keeps them, #symmetry_tap). The button
 * shows the tap's value at once. A tap made before the app has caught up with the tap before it
 * is not taken (the user kept tapping through a pause, and the taps switched it back and forth):
 * no fixed time, Blender's loop says when (the state's "symmetry_tap").
 */
- (void)symmetryTapped:(UIButton *)button event:(UIEvent *)event
{
  UITouch *touch = event.allTouches.anyObject;
  if (_symmetrySettling || (touch != nil && touch.timestamp > 0.0 &&
                            touch.timestamp < _symmetryCaughtUp))
  {
    return;
  }
  const BOOL on = _symmetryShown.length == 0;
  _symmetrySettling = YES;
  _symmetryTap++;
  [self updateSymmetryMenu:on ? @"?" : @""]; /* (Lit or plain now; the axes come from Blender.) */
  [self send:@{@"cmd" : @"symmetry_tap", @"on" : @(on ? 1 : 0), @"tap" : @(_symmetryTap)}];
  /* (The net under Blender's word, should the command be lost on its way: the button is never
   * left refusing taps. Handed out by the main queue, so not while the app is busy.) */
  const NSInteger tap = _symmetryTap;
  __weak GHOSTNativeUI *weak_self = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(2.0 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   [weak_self symmetryCaughtUp:tap];
                 });
}

- (void)symmetryCaughtUp:(NSInteger)tap
{
  if (tap == _symmetryTap && _symmetrySettling) {
    _symmetryCaughtUp = NSProcessInfo.processInfo.systemUptime;
    _symmetrySettling = NO;
    /* (What the button held back meanwhile.) */
    NSString *axes = [_state[@"symmetry"] isKindOfClass:[NSString class]] ? _state[@"symmetry"] :
                                                                              nil;
    if (axes != nil) {
      [self updateSymmetryMenu:axes];
    }
  }
}

/** VoiceOver's "Symmetry Options": the hold's three axes as a sheet of actions (the system's
 * menu opens on a hold only). */
- (BOOL)symmetryOptionsForVoiceOver
{
  if (_overlayController == nil) {
    return NO;
  }
  NSString *axes = _symmetryShown ?: @"";
  UIAlertController *sheet = [UIAlertController
      alertControllerWithTitle:@"Symmetry"
                       message:nil
                preferredStyle:UIAlertControllerStyleActionSheet];
  __weak GHOSTNativeUI *weak_self = self;
  for (NSString *axis in @[ @"X", @"Y", @"Z" ]) {
    NSString *title = [NSString stringWithFormat:@"Mirror %@: %@", axis,
                                                 [axes containsString:axis] ? @"On" : @"Off"];
    [sheet addAction:[UIAlertAction actionWithTitle:title
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *) {
                                              [weak_self send:@{@"cmd" : @"symmetry", @"axis" : axis}];
                                            }]];
  }
  [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
  sheet.popoverPresentationController.sourceView = _symmetryButton;
  sheet.popoverPresentationController.sourceRect = _symmetryButton.bounds;
  [_overlayController presentViewController:sheet animated:YES completion:nil];
  return YES;
}

/** The menu stays open: its check mark changes at once (the state from Blender follows). */
- (void)toggleVisibleSymmetryAxis:(NSString *)axis
{
  [_symmetryButton.contextMenuInteraction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
    for (UIMenuElement *element in visible.children) {
      if ([element isKindOfClass:[UIAction class]] &&
          [((UIAction *)element).title isEqualToString:axis])
      {
        UIAction *action = (UIAction *)element;
        action.state = action.state == UIMenuElementStateOn ? UIMenuElementStateOff :
                                                              UIMenuElementStateOn;
      }
    }
    return visible;
  }];
}

- (void)updateSymmetryMenu:(NSString *)axes
{
  if (_symmetryShown != nil && [_symmetryShown isEqualToString:axes]) {
    return;
  }
  _symmetryShown = [axes copy];
  __weak GHOSTNativeUI *weak_self = self;
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  for (NSString *axis in @[ @"X", @"Y", @"Z" ]) {
    UIAction *action = [UIAction actionWithTitle:axis
                                           image:nil
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{@"cmd" : @"symmetry", @"axis" : axis}];
                                           [weak_self toggleVisibleSymmetryAxis:axis];
                                         }];
    action.state = [axes containsString:axis] ? UIMenuElementStateOn : UIMenuElementStateOff;
    if (@available(iOS 16.0, *)) {
      action.attributes = UIMenuElementAttributesKeepsMenuPresented;
    }
    [items addObject:action];
  }
  _symmetryButton.menu = [UIMenu menuWithTitle:@"Symmetry" children:items];
  /* On (any axis): filled, with the accent on its background, like the other toggles. */
  const BOOL on = axes.length > 0;
  UIButtonConfiguration *config = _symmetryButton.configuration;
  config.image = [UIImage
      systemImageNamed:on ? @"arrow.left.and.right.righttriangle.left.righttriangle.right.fill" :
                            @"arrow.left.and.right.righttriangle.left.righttriangle.right"];
  config.background.backgroundColor = on ? accent_color() : UIColor.clearColor;
  config.background.cornerRadius = 20.0;
  config.baseForegroundColor = on ? UIColor.blackColor : nil;
  _symmetryButton.configuration = config;
  /* (As Touch's button says it: "Mirror X, Z", "No mirror".) */
  NSMutableArray<NSString *> *named = [NSMutableArray array];
  for (NSString *axis in @[ @"X", @"Y", @"Z" ]) {
    if ([axes containsString:axis]) {
      [named addObject:axis];
    }
  }
  _symmetryButton.accessibilityValue = !on ? @"No mirror" :
                                       named.count ? [@"Mirror " stringByAppendingString:
                                                          [named componentsJoinedByString:@", "]] :
                                                     @"Mirror";
}

- (void)updateOrientationMenu:(NSString *)current
{
  if (_orientationShown != nil && [_orientationShown isEqualToString:current]) {
    return;
  }
  _orientationShown = [current copy];
  __weak GHOSTNativeUI *weak_self = self;
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  NSString *symbol = @"globe";
  for (NSArray<NSString *> *item in orientation_items()) {
    NSString *identifier = item[0];
    UIAction *action = [UIAction actionWithTitle:item[1]
                                           image:[UIImage systemImageNamed:item[2]]
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           [weak_self send:@{
                                             @"cmd" : @"orientation",
                                             @"value" : identifier
                                           }];
                                         }];
    if ([identifier isEqualToString:current]) {
      action.state = UIMenuElementStateOn;
      symbol = item[2];
    }
    [items addObject:action];
  }
  _orientationButton.menu = [UIMenu menuWithTitle:@"Transform Orientation" children:items];
  UIButtonConfiguration *config = _orientationButton.configuration;
  config.image = [UIImage systemImageNamed:symbol];
  _orientationButton.configuration = config;
}

- (UIButton *)makeToolButton:(NSDictionary *)tool active:(BOOL)active
{
  NSString *idname = str(tool[@"id"], @"");
  NSString *label = str(tool[@"label"], idname);
  UIButtonConfiguration *config = active ? [UIButtonConfiguration filledButtonConfiguration] :
                                           [UIButtonConfiguration plainButtonConfiguration];
  config.image = [UIImage systemImageNamed:str(tool[@"symbol"], @"circle")] ?:
                 [UIImage systemImageNamed:@"circle"];
  config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration
      configurationWithPointSize:19
                          weight:UIImageSymbolWeightMedium];
  config.cornerStyle = UIButtonConfigurationCornerStyleMedium;
  __weak GHOSTNativeUI *weak_self = self;
  UIButton *button = [UIButton buttonWithConfiguration:config
                                         primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                                           [weak_self selectTool:idname];
                                           [weak_self hidePencilPicker];
                                         }]];
  button.translatesAutoresizingMaskIntoConstraints = NO;
  button.accessibilityLabel = label;
  button.toolTip = label;
  button.pointerInteractionEnabled = YES;
  [button.widthAnchor constraintEqualToConstant:48].active = YES;
  [button.heightAnchor constraintEqualToConstant:48].active = YES;
  /* Long press shows the tool's name. */
  button.menu = [UIMenu menuWithTitle:label children:@[]];
  return button;
}

- (void)updateTools
{
  NSArray *tools = arr(_state[@"tools"]);
  NSString *active = str(_state[@"active_tool"], @"");
  NSMutableString *signature = [NSMutableString stringWithString:active];
  for (NSDictionary *tool in tools) {
    [signature appendFormat:@"|%@", str(tool[@"id"], @"")];
  }
  if ([signature isEqualToString:_toolsSignature ?: @""]) {
    return;
  }
  _toolsSignature = [signature copy];

  for (UIView *view in _toolStack.arrangedSubviews) {
    [view removeFromSuperview];
  }
  for (NSDictionary *tool in tools) {
    if (![tool isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    BOOL is_active = [str(tool[@"id"], @"") isEqualToString:active];
    [_toolStack addArrangedSubview:[self makeToolButton:tool active:is_active]];
  }
  /* The left tool palette is off for now: the sculpt pie picks brushes and tools, the panel holds
   * the subdivision controls. (Kept built, to bring back later.) */
  _toolPalette.hidden = YES;
}

static void panel_signature(NSArray *items, NSMutableString *signature)
{
  for (NSDictionary *item in items) {
    if (![item isKindOfClass:[NSDictionary class]]) {
      continue;
    }
    NSString *type = str(item[@"type"], @"");
    if ([type isEqualToString:@"row"]) {
      [signature appendString:@"|row("];
      panel_signature(arr(item[@"items"]), signature);
      [signature appendString:@")"];
    }
    else {
      /* Layout only: a button turning on or off updates in place (rebuilding would take a
       * slider away from the finger dragging it). */
      [signature appendFormat:@"|%@:%@:%@:%@",
                              type,
                              str(item[@"key"], @""),
                              item[@"min"] ?: @0,
                              item[@"max"] ?: @1];
    }
  }
}

- (void)updateSliders
{
  /* The brush panel: an ordered list of buttons, sliders and rows of buttons. */
  NSArray *panel = arr(_state[@"panel"]);
  NSMutableArray *sliders = [NSMutableArray array];
  for (NSDictionary *item in panel) {
    if ([item isKindOfClass:[NSDictionary class]] &&
        [str(item[@"type"], @"") isEqualToString:@"slider"])
    {
      [sliders addObject:item];
    }
  }
  NSMutableString *signature = [NSMutableString string];
  panel_signature(panel, signature);
  BOOL dragging = NO;
  for (UISlider *control in _sliders.allValues) {
    dragging |= control.isTracking;
  }
  /* Never rebuild under a drag: it waits until the slider is let go. */
  if (![signature isEqualToString:_slidersSignature ?: @""] && !dragging) {
    _slidersSignature = [signature copy];
    for (UIView *view in _sliderStack.arrangedSubviews) {
      [view removeFromSuperview];
    }
    [_panelButtons removeAllObjects];
    [_sliders removeAllObjects];
    [_sliderValueLabels removeAllObjects];
    for (NSDictionary *item in panel) {
      if (![item isKindOfClass:[NSDictionary class]]) {
        continue;
      }
      NSString *type = str(item[@"type"], @"");
      if ([type isEqualToString:@"slider"]) {
        [self addSlider:item];
      }
      else if ([type isEqualToString:@"row"]) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 8;
        row.distribution = UIStackViewDistributionFillEqually;
        for (NSDictionary *button in arr(item[@"items"])) {
          [row addArrangedSubview:[self makePanelButton:button]];
        }
        [_sliderStack addArrangedSubview:row];
      }
      else {
        [_sliderStack addArrangedSubview:[self makePanelButton:item]];
      }
    }
  }
  /* Buttons turning on and off (Delete Higher / Lower at the top / bottom level). */
  auto update_enabled = [&](NSArray *items, auto &&self_ref) -> void {
    for (NSDictionary *item in items) {
      if (![item isKindOfClass:[NSDictionary class]]) {
        continue;
      }
      if ([str(item[@"type"], @"") isEqualToString:@"row"]) {
        self_ref(arr(item[@"items"]), self_ref);
        continue;
      }
      UIButton *button = _panelButtons[str(item[@"key"], @"")];
      const BOOL enabled = item[@"enabled"] ? [item[@"enabled"] boolValue] : YES;
      if (button != nil && button.enabled != enabled) {
        button.enabled = enabled;
      }
    }
  };
  update_enabled(panel, update_enabled);

  for (NSDictionary *slider in sliders) {
    NSString *key = str(slider[@"key"], @"");
    UISlider *control = _sliders[key];
    if (control == nil || control.isTracking) {
      continue; /* Don't fight the finger or Pencil while it drags. */
    }
    control.value = [slider[@"value"] floatValue];
    _sliderValueLabels[key].text = [self formatValue:control.value slider:slider];
  }
  _brushPanel.hidden = (panel.count == 0);
}

/** An SF Symbol with a smaller one beside it (the delete buttons' trash can and arrow). */
static UIImage *symbol_with_badge(NSString *symbol, NSString *badge)
{
  UIImageSymbolConfiguration *big = [UIImageSymbolConfiguration
      configurationWithPointSize:17
                          weight:UIImageSymbolWeightSemibold];
  UIImageSymbolConfiguration *small = [UIImageSymbolConfiguration
      configurationWithPointSize:11
                          weight:UIImageSymbolWeightBold];
  UIImage *main = [UIImage systemImageNamed:symbol withConfiguration:big];
  UIImage *mark = [UIImage systemImageNamed:badge withConfiguration:small];
  if (main == nil || mark == nil) {
    return main;
  }
  const CGSize size = CGSizeMake(main.size.width + mark.size.width + 2.0,
                                 MAX(main.size.height, mark.size.height));
  UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
  UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *) {
    [main drawAtPoint:CGPointMake(0, (size.height - main.size.height) * 0.5)];
    [mark drawAtPoint:CGPointMake(main.size.width + 2.0, 0)];
  }];
  return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

- (UIButton *)makePanelButton:(NSDictionary *)button
{
  NSString *key = str(button[@"key"], @"");
  const BOOL destructive = [button[@"destructive"] boolValue];
  /* Inside the glass panel: a neutral fill and label-colored symbols (no glass on glass, and the
   * accent kept for what is on). */
  UIButtonConfiguration *config = [UIButtonConfiguration grayButtonConfiguration];
  config.baseForegroundColor = UIColor.labelColor;
  NSString *badge = str(button[@"badge"], @"");
  NSString *glyph = str(button[@"glyph"], @"");
  if (glyph.length > 0) {
    /* A single character as the whole button (Divide: a bold calculator division sign), in the
     * system font. */
    NSDictionary *attributes = @{
      NSFontAttributeName : [UIFont systemFontOfSize:26 weight:UIFontWeightBold],
    };
    config.attributedTitle = [[NSAttributedString alloc] initWithString:glyph
                                                             attributes:attributes];
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, 12, 2, 12);
  }
  else if ([button[@"icon_only"] boolValue]) {
    /* Just the symbol, bold and big (the label stays for VoiceOver and the tooltip). */
    const CGFloat point_size = button[@"symbol_size"] ? [button[@"symbol_size"] doubleValue] : 22.0;
    UIImageSymbolConfiguration *symbol_config = [UIImageSymbolConfiguration
        configurationWithPointSize:point_size
                            weight:UIImageSymbolWeightBold];
    config.image = [UIImage systemImageNamed:str(button[@"symbol"], @"circle")
                           withConfiguration:symbol_config];
  }
  else if (badge.length > 0) {
    /* Icon only (with an accessibility label): the trash can with its arrow. */
    config.image = symbol_with_badge(str(button[@"symbol"], @"circle"), badge);
  }
  else {
    config.title = str(button[@"label"], key);
    config.image = [UIImage systemImageNamed:str(button[@"symbol"], @"circle")];
    config.imagePadding = 6;
  }
  if (destructive) {
    config.baseForegroundColor = UIColor.systemRedColor;
    config.baseBackgroundColor = UIColor.systemRedColor;
  }
  config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
  __weak GHOSTNativeUI *weak_self = self;
  UIButton *control = [UIButton buttonWithConfiguration:config
                                          primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                                            GHOSTNativeUI *s = weak_self;
                                            [s->_impactHaptic impactOccurred];
                                            [s send:@{@"cmd" : key}];
                                          }]];
  control.pointerInteractionEnabled = YES;
  control.accessibilityLabel = str(button[@"label"], key);
  control.toolTip = str(button[@"label"], key);
  control.enabled = button[@"enabled"] ? [button[@"enabled"] boolValue] : YES;
  [control.heightAnchor constraintEqualToConstant:40].active = YES;
  if (_panelButtons == nil) {
    _panelButtons = [NSMutableDictionary dictionary];
  }
  _panelButtons[key] = control;
  return control;
}

- (NSString *)formatValue:(float)value slider:(NSDictionary *)slider
{
  NSString *unit = str(slider[@"unit"], @"");
  if ([unit isEqualToString:@"px"]) {
    return [NSString stringWithFormat:@"%d px", int(lroundf(value))];
  }
  if ([unit isEqualToString:@"level"]) {
    return [NSString stringWithFormat:@"%d / %d",
                                      int(lroundf(value)),
                                      int(lroundf([slider[@"max"] floatValue]))];
  }
  if ([unit isEqualToString:@"%"]) {
    return [NSString stringWithFormat:@"%d%%", int(lroundf(value * 100.0f))];
  }
  return [NSString stringWithFormat:@"%.2f", value];
}

- (void)addSlider:(NSDictionary *)slider
{
  NSString *key = str(slider[@"key"], @"");

  UILabel *title = [[UILabel alloc] init];
  title.text = str(slider[@"label"], key);
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  title.adjustsFontForContentSizeCategory = YES;
  UILabel *value_label = [[UILabel alloc] init];
  value_label.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
  value_label.textColor = UIColor.secondaryLabelColor;
  value_label.textAlignment = NSTextAlignmentRight;
  UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[ title, value_label ]];
  /* No words on the panel when asked (the number stays, on the right); a symbol instead when
   * one is given. */
  title.hidden = [slider[@"hide_label"] boolValue];
  NSString *slider_symbol = str(slider[@"symbol"], @"");
  if (title.hidden && slider_symbol.length > 0) {
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:slider_symbol]];
    icon.tintColor = UIColor.secondaryLabelColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [header insertArrangedSubview:icon atIndex:0];
  }

  UISlider *control = [[UISlider alloc] init];
  control.accessibilityLabel = str(slider[@"label"], key);
  control.minimumValue = [slider[@"min"] floatValue];
  control.maximumValue = [slider[@"max"] floatValue];
  control.value = [slider[@"value"] floatValue];
  value_label.text = [self formatValue:control.value slider:slider];

  __weak GHOSTNativeUI *weak_self = self;
  __weak UISlider *weak_control = control;
  __weak UILabel *weak_value_label = value_label;
  NSDictionary *slider_copy = [slider copy];
  [control addAction:[UIAction actionWithHandler:^(UIAction *) {
             GHOSTNativeUI *s = weak_self;
             UISlider *c = weak_control;
             if (s == nil || c == nil) {
               return;
             }
             if ([str(slider_copy[@"unit"], @"") isEqualToString:@"level"]) {
               /* Levels are whole numbers: snap, and send only when the level shown changes.
                * What is shown is Blender's level whenever no drag is on (#updateSliders), so
                * no copy of the level is kept here that another route could leave stale. */
               c.value = roundf(c.value);
               NSString *shown = [s formatValue:c.value slider:slider_copy];
               if ([shown isEqualToString:weak_value_label.text ?: @""]) {
                 return;
               }
               [s->_selectionHaptic selectionChanged];
             }
             weak_value_label.text = [s formatValue:c.value slider:slider_copy];
             [s send:@{@"cmd" : @"slider", @"key" : key, @"value" : @(c.value)}];
           }]
    forControlEvents:UIControlEventValueChanged];

  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ header, control ]];
  row.axis = UILayoutConstraintAxisVertical;
  row.spacing = 4;
  [_sliderStack addArrangedSubview:row];
  _sliders[key] = control;
  _sliderValueLabels[key] = value_label;
}

/* ---- Apple Pencil tool picker ---- */

- (void)hidePencilPicker
{
  [_pencilPicker removeFromSuperview];
  _pencilPicker = nil;
}

- (void)showPencilToolPickerAt:(CGPoint)point hasPoint:(BOOL)has_point
{
  if (!_enabled) {
    return;
  }
  if (_pencilPicker != nil) {
    [self hidePencilPicker];
    return;
  }
  NSArray *tools = arr(_state[@"tools"]);
  if (tools.count == 0) {
    return;
  }
  [_selectionHaptic selectionChanged];

  _pencilPicker = make_material_view(22);
  set_capsule_corners(_pencilPicker, 60.0);
  UIStackView *stack = [[UIStackView alloc] init];
  stack.axis = UILayoutConstraintAxisHorizontal;
  stack.spacing = 2;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  NSString *active = str(_state[@"active_tool"], @"");
  for (NSDictionary *tool in tools) {
    if ([tool isKindOfClass:[NSDictionary class]]) {
      BOOL is_active = [str(tool[@"id"], @"") isEqualToString:active];
      [stack addArrangedSubview:[self makeToolButton:tool active:is_active]];
    }
  }
  [_pencilPicker.contentView addSubview:stack];
  [_container addSubview:_pencilPicker];

  if (!has_point) {
    point = CGPointMake(CGRectGetMidX(_container.bounds), CGRectGetMidY(_container.bounds));
  }
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:_pencilPicker.contentView.topAnchor constant:8],
    [stack.bottomAnchor constraintEqualToAnchor:_pencilPicker.contentView.bottomAnchor
                                       constant:-8],
    [stack.leadingAnchor constraintEqualToAnchor:_pencilPicker.contentView.leadingAnchor
                                        constant:8],
    [stack.trailingAnchor constraintEqualToAnchor:_pencilPicker.contentView.trailingAnchor
                                         constant:-8],
  ]];
  /* Just above the Pencil tip, kept on screen. */
  NSLayoutConstraint *x = [_pencilPicker.centerXAnchor
      constraintEqualToAnchor:_container.leadingAnchor
                     constant:point.x];
  x.priority = UILayoutPriorityDefaultHigh;
  NSLayoutConstraint *y = [_pencilPicker.bottomAnchor constraintEqualToAnchor:_container.topAnchor
                                                                     constant:point.y - 24];
  y.priority = UILayoutPriorityDefaultHigh;
  UILayoutGuide *safe = _container.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    x,
    y,
    [_pencilPicker.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor
                                                             constant:8],
    [_pencilPicker.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor
                                                           constant:-8],
    [_pencilPicker.topAnchor constraintGreaterThanOrEqualToAnchor:_topBar.bottomAnchor
                                                         constant:8],
  ]];

  /* Close by itself after a while if nothing is picked. */
  __weak UIVisualEffectView *picker = _pencilPicker;
  __weak GHOSTNativeUI *weak_self = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(4 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   GHOSTNativeUI *s = weak_self;
                   if (s && picker && s->_pencilPicker == picker) {
                     [s hidePencilPicker];
                   }
                 });
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name C++ Interface
 * \{ */

static void run_on_main(void (^block)(void))
{
  if (NSThread.isMainThread) {
    block();
  }
  else {
    dispatch_async(dispatch_get_main_queue(), block);
  }
}

void GHOST_iosNativeUISetHostWindow(UIWindow *window)
{
  [[GHOSTNativeUI shared] setHostWindow:window];
}

bool GHOST_iosNativeUIEnabled()
{
  return [[GHOSTNativeUI shared] isEnabled];
}

void GHOST_iosNativeUISetPencilPoint(CGPoint point)
{
  [[GHOSTNativeUI shared] setPencilPoint:point];
}

void GHOST_iosNativeUISetFingerPoint(CGPoint point)
{
  [[GHOSTNativeUI shared] setFingerPoint:point];
}

bool GHOST_iosNativeUIQuickMeterPencil(CGPoint point, int phase)
{
  GHOSTNativeUI *ui = [GHOSTNativeUI shared];
  if (![ui quickMeterActive]) {
    return false;
  }
  /* phase: 0 began (measure from here), 1 moved, 2 ended (the next one starts over). */
  [ui quickMeterPencilAt:point restart:(phase != 1) source:2];
  return true;
}

/* ---- The pie system: the SHARiT style's and Touch's (see `wm_ios_native_ui.cc`) ---- */

/** The pie, the quick meters and the controller are on: with the SHARiT style's controls, or
 * alone (Touch). */
/** -=S=- (12-07): a pie or a meter is open (the controller's face buttons keep their own jobs
 * then, `GHOST_SystemIOS.mm` #mirror_right_side). Main thread only. */
bool GHOST_iosNativeModal()
{
  return NSThread.isMainThread && [[GHOSTNativeUI shared] isModal];
}

extern "C" bool GHOST_iosPieSystemActive()
{
  return NSThread.isMainThread && [[GHOSTNativeUI shared] pieActive];
}

/** Touch: the pie system without the style's controls. */
/** -=S=- (12-08): the canvas behind the controls is light or not (`sharit_touch_layout.mm`):
 * GHOST's glass with no tint of its own is pinned dark over a light one. Main thread. */
extern "C" void GHOST_iosSetLightCanvas(bool light)
{
  if (g_light_canvas == light) {
    return;
  }
  g_light_canvas = light;
  for (int interactive = 0; interactive < 2; interactive++) {
    for (UIVisualEffectView *view in plain_glass_views(BOOL(interactive)).allObjects) {
      view.effect = glass_effect(BOOL(interactive), nil);
      view.overrideUserInterfaceStyle = light ? UIUserInterfaceStyleDark :
                                                UIUserInterfaceStyleUnspecified;
    }
  }
}

extern "C" void GHOST_iosPieSystemSet(bool on)
{
  run_on_main(^{
    [[GHOSTNativeUI shared] setPieSystem:on];
  });
}

/** The Pencil was squeezed (phase: 0 began, 1 changed, 2 ended, 3 cancelled): the pie. Called
 * when the input table says so (`GHOST_WindowIOS.mm`), which has already read iPadOS's Pencil
 * setting (Ignore: never called). Returns whether the pie system took it. */
/** -=S=- (12-07): a native menu open with a row lit by the hover takes the squeeze first (that
 * row's context menu, `sharit_popups.mm`), before the pie and decision 41's commit. */
static bool (*g_squeeze_menu_hook)(int phase) = nullptr;
extern "C" void GHOST_iosSqueezeMenuHookSet(bool (*hook)(int phase))
{
  g_squeeze_menu_hook = hook;
}

bool GHOST_iosPencilSqueeze(CGPoint point, bool has_point, int phase)
{
  if (g_squeeze_menu_hook && g_squeeze_menu_hook(phase)) {
    return true;
  }
  GHOSTNativeUI *ui = [GHOSTNativeUI shared];
  if (![ui pieActive]) {
    return false;
  }
  [ui pencilSqueezePhase:phase at:point hasPoint:has_point];
  return true;
}

/** The Pencil was double tapped: the previous pie entry. Called as the squeeze is (above).
 * Returns whether the pie system took it. */
bool GHOST_iosPencilDoubleTap()
{
  GHOSTNativeUI *ui = [GHOSTNativeUI shared];
  if (![ui pieActive]) {
    return false;
  }
  [ui pencilDoubleTap];
  return true;
}

/* Development (the test bench): a made-up game controller. While one is set, it is the
 * controller #GHOST_ISystem::getGamepadState reports, so the pie's and Blender's own readers of
 * the controller meet it as they meet a real one. */
static bool g_bench_pad_on = false;
static GHOST_GamepadState g_bench_pad;
/** -=S=- (12-06): its battery's "Power Info" byte, as a Switch 2 Joy-Con reports it (-1: none
 * read), kept across the requests that set its buttons (the window bar's Joy-Con popover). */
static int16_t g_bench_pad_power = -1;
/** -=S=- (12-07): its battery as a controller iPadOS knows reports it (level -1: none). */
static float g_bench_pad_battery_level = -1.0f;
static int8_t g_bench_pad_battery_state = -1;

extern "C" void GHOST_iosBenchGamepadBattery(float level, int state)
{
  g_bench_pad_battery_level = level;
  g_bench_pad_battery_state = int8_t(state);
}

extern "C" void GHOST_iosBenchGamepadPower(int power_info)
{
  g_bench_pad_power = int16_t(power_info);
}

/** `axes`: left x, left y, right x, right y, left trigger, right trigger. */
extern "C" void GHOST_iosBenchGamepadSet(int on, uint32_t buttons, const float axes[6])
{
  g_bench_pad_on = on != 0;
  g_bench_pad = GHOST_GamepadState();
  if (g_bench_pad_on) {
    g_bench_pad.connected = true;
    strlcpy(g_bench_pad.name, "SHARiT bench controller", sizeof(g_bench_pad.name));
    g_bench_pad.buttons = buttons;
    g_bench_pad.left_x = axes[0];
    g_bench_pad.left_y = axes[1];
    g_bench_pad.right_x = axes[2];
    g_bench_pad.right_y = axes[3];
    g_bench_pad.left_trigger = axes[4];
    g_bench_pad.right_trigger = axes[5];
  }
}

bool GHOST_iosBenchGamepadState(GHOST_GamepadState &r_state)
{
  if (!g_bench_pad_on) {
    return false;
  }
  r_state = g_bench_pad;
  r_state.power_info = g_bench_pad_power;
  r_state.battery_level = g_bench_pad_battery_level;
  r_state.battery_state = g_bench_pad_battery_state;
  return true;
}

/* ---- Unsaved work from a session iOS ended (see `wm_ios_native_ui.cc`) ---- */

/* The dialog has a window of its own above everything, so it shows the same in each interface
 * (the native controls' window is hidden in the Classic ones, and the Classic Touch frame has
 * windows over Blender's). */
UIWindowScene *GHOST_iosGetWindowScene();
static UIWindow *g_recovery_window = nil;
static int g_recovery_answer = 0;

static void recovery_window_close(const int answer)
{
  g_recovery_answer = answer;
  g_recovery_window.hidden = YES;
  g_recovery_window = nil;
}

extern "C" void GHOST_iosRecoveryOffer(const char *name_c, const char *when_c)
{
  NSString *name = [NSString stringWithUTF8String:name_c ? name_c : ""];
  NSString *when = [NSString stringWithUTF8String:when_c ? when_c : ""];
  run_on_main(^{
    /* The scene Blender's own window is in (a panel window has a scene of its own). */
    UIWindowScene *scene = GHOST_iosGetWindowScene();
    if (scene == nil || g_recovery_window != nil) {
      return;
    }
    NSString *message =
        when.length > 0 ?
            [NSString stringWithFormat:@"“%@” had unsaved changes when the app closed. A copy "
                                       @"was saved %@.",
                                       name,
                                       when] :
            [NSString stringWithFormat:@"“%@” had unsaved changes when the app closed.", name];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Recover Unsaved Work?"
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *recover = [UIAlertAction actionWithTitle:@"Recover"
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(UIAlertAction *) {
                                                      recovery_window_close(1);
                                                    }];
    [alert addAction:recover];
    [alert addAction:[UIAlertAction actionWithTitle:@"Not Now"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *) {
                                              recovery_window_close(2);
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete Copy"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *) {
                                              recovery_window_close(3);
                                            }]];
    alert.preferredAction = recover;
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
    window.frame = scene.coordinateSpace.bounds;
    window.backgroundColor = UIColor.clearColor;
    /* Above everything SHARiT puts up: Blender's own window is at the alert level, the native
     * controls' window half a level above it and the number pad twenty above. At the alert level
     * itself (until 11-29) the dialog dimmed the 3D view while the native buttons over it stayed
     * bright and live: a tool could be picked or a file opened under a prompt that was waiting
     * for its answer. */
    window.windowLevel = UIWindowLevelAlert + 30.0;
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.clearColor;
    window.rootViewController = root;
    /* Shown without becoming the key window: Blender's window keeps the keyboard. */
    window.hidden = NO;
    g_recovery_window = window;
    /* A turn of the run loop later: the new window's view is in place by then. */
    dispatch_async(dispatch_get_main_queue(), ^{
      if (g_recovery_window == window) {
        [root presentViewController:alert animated:YES completion:nil];
      }
    });
  });
}

/** Development: asks iPadOS for the other orientation. False when there is no scene to ask. */
extern "C" bool GHOST_iosDevRotate()
{
  UIWindowScene *scene = GHOST_iosGetWindowScene();
  if (scene == nil) {
    return false;
  }
  const CGSize size = scene.coordinateSpace.bounds.size;
  UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
      initWithInterfaceOrientations:size.width > size.height ?
                                        UIInterfaceOrientationMaskPortrait :
                                        UIInterfaceOrientationMaskLandscapeRight];
  [scene requestGeometryUpdateWithPreferences:prefs errorHandler:nil];
  return true;
}

/** Development: 0 no dialog, 1 its window is up without the dialog, 2 the dialog is showing. */
extern "C" int GHOST_iosRecoveryShown()
{
  if (g_recovery_window == nil) {
    return 0;
  }
  UIViewController *alert = g_recovery_window.rootViewController.presentedViewController;
  return (alert != nil && alert.viewIfLoaded.window != nil && !g_recovery_window.hidden) ? 2 : 1;
}

/** The answer, once (main thread, as the handlers above). */
extern "C" int GHOST_iosRecoveryAnswer()
{
  const int answer = g_recovery_answer;
  g_recovery_answer = 0;
  return answer;
}

/** Development: takes the dialog down, as "Not Now" does. False when it isn't up. */
extern "C" bool GHOST_iosRecoveryDismiss()
{
  if (g_recovery_window == nil) {
    return false;
  }
  [g_recovery_window.rootViewController dismissViewControllerAnimated:NO completion:nil];
  recovery_window_close(0);
  return true;
}

void GHOST_ISystem::setNativeUIEnabled(bool enabled)
{
  run_on_main(^{
    [[GHOSTNativeUI shared] setEnabled:enabled];
  });
}

void GHOST_ISystem::setNativeUIState(const char *json)
{
  NSString *state = json ? [NSString stringWithUTF8String:json] : nil;
  if (state == nil) {
    return;
  }
  run_on_main(^{
    [[GHOSTNativeUI shared] applyStateJSON:state];
  });
}

uint32_t GHOST_ISystem::getNativeSculptLook(GHOST_NativeSculptLook *r_look)
{
  sculpt_look_load();
  *r_look = g_sculpt_look;
  return g_sculpt_look_generation;
}

uint32_t GHOST_ISystem::getNativeViewportBackground(int *r_type,
                                                    float r_primary[3],
                                                    float r_secondary[3])
{
  viewport_background_load();
  const GHOSTViewportBackground &bg = g_viewport_background;
  *r_type = bg.type;
  for (int i = 0; i < 3; i++) {
    r_primary[i] = bg.primary[i];
    r_secondary[i] = bg.secondary[i];
  }
  return g_viewport_background_generation;
}

/** The file behind a UIKit font: Blender loads fonts from files (FreeType). */
static bool font_file_path(UIFont *font, char *r_buf, const size_t buf_size)
{
  if (buf_size == 0 || font == nil) {
    return false;
  }
  r_buf[0] = '\0';
  CTFontRef ct_font = (__bridge CTFontRef)font;
  NSURL *url = (__bridge_transfer NSURL *)CTFontCopyAttribute(ct_font, kCTFontURLAttribute);
  if (url == nil || !url.isFileURL) {
    return false;
  }
  const char *path = url.fileSystemRepresentation;
  if (path == nullptr || strlen(path) + 1 > buf_size ||
      ![[NSFileManager defaultManager] isReadableFileAtPath:url.path])
  {
    return false;
  }
  memcpy(r_buf, path, strlen(path) + 1);
  return true;
}

bool GHOST_ISystem::getSystemUIFontPath(char *r_buf, const size_t buf_size)
{
  return font_file_path([UIFont systemFontOfSize:17.0 weight:UIFontWeightRegular], r_buf, buf_size);
}

bool GHOST_ISystem::getSystemMonoFontPath(char *r_buf, const size_t buf_size)
{
  return font_file_path(
      [UIFont monospacedSystemFontOfSize:17.0 weight:UIFontWeightRegular], r_buf, buf_size);
}

bool GHOST_ISystem::renderSystemSymbol(const char *name, const int size, unsigned char *r_alpha)
{
  if (name == nullptr || name[0] == '\0' || size <= 0 || r_alpha == nullptr) {
    return false;
  }
  @autoreleasepool {
    /* Medium weight: Blender draws icons with about 1.5 px strokes at their usual size. */
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
        configurationWithPointSize:size * 0.8
                            weight:UIImageSymbolWeightMedium
                             scale:UIImageSymbolScaleMedium];
    /* "name@0.6": drawn at that fraction of the usual box (chevrons are small in iOS). */
    NSString *symbol = @(name);
    CGFloat fraction = 1.0;
    const NSRange at = [symbol rangeOfString:@"@"];
    if (at.location != NSNotFound) {
      fraction = std::clamp([symbol substringFromIndex:at.location + 1].doubleValue, 0.2, 1.0);
      symbol = [symbol substringToIndex:at.location];
    }
    UIImage *image = [UIImage systemImageNamed:symbol withConfiguration:config];
    if (image == nil || image.size.width <= 0.0 || image.size.height <= 0.0) {
      return false;
    }
    /* An RGBA bitmap, then its alpha: UIKit fills the whole rectangle in an alpha-only one. */
    std::vector<uint8_t> rgba(size_t(size) * size_t(size) * 4, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data(),
                                             size,
                                             size,
                                             8,
                                             size_t(size) * 4,
                                             space,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (ctx == nullptr) {
      return false;
    }
    /* UIKit draws top-down: flip, so the first row of the bitmap is the top. */
    CGContextTranslateCTM(ctx, 0.0, size);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    UIGraphicsPushContext(ctx);
    /* Fit in the box Blender's own icons fill (14 of 16 px), centered. */
    const CGFloat box = size * 0.84 * fraction;
    const CGFloat k = std::min(box / image.size.width, box / image.size.height);
    const CGSize s = CGSizeMake(image.size.width * k, image.size.height * k);
    const CGRect rect = CGRectMake(
        (size - s.width) * 0.5, (size - s.height) * 0.5, s.width, s.height);
    [[image imageWithTintColor:UIColor.whiteColor
                 renderingMode:UIImageRenderingModeAlwaysOriginal] drawInRect:rect];
    UIGraphicsPopContext();
    CGContextRelease(ctx);
    for (size_t i = 0; i < size_t(size) * size_t(size); i++) {
      r_alpha[i] = rgba[i * 4 + 3];
    }
  }
  return true;
}

bool GHOST_ISystem::isNativeUIModal()
{
  return NSThread.isMainThread && [[GHOSTNativeUI shared] isModal];
}

bool GHOST_ISystem::popNativeUICommand(char *r_buf, size_t buf_size)
{
  if (!NSThread.isMainThread || r_buf == nullptr || buf_size == 0) {
    return false;
  }
  NSString *command = [[GHOSTNativeUI shared] popCommand];
  if (command == nil) {
    return false;
  }
  const char *utf8 = command.UTF8String;
  if (utf8 == nullptr || strlen(utf8) >= buf_size) {
    return false;
  }
  memcpy(r_buf, utf8, strlen(utf8) + 1);
  return true;
}

/** \} */

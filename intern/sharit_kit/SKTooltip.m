/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import <objc/runtime.h>

#import "SKGlass.h"
#import "SKOverlayList.h"
#import "SKPopover.h"
#import "SKTheme.h"
#import "SKTooltip.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static const CGFloat k_tip_max_width = 360.0;
static const CGFloat k_tip_min_width = 120.0;
static const CGFloat k_tip_pad = 10.0;
static const CGFloat k_tip_gap = 6.0;

static NSTimeInterval g_delay = 0.5;

@implementation SKTooltipContent

+ (instancetype)contentWithTitle:(NSString *)title description:(NSString *)text
{
  SKTooltipContent *c = [[SKTooltipContent alloc] init];
  c.title = title ?: @"";
  c.text = text;
  return c;
}

@end

/* -------------------------------------------------------------------- */
/** \name The tooltip view
 * \{ */

@interface SKTooltipView : SKGlassView
@property(nonatomic, weak) UIView *owner;
- (instancetype)initWithContent:(SKTooltipContent *)content traits:(UITraitCollection *)traits;
- (CGSize)sk_fittingSize;
@end

@implementation SKTooltipView {
  UIStackView *_stack;
  NSArray<UILabel *> *_labels;
}

static UILabel *tip_label(NSString *text, UIFont *font, UIColor *color)
{
  UILabel *l = [[UILabel alloc] init];
  l.text = text;
  l.font = font;
  l.textColor = color;
  l.numberOfLines = 0;
  return l;
}

- (instancetype)initWithContent:(SKTooltipContent *)content traits:(UITraitCollection *)traits
{
  if (!(self = [super initWithStyle:SKGlassStyleOverlay shape:SKGlassShapeConcentric])) {
    return nil;
  }
  self.minimumCornerRadius = 12.0;
  self.userInteractionEnabled = NO; /* Never takes a touch. */
  self.isAccessibilityElement = NO;
  self.accessibilityElementsHidden = YES; /* VoiceOver reads the hint instead. */

  NSMutableArray<UILabel *> *labels = [NSMutableArray array];
  _stack = [[UIStackView alloc] init];
  _stack.axis = UILayoutConstraintAxisVertical;
  _stack.spacing = 4.0;
  _stack.alignment = UIStackViewAlignmentLeading;
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self.contentView addSubview:_stack];
  [NSLayoutConstraint activateConstraints:@[
    [_stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor
                                         constant:k_tip_pad],
    [_stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor
                                          constant:-k_tip_pad],
    [_stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:k_tip_pad - 2],
    [_stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor
                                        constant:-(k_tip_pad - 2)],
  ]];

  if (content.title.length) {
    [labels addObject:tip_label(content.title,
                                [SKTheme titleFontForTraits:traits],
                                SKTheme.labelPrimary)];
  }
  if (content.text.length) {
    [labels addObject:tip_label(content.text,
                                [SKTheme smallFontForTraits:traits],
                                SKTheme.labelSecondary)];
  }
  for (NSString *note in content.notes) {
    [labels addObject:tip_label(note, [SKTheme smallFontForTraits:traits], SKTheme.labelSecondary)];
  }
  if (content.disabledReason.length) {
    [labels addObject:tip_label(content.disabledReason,
                                [SKTheme smallFontForTraits:traits],
                                SKTheme.statusError)];
  }
  if (content.shortcut.length && SKHardwareKeyboardAttached()) {
    NSString *s = [NSString stringWithFormat:NSLocalizedString(@"Shortcut: %@", nil),
                                             content.shortcut];
    [labels addObject:tip_label(s, [SKTheme smallFontForTraits:traits], SKTheme.labelSecondary)];
  }
  if (content.pythonPath.length) {
    UILabel *py = tip_label(content.pythonPath,
                            [SKTheme monoFontForTraits:traits],
                            SKTheme.labelTertiary);
    py.lineBreakMode = NSLineBreakByCharWrapping;
    [labels addObject:py];
  }
  for (UILabel *l in labels) {
    [_stack addArrangedSubview:l];
  }
  _labels = labels;
  if (content.image) {
    UIImageView *image = [[UIImageView alloc] initWithImage:content.image];
    image.contentMode = UIViewContentModeScaleAspectFit;
    image.layer.cornerRadius = 6.0;
    image.layer.cornerCurve = kCACornerCurveContinuous;
    image.clipsToBounds = YES;
    const CGSize s = content.image.size;
    const CGFloat side = 128.0 * [SKTheme scaleForTraits:traits];
    const CGFloat f = side / MAX(1.0, MAX(s.width, s.height));
    [NSLayoutConstraint activateConstraints:@[
      [image.widthAnchor constraintEqualToConstant:round(s.width * f)],
      [image.heightAnchor constraintEqualToConstant:round(s.height * f)],
    ]];
    [_stack addArrangedSubview:image];
  }
  return self;
}

- (CGSize)sk_fittingSize
{
  /* As wide as the longest line needs, up to the maximum; then as tall as the wrapped text. */
  CGFloat width = k_tip_min_width;
  for (UILabel *l in _labels) {
    const CGFloat w = [l.text sizeWithAttributes:@{NSFontAttributeName : l.font}].width;
    width = MAX(width, ceil(w) + 2.0 * k_tip_pad);
  }
  for (UIView *v in _stack.arrangedSubviews) {
    if ([v isKindOfClass:UIImageView.class]) {
      width = MAX(width, [v systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width +
                             2.0 * k_tip_pad);
    }
  }
  width = MIN(width, k_tip_max_width);
  for (UILabel *l in _labels) {
    l.preferredMaxLayoutWidth = width - 2.0 * k_tip_pad;
  }
  const CGSize fit = [self systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
  return CGSizeMake(width, ceil(fit.height));
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Hover
 * \{ */

@interface SKTooltipHover : UIHoverGestureRecognizer <UIGestureRecognizerDelegate>
@property(nonatomic, copy) SKTooltipProvider provider;
@property(nonatomic, strong) UILongPressGestureRecognizer *touchWatcher;
@property(nonatomic, strong) NSTimer *timer;
@end

@implementation SKTooltipHover

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b
{
  return YES;
}

@end

static SKTooltipView *g_tip = nil;
static char k_hover_key;

@implementation SKTooltip

+ (NSTimeInterval)delay
{
  return g_delay;
}

+ (void)setDelay:(NSTimeInterval)delay
{
  g_delay = MAX(0.0, delay);
}

+ (void)attachToView:(UIView *)view provider:(SKTooltipProvider)provider
{
  [self detachFromView:view];
  for (id<UIInteraction> interaction in view.interactions) {
    if ([(NSObject *)interaction isKindOfClass:UIToolTipInteraction.class]) {
      ((UIToolTipInteraction *)interaction).enabled = NO;
    }
  }
  SKTooltipHover *hover = [[SKTooltipHover alloc] initWithTarget:self
                                                          action:@selector(sk_hover:)];
  hover.provider = provider;
  hover.delegate = hover;
  [view addGestureRecognizer:hover];

  /* Any touch on the view (a click, a Pencil tap) hides the tooltip, as in Blender. It never
   * blocks the touch. */
  UILongPressGestureRecognizer *watcher = [[UILongPressGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_touched:)];
  watcher.minimumPressDuration = 0.0;
  watcher.cancelsTouchesInView = NO;
  watcher.delaysTouchesBegan = NO;
  watcher.delaysTouchesEnded = NO;
  watcher.delegate = hover;
  [view addGestureRecognizer:watcher];
  hover.touchWatcher = watcher;
  objc_setAssociatedObject(view, &k_hover_key, hover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)detachFromView:(UIView *)view
{
  SKTooltipHover *hover = objc_getAssociatedObject(view, &k_hover_key);
  if (hover == nil) {
    return;
  }
  [hover.timer invalidate];
  [view removeGestureRecognizer:hover.touchWatcher];
  [view removeGestureRecognizer:hover];
  objc_setAssociatedObject(view, &k_hover_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  if (g_tip.owner == view) {
    [self hideAnimated:NO];
  }
}

+ (void)sk_hover:(SKTooltipHover *)hover
{
  UIView *view = hover.view;
  switch (hover.state) {
    case UIGestureRecognizerStateBegan: {
      [hover.timer invalidate];
      __weak SKTooltipHover *weak_hover = hover;
      hover.timer = [NSTimer scheduledTimerWithTimeInterval:g_delay
                                                    repeats:NO
                                                      block:^(NSTimer *timer) {
                                                        SKTooltipHover *h = weak_hover;
                                                        UIView *v = h.view;
                                                        SKTooltipContent *c = h.provider ?
                                                                                  h.provider() :
                                                                                  nil;
                                                        if (v.window && c) {
                                                          [SKTooltip showContent:c forView:v];
                                                        }
                                                      }];
      break;
    }
    case UIGestureRecognizerStateChanged:
      break;
    default:
      [hover.timer invalidate];
      hover.timer = nil;
      if (g_tip.owner == view) {
        [self hideAnimated:YES];
      }
      break;
  }
}

+ (void)sk_touched:(UILongPressGestureRecognizer *)watcher
{
  if (watcher.state != UIGestureRecognizerStateBegan) {
    return;
  }
  SKTooltipHover *hover = objc_getAssociatedObject(watcher.view, &k_hover_key);
  [hover.timer invalidate];
  hover.timer = nil;
  [self hideAnimated:YES];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Show and hide
 * \{ */

+ (void)showContent:(SKTooltipContent *)content forView:(UIView *)view
{
  if (view.window == nil) {
    return;
  }
  [self hideAnimated:NO];
  UIView *overlay = SKOverlayViewForWindow(view.window);
  UITraitCollection *traits = view.traitCollection;
  SKTooltipView *tip = [[SKTooltipView alloc] initWithContent:content traits:traits];
  tip.owner = view;
  [tip sk_setDensity:[SKTheme densityForTraits:traits]];
  [tip sk_setScale:[SKTheme scaleForTraits:traits]];
  const CGSize size = [tip sk_fittingSize];

  /* Below the view, left edges lined up (Blender's placement), else above; kept on screen. */
  const CGRect usable = SKOverlayUsableRect(overlay);
  const CGRect anchor = [overlay convertRect:view.bounds fromView:view];
  CGRect frame = CGRectMake(CGRectGetMinX(anchor), CGRectGetMaxY(anchor) + k_tip_gap,
                            MIN(size.width, usable.size.width), size.height);
  if (CGRectGetMaxY(frame) > CGRectGetMaxY(usable)) {
    frame.origin.y = CGRectGetMinY(anchor) - k_tip_gap - size.height;
  }
  frame.origin.x = MAX(CGRectGetMinX(usable),
                       MIN(frame.origin.x, CGRectGetMaxX(usable) - frame.size.width));
  frame.origin.y = MAX(CGRectGetMinY(usable),
                       MIN(frame.origin.y, CGRectGetMaxY(usable) - frame.size.height));
  tip.frame = frame;
  tip.alpha = 0.0;
  [overlay addSubview:tip];
  g_tip = tip;
  [UIView animateWithDuration:0.15
                   animations:^{
                     tip.alpha = 1.0;
                   }];
}

+ (void)hideAnimated:(BOOL)animated
{
  SKTooltipView *tip = g_tip;
  g_tip = nil;
  if (tip == nil) {
    return;
  }
  if (!animated) {
    [tip removeFromSuperview];
    return;
  }
  [UIView animateWithDuration:0.12
      animations:^{
        tip.alpha = 0.0;
      }
      completion:^(BOOL finished) {
        [tip removeFromSuperview];
      }];
}

+ (NSString *)headerTextForContent:(SKTooltipContent *)content
{
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  if (content.title.length) {
    [lines addObject:content.title];
  }
  NSString *rest = [self sk_subtitleForContent:content];
  if (rest.length) {
    [lines addObject:rest];
  }
  return [lines componentsJoinedByString:@"\n"];
}

+ (NSString *)sk_subtitleForContent:(SKTooltipContent *)content
{
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  if (content.text.length) {
    [lines addObject:content.text];
  }
  if (content.disabledReason.length) {
    [lines addObject:content.disabledReason];
  }
  if (content.pythonPath.length) {
    [lines addObject:content.pythonPath];
  }
  return [lines componentsJoinedByString:@"\n"];
}

+ (UIMenu *)menuWithContent:(SKTooltipContent *)content
                   children:(NSArray<UIMenuElement *> *)children
{
  UIMenu *menu = [UIMenu menuWithTitle:content.title ?: @""
                                 image:nil
                            identifier:nil
                               options:0
                              children:children];
  menu.subtitle = [self sk_subtitleForContent:content];
  return menu;
}

@end

/** \} */

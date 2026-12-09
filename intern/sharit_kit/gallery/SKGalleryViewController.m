/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * The control kit's gallery: every control on its own pages, over a moving 3D-view stand-in so
 * glass can be judged on the device. Runs on its own in the Simulator (`SKGalleryMain.m`) and
 * inside SHARiT as a hidden developer screen (`Documents/sharit_gallery_<n>` "on").
 *
 * The shell offers: the page, density (Compact / Balanced / Touch), pinch to scale on each page
 * (remembered per page, as SHARiT remembers it per editor), the viewport behind (dark, bright,
 * off; moving or still; light or heavy), frame statistics, and a log of haptic events (the
 * Simulator plays none).
 */

#import <UIKit/UIKit.h>

#import "../SKGlass.h"
#import "../SKHaptics.h"
#import "../SKMisc.h"
#import "../SKModifiers.h"
#import "../SKPanel.h"
#import "../SKTheme.h"
#import "SKGallery.h"
#import "SKGalleryViewport.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* Pages written by each part of the kit. Ordinary (not weak) references, so the linker pulls
 * every page out of the static library inside SHARiT. */
extern UIView *SKGalleryBuildBasic(UIViewController *host);
extern UIView *SKGalleryBuildDrawn(UIViewController *host);
extern UIView *SKGalleryBuildOverlays(UIViewController *host);
extern UIView *SKGalleryBuildPanels(UIViewController *host);
extern UIView *SKGalleryBuildGlass(UIViewController *host, SKGalleryViewport *viewport);
extern UIView *SKGalleryBuildQuestions(UIViewController *host);

typedef NS_ENUM(NSInteger, SKGalleryPage) {
  SKGalleryPageBasic = 0,
  SKGalleryPageDrawn,
  SKGalleryPageOverlays,
  SKGalleryPagePanels,
  SKGalleryPageGlass,
  SKGalleryPageQuestions,
  SKGalleryPageCount,
};

static NSString *page_title(SKGalleryPage page)
{
  switch (page) {
    case SKGalleryPageBasic:
      return @"Controls";
    case SKGalleryPageDrawn:
      return @"Drawn";
    case SKGalleryPageOverlays:
      return @"Overlays";
    case SKGalleryPagePanels:
      return @"Panels";
    case SKGalleryPageGlass:
      return @"Glass";
    case SKGalleryPageQuestions:
      return @"Questions";
    default:
      return @"?";
  }
}

static NSString *const k_defaults_page = @"gallery.page";
static NSString *const k_defaults_density = @"gallery.density.v2"; /* Touch is the default now. */

/* -------------------------------------------------------------------- */
/** \name Root
 * \{ */

@interface SKGalleryViewController () <UIScrollViewDelegate>
@end

@implementation SKGalleryViewController {
  SKGalleryViewport *_viewport;
  UIView *_page_host;
  UIView *_card;
  UIScrollView *_scroll;
  UIView *_page_view;
  SKGalleryPage _page;

  UISegmentedControl *_page_picker;
  UISegmentedControl *_density_picker;
  UISegmentedControl *_viewport_picker;
  UIButton *_scale_button;
  UILabel *_stats;
  UILabel *_haptic_log;
  NSMutableArray<NSString *> *_haptic_lines;
  NSTimer *_stats_timer;

  UIPinchGestureRecognizer *_pinch;
  CGFloat _pinch_start;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = SKTheme.appBackground;
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

  _viewport = [[SKGalleryViewport alloc] initWithFrame:self.view.bounds];
  _viewport.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:_viewport];

  _page_host = [[UIView alloc] init];
  _page_host.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:_page_host];

  /* The content card: an editor (content layer, solid). */
  _card = [[UIView alloc] init];
  _card.backgroundColor = SKTheme.contentCard;
  _card.layer.cornerRadius = SKTheme.cardCornerRadius + 8.0;
  _card.layer.cornerCurve = kCACornerCurveContinuous;
  _card.clipsToBounds = YES;
  _card.translatesAutoresizingMaskIntoConstraints = NO;
  [_page_host addSubview:_card];

  _scroll = [[SKScrollView alloc] init];
  _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.alwaysBounceVertical = YES;
  _scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  [_card addSubview:_scroll];

  UIView *top_bar = [self sk_makeTopBar];
  UIView *bottom_bar = [self sk_makeBottomBar];

  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [top_bar.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
    [top_bar.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [top_bar.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:12.0],

    [bottom_bar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8.0],
    [bottom_bar.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [bottom_bar.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor
                                                          constant:12.0],

    [_page_host.topAnchor constraintEqualToAnchor:top_bar.bottomAnchor constant:12.0],
    [_page_host.bottomAnchor constraintEqualToAnchor:bottom_bar.topAnchor constant:-12.0],
    [_page_host.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
    [_page_host.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],

    [_card.topAnchor constraintEqualToAnchor:_page_host.topAnchor],
    [_card.bottomAnchor constraintEqualToAnchor:_page_host.bottomAnchor],
    [_card.centerXAnchor constraintEqualToAnchor:_page_host.centerXAnchor],
    [_card.widthAnchor constraintLessThanOrEqualToConstant:820.0],
    [_card.leadingAnchor constraintGreaterThanOrEqualToAnchor:_page_host.leadingAnchor],
    [_scroll.topAnchor constraintEqualToAnchor:_card.topAnchor],
    [_scroll.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor],
    [_scroll.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor],
    [_scroll.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor],
  ]];
  NSLayoutConstraint *wide = [_card.widthAnchor constraintEqualToAnchor:_page_host.widthAnchor];
  wide.priority = UILayoutPriorityDefaultHigh;
  wide.active = YES;

  /* Pinch to scale text and icons, remembered per page. */
  _pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(sk_pinch:)];
  [_card addGestureRecognizer:_pinch];

  _haptic_lines = [NSMutableArray array];
  __weak SKGalleryViewController *weak_self = self;
  SKHaptics.observer = ^(SKHapticEvent event, UIView *view, CGPoint location) {
    [weak_self sk_logHaptic:event view:view at:location];
  };

  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  const NSInteger density = [defaults objectForKey:k_defaults_density] ?
                                [defaults integerForKey:k_defaults_density] :
                                SKDensityTouch;
  _density_picker.selectedSegmentIndex = density;
  [self.view sk_setDensity:(SKDensity)density];
  const NSInteger page = [defaults integerForKey:k_defaults_page];
  _page_picker.selectedSegmentIndex = MAX(0, MIN(page, SKGalleryPageCount - 1));
  [self sk_showPage:(SKGalleryPage)_page_picker.selectedSegmentIndex];

  _stats_timer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                 repeats:YES
                                                   block:^(NSTimer *timer) {
                                                     [weak_self sk_updateStats];
                                                   }];
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  /* G2: a second finger resting while dragging a control gives fine adjustment. */
  [SKModifiers.shared observeTouchesInWindow:self.view.window];
}

- (UIView *)sk_glassGroupWithViews:(NSArray<UIView *> *)views
{
  SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                    shape:SKGlassShapeCapsule];
  glass.translatesAutoresizingMaskIntoConstraints = NO;
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
  stack.axis = UILayoutConstraintAxisHorizontal;
  stack.spacing = 10.0;
  stack.alignment = UIStackViewAlignmentCenter;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [glass.contentView addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:6.0],
    [stack.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-6.0],
    [stack.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:10.0],
    [stack.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor
                                         constant:-10.0],
    [glass.heightAnchor constraintGreaterThanOrEqualToConstant:44.0],
  ]];
  return glass;
}

- (UIView *)sk_makeTopBar
{
  NSMutableArray *titles = [NSMutableArray array];
  for (NSInteger i = 0; i < SKGalleryPageCount; i++) {
    [titles addObject:page_title((SKGalleryPage)i)];
  }
  _page_picker = [[UISegmentedControl alloc] initWithItems:titles];
  [_page_picker addTarget:self
                   action:@selector(sk_pageChanged)
         forControlEvents:UIControlEventValueChanged];
  _page_picker.accessibilityLabel = @"Page";

  _density_picker = [[UISegmentedControl alloc] initWithItems:@[ @"Compact", @"Balanced", @"Touch" ]];
  [_density_picker addTarget:self
                      action:@selector(sk_densityChanged)
            forControlEvents:UIControlEventValueChanged];
  _density_picker.accessibilityLabel = @"Density";

  _scale_button = [UIButton buttonWithType:UIButtonTypeSystem];
  [_scale_button setTitle:@"100%" forState:UIControlStateNormal];
  _scale_button.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:15
                                                                    weight:UIFontWeightMedium];
  [_scale_button addTarget:self
                    action:@selector(sk_resetScale)
          forControlEvents:UIControlEventPrimaryActionTriggered];
  _scale_button.accessibilityLabel = @"Text scale, tap to reset";
  [_scale_button.widthAnchor constraintGreaterThanOrEqualToConstant:56.0].active = YES;

  NSMutableArray<UIView *> *groups = [NSMutableArray arrayWithArray:@[
    [self sk_glassGroupWithViews:@[ _page_picker ]],
    [self sk_glassGroupWithViews:@[ _density_picker, _scale_button ]],
  ]];
  if (self.onClose) {
    /* Inside SHARiT: close returns to the app. */
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    close.accessibilityLabel = @"Close the gallery";
    [close.widthAnchor constraintEqualToConstant:32.0].active = YES;
    [close addTarget:self
                  action:@selector(sk_close)
        forControlEvents:UIControlEventPrimaryActionTriggered];
    [groups addObject:[self sk_glassGroupWithViews:@[ close ]]];
  }
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:groups];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.spacing = 12.0;
  row.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:row];
  return row;
}

- (UIView *)sk_makeBottomBar
{
  _viewport_picker = [[UISegmentedControl alloc]
      initWithItems:@[ @"Dark", @"Bright", @"Still", @"Heavy", @"Off" ]];
  _viewport_picker.selectedSegmentIndex = 0;
  [_viewport_picker addTarget:self
                       action:@selector(sk_viewportChanged)
             forControlEvents:UIControlEventValueChanged];
  _viewport_picker.accessibilityLabel = @"Viewport behind";

  _stats = [[UILabel alloc] init];
  _stats.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
  _stats.textColor = UIColor.secondaryLabelColor;
  _stats.text = @"–";
  [_stats.widthAnchor constraintGreaterThanOrEqualToConstant:250.0].active = YES;

  _haptic_log = [[UILabel alloc] init];
  _haptic_log.font = [UIFont systemFontOfSize:12];
  _haptic_log.textColor = UIColor.secondaryLabelColor;
  _haptic_log.text = @"Haptics: none yet";
  _haptic_log.accessibilityLabel = @"Haptic event log";
  [_haptic_log.widthAnchor constraintGreaterThanOrEqualToConstant:220.0].active = YES;

  UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem];
  [reset setTitle:@"Reset" forState:UIControlStateNormal];
  [reset addTarget:self
                action:@selector(sk_resetStats)
      forControlEvents:UIControlEventPrimaryActionTriggered];
  reset.accessibilityLabel = @"Reset frame statistics";

  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[
    [self sk_glassGroupWithViews:@[ _viewport_picker ]],
    [self sk_glassGroupWithViews:@[ _stats, reset ]],
    [self sk_glassGroupWithViews:@[ _haptic_log ]],
  ]];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.spacing = 12.0;
  row.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:row];
  return row;
}

/* -------------------------------------------------------------------- */
/* Pages. */

- (NSString *)sk_scaleKey
{
  return [NSString stringWithFormat:@"gallery.scale.%ld", (long)_page];
}

- (void)sk_showPage:(SKGalleryPage)page
{
  _page = page;
  [NSUserDefaults.standardUserDefaults setInteger:page forKey:k_defaults_page];
  [_page_view removeFromSuperview];
  _page_view = nil;

  UIView *built = nil;
  switch (page) {
    case SKGalleryPageBasic:
      built = SKGalleryBuildBasic(self);
      break;
    case SKGalleryPageDrawn:
      built = SKGalleryBuildDrawn(self);
      break;
    case SKGalleryPageOverlays:
      built = SKGalleryBuildOverlays(self);
      break;
    case SKGalleryPagePanels:
      built = SKGalleryBuildPanels(self);
      break;
    case SKGalleryPageGlass:
      built = SKGalleryBuildGlass(self, _viewport);
      break;
    case SKGalleryPageQuestions:
      built = SKGalleryBuildQuestions(self);
      break;
    default:
      break;
  }
  if (built == nil) {
    UILabel *missing = [[UILabel alloc] init];
    missing.text = [NSString stringWithFormat:@"%@: not built yet", page_title(page)];
    missing.textColor = UIColor.secondaryLabelColor;
    missing.textAlignment = NSTextAlignmentCenter;
    built = missing;
  }

  /* The Glass page floats over the viewport with no card; the others sit in the card. */
  const BOOL glass_page = (page == SKGalleryPageGlass);
  _card.hidden = glass_page;
  UIView *parent = glass_page ? _page_host : _scroll;
  built.translatesAutoresizingMaskIntoConstraints = NO;
  [parent addSubview:built];
  if (glass_page) {
    [NSLayoutConstraint activateConstraints:@[
      [built.topAnchor constraintEqualToAnchor:_page_host.topAnchor],
      [built.bottomAnchor constraintEqualToAnchor:_page_host.bottomAnchor],
      [built.leadingAnchor constraintEqualToAnchor:_page_host.leadingAnchor],
      [built.trailingAnchor constraintEqualToAnchor:_page_host.trailingAnchor],
    ]];
  }
  else {
    UILayoutGuide *content = _scroll.contentLayoutGuide;
    UILayoutGuide *frame = _scroll.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
      [built.topAnchor constraintEqualToAnchor:content.topAnchor constant:20.0],
      [built.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24.0],
      [built.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:20.0],
      [built.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-20.0],
    ]];
  }
  _page_view = built;
  _scroll.contentOffset = CGPointZero;

  NSNumber *scale = [NSUserDefaults.standardUserDefaults objectForKey:[self sk_scaleKey]];
  [self sk_applyScale:scale ? scale.doubleValue : 1.0];
}

- (void)sk_pageChanged
{
  [self sk_showPage:(SKGalleryPage)_page_picker.selectedSegmentIndex];
}

- (void)sk_densityChanged
{
  const SKDensity density = (SKDensity)_density_picker.selectedSegmentIndex;
  [self.view sk_setDensity:density];
  [NSUserDefaults.standardUserDefaults setInteger:density forKey:k_defaults_density];
}

- (void)sk_applyScale:(CGFloat)scale
{
  scale = [SKTheme clampScale:scale];
  [_page_host sk_setScale:scale];
  [_scale_button setTitle:[NSString stringWithFormat:@"%.0f%%", scale * 100.0]
                 forState:UIControlStateNormal];
}

- (void)sk_pinch:(UIPinchGestureRecognizer *)pinch
{
  switch (pinch.state) {
    case UIGestureRecognizerStateBegan:
      _pinch_start = [SKTheme scaleForTraits:_page_host.traitCollection];
      break;
    case UIGestureRecognizerStateChanged:
      [self sk_applyScale:_pinch_start * pinch.scale];
      break;
    case UIGestureRecognizerStateEnded: {
      const CGFloat s = [SKTheme scaleForTraits:_page_host.traitCollection];
      [NSUserDefaults.standardUserDefaults setDouble:s forKey:[self sk_scaleKey]];
      break;
    }
    default:
      break;
  }
}

- (void)sk_resetScale
{
  [self sk_applyScale:1.0];
  [NSUserDefaults.standardUserDefaults removeObjectForKey:[self sk_scaleKey]];
}

- (void)sk_close
{
  [_stats_timer invalidate];
  _stats_timer = nil;
  _viewport.paused = YES;
  if (self.onClose) {
    self.onClose();
  }
}

/* -------------------------------------------------------------------- */
/* Viewport, statistics, haptics. */

- (void)sk_viewportChanged
{
  const NSInteger i = _viewport_picker.selectedSegmentIndex;
  _viewport.hidden = (i == 4);
  _viewport.paused = (i == 4);
  _viewport.look = (i == 1) ? SKViewportLookBright : SKViewportLookDark;
  _viewport.moving = (i != 2);
  _viewport.heavy = (i == 3);
  [_viewport resetStatistics];
}

- (void)sk_resetStats
{
  [_viewport resetStatistics];
}

- (void)sk_updateStats
{
  if (_viewport.hidden) {
    _stats.text = @"Viewport off";
    return;
  }
  _stats.text = [NSString stringWithFormat:@"%.1f ms avg · %.1f worst · GPU %.1f · missed %lu/%lu",
                                           _viewport.averagePresentIntervalMs,
                                           _viewport.worstPresentIntervalMs,
                                           _viewport.averageGPUTimeMs,
                                           (unsigned long)_viewport.missedFrames,
                                           (unsigned long)_viewport.presentedFrames];
}

- (void)sk_logHaptic:(SKHapticEvent)event view:(UIView *)view at:(CGPoint)location
{
  NSString *who = view.accessibilityLabel.length ? view.accessibilityLabel :
                                                   NSStringFromClass(view.class);
  [_haptic_lines insertObject:[NSString stringWithFormat:@"%@ · %@",
                                                         [SKHaptics nameOfEvent:event],
                                                         who]
                      atIndex:0];
  while (_haptic_lines.count > 1) {
    [_haptic_lines removeLastObject];
  }
  _haptic_log.text = [@"Haptic: " stringByAppendingString:_haptic_lines.firstObject];
}

@end

/** \} */


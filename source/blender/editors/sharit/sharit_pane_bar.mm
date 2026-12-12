/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native bar along the top of a pane in Touch: see `sharit_pane_bar.hh`.
 */

#import "sharit_pane_bar.hh"

#import "SKButton.h"
#import "SKItems.h"
#import "SKSegmented.h"

const CGFloat SHPaneBarHeight = 46.0;

/* Floating buttons are 44 pt in every density (decision 13), as the editors' header groups. */
static const CGFloat k_button = 44.0;
static const CGFloat k_margin = 8.0;

@implementation SHPaneBar {
  SKButton *_name;
  /* The pane's editors to switch between, in the name's place while there is more than one. */
  SKSegmentedControl *_tabs;
  NSString *_tabs_key;       /* What the tabs were built from. */
  CGFloat _tabs_text_width;  /* Their width with icons and names. */
  UIStackView *_lead;        /* The name or the tabs, and a line of state. */
  UILabel *_detail;
  SKButton *_button;
  SKButton *_sidebar;
  NSLayoutConstraint *_sidebar_w, *_sidebar_gap; /* 0 while it is hidden. */
  UIScrollView *_scroll;
}

- (instancetype)initWithIdentifier:(NSString *)identifier
                           leading:(UIView *)leading
                          trailing:(UIView *)trailing
                             exits:(BOOL)exits
                            action:(void (^)(void))action
{
  self = [super initWithFrame:CGRectZero];
  if (self == nil) {
    return nil;
  }
  self.translatesAutoresizingMaskIntoConstraints = YES;
  self.backgroundColor = UIColor.clearColor;
  self.accessibilityIdentifier = identifier;
  self.hidden = YES;

  /* The editor's name: a label in the bar's glass, not a control. */
  _name = [SKButton buttonWithTitle:@"" icon:nil style:SKButtonStyleGlass];
  _name.sectionShaped = YES; /* -=S=- (12-09) A group's corners, not a capsule. */
  _name.userInteractionEnabled = NO;
  _name.accessibilityTraits = UIAccessibilityTraitHeader;
  _name.accessibilityIdentifier = [identifier stringByAppendingString:@".name"];
  _name.translatesAutoresizingMaskIntoConstraints = NO;
  [_name setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [_name setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh
                                         forAxis:UILayoutConstraintAxisHorizontal];

  /* The pane's editors as tabs (the user's decision 26, R-d): a segmented control in the bar's
   * glass, each editor by its icon and name, the one showing selected; one tap shows another. */
  _tabs = [[SKSegmentedControl alloc] initWithItems:@[]];
  _tabs.glassBackground = YES;
  _tabs.equalWidths = NO;
  _tabs.content = SKSegmentContentAutomatic;
  _tabs.accessibilityIdentifier = [identifier stringByAppendingString:@".tabs"];
  _tabs.accessibilityLabel = @"Editor";
  _tabs.translatesAutoresizingMaskIntoConstraints = NO;
  _tabs.hidden = YES;
  [_tabs setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [_tabs addTarget:self action:@selector(sh_tabPicked) forControlEvents:UIControlEventValueChanged];
  /* (editors, 12-07) A line of state (#setDetail:). */
  _detail = [[UILabel alloc] init];
  _detail.textColor = UIColor.secondaryLabelColor;
  _detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  _detail.adjustsFontForContentSizeCategory = YES;
  _detail.lineBreakMode = NSLineBreakByTruncatingMiddle; /* (A path, as the Finder shows one.) */
  _detail.accessibilityIdentifier = [identifier stringByAppendingString:@".detail"];
  _detail.hidden = YES;
  [_detail setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];
  _lead = [[UIStackView alloc] initWithArrangedSubviews:@[ _name, _tabs, _detail ]];
  _lead.spacing = k_margin;
  _lead.axis = UILayoutConstraintAxisHorizontal;
  _lead.alignment = UIStackViewAlignmentCenter;
  _lead.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_lead];

  NSString *label = exits ? @"Exit Full Screen" : @"Fill Screen";
  _button = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleGlass];
  _button.sectionShaped = YES; /* -=S=- (12-09) */
  _button.symbol = exits ? @"arrow.down.right.and.arrow.up.left" :
                           @"arrow.up.left.and.arrow.down.right";
  _button.accessibilityLabel = label;
  _button.tooltip = label;
  _button.accessibilityIdentifier = [identifier stringByAppendingString:exits ? @".exit" : @".fill"];
  _button.translatesAutoresizingMaskIntoConstraints = NO;
  [_button addAction:[UIAction actionWithHandler:^(UIAction *) {
             action();
           }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  [self addSubview:_button];

  /* (editors, 12-07) The editor's sidebar as native panels (#sidebarShown). */
  _sidebar = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleGlass];
  _sidebar.sectionShaped = YES; /* -=S=- (12-09) */
  _sidebar.symbol = @"sidebar.right";
  _sidebar.accessibilityLabel = @"Sidebar";
  _sidebar.tooltip = @"Sidebar";
  _sidebar.accessibilityIdentifier = [identifier stringByAppendingString:@".sidebar"];
  _sidebar.translatesAutoresizingMaskIntoConstraints = NO;
  _sidebar.hidden = YES;
  __weak SHPaneBar *weak_self = self;
  [_sidebar addAction:[UIAction actionWithHandler:^(UIAction *) {
              SHPaneBar *bar = weak_self;
              if (bar && bar.sidebarAction) {
                bar.sidebarAction(bar->_sidebar);
              }
            }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  [self addSubview:_sidebar];

  _sidebar_w = [_sidebar.widthAnchor constraintEqualToConstant:0.0];
  _sidebar_gap = [_sidebar.trailingAnchor constraintEqualToAnchor:_button.leadingAnchor constant:0.0];
  [NSLayoutConstraint activateConstraints:@[
    _sidebar_gap,
    [_sidebar.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    [_sidebar.heightAnchor constraintEqualToConstant:k_button],
    _sidebar_w,
    [_lead.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:k_margin],
    [_lead.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    [_name.heightAnchor constraintEqualToConstant:k_button],
    [_tabs.heightAnchor constraintEqualToConstant:k_button],
    [_button.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-k_margin],
    [_button.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    [_button.heightAnchor constraintEqualToConstant:k_button],
    [_button.widthAnchor constraintEqualToConstant:k_button],
    [_lead.trailingAnchor constraintLessThanOrEqualToAnchor:_sidebar.leadingAnchor constant:-k_margin],
  ]];

  if (leading != nil || trailing != nil) {
    /* The editor's own groups between the two, leading and trailing, scrolling when the pane is
     * too narrow for all of them. */
    _scroll = [[UIScrollView alloc] init];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.clipsToBounds = YES;
    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    if (leading) {
      [items addObject:leading];
    }
    [items addObject:spacer];
    if (trailing) {
      [items addObject:trailing];
    }
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:items];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:row];
    [self addSubview:_scroll];
    UILayoutGuide *content = _scroll.contentLayoutGuide;
    UILayoutGuide *frame_guide = _scroll.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
      [_scroll.leadingAnchor constraintEqualToAnchor:_lead.trailingAnchor constant:k_margin],
      [_scroll.trailingAnchor constraintEqualToAnchor:_sidebar.leadingAnchor constant:-k_margin],
      [_scroll.topAnchor constraintEqualToAnchor:self.topAnchor],
      [_scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
      [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
      [row.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
      [row.topAnchor constraintEqualToAnchor:content.topAnchor],
      [row.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
      [row.heightAnchor constraintEqualToAnchor:frame_guide.heightAnchor],
      [row.widthAnchor constraintGreaterThanOrEqualToAnchor:frame_guide.widthAnchor],
    ]];
  }
  _groupsShown = YES;
  return self;
}

/* (The drawer's divider, whose touch zone straddles the bar's top edge, is dragged from on the
 * bar too: the layout's second resize recogniser on the native views takes a drag across the
 * line and leaves a tap to the bar's buttons, `_drawer_pan_over` in `sharit_touch_layout.mm`.) */

- (void)setName:(NSString *)name icon:(NSString *)icon
{
  if (![_name.title isEqualToString:name]) {
    _name.title = name;
    _name.accessibilityLabel = name;
  }
  if (icon != _name.icon && ![icon isEqualToString:_name.icon]) {
    _name.icon = icon;
  }
}

- (void)setDetail:(NSString *)detail
{
  if (_detail.hidden != (detail == nil)) {
    _detail.hidden = detail == nil;
  }
  if (detail != nil && ![_detail.text isEqualToString:detail]) {
    _detail.text = detail;
  }
}

- (void)setSidebarShown:(BOOL)sidebarShown
{
  _sidebarShown = sidebarShown;
  if (_sidebar.hidden == sidebarShown) {
    _sidebar.hidden = !sidebarShown;
    _sidebar_w.constant = sidebarShown ? k_button : 0.0;
    _sidebar_gap.constant = sidebarShown ? -k_margin : 0.0;
    [self setNeedsLayout];
  }
}

- (void)setTabs:(NSArray<SKEnumItem *> *)items selected:(NSString *)identifier
{
  /* (Called on every refresh: built again only when the editors changed.) */
  NSMutableString *key = [NSMutableString string];
  for (SKEnumItem *item in items) {
    [key appendFormat:@"%@|%@|%@\n", item.identifier, item.name, item.icon ?: @""];
  }
  const BOOL several = items.count > 1;
  if (![key isEqualToString:_tabs_key ?: @""]) {
    _tabs_key = [key copy];
    _tabs.content = SKSegmentContentAutomatic;
    _tabs.items = several ? items : @[];
    _tabs_text_width = several ? _tabs.intrinsicContentSize.width : 0.0;
    [self setNeedsLayout];
  }
  if (_tabs.hidden != !several) {
    _tabs.hidden = !several;
    _name.hidden = several;
  }
  if (several && identifier != nil && ![_tabs.selectedIdentifier isEqualToString:identifier]) {
    _tabs.selectedIdentifier = identifier; /* (Sends no event.) */
  }
  [self sh_tabsSay];
}

/** The tabs' value for VoiceOver (and a check): the name of the editor showing. */
- (void)sh_tabsSay
{
  NSString *name = nil;
  for (SKEnumItem *item in _tabs.items) {
    if ([item.identifier isEqualToString:_tabs.selectedIdentifier ?: @""]) {
      name = item.name;
    }
  }
  if (name != _tabs.accessibilityValue && ![name isEqualToString:_tabs.accessibilityValue ?: @""]) {
    _tabs.accessibilityValue = name;
  }
}

- (void)sh_tabPicked
{
  NSString *identifier = _tabs.selectedIdentifier;
  [self sh_tabsSay];
  if (identifier != nil && self.tabPicked) {
    self.tabPicked(identifier);
  }
}

/** The tabs by icon and name where the pane has the width for them, by icon alone where it has
 * not (a side drawer; beside the editor's own groups, which keep 160 pt to scroll in): the
 * names are still what VoiceOver reads. */
- (void)layoutSubviews
{
  if (!_tabs.hidden && _tabs_text_width > 0.0) {
    const CGFloat room = self.bounds.size.width - k_button - 3.0 * k_margin -
                         ((_scroll && !_scroll.hidden) ? 160.0 + k_margin : 0.0);
    const SKSegmentContent content = _tabs_text_width <= room ? SKSegmentContentAutomatic :
                                                                SKSegmentContentIcon;
    if (_tabs.content != content) {
      _tabs.content = content;
    }
  }
  [super layoutSubviews];
}

- (void)setGroupsShown:(BOOL)shown
{
  _groupsShown = shown;
  if (_scroll && _scroll.hidden != !shown) {
    _scroll.hidden = !shown;
  }
}

@end

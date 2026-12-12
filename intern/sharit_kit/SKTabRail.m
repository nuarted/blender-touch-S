/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKGlass.h"
#import "SKTabRail.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Space between the glass edge and the tabs (concentric fill corners). */
static const CGFloat k_rail_inset = 4.0;
static const CGFloat k_tab_spacing = 2.0;
static const CGFloat k_separator_size = 9.0;

/* -------------------------------------------------------------------- */
/** \name One tab
 * \{ */

@interface SKTabButton : SKControl
@property(nonatomic, strong) SKEnumItem *item;
@property(nonatomic) BOOL vertical;
@property(nonatomic) BOOL selectedTab;
@end

@implementation SKTabButton {
  UIView *_fill;
  SKGlassView *_fill_glass;
  UIImageView *_icon;
  UILabel *_label;
}

- (instancetype)initWithItem:(SKEnumItem *)item vertical:(BOOL)vertical
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _item = item;
  _vertical = vertical;
  _fill = [[UIView alloc] init];
  _fill.userInteractionEnabled = NO;
  _fill.layer.cornerCurve = kCACornerCurveContinuous;
  [self addSubview:_fill];
  /* -=S=- (12-09) The selection is the lit menu row's glass (#SKMakeHighlightGlass). */
  _fill_glass = SKMakeHighlightGlass();
  _fill_glass.frame = _fill.bounds;
  _fill_glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _fill_glass.hidden = YES;
  [_fill addSubview:_fill_glass];
  if (item.icon.length) {
    _icon = [[UIImageView alloc] init];
    _icon.contentMode = UIViewContentModeCenter;
    [self addSubview:_icon];
  }
  else {
    _label = [[UILabel alloc] init];
    _label.text = item.name;
    _label.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_label];
  }
  self.enabled = item.enabled;
  self.tooltip = item.name;
  self.accessibilityLabel = SKSpoken(item.name);
  self.accessibilityHint = item.itemDescription;
  [self sk_traitsDidChange];
  return self;
}

- (CGFloat)sk_side
{
  return [SKTheme controlHeightForTraits:self.traitCollection] + 6.0;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat s = [self sk_side];
  if (_label) {
    const CGFloat text = ceil([_label.text sizeWithAttributes:@{NSFontAttributeName : _label.font}]
                                  .width) +
                         16.0;
    return _vertical ? CGSizeMake(s, MAX(s, text)) : CGSizeMake(MAX(s, text), s);
  }
  return CGSizeMake(s, s);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  _icon.image = [SKIcons icon:_item.icon size:[SKTheme iconSizeForTraits:traits] * 1.15];
  _label.font = [SKTheme smallFontForTraits:traits];
  [self sk_updateLook];
}

- (void)setSelectedTab:(BOOL)selectedTab
{
  _selectedTab = selectedTab;
  [self sk_updateLook];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self sk_updateLook];
}

- (void)sk_updateLook
{
  UIColor *fill = UIColor.clearColor;
  if (_selectedTab) {
    /* (The glass, over the lit blue: a glass inside the dock's glass loses its own tint.) */
    fill = SKTheme.accentFill;
  }
  else if (self.highlighted) {
    fill = [UIColor colorWithWhite:1.0 alpha:0.14];
  }
  else if (SKTheme.buttonShapes) {
    fill = SKTheme.fieldFill; /* Button Shapes: a visible shape behind every icon tab. */
  }
  _fill.backgroundColor = fill;
  _fill_glass.hidden = !_selectedTab;
  UIColor *ink = _selectedTab ? SKTheme.accentContent : SKTheme.labelPrimary;
  _icon.tintColor = ink;
  _label.textColor = _selectedTab ? SKTheme.accentContent : SKTheme.labelSecondary;
  self.alpha = [self sk_contentAlpha];
  UIAccessibilityTraits t = UIAccessibilityTraitButton;
  if (_selectedTab) {
    t |= UIAccessibilityTraitSelected;
  }
  if (!self.enabled) {
    t |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = t;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  _fill.frame = b;
  _fill.layer.cornerRadius = MIN(10.0, MIN(b.size.width, b.size.height) * 0.3);
  _icon.frame = b;
  if (_label) {
    if (_vertical) {
      /* Turned as Blender draws vertical region tabs (reading bottom to top). */
      _label.transform = CGAffineTransformIdentity;
      _label.bounds = CGRectMake(0, 0, b.size.height, b.size.width);
      _label.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
      _label.transform = CGAffineTransformMakeRotation(-M_PI_2);
    }
    else {
      _label.transform = CGAffineTransformIdentity;
      _label.frame = b;
    }
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The rail
 * \{ */

@implementation SKTabRail {
  SKGlassView *_glass;
  UIScrollView *_scroll;
  UIStackView *_stack;
  NSMutableArray<SKTabButton *> *_buttons; /* Parallel to _items; NSNull for separators. */
  NSArray *_slots;
  UISwipeGestureRecognizer *_swipe_next;
  UISwipeGestureRecognizer *_swipe_prev;
}

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items vertical:(BOOL)vertical
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _vertical = vertical;
  _showsGlass = YES;
  _selectedIndex = -1;
  self.isAccessibilityElement = NO;
  self.accessibilityTraits = UIAccessibilityTraitTabBar;
  /* Each tab has its own hover effect; the rail itself has none. */
  for (id<UIInteraction> interaction in self.interactions) {
    if ([(NSObject *)interaction isKindOfClass:UIPointerInteraction.class]) {
      [self removeInteraction:interaction];
    }
  }

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeConcentric];
  _glass.minimumCornerRadius = 14.0;
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];
  _scroll = [[UIScrollView alloc] init];
  _scroll.showsVerticalScrollIndicator = NO;
  _scroll.showsHorizontalScrollIndicator = NO;
  _scroll.clipsToBounds = YES;
  [self addSubview:_scroll];
  _stack = [[UIStackView alloc] init];
  _stack.spacing = k_tab_spacing;
  _stack.alignment = UIStackViewAlignmentCenter;
  [_scroll addSubview:_stack];

  _swipe_next = [[UISwipeGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(sk_swipeNext:)];
  _swipe_prev = [[UISwipeGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(sk_swipePrev:)];
  [self addGestureRecognizer:_swipe_next];
  [self addGestureRecognizer:_swipe_prev];

  self.items = items;
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithItems:@[] vertical:YES];
}

- (void)setItems:(NSArray<SKEnumItem *> *)items
{
  _items = [items copy];
  [self sk_rebuild];
}

- (void)setVertical:(BOOL)vertical
{
  _vertical = vertical;
  [self sk_rebuild];
}

- (void)setShowsGlass:(BOOL)showsGlass
{
  _showsGlass = showsGlass;
  _glass.hidden = !showsGlass;
}

- (void)sk_rebuild
{
  for (UIView *v in _stack.arrangedSubviews) {
    [_stack removeArrangedSubview:v];
    [v removeFromSuperview];
  }
  _stack.axis = _vertical ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
  NSMutableArray *slots = [NSMutableArray array];
  _buttons = [NSMutableArray array];
  for (SKEnumItem *item in _items) {
    if (item.separator) {
      UIView *sep = [[UIView alloc] init];
      UIView *line = [[UIView alloc] init];
      line.backgroundColor = SKTheme.separator;
      line.translatesAutoresizingMaskIntoConstraints = NO;
      [sep addSubview:line];
      sep.translatesAutoresizingMaskIntoConstraints = NO;
      const CGFloat hair = 1.0;
      if (_vertical) {
        [NSLayoutConstraint activateConstraints:@[
          [sep.heightAnchor constraintEqualToConstant:k_separator_size],
          [sep.widthAnchor constraintEqualToConstant:20.0],
          [line.heightAnchor constraintEqualToConstant:hair],
          [line.widthAnchor constraintEqualToAnchor:sep.widthAnchor],
          [line.centerXAnchor constraintEqualToAnchor:sep.centerXAnchor],
          [line.centerYAnchor constraintEqualToAnchor:sep.centerYAnchor],
        ]];
      }
      else {
        [NSLayoutConstraint activateConstraints:@[
          [sep.widthAnchor constraintEqualToConstant:k_separator_size],
          [sep.heightAnchor constraintEqualToConstant:20.0],
          [line.widthAnchor constraintEqualToConstant:hair],
          [line.heightAnchor constraintEqualToAnchor:sep.heightAnchor],
          [line.centerXAnchor constraintEqualToAnchor:sep.centerXAnchor],
          [line.centerYAnchor constraintEqualToAnchor:sep.centerYAnchor],
        ]];
      }
      sep.isAccessibilityElement = NO;
      [_stack addArrangedSubview:sep];
      [slots addObject:NSNull.null];
      continue;
    }
    SKTabButton *button = [[SKTabButton alloc] initWithItem:item vertical:_vertical];
    [button addTarget:self
                  action:@selector(sk_tapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [_stack addArrangedSubview:button];
    [_buttons addObject:button];
    [slots addObject:button];
  }
  _slots = slots;
  _swipe_next.direction = _vertical ? UISwipeGestureRecognizerDirectionDown :
                                      UISwipeGestureRecognizerDirectionRight;
  _swipe_prev.direction = _vertical ? UISwipeGestureRecognizerDirectionUp :
                                      UISwipeGestureRecognizerDirectionLeft;
  if (_selectedIndex >= (NSInteger)_items.count) {
    _selectedIndex = -1;
  }
  [self sk_updateSelection];
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

- (CGSize)sk_stackSize
{
  return [_stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
}

- (CGSize)intrinsicContentSize
{
  const CGSize s = [self sk_stackSize];
  return CGSizeMake(s.width + 2.0 * k_rail_inset, s.height + 2.0 * k_rail_inset);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  for (SKTabButton *b in _buttons) {
    [b invalidateIntrinsicContentSize];
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _glass.frame = self.bounds;
  const CGRect inner = CGRectInset(self.bounds, k_rail_inset, k_rail_inset);
  _scroll.frame = inner;
  const CGSize s = [self sk_stackSize];
  if (_vertical) {
    _stack.frame = CGRectMake(0, 0, inner.size.width, s.height);
  }
  else {
    _stack.frame = CGRectMake(0, 0, s.width, inner.size.height);
  }
  _scroll.contentSize = _stack.frame.size;
  const BOOL scrolls = _vertical ? s.height > inner.size.height + 0.5 :
                                   s.width > inner.size.width + 0.5;
  /* A swipe on a rail that scrolls would fight the scrolling. */
  _swipe_next.enabled = !scrolls;
  _swipe_prev.enabled = !scrolls;
}

/* Selection. */

- (void)setSelectedIndex:(NSInteger)index
{
  [self setSelectedIndex:index animated:NO];
}

- (void)setSelectedIndex:(NSInteger)index animated:(BOOL)animated
{
  if (index < -1 || index >= (NSInteger)_items.count || (index >= 0 && _items[index].separator))
  {
    index = -1;
  }
  _selectedIndex = index;
  if (animated) {
    [SKTheme animate:^{
      [self sk_updateSelection];
    }
          completion:nil];
  }
  else {
    [self sk_updateSelection];
  }
}

- (NSString *)selectedIdentifier
{
  return _selectedIndex >= 0 ? _items[_selectedIndex].identifier : nil;
}

- (void)setSelectedIdentifier:(NSString *)identifier
{
  NSInteger found = -1;
  for (NSInteger i = 0; i < (NSInteger)_items.count; i++) {
    if (!_items[i].separator && [_items[i].identifier isEqualToString:identifier]) {
      found = i;
      break;
    }
  }
  self.selectedIndex = found;
}

- (void)sk_updateSelection
{
  for (NSInteger i = 0; i < (NSInteger)_slots.count; i++) {
    if (_slots[i] == NSNull.null) {
      continue;
    }
    ((SKTabButton *)_slots[i]).selectedTab = (i == _selectedIndex);
  }
  if (_selectedIndex >= 0 && _slots[_selectedIndex] != NSNull.null) {
    SKTabButton *b = _slots[_selectedIndex];
    [_scroll scrollRectToVisible:[_scroll convertRect:b.bounds fromView:b] animated:NO];
  }
}

- (void)sk_userSelect:(NSInteger)index
{
  if (index == _selectedIndex || index < 0) {
    return;
  }
  [self setSelectedIndex:index animated:YES];
  SKTabButton *b = _slots[index];
  [SKHaptics play:SKHapticEventSelection
           inView:b
               at:CGPointMake(CGRectGetMidX(b.bounds), CGRectGetMidY(b.bounds))];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
  if (_onSelect) {
    _onSelect(_items[index]);
  }
  UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, b);
}

- (void)sk_tapped:(SKTabButton *)button
{
  const NSUInteger i = [_slots indexOfObject:button];
  if (i != NSNotFound && button.enabled) {
    [self sk_userSelect:(NSInteger)i];
  }
}

- (NSInteger)sk_nextFrom:(NSInteger)i step:(NSInteger)step
{
  const NSInteger n = (NSInteger)_items.count;
  for (NSInteger k = i + step; k >= 0 && k < n; k += step) {
    if (!_items[k].separator && _items[k].enabled) {
      return k;
    }
  }
  return -1;
}

- (void)selectNext
{
  [self sk_userSelect:[self sk_nextFrom:_selectedIndex step:1]];
}

- (void)selectPrevious
{
  [self sk_userSelect:[self sk_nextFrom:(_selectedIndex < 0 ? (NSInteger)_items.count :
                                                              _selectedIndex)
                                   step:-1]];
}

- (void)sk_swipeNext:(UISwipeGestureRecognizer *)gr
{
  [self selectNext];
}

- (void)sk_swipePrev:(UISwipeGestureRecognizer *)gr
{
  [self selectPrevious];
}

@end

/** \} */

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKSegmented.h"

#import "SKGlass.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

@class SKSegmentedControl;

@interface SKSegmentedControl ()
- (void)sk_accessibilityPick:(NSInteger)index;
@end

/** One segment: icon and label, and the accessibility element VoiceOver lands on. */
@interface SKSegmentView : UIView
@property(nonatomic, weak) SKSegmentedControl *owner;
@property(nonatomic) NSInteger index;
@property(nonatomic, readonly) UIImageView *iconView;
@property(nonatomic, readonly) UILabel *titleLabel;
@property(nonatomic, readonly) UIView *highlightView;
/** Multiple selection: each selected segment's own fill. */
@property(nonatomic, readonly) UIView *selectionView;
@end

@implementation SKSegmentView

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.userInteractionEnabled = NO;
  self.isAccessibilityElement = YES;
  _selectionView = [[UIView alloc] init];
  _selectionView.layer.cornerCurve = kCACornerCurveContinuous;
  [self addSubview:_selectionView];
  _highlightView = [[UIView alloc] init];
  _highlightView.layer.cornerCurve = kCACornerCurveContinuous;
  _highlightView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
  _highlightView.alpha = 0.0;
  [self addSubview:_highlightView];
  _iconView = [[UIImageView alloc] init];
  _iconView.contentMode = UIViewContentModeCenter;
  [self addSubview:_iconView];
  _titleLabel = [[UILabel alloc] init];
  _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
  _titleLabel.textAlignment = NSTextAlignmentCenter;
  [self addSubview:_titleLabel];
  return self;
}

- (BOOL)accessibilityActivate
{
  [_owner sk_accessibilityPick:_index];
  return YES;
}

@end

@implementation SKSegmentedControl {
  NSMutableArray<SKSegmentView *> *_segments;
  NSMutableArray<UIView *> *_dividers;
  UIView *_pill;
  SKGlassView *_pill_glass;
  SKGlassView *_glass;
  NSMutableIndexSet *_selection;
  NSIndexSet *_selection_at_touch;
  NSInteger _pressed;
  BOOL _dragged;
  BOOL _drag_state; /* Multiple selection: the state a drag sets. */
}

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _equalWidths = YES;
  _pressed = -1;
  _selection = [NSMutableIndexSet indexSet];
  _segments = [NSMutableArray array];
  _dividers = [NSMutableArray array];
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  self.isAccessibilityElement = NO;
  self.accessibilityContainerType = UIAccessibilityContainerTypeSemanticGroup;

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.userInteractionEnabled = NO;
  _glass.hidden = YES;
  [self addSubview:_glass];

  _pill = [[UIView alloc] init];
  _pill.userInteractionEnabled = NO;
  _pill.layer.cornerCurve = kCACornerCurveContinuous;
  [self addSubview:_pill];
  /* -=S=- (12-09) The selected segment is the lit menu row's glass (#SKMakeHighlightGlass). */
  _pill_glass = SKMakeHighlightGlass();
  _pill_glass.frame = _pill.bounds;
  _pill_glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [_pill addSubview:_pill_glass];

  self.items = items;
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithItems:@[]];
}

/* -------------------------------------------------------------------- */
/* Properties. */

- (void)setItems:(NSArray<SKEnumItem *> *)items
{
  _items = [items copy];
  for (UIView *v in _segments) {
    [v removeFromSuperview];
  }
  for (UIView *v in _dividers) {
    [v removeFromSuperview];
  }
  [_segments removeAllObjects];
  [_dividers removeAllObjects];
  for (NSUInteger i = 0; i < _items.count; i++) {
    SKSegmentView *seg = [[SKSegmentView alloc] init];
    seg.owner = self;
    seg.index = (NSInteger)i;
    [self addSubview:seg];
    [_segments addObject:seg];
    if (i > 0) {
      UIView *div = [[UIView alloc] init];
      div.userInteractionEnabled = NO;
      div.backgroundColor = SKTheme.separator;
      [self insertSubview:div belowSubview:_pill];
      [_dividers addObject:div];
    }
  }
  [_selection removeIndexesInRange:NSMakeRange(_items.count, NSNotFound - _items.count)];
  self.accessibilityElements = _segments;
  [self sk_traitsDidChange];
}

- (void)setContent:(SKSegmentContent)content
{
  _content = content;
  [self sk_traitsDidChange];
}

- (void)setGlassBackground:(BOOL)glassBackground
{
  _glassBackground = glassBackground;
  [self sk_traitsDidChange];
}

- (void)setEqualWidths:(BOOL)equalWidths
{
  _equalWidths = equalWidths;
  [self sk_traitsDidChange];
}

- (NSInteger)selectedIndex
{
  return _selection.count ? (NSInteger)_selection.firstIndex : -1;
}

- (void)setSelectedIndex:(NSInteger)selectedIndex
{
  [_selection removeAllIndexes];
  if (selectedIndex >= 0 && (NSUInteger)selectedIndex < _items.count) {
    [_selection addIndex:(NSUInteger)selectedIndex];
  }
  [self sk_selectionChangedAnimated:NO];
}

- (NSString *)selectedIdentifier
{
  const NSInteger i = self.selectedIndex;
  return (i >= 0) ? _items[(NSUInteger)i].identifier : nil;
}

- (void)setSelectedIdentifier:(NSString *)selectedIdentifier
{
  NSInteger found = -1;
  for (NSUInteger i = 0; i < _items.count; i++) {
    if ([_items[i].identifier isEqualToString:selectedIdentifier]) {
      found = (NSInteger)i;
      break;
    }
  }
  self.selectedIndex = found;
}

- (NSIndexSet *)selectedIndexes
{
  return [_selection copy];
}

- (void)setSelectedIndexes:(NSIndexSet *)selectedIndexes
{
  [_selection removeAllIndexes];
  [_selection addIndexes:selectedIndexes];
  [_selection removeIndexesInRange:NSMakeRange(_items.count, NSNotFound - _items.count)];
  [self sk_selectionChangedAnimated:NO];
}

- (void)setAllowsMultipleSelection:(BOOL)allowsMultipleSelection
{
  _allowsMultipleSelection = allowsMultipleSelection;
  if (!allowsMultipleSelection && _selection.count > 1) {
    const NSUInteger first = _selection.firstIndex;
    [_selection removeAllIndexes];
    [_selection addIndex:first];
  }
  [self sk_selectionChangedAnimated:NO];
}

/* -------------------------------------------------------------------- */
/* Measuring. */

- (CGFloat)sk_visibleHeight
{
  UITraitCollection *traits = self.traitCollection;
  if (_glassBackground) {
    return round([SKTheme floatingButtonSizeForDensity:[SKTheme densityForTraits:traits]] *
                 [SKTheme scaleForTraits:traits]);
  }
  return [SKTheme controlHeightForTraits:traits];
}

- (BOOL)sk_showsIconForItem:(SKEnumItem *)item
{
  switch (_content) {
    case SKSegmentContentText:
      return NO;
    case SKSegmentContentIcon:
    case SKSegmentContentIconAndText:
      return YES;
    case SKSegmentContentAutomatic:
      return item.icon.length > 0;
  }
  return NO;
}

- (BOOL)sk_showsTextForItem:(SKEnumItem *)item
{
  switch (_content) {
    case SKSegmentContentIcon:
      return NO;
    case SKSegmentContentText:
    case SKSegmentContentIconAndText:
      return YES;
    case SKSegmentContentAutomatic:
      return item.name.length > 0;
  }
  return YES;
}

- (CGFloat)sk_padding
{
  return round(10.0 * [SKTheme scaleForTraits:self.traitCollection]);
}

- (CGFloat)sk_contentWidthAtIndex:(NSUInteger)i
{
  SKSegmentView *seg = _segments[i];
  const BOOL icon = seg.iconView.image != nil;
  const BOOL text = seg.titleLabel.text.length > 0;
  const CGFloat icon_w = icon ? [SKTheme iconSizeForTraits:self.traitCollection] : 0.0;
  const CGFloat gap = (icon && text) ? round(5.0 * [SKTheme scaleForTraits:self.traitCollection]) :
                                       0.0;
  const CGFloat text_w = text ? ceil([seg.titleLabel intrinsicContentSize].width) : 0.0;
  const CGFloat w = 2.0 * [self sk_padding] + icon_w + gap + text_w;
  /* Icon-only segments are at least as wide as tall. */
  return MAX(w, round([self sk_visibleHeight] * (text ? 1.0 : 1.25)));
}

- (CGSize)intrinsicContentSize
{
  CGFloat w = 0.0;
  CGFloat widest = 0.0;
  for (NSUInteger i = 0; i < _segments.count; i++) {
    const CGFloat cw = [self sk_contentWidthAtIndex:i];
    w += cw;
    widest = MAX(widest, cw);
  }
  if (_equalWidths) {
    w = widest * (CGFloat)_segments.count;
  }
  return CGSizeMake(ceil(w), [self sk_visibleHeight]);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  UIFont *font = [SKTheme bodyFontForTraits:traits];
  for (NSUInteger i = 0; i < _segments.count; i++) {
    SKEnumItem *item = _items[i];
    SKSegmentView *seg = _segments[i];
    seg.iconView.image = [self sk_showsIconForItem:item] ?
                             [[SKIcons icon:item.icon size:icon]
                                 imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] :
                             nil;
    seg.titleLabel.text = [self sk_showsTextForItem:item] ? item.name : nil;
    seg.titleLabel.font = font;
  }
  _glass.hidden = !_glassBackground;
  for (UIView *div in _dividers) {
    div.backgroundColor = SKTheme.separator;
  }
  [self sk_selectionChangedAnimated:NO];
}

/** Segment frames for the current bounds. */
- (NSArray<NSValue *> *)sk_segmentFrames
{
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  const CGFloat y = round((b.size.height - h) * 0.5);
  const NSUInteger n = _segments.count;
  NSMutableArray<NSValue *> *frames = [NSMutableArray arrayWithCapacity:n];
  if (n == 0) {
    return frames;
  }
  CGFloat widths[64];
  const NSUInteger count = MIN(n, (NSUInteger)64);
  CGFloat total = 0.0;
  for (NSUInteger i = 0; i < count; i++) {
    widths[i] = _equalWidths ? 1.0 : [self sk_contentWidthAtIndex:i];
    total += widths[i];
  }
  CGFloat x = 0.0;
  for (NSUInteger i = 0; i < count; i++) {
    const CGFloat w = (i + 1 == count) ? b.size.width - x :
                                         round(b.size.width * widths[i] / MAX(total, 1.0));
    [frames addObject:[NSValue valueWithCGRect:CGRectMake(x, y, w, h)]];
    x += w;
  }
  return frames;
}

- (CGFloat)sk_cornerRadius
{
  return _glassBackground ? [self sk_visibleHeight] * 0.5 : SKTheme.fieldCornerRadius;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  _glass.frame = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);

  NSArray<NSValue *> *frames = [self sk_segmentFrames];
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  const CGFloat inset = 2.0;
  const CGFloat radius = MAX(2.0, [self sk_cornerRadius] - inset);
  const CGFloat px = 1.0 / MAX(1.0, self.traitCollection.displayScale);

  for (NSUInteger i = 0; i < frames.count; i++) {
    SKSegmentView *seg = _segments[i];
    const CGRect f = frames[i].CGRectValue;
    seg.frame = f;
    seg.highlightView.frame = CGRectInset(seg.bounds, inset, inset);
    seg.highlightView.layer.cornerRadius = radius;
    seg.selectionView.frame = seg.highlightView.frame;
    seg.selectionView.layer.cornerRadius = radius;

    const BOOL icon = seg.iconView.image != nil;
    const BOOL text = seg.titleLabel.text.length > 0;
    const CGFloat icon_w = icon ? [SKTheme iconSizeForTraits:self.traitCollection] : 0.0;
    const CGFloat gap = (icon && text) ? round(5.0 * scale) : 0.0;
    const CGFloat pad = MIN([self sk_padding], f.size.width * 0.15);
    const CGFloat text_w = text ? MIN(ceil([seg.titleLabel intrinsicContentSize].width),
                                      MAX(0.0, f.size.width - 2.0 * pad - icon_w - gap)) :
                                  0.0;
    const CGFloat content_w = icon_w + gap + text_w;
    const CGFloat x0 = round((f.size.width - content_w) * 0.5);
    seg.iconView.frame = CGRectMake(x0, round((f.size.height - icon_w) * 0.5), icon_w, icon_w);
    const CGFloat line = ceil(seg.titleLabel.font.lineHeight);
    seg.titleLabel.frame = CGRectMake(
        x0 + icon_w + gap, round((f.size.height - line) * 0.5), text_w, line);

    if (i > 0) {
      UIView *div = _dividers[i - 1];
      const CGFloat dh = round(f.size.height * 0.5);
      div.frame = CGRectMake(f.origin.x - px * 0.5, f.origin.y + round((f.size.height - dh) * 0.5),
                             px, dh);
      /* No divider beside a selected segment (as UISegmentedControl). */
      div.alpha = ([_selection containsIndex:i] || [_selection containsIndex:i - 1]) ? 0.0 :
                                                                                       1.0;
    }
  }

  /* The single-selection pill moves between segments. */
  const NSInteger sel = self.selectedIndex;
  if (!_allowsMultipleSelection && sel >= 0 && (NSUInteger)sel < frames.count &&
      !(self.propertyState & SKPropertyStateIndeterminate))
  {
    _pill.hidden = NO;
    _pill.frame = CGRectInset(frames[(NSUInteger)sel].CGRectValue, inset, inset);
    _pill.layer.cornerRadius = radius;
  }
  else {
    _pill.hidden = YES;
  }
}

- (void)drawRect:(CGRect)rect
{
  if (_glassBackground) {
    return;
  }
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  const CGRect visible = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  SKDrawFieldBackground(visible, UIRectCornerAllCorners, SKTheme.fieldFill);
  CGContextRestoreGState(ctx);
}

/* -------------------------------------------------------------------- */
/* Appearance. */

- (UIColor *)sk_selectedFill
{
  return self.stateTint ?: SKTheme.accentFill;
}

- (void)sk_selectionChangedAnimated:(BOOL)animated
{
  void (^apply)(void) = ^{
    const CGFloat alpha = self.sk_contentAlpha;
    UIColor *fill = [self sk_selectedFill];
    UIColor *on_text = self.stateTint ? SKTextColorOnColor(fill) : SKTheme.accentContent;
    const BOOL mixed = (self.propertyState & SKPropertyStateIndeterminate) != 0;
    /* (The accent's pill is the glass; a state's tint stays its flat colour.) */
    /* (-=S=- 12-09) The lit blue under the glass too: a glass inside another glass (a popover, the
     * dock) loses its own tint, so the fill under it keeps the blue, as the tool column's key. */
    self->_pill.backgroundColor = self.stateTint ? fill : SKTheme.accentFill;
    self->_pill_glass.hidden = self.stateTint != nil;
    self->_pill.alpha = alpha;
    for (NSUInteger i = 0; i < self->_segments.count; i++) {
      SKSegmentView *seg = self->_segments[i];
      SKEnumItem *item = self->_items[i];
      const BOOL selected = [self->_selection containsIndex:i] && !mixed;
      UIColor *color = selected ? on_text : SKTheme.labelPrimary;
      seg.titleLabel.textColor = color;
      seg.iconView.tintColor = color;
      const CGFloat item_alpha = alpha * (item.enabled ? 1.0 : 0.35);
      seg.titleLabel.alpha = item_alpha;
      seg.iconView.alpha = item_alpha;
      seg.selectionView.backgroundColor = (self->_allowsMultipleSelection && selected) ?
                                [fill colorWithAlphaComponent:alpha] :
                                UIColor.clearColor;
      seg.highlightView.alpha = ((NSInteger)i == self->_pressed && !selected) ? 1.0 : 0.0;
    }
    [self setNeedsLayout];
    [self layoutIfNeeded];
  };
  if (animated && self.window) {
    [SKTheme animate:apply completion:nil];
  }
  else {
    apply();
  }
  [self setNeedsDisplay];
  [self sk_updateAccessibility];
}

/* -------------------------------------------------------------------- */
/* Touch. */

- (NSInteger)sk_indexAtX:(CGFloat)x
{
  NSArray<NSValue *> *frames = [self sk_segmentFrames];
  if (frames.count == 0) {
    return -1;
  }
  for (NSUInteger i = 0; i < frames.count; i++) {
    if (x < CGRectGetMaxX(frames[i].CGRectValue)) {
      return (NSInteger)i;
    }
  }
  return (NSInteger)frames.count - 1;
}

- (BOOL)sk_itemEnabled:(NSInteger)i
{
  return i >= 0 && (NSUInteger)i < _items.count && _items[(NSUInteger)i].enabled;
}

/** Applies a user pick (single selection) or a flag change, with haptic and event. */
- (void)sk_userSetIndex:(NSInteger)i on:(BOOL)on
{
  if (![self sk_itemEnabled:i]) {
    return;
  }
  const NSUInteger u = (NSUInteger)i;
  if (_allowsMultipleSelection) {
    if ([_selection containsIndex:u] == on) {
      return;
    }
    if (on) {
      [_selection addIndex:u];
    }
    else {
      [_selection removeIndex:u];
    }
  }
  else {
    if (self.selectedIndex == i && !(self.propertyState & SKPropertyStateIndeterminate)) {
      return;
    }
    [_selection removeAllIndexes];
    [_selection addIndex:u];
  }
  [self sk_selectionChangedAnimated:YES];
  [self sk_playHaptic:SKHapticEventSelection];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super beginTrackingWithTouch:touch withEvent:event];
  _selection_at_touch = [_selection copy];
  _dragged = NO;
  const NSInteger i = [self sk_indexAtX:[touch locationInView:self].x];
  _pressed = [self sk_itemEnabled:i] ? i : -1;
  [self sk_selectionChangedAnimated:NO];
  return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super continueTrackingWithTouch:touch withEvent:event];
  const NSInteger i = [self sk_indexAtX:[touch locationInView:self].x];
  if (i == _pressed || ![self sk_itemEnabled:i]) {
    return YES;
  }
  if (!_dragged) {
    /* The drag starts: the first segment takes part too. */
    _dragged = YES;
    if (_allowsMultipleSelection && _pressed >= 0) {
      _drag_state = ![_selection containsIndex:(NSUInteger)_pressed];
      [self sk_userSetIndex:_pressed on:_drag_state];
    }
  }
  _pressed = i;
  [self sk_userSetIndex:i on:_allowsMultipleSelection ? _drag_state : YES];
  [self sk_selectionChangedAnimated:YES];
  return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  const NSInteger pressed = _pressed;
  _pressed = -1;
  if (!_dragged && pressed >= 0 && touch) {
    const CGPoint p = [touch locationInView:self];
    if (CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), p)) {
      const BOOL on = _allowsMultipleSelection ?
                          ![_selection containsIndex:(NSUInteger)pressed] :
                          YES;
      [self sk_userSetIndex:pressed on:on];
    }
  }
  [self sk_selectionChangedAnimated:YES];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
  [super cancelTrackingWithEvent:event];
  _pressed = -1;
  if (_selection_at_touch && ![_selection isEqualToIndexSet:_selection_at_touch]) {
    [_selection removeAllIndexes];
    [_selection addIndexes:_selection_at_touch];
    [self sk_selectionChangedAnimated:YES];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:SKControlEventEditingCancelled];
  }
  else {
    [self sk_selectionChangedAnimated:YES];
  }
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (void)sk_accessibilityPick:(NSInteger)index
{
  if (!self.enabled) {
    return;
  }
  const BOOL on = _allowsMultipleSelection ? ![_selection containsIndex:(NSUInteger)index] : YES;
  [self sk_userSetIndex:index on:on];
}

- (void)sk_updateAccessibility
{
  const NSUInteger n = _segments.count;
  const BOOL mixed = (self.propertyState & SKPropertyStateIndeterminate) != 0;
  for (NSUInteger i = 0; i < n; i++) {
    SKSegmentView *seg = _segments[i];
    SKEnumItem *item = _items[i];
    seg.accessibilityLabel = SKSpoken(item.name.length ? item.name : item.identifier);
    seg.accessibilityHint = item.itemDescription;
    UIAccessibilityTraits traits = UIAccessibilityTraitButton;
    if ([_selection containsIndex:i] && !mixed) {
      traits |= UIAccessibilityTraitSelected;
    }
    if (!item.enabled || !self.enabled) {
      traits |= UIAccessibilityTraitNotEnabled;
    }
    seg.accessibilityTraits = traits;
    seg.accessibilityValue = [NSString
        localizedStringWithFormat:NSLocalizedString(@"%lu of %lu", nil),
                                  (unsigned long)(i + 1),
                                  (unsigned long)n];
  }
}

@end

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKPullDown.h"

#import "SKGlass.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Glass height for the controls layer, field height elsewhere. */
static CGFloat visible_height(UITraitCollection *traits, BOOL glass)
{
  if (glass) {
    return round([SKTheme floatingButtonSizeForDensity:[SKTheme densityForTraits:traits]] *
                 [SKTheme scaleForTraits:traits]);
  }
  return [SKTheme controlHeightForTraits:traits];
}

/* -------------------------------------------------------------------- */
/** \name Pull-down button (`Menu`, `Popover`, `Block`)
 * \{ */

@implementation SKPullDownButton {
  SKGlassView *_glass;
  UIImageView *_icon_view;
  UILabel *_title_label;
  UIImageView *_chevron_view;
}

+ (instancetype)menuButtonWithItems:(NSArray<SKEnumItem *> *)items
{
  SKPullDownButton *button = [[SKPullDownButton alloc] initWithFrame:CGRectZero];
  button.kind = SKPullDownKindMenu;
  button.items = items;
  return button;
}

+ (instancetype)popoverButtonWithTitle:(NSString *)title icon:(NSString *)icon
{
  SKPullDownButton *button = [[SKPullDownButton alloc] initWithFrame:CGRectZero];
  button.kind = SKPullDownKindPopover;
  button.title = title;
  button.icon = icon;
  return button;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _items = @[];
  _selectedIndex = -1;
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;

  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.userInteractionEnabled = NO;
  [self addSubview:_glass];
  _icon_view = [[UIImageView alloc] init];
  _icon_view.contentMode = UIViewContentModeCenter;
  [self addSubview:_icon_view];
  _title_label = [[UILabel alloc] init];
  _title_label.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:_title_label];
  _chevron_view = [[UIImageView alloc] init];
  _chevron_view.contentMode = UIViewContentModeCenter;
  [self addSubview:_chevron_view];
  for (UIView *v in @[ _icon_view, _title_label, _chevron_view ]) {
    v.userInteractionEnabled = NO;
  }

  /* UIControl's own menu interaction opens the menu on touch-down and supports
   * press-drag-release; SKControl's long-press context menu stays separate. */
  self.contextMenuInteractionEnabled = YES;
  self.showsMenuAsPrimaryAction = YES;
  [self sk_traitsDidChange];
  return self;
}

/* -------------------------------------------------------------------- */
/* Properties. */

- (void)setKind:(SKPullDownKind)kind
{
  _kind = kind;
  self.showsMenuAsPrimaryAction = (kind == SKPullDownKindMenu);
  self.contextMenuInteractionEnabled = (kind == SKPullDownKindMenu);
  [self sk_traitsDidChange];
}

- (void)setStyle:(SKPullDownStyle)style
{
  _style = style;
  [self sk_traitsDidChange];
}

- (void)setItems:(NSArray<SKEnumItem *> *)items
{
  _items = [items copy] ?: @[];
  if (_selectedIndex >= (NSInteger)_items.count) {
    _selectedIndex = -1;
  }
  [self sk_traitsDidChange];
}

- (void)setSelectedIndex:(NSInteger)selectedIndex
{
  _selectedIndex = (selectedIndex >= 0 && selectedIndex < (NSInteger)_items.count &&
                    !_items[(NSUInteger)selectedIndex].separator) ?
                       selectedIndex :
                       -1;
  [self sk_traitsDidChange];
}

- (NSString *)selectedIdentifier
{
  return (_selectedIndex >= 0) ? _items[(NSUInteger)_selectedIndex].identifier : nil;
}

- (void)setSelectedIdentifier:(NSString *)selectedIdentifier
{
  NSInteger found = -1;
  for (NSUInteger i = 0; i < _items.count; i++) {
    if (!_items[i].separator && [_items[i].identifier isEqualToString:selectedIdentifier]) {
      found = (NSInteger)i;
      break;
    }
  }
  self.selectedIndex = found;
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  [self sk_traitsDidChange];
}

- (void)setIcon:(NSString *)icon
{
  _icon = [icon copy];
  [self sk_traitsDidChange];
}

- (void)setIconOnly:(BOOL)iconOnly
{
  _iconOnly = iconOnly;
  [self sk_traitsDidChange];
}

- (void)setHidesChevron:(BOOL)hidesChevron
{
  _hidesChevron = hidesChevron;
  _chevron_view.hidden = hidesChevron;
  [self invalidateIntrinsicContentSize];
  [self sk_traitsDidChange];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self sk_updateAppearance];
}

- (SKEnumItem *)sk_currentItem
{
  return (_selectedIndex >= 0) ? _items[(NSUInteger)_selectedIndex] : nil;
}

- (NSString *)sk_shownTitle
{
  if (_iconOnly) {
    return nil;
  }
  if (self.propertyState & SKPropertyStateIndeterminate) {
    return @"–";
  }
  return _title ?: [self sk_currentItem].name;
}

- (NSString *)sk_shownIcon
{
  return _icon ?: [self sk_currentItem].icon;
}

/* -------------------------------------------------------------------- */
/* Measuring and layout. */

- (CGFloat)sk_visibleHeight
{
  return visible_height(self.traitCollection, _style == SKPullDownStyleGlass);
}

- (CGFloat)sk_padding
{
  const CGFloat scale = [SKTheme scaleForTraits:self.traitCollection];
  return (_style == SKPullDownStyleGlass) ? round([self sk_visibleHeight] * 0.35) :
                                            round(8.0 * scale);
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat scale = [SKTheme scaleForTraits:traits];
  const CGFloat icon = _icon_view.image ? [SKTheme iconSizeForTraits:traits] : 0.0;
  const CGFloat chevron = _hidesChevron ? 0.0 : round([SKTheme iconSizeForTraits:traits] * 0.75);
  const CGFloat gap = round(6.0 * scale);
  const CGFloat text = [self sk_shownTitle].length ?
                           ceil([_title_label intrinsicContentSize].width) :
                           0.0;
  CGFloat w = 2.0 * [self sk_padding] + icon + (icon > 0.0 && text > 0.0 ? gap : 0.0) + text +
              (_hidesChevron ? 0.0 : gap + chevron);
  if (_hidesChevron) {
    w = MAX(w, 44.0); /* (One glyph: still a whole touch target.) */
  }
  return CGSizeMake(ceil(w), [self sk_visibleHeight]);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  NSString *icon_name = [self sk_shownIcon];
  _icon_view.image = icon_name.length ?
                         [[SKIcons icon:icon_name size:icon]
                             imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] :
                         nil;
  _title_label.font = [SKTheme bodyFontForTraits:traits];
  _title_label.text = [self sk_shownTitle];
  NSString *chevron = (_kind == SKPullDownKindMenu) ? @"chevron.up.chevron.down" :
                                                      @"chevron.down";
  _chevron_view.image = [SKIcons symbol:chevron size:round(icon * 0.75)];
  [self sk_updateAppearance];
}

- (void)sk_updateAppearance
{
  const BOOL active = self.highlighted || _menuOpen;
  UIColor *tint = self.stateTint;
  _glass.hidden = (_style == SKPullDownStyleField) ||
                  (_style == SKPullDownStylePlain && !active);
  _glass.tint = (_style == SKPullDownStyleGlass) ? tint : nil;
  const CGFloat alpha = self.sk_contentAlpha;
  _glass.alpha = alpha;
  UIColor *content = tint ? SKTextColorOnColor(tint) : SKTheme.labelPrimary;
  if (_style == SKPullDownStylePlain && tint) {
    content = tint;
  }
  _title_label.textColor = content;
  _icon_view.tintColor = content;
  _chevron_view.tintColor = tint ? content : SKTheme.labelSecondary;
  _title_label.alpha = _icon_view.alpha = _chevron_view.alpha = alpha;
  [self sk_updateAccessibility];
  [self setNeedsLayout];
  [self setNeedsDisplay];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  UITraitCollection *traits = self.traitCollection;
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  const CGRect visible = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  _glass.frame = visible;

  const CGFloat scale = [SKTheme scaleForTraits:traits];
  const CGFloat pad = [self sk_padding];
  const CGFloat gap = round(6.0 * scale);
  const CGFloat icon = _icon_view.image ? [SKTheme iconSizeForTraits:traits] : 0.0;
  const CGFloat chevron = _hidesChevron ? 0.0 : round([SKTheme iconSizeForTraits:traits] * 0.75);
  const CGFloat mid = CGRectGetMidY(visible);
  const BOOL has_text = _title_label.text.length > 0;
  const CGFloat text_full = has_text ? ceil([_title_label intrinsicContentSize].width) : 0.0;
  const CGFloat icon_gap = (icon > 0.0 && has_text) ? gap : 0.0;
  const CGFloat line = ceil(_title_label.font.lineHeight);

  if (_style == SKPullDownStyleField && !_iconOnly) {
    /* Blender's menu button: icon and text on the left, the arrows at the right edge. */
    const CGFloat text_w = MAX(0.0, MIN(text_full, b.size.width - 2.0 * pad - icon - icon_gap -
                                                       gap - chevron));
    _icon_view.frame = CGRectMake(pad, round(mid - icon * 0.5), icon, icon);
    _title_label.frame = CGRectMake(pad + icon + icon_gap, round(mid - line * 0.5), text_w, line);
    _chevron_view.frame = CGRectMake(
        b.size.width - pad - chevron, round(mid - chevron * 0.5), chevron, chevron);
    return;
  }
  /* Compact: everything centered. */
  const CGFloat text_w = MAX(0.0, MIN(text_full, b.size.width - 2.0 * pad - icon - icon_gap -
                                                     gap - chevron));
  const CGFloat content = icon + icon_gap + text_w + (_hidesChevron ? 0.0 : gap + chevron);
  CGFloat x = round((b.size.width - content) * 0.5);
  _icon_view.frame = CGRectMake(x, round(mid - icon * 0.5), icon, icon);
  x += icon + icon_gap;
  _title_label.frame = CGRectMake(x, round(mid - line * 0.5), text_w, line);
  x += text_w + gap;
  _chevron_view.frame = CGRectMake(x, round(mid - chevron * 0.5), chevron, chevron);
}

- (void)drawRect:(CGRect)rect
{
  if (_style != SKPullDownStyleField) {
    return;
  }
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [self sk_visibleHeight]);
  const CGRect visible = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  UIColor *fill = (self.highlighted || _menuOpen) ? SKTheme.fieldFillActive : SKTheme.fieldFill;
  UIColor *tint = self.stateTint;
  if (tint) {
    fill = [tint colorWithAlphaComponent:0.85];
  }
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha);
  SKDrawFieldBackground(visible, UIRectCornerAllCorners, fill);
  CGContextRestoreGState(ctx);
}

/* -------------------------------------------------------------------- */
/* The menu. */

- (void)sk_pick:(NSInteger)index
{
  if (index == _selectedIndex && !(self.propertyState & SKPropertyStateIndeterminate)) {
    return;
  }
  self.selectedIndex = index;
  [self sk_playHaptic:SKHapticEventSelection];
  [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (NSArray<UIMenuElement *> *)sk_elementsForItems:(NSArray<SKEnumItem *> *)items
                                        topLevel:(BOOL)top_level
{
  const CGFloat icon_size = [SKTheme iconSizeForTraits:self.traitCollection];
  __weak SKPullDownButton *weak_self = self;
  NSMutableArray<UIMenuElement *> *out = [NSMutableArray array];
  NSMutableArray<UIMenuElement *> *group = [NSMutableArray array];
  /* Changed after the block below is made, so shared with it. */
  __block NSString *heading = nil;
  __block BOOL in_group = NO;

  void (^close_group)(void) = ^{
    if (group.count == 0 && heading == nil) {
      return;
    }
    if (in_group) {
      [out addObject:[UIMenu menuWithTitle:heading ?: @""
                                     image:nil
                                identifier:nil
                                   options:UIMenuOptionsDisplayInline
                                  children:[group copy]]];
    }
    else {
      [out addObjectsFromArray:group];
    }
    [group removeAllObjects];
  };

  for (NSUInteger i = 0; i < items.count; i++) {
    SKEnumItem *item = items[i];
    if (item.separator) {
      close_group();
      heading = item.name.length ? item.name : nil;
      in_group = YES;
      continue;
    }
    UIImage *image = item.icon.length ? [SKIcons icon:item.icon size:icon_size] : nil;
    if (item.children.count) {
      UIMenu *sub = [UIMenu menuWithTitle:item.name
                                    image:image
                               identifier:nil
                                  options:0
                                 children:[self sk_elementsForItems:item.children
                                                          topLevel:NO]];
      [group addObject:sub];
      continue;
    }
    const NSInteger index = (NSInteger)i;
    UIAction *action = [UIAction actionWithTitle:item.name
                                           image:image
                                      identifier:nil
                                         handler:^(UIAction *a) {
                                           if (top_level) {
                                             [weak_self sk_pick:index];
                                           }
                                         }];
    action.discoverabilityTitle = item.itemDescription;
    if (!item.enabled) {
      action.attributes = UIMenuElementAttributesDisabled;
    }
    if (item.destructive) {
      action.attributes |= UIMenuElementAttributesDestructive;
    }
    if (top_level && index == _selectedIndex &&
        !(self.propertyState & SKPropertyStateIndeterminate))
    {
      action.state = UIMenuElementStateOn;
    }
    [group addObject:action];
  }
  close_group();
  return out;
}

- (UIMenu *)sk_buildMenu
{
  return [UIMenu menuWithTitle:_menuTitle ?: @""
                         image:nil
                    identifier:nil
                       options:UIMenuOptionsSingleSelection
                      children:[self sk_elementsForItems:_items topLevel:YES]];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  if (interaction == self.contextMenuInteraction) {
    if (_kind != SKPullDownKindMenu || !self.enabled) {
      return nil;
    }
    __weak SKPullDownButton *weak_self = self;
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil
                    previewProvider:nil
                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
                       return [weak_self sk_buildMenu];
                     }];
  }
  return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                           animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction
      willDisplayMenuForConfiguration:configuration
                             animator:animator];
  if (interaction == self.contextMenuInteraction) {
    _menuOpen = YES;
    [self sk_updateAppearance];
  }
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction
        willEndForConfiguration:configuration
                       animator:animator];
  if (interaction == self.contextMenuInteraction) {
    _menuOpen = NO;
    [self sk_updateAppearance];
  }
}

/* Popover kind: tap. */

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_kind != SKPullDownKindPopover || touch == nil) {
    return;
  }
  if (CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), [touch locationInView:self])) {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
}

/* -------------------------------------------------------------------- */
/* Accessibility. */

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  return _menuTitle ?: (_kind == SKPullDownKindPopover ? _title : nil);
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  if (_kind == SKPullDownKindMenu) {
    self.accessibilityValue = (self.propertyState & SKPropertyStateIndeterminate) ?
                                  NSLocalizedString(@"Mixed", nil) :
                                  [self sk_currentItem].name;
  }
  else {
    self.accessibilityValue = (_title && _menuTitle) ? _title : nil;
  }
}

- (BOOL)accessibilityActivate
{
  if (_kind == SKPullDownKindPopover) {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    return YES;
  }
  /* Let UIKit open the menu (it simulates the tap). */
  return NO;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Menu bar item (`Pulldown`)
 * \{ */

@implementation SKMenuBarItem {
  SKGlassView *_glass;
  UILabel *_title_label;
}

+ (instancetype)itemWithTitle:(NSString *)title menu:(UIMenu *)menu
{
  SKMenuBarItem *item = [[SKMenuBarItem alloc] initWithFrame:CGRectZero];
  item.title = title;
  item.menu = menu;
  return item;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _title = @"";
  self.backgroundColor = UIColor.clearColor;
  _glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _glass.userInteractionEnabled = NO;
  _glass.alpha = 0.0;
  [self addSubview:_glass];
  _title_label = [[UILabel alloc] init];
  _title_label.userInteractionEnabled = NO;
  _title_label.textAlignment = NSTextAlignmentCenter;
  [self addSubview:_title_label];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_updateAppearance)
                                             name:UIAccessibilityButtonShapesEnabledStatusDidChangeNotification
                                           object:nil];
  [self sk_traitsDidChange];
  return self;
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy] ?: @"";
  _title_label.text = _title;
  [self sk_traitsDidChange];
}

- (void)setMenu:(UIMenu *)menu
{
  _menu = [menu copy];
  [self sk_updateMenuMode];
}

- (void)setMenuProvider:(UIMenu *_Nullable (^)(SKMenuBarItem *))menuProvider
{
  _menuProvider = [menuProvider copy];
  [self sk_updateMenuMode];
}

- (void)sk_updateMenuMode
{
  const BOOL has_menu = (_menu != nil || _menuProvider != nil);
  self.contextMenuInteractionEnabled = has_menu;
  self.showsMenuAsPrimaryAction = has_menu;
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self sk_updateAppearance];
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat pad = round(10.0 * [SKTheme scaleForTraits:traits]);
  return CGSizeMake(ceil([_title_label intrinsicContentSize].width) + 2.0 * pad,
                    [SKTheme controlHeightForTraits:traits]);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  _title_label.font = [SKTheme bodyFontForTraits:self.traitCollection];
  [self sk_updateAppearance];
}

- (void)sk_updateAppearance
{
  const BOOL active = self.highlighted || _menuOpen;
  /* Plain text; glass while pressed or open (and always under Button Shapes). */
  const CGFloat target = (active || SKTheme.buttonShapes) ? 1.0 : 0.0;
  if (self.window && _glass.alpha != target) {
    [SKTheme animate:^{
      self->_glass.alpha = target;
    }
          completion:nil];
  }
  else {
    _glass.alpha = target;
  }
  _title_label.textColor = SKTheme.labelPrimary;
  _title_label.alpha = self.sk_contentAlpha;
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat h = MIN(b.size.height, [SKTheme controlHeightForTraits:self.traitCollection]);
  _glass.frame = CGRectMake(0.0, round((b.size.height - h) * 0.5), b.size.width, h);
  const CGFloat line = ceil(_title_label.font.lineHeight);
  _title_label.frame = CGRectMake(0.0, round((b.size.height - line) * 0.5), b.size.width, line);
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : _title;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  if (interaction == self.contextMenuInteraction) {
    if (!self.enabled) {
      return nil;
    }
    __weak SKMenuBarItem *weak_self = self;
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil
                    previewProvider:nil
                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
                       SKMenuBarItem *item = weak_self;
                       if (item == nil) {
                         return nil;
                       }
                       return item.menuProvider ? item.menuProvider(item) : item.menu;
                     }];
  }
  return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                           animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction
      willDisplayMenuForConfiguration:configuration
                             animator:animator];
  if (interaction == self.contextMenuInteraction) {
    _menuOpen = YES;
    [self sk_updateAppearance];
  }
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction
        willEndForConfiguration:configuration
                       animator:animator];
  if (interaction == self.contextMenuInteraction) {
    _menuOpen = NO;
    [self sk_updateAppearance];
  }
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (_menu || _menuProvider || touch == nil) {
    return;
  }
  if (CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), [touch locationInView:self])) {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
}

@end

/** \} */

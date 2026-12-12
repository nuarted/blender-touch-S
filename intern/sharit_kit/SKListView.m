/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKHaptics.h"
#import "SKListView.h"
#import "SKGlass.h"
#import "SKMenus.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static const CGFloat k_list_footer = 24.0;
static const CGFloat k_list_autoscroll_zone = 28.0;
static const CGFloat k_list_drag_slop = 6.0;

/* -------------------------------------------------------------------- */
/** \name Model
 * \{ */

@implementation SKListToggle

+ (instancetype)toggleWithIdentifier:(NSString *)identifier
                                name:(NSString *)name
                              onIcon:(NSString *)on_icon
                             offIcon:(NSString *)off_icon
{
  SKListToggle *t = [[SKListToggle alloc] init];
  t.identifier = identifier;
  t.name = name;
  t.onIcon = on_icon;
  t.offIcon = off_icon;
  return t;
}

@end

@implementation SKListItem

- (instancetype)init
{
  if (!(self = [super init])) {
    return nil;
  }
  _identifier = @"";
  _name = @"";
  _renamable = YES;
  return self;
}

+ (instancetype)itemWithIdentifier:(NSString *)identifier
                              name:(NSString *)name
                              icon:(NSString *)icon
{
  SKListItem *item = [[SKListItem alloc] init];
  item.identifier = identifier;
  item.name = name;
  item.icon = icon;
  return item;
}

@end

/** One visible row: an item, its depth and parent. */
@interface SKListRow : NSObject
@property(nonatomic, strong) SKListItem *item;
@property(nonatomic) NSInteger depth;
@property(nonatomic, weak) SKListItem *parent;
@end

@implementation SKListRow
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Row cell
 * \{ */

/** Trailing toggles: the nearest button wins a touch within 22 pt (overlapping hit areas). */
@interface SKListTogglesView : UIView
@end

@implementation SKListTogglesView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *best = nil;
  CGFloat best_d = SKTheme.minimumHitSize * 0.5;
  for (UIView *b in self.subviews) {
    if (b.hidden || !b.userInteractionEnabled) {
      continue;
    }
    const CGFloat d = fabs(point.x - CGRectGetMidX(b.frame));
    if (d <= best_d && point.y > -12.0 && point.y < self.bounds.size.height + 12.0) {
      best_d = d;
      best = b;
    }
  }
  return best;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  return [self hitTest:point withEvent:event] != nil;
}

@end

/** The inline rename field: Escape cancels. */
@interface SKListRenameField : UITextField
@property(nonatomic, copy) void (^onEscape)(void);
@end

@implementation SKListRenameField

- (NSArray<UIKeyCommand *> *)keyCommands
{
  UIKeyCommand *esc = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                          modifierFlags:0
                                                 action:@selector(sk_escape:)];
  esc.wantsPriorityOverSystemBehavior = YES;
  return @[ esc ];
}

- (void)sk_escape:(id)sender
{
  if (_onEscape) {
    _onEscape();
  }
}

@end

/** The resize grip: adjustable for VoiceOver (swipe up or down changes the row count). */
@interface SKListGrip : UIView
@property(nonatomic, copy) void (^onAdjust)(NSInteger delta);
@end

@implementation SKListGrip
- (void)accessibilityIncrement
{
  if (_onAdjust) {
    _onAdjust(1);
  }
}
- (void)accessibilityDecrement
{
  if (_onAdjust) {
    _onAdjust(-1);
  }
}
@end

@interface SKListRowCell : UITableViewCell
@property(nonatomic, strong) SKListRow *row;
@property(nonatomic, copy) void (^onChevron)(SKListRowCell *cell);
@property(nonatomic, copy) void (^onToggle)(SKListRowCell *cell, NSInteger index);
@property(nonatomic, readonly) SKListRenameField *renameField;
- (void)sk_configure:(SKListRow *)row active:(BOOL)active tree:(BOOL)tree;
- (void)sk_beginRename;
- (void)sk_endRename;
@end

@implementation SKListRowCell {
  UIView *_fill;
  SKGlassView *_fill_glass;
  UIButton *_chevron;
  UIImageView *_icon;
  UILabel *_name;
  UILabel *_detail;
  SKListTogglesView *_toggles_view;
  NSMutableArray<UIButton *> *_toggle_buttons;
  SKListRenameField *_rename;
  BOOL _active;
  BOOL _tree;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuse
{
  if (!(self = [super initWithStyle:style reuseIdentifier:reuse])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.selectionStyle = UITableViewCellSelectionStyleNone;
  self.focusStyle = UITableViewCellFocusStyleCustom;
  _fill = [[UIView alloc] init];
  _fill.layer.cornerCurve = kCACornerCurveContinuous;
  [self.contentView addSubview:_fill];
  /* -=S=- (12-09) The selection is the lit menu row's glass (#SKMakeHighlightGlass). */
  _fill_glass = SKMakeHighlightGlass();
  _fill_glass.frame = _fill.bounds;
  _fill_glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _fill_glass.hidden = YES;
  [_fill addSubview:_fill_glass];
  _chevron = [UIButton buttonWithType:UIButtonTypeCustom];
  [_chevron addTarget:self
                action:@selector(sk_chevronTapped)
      forControlEvents:UIControlEventTouchUpInside];
  _chevron.isAccessibilityElement = NO; /* The row's custom action does it. */
  [self.contentView addSubview:_chevron];
  _icon = [[UIImageView alloc] init];
  _icon.contentMode = UIViewContentModeCenter;
  [self.contentView addSubview:_icon];
  _name = [[UILabel alloc] init];
  [self.contentView addSubview:_name];
  _detail = [[UILabel alloc] init];
  _detail.textAlignment = NSTextAlignmentRight;
  [self.contentView addSubview:_detail];
  _toggles_view = [[SKListTogglesView alloc] init];
  [self.contentView addSubview:_toggles_view];
  _toggle_buttons = [NSMutableArray array];
  self.isAccessibilityElement = YES;
  return self;
}

- (SKListRenameField *)renameField
{
  return _rename;
}

- (void)sk_chevronTapped
{
  if (_onChevron) {
    _onChevron(self);
  }
}

- (void)sk_toggleTapped:(UIButton *)button
{
  const NSUInteger i = [_toggle_buttons indexOfObject:button];
  if (i != NSNotFound && _onToggle) {
    _onToggle(self, (NSInteger)i);
  }
}

- (void)sk_configure:(SKListRow *)row active:(BOOL)active tree:(BOOL)tree
{
  _row = row;
  _active = active;
  _tree = tree;
  SKListItem *item = row.item;
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];

  /* (Active: the glass over the lit blue; a glass inside another glass loses its own tint.) */
  _fill.backgroundColor = active ? SKTheme.accentFill : UIColor.clearColor;
  _fill_glass.hidden = !active; /* (-=S=- 12-09: the lit menu row's glass.) */
  UIColor *ink = active ? SKTheme.accentContent : SKTheme.labelPrimary;
  _name.text = item.name;
  _name.font = [SKTheme bodyFontForTraits:traits];
  _name.textColor = ink;
  _detail.text = item.detail;
  _detail.hidden = item.detail.length == 0;
  _detail.font = [SKTheme numberFontForTraits:traits];
  _detail.textColor = active ? [UIColor colorWithWhite:1.0 alpha:0.8] : SKTheme.labelSecondary;
  _icon.image = [SKIcons icon:item.icon size:icon];
  _icon.hidden = _icon.image == nil;
  _icon.tintColor = ink;

  const BOOL has_children = item.children.count > 0;
  _chevron.hidden = !has_children;
  [_chevron setImage:[SKIcons symbol:@"chevron.right" size:icon * 0.8]
            forState:UIControlStateNormal];
  _chevron.tintColor = active ? SKTheme.accentContent : SKTheme.labelSecondary;
  _chevron.transform = item.expanded ? CGAffineTransformMakeRotation(M_PI_2) :
                                       CGAffineTransformIdentity;

  /* Toggles. */
  NSArray<SKListToggle *> *toggles = item.toggles ?: @[];
  while (_toggle_buttons.count < toggles.count) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b addTarget:self
                  action:@selector(sk_toggleTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    b.pointerInteractionEnabled = YES;
    b.isAccessibilityElement = NO; /* Custom actions on the row. */
    [_toggles_view addSubview:b];
    [_toggle_buttons addObject:b];
  }
  for (NSUInteger i = 0; i < _toggle_buttons.count; i++) {
    UIButton *b = _toggle_buttons[i];
    b.hidden = i >= toggles.count;
    if (b.hidden) {
      continue;
    }
    SKListToggle *t = toggles[i];
    [b setImage:[SKIcons icon:(t.on ? t.onIcon : t.offIcon) size:icon]
        forState:UIControlStateNormal];
    b.tintColor = active ? SKTheme.accentContent :
                           (t.on ? SKTheme.labelPrimary : SKTheme.labelSecondary);
    b.toolTip = t.name;
  }

  const CGFloat alpha = item.inactive ? 0.5 : 1.0;
  _name.alpha = _icon.alpha = _detail.alpha = alpha;

  /* VoiceOver. */
  self.accessibilityLabel = SKSpoken(item.name);
  NSMutableArray<NSString *> *value = [NSMutableArray array];
  if (active) {
    [value addObject:NSLocalizedString(@"Active", nil)];
  }
  if (has_children) {
    [value addObject:item.expanded ? NSLocalizedString(@"Expanded", nil) :
                                     NSLocalizedString(@"Collapsed", nil)];
  }
  if (item.detail.length) {
    [value addObject:item.detail];
  }
  for (SKListToggle *t in toggles) {
    [value addObject:[NSString stringWithFormat:@"%@ %@", t.name,
                                                t.on ? NSLocalizedString(@"on", nil) :
                                                       NSLocalizedString(@"off", nil)]];
  }
  if (item.inactive) {
    [value addObject:NSLocalizedString(@"Inactive", nil)];
  }
  self.accessibilityValue = [value componentsJoinedByString:@", "];
  self.accessibilityTraits = UIAccessibilityTraitButton |
                             (active ? UIAccessibilityTraitSelected : 0);
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  UITraitCollection *traits = self.traitCollection;
  const CGRect b = self.contentView.bounds;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  const CGFloat pad = [SKTheme paddingForDensity:[SKTheme densityForTraits:traits]] * 0.6;
  _fill.frame = CGRectInset(b, 3.0, 1.0);
  _fill.layer.cornerRadius = MIN(6.0, _fill.frame.size.height * 0.3);

  CGFloat x = pad + _row.depth * (icon + 6.0);
  if (_tree) {
    _chevron.frame = CGRectMake(x - 4.0, 0, icon + 8.0, b.size.height);
    x += icon + 6.0;
  }
  if (!_icon.hidden) {
    _icon.frame = CGRectMake(x, 0, icon, b.size.height);
    x += icon + pad;
  }
  /* Toggles at the right edge. */
  NSInteger shown = 0;
  for (UIButton *tb in _toggle_buttons) {
    shown += tb.hidden ? 0 : 1;
  }
  const CGFloat tw = icon + 12.0;
  const CGFloat toggles_w = shown * tw;
  _toggles_view.frame = CGRectMake(b.size.width - pad - toggles_w, 0, toggles_w, b.size.height);
  NSInteger k = 0;
  for (UIButton *tb in _toggle_buttons) {
    if (!tb.hidden) {
      tb.frame = CGRectMake(k++ * tw, 0, tw, b.size.height);
    }
  }
  CGFloat right = CGRectGetMinX(_toggles_view.frame) - (shown ? 4.0 : 0.0);
  if (!_detail.hidden) {
    const CGFloat dw = MIN([_detail sizeThatFits:b.size].width, (right - x) * 0.4);
    _detail.frame = CGRectMake(right - dw, 0, dw, b.size.height);
    right -= dw + pad;
  }
  _name.frame = CGRectMake(x, 0, MAX(0.0, right - x), b.size.height);
  _rename.frame = CGRectInset(_name.frame, -4.0, 3.0);
}

- (void)sk_beginRename
{
  if (_rename == nil) {
    _rename = [[SKListRenameField alloc] init];
    _rename.backgroundColor = SKTheme.fieldFillActive;
    _rename.layer.cornerRadius = 5.0;
    _rename.layer.cornerCurve = kCACornerCurveContinuous;
    _rename.autocorrectionType = UITextAutocorrectionTypeNo;
    _rename.spellCheckingType = UITextSpellCheckingTypeNo;
    _rename.returnKeyType = UIReturnKeyDone;
    _rename.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 4, 4)];
    _rename.leftViewMode = UITextFieldViewModeAlways;
    [self.contentView addSubview:_rename];
  }
  _rename.font = _name.font;
  _rename.textColor = SKTheme.labelPrimary;
  _rename.text = _row.item.name;
  _rename.hidden = NO;
  _name.hidden = YES;
  [self setNeedsLayout];
  [self layoutIfNeeded];
  [_rename becomeFirstResponder];
  [_rename selectAll:nil];
}

- (void)sk_endRename
{
  _rename.hidden = YES;
  _name.hidden = NO;
}

- (void)prepareForReuse
{
  [super prepareForReuse];
  if (_rename && !_rename.hidden) {
    [_rename resignFirstResponder];
    [self sk_endRename];
  }
  self.contentView.alpha = 1.0;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The list
 * \{ */

/** (editors, 12-07: F5 "small"; HIG "Layout": 44 x 44 pt touch targets) The footer's Filter
 * Options button: the footer is 24 pt tall, and the button takes touches in the 44 pt square
 * centred on it; the footer and the list let them through (#pointInside:withEvent:). */
@interface SKListFooterButton : UIButton
@end

@implementation SKListFooterButton

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled) {
    return NO;
  }
  const CGSize size = self.bounds.size;
  const CGFloat min = SKTheme.minimumHitSize;
  return CGRectContainsPoint(CGRectInset(self.bounds,
                                         -MAX(0.0, (min - size.width) * 0.5),
                                         -MAX(0.0, (min - size.height) * 0.5)),
                             point);
}

@end

@interface SKListFooterView : UIView
@property(nonatomic, weak) UIView *wide;
@end

@implementation SKListFooterView

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *wide = _wide;
  if (wide && [wide pointInside:[self convertPoint:point toView:wide] withEvent:event]) {
    return YES;
  }
  return [super pointInside:point withEvent:event];
}

@end

@interface SKListView () <UITableViewDataSource,
                          UITableViewDelegate,
                          UITextFieldDelegate,
                          UIGestureRecognizerDelegate>
@end

@implementation SKListView {
  UITableView *_table;
  NSArray<SKListRow *> *_rows;
  BOOL _tree;

  UIView *_filter_row;
  UISearchTextField *_filter_field;
  UIButton *_invert_button;
  UIButton *_alpha_button;
  UIButton *_reverse_button;
  UIView *_footer;
  UIButton *_filter_disclosure;
  SKListGrip *_grip;
  NSInteger _grip_start_rows;

  /* Rename. */
  SKListItem *_renaming;
  BOOL _rename_cancelled;

  /* Hold-then-drag. */
  UILongPressGestureRecognizer *_hold;
  SKListItem *_drag_item;
  UIView *_drag_snapshot;
  CGPoint _drag_start;
  CGFloat _drag_offset_y;
  BOOL _drag_moving;
  BOOL _drag_collapsed;
  NSInteger _drag_start_index;
  CADisplayLink *_autoscroll;
  CGPoint _drag_point;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _items = @[];
  _rows = @[];
  _visibleRows = 5;
  _minimumRows = 1;
  _maximumRows = 20;
  _allowsReorder = YES;
  _allowsRename = YES;
  _filterText = @"";
  self.backgroundColor = SKTheme.fieldFill;
  self.layer.cornerRadius = SKTheme.fieldCornerRadius;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  self.clipsToBounds = YES;
  self.accessibilityContainerType = UIAccessibilityContainerTypeList;

  _table = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
  _table.backgroundColor = UIColor.clearColor;
  _table.separatorStyle = UITableViewCellSeparatorStyleNone;
  _table.dataSource = self;
  _table.delegate = self;
  _table.estimatedRowHeight = 0.0;
  _table.sectionHeaderTopPadding = 0.0;
  _table.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
  _table.cellLayoutMarginsFollowReadableWidth = NO;
  _table.insetsContentViewsToSafeArea = NO;
  _table.allowsFocus = YES;
  _table.selectionFollowsFocus = YES;
  [_table registerClass:SKListRowCell.class forCellReuseIdentifier:@"row"];
  [self addSubview:_table];

  UITapGestureRecognizer *double_tap = [[UITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_doubleTap:)];
  double_tap.numberOfTapsRequired = 2;
  double_tap.delaysTouchesEnded = NO; /* The first tap activates right away, as Blender. */
  [_table addGestureRecognizer:double_tap];

  UITapGestureRecognizer *secondary = [[UITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_secondaryClick:)];
  secondary.buttonMaskRequired = UIEventButtonMaskSecondary;
  [_table addGestureRecognizer:secondary];

  _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                        action:@selector(sk_hold:)];
  _hold.minimumPressDuration = 0.4;
  _hold.delegate = self;
  [_table addGestureRecognizer:_hold];

  [self sk_buildFilterRow];
  [self sk_buildFooter];
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  return self;
}

- (void)dealloc
{
  [_autoscroll invalidate];
}

/* Filter options and footer (Blender's list bottom). */

static UIButton *small_toggle_button(NSString *icon, NSString *name, id target, SEL action)
{
  UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
  b.accessibilityLabel = SKSpoken(name);
  b.toolTip = name;
  b.pointerInteractionEnabled = YES;
  b.layer.cornerRadius = 6.0;
  b.layer.cornerCurve = kCACornerCurveContinuous;
  [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
  b.accessibilityIdentifier = icon;
  return b;
}

- (void)sk_buildFilterRow
{
  _filter_row = [[UIView alloc] init];
  _filter_row.hidden = YES;
  [self addSubview:_filter_row];
  _filter_field = [[UISearchTextField alloc] init];
  _filter_field.placeholder = NSLocalizedString(@"Filter by Name", nil);
  _filter_field.autocorrectionType = UITextAutocorrectionTypeNo;
  _filter_field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  [_filter_field addTarget:self
                    action:@selector(sk_filterChanged)
          forControlEvents:UIControlEventEditingChanged];
  [_filter_row addSubview:_filter_field];
  _invert_button = small_toggle_button(@"ARROW_LEFTRIGHT",
                                       NSLocalizedString(@"Invert Filter", nil),
                                       self,
                                       @selector(sk_toggleInvert));
  _alpha_button = small_toggle_button(@"SORTALPHA",
                                      NSLocalizedString(@"Sort by Name", nil),
                                      self,
                                      @selector(sk_toggleAlpha));
  _reverse_button = small_toggle_button(@"SORT_DESC",
                                        NSLocalizedString(@"Reverse Order", nil),
                                        self,
                                        @selector(sk_toggleReverse));
  [_filter_row addSubview:_invert_button];
  [_filter_row addSubview:_alpha_button];
  [_filter_row addSubview:_reverse_button];
}

- (void)sk_buildFooter
{
  SKListFooterView *footer = [[SKListFooterView alloc] init];
  _footer = footer;
  [self addSubview:_footer];
  _filter_disclosure = [SKListFooterButton buttonWithType:UIButtonTypeCustom];
  footer.wide = _filter_disclosure;
  _filter_disclosure.accessibilityLabel = NSLocalizedString(@"Filter Options", nil);
  _filter_disclosure.toolTip = NSLocalizedString(@"Filter Options", nil);
  _filter_disclosure.tintColor = SKTheme.labelSecondary;
  _filter_disclosure.pointerInteractionEnabled = YES;
  [_filter_disclosure addTarget:self
                         action:@selector(sk_toggleFilterOptions)
               forControlEvents:UIControlEventTouchUpInside];
  [_footer addSubview:_filter_disclosure];

  _grip = [[SKListGrip alloc] init];
  _grip.backgroundColor = SKTheme.labelTertiary;
  _grip.isAccessibilityElement = YES;
  _grip.accessibilityLabel = NSLocalizedString(@"Rows", nil);
  _grip.accessibilityHint = NSLocalizedString(@"Drag to show more or fewer rows", nil);
  _grip.accessibilityTraits = UIAccessibilityTraitAdjustable;
  __weak SKListView *weak_self = self;
  _grip.onAdjust = ^(NSInteger delta) {
    SKListView *list = weak_self;
    if (list) {
      list.visibleRows = list.visibleRows + delta;
      [list.superview layoutIfNeeded];
      if (list.onRowsChanged) {
        list.onRowsChanged(list.visibleRows);
      }
    }
  };
  [_footer addSubview:_grip];

  UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(sk_grip:)];
  pan.maximumNumberOfTouches = 1;
  [_footer addGestureRecognizer:pan];
  [_footer addInteraction:[[UIPointerInteraction alloc] initWithDelegate:nil]];
}

- (void)sk_updateFilterButtons
{
  const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
  NSArray *defs = @[
    @[ _invert_button, @(_filterInvert), @"ARROW_LEFTRIGHT" ],
    @[ _alpha_button, @(_sortAlphabetical), @"SORTALPHA" ],
    @[ _reverse_button, @(_sortReverse), _sortReverse ? @"SORT_DESC" : @"SORT_ASC" ],
  ];
  for (NSArray *d in defs) {
    UIButton *b = d[0];
    const BOOL on = [d[1] boolValue];
    [b setImage:[SKIcons icon:d[2] size:icon] forState:UIControlStateNormal];
    b.backgroundColor = on ? SKTheme.accentFill : SKTheme.fieldFill;
    b.tintColor = on ? SKTheme.accentContent : SKTheme.labelPrimary;
    b.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
  }
  [_filter_disclosure setImage:[SKIcons symbol:_showsFilterOptions ? @"chevron.down" :
                                                                     @"chevron.right"
                                          size:icon * 0.8]
                      forState:UIControlStateNormal];
  _filter_disclosure.accessibilityValue = _showsFilterOptions ? NSLocalizedString(@"Shown", nil) :
                                                                NSLocalizedString(@"Hidden", nil);
}

- (void)sk_toggleFilterOptions
{
  self.showsFilterOptions = !_showsFilterOptions;
}

- (void)setShowsFilterOptions:(BOOL)shows
{
  _showsFilterOptions = shows;
  _filter_row.hidden = !shows;
  [self sk_updateFilterButtons];
  [self invalidateIntrinsicContentSize];
  [SKTheme animate:^{
    [self.superview layoutIfNeeded];
    [self layoutIfNeeded];
  }
        completion:nil];
}

- (void)sk_playSelectionAt:(UIView *)view
{
  [SKHaptics play:SKHapticEventSelection
           inView:view
               at:CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds))];
}

- (void)sk_toggleInvert
{
  _filterInvert = !_filterInvert;
  [self sk_playSelectionAt:_invert_button];
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)sk_toggleAlpha
{
  _sortAlphabetical = !_sortAlphabetical;
  [self sk_playSelectionAt:_alpha_button];
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)sk_toggleReverse
{
  _sortReverse = !_sortReverse;
  [self sk_playSelectionAt:_reverse_button];
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)setFilterInvert:(BOOL)v
{
  _filterInvert = v;
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)setSortAlphabetical:(BOOL)v
{
  _sortAlphabetical = v;
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)setSortReverse:(BOOL)v
{
  _sortReverse = v;
  [self sk_updateFilterButtons];
  [self reloadData];
}

- (void)setFilterText:(NSString *)text
{
  _filterText = [text copy] ?: @"";
  if (![_filter_field.text isEqualToString:_filterText]) {
    _filter_field.text = _filterText;
  }
  [self reloadData];
}

- (void)sk_filterChanged
{
  _filterText = [_filter_field.text copy] ?: @"";
  [self reloadData];
}

/* Grip: drag to change the row count. */

- (void)sk_grip:(UIPanGestureRecognizer *)pan
{
  const CGFloat row_h = [SKTheme rowHeightForTraits:self.traitCollection];
  switch (pan.state) {
    case UIGestureRecognizerStateBegan:
      _grip_start_rows = _visibleRows;
      break;
    case UIGestureRecognizerStateChanged: {
      const CGFloat dy = [pan translationInView:self].y;
      NSInteger rows = _grip_start_rows + (NSInteger)lround(dy / row_h);
      rows = MAX(_minimumRows, MIN(_maximumRows, rows));
      if (rows != _visibleRows) {
        const BOOL at_limit = rows == _minimumRows || rows == _maximumRows;
        _visibleRows = rows;
        [self invalidateIntrinsicContentSize];
        [self.superview layoutIfNeeded];
        /* Each whole row is a snap. */
        [SKHaptics play:at_limit ? SKHapticEventLimit : SKHapticEventAlignment
                 inView:_footer
                     at:[pan locationInView:_footer]];
      }
      break;
    }
    case UIGestureRecognizerStateEnded:
      if (_visibleRows != _grip_start_rows && _onRowsChanged) {
        _onRowsChanged(_visibleRows);
      }
      break;
    default:
      _visibleRows = _grip_start_rows;
      [self invalidateIntrinsicContentSize];
      break;
  }
}

- (void)setVisibleRows:(NSInteger)rows
{
  _visibleRows = MAX(_minimumRows, MIN(_maximumRows, rows));
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

/* Layout. */

- (CGFloat)sk_filterRowHeight
{
  return _showsFilterOptions ? [SKTheme controlHeightForTraits:self.traitCollection] + 8.0 : 0.0;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat row_h = [SKTheme rowHeightForTraits:self.traitCollection];
  return CGSizeMake(UIViewNoIntrinsicMetric,
                    _visibleRows * row_h + 4.0 + [self sk_filterRowHeight] + k_list_footer);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat fh = [self sk_filterRowHeight];
  const CGFloat table_h = MAX(0.0, b.size.height - fh - k_list_footer);
  _table.frame = CGRectMake(0, 0, b.size.width, table_h);
  _table.contentInset = UIEdgeInsetsMake(2.0, 0, 2.0, 0);

  _filter_row.frame = CGRectMake(0, table_h, b.size.width, fh);
  if (fh > 0) {
    const CGFloat ch = [SKTheme controlHeightForTraits:self.traitCollection];
    const CGFloat bw = ch;
    CGFloat x = b.size.width - 6.0;
    for (UIButton *btn in @[ _reverse_button, _alpha_button, _invert_button ]) {
      x -= bw;
      btn.frame = CGRectMake(x, 4.0, bw, ch);
      x -= 4.0;
    }
    _filter_field.frame = CGRectMake(6.0, 4.0, MAX(0.0, x - 8.0), ch);
    _filter_field.font = [SKTheme bodyFontForTraits:self.traitCollection];
  }
  _footer.frame = CGRectMake(0, b.size.height - k_list_footer, b.size.width, k_list_footer);
  _filter_disclosure.frame = CGRectMake(0, 0, SKTheme.minimumHitSize, k_list_footer);
  _grip.frame = CGRectMake(round(b.size.width * 0.5 - 18.0), k_list_footer * 0.5 - 2.0, 36.0,
                           4.0);
  _grip.layer.cornerRadius = 2.0;
  _grip.accessibilityValue = [NSString stringWithFormat:@"%ld", (long)_visibleRows];
}

/** (F5 "small") The Filter Options button's touch area reaches below the list's bottom: those
 * touches are the list's too. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if ([super pointInside:point withEvent:event]) {
    return YES;
  }
  UIButton *b = _filter_disclosure;
  return !self.hidden && b != nil && !b.hidden && !_footer.hidden &&
         [b pointInside:[self convertPoint:point toView:b] withEvent:event];
}

- (void)sk_traitsChanged
{
  [self sk_updateFilterButtons];
  [self invalidateIntrinsicContentSize];
  [_table reloadData];
  [self setNeedsLayout];
}

/* Rows: filter, sort, flatten. */

- (BOOL)sk_filtering
{
  return _filterText.length > 0;
}

- (BOOL)sk_itemMatches:(SKListItem *)item
{
  if (_filterText.length == 0) {
    return YES;
  }
  const BOOL m = [item.name rangeOfString:_filterText
                                  options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch]
                     .location != NSNotFound;
  return _filterInvert ? !m : m;
}

- (BOOL)sk_subtreeMatches:(SKListItem *)item
{
  for (SKListItem *child in item.children) {
    if ([self sk_itemMatches:child] || [self sk_subtreeMatches:child]) {
      return YES;
    }
  }
  return NO;
}

- (NSArray<SKListItem *> *)sk_ordered:(NSArray<SKListItem *> *)siblings
{
  NSArray<SKListItem *> *list = siblings;
  if (_sortAlphabetical) {
    list = [list sortedArrayUsingComparator:^NSComparisonResult(SKListItem *a, SKListItem *b) {
      return [a.name localizedStandardCompare:b.name];
    }];
  }
  if (_sortReverse) {
    list = list.reverseObjectEnumerator.allObjects;
  }
  return list;
}

- (void)sk_flatten:(NSArray<SKListItem *> *)siblings
             depth:(NSInteger)depth
            parent:(SKListItem *)parent
              into:(NSMutableArray<SKListRow *> *)rows
{
  const BOOL filtering = [self sk_filtering];
  for (SKListItem *item in [self sk_ordered:siblings]) {
    const BOOL self_match = [self sk_itemMatches:item];
    const BOOL sub_match = filtering && [self sk_subtreeMatches:item];
    if (filtering && !self_match && !sub_match) {
      continue;
    }
    SKListRow *row = [[SKListRow alloc] init];
    row.item = item;
    row.depth = depth;
    row.parent = parent;
    [rows addObject:row];
    if (item.children.count && (item.expanded || sub_match)) {
      [self sk_flatten:item.children depth:depth + 1 parent:item into:rows];
    }
  }
}

- (NSArray<SKListRow *> *)sk_buildRows
{
  NSMutableArray<SKListRow *> *rows = [NSMutableArray array];
  [self sk_flatten:_items depth:0 parent:nil into:rows];
  return rows;
}

static BOOL any_children(NSArray<SKListItem *> *items)
{
  for (SKListItem *item in items) {
    if (item.children.count) {
      return YES;
    }
  }
  return NO;
}

- (void)setItems:(NSArray<SKListItem *> *)items
{
  _items = [items copy];
  [self reloadData];
}

- (void)setActiveIdentifier:(NSString *)identifier
{
  _activeIdentifier = [identifier copy];
  [_table reloadData];
}

- (void)reloadData
{
  _tree = any_children(_items);
  _rows = [self sk_buildRows];
  [_table reloadData];
}

/** Rebuilds the rows and animates the difference (expand, collapse, reorder). */
- (void)sk_reloadAnimated
{
  NSArray<SKListRow *> *old = _rows;
  NSArray<SKListRow *> *rows = [self sk_buildRows];
  NSMutableDictionary<NSString *, NSNumber *> *old_index = [NSMutableDictionary dictionary];
  for (NSUInteger i = 0; i < old.count; i++) {
    old_index[old[i].item.identifier] = @(i);
  }
  NSMutableDictionary<NSString *, NSNumber *> *new_index = [NSMutableDictionary dictionary];
  for (NSUInteger i = 0; i < rows.count; i++) {
    new_index[rows[i].item.identifier] = @(i);
  }
  if (old_index.count != old.count || new_index.count != rows.count || self.window == nil) {
    _rows = rows; /* Duplicate identifiers: no animation. */
    [_table reloadData];
    return;
  }
  NSMutableArray<NSIndexPath *> *deletes = [NSMutableArray array];
  NSMutableArray<NSIndexPath *> *inserts = [NSMutableArray array];
  NSMutableArray<NSArray<NSIndexPath *> *> *moves = [NSMutableArray array];
  for (NSUInteger i = 0; i < old.count; i++) {
    NSNumber *ni = new_index[old[i].item.identifier];
    if (ni == nil) {
      [deletes addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
    }
    else if (ni.unsignedIntegerValue != i) {
      [moves addObject:@[
        [NSIndexPath indexPathForRow:(NSInteger)i inSection:0],
        [NSIndexPath indexPathForRow:ni.integerValue inSection:0],
      ]];
    }
  }
  for (NSUInteger i = 0; i < rows.count; i++) {
    if (old_index[rows[i].item.identifier] == nil) {
      [inserts addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
    }
  }
  _rows = rows;
  const UITableViewRowAnimation anim = SKTheme.reduceMotion ? UITableViewRowAnimationFade :
                                                              UITableViewRowAnimationTop;
  [_table performBatchUpdates:^{
    [self->_table deleteRowsAtIndexPaths:deletes withRowAnimation:anim];
    [self->_table insertRowsAtIndexPaths:inserts withRowAnimation:anim];
    for (NSArray<NSIndexPath *> *m in moves) {
      [self->_table moveRowAtIndexPath:m[0] toIndexPath:m[1]];
    }
  }
                   completion:nil];
  /* Moved and kept cells show their new state (chevrons, depth). */
  for (UITableViewCell *c in _table.visibleCells) {
    NSIndexPath *ip = [_table indexPathForCell:c];
    if (ip && ip.row < (NSInteger)_rows.count) {
      [self sk_configureCell:(SKListRowCell *)c row:_rows[ip.row]];
    }
  }
}

/* Table. */

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return (NSInteger)_rows.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)ip
{
  return [SKTheme rowHeightForTraits:self.traitCollection];
}

- (void)sk_configureCell:(SKListRowCell *)cell row:(SKListRow *)row
{
  const BOOL active = _activeIdentifier && [row.item.identifier isEqualToString:_activeIdentifier];
  [cell sk_configure:row active:active tree:_tree];
  cell.contentView.alpha = (row.item == _drag_item && _drag_snapshot) ? 0.0 : 1.0;
  __weak SKListView *weak_self = self;
  cell.onChevron = ^(SKListRowCell *c) {
    [weak_self sk_toggleExpanded:c.row.item];
  };
  cell.onToggle = ^(SKListRowCell *c, NSInteger index) {
    [weak_self sk_toggle:index ofItem:c.row.item cell:c];
  };
  cell.accessibilityCustomActions = [self sk_customActionsFor:row];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip
{
  SKListRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row" forIndexPath:ip];
  [self sk_configureCell:cell row:_rows[ip.row]];
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip
{
  [tableView deselectRowAtIndexPath:ip animated:NO];
  if (ip.row >= (NSInteger)_rows.count) {
    return;
  }
  [self sk_activate:_rows[ip.row].item];
}

- (void)sk_activate:(SKListItem *)item
{
  if (_renaming && _renaming != item) {
    [self endEditing:YES];
  }
  if ([item.identifier isEqualToString:_activeIdentifier]) {
    return;
  }
  NSString *old = _activeIdentifier;
  _activeIdentifier = [item.identifier copy];
  /* Only the two rows that changed. */
  NSMutableArray<NSIndexPath *> *paths = [NSMutableArray array];
  for (NSUInteger i = 0; i < _rows.count; i++) {
    NSString *ident = _rows[i].item.identifier;
    if ([ident isEqualToString:old] || [ident isEqualToString:_activeIdentifier]) {
      SKListRowCell *c = [_table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)i
                                                                          inSection:0]];
      if (c) {
        [self sk_configureCell:c row:_rows[i]];
        [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
      }
    }
  }
  /* Activating a row is a selection change (haptic map: list rows). */
  for (NSIndexPath *ip in paths) {
    if ([_rows[ip.row].item.identifier isEqualToString:_activeIdentifier]) {
      UITableViewCell *c = [_table cellForRowAtIndexPath:ip];
      [SKHaptics play:SKHapticEventSelection
               inView:c
                   at:CGPointMake(CGRectGetMidX(c.bounds), CGRectGetMidY(c.bounds))];
    }
  }
  if (_onActivate) {
    _onActivate(item);
  }
}

/* Expand and toggles. */

- (void)sk_toggleExpanded:(SKListItem *)item
{
  item.expanded = !item.expanded;
  [self sk_reloadAnimated];
  if (_onExpand) {
    _onExpand(item, item.expanded);
  }
}

- (void)sk_toggle:(NSInteger)index ofItem:(SKListItem *)item cell:(SKListRowCell *)cell
{
  if (index < 0 || index >= (NSInteger)item.toggles.count) {
    return;
  }
  SKListToggle *t = item.toggles[index];
  t.on = !t.on;
  if (cell) {
    [self sk_configureCell:cell row:cell.row];
    [SKHaptics play:SKHapticEventSelection
             inView:cell
                 at:CGPointMake(cell.bounds.size.width - 20.0, CGRectGetMidY(cell.bounds))];
  }
  if (_onToggle) {
    _onToggle(item, t);
  }
}

/* Rename. */

- (SKListRowCell *)sk_cellForItem:(SKListItem *)item
{
  for (NSUInteger i = 0; i < _rows.count; i++) {
    if (_rows[i].item == item) {
      return [_table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
    }
  }
  return nil;
}

- (void)beginRenamingItem:(SKListItem *)item
{
  if (!_allowsRename || !item.renamable) {
    return;
  }
  for (NSUInteger i = 0; i < _rows.count; i++) {
    if (_rows[i].item == item) {
      [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]
                    atScrollPosition:UITableViewScrollPositionNone
                            animated:NO];
    }
  }
  SKListRowCell *cell = [self sk_cellForItem:item];
  if (cell == nil) {
    return;
  }
  _renaming = item;
  _rename_cancelled = NO;
  [cell sk_beginRename];
  cell.renameField.delegate = self;
  __weak SKListView *weak_self = self;
  __weak SKListRowCell *weak_cell = cell;
  cell.renameField.onEscape = ^{
    SKListView *list = weak_self;
    if (list) {
      list->_rename_cancelled = YES;
      [weak_cell.renameField resignFirstResponder];
    }
  };
}

- (void)sk_doubleTap:(UITapGestureRecognizer *)gr
{
  NSIndexPath *ip = [_table indexPathForRowAtPoint:[gr locationInView:_table]];
  if (ip && ip.row < (NSInteger)_rows.count) {
    [self beginRenamingItem:_rows[ip.row].item];
  }
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [field resignFirstResponder];
  return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)field
{
  SKListItem *item = _renaming;
  _renaming = nil;
  SKListRowCell *cell = item ? [self sk_cellForItem:item] : nil;
  [cell sk_endRename];
  if (item == nil || _rename_cancelled) {
    return;
  }
  /* Tapping elsewhere commits, the iOS way. */
  NSString *name = [field.text stringByTrimmingCharactersInSet:
                                   NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (name.length == 0 || [name isEqualToString:item.name]) {
    return;
  }
  const BOOL ok = _onRename ? _onRename(item, name) : YES;
  if (ok) {
    item.name = name;
  }
  else {
    [SKHaptics play:SKHapticEventError
             inView:field
                 at:CGPointMake(CGRectGetMidX(field.bounds), CGRectGetMidY(field.bounds))];
  }
  if (cell) {
    [self sk_configureCell:cell row:cell.row];
  }
}

/* Row menu (hold then lift, secondary click). */

- (void)sk_showMenuForRow:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_rows.count || _rowMenuItems == nil) {
    return;
  }
  SKListItem *item = _rows[index].item;
  NSArray<SKEnumItem *> *menu = _rowMenuItems(item);
  if (menu.count == 0) {
    return;
  }
  const CGRect rect = [_table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:index
                                                                       inSection:0]];
  __weak SKListView *weak_self = self;
  [SKMenuPopover presentItems:menu
                        title:item.name
                     fromRect:rect
                       inView:_table
                      handler:^(SKEnumItem *pick) {
                        SKListView *list = weak_self;
                        if (list.onRowMenuPick) {
                          list.onRowMenuPick(item, pick);
                        }
                      }];
}

- (void)sk_secondaryClick:(UITapGestureRecognizer *)gr
{
  NSIndexPath *ip = [_table indexPathForRowAtPoint:[gr locationInView:_table]];
  if (ip) {
    [self sk_activate:_rows[ip.row].item];
    [self sk_showMenuForRow:ip.row];
  }
}

/* Hold then drag: reorder among siblings. */

- (BOOL)sk_canReorder
{
  return _allowsReorder && ![self sk_filtering] && !_sortAlphabetical && !_sortReverse;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr
{
  if (gr == _hold) {
    return [_table indexPathForRowAtPoint:[gr locationInView:_table]] != nil && _renaming == nil;
  }
  return YES;
}

- (NSMutableArray<SKListItem *> *)sk_siblingsOf:(SKListItem *)item parent:(SKListItem *)parent
{
  return [(parent ? parent.children : _items) mutableCopy] ?: [NSMutableArray array];
}

- (void)sk_setSiblings:(NSArray<SKListItem *> *)siblings parent:(SKListItem *)parent
{
  if (parent) {
    parent.children = siblings;
  }
  else {
    _items = [siblings copy];
  }
}

- (SKListItem *)sk_parentOf:(SKListItem *)item
{
  for (SKListRow *row in _rows) {
    if (row.item == item) {
      return row.parent;
    }
  }
  return nil;
}

- (void)sk_hold:(UILongPressGestureRecognizer *)gr
{
  const CGPoint p = [gr locationInView:_table];
  switch (gr.state) {
    case UIGestureRecognizerStateBegan: {
      NSIndexPath *ip = [_table indexPathForRowAtPoint:p];
      if (ip == nil) {
        return;
      }
      _drag_item = _rows[ip.row].item;
      _drag_start = p;
      _drag_moving = NO;
      _drag_collapsed = NO;
      _drag_start_index = [[self sk_siblingsOf:_drag_item parent:[self sk_parentOf:_drag_item]]
          indexOfObject:_drag_item];
      if (![self sk_canReorder]) {
        return;
      }
      /* Lift the row (it follows the finger once it moves). */
      UITableViewCell *cell = [_table cellForRowAtIndexPath:ip];
      UIView *snap = [cell snapshotViewAfterScreenUpdates:NO];
      snap.frame = [self convertRect:cell.bounds fromView:cell];
      snap.backgroundColor = SKTheme.section;
      snap.layer.cornerRadius = 6.0;
      snap.layer.shadowColor = UIColor.blackColor.CGColor;
      snap.layer.shadowOpacity = 0.4f;
      snap.layer.shadowRadius = 8.0;
      snap.layer.shadowOffset = CGSizeMake(0, 4);
      [self addSubview:snap];
      _drag_snapshot = snap;
      _drag_offset_y = [self convertPoint:p fromView:_table].y - snap.center.y;
      cell.contentView.alpha = 0.0;
      [SKTheme animate:^{
        snap.transform = SKTheme.reduceMotion ? CGAffineTransformIdentity :
                                                CGAffineTransformMakeScale(1.03, 1.03);
      }
            completion:nil];
      break;
    }
    case UIGestureRecognizerStateChanged:
      if (_drag_snapshot == nil) {
        return;
      }
      if (!_drag_moving && hypot(p.x - _drag_start.x, p.y - _drag_start.y) > k_list_drag_slop) {
        _drag_moving = YES;
        [SKHaptics play:SKHapticEventPickUp inView:_table at:p];
        /* An open subtree travels folded. */
        if (_drag_item.expanded && _drag_item.children.count) {
          _drag_item.expanded = NO;
          _drag_collapsed = YES;
          [self sk_reloadAnimated];
        }
      }
      if (_drag_moving) {
        [self sk_dragTo:[gr locationInView:self]];
      }
      break;
    case UIGestureRecognizerStateEnded:
      if (_drag_moving) {
        [self sk_dropDrag];
      }
      else {
        NSIndexPath *ip = [_table indexPathForRowAtPoint:_drag_start];
        [self sk_cancelLift];
        if (ip) {
          [self sk_activate:_rows[ip.row].item];
          [self sk_showMenuForRow:ip.row];
        }
      }
      break;
    default:
      [self sk_cancelLift];
      break;
  }
}

- (void)sk_dragTo:(CGPoint)point_in_self
{
  _drag_point = point_in_self;
  const CGFloat min_y = CGRectGetMinY(_table.frame);
  const CGFloat max_y = CGRectGetMaxY(_table.frame);
  CGPoint c = _drag_snapshot.center;
  c.y = MAX(min_y, MIN(max_y, point_in_self.y - _drag_offset_y));
  _drag_snapshot.center = c;

  /* The sibling under the snapshot's center takes the dragged item's place. */
  NSIndexPath *ip = [_table indexPathForRowAtPoint:[_table convertPoint:c fromView:self]];
  SKListItem *parent = [self sk_parentOf:_drag_item];
  if (ip && ip.row < (NSInteger)_rows.count) {
    SKListRow *target = _rows[ip.row];
    /* Walk up to the ancestor that is a sibling. */
    while (target && target.parent != parent) {
      SKListItem *up = target.parent;
      SKListRow *found = nil;
      for (SKListRow *r in _rows) {
        if (r.item == up) {
          found = r;
          break;
        }
      }
      target = found;
    }
    if (target && target.item != _drag_item) {
      NSMutableArray<SKListItem *> *siblings = [self sk_siblingsOf:_drag_item parent:parent];
      const NSUInteger to = [siblings indexOfObject:target.item];
      [siblings removeObject:_drag_item];
      [siblings insertObject:_drag_item atIndex:MIN(to, siblings.count)];
      [self sk_setSiblings:siblings parent:parent];
      [self sk_reloadAnimated];
    }
  }

  const BOOL near = c.y < min_y + k_list_autoscroll_zone || c.y > max_y - k_list_autoscroll_zone;
  if (near && _autoscroll == nil) {
    _autoscroll = [CADisplayLink displayLinkWithTarget:self selector:@selector(sk_autoscroll:)];
    [_autoscroll addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  }
  else if (!near) {
    [_autoscroll invalidate];
    _autoscroll = nil;
  }
}

- (void)sk_autoscroll:(CADisplayLink *)link
{
  const CGFloat y = _drag_snapshot.center.y;
  const CGFloat min_y = CGRectGetMinY(_table.frame), max_y = CGRectGetMaxY(_table.frame);
  CGFloat dy = 0.0;
  if (y < min_y + k_list_autoscroll_zone) {
    dy = -4.0;
  }
  else if (y > max_y - k_list_autoscroll_zone) {
    dy = 4.0;
  }
  const CGFloat lo = -_table.contentInset.top;
  const CGFloat hi = MAX(lo, _table.contentSize.height + _table.contentInset.bottom -
                                 _table.bounds.size.height);
  CGPoint off = _table.contentOffset;
  const CGFloat ny = MAX(lo, MIN(hi, off.y + dy));
  if (ny != off.y) {
    off.y = ny;
    _table.contentOffset = off;
    [self sk_dragTo:_drag_point];
  }
}

- (void)sk_cancelLift
{
  [_autoscroll invalidate];
  _autoscroll = nil;
  UIView *snap = _drag_snapshot;
  _drag_snapshot = nil;
  SKListItem *item = _drag_item;
  _drag_item = nil;
  [snap removeFromSuperview];
  if (_drag_collapsed) {
    item.expanded = YES;
    _drag_collapsed = NO;
    [self sk_reloadAnimated];
  }
  for (UITableViewCell *c in _table.visibleCells) {
    c.contentView.alpha = 1.0;
  }
}

- (void)sk_dropDrag
{
  [_autoscroll invalidate];
  _autoscroll = nil;
  SKListItem *item = _drag_item;
  SKListItem *parent = [self sk_parentOf:item];
  UIView *snap = _drag_snapshot;
  SKListRowCell *cell = [self sk_cellForItem:item];
  const CGRect target = cell ? [self convertRect:cell.bounds fromView:cell] : snap.frame;
  [SKHaptics play:SKHapticEventDrop inView:self at:snap.center];
  [SKTheme animate:^{
    snap.transform = CGAffineTransformIdentity;
    snap.frame = target;
  }
        completion:^(BOOL finished) {
          [snap removeFromSuperview];
          cell.contentView.alpha = 1.0;
        }];
  _drag_snapshot = nil;
  _drag_item = nil;
  if (_drag_collapsed) {
    item.expanded = YES;
    _drag_collapsed = NO;
    [self sk_reloadAnimated];
  }
  const NSInteger index = (NSInteger)[[self sk_siblingsOf:item parent:parent] indexOfObject:item];
  if (index != _drag_start_index && _onMove) {
    _onMove(item, index, parent);
  }
}

/* VoiceOver. */

- (void)sk_moveItem:(SKListItem *)item by:(NSInteger)delta
{
  SKListItem *parent = [self sk_parentOf:item];
  NSMutableArray<SKListItem *> *siblings = [self sk_siblingsOf:item parent:parent];
  const NSInteger from = (NSInteger)[siblings indexOfObject:item];
  const NSInteger to = from + delta;
  if (from < 0 || to < 0 || to >= (NSInteger)siblings.count) {
    return;
  }
  [siblings removeObjectAtIndex:from];
  [siblings insertObject:item atIndex:to];
  [self sk_setSiblings:siblings parent:parent];
  [self sk_reloadAnimated];
  if (_onMove) {
    _onMove(item, to, parent);
  }
}

- (NSArray<UIAccessibilityCustomAction *> *)sk_customActionsFor:(SKListRow *)row
{
  SKListItem *item = row.item;
  __weak SKListView *weak_self = self;
  NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray array];
  if (_allowsRename && item.renamable) {
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:NSLocalizedString(@"Rename", nil)
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             [weak_self beginRenamingItem:item];
                             return YES;
                           }]];
  }
  if (item.children.count) {
    NSString *name = item.expanded ? NSLocalizedString(@"Collapse", nil) :
                                     NSLocalizedString(@"Expand", nil);
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:name
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             [weak_self sk_toggleExpanded:item];
                             return YES;
                           }]];
  }
  for (NSUInteger i = 0; i < item.toggles.count; i++) {
    SKListToggle *t = item.toggles[i];
    const NSInteger index = (NSInteger)i;
    NSString *name = [NSString stringWithFormat:@"%@: %@", t.name,
                                                t.on ? NSLocalizedString(@"turn off", nil) :
                                                       NSLocalizedString(@"turn on", nil)];
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:name
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             SKListView *list = weak_self;
                             [list sk_toggle:index ofItem:item cell:[list sk_cellForItem:item]];
                             return YES;
                           }]];
  }
  if ([self sk_canReorder]) {
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:NSLocalizedString(@"Move Up", nil)
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             [weak_self sk_moveItem:item by:-1];
                             return YES;
                           }]];
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:NSLocalizedString(@"Move Down", nil)
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             [weak_self sk_moveItem:item by:1];
                             return YES;
                           }]];
  }
  if (_rowMenuItems) {
    [actions addObject:[[UIAccessibilityCustomAction alloc]
                            initWithName:NSLocalizedString(@"Menu", nil)
                           actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                             SKListView *list = weak_self;
                             for (NSUInteger k = 0; k < list->_rows.count; k++) {
                               if (list->_rows[k].item == item) {
                                 [list sk_showMenuForRow:(NSInteger)k];
                               }
                             }
                             return YES;
                           }]];
  }
  return actions;
}

@end

/** \} */

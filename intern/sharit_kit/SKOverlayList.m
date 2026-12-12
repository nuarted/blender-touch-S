/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import <GameController/GameController.h>

#import "SKItems.h"
#import "SKGlass.h"
#import "SKOverlayList.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Vertical padding above the first and below the last row. */
static const CGFloat k_list_inset = 6.0;
/** Horizontal inset of a row's highlight inside the glass (concentric with the corners). */
static const CGFloat k_row_inset = 6.0;
/** Distance from the list's edge where a dragging finger scrolls it. */
static const CGFloat k_autoscroll_zone = 32.0;
/** How long a hover rests on a row before its submenu opens (the system's menus wait about a
 * third of a second), so that crossing rows does not flash menus. */
static const NSTimeInterval k_hover_dwell = 0.3;
/* -=S=- (12-09, the user: "move the arrows to the side that the menu is going to pop out of"):
 * the arrow of a row that opens a submenu points to the side its submenu opens on
 * (#SKOverlayListView submenuLeading): trailing, pointing right, as Apple's menus, unless the
 * submenu opened on the left (no room on the right), then leading, pointing left. */
/** The lit row (hovered, or its submenu open). Its label and icon: in the accent
 * (#SKTheme menuHighlightContent), or NO: in the primary label colour (white on the dark
 * interface). The arrow is in the accent either way. */
static const BOOL k_lit_label_accent = YES;
/* The highlight glass's tint: #SKLitRowTintAlpha (`SKGlass.h`; the user's "C, the glow",
 * 12-02, measured by `test_menu_submenus.py`): the glass is shared with the rail's lit rows
 * (#SKMakeLitRowGlass). */

static UIColor *lit_label_color(void)
{
  return k_lit_label_accent ? SKTheme.menuHighlightContent : SKTheme.labelPrimary;
}

BOOL SKHardwareKeyboardAttached(void)
{
  return GCKeyboard.coalescedKeyboard != nil;
}

/* -------------------------------------------------------------------- */
/** \name Fuzzy matching
 * \{ */

static BOOL is_word_start(NSString *text, NSUInteger i)
{
  if (i == 0) {
    return YES;
  }
  NSCharacterSet *alnum = NSCharacterSet.alphanumericCharacterSet;
  const unichar prev = [text characterAtIndex:i - 1];
  const unichar cur = [text characterAtIndex:i];
  if (![alnum characterIsMember:prev]) {
    return [alnum characterIsMember:cur];
  }
  /* camelCase and digits after letters start words too ("BevelModifier", "Cube001"). */
  NSCharacterSet *lower = NSCharacterSet.lowercaseLetterCharacterSet;
  NSCharacterSet *upper = NSCharacterSet.uppercaseLetterCharacterSet;
  return [lower characterIsMember:prev] && [upper characterIsMember:cur];
}

NSInteger SKFuzzyMatch(NSString *query, NSString *text, NSArray<NSValue *> **r_ranges)
{
  NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
  if (r_ranges) {
    *r_ranges = ranges;
  }
  NSArray<NSString *> *words = [query
      componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  const NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
  const NSUInteger len = text.length;
  NSInteger score = 0;
  NSInteger nwords = 0;
  for (NSString *word in words) {
    if (word.length == 0) {
      continue;
    }
    nwords++;
    const NSUInteger wl = word.length;
    NSInteger best = 0;
    NSRange best_range = NSMakeRange(NSNotFound, 0);
    /* Prefix of a word in the text. */
    for (NSUInteger i = 0; i + wl <= len && best == 0; i++) {
      if (is_word_start(text, i) &&
          [text compare:word options:opts range:NSMakeRange(i, wl)] == NSOrderedSame)
      {
        best = (i == 0) ? 100 : 60;
        best_range = NSMakeRange(i, wl);
      }
    }
    /* Anywhere. */
    if (best == 0) {
      const NSRange r = [text rangeOfString:word options:opts];
      if (r.location != NSNotFound) {
        best = 30;
        best_range = r;
      }
    }
    if (best) {
      [ranges addObject:[NSValue valueWithRange:best_range]];
      score += best;
      continue;
    }
    /* Letters in order ("bvl" finds "Bevel"), only for two letters or more. */
    if (wl < 2) {
      return 0;
    }
    NSUInteger at = 0;
    NSMutableArray<NSValue *> *letters = [NSMutableArray array];
    for (NSUInteger k = 0; k < wl; k++) {
      NSString *ch = [word substringWithRange:NSMakeRange(k, 1)];
      if (at >= len) {
        return 0;
      }
      const NSRange r = [text rangeOfString:ch options:opts range:NSMakeRange(at, len - at)];
      if (r.location == NSNotFound) {
        return 0;
      }
      [letters addObject:[NSValue valueWithRange:r]];
      at = NSMaxRange(r);
    }
    [ranges addObjectsFromArray:letters];
    score += 10;
  }
  if (nwords == 0) {
    return 1;
  }
  /* Shorter names first among equal matches (Blender sorts the same way). */
  return MAX(1, score * 100 - (NSInteger)MIN(len, (NSUInteger)99));
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Rows
 * \{ */

@implementation SKOverlayRow

- (instancetype)init
{
  if (!(self = [super init])) {
    return nil;
  }
  _title = @"";
  _enabled = YES;
  return self;
}

+ (instancetype)rowWithKind:(SKOverlayRowKind)kind title:(NSString *)title
{
  SKOverlayRow *row = [[SKOverlayRow alloc] init];
  row.kind = kind;
  row.title = title ?: @"";
  return row;
}

- (BOOL)isSelectable
{
  return _kind == SKOverlayRowItem || _kind == SKOverlayRowBack || _kind == SKOverlayRowNew;
}

@end

@interface SKOverlayRowCell : UITableViewCell
/** `lit`: under the highlight (highlighted, or its submenu is open). `icon_column`: the list
 * keeps a leading column for icons and arrows, so the labels start on one line. */
@property(nonatomic) BOOL arrowLeading;
- (void)sk_configure:(SKOverlayRow *)row lit:(BOOL)lit iconColumn:(BOOL)icon_column;
@end

@implementation SKOverlayRowCell {
  SKOverlayRow *_row;
  BOOL _icon_column;
  UIImageView *_icon;
  UILabel *_title;
  UILabel *_detail;
  UIImageView *_accessory;
  UIView *_line;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuse
{
  if (!(self = [super initWithStyle:style reuseIdentifier:reuse])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.selectionStyle = UITableViewCellSelectionStyleNone;
  self.contentView.backgroundColor = UIColor.clearColor;
  _icon = [[UIImageView alloc] init];
  _icon.contentMode = UIViewContentModeCenter;
  [self.contentView addSubview:_icon];
  _title = [[UILabel alloc] init];
  [self.contentView addSubview:_title];
  _detail = [[UILabel alloc] init];
  _detail.textAlignment = NSTextAlignmentRight;
  [self.contentView addSubview:_detail];
  _accessory = [[UIImageView alloc] init];
  _accessory.contentMode = UIViewContentModeCenter;
  [self.contentView addSubview:_accessory];
  _line = [[UIView alloc] init];
  _line.backgroundColor = SKTheme.separator;
  [self.contentView addSubview:_line];
  return self;
}

- (void)sk_configure:(SKOverlayRow *)row lit:(BOOL)lit iconColumn:(BOOL)icon_column
{
  _row = row;
  _icon_column = icon_column;
  lit = lit && row.selectable && row.enabled;
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon_size = [SKTheme iconSizeForTraits:traits];
  const BOOL heading = row.kind == SKOverlayRowHeading;
  const BOOL separator = row.kind == SKOverlayRowSeparator;

  _line.hidden = !separator;

  /* On the highlight (glass tinted with the accent) the label, the icon and the arrow take the
   * toolbar icons' yellow-orange, the label a little heavier. */
  UIColor *text_color = lit ? lit_label_color() :
                        row.kind == SKOverlayRowNew ? SKTheme.accent : SKTheme.labelPrimary;
  _title.hidden = separator;
  _title.font = heading ? [SKTheme smallFontForTraits:traits] : [SKTheme bodyFontForTraits:traits];
  if (lit) {
    UIFontDescriptor *heavier = [_title.font.fontDescriptor fontDescriptorByAddingAttributes:@{
      UIFontDescriptorTraitsAttribute : @{UIFontWeightTrait : @(UIFontWeightSemibold)}
    }];
    _title.font = [UIFont fontWithDescriptor:heavier size:_title.font.pointSize];
  }
  if (heading) {
    _title.attributedText = nil;
    _title.text = row.title;
    _title.textColor = SKTheme.labelSecondary;
  }
  else if (row.matchedRanges.count) {
    /* Matched letters in the primary color, the rest secondary. */
    NSMutableAttributedString *s = [[NSMutableAttributedString alloc]
        initWithString:row.title
            attributes:@{
              NSFontAttributeName : _title.font,
              NSForegroundColorAttributeName : SKTheme.labelSecondary,
            }];
    for (NSValue *v in row.matchedRanges) {
      const NSRange r = v.rangeValue;
      if (NSMaxRange(r) <= row.title.length) {
        [s addAttribute:NSForegroundColorAttributeName
                  value:lit ? lit_label_color() : SKTheme.labelPrimary
                  range:r];
      }
    }
    _title.attributedText = s;
  }
  else {
    _title.attributedText = nil;
    _title.text = row.title;
    _title.textColor = text_color;
  }

  _detail.hidden = separator || heading || row.detail.length == 0;
  _detail.text = row.detail;
  _detail.font = [SKTheme smallFontForTraits:traits];
  _detail.textColor = SKTheme.labelSecondary;

  /* The arrow of a row that opens a submenu: only while the row is under the highlight (the
   * user, 12-01: "only arrow on selected or hovered one"). */
  const BOOL arrow = lit && row.hasChildren && row.kind == SKOverlayRowItem;
  UIImage *image = nil;
  if (row.kind == SKOverlayRowBack) {
    image = [SKIcons symbol:@"chevron.left" size:icon_size];
  }
  else if (arrow && self.arrowLeading) {
    image = [SKIcons symbol:@"chevron.left" size:icon_size * 0.85];
  }
  else if (row.symbol.length) {
    image = [SKIcons symbol:row.symbol size:icon_size];
  }
  else if (row.icon.length) {
    image = [SKIcons icon:row.icon size:icon_size];
  }
  _icon.image = image;
  _icon.hidden = image == nil || separator || heading;
  _icon.tintColor = (arrow && self.arrowLeading) ? SKTheme.menuHighlightContent :
                    lit ? lit_label_color() :
                    row.kind == SKOverlayRowNew ? SKTheme.accent : SKTheme.labelPrimary;
  _icon.accessibilityIdentifier = (arrow && self.arrowLeading) ? @"menu.arrow" : nil;

  UIImage *accessory = nil;
  if (arrow && !self.arrowLeading) {
    accessory = [SKIcons symbol:@"chevron.right" size:icon_size * 0.85];
  }
  else if (row.checked) {
    accessory = [SKIcons symbol:@"checkmark" size:icon_size];
  }
  _accessory.image = accessory;
  _accessory.hidden = accessory == nil;
  _accessory.tintColor = (arrow && !self.arrowLeading) ? SKTheme.menuHighlightContent :
                         lit ? lit_label_color() :
                         row.checked ? SKTheme.accent : SKTheme.labelSecondary;
  _accessory.accessibilityIdentifier = (arrow && !self.arrowLeading) ? @"menu.arrow" : nil;

  const CGFloat alpha = row.enabled ? 1.0 : 0.35;
  _title.alpha = _icon.alpha = _detail.alpha = _accessory.alpha = alpha;

  /* VoiceOver. */
  self.isAccessibilityElement = !separator;
  self.accessibilityLabel = SKSpoken(row.title);
  NSMutableArray<NSString *> *value = [NSMutableArray array];
  if (row.checked) {
    [value addObject:NSLocalizedString(@"checked", nil)];
  }
  if (row.detail.length) {
    [value addObject:row.detail];
  }
  if (row.hasChildren) {
    /* (The arrow shows only on the lit row: VoiceOver is told for every such row.) */
    [value addObject:NSLocalizedString(@"submenu", nil)];
  }
  self.accessibilityValue = [value componentsJoinedByString:@", "];
  self.accessibilityHint = row.hint;
  UIAccessibilityTraits t = heading ? UIAccessibilityTraitHeader : UIAccessibilityTraitButton;
  if (!row.enabled) {
    t |= UIAccessibilityTraitNotEnabled;
  }
  if (row.checked) {
    t |= UIAccessibilityTraitSelected;
  }
  self.accessibilityTraits = t;
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.contentView.bounds;
  const CGFloat pad = [SKTheme paddingForDensity:[SKTheme densityForTraits:self.traitCollection]];
  const CGFloat icon_size = [SKTheme iconSizeForTraits:self.traitCollection];
  _line.frame = CGRectMake(k_row_inset + pad,
                           floor(CGRectGetMidY(b)),
                           b.size.width - 2.0 * (k_row_inset + pad),
                           1.0 / MAX(1.0, self.traitCollection.displayScale));

  CGFloat x = k_row_inset + pad;
  CGFloat right = b.size.width - k_row_inset - pad;
  if (!_icon.hidden) {
    _icon.frame = CGRectMake(x, 0, icon_size, b.size.height);
  }
  if (!_icon.hidden || (_icon_column && _row.kind != SKOverlayRowHeading)) {
    x += icon_size + pad * 0.8;
  }
  if (!_accessory.hidden) {
    _accessory.frame = CGRectMake(right - icon_size, 0, icon_size, b.size.height);
    right -= icon_size + pad * 0.6;
  }
  if (!_detail.hidden) {
    const CGFloat w = MIN([_detail sizeThatFits:b.size].width, (right - x) * 0.45);
    _detail.frame = CGRectMake(right - w, 0, w, b.size.height);
    right -= w + pad;
  }
  if (_row.kind == SKOverlayRowHeading) {
    _title.frame = CGRectMake(k_row_inset + pad, 4.0, right - k_row_inset - pad,
                              b.size.height - 4.0);
  }
  else {
    _title.frame = CGRectMake(x, 0, MAX(0.0, right - x), b.size.height);
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The list
 * \{ */

@interface SKOverlayListView () <UITableViewDataSource,
                                 UITableViewDelegate,
                                 UIGestureRecognizerDelegate>
@end

@implementation SKOverlayListView {
  UITableView *_table;
  UILongPressGestureRecognizer *_press;
  CADisplayLink *_autoscroll;
  CGPoint _drag_point; /* In self. */
  BOOL _dragging;
  /** The press resting for a context menu: its start, its row, and whether it fired. */
  NSTimer *_rest;
  CGPoint _rest_start;
  NSInteger _rest_index;
  BOOL _rest_fired;
  SKGlassView *_highlight;
  BOOL _icon_column;
  NSInteger _hover_index;
  NSTimer *_dwell;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _highlightedIndex = -1;
  _openIndex = -1;
  _hover_index = -1;
  _rows = @[];
  _table = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
  _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _table.backgroundColor = UIColor.clearColor;
  _table.separatorStyle = UITableViewCellSeparatorStyleNone;
  _table.dataSource = self;
  _table.delegate = self;
  _table.estimatedRowHeight = 0.0;
  _table.sectionHeaderTopPadding = 0.0;
  _table.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
  _table.contentInset = UIEdgeInsetsMake(k_list_inset, 0, k_list_inset, 0);
  _table.cellLayoutMarginsFollowReadableWidth = NO;
  _table.insetsContentViewsToSafeArea = NO;
  _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeNone;
  [_table registerClass:SKOverlayRowCell.class forCellReuseIdentifier:@"row"];
  [self addSubview:_table];

  /* The highlight: one piece of glass behind the rows, in the table so it scrolls with them.
   * Tinted with the accent (the system's tint on the glass effect: the blue comes through the
   * glass, it is not painted over it), interactive as the system's controls are, its corners
   * concentric with the menu's. With Reduce Transparency it is the tint, solid (#SKGlassView). */
  _highlight = SKMakeLitRowGlass();
  _highlight.accessibilityIdentifier = @"menu.highlight";
  _highlight.hidden = YES;
  [_highlight setMaterialized:NO animated:NO];
  [_table insertSubview:_highlight atIndex:0];

  /* Press-drag-release picking. Immediate when the list fits; after a short hold when it
   * scrolls, so a plain drag still scrolls. */
  _press = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                         action:@selector(sk_press:)];
  _press.allowableMovement = CGFLOAT_MAX;
  _press.delegate = self;
  [_table addGestureRecognizer:_press];

  UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_hover:)];
  [_table addGestureRecognizer:hover];

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  return self;
}

- (void)dealloc
{
  [_autoscroll invalidate];
  [_dwell invalidate];
}

- (UIView *)highlightView
{
  return _highlight;
}

- (UITableView *)tableView
{
  return _table;
}

- (void)sk_traitsChanged
{
  [_table reloadData];
}

- (void)setRows:(NSArray<SKOverlayRow *> *)rows
{
  _rows = [rows copy];
  if (_highlightedIndex >= (NSInteger)_rows.count) {
    _highlightedIndex = -1;
  }
  _openIndex = -1;
  _hover_index = -1;
  [_dwell invalidate];
  _dwell = nil;
  /* A leading column for every row when one has an icon or opens a submenu (its arrow goes
   * there): the labels start on one line. */
  _icon_column = NO;
  for (SKOverlayRow *row in _rows) {
    if (row.kind == SKOverlayRowItem &&
        (row.icon.length || row.symbol.length || (row.hasChildren && _submenuLeading)))
    {
      _icon_column = YES;
    }
  }
  [_table reloadData];
  [self sk_placeHighlightAnimated:NO];
  [self setNeedsLayout];
}

- (CGFloat)itemRowHeight
{
  return [SKTheme rowHeightForTraits:self.traitCollection];
}

- (CGFloat)sk_heightOfRow:(SKOverlayRow *)row
{
  switch (row.kind) {
    case SKOverlayRowSeparator:
      return 9.0;
    case SKOverlayRowHeading:
      return ceil([SKTheme smallFontForTraits:self.traitCollection].lineHeight + 12.0);
    default:
      return [self itemRowHeight];
  }
}

- (CGFloat)contentHeight
{
  CGFloat h = 2.0 * k_list_inset;
  for (SKOverlayRow *row in _rows) {
    h += [self sk_heightOfRow:row];
  }
  return h;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const BOOL scrolls = [self contentHeight] > self.bounds.size.height + 0.5;
  _press.minimumPressDuration = scrolls ? 0.3 : 0.0;
  [self sk_placeHighlightAnimated:NO];
}

- (CGRect)rectForRowAtIndex:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_rows.count) {
    return CGRectZero;
  }
  return [self convertRect:[_table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:index
                                                                            inSection:0]]
                  fromView:_table];
}

/* Highlight. */

- (void)setHighlightedIndex:(NSInteger)index
{
  if (index >= (NSInteger)_rows.count) {
    index = -1;
  }
  if (index >= 0 && !(_rows[index].selectable && _rows[index].enabled)) {
    index = -1;
  }
  if (index == _highlightedIndex) {
    return;
  }
  const NSInteger old = _highlightedIndex;
  _highlightedIndex = index;
  [self sk_reconfigure:old];
  [self sk_reconfigure:index];
  [self sk_placeHighlightAnimated:YES];
}

- (void)setOpenIndex:(NSInteger)index
{
  if (index >= (NSInteger)_rows.count) {
    index = -1;
  }
  if (index == _openIndex) {
    return;
  }
  const NSInteger old = _openIndex;
  _openIndex = index;
  [self sk_reconfigure:old];
  [self sk_reconfigure:index];
  [self sk_placeHighlightAnimated:YES];
}

- (void)setSubmenuLeading:(BOOL)leading
{
  if (leading == _submenuLeading) {
    return;
  }
  _submenuLeading = leading;
  [self sk_reconfigure:_highlightedIndex];
  if (_openIndex != _highlightedIndex) {
    [self sk_reconfigure:_openIndex];
  }
}

- (BOOL)sk_lit:(NSInteger)i
{
  return i >= 0 && (i == _highlightedIndex || i == _openIndex);
}

- (void)sk_reconfigure:(NSInteger)i
{
  if (i < 0 || i >= (NSInteger)_rows.count) {
    return;
  }
  SKOverlayRowCell *cell = [_table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]];
  cell.arrowLeading = _submenuLeading;
  [cell sk_configure:_rows[i] lit:[self sk_lit:i] iconColumn:_icon_column];
}

/** The glass goes to the highlighted row, else to the row whose submenu is open; it moves there
 * as one piece (the system's spring), and fades when there is no such row. */
- (void)sk_placeHighlightAnimated:(BOOL)animated
{
  const NSInteger i = _highlightedIndex >= 0 ? _highlightedIndex : _openIndex;
  animated = animated && self.window != nil;
  if (i < 0 || i >= (NSInteger)_rows.count) {
    if (!_highlight.hidden) {
      /* It dissolves (the glass's own way out), then is out of the way. */
      SKGlassView *glass = _highlight;
      [glass setMaterialized:NO animated:animated];
      if (animated) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         if (!glass.materialized) {
                           glass.hidden = YES;
                         }
                       });
      }
      else {
        glass.hidden = YES;
      }
    }
    return;
  }
  const CGRect frame = CGRectInset(
      [_table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]], k_row_inset, 1.0);
  [_table sendSubviewToBack:_highlight];
  const BOOL was_away = _highlight.hidden || !_highlight.materialized;
  _highlight.hidden = NO;
  if (was_away || !animated) {
    /* It appears on its row (it does not fly in from where it last was). */
    [UIView performWithoutAnimation:^{
      self->_highlight.frame = frame;
      [self->_highlight layoutIfNeeded];
    }];
    [_highlight setMaterialized:YES animated:animated];
    return;
  }
  if (CGRectEqualToRect(_highlight.frame, frame)) {
    return;
  }
  [SKTheme animate:^{
    self->_highlight.frame = frame;
    [self->_highlight layoutIfNeeded];
  }
        completion:nil];
}

- (void)moveHighlight:(NSInteger)delta
{
  const NSInteger n = (NSInteger)_rows.count;
  if (n == 0 || delta == 0) {
    return;
  }
  NSInteger i = _highlightedIndex;
  if (i < 0) {
    i = delta > 0 ? -1 : n;
  }
  const NSInteger step = delta > 0 ? 1 : -1;
  for (NSInteger tries = 0; tries < n; tries++) {
    i = (i + step + n) % n; /* Wraps, as Blender's menus do (`BLOCK_LOOP`). */
    if (_rows[i].selectable && _rows[i].enabled) {
      self.highlightedIndex = i;
      [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]
                    atScrollPosition:UITableViewScrollPositionNone
                            animated:NO];
      return;
    }
  }
}

- (BOOL)pickHighlighted
{
  if (_highlightedIndex < 0) {
    return NO;
  }
  [self sk_pick:_highlightedIndex];
  return YES;
}

- (void)sk_pick:(NSInteger)index
{
  if (index < 0 || index >= (NSInteger)_rows.count) {
    return;
  }
  SKOverlayRow *row = _rows[index];
  if (!row.selectable || !row.enabled) {
    return;
  }
  if (_onPick) {
    _onPick(row, index);
  }
}

- (NSInteger)sk_indexAtPoint:(CGPoint)point_in_self
{
  if (!CGRectContainsPoint(self.bounds, point_in_self)) {
    return -1;
  }
  NSIndexPath *ip = [_table indexPathForRowAtPoint:[_table convertPoint:point_in_self
                                                                fromView:self]];
  return ip ? ip.row : -1;
}

/* Table. */

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return (NSInteger)_rows.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)ip
{
  return [self sk_heightOfRow:_rows[ip.row]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip
{
  SKOverlayRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row" forIndexPath:ip];
  cell.arrowLeading = _submenuLeading;
  [cell sk_configure:_rows[ip.row] lit:[self sk_lit:ip.row] iconColumn:_icon_column];
  /* VoiceOver's way to the row's context menu (no hold needed): the "Options" action. */
  cell.accessibilityCustomActions = nil;
  if (_onContext != nil && _rows[ip.row].selectable) {
    __weak SKOverlayListView *weak_self = self;
    SKOverlayRow *row = _rows[ip.row];
    cell.accessibilityCustomActions = @[ [[UIAccessibilityCustomAction alloc]
        initWithName:NSLocalizedString(@"Options", nil)
       actionHandler:^BOOL(UIAccessibilityCustomAction *) {
         SKOverlayListView *s = weak_self;
         const NSUInteger i = s ? [s->_rows indexOfObject:row] : NSNotFound;
         if (s == nil || i == NSNotFound || s->_onContext == nil) {
           return NO;
         }
         s->_onContext(row, (NSInteger)i);
         return YES;
       }] ];
  }
  return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)ip
{
  SKOverlayRow *row = _rows[ip.row];
  return row.selectable && row.enabled;
}

- (void)tableView:(UITableView *)tableView didHighlightRowAtIndexPath:(NSIndexPath *)ip
{
  self.highlightedIndex = ip.row;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip
{
  [tableView deselectRowAtIndexPath:ip animated:NO];
  [self sk_pick:ip.row];
}

/* Press-drag-release. */

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr
{
  if (gr != _press) {
    return YES;
  }
  return [self sk_indexAtPoint:[gr locationInView:self]] >= 0 ||
         CGRectContainsPoint(self.bounds, [gr locationInView:self]);
}

- (void)sk_dragTo:(CGPoint)p
{
  _drag_point = p;
  self.highlightedIndex = [self sk_indexAtPoint:p];
  const BOOL near_edge = p.y < k_autoscroll_zone ||
                         p.y > self.bounds.size.height - k_autoscroll_zone;
  const BOOL scrolls = [self contentHeight] > self.bounds.size.height + 0.5;
  if (near_edge && scrolls && _autoscroll == nil) {
    _autoscroll = [CADisplayLink displayLinkWithTarget:self selector:@selector(sk_autoscroll:)];
    [_autoscroll addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  }
  else if (!near_edge) {
    [_autoscroll invalidate];
    _autoscroll = nil;
  }
}

- (void)sk_autoscroll:(CADisplayLink *)link
{
  const CGFloat h = self.bounds.size.height;
  CGFloat dy = 0.0;
  if (_drag_point.y < k_autoscroll_zone) {
    dy = -(k_autoscroll_zone - MAX(0.0, _drag_point.y)) * 0.5;
  }
  else if (_drag_point.y > h - k_autoscroll_zone) {
    dy = (_drag_point.y - (h - k_autoscroll_zone)) * 0.5;
  }
  const CGFloat min_y = -_table.contentInset.top;
  const CGFloat max_y = MAX(min_y,
                            _table.contentSize.height + _table.contentInset.bottom -
                                _table.bounds.size.height);
  CGPoint off = _table.contentOffset;
  off.y = MAX(min_y, MIN(max_y, off.y + dy));
  _table.contentOffset = off;
  self.highlightedIndex = [self sk_indexAtPoint:_drag_point];
}

- (void)sk_endDragAt:(CGPoint)p pick:(BOOL)pick
{
  [_autoscroll invalidate];
  _autoscroll = nil;
  _dragging = NO;
  const NSInteger index = [self sk_indexAtPoint:p];
  if (pick && index >= 0) {
    [self sk_pick:index];
  }
}

/** How long a finger rests still on a row before its context menu (iPadOS's own timing), and
 * how far it may drift meanwhile. */
static const NSTimeInterval k_context_hold = 0.6;
static const CGFloat k_context_slop = 10.0;

- (void)sk_restCancel
{
  [_rest invalidate];
  _rest = nil;
}

- (void)sk_press:(UILongPressGestureRecognizer *)gr
{
  const CGPoint p = [gr locationInView:self];
  switch (gr.state) {
    case UIGestureRecognizerStateBegan: {
      _dragging = YES;
      _rest_fired = NO;
      [self sk_dragTo:p];
      [self sk_restCancel];
      const NSInteger index = [self sk_indexAtPoint:p];
      if (_onContext != nil && index >= 0 && _rows[index].selectable) {
        _rest_start = p;
        _rest_index = index;
        __weak SKOverlayListView *weak_self = self;
        _rest = [NSTimer scheduledTimerWithTimeInterval:k_context_hold
                                                repeats:NO
                                                  block:^(NSTimer *) {
                                                    [weak_self sk_restFired];
                                                  }];
      }
      break;
    }
    case UIGestureRecognizerStateChanged:
      if (_rest != nil && hypot(p.x - _rest_start.x, p.y - _rest_start.y) > k_context_slop) {
        [self sk_restCancel]; /* It moves: press-drag-release, as before. */
      }
      if (!_rest_fired) {
        [self sk_dragTo:p];
      }
      break;
    case UIGestureRecognizerStateEnded:
      [self sk_restCancel];
      /* After the context menu opened, the release picks nothing. */
      [self sk_endDragAt:p pick:!_rest_fired];
      _rest_fired = NO;
      break;
    default:
      [self sk_restCancel];
      [self sk_endDragAt:p pick:NO];
      self.highlightedIndex = -1;
      _rest_fired = NO;
      break;
  }
}

- (void)sk_restFired
{
  _rest = nil;
  if (!_dragging || _rest_index < 0 || _rest_index >= (NSInteger)_rows.count) {
    return;
  }
  _rest_fired = YES;
  self.highlightedIndex = _rest_index;
  [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
  if (_onContext) {
    _onContext(_rows[_rest_index], _rest_index);
  }
}

- (void)trackPointInWindow:(CGPoint)point
{
  _dragging = YES;
  [self sk_dragTo:[self convertPoint:point fromView:nil]];
}

- (void)releaseAtPointInWindow:(CGPoint)point
{
  if (!_dragging) {
    return;
  }
  [self sk_endDragAt:[self convertPoint:point fromView:nil] pick:YES];
}

- (void)sk_hover:(UIHoverGestureRecognizer *)gr
{
  const BOOL active = gr.state == UIGestureRecognizerStateBegan ||
                      gr.state == UIGestureRecognizerStateChanged;
  [self hoverAtPoint:[gr locationInView:self] active:active];
}

- (void)hoverAtPoint:(CGPoint)point active:(BOOL)active
{
  if (_dragging) {
    return;
  }
  const NSInteger index = active ? [self sk_indexAtPoint:point] : -1;
  self.highlightedIndex = index;
  /* The dwell: the hover resting on one row. A new row starts it again. */
  const NSInteger rested = self.highlightedIndex;
  if (rested == _hover_index) {
    return;
  }
  _hover_index = rested;
  [_dwell invalidate];
  _dwell = nil;
  if (rested < 0 || _onDwell == nil) {
    return;
  }
  __weak SKOverlayListView *weak_self = self;
  _dwell = [NSTimer timerWithTimeInterval:k_hover_dwell
                                  repeats:NO
                                    block:^(NSTimer *timer) {
                                      [weak_self sk_dwelled:rested];
                                    }];
  [NSRunLoop.mainRunLoop addTimer:_dwell forMode:NSRunLoopCommonModes];
}

- (void)sk_dwelled:(NSInteger)index
{
  _dwell = nil;
  if (index != _hover_index || index != _highlightedIndex || index >= (NSInteger)_rows.count) {
    return;
  }
  if (_onDwell) {
    _onDwell(_rows[index], index);
  }
}

@end

/** \} */

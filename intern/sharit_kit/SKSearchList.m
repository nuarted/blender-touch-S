/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKHaptics.h"
#import "SKOverlayList.h"
#import "SKPopover.h"
#import "SKItems.h"
#import "SKSearchList.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/** Results kept for display (Blender caps its search boxes too). */
static const NSUInteger k_max_results = 500;

@implementation SKSearchItem

- (instancetype)init
{
  if (!(self = [super init])) {
    return nil;
  }
  _identifier = @"";
  _name = @"";
  _enabled = YES;
  return self;
}

+ (instancetype)itemWithIdentifier:(NSString *)identifier
                              name:(NSString *)name
                              icon:(NSString *)icon
{
  SKSearchItem *item = [[SKSearchItem alloc] init];
  item.identifier = identifier;
  item.name = name;
  item.icon = icon;
  return item;
}

@end

@interface SKSearchList () <UITextFieldDelegate>
@end

@implementation SKSearchList {
  UILabel *_title_label;
  UISearchTextField *_search;
  SKOverlayListView *_list;
  BOOL _picked;
}

- (instancetype)initWithItems:(NSArray<SKSearchItem *> *)items
{
  if (!(self = [super initWithFrame:CGRectMake(0, 0, 320, 400)])) {
    return nil;
  }
  _items = [items copy];
  _visibleRows = 12;
  _preferredWidth = 320.0;
  self.accessibilityContainerType = UIAccessibilityContainerTypeList;

  _title_label = [[UILabel alloc] init];
  _title_label.textColor = SKTheme.labelSecondary;
  _title_label.accessibilityTraits = UIAccessibilityTraitHeader;
  [self addSubview:_title_label];

  _search = [[UISearchTextField alloc] init];
  _search.placeholder = NSLocalizedString(@"Search", nil);
  _search.delegate = self;
  _search.returnKeyType = UIReturnKeyGo;
  _search.autocorrectionType = UITextAutocorrectionTypeNo;
  _search.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _search.spellCheckingType = UITextSpellCheckingTypeNo;
  [_search addTarget:self
                action:@selector(sk_queryChanged)
      forControlEvents:UIControlEventEditingChanged];
  [self addSubview:_search];

  _list = [[SKOverlayListView alloc] initWithFrame:self.bounds];
  __weak SKSearchList *weak_self = self;
  _list.onPick = ^(SKOverlayRow *row, NSInteger index) {
    [weak_self sk_pickRow:row atIndex:index];
  };
  [self addSubview:_list];

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_reload];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithItems:@[]];
}

+ (instancetype)presentFromView:(UIView *)source
                          items:(NSArray<SKSearchItem *> *)items
                        handler:(void (^)(SKSearchItem *))handler
{
  SKSearchList *list = [[SKSearchList alloc] initWithItems:items];
  list.onPick = handler;
  [list presentFromView:source];
  return list;
}

/* Properties that change the rows. */

- (void)setItems:(NSArray<SKSearchItem *> *)items
{
  _items = [items copy];
  [self sk_reload];
}

- (void)setUpdateHandler:(SKSearchUpdateHandler)handler
{
  _updateHandler = [handler copy];
  [self sk_reload];
}

- (void)setCurrentIdentifier:(NSString *)identifier
{
  _currentIdentifier = [identifier copy];
  [self sk_reload];
}

- (void)setCreateItemTitle:(NSString *)title
{
  _createItemTitle = [title copy];
  [self sk_reload];
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  _title_label.text = title;
  self.accessibilityLabel = SKSpoken(title);
  [self setNeedsLayout];
}

- (void)setPlaceholder:(NSString *)placeholder
{
  _placeholder = [placeholder copy];
  _search.placeholder = placeholder ?: NSLocalizedString(@"Search", nil);
}

- (void)sk_traitsChanged
{
  [self setNeedsLayout];
  [self sk_reload];
}

/* Layout. */

- (CGFloat)sk_titleHeight
{
  return _title.length ? ceil([SKTheme smallFontForTraits:self.traitCollection].lineHeight + 10.0) :
                         0.0;
}

- (CGFloat)sk_fieldHeight
{
  return [SKTheme controlHeightForTraits:self.traitCollection] + 12.0;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat w = self.bounds.size.width;
  const CGFloat th = [self sk_titleHeight];
  _title_label.hidden = th == 0.0;
  _title_label.font = [SKTheme smallFontForTraits:traits];
  _title_label.frame = CGRectMake(16.0, 8.0, w - 32.0, th - 6.0);
  _search.font = [SKTheme bodyFontForTraits:traits];
  _search.frame = CGRectInset(CGRectMake(0, th, w, [self sk_fieldHeight]), 10.0, 6.0);
  const CGFloat top = th + [self sk_fieldHeight];
  _list.frame = CGRectMake(0, top, w, MAX(0.0, self.bounds.size.height - top));
}

- (CGSize)sk_preferredSize
{
  const CGFloat rows = MAX(3, _visibleRows);
  const CGFloat list_h = MAX(MIN([_list contentHeight], rows * [_list itemRowHeight] + 12.0),
                             3.0 * [_list itemRowHeight] + 12.0);
  return CGSizeMake(_preferredWidth,
                    ceil([self sk_titleHeight] + [self sk_fieldHeight] + list_h));
}

/* Rows. */

- (SKOverlayRow *)sk_rowFor:(SKSearchItem *)item ranges:(NSArray<NSValue *> *)ranges
{
  SKOverlayRow *row = [SKOverlayRow rowWithKind:SKOverlayRowItem title:item.name];
  row.icon = item.icon;
  row.detail = item.detail;
  row.hint = item.hint;
  row.enabled = item.enabled;
  row.checked = _currentIdentifier && [item.identifier isEqualToString:_currentIdentifier];
  row.matchedRanges = ranges;
  row.payload = item;
  return row;
}

- (void)sk_reload
{
  NSString *query = _search.text ?: @"";
  NSMutableArray<SKOverlayRow *> *rows = [NSMutableArray array];
  if (_createItemTitle.length) {
    NSString *title = query.length ?
                          [NSString stringWithFormat:@"%@ “%@”", _createItemTitle, query] :
                          _createItemTitle;
    SKOverlayRow *row = [SKOverlayRow rowWithKind:SKOverlayRowNew title:title];
    row.symbol = @"plus";
    [rows addObject:row];
    [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowSeparator title:@""]];
  }
  NSUInteger shown = 0;
  if (_updateHandler) {
    for (SKSearchItem *item in _updateHandler(query)) {
      if (shown++ >= k_max_results) {
        break;
      }
      NSArray<NSValue *> *ranges = nil;
      if (query.length) {
        SKFuzzyMatch(query, item.name, &ranges);
      }
      [rows addObject:[self sk_rowFor:item ranges:ranges]];
    }
  }
  else if (query.length == 0) {
    for (SKSearchItem *item in _items) {
      if (shown++ >= k_max_results) {
        break;
      }
      [rows addObject:[self sk_rowFor:item ranges:nil]];
    }
  }
  else {
    NSMutableArray<NSArray *> *scored = [NSMutableArray array];
    for (SKSearchItem *item in _items) {
      NSArray<NSValue *> *ranges = nil;
      NSInteger score = SKFuzzyMatch(query, item.name, &ranges);
      if (score == 0 && item.detail.length) {
        /* Operator search also matches the menu path. */
        score = SKFuzzyMatch(query, item.detail, NULL) / 2;
        ranges = nil;
      }
      if (score > 0) {
        [scored addObject:@[ @(score), item, ranges ?: @[] ]];
      }
    }
    [scored sortWithOptions:NSSortStable
            usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
              return [b[0] compare:a[0]];
            }];
    for (NSArray *entry in scored) {
      if (shown++ >= k_max_results) {
        break;
      }
      [rows addObject:[self sk_rowFor:entry[1] ranges:entry[2]]];
    }
  }
  if (shown == 0 && query.length) {
    [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowHeading
                                        title:NSLocalizedString(@"No results", nil)]];
  }
  _list.rows = rows;
  /* The best match is highlighted, so Return picks it (as in Blender). */
  _list.highlightedIndex = -1;
  if (query.length) {
    const NSInteger first = _createItemTitle.length ? 2 : 0;
    if (first < (NSInteger)rows.count && rows[first].kind == SKOverlayRowItem) {
      _list.highlightedIndex = first;
    }
  }
}

- (void)sk_queryChanged
{
  [self sk_reload];
}

/* Present. */

- (void)presentFromView:(UIView *)source
{
  [self presentFromRect:source.bounds inView:source];
}

- (void)presentFromRect:(CGRect)rect inView:(UIView *)view
{
  [self sk_setDensity:[SKTheme densityForTraits:view.traitCollection]];
  [self sk_setScale:[SKTheme scaleForTraits:view.traitCollection]];
  self.traitOverrides.preferredContentSizeCategory =
      view.traitCollection.preferredContentSizeCategory;
  [self layoutIfNeeded];
  __weak SKSearchList *weak_self = self;
  [SKPopover presentContent:self
              preferredSize:[self sk_preferredSize]
                   fromRect:rect
                     inView:view
                    options:SKPopoverOptionNone
                  onDismiss:^(SKPopoverDismissReason reason) {
                    SKSearchList *list = weak_self;
                    if (list && !list->_picked && list.onCancel) {
                      list.onCancel();
                    }
                  }];
  if (_focusesSearchOnPresent || SKHardwareKeyboardAttached()) {
    [_search becomeFirstResponder];
  }
  /* Scroll the current value into view. */
  NSArray<SKOverlayRow *> *rows = _list.rows;
  for (NSUInteger i = 0; i < rows.count; i++) {
    if (rows[i].checked) {
      [_list.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)i
                                                                 inSection:0]
                             atScrollPosition:UITableViewScrollPositionMiddle
                                     animated:NO];
      break;
    }
  }
}

/* Picking. */

- (void)sk_pickRow:(SKOverlayRow *)row atIndex:(NSInteger)index
{
  const CGRect r = [_list rectForRowAtIndex:index];
  [SKHaptics play:SKHapticEventSelection
           inView:_list
               at:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))];
  _picked = YES;
  NSString *query = _search.text ?: @"";
  void (^on_pick)(SKSearchItem *) = _onPick;
  void (^on_new)(NSString *) = _onNew;
  if (SKPopover.currentContent == self) {
    [SKPopover dismissCurrentAnimated:YES];
  }
  if (row.kind == SKOverlayRowNew) {
    if (on_new) {
      on_new(query);
    }
  }
  else if (on_pick && row.payload) {
    on_pick(row.payload);
  }
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [_list pickHighlighted];
  return NO;
}

/* Keyboard. */

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
  UIKeyCommand *up = [UIKeyCommand keyCommandWithInput:UIKeyInputUpArrow
                                         modifierFlags:0
                                                action:@selector(sk_keyUp:)];
  UIKeyCommand *down = [UIKeyCommand keyCommandWithInput:UIKeyInputDownArrow
                                           modifierFlags:0
                                                  action:@selector(sk_keyDown:)];
  UIKeyCommand *ret = [UIKeyCommand keyCommandWithInput:@"\r"
                                          modifierFlags:0
                                                 action:@selector(sk_keyReturn:)];
  up.wantsPriorityOverSystemBehavior = YES;
  down.wantsPriorityOverSystemBehavior = YES;
  ret.wantsPriorityOverSystemBehavior = YES;
  return @[ up, down, ret ];
}

- (void)sk_keyUp:(id)sender
{
  [_list moveHighlight:-1];
}

- (void)sk_keyDown:(id)sender
{
  [_list moveHighlight:1];
}

- (void)sk_keyReturn:(id)sender
{
  [_list pickHighlighted];
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  /* Typing anywhere in the list goes to the field. */
  if (!_search.isFirstResponder) {
    for (UIPress *press in presses) {
      NSString *chars = press.key.characters;
      const UIKeyModifierFlags mods = press.key.modifierFlags &
                                      (UIKeyModifierCommand | UIKeyModifierControl |
                                       UIKeyModifierAlternate);
      if (chars.length == 1 && mods == 0 &&
          ![NSCharacterSet.controlCharacterSet characterIsMember:[chars characterAtIndex:0]])
      {
        [_search becomeFirstResponder];
        [_search insertText:chars];
        return;
      }
    }
  }
  [super pressesBegan:presses withEvent:event];
}

@end

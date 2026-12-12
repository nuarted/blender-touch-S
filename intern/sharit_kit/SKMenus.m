/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKHaptics.h"
#import "SKMenus.h"
#import "SKOverlayList.h"
#import "SKPopover.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static const CGFloat k_menu_min_width = 200.0;
static const CGFloat k_menu_max_width = 420.0;
/** Search results shown before the list scrolls. */
static const NSInteger k_search_visible_rows = 12;
/** Menus with this many items (all levels) get a search field. */
static const NSUInteger k_search_threshold = 12;

static NSUInteger count_items(NSArray<SKEnumItem *> *items)
{
  NSUInteger n = 0;
  for (SKEnumItem *item in items) {
    if (!item.separator) {
      n += 1 + count_items(item.children ?: @[]);
    }
  }
  return n;
}

/* -------------------------------------------------------------------- */
/** \name System menus
 * \{ */

@implementation SKMenuBuilder

+ (BOOL)hardwareKeyboardAttached
{
  return SKHardwareKeyboardAttached();
}

+ (BOOL)prefersPopoverForItems:(NSArray<SKEnumItem *> *)items
{
  return count_items(items) > 40;
}

static void play_pick_haptic(UIView *source)
{
  if (source.window) {
    [SKHaptics play:SKHapticEventSelection
             inView:source
                 at:CGPointMake(CGRectGetMidX(source.bounds), CGRectGetMidY(source.bounds))];
  }
}

+ (UIMenuElement *)sk_elementForItem:(SKEnumItem *)item
                          sourceView:(UIView *)source
                             handler:(SKMenuHandler)handler
                            keyboard:(BOOL)keyboard
{
  UIImage *image = [SKIcons icon:item.icon size:17.0];
  if (item.children.count && item.enabled) {
    UIMenu *sub = [UIMenu menuWithTitle:item.name
                                  image:image
                             identifier:nil
                                options:0
                               children:[self sk_elements:item.children
                                               sourceView:source
                                                  handler:handler
                                                 keyboard:keyboard]];
    return sub;
  }
  __weak UIView *weak_source = source;
  UIAction *action = [UIAction actionWithTitle:item.name
                                         image:image
                                    identifier:nil
                                       handler:^(UIAction *a) {
                                         play_pick_haptic(weak_source);
                                         handler(item);
                                       }];
  if (keyboard && item.shortcut.length) {
    action.subtitle = item.shortcut;
  }
  action.discoverabilityTitle = item.itemDescription;
  action.state = item.checked ? UIMenuElementStateOn : UIMenuElementStateOff;
  if (!item.enabled) {
    action.attributes = UIMenuElementAttributesDisabled;
  }
  return action;
}

+ (NSArray<UIMenuElement *> *)sk_elements:(NSArray<SKEnumItem *> *)items
                               sourceView:(UIView *)source
                                  handler:(SKMenuHandler)handler
                                 keyboard:(BOOL)keyboard
{
  /* Separators split the items into inline sections; a named separator titles the next. */
  NSMutableArray<UIMenuElement *> *out = [NSMutableArray array];
  NSMutableArray<UIMenuElement *> *section = [NSMutableArray array];
  NSString *heading = nil;
  BOOL any_separator = NO;
  void (^flush)(void) = ^{
    if (section.count) {
      [out addObject:[UIMenu menuWithTitle:heading ?: @""
                                     image:nil
                                identifier:nil
                                   options:UIMenuOptionsDisplayInline
                                  children:[section copy]]];
      [section removeAllObjects];
    }
  };
  for (SKEnumItem *item in items) {
    if (item.separator) {
      any_separator = YES;
      flush();
      heading = item.name.length ? item.name : nil;
      continue;
    }
    [section addObject:[self sk_elementForItem:item
                                    sourceView:source
                                       handler:handler
                                      keyboard:keyboard]];
  }
  if (!any_separator) {
    return [section copy];
  }
  flush();
  return out;
}

+ (NSArray<UIMenuElement *> *)elementsForItems:(NSArray<SKEnumItem *> *)items
                                    sourceView:(UIView *)source
                                       handler:(SKMenuHandler)handler
{
  return [self sk_elements:items
                sourceView:source
                   handler:[handler copy]
                  keyboard:SKHardwareKeyboardAttached()];
}

+ (UIMenu *)menuWithTitle:(NSString *)title
                    items:(NSArray<SKEnumItem *> *)items
               sourceView:(UIView *)source
                  handler:(SKMenuHandler)handler
{
  return [UIMenu menuWithTitle:title ?: @""
                         image:nil
                    identifier:nil
                       options:0
                      children:[self elementsForItems:items sourceView:source handler:handler]];
}

+ (void)configureButton:(UIButton *)button
                  title:(NSString *)title
                  items:(NSArray<SKEnumItem *> * (^)(void))items_provider
                handler:(SKMenuHandler)handler
{
  __weak UIButton *weak_button = button;
  NSArray<SKEnumItem *> * (^provider)(void) = [items_provider copy];
  SKMenuHandler pick = [handler copy];
  /* Uncached: rebuilt on every open, so check marks and shortcuts are current. */
  UIDeferredMenuElement *deferred = [UIDeferredMenuElement
      elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([SKMenuBuilder elementsForItems:provider()
                                        sourceView:weak_button
                                           handler:pick]);
      }];
  button.menu = [UIMenu menuWithTitle:title ?: @""
                                image:nil
                           identifier:nil
                              options:0
                             children:@[ deferred ]];
  button.showsMenuAsPrimaryAction = YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Glass menu popover
 * \{ */

/** One visible level: the root or a submenu. */
@interface SKMenuLevel : NSObject
@property(nonatomic, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic, nullable, copy) NSString *title;
@property(nonatomic) NSInteger highlighted;
@end

@implementation SKMenuLevel
@end

@interface SKMenuPopover () <UITextFieldDelegate>
@end

@implementation SKMenuPopover {
  NSArray<SKEnumItem *> *_items;
  NSString *_title;
  NSMutableArray<SKMenuLevel *> *_levels;
  UIView *_header;
  UISearchTextField *_search;
  SKOverlayListView *_list;
  BOOL _picked;
  CGFloat _search_height_floor;
  /** The item whose submenu is open or asked for; the submenu shown; and, in a submenu, its
   * owner and the owner's item. */
  SKEnumItem *_open_item;
  __weak SKMenuPopover *_submenu;
  __weak SKMenuPopover *_owner;
  SKEnumItem *_owner_item;
}

- (instancetype)initWithItems:(NSArray<SKEnumItem *> *)items title:(NSString *)title
{
  if (!(self = [super initWithFrame:CGRectMake(0, 0, 280, 300)])) {
    return nil;
  }
  _items = [items copy];
  _title = [title copy];
  _searchable = count_items(items) >= k_search_threshold;
  SKMenuLevel *root = [[SKMenuLevel alloc] init];
  root.items = _items;
  root.title = title;
  root.highlighted = -1;
  _levels = [NSMutableArray arrayWithObject:root];

  self.accessibilityLabel = SKSpoken(title);
  self.accessibilityContainerType = UIAccessibilityContainerTypeList;

  _header = [[UIView alloc] init];
  [self addSubview:_header];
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
  [_header addSubview:_search];

  _list = [[SKOverlayListView alloc] initWithFrame:self.bounds];
  __weak SKMenuPopover *weak_self = self;
  _list.onPick = ^(SKOverlayRow *row, NSInteger index) {
    [weak_self sk_pickRow:row atIndex:index];
  };
  _list.onDwell = ^(SKOverlayRow *row, NSInteger index) {
    [weak_self sk_dwellOnRow:row atIndex:index];
  };
  [self addSubview:_list];

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_reloadRowsAnimated:NO direction:0];
  return self;
}

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(NSString *)title
                    fromView:(UIView *)source
                     handler:(SKMenuHandler)handler
{
  return [self presentItems:items
                      title:title
                   fromRect:source.bounds
                     inView:source
                    handler:handler];
}

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(NSString *)title
                    fromRect:(CGRect)rect
                      inView:(UIView *)view
                    handler:(SKMenuHandler)handler
{
  SKMenuPopover *menu = [[SKMenuPopover alloc] initWithItems:items title:title];
  menu.handler = handler;
  menu.traitOverrides.preferredContentSizeCategory =
      view.traitCollection.preferredContentSizeCategory;
  [menu sk_setDensity:[SKTheme densityForTraits:view.traitCollection]];
  [menu sk_setScale:[SKTheme scaleForTraits:view.traitCollection]];
  [menu layoutIfNeeded];
  __weak SKMenuPopover *weak_menu = menu;
  [SKPopover presentContent:menu
              preferredSize:[menu preferredSize]
                   fromRect:rect
                     inView:view
                    options:SKPopoverOptionNone
                  onDismiss:^(SKPopoverDismissReason reason) {
                    SKMenuPopover *m = weak_menu;
                    if (m && !m->_picked && m.onCancel) {
                      m.onCancel();
                    }
                  }];
  /* Type-to-search: with a hardware keyboard the field takes the typing right away; without
   * one it waits for a tap, so the software keyboard doesn't cover the menu. */
  if (menu.searchable && SKHardwareKeyboardAttached()) {
    [menu->_search becomeFirstResponder];
  }
  return menu;
}

+ (instancetype)presentItems:(NSArray<SKEnumItem *> *)items
                       title:(NSString *)title
                asSubmenuOf:(SKMenuPopover *)owner
                        item:(SKEnumItem *)item
                     handler:(SKMenuHandler)handler
{
  SKMenuPopover *menu = [[SKMenuPopover alloc] initWithItems:items title:title];
  menu.handler = handler;
  menu->_owner = owner;
  menu->_owner_item = item;
  menu.traitOverrides.preferredContentSizeCategory =
      owner.traitCollection.preferredContentSizeCategory;
  [menu sk_setDensity:[SKTheme densityForTraits:owner.traitCollection]];
  [menu sk_setScale:[SKTheme scaleForTraits:owner.traitCollection]];
  [menu layoutIfNeeded];
  /* The owner's row, where it is now; the owner's whole list if the row is gone. */
  CGRect row = owner->_list.bounds;
  for (NSUInteger i = 0; i < owner->_list.rows.count; i++) {
    if (owner->_list.rows[i].payload == item) {
      row = [owner->_list rectForRowAtIndex:(NSInteger)i];
      owner->_list.openIndex = (NSInteger)i;
    }
  }
  owner->_open_item = item;
  owner->_submenu = menu;
  __weak SKMenuPopover *weak_menu = menu;
  __weak SKMenuPopover *weak_owner = owner;
  [SKPopover presentSubmenuContent:menu
                     preferredSize:[menu preferredSize]
                        besideRect:row
                            inView:owner->_list
                           ofOwner:owner
                         onDismiss:^(SKPopoverDismissReason reason) {
                           SKMenuPopover *m = weak_menu;
                           SKMenuPopover *o = weak_owner;
                           /* The row gives the highlight back, unless it already went to the
                            * next submenu's row. */
                           if (o && m && o->_submenu == m && o->_open_item == m->_owner_item) {
                             o->_open_item = nil;
                             o->_list.openIndex = -1;
                           }
                           if (m && !m->_picked && m.onCancel) {
                             m.onCancel();
                           }
                         }];
  /* -=S=- (12-09) The arrows point to the side the submenu opened on. */
  UIView *box = menu.superview;
  while (box && ![box.accessibilityIdentifier isEqualToString:@"menu.submenu"]) {
    box = box.superview;
  }
  if (box && box.window) {
    const CGRect sub = [box convertRect:box.bounds toView:nil];
    const CGRect at = [owner->_list convertRect:row toView:nil];
    owner->_list.submenuLeading = CGRectGetMidX(sub) < CGRectGetMidX(at);
  }
  return menu;
}

- (SKEnumItem *)openSubmenuItem
{
  return _open_item;
}

- (void)setOnContextItem:(void (^)(SKEnumItem *))block
{
  _onContextItem = [block copy];
  if (block == nil) {
    _list.onContext = nil;
  }
  else {
    __weak SKMenuPopover *weak_self = self;
    _list.onContext = ^(SKOverlayRow *row, NSInteger) {
      SKMenuPopover *menu = weak_self;
      if (menu.onContextItem && [row.payload isKindOfClass:[SKEnumItem class]]) {
        menu.onContextItem((SKEnumItem *)row.payload);
      }
    };
  }
  [_list.tableView reloadData]; /* (Each row's VoiceOver "Options".) */
}

- (SKEnumItem *)highlightedItem
{
  const NSInteger i = _list.highlightedIndex;
  if (i < 0 || i >= (NSInteger)_list.rows.count) {
    return nil;
  }
  id payload = _list.rows[i].payload;
  return [payload isKindOfClass:[SKEnumItem class]] ? (SKEnumItem *)payload : nil;
}

- (CGRect)rectForItem:(SKEnumItem *)item inView:(UIView *)view
{
  for (NSUInteger i = 0; i < _list.rows.count; i++) {
    if (_list.rows[i].payload == item) {
      return [_list convertRect:[_list rectForRowAtIndex:(NSInteger)i] toView:view];
    }
  }
  return CGRectNull;
}

- (SKMenuPopover *)ownerMenu
{
  return _owner;
}

- (SKEnumItem *)ownerItem
{
  return _owner_item;
}

- (void)submenuDidNotOpen
{
  _open_item = nil;
  _list.openIndex = -1;
}

/** The row's submenu is asked of the owner: the row takes the highlight and keeps it. */
- (void)sk_askSubmenu:(SKEnumItem *)item atIndex:(NSInteger)index
{
  if (_open_item == item) {
    return;
  }
  _open_item = item;
  _list.openIndex = index;
  if (_onSubmenu) {
    _onSubmenu(item);
  }
}

- (void)sk_dwellOnRow:(SKOverlayRow *)row atIndex:(NSInteger)index
{
  SKEnumItem *item = [row.payload isKindOfClass:SKEnumItem.class] ? row.payload : nil;
  if (item.opensSubmenu && _onSubmenu && row.enabled) {
    [self sk_askSubmenu:item atIndex:index];
  }
  else if (_open_item != nil) {
    /* Resting on another row: the open submenu closes (the system's menus do the same). */
    _open_item = nil;
    _list.openIndex = -1;
    if (_onSubmenuClose) {
      _onSubmenuClose();
    }
  }
}

- (void)setSearchable:(BOOL)searchable
{
  _searchable = searchable;
  [self setNeedsLayout];
}

- (void)sk_traitsChanged
{
  _search.font = [SKTheme bodyFontForTraits:self.traitCollection];
  [self sk_reloadRowsAnimated:NO direction:0];
  [self sk_updatePopoverSize];
}

- (BOOL)sk_searching
{
  return _searchable && _search.text.length > 0;
}

- (CGFloat)sk_headerHeight
{
  if (!_searchable) {
    return 0.0;
  }
  return [SKTheme controlHeightForTraits:self.traitCollection] + 12.0;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat hh = [self sk_headerHeight];
  _header.hidden = hh == 0.0;
  _header.frame = CGRectMake(0, 0, self.bounds.size.width, hh);
  _search.frame = CGRectInset(_header.bounds, 10.0, 6.0);
  _search.font = [SKTheme bodyFontForTraits:self.traitCollection];
  _list.frame = CGRectMake(0, hh, self.bounds.size.width, MAX(0.0, self.bounds.size.height - hh));
  /* -=S=- (12-09) Before any submenu shows, its arrow already points where one will open:
   * SKPopover's rule (the trailing side if it fits there, or has the more room), with this menu's
   * width for the submenu's. An open submenu then sets the side it took. */
  if (_submenu == nil && self.window) {
    UIView *overlay = SKOverlayViewForWindow(self.window);
    if (overlay) {
      const CGRect usable = SKOverlayUsableRect(overlay);
      const CGRect me = [self convertRect:self.bounds toView:overlay];
      const CGFloat w = me.size.width;
      const CGFloat right = CGRectGetMaxX(usable) - CGRectGetMaxX(me) - 4.0;
      const CGFloat left = CGRectGetMinX(me) - 4.0 - CGRectGetMinX(usable);
      _list.submenuLeading = !(w <= right || (w > left && right >= left));
    }
  }
}

/* Rows. */

- (SKOverlayRow *)sk_rowForItem:(SKEnumItem *)item keyboard:(BOOL)keyboard
{
  SKOverlayRow *row = [SKOverlayRow rowWithKind:SKOverlayRowItem title:item.name];
  row.icon = item.icon;
  row.checked = item.checked;
  row.enabled = item.enabled;
  row.hasChildren = item.children.count > 0 || item.opensSubmenu;
  row.hint = item.itemDescription;
  if (keyboard && item.shortcut.length && !row.hasChildren) {
    row.detail = item.shortcut;
  }
  row.payload = item;
  return row;
}

- (NSArray<SKOverlayRow *> *)sk_rowsForLevel:(SKMenuLevel *)level isRoot:(BOOL)root
{
  const BOOL keyboard = SKHardwareKeyboardAttached();
  NSMutableArray<SKOverlayRow *> *rows = [NSMutableArray array];
  if (!root) {
    SKMenuLevel *parent = _levels.count >= 2 ? _levels[_levels.count - 2] : nil;
    SKOverlayRow *back = [SKOverlayRow rowWithKind:SKOverlayRowBack
                                             title:parent.title ?: NSLocalizedString(@"Back",
                                                                                     nil)];
    back.hint = NSLocalizedString(@"Returns to the previous menu", nil);
    [rows addObject:back];
    [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowHeading title:level.title ?: @""]];
  }
  else if (level.title.length) {
    [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowHeading title:level.title]];
  }
  for (SKEnumItem *item in level.items) {
    if (item.separator) {
      if (item.name.length) {
        [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowHeading title:item.name]];
      }
      else if (rows.count && rows.lastObject.kind == SKOverlayRowItem) {
        [rows addObject:[SKOverlayRow rowWithKind:SKOverlayRowSeparator title:@""]];
      }
      continue;
    }
    [rows addObject:[self sk_rowForItem:item keyboard:keyboard]];
  }
  while (rows.count && rows.lastObject.kind == SKOverlayRowSeparator) {
    [rows removeLastObject];
  }
  return rows;
}

/** Every item in all levels with its menu path, for searching. */
static void collect_leaves(NSArray<SKEnumItem *> *items,
                           NSString *path,
                           NSMutableArray<NSArray *> *out)
{
  for (SKEnumItem *item in items) {
    if (item.separator) {
      continue;
    }
    if (item.children.count) {
      NSString *sub = path.length ? [NSString stringWithFormat:@"%@ ▸ %@", path, item.name] :
                                    item.name;
      collect_leaves(item.children, sub, out);
    }
    else {
      [out addObject:@[ item, path ?: @"" ]];
    }
  }
}

- (NSArray<SKOverlayRow *> *)sk_searchRows
{
  NSMutableArray<NSArray *> *leaves = [NSMutableArray array];
  collect_leaves(_items, @"", leaves);
  NSMutableArray<NSArray *> *scored = [NSMutableArray array];
  NSString *query = _search.text;
  for (NSArray *leaf in leaves) {
    SKEnumItem *item = leaf[0];
    NSArray<NSValue *> *ranges = nil;
    const NSInteger score = SKFuzzyMatch(query, item.name, &ranges);
    if (score > 0) {
      [scored addObject:@[ @(score), leaf[0], leaf[1], ranges ?: @[] ]];
    }
  }
  [scored sortWithOptions:NSSortStable
          usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
            return [b[0] compare:a[0]];
          }];
  const BOOL keyboard = SKHardwareKeyboardAttached();
  NSMutableArray<SKOverlayRow *> *rows = [NSMutableArray array];
  for (NSArray *entry in scored) {
    if (rows.count >= 200) {
      break;
    }
    SKOverlayRow *row = [self sk_rowForItem:entry[1] keyboard:keyboard];
    NSString *path = entry[2];
    row.detail = path.length ? path : row.detail;
    row.matchedRanges = entry[3];
    [rows addObject:row];
  }
  if (rows.count == 0) {
    SKOverlayRow *none = [SKOverlayRow rowWithKind:SKOverlayRowHeading
                                             title:NSLocalizedString(@"No results", nil)];
    [rows addObject:none];
  }
  return rows;
}

- (void)sk_reloadRowsAnimated:(BOOL)animated direction:(NSInteger)direction
{
  NSArray<SKOverlayRow *> *rows;
  if ([self sk_searching]) {
    rows = [self sk_searchRows];
  }
  else {
    rows = [self sk_rowsForLevel:_levels.lastObject isRoot:(_levels.count == 1)];
  }
  if (!animated || direction == 0 || self.window == nil) {
    _list.rows = rows;
    return;
  }
  /* One level at a time: the submenu slides in from the side, the parent slides out. Under
   * Reduce Motion it cross-fades. */
  UIView *snapshot = [_list snapshotViewAfterScreenUpdates:NO];
  snapshot.frame = _list.frame;
  [self insertSubview:snapshot aboveSubview:_list];
  _list.rows = rows;
  const CGFloat w = self.bounds.size.width;
  const BOOL slide = !SKTheme.reduceMotion;
  _list.alpha = 0.0;
  if (slide) {
    _list.transform = CGAffineTransformMakeTranslation(direction * w * 0.35, 0);
  }
  [SKTheme animate:^{
    self->_list.alpha = 1.0;
    self->_list.transform = CGAffineTransformIdentity;
    snapshot.alpha = 0.0;
    if (slide) {
      snapshot.transform = CGAffineTransformMakeTranslation(-direction * w * 0.35, 0);
    }
  }
        completion:^(BOOL finished) {
          [snapshot removeFromSuperview];
        }];
}

- (CGSize)preferredSize
{
  UITraitCollection *traits = self.traitCollection;
  UIFont *body = [SKTheme bodyFontForTraits:traits];
  UIFont *small = [SKTheme smallFontForTraits:traits];
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  const CGFloat pad = [SKTheme paddingForDensity:[SKTheme densityForTraits:traits]];
  CGFloat width = 0.0;
  for (SKOverlayRow *row in _list.rows) {
    CGFloat w = [row.title sizeWithAttributes:@{NSFontAttributeName : body}].width;
    w += 2.0 * (6.0 + pad) + icon + pad;
    if (row.detail.length) {
      w += [row.detail sizeWithAttributes:@{NSFontAttributeName : small}].width + pad * 2.0;
    }
    if (row.checked || row.hasChildren) {
      w += icon + pad;
    }
    width = MAX(width, w);
  }
  width = MAX(k_menu_min_width, MIN(k_menu_max_width, ceil(width)));
  if ([self sk_searching]) {
    width = MAX(width, self.bounds.size.width);
  }
  CGFloat height = [_list contentHeight];
  if ([self sk_searching]) {
    /* Keep the height steady while typing: no shrinking below where it started. */
    height = MIN(height, k_search_visible_rows * [_list itemRowHeight]);
    height = MAX(height, _search_height_floor);
  }
  return CGSizeMake(width, ceil(height + [self sk_headerHeight]));
}

- (void)sk_updatePopoverSize
{
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[self preferredSize] animated:YES];
  }
}

/* Navigation. */

- (void)sk_pushItem:(SKEnumItem *)item
{
  _levels.lastObject.highlighted = _list.highlightedIndex;
  SKMenuLevel *level = [[SKMenuLevel alloc] init];
  level.items = item.children;
  level.title = item.name;
  level.highlighted = -1;
  [_levels addObject:level];
  [self sk_reloadRowsAnimated:YES direction:1];
  /* Keyboard users land on the first item, as in Blender. */
  if (SKHardwareKeyboardAttached()) {
    _list.highlightedIndex = -1;
    [_list moveHighlight:1];
    if (_list.highlightedIndex == 0 && _levels.count > 1) {
      [_list moveHighlight:1]; /* Skip the back row. */
    }
  }
  [self sk_updatePopoverSize];
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _list);
}

- (void)sk_pop
{
  if (_levels.count <= 1) {
    return;
  }
  [_levels removeLastObject];
  [self sk_reloadRowsAnimated:YES direction:-1];
  _list.highlightedIndex = _levels.lastObject.highlighted;
  [self sk_updatePopoverSize];
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _list);
}

- (void)sk_pickRow:(SKOverlayRow *)row atIndex:(NSInteger)index
{
  if (row.kind == SKOverlayRowBack) {
    [self sk_pop];
    return;
  }
  SKEnumItem *item = row.payload;
  if (item == nil) {
    return;
  }
  if (item.children.count) {
    if ([self sk_searching]) {
      _search.text = @"";
    }
    [self sk_pushItem:item];
    return;
  }
  if (item.opensSubmenu && _onSubmenu) {
    /* A finger cannot hover: its tap opens the same submenu, in the same place. */
    [self sk_askSubmenu:item atIndex:index];
    return;
  }
  /* A pick: selection haptic at the row, close, then tell the owner (who may open the next
   * popover). */
  const CGRect r = [_list rectForRowAtIndex:index];
  [SKHaptics play:SKHapticEventSelection
           inView:_list
               at:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))];
  _picked = YES;
  SKMenuHandler handler = _handler;
  /* A pick ends the whole menu: its submenu (which was not cancelled: this menu picked), and
   * in a submenu its owners. */
  SKMenuPopover *submenu = _submenu;
  if (submenu != nil) {
    submenu->_picked = YES;
  }
  for (SKMenuPopover *o = _owner; o != nil; o = o->_owner) {
    o->_picked = YES;
  }
  if (_owner != nil) {
    [SKPopover dismissCurrentAnimated:YES];
  }
  else if (SKPopover.currentContent == self) {
    [SKPopover dismissCurrentAnimated:YES];
  }
  if (handler) {
    handler(item);
  }
}

/* Search. */

- (void)sk_queryChanged
{
  if (_search.text.length && _search_height_floor == 0.0) {
    _search_height_floor = MIN([_list contentHeight],
                               k_search_visible_rows * [_list itemRowHeight]);
  }
  else if (_search.text.length == 0) {
    _search_height_floor = 0.0;
  }
  [self sk_reloadRowsAnimated:NO direction:0];
  /* The best match is highlighted so Return picks it. */
  _list.highlightedIndex = -1;
  if ([self sk_searching]) {
    [_list moveHighlight:1];
  }
  [self sk_updatePopoverSize];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  if (![_list pickHighlighted]) {
    [_list moveHighlight:1];
    [_list pickHighlighted];
  }
  return NO;
}

/* Keyboard. */

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
  NSMutableArray<UIKeyCommand *> *commands = [NSMutableArray array];
  NSArray *defs = @[
    @[ UIKeyInputUpArrow, NSStringFromSelector(@selector(sk_keyUp:)) ],
    @[ UIKeyInputDownArrow, NSStringFromSelector(@selector(sk_keyDown:)) ],
    @[ UIKeyInputLeftArrow, NSStringFromSelector(@selector(sk_keyLeft:)) ],
    @[ UIKeyInputRightArrow, NSStringFromSelector(@selector(sk_keyRight:)) ],
    @[ @"\r", NSStringFromSelector(@selector(sk_keyReturn:)) ],
  ];
  for (NSArray *d in defs) {
    UIKeyCommand *c = [UIKeyCommand keyCommandWithInput:d[0]
                                          modifierFlags:0
                                                 action:NSSelectorFromString(d[1])];
    c.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:c];
  }
  return commands;
}

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender
{
  /* While a query is typed, ← and → move the text cursor instead. */
  if (action == @selector(sk_keyLeft:) || action == @selector(sk_keyRight:)) {
    return ![self sk_searching];
  }
  return [super canPerformAction:action withSender:sender];
}

- (void)sk_keyUp:(id)sender
{
  [_list moveHighlight:-1];
}

- (void)sk_keyDown:(id)sender
{
  [_list moveHighlight:1];
}

- (void)sk_keyLeft:(id)sender
{
  [self sk_pop];
}

- (void)sk_keyRight:(id)sender
{
  const NSInteger i = _list.highlightedIndex;
  if (i >= 0 && _list.rows[i].hasChildren) {
    [_list pickHighlighted];
  }
}

- (void)sk_keyReturn:(id)sender
{
  [_list pickHighlighted];
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
  /* Typing on a menu that isn't searching yet starts the search (Blender's
   * `SEARCH_ON_KEY_PRESS`). */
  if (_searchable && !_search.isFirstResponder) {
    for (UIPress *press in presses) {
      NSString *chars = press.key.characters;
      const UIKeyModifierFlags mods = press.key.modifierFlags &
                                      (UIKeyModifierCommand | UIKeyModifierControl |
                                       UIKeyModifierAlternate);
      if (chars.length == 1 && mods == 0 &&
          [NSCharacterSet.alphanumericCharacterSet characterIsMember:[chars characterAtIndex:0]])
      {
        [_search becomeFirstResponder];
        [_search insertText:chars];
        return;
      }
    }
  }
  [super pressesBegan:presses withEvent:event];
}

/* Press-drag-release. */

- (void)trackPointInWindow:(CGPoint)point
{
  [_list trackPointInWindow:point];
}

- (void)releaseAtPointInWindow:(CGPoint)point
{
  [_list releaseAtPointInWindow:point];
}

@end

/** \} */

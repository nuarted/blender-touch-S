/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: the results of one of Blender's searches as a native list (operator and menu search, an
 * enum search, a data-block picker's search, the node editor's link-drag and Find Node searches).
 * Blender keeps searching: its own text entry takes the keyboard (GHOST's field, as for every text
 * entry on the iPad), its own update callback fills its search box, and a pick is "that row
 * active, then Return". This file only shows what `sharit_popups.mm` reads from the box: the text
 * typed so far in a search field's place, the rows (icon, name, the shortcut or menu path as the
 * secondary text, a disabled one dimmed), the row Blender has active, and a last line when Blender
 * holds more than it lists.
 *
 * A popover in SHARiT's overlay near the top of the main editor (the keyboard takes the lower
 * half; a sheet would cover the canvas a dropped link points into). A tap on a row picks it; a
 * tap outside cancels, as Esc does.
 *
 * A search Blender lays out as a grid of previews (a data-block picker with pictures: brushes,
 * materials, matcaps) is a grid of cells instead: each the item's picture (Blender's preview, a
 * placeholder while Blender is still making it) and its name below; Blender's column count as a
 * start, fewer where the popover is narrow (every cell at least 76 pt).
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <string>
#include <vector>

#include "sharit_internal.hh"

#import "SKItems.h"
#import "SKPopover.h"
#import "SKTheme.h"

using blender::ed::sharit::SearchRow;

/** A grid cell: the item's picture and its name below. */
@interface SHSearchGridCell : UICollectionViewCell
@property(nonatomic, readonly) UIImageView *picture;
@property(nonatomic, readonly) UILabel *name;
@end

@implementation SHSearchGridCell

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    _picture = [[UIImageView alloc] init];
    _picture.contentMode = UIViewContentModeScaleAspectFit;
    _picture.layer.cornerRadius = 8.0;
    _picture.layer.cornerCurve = kCACornerCurveContinuous;
    _picture.clipsToBounds = YES;
    _picture.backgroundColor = UIColor.tertiarySystemFillColor;
    _picture.translatesAutoresizingMaskIntoConstraints = NO;
    _name = [[UILabel alloc] init];
    _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _name.adjustsFontForContentSizeCategory = YES;
    _name.textAlignment = NSTextAlignmentCenter;
    _name.numberOfLines = 2;
    _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _name.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_picture];
    [self.contentView addSubview:_name];
    [NSLayoutConstraint activateConstraints:@[
      [_picture.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4.0],
      [_picture.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:4.0],
      [_picture.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4.0],
      [_picture.heightAnchor constraintEqualToAnchor:_picture.widthAnchor],
      [_name.topAnchor constraintEqualToAnchor:_picture.bottomAnchor constant:4.0],
      [_name.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
      [_name.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2.0],
      [_name.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor
                                                   constant:-2.0],
    ]];
    self.isAccessibilityElement = YES;
  }
  return self;
}

@end

/** A picture from a grid row's RGBA bytes (straight alpha, top row first). */
static UIImage *row_picture(const SearchRow &row)
{
  if (!row.picture || row.picture_width <= 0 || row.picture_height <= 0) {
    return nil;
  }
  const size_t w = size_t(row.picture_width), h = size_t(row.picture_height);
  NSData *data = [NSData dataWithBytes:row.picture->data() length:w * h * 4];
  CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space,
                                   kCGBitmapByteOrderDefault | kCGImageAlphaLast, provider,
                                   nullptr, false, kCGRenderingIntentDefault);
  CGColorSpaceRelease(space);
  CGDataProviderRelease(provider);
  if (image == nullptr) {
    return nil;
  }
  UIImage *result = [UIImage imageWithCGImage:image];
  CGImageRelease(image);
  return result;
}

@interface SHSearchListView
    : UIView <UITableViewDataSource, UITableViewDelegate, UICollectionViewDataSource,
              UICollectionViewDelegate>
- (instancetype)initWithFrame:(CGRect)frame gridColumns:(int)columns;
- (int)sk_gridColumns;
@property(nonatomic, copy) void (^onPick)(NSInteger index);
- (void)sk_setQuery:(NSString *)query
               rows:(const std::vector<SearchRow> &)rows
             active:(int)active
               more:(BOOL)more;
- (const std::vector<SearchRow> &)sk_rows;
- (int)sk_active;
- (NSString *)sk_query;
- (BOOL)sk_more;
- (std::string)sk_gridState;
@end

@implementation SHSearchListView {
  UILabel *_query_label;
  UITableView *_table;
  UICollectionView *_grid;
  UILabel *_grid_note;
  int _grid_columns;
  /** Pictures made from the rows' bytes, by the bytes' address (a row keeps its picture's bytes
   * while it is unchanged). */
  NSMutableDictionary<NSNumber *, UIImage *> *_pictures;
  std::vector<SearchRow> _rows;
  NSString *_query;
  int _active;
  BOOL _more;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithFrame:frame gridColumns:0];
}

- (int)sk_gridColumns
{
  return _grid_columns;
}

/** The grid's layout: Blender's column count, fewer while a cell would be under 76 pt. */
- (UICollectionViewLayout *)sk_gridLayout
{
  const int wanted = _grid_columns;
  return [[UICollectionViewCompositionalLayout alloc]
      initWithSectionProvider:^NSCollectionLayoutSection *(
          NSInteger section, id<NSCollectionLayoutEnvironment> environment) {
        const CGFloat width = environment.container.effectiveContentSize.width;
        const int columns = MAX(1, MIN(wanted, int(width / 76.0)));
        NSCollectionLayoutSize *item_size = [NSCollectionLayoutSize
            sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0 / columns]
                   heightDimension:[NSCollectionLayoutDimension estimatedDimension:width / columns + 40.0]];
        NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:item_size];
        NSCollectionLayoutSize *group_size = [NSCollectionLayoutSize
            sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0]
                   heightDimension:[NSCollectionLayoutDimension estimatedDimension:width / columns + 40.0]];
        NSCollectionLayoutGroup *group =
            [NSCollectionLayoutGroup horizontalGroupWithLayoutSize:group_size
                                                  repeatingSubitem:item
                                                             count:columns];
        NSCollectionLayoutSection *result = [NSCollectionLayoutSection sectionWithGroup:group];
        result.contentInsets = NSDirectionalEdgeInsetsMake(2.0, 6.0, 6.0, 6.0);
        return result;
      }];
}

- (instancetype)initWithFrame:(CGRect)frame gridColumns:(int)columns
{
  self = [super initWithFrame:frame];
  if (self) {
    _grid_columns = MAX(columns, 0);
    _pictures = [NSMutableDictionary dictionary];
    _active = -1;
    _query = @"";
    /* The typed text in a search field's place (the keyboard's own field is GHOST's, unseen). */
    UIView *field = [[UIView alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.backgroundColor = UIColor.tertiarySystemFillColor;
    field.layer.cornerRadius = 10.0;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *glass = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
    glass.tintColor = UIColor.secondaryLabelColor;
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [glass setContentHuggingPriority:UILayoutPriorityRequired
                             forAxis:UILayoutConstraintAxisHorizontal];
    _query_label = [[UILabel alloc] init];
    _query_label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _query_label.adjustsFontForContentSizeCategory = YES;
    _query_label.lineBreakMode = NSLineBreakByTruncatingHead;
    _query_label.translatesAutoresizingMaskIntoConstraints = NO;
    [field addSubview:glass];
    [field addSubview:_query_label];
    field.isAccessibilityElement = YES;
    field.accessibilityTraits = UIAccessibilityTraitSearchField;
    field.accessibilityLabel = @"Search";

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.backgroundColor = UIColor.clearColor;
    _table.dataSource = self;
    _table.delegate = self;
    _table.rowHeight = 44.0;
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeNone;
    [_table registerClass:UITableViewCell.class forCellReuseIdentifier:@"row"];
    [self addSubview:field];
    [self addSubview:_table];
    if (_grid_columns > 0) {
      _table.hidden = YES;
      _grid = [[UICollectionView alloc] initWithFrame:CGRectZero
                                 collectionViewLayout:[self sk_gridLayout]];
      _grid.translatesAutoresizingMaskIntoConstraints = NO;
      _grid.backgroundColor = UIColor.clearColor;
      _grid.dataSource = self;
      _grid.delegate = self;
      _grid.keyboardDismissMode = UIScrollViewKeyboardDismissModeNone;
      [_grid registerClass:SHSearchGridCell.class forCellWithReuseIdentifier:@"cell"];
      _grid_note = [[UILabel alloc] init];
      _grid_note.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
      _grid_note.textColor = UIColor.secondaryLabelColor;
      _grid_note.textAlignment = NSTextAlignmentCenter;
      _grid_note.translatesAutoresizingMaskIntoConstraints = NO;
      [self addSubview:_grid];
      [self addSubview:_grid_note];
      [NSLayoutConstraint activateConstraints:@[
        [_grid.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:6.0],
        [_grid.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_grid.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_grid.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_grid_note.centerXAnchor constraintEqualToAnchor:_grid.centerXAnchor],
        [_grid_note.topAnchor constraintEqualToAnchor:_grid.topAnchor constant:16.0],
      ]];
    }
    [NSLayoutConstraint activateConstraints:@[
      [field.topAnchor constraintEqualToAnchor:self.topAnchor constant:10.0],
      [field.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
      [field.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
      [field.heightAnchor constraintEqualToConstant:40.0],
      [glass.leadingAnchor constraintEqualToAnchor:field.leadingAnchor constant:10.0],
      [glass.centerYAnchor constraintEqualToAnchor:field.centerYAnchor],
      [_query_label.leadingAnchor constraintEqualToAnchor:glass.trailingAnchor constant:8.0],
      [_query_label.trailingAnchor constraintEqualToAnchor:field.trailingAnchor constant:-10.0],
      [_query_label.centerYAnchor constraintEqualToAnchor:field.centerYAnchor],
      [_table.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:6.0],
      [_table.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
      [_table.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
      [_table.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    [self sk_showQuery];
  }
  return self;
}

- (void)sk_showQuery
{
  if (_query.length) {
    _query_label.text = _query;
    _query_label.textColor = UIColor.labelColor;
  }
  else {
    _query_label.text = @"Search";
    _query_label.textColor = UIColor.placeholderTextColor;
  }
}

- (void)sk_setQuery:(NSString *)query
               rows:(const std::vector<SearchRow> &)rows
             active:(int)active
               more:(BOOL)more
{
  _query = [query copy] ?: @"";
  _rows = rows;
  _active = active;
  _more = more;
  [self sk_showQuery];
  if (_grid) {
    /* (Pictures no row holds any more go: a narrowed search, or a preview that changed.) */
    NSMutableSet<NSNumber *> *kept = [NSMutableSet set];
    for (const SearchRow &row : _rows) {
      if (row.picture) {
        [kept addObject:@(uintptr_t(row.picture->data()))];
      }
    }
    for (NSNumber *key in _pictures.allKeys) {
      if (![kept containsObject:key]) {
        [_pictures removeObjectForKey:key];
      }
    }
    _grid_note.text = @"No Results";
    _grid_note.hidden = !_rows.empty();
    [_grid reloadData];
    if (active >= 0 && active < int(_rows.size())) {
      [_grid scrollToItemAtIndexPath:[NSIndexPath indexPathForItem:active inSection:0]
                    atScrollPosition:UICollectionViewScrollPositionNone
                            animated:NO];
    }
    return;
  }
  [_table reloadData];
  if (active >= 0 && active < int(_rows.size())) {
    [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:active inSection:0]
                  atScrollPosition:UITableViewScrollPositionNone
                          animated:NO];
  }
}

- (const std::vector<SearchRow> &)sk_rows
{
  return _rows;
}

- (int)sk_active
{
  return _active;
}

- (NSString *)sk_query
{
  return _query;
}

- (BOOL)sk_more
{
  return _more;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return NSInteger(_rows.size()) + (_more ? 1 : 0) + (_rows.empty() ? 1 : 0);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)at
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row" forIndexPath:at];
  cell.backgroundColor = UIColor.clearColor;
  UIListContentConfiguration *config = [UIListContentConfiguration valueCellConfiguration];
  if (size_t(at.row) >= _rows.size()) {
    /* Nothing found, or Blender holds more than it lists. */
    config = [UIListContentConfiguration cellConfiguration];
    config.text = _rows.empty() ? @"No Results" : @"Keep typing to narrow the results";
    config.textProperties.color = UIColor.secondaryLabelColor;
    config.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.contentConfiguration = config;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessibilityTraits = UIAccessibilityTraitStaticText;
    return cell;
  }
  const SearchRow &row = _rows[at.row];
  config.text = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
  config.secondaryText = row.detail.empty() ? nil :
                                              [NSString stringWithUTF8String:row.detail.c_str()];
  config.prefersSideBySideTextAndSecondaryText = YES;
  if (!row.icon.empty()) {
    config.image = [SKIcons icon:[NSString stringWithUTF8String:row.icon.c_str()] size:20.0];
    config.imageProperties.tintColor = UIColor.labelColor;
  }
  if (!row.enabled) {
    config.textProperties.color = UIColor.tertiaryLabelColor;
    config.secondaryTextProperties.color = UIColor.tertiaryLabelColor;
    config.imageProperties.tintColor = UIColor.tertiaryLabelColor;
  }
  cell.contentConfiguration = config;
  cell.selectionStyle = row.enabled ? UITableViewCellSelectionStyleDefault :
                                      UITableViewCellSelectionStyleNone;
  /* (The row Blender has active: what Return picks, and what a keyboard's arrows move.) */
  UIBackgroundConfiguration *ground = [UIBackgroundConfiguration listPlainCellConfiguration];
  ground.backgroundColor = (at.row == _active) ? [SKTheme.highlight colorWithAlphaComponent:0.28] :
                                                 UIColor.clearColor;
  ground.cornerRadius = 8.0;
  cell.backgroundConfiguration = ground;
  cell.accessibilityTraits = UIAccessibilityTraitButton |
                             (row.enabled ? 0 : UIAccessibilityTraitNotEnabled) |
                             (at.row == _active ? UIAccessibilityTraitSelected : 0);
  return cell;
}

- (NSInteger)collectionView:(UICollectionView *)view numberOfItemsInSection:(NSInteger)section
{
  return NSInteger(_rows.size());
}

- (UIImage *)sk_pictureFor:(const SearchRow &)row
{
  if (!row.picture) {
    return nil;
  }
  NSNumber *key = @(uintptr_t(row.picture->data()));
  UIImage *image = _pictures[key];
  if (image == nil) {
    image = row_picture(row);
    if (image) {
      _pictures[key] = image;
    }
  }
  return image;
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)view
                           cellForItemAtIndexPath:(NSIndexPath *)at
{
  SHSearchGridCell *cell = [view dequeueReusableCellWithReuseIdentifier:@"cell" forIndexPath:at];
  const SearchRow &row = _rows[at.item];
  NSString *name = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
  UIImage *image = [self sk_pictureFor:row];
  cell.picture.image = image;
  cell.picture.contentMode = image ? UIViewContentModeScaleAspectFit : UIViewContentModeCenter;
  if (image == nil) {
    /* (Blender is still making the preview: a placeholder until the grid is given it.) */
    cell.picture.image = [UIImage systemImageNamed:row.picture_pending ? @"hourglass" : @"photo"];
    cell.picture.tintColor = UIColor.tertiaryLabelColor;
  }
  cell.name.text = name;
  cell.name.textColor = row.enabled ? UIColor.labelColor : UIColor.tertiaryLabelColor;
  const bool active = at.item == _active;
  cell.picture.layer.borderWidth = active ? 3.0 : 0.0;
  cell.picture.layer.borderColor = SKTheme.accent.CGColor;
  cell.accessibilityLabel = name;
  cell.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitImage |
                             (row.enabled ? 0 : UIAccessibilityTraitNotEnabled) |
                             (active ? UIAccessibilityTraitSelected : 0);
  return cell;
}

- (BOOL)collectionView:(UICollectionView *)view shouldHighlightItemAtIndexPath:(NSIndexPath *)at
{
  return size_t(at.item) < _rows.size() && _rows[at.item].enabled;
}

- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)at
{
  [view deselectItemAtIndexPath:at animated:NO];
  if (size_t(at.item) < _rows.size() && _rows[at.item].enabled && self.onPick) {
    self.onPick(at.item);
  }
}

/** Development: how many rows hold a picture, how many cells show, and the smallest cell's side. */
- (std::string)sk_gridState
{
  if (_grid == nil) {
    return "";
  }
  [_grid layoutIfNeeded];
  int pictures = 0;
  for (const SearchRow &row : _rows) {
    pictures += row.picture ? 1 : 0;
  }
  CGFloat smallest = 0.0;
  int labelled = 0;
  for (UICollectionViewCell *cell in _grid.visibleCells) {
    const CGFloat side = MIN(cell.bounds.size.width, cell.bounds.size.height);
    smallest = smallest == 0.0 ? side : MIN(smallest, side);
    labelled += cell.accessibilityLabel.length ? 1 : 0;
  }
  char text[200];
  snprintf(text, sizeof(text),
           ", grid of %d columns, %d of %d pictures, %d cells shown (%d labelled), smallest %.0f pt",
           _grid_columns, pictures, int(_rows.size()), int(_grid.visibleCells.count), labelled,
           double(smallest));
  return text;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)at
{
  return size_t(at.row) < _rows.size() && _rows[at.row].enabled;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)at
{
  [tableView deselectRowAtIndexPath:at animated:NO];
  if (size_t(at.row) < _rows.size() && _rows[at.row].enabled && self.onPick) {
    self.onPick(at.row);
  }
}

@end

namespace blender::ed::sharit {

static SHSearchListView *g_view = nil;
static std::function<void(int index)> g_picked;
static std::function<void()> g_cancelled;
static std::string g_title;

/** A row picked: the list stays until Blender closes its search (it applies the row itself). */
static bool pick(const int index)
{
  if (g_view == nil || !g_picked) {
    return false;
  }
  const std::vector<SearchRow> &rows = [g_view sk_rows];
  if (index < 0 || index >= int(rows.size()) || !rows[index].enabled) {
    return false;
  }
  std::function<void(int index)> picked = std::move(g_picked);
  g_picked = nullptr;
  g_cancelled = nullptr;
  picked(index);
  return true;
}

/** Closed by a tap outside: Blender's search is cancelled, once. */
static void dismissed_by_user()
{
  if (g_view == nil) {
    return;
  }
  std::function<void()> cancelled = std::move(g_cancelled);
  g_view = nil;
  g_picked = nullptr;
  g_cancelled = nullptr;
  if (cancelled) {
    cancelled();
  }
}

bool search_list_show(const std::string &title,
                      const double *anchor,
                      std::function<void(int index)> picked,
                      std::function<void()> cancelled,
                      const int grid_columns)
{
  UIView *container = native_container();
  if (container == nil || container.window == nil || g_view != nil) {
    return false;
  }
  /* (A grid is larger: its cells need room for pictures.) */
  const CGSize size = grid_columns > 0 ? CGSizeMake(440.0, 460.0) : CGSizeMake(380.0, 360.0);
  SHSearchListView *view = [[SHSearchListView alloc]
      initWithFrame:CGRectMake(0.0, 0.0, size.width, size.height)
        gridColumns:grid_columns];
  view.accessibilityLabel = [NSString stringWithUTF8String:title.c_str()];
  view.onPick = ^(NSInteger index) {
    pick(int(index));
  };
  g_view = view;
  g_title = title;
  g_picked = std::move(picked);
  g_cancelled = std::move(cancelled);
  /* From the native control that opened it (the Search button), as a menu hangs from its button
   * (HIG, Popovers: a popover points at what it came from). Opened by a key: near the top of
   * the container, centred; the keyboard takes the lower half. */
  const CGRect bounds = container.bounds;
  const CGRect from = anchor ? CGRectMake(anchor[0], anchor[1], anchor[2], anchor[3]) :
                               CGRectMake(CGRectGetMidX(bounds) - 1.0, 70.0, 2.0, 2.0);
  [SKPopover presentContent:view
              preferredSize:size
                   fromRect:from
                     inView:container
                    options:0
                  onDismiss:^(SKPopoverDismissReason) {
                    if (g_view == view) {
                      dismissed_by_user();
                    }
                  }];
  trace("search list: shown ('%s')", title.c_str());
  return true;
}

void search_list_update(const std::string &query,
                        const std::vector<SearchRow> &rows,
                        const int active,
                        const bool more)
{
  if (g_view == nil) {
    return;
  }
  [g_view sk_setQuery:[NSString stringWithUTF8String:query.c_str()] ?: @""
                 rows:rows
               active:active
                 more:more];
}

bool search_list_showing()
{
  return g_view != nil;
}

void search_list_close()
{
  if (g_view == nil) {
    return;
  }
  SHSearchListView *view = g_view;
  g_view = nil;
  g_picked = nullptr;
  g_cancelled = nullptr;
  if (SKPopover.currentContent == view) {
    [SKPopover dismissCurrentAnimated:YES];
  }
}

std::string search_list_dev_state()
{
  if (g_view == nil) {
    return "no search list";
  }
  const std::vector<SearchRow> &rows = [g_view sk_rows];
  std::string text = "search list '" + g_title + "', typed '" +
                     std::string([g_view sk_query].UTF8String ?: "") + "', " +
                     std::to_string(rows.size()) + " rows [";
  for (size_t i = 0; i < rows.size() && i < 8; i++) {
    text += (i ? "; " : "") + rows[i].name + (rows[i].detail.empty() ? "" : " (" + rows[i].detail + ")") +
            (rows[i].enabled ? "" : " (dimmed)");
  }
  text += "], active " + std::to_string([g_view sk_active]) + ([g_view sk_more] ? ", more" : "") +
          [g_view sk_gridState];
  return text + (g_view.window != nil ? ", shown" : ", NOT IN A WINDOW FAIL");
}

bool search_list_dev_pick(const int index)
{
  return pick(index);
}

bool search_list_dev_cancel()
{
  if (g_view == nil) {
    return false;
  }
  SHSearchListView *view = g_view;
  dismissed_by_user();
  if (SKPopover.currentContent == view) {
    [SKPopover dismissCurrentAnimated:NO];
  }
  return true;
}

}  // namespace blender::ed::sharit

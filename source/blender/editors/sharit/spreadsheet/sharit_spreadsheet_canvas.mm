/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Spreadsheet (A8). Two regions on the shared canvas host:
 * - The main region: a native table of Blender's cells. Every cell's text, icon and alignment are
 *   Blender's (the drawer Blender made for this redraw, read by #spreadsheet_cells_read), only the
 *   rows in or near sight, clamped to Blender's filtered rows. The header row and the index column
 *   stay in place while the table scrolls, as Blender's do. A drag on a header's right edge sets
 *   the column's width as `SPREADSHEET_OT_resize_column` writes it; a long press on a header moves
 *   the column left or right as `SPREADSHEET_OT_reorder_columns` does; a long press on a cell
 *   copies its text.
 * - The data set region (Blender's panels, built and drawn by Blender underneath): a native list
 *   of its tree views' rows, read from the region's blocks just built (label, icon, count, depth,
 *   active, collapsed, inactive). A tap is the row's own activation (`activate`), the disclosure
 *   its own collapse. The region is native while the list is up, so touches reach only the list.
 * Development switch `sharit_sheet_` (off by default), Touch only; `sharit_sheet_log_` for checks.
 */

#import <UIKit/UIKit.h>

#include <atomic>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "BKE_context.hh"
#include "BKE_screen.hh"

#include "BLI_listbase_iterator.hh"

#include "DNA_array_utils.hh"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_spreadsheet.hh"

#include "GPU_framebuffer.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"
#include "UI_tree_view.hh"

#include "WM_api.hh"

#include "interface_intern.hh"
#include "spreadsheet_draw.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn, documents_dir. */
#include "../node/sharit_node_intern.hh" /* find_region. */
#include "sharit_spreadsheet_intern.hh"

#import "SKItems.h"


using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit {

/** What the main region's drawer and the native table share. */
struct SheetShared {
  __strong UIView *view = nil;
  const ARegion *region = nullptr;
  /* Rows the table wants (set on the main thread, read when Blender draws). */
  std::atomic<int> want_first{0};
  std::atomic<int> want_count{200};
  /* Development: a check's "want:" pins the range, so the view's own scroll range doesn't replace
   * it before the next draw (A8's second try read the view's range, not the check's). */
  std::atomic<bool> want_pinned{false};
  /* What Blender gave (main thread). */
  SpreadsheetCells cells;
  int row_height_px = 20, header_height_px = 20, index_width_px = 60, winx = 1;
  bool has_cells = false;
  __strong UIColor *back = nil, *alt = nil, *header = nil, *text = nil, *line = nil;
};

/** One row of the data set list. */
struct DatasetRow {
  std::string label, suffix, icon;
  std::vector<std::string> path; /* The labels from the top of its tree to it (to find it again). */
  int section = 0;
  int depth = 0;
  bool active = false, collapsible = false, collapsed = false, inactive = false;
};

struct DatasetShared {
  __strong UITableView *table = nil;
  __strong id delegate = nil;
  const ARegion *region = nullptr;
  std::vector<DatasetRow> rows;
  std::vector<std::string> section_titles;
  uint64_t stamp = 0;
  bool has_stamp = false;
  __strong UIColor *back = nil, *text = nil, *sel_back = nil;
};

namespace {

/** The drawer Blender made for the redraw in progress (only while `spreadsheet_region_draw` runs). */
const ed::spreadsheet::SpreadsheetDrawer *g_drawer = nullptr;

NSString *ns(const std::string &s)
{
  return @(s.c_str()) ?: @"";
}

UIColor *theme_color(const int id, const int shade = 0)
{
  uchar rgb[3];
  if (shade != 0) {
    ui::theme::get_color_shade_3ubv(id, shade, rgb);
  }
  else {
    ui::theme::get_color_3ubv(id, rgb);
  }
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

std::string icon_name(const int icon)
{
  const char *name = nullptr;
  if (icon != ICON_NONE && RNA_enum_identifier(rna_enum_icon_items, icon, &name) && name) {
    return name;
  }
  return "";
}

/** Runs `fn` in the context of `region_ptr`'s area (a spreadsheet), on Blender's next turn. */
void in_region(const ARegion *region_ptr, std::function<void(bContext &, ScrArea &, ARegion &)> fn)
{
  next_turn([region_ptr, fn](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_SPREADSHEET) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    ARegion *region = const_cast<ARegion *>(region_ptr);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
    fn(*C, *area, *region);
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** The active table's columns that have data, in Blender's order: the drawer's columns. (The main
 * region's draw moves the active table to the front of the list.) */
Vector<SpreadsheetColumn *> shown_columns(SpaceSpreadsheet &sspreadsheet)
{
  Vector<SpreadsheetColumn *> r;
  if (sspreadsheet.num_tables == 0 || sspreadsheet.tables[0] == nullptr) {
    return r;
  }
  SpreadsheetTable &table = *sspreadsheet.tables[0];
  for (SpreadsheetColumn *column : Span(table.columns, table.num_columns)) {
    if (column->is_available()) {
      r.append(column);
    }
  }
  return r;
}

float width_unit_px()
{
  return SPREADSHEET_WIDTH_UNIT;
}

void sheet_dev_requests(const std::shared_ptr<SheetShared> &shared);

}  // namespace

}  // namespace blender::ed::sharit

/* -------------------------------------------------------------------- */
/** \name The table
 * \{ */

/** Draws the cells in sight, pinned over the scroll view's bounds (the scroll view gives the
 * offsets); the header row and the index column stay put. */
@interface SHSheetGrid : UIView {
 @public
  std::shared_ptr<blender::ed::sharit::SheetShared> shared;
}
@property(nonatomic, weak) UIScrollView *scroll;
@end

@interface SHSheetView : UIView <UIScrollViewDelegate, UIContextMenuInteractionDelegate> {
 @public
  std::shared_ptr<blender::ed::sharit::SheetShared> shared;
}
@property(nonatomic, strong) UIScrollView *scroll;
@property(nonatomic, strong) SHSheetGrid *grid;
@property(nonatomic) NSInteger resizing_column;
@property(nonatomic) CGFloat resize_start_pt;
- (void)cellsChanged;
@end

using blender::ed::sharit::SheetShared;
using blender::ed::sharit::SpreadsheetCell;

/** Region pixels per point (Blender's sizes are the region's pixels). */
static CGFloat px_per_pt(const SheetShared &s, UIView *view)
{
  const CGFloat w = view.bounds.size.width;
  return (w > 1.0 && s.winx > 1) ? CGFloat(s.winx) / w : UIScreen.mainScreen.scale;
}

@implementation SHSheetGrid

- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.opaque = YES;
    self.contentMode = UIViewContentModeRedraw;
    self.isAccessibilityElement = NO;
  }
  return self;
}

static void draw_text(NSString *text, CGRect r, UIColor *color, NSTextAlignment align)
{
  NSMutableParagraphStyle *p = [[NSMutableParagraphStyle alloc] init];
  p.alignment = align;
  p.lineBreakMode = NSLineBreakByTruncatingTail;
  UIFont *font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
  const CGFloat h = font.lineHeight;
  CGRect t = CGRectMake(r.origin.x + 4, r.origin.y + (r.size.height - h) / 2, MAX(r.size.width - 8, 0), h);
  [text drawInRect:t withAttributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : color, NSParagraphStyleAttributeName : p}];
}

static void draw_cell(const SpreadsheetCell &cell, CGRect r, UIColor *color)
{
  const CGFloat seg = cell.parts.size() > 1 ? r.size.width / cell.parts.size() : r.size.width;
  CGFloat x = r.origin.x;
  if (cell.icon != ICON_NONE) {
    UIImage *img = [SKIcons icon:ns(blender::ed::sharit::icon_name(cell.icon)) size:14];
    if (img != nil) {
      img = [img imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
      const bool alone = cell.parts.is_empty() || (cell.parts.size() == 1 && cell.parts[0].empty());
      const CGFloat ix = alone ? r.origin.x + (r.size.width - 14) / 2 : x + 4;
      [img drawInRect:CGRectMake(ix, r.origin.y + (r.size.height - 14) / 2, 14, 14)];
      if (!alone) {
        x += 20;
      }
    }
  }
  if (cell.parts.size() <= 1) {
    const std::string t = cell.parts.is_empty() ? "" : cell.parts[0];
    const bool centered = !cell.align_right && t == "...";
    draw_text(ns(t), CGRectMake(x, r.origin.y, CGRectGetMaxX(r) - x, r.size.height), color,
              cell.align_right ? NSTextAlignmentRight : centered ? NSTextAlignmentCenter : NSTextAlignmentLeft);
    return;
  }
  for (size_t i = 0; i < cell.parts.size(); i++) {
    draw_text(ns(cell.parts[i]), CGRectMake(r.origin.x + seg * i, r.origin.y, seg, r.size.height), color,
              cell.align_right ? NSTextAlignmentRight : NSTextAlignmentLeft);
  }
}

- (void)drawRect:(CGRect)rect
{
  if (!shared || !shared->has_cells) {
    [(shared && shared->back ? shared->back : UIColor.systemBackgroundColor) setFill];
    UIRectFill(self.bounds);
    return;
  }
  const SheetShared &s = *shared;
  const blender::ed::sharit::SpreadsheetCells &c = s.cells;
  const CGFloat k = px_per_pt(s, self);
  const CGFloat row_h = s.row_height_px / k, head_h = s.header_height_px / k, index_w = s.index_width_px / k;
  const CGPoint off = self.scroll.contentOffset;
  const CGSize size = self.bounds.size;
  [s.back setFill];
  UIRectFill(self.bounds);

  /* Rows in sight. */
  const int first_visible = MAX(0, int(floor(off.y / row_h)));
  const int last_visible = MIN(c.total_rows - 1, int(ceil((off.y + size.height - head_h) / row_h)));
  for (int row = first_visible; row <= last_visible; row++) {
    const CGFloat y = head_h + row * row_h - off.y;
    if (row % 2 == 1) {
      [s.alt setFill];
      UIRectFill(CGRectMake(0, y, size.width, row_h));
    }
    const int local = row - c.first_row;
    if (local < 0 || local >= int(c.row_labels.size())) {
      continue; /* Not read yet (asked for). */
    }
    CGFloat x = index_w - off.x;
    for (int col = 0; col < c.total_columns; col++) {
      const CGFloat w = c.widths[col] / k;
      if (x + w >= index_w && x <= size.width) {
        draw_cell(c.cells[size_t(local) * size_t(c.total_columns) + size_t(col)], CGRectMake(x, y, w, row_h), s.text);
      }
      x += w;
    }
  }
  /* The index column, pinned left. */
  [s.header setFill];
  UIRectFill(CGRectMake(0, head_h, index_w, size.height - head_h));
  for (int row = first_visible; row <= last_visible; row++) {
    const int local = row - c.first_row;
    if (local < 0 || local >= int(c.row_labels.size())) {
      continue;
    }
    const CGFloat y = head_h + row * row_h - off.y;
    draw_text(ns(c.row_labels[size_t(local)]), CGRectMake(0, y, index_w - 4, row_h), s.text, NSTextAlignmentRight);
  }
  /* The header row, pinned top. */
  [s.header setFill];
  UIRectFill(CGRectMake(0, 0, size.width, head_h));
  CGFloat x = index_w - off.x;
  [s.line setFill];
  for (int col = 0; col < c.total_columns; col++) {
    const CGFloat w = c.widths[col] / k;
    if (x + w >= index_w && x <= size.width) {
      SpreadsheetCell head = c.headers[size_t(col)];
      draw_text(ns(head.text), CGRectMake(x, 0, w, head_h), s.text, NSTextAlignmentCenter);
      UIRectFill(CGRectMake(x + w - 0.5, 0, 1, size.height));
    }
    x += w;
  }
  UIRectFill(CGRectMake(0, head_h - 0.5, size.width, 1));
  UIRectFill(CGRectMake(index_w - 0.5, 0, 1, size.height));
}

@end

@implementation SHSheetView

- (instancetype)initWithShared:(std::shared_ptr<SheetShared>)s
{
  if ((self = [super initWithFrame:CGRectZero])) {
    shared = s;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _resizing_column = -1;
    _scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
    _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scroll.delegate = self;
    _scroll.alwaysBounceVertical = YES;
    [self addSubview:_scroll];
    _grid = [[SHSheetGrid alloc] initWithFrame:self.bounds];
    _grid->shared = s;
    _grid.scroll = _scroll;
    _grid.userInteractionEnabled = NO;
    [_scroll addSubview:_grid];
    UIPanGestureRecognizer *resize = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resize:)];
    resize.delegate = (id<UIGestureRecognizerDelegate>)self;
    [self addGestureRecognizer:resize];
    [_scroll.panGestureRecognizer requireGestureRecognizerToFail:resize];
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
    self.accessibilityLabel = @"Spreadsheet";
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self cellsChanged];
}

/** Content size from Blender's rows and widths; the grid kept over the bounds. */
- (void)cellsChanged
{
  const SheetShared &s = *shared;
  const CGFloat k = px_per_pt(s, self);
  CGFloat w = s.index_width_px / k;
  for (const int px : s.cells.widths) {
    w += px / k;
  }
  const CGFloat h = s.header_height_px / k + s.cells.total_rows * (s.row_height_px / k);
  _scroll.contentSize = CGSizeMake(MAX(w + 12, 1), MAX(h, 1));
  [self pinGrid];
}

- (void)pinGrid
{
  _grid.frame = CGRectMake(_scroll.contentOffset.x, _scroll.contentOffset.y, _scroll.bounds.size.width, _scroll.bounds.size.height);
  [_grid setNeedsDisplay];
  [self askRows];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
  [self pinGrid];
}

/** The rows in sight and a margin asked of Blender when they aren't the ones read. */
- (void)askRows
{
  SheetShared &s = *shared;
  if (!s.has_cells) {
    return;
  }
  const CGFloat k = px_per_pt(s, self);
  const CGFloat row_h = MAX(s.row_height_px / k, 1);
  const int first = MAX(0, int(_scroll.contentOffset.y / row_h));
  const int count = int(_scroll.bounds.size.height / row_h) + 2;
  const int have_first = s.cells.first_row, have_end = have_first + int(s.cells.row_labels.size());
  const int want_end = MIN(first + count, s.cells.total_rows);
  if (s.want_pinned || (first >= have_first && want_end <= have_end)) {
    return;
  }
  const int margin = count * 2;
  s.want_first = MAX(0, first - margin);
  s.want_count = count + 2 * margin;
  blender::ed::sharit::in_region(s.region, [](blender::bContext &, blender::ScrArea &, blender::ARegion &region) {
    ED_region_tag_redraw(&region);
  });
}

/** Which column's header right edge is at `p` (within 11 points), or -1. */
- (NSInteger)headerEdgeAt:(CGPoint)p
{
  const SheetShared &s = *shared;
  const CGFloat k = px_per_pt(s, self);
  if (p.y > s.header_height_px / k + 6) {
    return -1;
  }
  CGFloat x = s.index_width_px / k - _scroll.contentOffset.x;
  for (int col = 0; col < s.cells.total_columns; col++) {
    x += s.cells.widths[col] / k;
    if (fabs(p.x - x) <= 11) {
      return col;
    }
  }
  return -1;
}

- (NSInteger)headerAt:(CGPoint)p
{
  const SheetShared &s = *shared;
  const CGFloat k = px_per_pt(s, self);
  if (p.y > s.header_height_px / k) {
    return -1;
  }
  CGFloat x = s.index_width_px / k - _scroll.contentOffset.x;
  for (int col = 0; col < s.cells.total_columns; col++) {
    const CGFloat w = s.cells.widths[col] / k;
    if (p.x >= x && p.x < x + w) {
      return col;
    }
    x += w;
  }
  return -1;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g
{
  if ([g isKindOfClass:[UIPanGestureRecognizer class]] && g.view == self) {
    return [self headerEdgeAt:[g locationInView:self]] >= 0;
  }
  return YES;
}

/** A column's width as Blender's resize operator writes it (its unit, at least one unit; the
 * table marked as edited by hand). */
- (void)setColumn:(NSInteger)col widthPx:(float)px
{
  blender::ed::sharit::in_region(shared->region, [col, px](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    SpaceSpreadsheet *sspreadsheet = CTX_wm_space_spreadsheet(&C);
    if (sspreadsheet == nullptr) {
      return;
    }
    blender::Vector<SpreadsheetColumn *> columns = blender::ed::sharit::shown_columns(*sspreadsheet);
    if (col < 0 || col >= columns.size()) {
      return;
    }
    const float unit = blender::ed::sharit::width_unit_px();
    columns[col]->width = std::max(unit, px) / unit;
    sspreadsheet->tables[0]->flag |= SPREADSHEET_TABLE_FLAG_MANUALLY_EDITED;
    ED_region_tag_redraw(&region);
  });
}

- (void)resize:(UIPanGestureRecognizer *)g
{
  SheetShared &s = *shared;
  const CGFloat k = px_per_pt(s, self);
  if (g.state == UIGestureRecognizerStateBegan) {
    _resizing_column = [self headerEdgeAt:[g locationInView:self]];
    _resize_start_pt = _resizing_column >= 0 ? s.cells.widths[_resizing_column] / k : 0;
  }
  if (_resizing_column < 0) {
    return;
  }
  const CGFloat w_pt = _resize_start_pt + [g translationInView:self].x;
  [self setColumn:_resizing_column widthPx:float(w_pt * k)];
  if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
    _resizing_column = -1;
  }
}

/** A column moved among the shown ones, as Blender's reorder operator does (`move_index` on the
 * table's columns, the table marked as edited by hand). */
- (void)moveColumn:(NSInteger)col by:(NSInteger)delta
{
  blender::ed::sharit::in_region(shared->region, [col, delta](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    SpaceSpreadsheet *sspreadsheet = CTX_wm_space_spreadsheet(&C);
    if (sspreadsheet == nullptr) {
      return;
    }
    blender::Vector<SpreadsheetColumn *> columns = blender::ed::sharit::shown_columns(*sspreadsheet);
    const int64_t to = col + delta;
    if (col < 0 || col >= columns.size() || to < 0 || to >= columns.size()) {
      return;
    }
    SpreadsheetTable &table = *sspreadsheet->tables[0];
    blender::Span<SpreadsheetColumn *> all(table.columns, table.num_columns);
    const int old_index = int(all.first_index(columns[col]));
    const int new_index = int(all.first_index(columns[to]));
    blender::dna::array::move_index(table.columns, table.num_columns, old_index, new_index);
    table.flag |= SPREADSHEET_TABLE_FLAG_MANUALLY_EDITED;
    ED_region_tag_redraw(&region);
  });
}

/** The cell's text at `p` (empty when none was read there). */
- (std::string)cellTextAt:(CGPoint)p
{
  const SheetShared &s = *shared;
  const CGFloat k = px_per_pt(s, self);
  const CGFloat row_h = s.row_height_px / k;
  const int row = int(floor((p.y - s.header_height_px / k + _scroll.contentOffset.y) / row_h));
  const int local = row - s.cells.first_row;
  if (local < 0 || local >= int(s.cells.row_labels.size())) {
    return "";
  }
  CGFloat x = s.index_width_px / k - _scroll.contentOffset.x;
  for (int col = 0; col < s.cells.total_columns; col++) {
    const CGFloat w = s.cells.widths[col] / k;
    if (p.x >= x && p.x < x + w) {
      return s.cells.cells[size_t(local) * size_t(s.cells.total_columns) + size_t(col)].text;
    }
    x += w;
  }
  return s.cells.row_labels[size_t(local)];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  const NSInteger head = [self headerAt:location];
  __weak SHSheetView *weak_self = self;
  if (head >= 0) {
    const NSInteger n = shared->cells.total_columns;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *) {
      UIAction *left = [UIAction actionWithTitle:@"Move Left" image:[UIImage systemImageNamed:@"arrow.left"] identifier:nil handler:^(UIAction *) { [weak_self moveColumn:head by:-1]; }];
      UIAction *right = [UIAction actionWithTitle:@"Move Right" image:[UIImage systemImageNamed:@"arrow.right"] identifier:nil handler:^(UIAction *) { [weak_self moveColumn:head by:1]; }];
      if (head == 0) {
        left.attributes = UIMenuElementAttributesDisabled;
      }
      if (head == n - 1) {
        right.attributes = UIMenuElementAttributesDisabled;
      }
      return [UIMenu menuWithChildren:@[ left, right ]];
    }];
  }
  const std::string text = [self cellTextAt:location];
  if (text.empty()) {
    return nil;
  }
  NSString *t = ns(text);
  return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *) {
    return [UIMenu menuWithChildren:@[ [UIAction actionWithTitle:@"Copy" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *) {
      [UIPasteboard generalPasteboard].string = t;
    }] ]];
  }];
}

/** VoiceOver: one element a row in sight ("Row <index>", its columns and values). */
- (NSArray *)accessibilityElements
{
  NSMutableArray *elements = [NSMutableArray array];
  const SheetShared &s = *shared;
  if (!s.has_cells) {
    return elements;
  }
  const CGFloat k = px_per_pt(s, self);
  const CGFloat row_h = s.row_height_px / k, head_h = s.header_height_px / k;
  for (size_t local = 0; local < s.cells.row_labels.size(); local++) {
    const int row = s.cells.first_row + int(local);
    const CGFloat y = head_h + row * row_h - _scroll.contentOffset.y;
    if (y + row_h < head_h || y > self.bounds.size.height) {
      continue;
    }
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (int col = 0; col < s.cells.total_columns; col++) {
      [values addObject:[NSString stringWithFormat:@"%@ %@", ns(s.cells.headers[size_t(col)].text),
                                                   ns(s.cells.cells[local * size_t(s.cells.total_columns) + size_t(col)].text)]];
    }
    UIAccessibilityElement *e = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:self];
    e.accessibilityLabel = [NSString stringWithFormat:@"Row %@", ns(s.cells.row_labels[local])];
    e.accessibilityValue = [values componentsJoinedByString:@", "];
    e.accessibilityFrameInContainerSpace = CGRectMake(0, y, self.bounds.size.width, row_h);
    [elements addObject:e];
  }
  return elements;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The data set list
 * \{ */

@interface SHDatasetList : NSObject <UITableViewDataSource, UITableViewDelegate> {
 @public
  std::shared_ptr<blender::ed::sharit::DatasetShared> shared;
}
- (void)activateRow:(NSInteger)row;
- (void)toggleRow:(NSInteger)row;
@end

namespace blender::ed::sharit {
namespace {

/** The tree view rows of the region's blocks, in Blender's order (only the ones it shows), and a
 * stamp of them. A row's count (Blender's suffix) is the text after the separator on its view
 * item button; its icon is its label's. */
uint64_t read_dataset(ARegion &region, std::vector<DatasetRow> &r_rows, std::vector<std::string> &r_titles)
{
  r_rows.clear();
  r_titles.clear();
  uint64_t h = 1469598103934665603ull;
  auto mix = [&](const std::string &s) {
    for (const char c : s) {
      h = (h ^ uint8_t(c)) * 1099511628211ull;
    }
    h = (h ^ 0xff) * 1099511628211ull;
  };
  const ui::AbstractTreeView *last_view = nullptr;
  for (ui::Block &block : region.runtime->uiblocks) {
    const int64_t n = block.buttons_ptrs.size();
    for (int64_t i = 0; i < n; i++) {
      ui::Button &but = *block.buttons_ptrs[i];
      if (but.type != ui::ButtonType::ViewItem) {
        continue;
      }
      auto *item = dynamic_cast<ui::AbstractTreeViewItem *>(static_cast<ui::ButtonViewItem &>(but).view_item);
      if (item == nullptr) {
        continue;
      }
      const ui::AbstractTreeView *view = &item->get_tree_view();
      if (view != last_view) {
        last_view = view;
        r_titles.push_back(view->get_context_menu_title());
        mix(r_titles.back());
      }
      DatasetRow row;
      row.section = int(r_titles.size()) - 1;
      row.label = item->label();
      const size_t sep = but.str.find(UI_SEP_CHAR);
      if (sep != std::string::npos) {
        row.suffix = but.str.substr(sep + 1);
      }
      for (int64_t j = i + 1; j < n; j++) {
        const ui::Button &next = *block.buttons_ptrs[j];
        if (next.type == ui::ButtonType::ViewItem) {
          break;
        }
        if (next.type == ui::ButtonType::Label && next.icon != ICON_NONE) {
          row.icon = icon_name(next.icon);
          row.inactive = (next.flag & ui::BUT_INACTIVE) != 0;
          break;
        }
      }
      row.depth = item->count_parents();
      row.active = item->is_active();
      row.collapsible = item->is_collapsible() && item->get_child() != nullptr;
      row.collapsed = row.collapsible && item->is_collapsed();
      for (ui::AbstractTreeViewItem *p = item; p != nullptr; p = p->get_parent()) {
        row.path.insert(row.path.begin(), std::string(p->label()));
      }
      mix(row.label);
      mix(row.suffix);
      mix(row.icon);
      h = (h ^ uint64_t(row.depth | (row.active << 8) | (row.collapsed << 9) | (row.inactive << 10))) * 1099511628211ull;
      r_rows.push_back(std::move(row));
    }
  }
  return h;
}

/** The region's tree view item at `path` in section `section` (as read), for a tap's action. */
ui::AbstractTreeViewItem *find_item(ARegion &region, const int section, const std::vector<std::string> &path)
{
  const ui::AbstractTreeView *last_view = nullptr;
  int index = -1;
  for (ui::Block &block : region.runtime->uiblocks) {
    for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
      ui::Button *but = but_ptr.get();
      if (but->type != ui::ButtonType::ViewItem) {
        continue;
      }
      auto *item = dynamic_cast<ui::AbstractTreeViewItem *>(static_cast<ui::ButtonViewItem *>(but)->view_item);
      if (item == nullptr) {
        continue;
      }
      if (&item->get_tree_view() != last_view) {
        last_view = &item->get_tree_view();
        index++;
      }
      if (index != section) {
        continue;
      }
      std::vector<std::string> p;
      for (ui::AbstractTreeViewItem *q = item; q != nullptr; q = q->get_parent()) {
        p.insert(p.begin(), std::string(q->label()));
      }
      if (p == path) {
        return item;
      }
    }
  }
  return nullptr;
}

void dataset_dev_requests(const std::shared_ptr<DatasetShared> &shared);

}  // namespace
}  // namespace blender::ed::sharit

using blender::ed::sharit::DatasetRow;

@implementation SHDatasetList

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return NSInteger(shared->section_titles.size());
}

- (std::vector<size_t>)rowsInSection:(NSInteger)section
{
  std::vector<size_t> r;
  for (size_t i = 0; i < shared->rows.size(); i++) {
    if (shared->rows[i].section == section) {
      r.push_back(i);
    }
  }
  return r;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return NSInteger([self rowsInSection:section].size());
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
  return ns(shared->section_titles[size_t(section)]);
}

- (NSInteger)flatIndex:(NSIndexPath *)ip
{
  const std::vector<size_t> rows = [self rowsInSection:ip.section];
  return ip.row < NSInteger(rows.size()) ? NSInteger(rows[size_t(ip.row)]) : -1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"set"];
  if (cell == nil) {
    cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"set"];
  }
  const NSInteger flat = [self flatIndex:indexPath];
  if (flat < 0) {
    return cell;
  }
  const DatasetRow &row = shared->rows[size_t(flat)];
  UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
  content.text = ns(row.label);
  content.secondaryText = ns(row.suffix);
  content.textProperties.color = row.inactive ? [shared->text colorWithAlphaComponent:0.5] : shared->text;
  content.secondaryTextProperties.color = [shared->text colorWithAlphaComponent:0.7];
  content.secondaryTextProperties.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
  if (!row.icon.empty()) {
    content.image = [SKIcons icon:ns(row.icon) size:18];
    content.imageProperties.tintColor = shared->text;
  }
  cell.contentConfiguration = content;
  cell.indentationLevel = row.depth;
  cell.indentationWidth = 16;
  UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listPlainCellConfiguration];
  bg.backgroundColor = row.active ? shared->sel_back : shared->back;
  cell.backgroundConfiguration = bg;
  if (row.collapsible) {
    UIButton *disclosure = [UIButton buttonWithType:UIButtonTypeSystem];
    [disclosure setImage:[UIImage systemImageNamed:row.collapsed ? @"chevron.right" : @"chevron.down"] forState:UIControlStateNormal];
    disclosure.frame = CGRectMake(0, 0, 44, 44);
    disclosure.tag = flat;
    disclosure.accessibilityLabel = row.collapsed ? @"Expand" : @"Collapse";
    [disclosure addTarget:self action:@selector(disclosureTapped:) forControlEvents:UIControlEventTouchUpInside];
    cell.accessoryView = disclosure;
  }
  else {
    cell.accessoryView = nil;
  }
  cell.accessibilityTraits = UIAccessibilityTraitButton | (row.active ? UIAccessibilityTraitSelected : 0);
  return cell;
}

- (void)disclosureTapped:(UIButton *)sender
{
  [self toggleRow:sender.tag];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
  [tableView deselectRowAtIndexPath:indexPath animated:NO];
  [self activateRow:[self flatIndex:indexPath]];
}

/** The row's own activation, as a click on Blender's row does (`activate`: its `on_activate` sets
 * the spreadsheet's data set and tags the editor). */
- (void)activateRow:(NSInteger)flat
{
  if (flat < 0 || flat >= NSInteger(shared->rows.size())) {
    return;
  }
  const DatasetRow row = shared->rows[size_t(flat)];
  blender::ed::sharit::in_region(shared->region, [row](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    if (blender::ui::AbstractTreeViewItem *item = blender::ed::sharit::find_item(region, row.section, row.path)) {
      item->activate(C);
    }
  });
}

- (void)toggleRow:(NSInteger)flat
{
  if (flat < 0 || flat >= NSInteger(shared->rows.size())) {
    return;
  }
  const DatasetRow row = shared->rows[size_t(flat)];
  blender::ed::sharit::in_region(shared->region, [row](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    if (blender::ui::AbstractTreeViewItem *item = blender::ed::sharit::find_item(region, row.section, row.path)) {
      if (item->toggle_collapsed()) {
        item->on_collapse_change(C, item->is_collapsed());
      }
      ED_region_tag_redraw(&region);
    }
  });
}

@end

/** \} */

namespace blender::ed::sharit {

namespace {

void write_answer(NSString *file, NSString *tag, NSString *step, NSString *answer)
{
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:[@(documents_dir().c_str()) stringByAppendingFormat:@"/run/%@", file]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

/** A request in Documents/<name>, "tag|step"; removed once read. */
bool take_request(const char *name, NSString **r_tag, NSString **r_step)
{
  const std::string path = documents_dir() + "/" + name;
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return false;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  req = [req stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  const NSRange bar = [req rangeOfString:@"|"];
  *r_tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  *r_step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  return true;
}

NSDictionary *cell_json(const SpreadsheetCell &cell)
{
  NSMutableArray *parts = [NSMutableArray array];
  for (const std::string &p : cell.parts) {
    [parts addObject:ns(p)];
  }
  return @{@"parts" : parts, @"icon" : ns(icon_name(cell.icon)), @"right" : @(cell.align_right)};
}

NSString *json_string(id obj)
{
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
}

/** Development (`sharit_sheet_log_`): Documents/sharit_sheet_request, answered in
 * run/sharit_sheet_answer.txt. Steps: "want:<first>:<count>" (the rows asked of Blender, as a
 * scroll would; answered once read), "read" (JSON: rows, columns, first row, headers, widths, the
 * rows read: index and cells' parts, icon, alignment), "scroll:<row>", "width:<column>:<px>",
 * "move:<column>:<delta>", "state" (host and view). */
void sheet_dev_requests(const std::shared_ptr<SheetShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_sheet_log_")) {
    return;
  }
  NSString *tag = nil, *step = nil;
  if (!take_request("sharit_sheet_request", &tag, &step)) {
    return;
  }
  SHSheetView *view = (SHSheetView *)shared->view;
  NSString *answer = @"no table";
  if (view != nil) {
    NSArray<NSString *> *f = [step componentsSeparatedByString:@":"];
    if ([f[0] isEqualToString:@"want"] && f.count == 3) {
      shared->want_first = f[1].intValue;
      shared->want_count = f[2].intValue;
      shared->want_pinned = true;
      in_region(shared->region, [](bContext &, ScrArea &, ARegion &region) { ED_region_tag_redraw(&region); });
      answer = @"asked";
    }
    else if ([f[0] isEqualToString:@"unpin"]) {
      /* The view's own scroll range again. */
      shared->want_pinned = false;
      answer = @"unpinned";
    }
    else if ([f[0] isEqualToString:@"read"]) {
      const SpreadsheetCells &c = shared->cells;
      NSMutableArray *headers = [NSMutableArray array], *widths = [NSMutableArray array], *rows = [NSMutableArray array];
      for (const SpreadsheetCell &h : c.headers) {
        [headers addObject:ns(h.text)];
      }
      for (const int w : c.widths) {
        [widths addObject:@(w)];
      }
      for (size_t r = 0; r < c.row_labels.size(); r++) {
        NSMutableArray *cells = [NSMutableArray array];
        for (int col = 0; col < c.total_columns; col++) {
          [cells addObject:cell_json(c.cells[r * size_t(c.total_columns) + size_t(col)])];
        }
        [rows addObject:@{@"index" : ns(c.row_labels[r]), @"cells" : cells}];
      }
      answer = json_string(@{@"total_rows" : @(c.total_rows), @"total_columns" : @(c.total_columns),
                             @"first_row" : @(c.first_row), @"headers" : headers, @"widths" : widths, @"rows" : rows});
    }
    else if ([f[0] isEqualToString:@"scroll"] && f.count == 2) {
      const CGFloat k = px_per_pt(*shared, view);
      const CGFloat y = f[1].intValue * (shared->row_height_px / k);
      [view.scroll setContentOffset:CGPointMake(0, MIN(y, MAX(view.scroll.contentSize.height - view.scroll.bounds.size.height, 0))) animated:NO];
      [view pinGrid];
      answer = [NSString stringWithFormat:@"offset %.1f", view.scroll.contentOffset.y];
    }
    else if ([f[0] isEqualToString:@"width"] && f.count == 3) {
      [view setColumn:f[1].integerValue widthPx:f[2].floatValue];
      answer = @"set";
    }
    else if ([f[0] isEqualToString:@"move"] && f.count == 3) {
      [view moveColumn:f[1].integerValue by:f[2].integerValue];
      answer = @"moved";
    }
    else if ([f[0] isEqualToString:@"state"]) {
      answer = [NSString stringWithFormat:@"view %@ window %d frame %.0fx%.0f", view.superview ? @"shown" : @"detached",
                                          view.window != nil, view.bounds.size.width, view.bounds.size.height];
    }
  }
  write_answer(@"sharit_sheet_answer.txt", tag, step, answer);
}

/** Development (`sharit_sheet_log_`): Documents/sharit_dataset_request, answered in
 * run/sharit_dataset_answer.txt. Steps: "read" (JSON rows), "tap:<row>" (a real touch: the point
 * of the row is hit-tested in the window, and the row tapped only when the hit view is the list's;
 * the answer says which view was hit), "toggle:<row>". */
void dataset_dev_requests(const std::shared_ptr<DatasetShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_sheet_log_")) {
    return;
  }
  NSString *tag = nil, *step = nil;
  if (!take_request("sharit_dataset_request", &tag, &step)) {
    return;
  }
  SHDatasetList *list = shared->delegate;
  UITableView *table = shared->table;
  NSString *answer = @"no list";
  if (list != nil && table != nil) {
    if ([step isEqualToString:@"read"]) {
      NSMutableArray *rows = [NSMutableArray array];
      for (const DatasetRow &r : shared->rows) {
        [rows addObject:@{@"label" : ns(r.label), @"suffix" : ns(r.suffix), @"icon" : ns(r.icon), @"depth" : @(r.depth),
                          @"active" : @(r.active), @"collapsed" : @(r.collapsed), @"inactive" : @(r.inactive),
                          @"section" : ns(shared->section_titles[size_t(r.section)])}];
      }
      answer = json_string(@{@"rows" : rows});
    }
    else if ([step hasPrefix:@"tap:"] || [step hasPrefix:@"toggle:"]) {
      const bool tap = [step hasPrefix:@"tap:"];
      const NSInteger flat = [step substringFromIndex:tap ? 4 : 7].integerValue;
      if (flat >= 0 && flat < NSInteger(shared->rows.size())) {
        const int section = shared->rows[size_t(flat)].section;
        NSInteger in_section = 0;
        for (NSInteger i = 0; i < flat; i++) {
          in_section += shared->rows[size_t(i)].section == section;
        }
        NSIndexPath *ip = [NSIndexPath indexPathForRow:in_section inSection:section];
        [table scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionNone animated:NO];
        [table layoutIfNeeded];
        const CGRect r = [table rectForRowAtIndexPath:ip];
        /* Left of the row's middle (its name, not its count), but inside the row: the list can be
         * narrow at the window's left edge (A8's first try tapped outside the window). */
        const CGPoint mid = CGPointMake(MAX(CGRectGetMinX(r) + 12.0, CGRectGetMidX(r) - 40.0), CGRectGetMidY(r));
        UIView *hit = [table.window hitTest:[table convertPoint:mid toView:nil] withEvent:nil];
        const bool ours = hit != nil && [hit isDescendantOfView:table];
        /* The point in the region's pixels (Blender's: bottom-left origin), to name Blender's own
         * row under the finger (its tree view item button there) and the region's native mark. */
        const CGPoint in_table = [table convertPoint:mid toView:table.superview];
        const CGSize box = table.superview.bounds.size;
        const float2 frac(float(in_table.x / MAX(box.width, 1.0)), float(1.0 - in_table.y / MAX(box.height, 1.0)));
        NSString *hit_name = ours ? @"list" : NSStringFromClass([hit class]);
        if (!ours) {
          /* Trace (A8's second try: something covered the list): the hit view's chain to the window,
           * each with its frame in the window, and where the list and the point are. */
          NSMutableString *chain = [NSMutableString string];
          for (UIView *v = hit; v != nil && chain.length < 600; v = v.superview) {
            const CGRect f = [v convertRect:v.bounds toView:nil];
            [chain appendFormat:@"%@%@(%.0f,%.0f %.0fx%.0f)", chain.length ? @" < " : @"", NSStringFromClass([v class]),
                                f.origin.x, f.origin.y, f.size.width, f.size.height];
          }
          const CGRect tf = [table convertRect:table.bounds toView:nil];
          const CGPoint wp = [table convertPoint:mid toView:nil];
          hit_name = [NSString stringWithFormat:@"%@ [chain %@; list (%.0f,%.0f %.0fx%.0f) hidden %d alpha %.2f; point %.0f,%.0f; window %.0fx%.0f]",
                                                hit ? NSStringFromClass([hit class]) : @"(null)", chain,
                                                tf.origin.x, tf.origin.y, tf.size.width, tf.size.height, int(table.hidden),
                                                table.alpha, wp.x, wp.y, table.window.bounds.size.width, table.window.bounds.size.height];
        }
        std::shared_ptr<DatasetShared> keep = shared;
        const std::string tag_s = tag.UTF8String, step_s = step.UTF8String;
        const DatasetRow row = shared->rows[size_t(flat)];
        in_region(shared->region, [=](bContext &C, ScrArea &, ARegion &region) {
          const int xy[2] = {region.winrct.xmin + int(frac.x * region.winx), region.winrct.ymin + int(frac.y * region.winy)};
          std::string under = "none";
          if (ui::Button *b = ui::view_item_find_mouse_over(&region, xy)) {
            if (auto *item = dynamic_cast<ui::AbstractTreeViewItem *>(static_cast<ui::ButtonViewItem *>(b)->view_item)) {
              under = item->label();
            }
          }
          const bool native = frame_region_native(&region);
          if (ours) {
            if (ui::AbstractTreeViewItem *item = find_item(region, row.section, row.path)) {
              if (tap) {
                item->activate(C);
              }
              else if (item->toggle_collapsed()) {
                item->on_collapse_change(C, item->is_collapsed());
              }
            }
          }
          NSString *a = [NSString stringWithFormat:@"hit %@ %@ row '%@' blender_under '%@' native %d", hit_name,
                                                   ours ? (tap ? @"activated" : @"toggled") : @"not sent", ns(row.label),
                                                   ns(under), int(native)];
          write_answer(@"sharit_dataset_answer.txt", ns(tag_s), ns(step_s), a);
        });
        return; /* Answered on Blender's turn. */
      }
    }
  }
  write_answer(@"sharit_dataset_answer.txt", tag, step, answer);
}

/* -------------------------------------------------------------------- */
/** \name Drawers
 * \{ */

class SheetDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<SheetShared> shared;

  ~SheetDrawer() override
  {
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo & /*info*/) override
  {
    ui::theme::theme_set(SPACE_SPREADSHEET, RGN_TYPE_WINDOW);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    if (!shared || g_drawer == nullptr) {
      return;
    }
    shared->region = &region;
    auto cells = std::make_shared<SpreadsheetCells>();
    spreadsheet_cells_read(&C, *g_drawer, shared->want_first.load(), shared->want_count.load(), *cells);
    const int row_h = g_drawer->row_height, head_h = g_drawer->top_row_height, index_w = g_drawer->left_column_width;
    const int winx = region.winx;
    UIColor *back_c = theme_color(TH_BACK), *alt = theme_color(TH_ROW_ALTERNATE);
    UIColor *header = theme_color(TH_BACK, -10), *text = theme_color(TH_TEXT), *line = theme_color(TH_BACK, -25);
    std::shared_ptr<SheetShared> keep = shared;
    ARegion *key = const_cast<ARegion *>(&region);
    dispatch_async(dispatch_get_main_queue(), ^{
      keep->cells = std::move(*cells);
      keep->row_height_px = row_h;
      keep->header_height_px = head_h;
      keep->index_width_px = index_w;
      keep->winx = winx;
      keep->has_cells = true;
      keep->back = back_c;
      keep->alt = alt;
      keep->header = header;
      keep->text = text;
      keep->line = line;
      if (keep->view == nil) {
        SHSheetView *view = [[SHSheetView alloc] initWithShared:keep];
        keep->view = view;
        canvas::overlay_view_add(*key, (__bridge void *)view);
      }
      SHSheetView *view = (SHSheetView *)keep->view;
      if (view.superview != nil) {
        view.frame = view.superview.bounds;
      }
      view.backgroundColor = back_c;
      [view cellsChanged];
      sheet_dev_requests(keep);
    });
  }
};

class DatasetDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<DatasetShared> shared;

  ~DatasetDrawer() override
  {
    UIView *view = shared ? shared->table : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  void draw(const bContext & /*C*/, const ARegion &region, const canvas::DrawInfo & /*info*/) override
  {
    ui::theme::theme_set(SPACE_SPREADSHEET, RGN_TYPE_TOOLS);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    if (!shared) {
      return;
    }
    shared->region = &region;
    auto rows = std::make_shared<std::vector<DatasetRow>>();
    auto titles = std::make_shared<std::vector<std::string>>();
    const uint64_t stamp = read_dataset(*const_cast<ARegion *>(&region), *rows, *titles);
    std::shared_ptr<DatasetShared> keep = shared;
    if (shared->has_stamp && stamp == shared->stamp && shared->table != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        dataset_dev_requests(keep);
      });
      return;
    }
    shared->has_stamp = true;
    shared->stamp = stamp;
    UIColor *back_c = theme_color(TH_BACK), *text = theme_color(TH_TEXT), *sel = theme_color(TH_SELECT_HIGHLIGHT);
    ARegion *key = const_cast<ARegion *>(&region);
    dispatch_async(dispatch_get_main_queue(), ^{
      keep->rows = std::move(*rows);
      keep->section_titles = std::move(*titles);
      keep->back = back_c;
      keep->text = text;
      keep->sel_back = sel;
      if (keep->table == nil) {
        UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
        table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        table.rowHeight = 44.0;
        table.accessibilityLabel = @"Data Sets";
        SHDatasetList *list = [[SHDatasetList alloc] init];
        list->shared = keep;
        table.dataSource = list;
        table.delegate = list;
        keep->delegate = list;
        keep->table = table;
        canvas::overlay_view_add(*key, (__bridge void *)table);
        /* The host attaches it on the next turn (`overlay_view_add`): its frame set once it has its
         * superview, which then sizes it (A8's third try, 11-27: it stayed 0x0 until the rows
         * changed, so taps went past it). Queued after the host's attach. */
        dispatch_async(dispatch_get_main_queue(), ^{
          if (table.superview != nil) {
            table.frame = table.superview.bounds;
          }
        });
      }
      UITableView *table = keep->table;
      if (table.superview != nil) {
        table.frame = table.superview.bounds;
      }
      table.backgroundColor = back_c;
      [table reloadData];
      dataset_dev_requests(keep);
    });
  }
};

std::unique_ptr<canvas::CanvasClient> make_sheet_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Spreadsheet";
  auto drawer = std::make_unique<SheetDrawer>();
  drawer->shared = std::make_shared<SheetShared>();
  client->drawer = std::move(drawer);
  return client;
}

std::unique_ptr<canvas::CanvasClient> make_dataset_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Data Sets";
  auto drawer = std::make_unique<DatasetDrawer>();
  drawer->shared = std::make_shared<DatasetShared>();
  client->drawer = std::move(drawer);
  return client;
}

bool sheet_on(const bContext *C)
{
  return C != nullptr && CTX_wm_space_spreadsheet(C) != nullptr && SHARIT_DEV_SWITCH("sharit_sheet_") &&
         U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
}

/** Development, with the switch off (the checks' reference): Blender's own drawn cells, read from
 * the main region's blocks as Blender drew them (`draw_top_row_content`, `draw_left_column_content`,
 * `draw_cell_contents`): each row's index and, per column (by its header's x range), its buttons'
 * text left to right. Documents/sharit_sheet_blender_request, answered in
 * run/sharit_sheet_blender.txt. */
void blender_cells_request(const ARegion *region_ptr)
{
  if (!SHARIT_DEV_SWITCH("sharit_sheet_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_sheet_blender_request";
  if (![[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())]) {
    return;
  }
  next_turn([region_ptr](bContext * /*C*/) {
    NSString *tag = nil, *step = nil;
    if (!take_request("sharit_sheet_blender_request", &tag, &step)) {
      return;
    }
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area)) {
      write_answer(@"sharit_sheet_blender.txt", tag, step, @"no region");
      return;
    }
    const ARegion &region = *region_ptr;
    struct Head {
      float x0, x1;
      std::string name;
    };
    std::vector<Head> heads;
    std::vector<std::pair<float, std::string>> labels; /* Row ymin, index. */
    std::vector<const ui::Button *> content;
    for (const ui::Block &block : region.runtime->uiblocks) {
      for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
        const ui::Button *but = but_ptr.get();
        if (block.name == "draw_top_row_content") {
          heads.push_back({but->rect.xmin, but->rect.xmax, but->str});
        }
        else if (block.name == "draw_left_column_content") {
          labels.emplace_back(but->rect.ymin, but->str);
        }
        else if (block.name == "draw_cell_contents") {
          content.push_back(but);
        }
      }
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (const auto &[ymin, index] : labels) {
      NSMutableDictionary *cells = [NSMutableDictionary dictionary];
      for (const Head &h : heads) {
        std::vector<const ui::Button *> in;
        for (const ui::Button *b : content) {
          const float mid = (b->rect.xmin + b->rect.xmax) / 2;
          if (fabsf(b->rect.ymin - ymin) < 0.5f && mid >= h.x0 && mid <= h.x1 + 4) {
            in.push_back(b);
          }
        }
        std::sort(in.begin(), in.end(), [](const ui::Button *a, const ui::Button *b) { return a->rect.xmin < b->rect.xmin; });
        NSMutableArray *parts = [NSMutableArray array];
        int icon = ICON_NONE;
        bool right = false;
        for (const ui::Button *b : in) {
          [parts addObject:ns(b->str)];
          if (icon == ICON_NONE) {
            icon = b->icon;
          }
          right |= (b->drawflag & ui::BUT_TEXT_RIGHT) != 0;
        }
        cells[ns(h.name)] = @{@"parts" : parts, @"icon" : ns(icon_name(icon)), @"right" : @(right)};
      }
      [rows addObject:@{@"index" : ns(index), @"cells" : cells}];
    }
    NSMutableArray *names = [NSMutableArray array];
    for (const Head &h : heads) {
      [names addObject:ns(h.name)];
    }
    write_answer(@"sharit_sheet_blender.txt", tag, step, json_string(@{@"headers" : names, @"rows" : rows}));
  });
}

/** \} */

}  // namespace

bool spreadsheet_region_native(const bContext *C, ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  if (sheet_on(C)) {
    return true;
  }
  /* Off: a host left from before is removed (the region is Blender's again). */
  if (region->runtime && region->runtime->visible) {
    canvas::region_draw(*C, *region, false, make_sheet_client);
  }
  blender_cells_request(region);
  return false;
}

bool spreadsheet_region_draw(const bContext *C,
                             ARegion *region,
                             const ed::spreadsheet::SpreadsheetDrawer &drawer)
{
  g_drawer = &drawer;
  const bool drawn = canvas::region_draw(*C, *region, true, make_sheet_client);
  g_drawer = nullptr;
  return drawn;
}

void spreadsheet_dataset_native(const bContext *C, ARegion *region)
{
  if (C == nullptr || region == nullptr) {
    return;
  }
  /* Blender's panels are built and drawn; with the list on, the host's canvas covers them and the
   * region is native (touches go to the list only). */
  canvas::region_draw(*C, *region, sheet_on(C), make_dataset_client);
}

}  // namespace blender::ed::sharit

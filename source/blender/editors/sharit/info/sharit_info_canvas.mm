/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Info editor (A7): the Info region on the shared canvas host, its content the
 * theme's ground, and over it a native list of Blender's reports (the window manager's report
 * list, as Blender's Info draws it): one row a report, its type as a symbol in the theme's colour
 * for that type, its whole message (operator logs are several lines), the selected rows in the
 * theme's selection colours. Blender stays the source of truth: a tap is Blender's own pick
 * (`INFO_OT_select_pick`; Shift extends), a long press opens Blender's actions on the selection
 * (Copy, Delete, Select All: `INFO_OT_report_copy`, `_report_delete`, `_select_all`), and the
 * list follows Blender's reports (new ones scroll into sight, as Blender keeps the newest in view).
 * Development switch `sharit_info_` (off by default), Touch only; `sharit_info_log_` for the checks.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "BKE_context.hh"
#include "BKE_report.hh"

#include "BLI_listbase_iterator.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_screen.hh"
#include "ED_select_utils.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_info.hh"

#include "GPU_framebuffer.hh"

#include "RNA_access.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"

#include "WM_api.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn, documents_dir. */
#include "../node/sharit_node_intern.hh" /* find_region. */
#include "info_intern.hh" /* info_report_mask. */


using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit {

/** One report as the list shows it. `index`: its place in Blender's list (the pick's index). */
struct InfoRow {
  int index = 0;
  int type = 0;
  bool selected = false;
  std::string message;
};

/** What the region's drawer and the list share. */
struct InfoShared {
  __strong UITableView *table = nil;
  __strong id delegate = nil;
  const ARegion *region = nullptr;
  std::vector<InfoRow> rows;
  uint64_t shown_stamp = 0;
  bool has_stamp = false;
  /* The theme's colours, as UIColors (set with the rows). */
  __strong UIColor *back = nil, *text = nil, *sel_back = nil, *sel_text = nil;
  __strong NSDictionary<NSNumber *, UIColor *> *type_colors = nil;
};

namespace {

void in_region(const ARegion *region_ptr, std::function<void(bContext &)> fn)
{
  next_turn([region_ptr, fn](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_INFO) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, const_cast<ARegion *>(region_ptr));
    fn(*C);
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** Runs one of Blender's Info operators (its properties set by `props`). */
void run_op(bContext &C, const char *idname, std::function<void(PointerRNA &)> props = nullptr)
{
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (ot == nullptr) {
    return;
  }
  PointerRNA ptr = WM_operator_properties_create_ptr(ot);
  if (props) {
    props(ptr);
  }
  WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
  WM_operator_properties_free(&ptr);
}

/** The SF Symbol for a report type (Blender's `icon_from_report_type`, the same kinds). */
NSString *type_symbol(const int type)
{
  if (type & RPT_ERROR_ALL) {
    return @"xmark.octagon.fill";
  }
  if (type & RPT_WARNING_ALL) {
    return @"exclamationmark.triangle.fill";
  }
  if (type & RPT_INFO_ALL) {
    return @"info.circle.fill";
  }
  if (type & RPT_DEBUG_ALL) {
    return @"ladybug.fill";
  }
  if (type & RPT_PROPERTY) {
    return @"slider.horizontal.3";
  }
  if (type & RPT_OPERATOR) {
    return @"checkmark";
  }
  return @"info.circle.fill";
}

/** The theme's colour id for a report type (Blender's `icon_colorid_from_report_type`). */
int type_color_id(const int type)
{
  if (type & RPT_ERROR_ALL) {
    return TH_ERROR;
  }
  if (type & RPT_WARNING_ALL) {
    return TH_WARNING;
  }
  if (type & RPT_INFO_ALL) {
    return TH_INFO;
  }
  if (type & RPT_DEBUG_ALL) {
    return TH_INFO_DEBUG;
  }
  if (type & RPT_PROPERTY) {
    return TH_INFO_PROPERTY;
  }
  if (type & RPT_OPERATOR) {
    return TH_INFO_OPERATOR;
  }
  return TH_WARNING;
}

UIColor *theme_color(const int id)
{
  uchar rgb[3];
  ui::theme::get_color_3ubv(id, rgb);
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

/** Blender's reports as rows, filtered by Blender's own `info_report_mask` (the kinds the Info
 * editor shows; in 5.3 it shows all, whatever the header's filters say), and a stamp: the count,
 * each report's identity and its selection. `index` is the report's place in Blender's whole list
 * (the pick's index). */
uint64_t read_reports(const SpaceInfo *sinfo, const ReportList *reports, std::vector<InfoRow> &r_rows)
{
  r_rows.clear();
  uint64_t h = 1469598103934665603ull;
  if (reports == nullptr) {
    return h;
  }
  const int mask = info_report_mask(sinfo);
  int index = 0;
  for (const Report &report : reports->list) {
    const int this_index = index++;
    if (!(report.type & mask)) {
      continue;
    }
    InfoRow row;
    row.index = this_index;
    row.type = report.type;
    row.selected = (report.flag & SELECT) != 0;
    row.message = report.message ? report.message : "";
    r_rows.push_back(std::move(row));
    h = (h ^ uint64_t(report.session_uid)) * 1099511628211ull;
    h = (h ^ uint64_t(row.selected)) * 1099511628211ull;
  }
  return h ^ uint64_t(index) ^ (uint64_t(mask) << 40);
}

void dev_requests(const std::shared_ptr<InfoShared> &shared);

}  // namespace

}  // namespace blender::ed::sharit

/* -------------------------------------------------------------------- */
/** \name The list
 * \{ */

@interface SHInfoList : NSObject <UITableViewDataSource, UITableViewDelegate> {
 @public
  std::shared_ptr<blender::ed::sharit::InfoShared> shared;
}
@end

@implementation SHInfoList

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return NSInteger(shared->rows.size());
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"report"];
  if (cell == nil) {
    cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"report"];
  }
  const blender::ed::sharit::InfoRow &row = shared->rows[size_t(indexPath.row)];
  UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
  content.text = @(row.message.c_str()) ?: @"";
  content.textProperties.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
  content.textProperties.numberOfLines = 0;
  content.textProperties.color = row.selected ? shared->sel_text : shared->text;
  content.image = [UIImage systemImageNamed:blender::ed::sharit::type_symbol(row.type)];
  content.imageProperties.tintColor = shared->type_colors[@(blender::ed::sharit::type_color_id(row.type))];
  cell.contentConfiguration = content;
  UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listPlainCellConfiguration];
  bg.backgroundColor = row.selected ? shared->sel_back : shared->back;
  cell.backgroundConfiguration = bg;
  cell.accessibilityValue = row.selected ? @"selected" : nil;
  return cell;
}

/** A tap: Blender's own pick of that report (Shift extends, from a hardware keyboard). */
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
  [tableView deselectRowAtIndexPath:indexPath animated:NO];
  const int index = shared->rows[size_t(indexPath.row)].index;
  [self pick:index extend:NO];
}

- (void)pick:(int)index extend:(BOOL)extend
{
  blender::ed::sharit::in_region(shared->region, [index, extend](blender::bContext &C) {
    blender::ed::sharit::run_op(C, "INFO_OT_select_pick", [index, extend](blender::PointerRNA &ptr) {
      RNA_int_set(&ptr, "report_index", index);
      RNA_boolean_set(&ptr, "extend", extend);
    });
  });
}

- (void)runOp:(const char *)idname
{
  const std::string op = idname;
  blender::ed::sharit::in_region(shared->region, [op](blender::bContext &C) {
    if (op == "INFO_OT_select_all") {
      blender::ed::sharit::run_op(C, op.c_str(), [](blender::PointerRNA &ptr) { RNA_enum_set(&ptr, "action", SEL_SELECT); });
    }
    else {
      blender::ed::sharit::run_op(C, op.c_str());
    }
  });
}

/** A long press: Blender's actions on the selection (the pressed row selected first, as a right
 * click does in Blender's list). */
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point
{
  const blender::ed::sharit::InfoRow row = shared->rows[size_t(indexPath.row)];
  if (!row.selected) {
    [self pick:row.index extend:NO];
  }
  __weak SHInfoList *weak_self = self;
  return [UIContextMenuConfiguration
      configurationWithIdentifier:nil
                  previewProvider:nil
                   actionProvider:^UIMenu *(NSArray<UIMenuElement *> *) {
                     UIAction *copy = [UIAction actionWithTitle:@"Copy"
                                                          image:[UIImage systemImageNamed:@"doc.on.doc"]
                                                     identifier:nil
                                                        handler:^(UIAction *) { [weak_self runOp:"INFO_OT_report_copy"]; }];
                     UIAction *del = [UIAction actionWithTitle:@"Delete"
                                                         image:[UIImage systemImageNamed:@"trash"]
                                                    identifier:nil
                                                       handler:^(UIAction *) { [weak_self runOp:"INFO_OT_report_delete"]; }];
                     del.attributes = UIMenuElementAttributesDestructive;
                     UIAction *all = [UIAction actionWithTitle:@"Select All"
                                                         image:[UIImage systemImageNamed:@"checkmark.circle"]
                                                    identifier:nil
                                                       handler:^(UIAction *) { [weak_self runOp:"INFO_OT_select_all"]; }];
                     return [UIMenu menuWithChildren:@[ copy, all, del ]];
                   }];
}

@end

/** \} */

namespace blender::ed::sharit {

namespace {

/** Development (`sharit_info_log_`; the device checks): a request in Documents/sharit_info_request,
 * "tag|step", answered in run/sharit_info_answer.txt. Steps: "tap:<row>", "menu:<copy|delete|all>"
 * (as the long press's actions), "read" (the rows: count, selected rows, the last message). */
void dev_requests(const std::shared_ptr<InfoShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_info_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_info_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  SHInfoList *list = shared->delegate;
  NSString *answer = @"no list";
  if (list != nil && shared->table != nil) {
    if ([step hasPrefix:@"tap:"]) {
      const NSInteger row = [step substringFromIndex:4].integerValue;
      if (row >= 0 && row < NSInteger(shared->rows.size())) {
        [list tableView:shared->table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
        answer = @"tapped";
      }
    }
    else if ([step hasPrefix:@"menu:"]) {
      NSString *which = [step substringFromIndex:5];
      [list runOp:[which isEqualToString:@"copy"] ? "INFO_OT_report_copy" :
                  [which isEqualToString:@"delete"] ? "INFO_OT_report_delete" : "INFO_OT_select_all"];
      answer = @"ran";
    }
    else if ([step isEqualToString:@"clip_save"]) {
      /* The checks' clipboard put back exactly: every item with its types, not only its text. */
      objc_setAssociatedObject(shared->table, "sh_clip", [UIPasteboard generalPasteboard].items, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      answer = [NSString stringWithFormat:@"saved %lu items", (unsigned long)[UIPasteboard generalPasteboard].items.count];
    }
    else if ([step isEqualToString:@"clip_restore"]) {
      NSArray *items = objc_getAssociatedObject(shared->table, "sh_clip");
      [UIPasteboard generalPasteboard].items = items ?: @[];
      NSArray *now = [UIPasteboard generalPasteboard].items;
      BOOL same = now.count == items.count;
      for (NSUInteger i = 0; same && i < now.count; i++) {
        same = [[NSSet setWithArray:[now[i] allKeys]] isEqualToSet:[NSSet setWithArray:[items[i] allKeys]]];
      }
      answer = [NSString stringWithFormat:@"restored %lu items, types %@", (unsigned long)now.count, same ? @"same" : @"DIFFER"];
    }
    else if ([step hasPrefix:@"read"]) {
      NSMutableString *sel = [NSMutableString string];
      for (const InfoRow &row : shared->rows) {
        if (row.selected) {
          [sel appendFormat:@"%d,", row.index];
        }
      }
      NSString *last = shared->rows.empty() ? @"" : (@(shared->rows.back().message.c_str()) ?: @"");
      answer = [NSString stringWithFormat:@"rows %d selected %@ visible_rows %ld last '%@'",
                                          int(shared->rows.size()), sel,
                                          (long)shared->table.indexPathsForVisibleRows.count, last];
    }
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:@((documents_dir() + "/run/sharit_info_answer.txt").c_str())
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

class InfoDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<InfoShared> shared;

  ~InfoDrawer() override
  {
    UIView *view = shared ? shared->table : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  /** The theme's ground; the list given Blender's reports when they changed (a new report, a
   * deletion, the selection). */
  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo & /*info*/) override
  {
    ui::theme::theme_set(SPACE_INFO, RGN_TYPE_WINDOW);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    if (!shared) {
      return;
    }
    shared->region = &region;
    auto rows = std::make_shared<std::vector<InfoRow>>();
    const uint64_t stamp = read_reports(CTX_wm_space_info(&C), CTX_wm_reports(&C), *rows);
    std::shared_ptr<InfoShared> keep = shared;
    if (shared->has_stamp && stamp == shared->shown_stamp && shared->table != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        dev_requests(keep);
      });
      return;
    }
    const bool grew = rows->size() > shared->rows.size();
    shared->has_stamp = true;
    shared->shown_stamp = stamp;
    UIColor *back_c = theme_color(TH_BACK), *text_c = theme_color(TH_TEXT);
    UIColor *sel_back = theme_color(TH_INFO_SELECTED), *sel_text = theme_color(TH_INFO_SELECTED_TEXT);
    NSMutableDictionary<NSNumber *, UIColor *> *types = [NSMutableDictionary dictionary];
    for (const int id : {TH_ERROR, TH_WARNING, TH_INFO, TH_INFO_DEBUG, TH_INFO_PROPERTY, TH_INFO_OPERATOR}) {
      types[@(id)] = theme_color(id);
    }
    ARegion *key = const_cast<ARegion *>(&region);
    dispatch_async(dispatch_get_main_queue(), ^{
      keep->rows = std::move(*rows);
      keep->back = back_c;
      keep->text = text_c;
      keep->sel_back = sel_back;
      keep->sel_text = sel_text;
      keep->type_colors = types;
      if (keep->table == nil) {
        UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
        table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        table.rowHeight = UITableViewAutomaticDimension;
        table.estimatedRowHeight = 44.0;
        table.separatorStyle = UITableViewCellSeparatorStyleNone;
        table.accessibilityLabel = @"Info";
        SHInfoList *list = [[SHInfoList alloc] init];
        list->shared = keep;
        table.dataSource = list;
        table.delegate = list;
        keep->delegate = list;
        keep->table = table;
        canvas::overlay_view_add(*key, (__bridge void *)table);
      }
      UITableView *table = keep->table;
      if (table.superview != nil) {
        table.frame = table.superview.bounds;
      }
      table.backgroundColor = back_c;
      [table reloadData];
      if (grew && !keep->rows.empty()) {
        /* New reports come into sight, as Blender keeps the newest in view. */
        [table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:NSInteger(keep->rows.size()) - 1 inSection:0]
                     atScrollPosition:UITableViewScrollPositionBottom
                             animated:NO];
      }
      dev_requests(keep);
    });
  }
};

std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Info";
  auto drawer = std::make_unique<InfoDrawer>();
  drawer->shared = std::make_shared<InfoShared>();
  client->drawer = std::move(drawer);
  /* (No adapter or gestures: the list takes its own touches, scroll included.) */
  return client;
}

}  // namespace

bool info_region_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  const bool on = CTX_wm_space_info(C) != nullptr && SHARIT_DEV_SWITCH("sharit_info_") &&
                  U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
  static bool hosted = false;
  if (on) {
    hosted = true;
    return true;
  }
  if (hosted) {
    hosted = false;
    canvas::region_draw(*C, *const_cast<ARegion *>(region), false, make_client);
  }
  return false;
}

bool info_region_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_client);
}

}  // namespace blender::ed::sharit

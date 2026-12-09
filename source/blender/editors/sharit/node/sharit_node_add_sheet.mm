/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node editors (C2): the Add sheet, the native node canvas's Add (the header's Add
 * button, a long press on empty canvas). Its contents are Blender's own Add menu for the tree
 * (`NODE_MT_add` and its submenus, add-ons' entries included, in Blender's order), read as
 * Blender's menu search reads menus: drawn into a block that is never in a region's list nor
 * drawn, freed in the same call. A tap on an entry runs the entry's own operator with the editor's
 * cursor at the view's middle (Blender's node add places a node at the cursor); an entry dragged
 * out of the sheet and dropped on the node canvas runs it with the cursor where the finger lifted;
 * a drop anywhere else adds nothing. Blender's own Add menu (Shift A, the menus Blender draws)
 * stays as it is.
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "MEM_guardedalloc.h"

#include "BKE_context.hh"
#include "BKE_idprop.hh"
#include "BKE_node.hh"
#include "BKE_screen.hh"

#include "BLI_listbase_iterator.hh"
#include "BLI_memory_utils.hh"

#include "BLT_translation.hh"

#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_node.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"

#include "UI_interface.hh"
#include "UI_interface_layout.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_door.hh"
#include "../sharit_internal.hh" /* documents_dir. */
#include "sharit_node_intern.hh"

#import "SKItems.h"


using namespace blender;

namespace blender::ed::sharit {

/** One row of a menu as Blender draws it. */
struct AddEntry {
  enum class Kind { Operator, Submenu, Header, Separator } kind = Kind::Operator;
  std::string label;
  std::string icon;
  /* An operator entry: its type, its properties and the context Blender's menu gave it. */
  std::string idname;
  /* (A copy of the menu's property group: the sheet's own, never Blender's.) */
  std::shared_ptr<IDProperty> props;
  std::shared_ptr<bContextStore> context;
  /* A submenu: its menu type. */
  std::string menu;
};

struct AddMenu {
  std::string title;
  std::vector<AddEntry> entries;
};

struct AddSheetData {
  std::map<std::string, AddMenu> menus; /* By menu type idname; the root is "NODE_MT_add". */
  /* The node editor's main region the sheet adds to, by its place (F2: never its address). */
  keys::Place place;
  int win_sizex = 0, win_sizey = 0;
  rcti region_rect = {};                 /* Its place in Blender's window (pixels). */
};

namespace {

NSString *ns(const std::string &s)
{
  return @(s.c_str()) ?: @"";
}

std::string icon_name(const int icon)
{
  const char *name = nullptr;
  if (icon != ICON_NONE && RNA_enum_identifier(rna_enum_icon_items, icon, &name) && name) {
    return name;
  }
  return "";
}

/** A button's text as a menu shows it: its label without the shortcut after the separator. */
std::string menu_text(const ui::Button &but)
{
  std::string s = but.drawstr.empty() ? but.str : but.drawstr;
  const size_t sep = s.find(UI_SEP_CHAR);
  if (sep != std::string::npos) {
    s = s.substr(0, sep);
  }
  return s;
}

/** Blender's menu `idname` drawn as Blender's menu search draws menus (`menutype_draw` into a
 * menu layout), into a block that is not the region's (never in its list, never drawn) and freed
 * before returning; its rows read, its submenus read in turn (each once). */
void read_menu(bContext &C,
               const std::string &idname,
               const bContextStore *context,
               const std::string &title,
               AddSheetData &r,
               std::set<std::string> &seen,
               const int depth)
{
  MenuType *mt = WM_menutype_find(idname.c_str(), false);
  if (mt == nullptr || depth > 8 || !seen.insert(idname).second) {
    return;
  }
  const bContextStore *prev_store = CTX_store_get(&C);
  if (context) {
    CTX_store_set(&C, context);
  }
  if (!WM_menutype_poll(&C, mt)) {
    CTX_store_set(&C, prev_store);
    return;
  }
  ui::Block *block = ui::block_begin(
      &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, "sharit_node_add_sheet", ui::EmbossType::Emboss);
  BLI_SCOPED_DEFER([&]() { ui::block_free(&C, block); });
  ui::Layout &layout = ui::block_layout(block,
                                        ui::LayoutDirection::Vertical,
                                        ui::LayoutType::Menu,
                                        0,
                                        0,
                                        200,
                                        0,
                                        UI_MENU_PADDING,
                                        ui::style_get_dpi());
  if (context) {
    layout.context_copy(context);
  }
  layout.operator_context_set(wm::OpCallContext::InvokeRegionWin);
  ui::menutype_draw(&C, mt, &layout);
  ui::block_end(&C, block);
  CTX_store_set(&C, prev_store);

  AddMenu menu;
  menu.title = title;
  std::vector<std::pair<std::string, std::shared_ptr<bContextStore>>> submenus;
  for (const std::unique_ptr<ui::Button> &but_ptr : block->buttons_ptrs) {
    ui::Button &but = *but_ptr;
    AddEntry e;
    if (ELEM(but.type, ui::ButtonType::Sepr, ui::ButtonType::SeprLine)) {
      if (!menu.entries.empty() && menu.entries.back().kind != AddEntry::Kind::Separator) {
        e.kind = AddEntry::Kind::Separator;
        menu.entries.push_back(std::move(e));
      }
      continue;
    }
    if (but.type == ui::ButtonType::Label) {
      e.kind = AddEntry::Kind::Header;
      e.label = menu_text(but);
      if (!e.label.empty()) {
        menu.entries.push_back(std::move(e));
      }
      continue;
    }
    if (but.optype != nullptr) {
      if (STREQ(but.optype->idname, "WM_OT_search_single_menu")) {
        continue;
      }
      e.kind = AddEntry::Kind::Operator;
      e.label = menu_text(but);
      if (e.label.empty()) {
        e.label = WM_operatortype_name(but.optype, but.opptr);
      }
      e.icon = icon_name(but.icon);
      e.idname = but.optype->idname;
      if (but.opptr && but.opptr->data) {
        /* The menu's properties, copied (the block frees its own with it). */
        e.props = std::shared_ptr<IDProperty>(
            IDP_CopyProperty(static_cast<const IDProperty *>(but.opptr->data)),
            [](IDProperty *p) { IDP_FreeProperty(p); });
      }
      if (but.context) {
        e.context = std::shared_ptr<bContextStore>(MEM_new<bContextStore>(__func__, *but.context),
                                                   [](bContextStore *s) { MEM_delete(s); });
      }
      menu.entries.push_back(std::move(e));
      continue;
    }
    if (MenuType *sub = ui::button_menutype_get(&but)) {
      e.kind = AddEntry::Kind::Submenu;
      e.label = menu_text(but);
      if (e.label.empty()) {
        e.label = CTX_IFACE_(sub->translation_context, sub->label);
      }
      e.icon = icon_name(but.icon);
      e.menu = sub->idname;
      std::shared_ptr<bContextStore> store;
      if (but.context) {
        store = std::shared_ptr<bContextStore>(MEM_new<bContextStore>(__func__, *but.context),
                                               [](bContextStore *s) { MEM_delete(s); });
      }
      submenus.emplace_back(e.menu + "|" + e.label, store);
      menu.entries.push_back(std::move(e));
    }
  }
  if (!menu.entries.empty() && menu.entries.back().kind == AddEntry::Kind::Separator) {
    menu.entries.pop_back();
  }
  r.menus[idname] = std::move(menu);
  for (const auto &[key, store] : submenus) {
    const size_t bar = key.find('|');
    read_menu(C, key.substr(0, bar), store.get(), key.substr(bar + 1), r, seen, depth + 1);
  }
}

/** Runs an entry in the node editor's region, the editor's cursor at `region_px` first (Blender's
 * node add places the node there, as its invoke would from the mouse): the entry's own operator,
 * properties and context, without the transform its invoke starts (`use_transform` off). */
void run_entry(bContext &C, ScrArea &area, ARegion &region, const AddEntry &entry, const float2 region_px)
{
  SpaceNode *snode = CTX_wm_space_node(&C);
  UNUSED_VARS(area);
  wmOperatorType *ot = WM_operatortype_find(entry.idname.c_str(), false);
  if (snode == nullptr || ot == nullptr) {
    return;
  }
  float cursor[2];
  ui::view2d_region_to_view(&region.v2d, region_px.x, region_px.y, &cursor[0], &cursor[1]);
  cursor[0] /= UI_SCALE_FAC;
  cursor[1] /= UI_SCALE_FAC;
  ED_node_cursor_location_set(snode, cursor);
  /* The menu's properties (the node's `type` for node.add_node), merged whole into the operator's
   * own group (a new pointer has none until it is asked for: copying into it did nothing and
   * Blender's add ran without its type, C2's first try, 11-26), with `use_transform` off. The
   * door makes and frees the settings. */
  auto fill = [&](PointerRNA &ptr) {
    IDProperty *group = RNA_struct_idprops(&ptr, true);
    if (group == nullptr) {
      return;
    }
    if (entry.props) {
      IDP_MergeGroup(group, entry.props.get(), true);
    }
    if (RNA_struct_find_property(&ptr, "use_transform")) {
      IDP_ReplaceInGroup(group, bke::idprop::create_bool("use_transform", false).release());
    }
  };
  const bContextStore *prev_store = CTX_store_get(&C);
  if (entry.context) {
    CTX_store_set(&C, entry.context.get());
  }
  if (ot->exec != nullptr) {
    door::operator_call(&C, ot, wm::OpCallContext::ExecRegionWin, fill);
  }
  else {
    /* An invoke-only entry: invoked with the window's pointer at the place, as Blender's menu
     * click would have it there (restored after). */
    wmWindow *win = CTX_wm_window(&C);
    int2 xy_prev(win->runtime->eventstate->xy[0], win->runtime->eventstate->xy[1]);
    win->runtime->eventstate->xy[0] = region.winrct.xmin + int(region_px.x);
    win->runtime->eventstate->xy[1] = region.winrct.ymin + int(region_px.y);
    door::operator_call(&C, ot, wm::OpCallContext::InvokeRegionWin, fill);
    win->runtime->eventstate->xy[0] = xy_prev.x;
    win->runtime->eventstate->xy[1] = xy_prev.y;
  }
  CTX_store_set(&C, prev_store);
  ED_region_tag_redraw(&region);
}

/** Runs `fn` in the node editor's region found by its place, through the door (on the next
 * tick; dropped when the region is gone or holds another editor). */
void in_node_region(const keys::Place &place,
                    std::function<void(bContext &, ScrArea &, ARegion &)> fn)
{
  door::run(door::Where::at(place), [fn](bContext *C) {
    ScrArea *area = CTX_wm_area(C);
    ARegion *region = CTX_wm_region(C);
    if (area == nullptr || region == nullptr || area->spacetype != SPACE_NODE) {
      return;
    }
    fn(*C, *area, *region);
  });
}

}  // namespace
}  // namespace blender::ed::sharit

using blender::ed::sharit::AddEntry;
using blender::ed::sharit::AddMenu;
using blender::ed::sharit::AddSheetData;

@class SHAddSheet;

/** One menu level of the sheet (Blender's menu or submenu), its rows in Blender's order, its
 * headers and separators as sections. */
@interface SHAddMenuController : UITableViewController <UITableViewDragDelegate, UISearchResultsUpdating> {
 @public
  std::shared_ptr<AddSheetData> data;
  std::string menu;
  /* Sections: each a header (maybe empty) and its entries' indices. */
  std::vector<std::pair<std::string, std::vector<size_t>>> sections;
  /* While searching (the root only): every operator entry with the path to it. */
  std::vector<std::pair<std::string, const AddEntry *>> found;
  bool searching;
}
@property(nonatomic, weak) SHAddSheet *sheet;
@end

@interface SHAddSheet : NSObject <UIDropInteractionDelegate, UISheetPresentationControllerDelegate> {
 @public
  std::shared_ptr<AddSheetData> data;
  const AddEntry *dragging;
}
@property(nonatomic, strong) UINavigationController *nav;
@property(nonatomic, strong) UIDropInteraction *drop;
@property(nonatomic) BOOL dropped;
/** While the sheet shows: closes it when its node editor is gone. */
@property(nonatomic, strong) NSTimer *watch;
+ (SHAddSheet *)current;
- (void)present;
- (void)close;
- (void)addEntry:(const AddEntry *)entry atWindowPoint:(CGPoint)pt middle:(BOOL)middle;
- (void)stepAside:(BOOL)aside;
@end

static SHAddSheet *g_sheet = nil;

@implementation SHAddMenuController

- (void)viewDidLoad
{
  [super viewDidLoad];
  const AddMenu &m = data->menus[menu];
  self.title = blender::ed::sharit::ns(m.title);
  std::string header;
  std::vector<size_t> rows;
  for (size_t i = 0; i < m.entries.size(); i++) {
    const AddEntry &e = m.entries[i];
    if (e.kind == AddEntry::Kind::Header || e.kind == AddEntry::Kind::Separator) {
      if (!rows.empty() || !header.empty()) {
        sections.emplace_back(header, rows);
      }
      header = e.kind == AddEntry::Kind::Header ? e.label : "";
      rows.clear();
      continue;
    }
    rows.push_back(i);
  }
  if (!rows.empty() || !header.empty()) {
    sections.emplace_back(header, rows);
  }
  self.tableView.dragDelegate = self;
  self.tableView.dragInteractionEnabled = YES;
  self.tableView.rowHeight = 44.0;
  if (menu == "NODE_MT_add") {
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                             target:self
                             action:@selector(closeSheet)];
  }
}

- (void)closeSheet
{
  [self.sheet close];
}

/** Every operator entry under `idname`, with its path ("Input › Constant › Value"). */
static void collect(const AddSheetData &d, const std::string &idname, const std::string &path,
                    std::vector<std::pair<std::string, const AddEntry *>> &r, std::set<std::string> &seen)
{
  auto it = d.menus.find(idname);
  if (it == d.menus.end() || !seen.insert(idname).second) {
    return;
  }
  for (const AddEntry &e : it->second.entries) {
    if (e.kind == AddEntry::Kind::Operator) {
      r.emplace_back(path, &e);
    }
    else if (e.kind == AddEntry::Kind::Submenu) {
      collect(d, e.menu, path.empty() ? e.label : path + " › " + e.label, r, seen);
    }
  }
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc
{
  NSString *q = [sc.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  searching = q.length > 0;
  found.clear();
  if (searching) {
    std::vector<std::pair<std::string, const AddEntry *>> all;
    std::set<std::string> seen;
    collect(*data, "NODE_MT_add", "", all, seen);
    for (const auto &[path, e] : all) {
      NSString *label = blender::ed::sharit::ns(e->label);
      if ([label rangeOfString:q options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) {
        found.emplace_back(path, e);
      }
    }
  }
  [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return searching ? 1 : NSInteger(sections.size());
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
  return searching ? nil : blender::ed::sharit::ns(sections[size_t(section)].first);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return searching ? NSInteger(found.size()) : NSInteger(sections[size_t(section)].second.size());
}

- (const AddEntry *)entryAt:(NSIndexPath *)ip path:(std::string *)r_path
{
  if (searching) {
    if (size_t(ip.row) >= found.size()) {
      return nullptr;
    }
    if (r_path) {
      *r_path = found[size_t(ip.row)].first;
    }
    return found[size_t(ip.row)].second;
  }
  const AddMenu &m = data->menus[menu];
  return &m.entries[sections[size_t(ip.section)].second[size_t(ip.row)]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"entry"];
  if (cell == nil) {
    cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"entry"];
  }
  std::string path;
  const AddEntry *e = [self entryAt:ip path:&path];
  UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
  c.text = e ? blender::ed::sharit::ns(e->label) : @"";
  c.secondaryText = path.empty() ? nil : blender::ed::sharit::ns(path);
  if (e && !e->icon.empty()) {
    c.image = [SKIcons icon:blender::ed::sharit::ns(e->icon) size:18];
  }
  cell.contentConfiguration = c;
  cell.accessoryType = (e && e->kind == AddEntry::Kind::Submenu) ? UITableViewCellAccessoryDisclosureIndicator :
                                                                   UITableViewCellAccessoryNone;
  cell.accessibilityTraits = UIAccessibilityTraitButton;
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip
{
  [tableView deselectRowAtIndexPath:ip animated:YES];
  const AddEntry *e = [self entryAt:ip path:nullptr];
  if (e == nullptr) {
    return;
  }
  if (e->kind == AddEntry::Kind::Submenu) {
    if (data->menus.count(e->menu) == 0) {
      return;
    }
    SHAddMenuController *sub = [[SHAddMenuController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    sub->data = data;
    sub->menu = e->menu;
    sub.sheet = self.sheet;
    [self.navigationController pushViewController:sub animated:YES];
    return;
  }
  [self.sheet addEntry:e atWindowPoint:CGPointZero middle:YES];
}

- (NSArray<UIDragItem *> *)tableView:(UITableView *)tableView
        itemsForBeginningDragSession:(id<UIDragSession>)session
                         atIndexPath:(NSIndexPath *)ip
{
  const AddEntry *e = [self entryAt:ip path:nullptr];
  if (e == nullptr || e->kind != AddEntry::Kind::Operator) {
    return @[];
  }
  SHAddSheet *sheet = self.sheet;
  sheet->dragging = e;
  sheet.dropped = NO;
  session.localContext = @"sharit.node.add";
  if (sheet.drop == nil) {
    sheet.drop = [[UIDropInteraction alloc] initWithDelegate:sheet];
  }
  UIWindow *window = self.view.window;
  if (window != nil && sheet.drop.view != window) {
    [window addInteraction:sheet.drop];
  }
  [sheet stepAside:YES];
  UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:[[NSItemProvider alloc] init]];
  item.localObject = blender::ed::sharit::ns(e->label);
  return @[ item ];
}

- (BOOL)tableView:(UITableView *)tableView dragSessionIsRestrictedToDraggingApplication:(id<UIDragSession>)session
{
  return YES;
}

- (void)tableView:(UITableView *)tableView dragSessionDidEnd:(id<UIDragSession>)session
{
  SHAddSheet *sheet = self.sheet;
  sheet->dragging = nullptr;
  if (!sheet.dropped) {
    [sheet stepAside:NO];
  }
}

@end

@implementation SHAddSheet

+ (SHAddSheet *)current
{
  return g_sheet;
}

static UIViewController *top_controller()
{
  /* SHARiT's overlay window, where the native canvas is. The sheet used to go up in the key
   * window, which is Blender's own, one level under the overlay: it opened under the canvas,
   * unseen and out of a finger's reach (seen on the Mac bench 11-28: Add seemed to do nothing).
   * The key window only when there is no overlay window. */
  UIWindow *window = blender::ed::sharit::native_container().window;
  if (window.rootViewController == nil) {
    window = nil;
  }
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (window == nil && [scene isKindOfClass:UIWindowScene.class]) {
      for (UIWindow *w in ((UIWindowScene *)scene).windows) {
        if (w.isKeyWindow) {
          window = w;
        }
      }
    }
  }
  UIViewController *vc = window.rootViewController;
  while (vc.presentedViewController != nil && !vc.presentedViewController.isBeingDismissed) {
    vc = vc.presentedViewController;
  }
  return vc;
}

- (void)present
{
  SHAddMenuController *root = [[SHAddMenuController alloc] initWithStyle:UITableViewStyleInsetGrouped];
  root->data = data;
  root->menu = "NODE_MT_add";
  root.sheet = self;
  _nav = [[UINavigationController alloc] initWithRootViewController:root];
  _nav.modalPresentationStyle = UIModalPresentationPageSheet;
  UISheetPresentationController *sheet = _nav.sheetPresentationController;
  sheet.detents = @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
  sheet.prefersGrabberVisible = YES;
  sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
  sheet.delegate = self;
  [top_controller() presentViewController:_nav animated:YES completion:nil];
  /* The sheet leaves the rest of the interface in reach (File > New, the workspace button, the
   * Editors list), so its node editor can go while it shows: a file loaded, another workspace,
   * the editor changed to another type. It then goes too (it stayed open over the new file,
   * its entries adding nothing; seen 11-28). Looked up by address, twice a second. */
  __weak SHAddSheet *weak_self = self;
  _watch = [NSTimer scheduledTimerWithTimeInterval:0.5
                                           repeats:YES
                                             block:^(NSTimer *timer) {
                                               SHAddSheet *me = weak_self;
                                               if (me == nil || g_sheet != me) {
                                                 [timer invalidate];
                                                 return;
                                               }
                                               /* (By its place: an editor of a file
                                                * loaded since is not the sheet's.) */
                                               const std::optional<blender::ed::sharit::keys::PlaceFound>
                                                   found = blender::ed::sharit::node::place_found(
                                                       me->data->place);
                                               if (!found ||
                                                   found->area->spacetype != blender::SPACE_NODE ||
                                                   blender::ed::sharit::frame_area_hidden(found->area))
                                               {
                                                 [me close];
                                               }
                                             }];
}

/** The sheet's search field makes its window, SHARiT's overlay window, the key window: Blender's
 * window takes the keys back when the sheet goes (a hardware keyboard's shortcuts are Blender's). */
static void key_window_back()
{
  UIWindow *blender = blender::ed::sharit::blender_window();
  if (blender != nil && !blender.isKeyWindow) {
    [blender makeKeyWindow];
  }
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)pc
{
  [_watch invalidate];
  key_window_back();
  if (g_sheet == self) {
    g_sheet = nil;
  }
}

- (void)close
{
  [_watch invalidate];
  [_drop.view removeInteraction:_drop];
  [_nav dismissViewControllerAnimated:YES completion:nil];
  key_window_back();
  if (g_sheet == self) {
    g_sheet = nil;
  }
}

/** While an entry is dragged: the sheet small at the bottom (the canvas in sight), back after. */
- (void)stepAside:(BOOL)aside
{
  UISheetPresentationController *sheet = _nav.sheetPresentationController;
  [sheet animateChanges:^{
    if (aside) {
      sheet.detents = @[ [UISheetPresentationControllerDetent customDetentWithIdentifier:@"aside"
                                                                                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext>) {
                                                                                  return 64.0;
                                                                                }] ];
    }
    else {
      sheet.detents = @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
    }
  }];
}

/** The window's point (UIKit points) in Blender's window pixels (bottom-left origin). */
- (CGPoint)blenderPixels:(CGPoint)pt window:(UIWindow *)window
{
  const CGSize w = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
  const CGFloat sx = (data->win_sizex > 0 && w.width > 0) ? data->win_sizex / w.width : UIScreen.mainScreen.scale;
  const CGFloat sy = (data->win_sizey > 0 && w.height > 0) ? data->win_sizey / w.height : UIScreen.mainScreen.scale;
  return CGPointMake(pt.x * sx, data->win_sizey - 1 - pt.y * sy);
}

/** Adds the entry: at the view's middle (a tap), or where it was dropped when that lies on the
 * node canvas (else nothing). */
- (void)addEntry:(const AddEntry *)entry atWindowPoint:(CGPoint)pt middle:(BOOL)middle
{
  if (entry == nullptr) {
    return;
  }
  const AddEntry copy = *entry;
  std::shared_ptr<AddSheetData> keep = data;
  float2 px(0.0f);
  if (!middle) {
    const CGPoint b = [self blenderPixels:pt window:_nav.view.window];
    const rcti &r = data->region_rect;
    if (b.x < r.xmin || b.x > r.xmax || b.y < r.ymin || b.y > r.ymax) {
      return; /* Not on the node canvas: nothing added. */
    }
    px = float2(float(b.x - r.xmin), float(b.y - r.ymin));
  }
  if (middle) {
    [self close];
  }
  blender::ed::sharit::in_node_region(data->place, [copy, keep, middle, px](blender::bContext &C, blender::ScrArea &area, blender::ARegion &region) {
    const float2 at = middle ? float2(region.winx * 0.5f, region.winy * 0.5f) : px;
    SpaceNode *snode = CTX_wm_space_node(&C);
    const blender::bNode *active_before = (snode && snode->edittree) ?
                                              blender::bke::node_get_active(*snode->edittree) :
                                              nullptr;
    blender::ed::sharit::run_entry(C, area, region, copy, at);
    /* The new node (the one Blender's add made active) in sight, whatever its height. */
    if (snode && snode->edittree) {
      const blender::bNode *added = blender::bke::node_get_active(*snode->edittree);
      if (added != nullptr && added != active_before) {
        blender::ed::sharit::node_bring_into_sight(region, *snode->edittree, *added);
      }
    }
  });
}

- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session
{
  return [session.localDragSession.localContext isEqual:@"sharit.node.add"];
}

- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction sessionDidUpdate:(id<UIDropSession>)session
{
  return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session
{
  _dropped = YES;
  [self addEntry:dragging atWindowPoint:[session locationInView:interaction.view] middle:NO];
  [self stepAside:NO];
}

@end

namespace blender::ed::sharit {

namespace {

/** Reads Blender's Add menu for the editor in `C` and shows the sheet (the main queue). */
void open_sheet(bContext &C, ScrArea &area, ARegion &region)
{
  auto data = std::make_shared<AddSheetData>();
  data->place = node::region_place(region);
  if (wmWindow *win = CTX_wm_window(&C)) {
    data->win_sizex = win->sizex;
    data->win_sizey = win->sizey;
  }
  data->region_rect = region.winrct;
  std::set<std::string> seen;
  read_menu(C, "NODE_MT_add", nullptr, IFACE_("Add"), *data, seen, 0);
  UNUSED_VARS(area);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_sheet != nil) {
      [g_sheet close];
    }
    SHAddSheet *sheet = [[SHAddSheet alloc] init];
    sheet->data = data;
    g_sheet = sheet;
    [sheet present];
  });
}

bool add_sheet_poll(bContext *C)
{
  SpaceNode *snode = CTX_wm_space_node(C);
  /* (Whether the tree takes new nodes is each entry's own operator's poll.) */
  return snode != nullptr && snode->edittree != nullptr &&
         U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
}

wmOperatorStatus add_sheet_exec(bContext *C, wmOperator * /*op*/)
{
  ScrArea *area = CTX_wm_area(C);
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
  if (area == nullptr || region == nullptr) {
    return OPERATOR_CANCELLED;
  }
  /* The menus are read in the editor's main region's context (the button may be in its header). */
  door::read(door::Where::region_of(CTX_wm_window(C), area, region),
             [&](bContext *C2) { open_sheet(*C2, *area, *region); });
  return OPERATOR_FINISHED;
}

void SHARIT_OT_node_add_sheet(wmOperatorType *ot)
{
  ot->name = "Add";
  ot->description = "Add a node: Blender's Add menu as a sheet (tap an entry, or drag it onto the canvas)";
  ot->idname = "SHARIT_OT_node_add_sheet";
  ot->exec = add_sheet_exec;
  ot->poll = add_sheet_poll;
  ot->flag = 0;
}

}  // namespace

void node_add_sheet_dev_requests();

void node_add_sheet_register()
{
  WM_operatortype_append(SHARIT_OT_node_add_sheet);
  /* Development (the checks' requests): looked for twice a second, only with the log switch. */
  dispatch_async(dispatch_get_main_queue(), ^{
    [NSTimer scheduledTimerWithTimeInterval:0.5
                                    repeats:YES
                                      block:^(NSTimer *) { node_add_sheet_dev_requests(); }];
  });
}

void node_add_sheet_open(bContext &C)
{
  ScrArea *area = CTX_wm_area(&C);
  ARegion *region = CTX_wm_region(&C);
  if (area && region && area->spacetype == SPACE_NODE && region->regiontype == RGN_TYPE_WINDOW) {
    open_sheet(C, *area, *region);
  }
}

/** Development (`sharit_nodes_log_`): Documents/sharit_addsheet_request "tag|step", answered in
 * run/sharit_addsheet_answer.txt. Steps: "read" (JSON: the menus read, each its title and rows),
 * "tap:<path>" and "drop:<path>:<x>:<y>" (an entry by its labels, "Input/Value"; Blender's window
 * pixels), "close", "state". */
void node_add_sheet_dev_requests()
{
  if (!SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_addsheet_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  req = [req stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  SHAddSheet *sheet = g_sheet;
  NSString *answer = @"no sheet";
  NSArray<NSString *> *f = [step componentsSeparatedByString:@":"];
  auto find = [&](NSString *labels) -> const AddEntry * {
    if (sheet == nil) {
      return nullptr;
    }
    std::string menu = "NODE_MT_add";
    NSArray<NSString *> *parts = [labels componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i < parts.count; i++) {
      auto it = sheet->data->menus.find(menu);
      if (it == sheet->data->menus.end()) {
        return nullptr;
      }
      const AddEntry *hit = nullptr;
      for (const AddEntry &e : it->second.entries) {
        if (e.kind != AddEntry::Kind::Header && e.kind != AddEntry::Kind::Separator && ns(e.label) &&
            [ns(e.label) isEqualToString:parts[i]])
        {
          hit = &e;
          break;
        }
      }
      if (hit == nullptr) {
        return nullptr;
      }
      if (i + 1 == parts.count) {
        return hit->kind == AddEntry::Kind::Operator ? hit : nullptr;
      }
      menu = hit->menu;
    }
    return nullptr;
  };
  if (sheet != nil) {
    if ([f[0] isEqualToString:@"read"]) {
      NSMutableDictionary *menus = [NSMutableDictionary dictionary];
      for (const auto &[idname, m] : sheet->data->menus) {
        NSMutableArray *rows = [NSMutableArray array];
        for (const AddEntry &e : m.entries) {
          const char *kind = e.kind == AddEntry::Kind::Operator ? "op" :
                             e.kind == AddEntry::Kind::Submenu  ? "menu" :
                             e.kind == AddEntry::Kind::Header   ? "header" :
                                                                  "sep";
          [rows addObject:@{@"kind" : @(kind), @"label" : ns(e.label), @"op" : ns(e.idname), @"menu" : ns(e.menu)}];
        }
        menus[ns(idname)] = @{@"title" : ns(m.title), @"rows" : rows};
      }
      NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"menus" : menus, @"shown" : @(sheet.nav.view.window != nil)}
                                                     options:0
                                                       error:nil];
      answer = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"{}";
    }
    else if ([f[0] isEqualToString:@"tap"] && f.count == 2) {
      const AddEntry *e = find(f[1]);
      [sheet addEntry:e atWindowPoint:CGPointZero middle:YES];
      answer = e ? @"added" : @"no entry";
    }
    else if ([f[0] isEqualToString:@"drop"] && f.count == 4) {
      const AddEntry *e = find(f[1]);
      /* Blender's window pixels to the window's points. */
      UIWindow *w = sheet.nav.view.window;
      const CGSize s = w ? w.bounds.size : UIScreen.mainScreen.bounds.size;
      const CGFloat sx = sheet->data->win_sizex > 0 ? sheet->data->win_sizex / s.width : 2.0;
      const CGFloat sy = sheet->data->win_sizey > 0 ? sheet->data->win_sizey / s.height : 2.0;
      const CGPoint pt = CGPointMake(f[2].doubleValue / sx, (sheet->data->win_sizey - 1 - f[3].doubleValue) / sy);
      [sheet addEntry:e atWindowPoint:pt middle:NO];
      answer = e ? @"dropped" : @"no entry";
    }
    else if ([f[0] isEqualToString:@"close"]) {
      [sheet close];
      answer = @"closed";
    }
  }
  if ([f[0] isEqualToString:@"open"]) {
    /* The sheet for the largest node editor, as its Add button opens it. */
    keys::Place place;
    door::read(door::Where::window(), [&](bContext *C) {
      wmWindowManager *wm = CTX_wm_manager(C);
      ScrArea *best = nullptr;
      wmWindow *best_win = nullptr;
      for (wmWindow &win : wm->windows) {
        for (ScrArea &area : WM_window_get_active_screen(&win)->areabase) {
          if (area.spacetype == SPACE_NODE && (!best || area.winx * area.winy > best->winx * best->winy)) {
            best = &area;
            best_win = &win;
          }
        }
      }
      if (ARegion *region = best ? BKE_area_find_region_type(best, RGN_TYPE_WINDOW) : nullptr) {
        place = keys::Place::of(best_win, best, region);
      }
    });
    if (place.is_set()) {
      door::run(door::Where::at(place), [](bContext *C) { node_add_sheet_open(*C); });
    }
    answer = @"opening";
  }
  if ([f[0] isEqualToString:@"state"]) {
    answer = [NSString stringWithFormat:@"sheet %@", g_sheet != nil && g_sheet.nav.view.window != nil ? @"shown" : @"none"];
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:@((documents_dir() + "/run/sharit_addsheet_answer.txt").c_str()) atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

}  // namespace blender::ed::sharit

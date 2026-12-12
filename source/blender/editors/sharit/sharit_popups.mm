/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Classic Touch's native popups (see `ED_sharit_popups.hh`). Menus first: a block whose buttons
 * are all menu items (operators, toggles, submenus, labels and separators) is shown as the kit's
 * menu. Anything else (a popover's properties, an operator's settings, a search) stays Blender's
 * own for now, and the native views step aside for it as before.
 *
 * Blender's popup stays sound underneath:
 * - its region is hidden, not removed; its modal handler keeps running and its context is kept;
 * - touches on the native menu never reach Blender (they land in SHARiT's window);
 * - a picked item runs through Blender's own button code (`ui::button_execute`, as a click in
 *   the menu does), then Blender's handler closes the popup on its normal return path
 *   (`menuretval`), so undo pushes and Adjust Last Operation work as on the desktop;
 * - a hardware key (Esc, Return) still reaches Blender's handler, which closes the popup; the
 *   native menu follows when its region is gone.
 */

#import <UIKit/UIKit.h>

#include <cstring>
#include <functional>
#include <map>
#include <set>
#include <memory>
#include <sys/stat.h>
#include <unistd.h>
#include <string>
#include <vector>

#include "BLT_translation.hh"

#include "BKE_context.hh"
#include "BKE_callbacks.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_time.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"
#include "RNA_path.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "BKE_icons.hh"
#include "BKE_lib_id.hh"
#include "BKE_preview_image.hh"

#include "BLI_string.hh"

#include "DNA_ID.h"

#include "ED_screen.hh"
#include "UI_interface_icons.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_popups.hh"

#include "interface_intern.hh"
#include "regions/interface_regions_intern.hh"
#include "templates/interface_templates_intern.hh"

#include "RNA_prototypes.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_desc.hh"
#include "sharit_layout_reader.hh"
#include "sharit_panel_bind.hh"
#include "sharit_popups_private.hh"

#import "SKItems.h"
#import "SKMenus.h"
#import "SKPanel.h"
#import "SKPieMenu.h"
#import "SKPopover.h"
#import "sharit_asset_shelf.hh"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif


using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::popups_private;

namespace {

/**
 * A popup's region by name (F2, `keys::TempRegion`: its own serial, which Blender never gives
 * another region, where its address goes to the next popup at once). Compared by that serial;
 * used as the region, it is found now among the screens' temporary regions: null once the popup
 * closed. Nothing of Blender's is kept.
 */
class RegionRef {
 public:
  RegionRef() = default;
  RegionRef(std::nullptr_t) {}
  RegionRef(const ARegion *region)
  {
    *this = region;
  }
  RegionRef &operator=(const ARegion *region)
  {
    key_ = keys::TempRegion::of(nullptr, region);
    return *this;
  }
  RegionRef &operator=(std::nullptr_t)
  {
    key_ = keys::TempRegion();
    return *this;
  }
  /** Something is named (it may have closed since: #get). */
  bool is_set() const
  {
    return key_.is_set();
  }
  /** The popup's serial (0: names nothing): what the native menus are kept by. */
  uint32_t serial() const
  {
    return key_.serial;
  }
  /** The region now; null when it closed. Use at once. */
  ARegion *get() const
  {
    const std::optional<keys::TempRegionFound> found = key_.resolve(door::context());
    return found ? found->region : nullptr;
  }
  operator ARegion *() const
  {
    return get();
  }
  ARegion *operator->() const
  {
    return get();
  }
  /** The same popup (by serial; whatever addresses). */
  bool operator==(const ARegion *region) const
  {
    return key_.is_set() && region != nullptr && region->runtime != nullptr &&
           region->runtime->serial == key_.serial;
  }
  bool operator!=(const ARegion *region) const
  {
    return !(*this == region);
  }
  /* (The same for a non-const region: an exact match, so the comparison is never taken for the
   * built-in one between pointers through #get.) */
  bool operator==(ARegion *region) const
  {
    return *this == static_cast<const ARegion *>(region);
  }
  bool operator!=(ARegion *region) const
  {
    return !(*this == static_cast<const ARegion *>(region));
  }
  bool operator==(const RegionRef &other) const
  {
    return key_ == other.key_;
  }
  bool operator!=(const RegionRef &other) const
  {
    return !(key_ == other.key_);
  }
  /** "Names nothing" (not "closed": that is #get). */
  bool operator==(std::nullptr_t) const
  {
    return !key_.is_set();
  }
  bool operator!=(std::nullptr_t) const
  {
    return key_.is_set();
  }

 private:
  keys::TempRegion key_;
};

inline bool operator==(const ARegion *region, const RegionRef &ref)
{
  return ref == region;
}
inline bool operator!=(const ARegion *region, const RegionRef &ref)
{
  return ref != region;
}
inline bool operator==(ARegion *region, const RegionRef &ref)
{
  return ref == region;
}
inline bool operator!=(ARegion *region, const RegionRef &ref)
{
  return ref != region;
}

/** A window by its id (F2): found now; null when it closed (a file load frees the windows). */
class WinRef {
 public:
  WinRef() = default;
  WinRef &operator=(const wmWindow *win)
  {
    winid_ = win ? win->winid : 0;
    return *this;
  }
  wmWindow *get() const
  {
    bContext *C = door::context();
    wmWindowManager *wm = C ? CTX_wm_manager(C) :
                          G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) :
                                   nullptr;
    if (wm == nullptr || winid_ == 0) {
      return nullptr;
    }
    for (wmWindow &win : wm->windows) {
      if (win.winid == winid_) {
        return &win;
      }
    }
    return nullptr;
  }
  operator wmWindow *() const
  {
    return get();
  }
  wmWindow *operator->() const
  {
    return get();
  }

 private:
  int winid_ = 0;
};

/** One popup SHARiT presents: Blender's popup (its region and window, by name), and the native
 * menu. */
struct NativePopup {
  RegionRef region;
  WinRef win;
  int xy[2] = {0, 0};
  /** A submenu opened from a native menu's item: the parent's (hidden) region. */
  RegionRef parent;
  /** This menu opened a submenu: the pointer and the door's "popup that is open" are the
   * child's. Its own native menu is gone when the child is not a native menu (a search, a
   * dialog); it stays, with the child beside it, when it is (#keeps_menu). */
  bool handed_off = false;
  /** Its native menu stays shown beside its native submenu: when the submenu goes (the pointer
   * rested on another row, another submenu was asked for) this menu is the one open again. */
  bool keeps_menu = false;
  /** A submenu asked of Blender (its button made active, Return queued), not open yet: the
   * main-loop ticks waited so far. The pointer stays held meanwhile. */
  int opening_ticks = 0;
  /** When it was asked (`BLI_time_now_seconds`): it closes 4 s later if the submenu never opened
   * (time, not ticks: the main loop stops while nothing happens, F7 step 4). */
  double opening_time = 0.0;
  /** Where the native menu hangs (the native control that opened it), in the container's
   * points; null: at the pointer. A submenu takes its parent's. */
  CGRect anchor = CGRectNull;
  /** A submenu's title: its parent item's label. */
  std::string title;
  /** A question's button was run (`picked_question`): the main-loop ticks since. Blender's
   * handler runs the button's function on its next pass and the function closes the popup; a
   * pointer move is let through for that pass. */
  int executed_ticks = 0;
  /** Development: the address of the block the popup was made with, a number never read
   * through (a dialog's block is rebuilt when it refreshes; #popups_rebuilt_count says how many
   * shown now have been). Never used to judge a popup. */
  uintptr_t made_block = 0;
  /** Blender's handle of the popup now (its region's data, `interface_region_popup.cc`); null
   * once it closed. Use at once. */
  ui::PopupBlockHandle *handle() const
  {
    ARegion *r = region.get();
    ui::PopupBlockHandle *h = r ? static_cast<ui::PopupBlockHandle *>(r->regiondata) : nullptr;
    return (h != nullptr && h->region == r) ? h : nullptr;
  }
  /** That pointer move reached Blender's popup handler: the handler runs the button's function
   * at the end of that same pass. Before this is seen the popup must not be closed (Blender
   * would free it and then run the function on what was freed). */
  bool pass_seen = false;
};

std::vector<NativePopup> g_native;
/** Set while a native menu's item opens Blender's own submenu (the next popup is its child). */
RegionRef g_opening_child_of;
std::string g_opening_title;
/** Which of the parent's buttons asked for it (the native item's identifier). */
size_t g_opening_index = 0;
/** The popup asked for is that button's context menu (Blender's right click), not a submenu:
 * beside its row though the row opens no submenu (-=S=- 12-07, the Pencil's squeeze). */
bool g_opening_context = false;
/** The native control whose action is opening a Blender menu (set just before, for a moment). */
__weak UIView *g_anchor_view = nil;
CFTimeInterval g_anchor_time = 0.0;

/** On with Classic Touch's frame; the development switch `touch_popups_off_` turns it off. */
bool popups_active()
{
  return U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active() &&
         !SHARIT_DEV_SWITCH("touch_popups_off_");
}

/** Whether the popup is still open (its region found by its serial, its handle its data). */
bool region_alive(const NativePopup &p)
{
  return p.handle() != nullptr;
}

/** The record of a popup by its name (no region read: it may have closed). */
NativePopup *find(const RegionRef &region)
{
  for (NativePopup &p : g_native) {
    if (p.region == region) {
      return &p;
    }
  }
  return nullptr;
}

NativePopup *find(const ARegion *region)
{
  for (NativePopup &p : g_native) {
    if (p.region == region) {
      return &p;
    }
  }
  return nullptr;
}

/** How a button shows in the native menu; false when it can't (the block stays Blender's). */
enum class Kind { Item, Toggle, Submenu, Heading, Separator, Skip };

Kind kind_of(const ui::Button &but)
{
  switch (but.type) {
    case ui::ButtonType::Sepr:
    case ui::ButtonType::SeprLine:
      return Kind::Separator;
    case ui::ButtonType::Label:
      return but.str.empty() ? Kind::Skip : Kind::Heading;
    case ui::ButtonType::But:
    case ui::ButtonType::ButMenu:
      return Kind::Item;
    case ui::ButtonType::Toggle:
    case ui::ButtonType::ToggleN:
    case ui::ButtonType::IconToggle:
    case ui::ButtonType::IconToggleN:
    case ui::ButtonType::Checkbox:
    case ui::ButtonType::CheckboxN:
      return but.rnaprop ? Kind::Toggle : Kind::Item;
    case ui::ButtonType::ButToggle:
      return but.rnaprop ? Kind::Toggle : Kind::Item;
    case ui::ButtonType::Row:
      /* An enum's value listed in a menu: checked when it is the current one. */
      return but.rnaprop ? Kind::Toggle : Kind::Item;
    case ui::ButtonType::Pulldown:
    case ui::ButtonType::Block:
    case ui::ButtonType::Menu:
      /* A menu type's submenu, one Blender builds itself (an operator's enum), or an enum's
       * list: opened through Blender's own button, see #picked. */
      return Kind::Submenu;
    default:
      return Kind::Skip;
  }
}

/** An icon-only menu item's name (an icon grid's, a preset's swatch: C2): its enum item's name, or
 * its operator's, as Blender's tooltip names it; empty when it has none. */
std::string icon_item_name(const ui::Button &but)
{
  if (but.type == ui::ButtonType::Row && but.rnaprop &&
      RNA_property_type(but.rnaprop) == PROP_ENUM)
  {
    PointerRNA ptr = but.rnapoin;
    const char *name = nullptr;
    if (RNA_property_enum_name_gettexted(
            nullptr, &ptr, but.rnaprop, int(but.hardmax), &name) &&
        name)
    {
      return name;
    }
  }
  if (but.optype) {
    return WM_operatortype_name(but.optype, but.opptr);
  }
  return "";
}

/** Development: why a menu stays Blender's (once per kind of button). */
void trace_unsupported(const ui::Button &but)
{
  static std::set<int> seen;
  if (seen.insert(int(but.type)).second) {
    trace("popup: a menu stays Blender's: button type %d (\"%s\")", int(but.type), but.str.c_str());
  }
}

bool supported(const ui::Block &block)
{
  /* Menus only here. A pie is the kit's pie (#supported_pie), a search a native list; popovers
   * and the other popups that stay open while used stay Blender's for now. */
  if ((block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      ui::block_is_pie_menu(&block) || !ui::block_is_menu(&block))
  {
    static std::set<int> seen;
    if (seen.insert(int(block.flag)).second) {
      trace("popup: not a menu, Blender's (block flags 0x%x)", unsigned(block.flag));
    }
    return false;
  }
  bool any_item = false, any_text = false;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    const Kind k = kind_of(*but);
    any_text = any_text || k == Kind::Heading;
    if (k == Kind::Skip && !(but->type == ui::ButtonType::Label)) {
      trace_unsupported(*but);
      return false; /* A property, search field, preview...: Blender's for now. */
    }
    if (ELEM(k, Kind::Item, Kind::Toggle, Kind::Submenu)) {
      if (but->str.empty() && icon_item_name(*but).empty()) {
        /* Icons or previews only with no name to give them: Blender's own. (An icon grid's
         * items with an enum or an operator behind them show by that name: C2.) */
        trace_unsupported(*but);
        return false;
      }
      any_item = true;
    }
  }
  /* -=S=- (12-06, decision 40): a menu of text only (Quick Favorites with none yet: "No menu
   * items found") is the native menu too, its lines dimmed rows (#items_for), not Blender's. */
  return any_item || any_text;
}

/** Quick Favorites with none yet (`screen_user_menu.cc`: its "No menu items found" line). */
static bool quick_favorites_empty(const ui::Block &block)
{
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->type == ui::ButtonType::Label && but->str == RPT_("No menu items found")) {
      return true;
    }
  }
  return false;
}

/** Whether the menu has nothing to pick, only text (#supported). */
static bool text_only(const ui::Block &block)
{
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (ELEM(kind_of(*but), Kind::Item, Kind::Toggle, Kind::Submenu)) {
      return false;
    }
  }
  return true;
}

void picked_question(RegionRef region, size_t index);
void picked_confirm(RegionRef region);
void cancelled(RegionRef region);

/** A question Blender draws as a dialog ("Save changes before closing?"): a popup that stays
 * open, of text and one to three push buttons and nothing else (a check box, a field: Blender's
 * own dialog). Asked as a native alert with Blender's button names; the button picked is
 * Blender's own, run by Blender's handler. */
bool supported_question(const ui::Block &block)
{
  if ((block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU |
                     ui::BLOCK_MOVEMOUSE_QUIT)) ||
      ui::block_is_pie_menu(&block) || ui::block_is_menu(&block) ||
      !(block.flag & ui::BLOCK_KEEP_OPEN))
  {
    return false;
  }
  bool text = false;
  int buttons = 0;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    switch (but->type) {
      case ui::ButtonType::Label:
        text = text || !but->str.empty();
        break;
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
      case ui::ButtonType::Image:
        break;
      case ui::ButtonType::But:
        if (but->str.empty() || but->rnaprop != nullptr) {
          return false;
        }
        buttons++;
        break;
      default:
        return false;
    }
  }
  return text && buttons >= 1 && buttons <= 3;
}

/** Blender names no button's role; its own words are taken for it. */
bool button_named(const ui::Button &but, std::initializer_list<const char *> names)
{
  for (const char *name : names) {
    if (but.str == name || but.str == IFACE_(name)) {
      return true;
    }
  }
  return false;
}

/** Asks the question natively; false when it can't be (it stays Blender's dialog). */
bool present_question(bContext *C, const ui::Block &block, RegionRef region)
{
  std::string title, message;
  std::vector<AlertButton> buttons;
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    if (but.type == ui::ButtonType::Label && !but.str.empty()) {
      if (title.empty()) {
        title = but.str;
      }
      else {
        message += (message.empty() ? "" : "\n") + but.str;
      }
    }
    else if (but.type == ui::ButtonType::But) {
      AlertButton button;
      button.title = but.str;
      button.id = int(i);
      button.cancel = button_named(but, {"Cancel"});
      button.destructive = button_named(
          but, {"Don't Save", "Discard", "Discard Changes", "Delete", "Remove", "Erase", "Revert"});
      button.is_default = (but.flag & ui::BUT_ACTIVE_DEFAULT) != 0;
      buttons.push_back(button);
    }
  }
  return alert_native(C, title, message, buttons, [region](bContext * /*C*/, const int id) {
    if (id < 0) {
      cancelled(region);
    }
    else {
      picked_question(region, size_t(id));
    }
  });
}

/** The popup SHARiT shows as a native search list now (its hidden region), if any. */
RegionRef g_search_region;
/** What the list last showed (the typed text, the rows, the active one): shown again only when
 * Blender's box holds something else. */
std::string g_search_stamp;
/** A preview grid's columns (Blender's `preview_cols`; 0: a list), its pictures read so far (by
 * icon, with the preview's change stamp) and the icons whose preview was asked for. */
int g_search_grid = 0;
struct SearchPicture {
  short stamp = -1;
  std::shared_ptr<const std::vector<uint8_t>> pixels;
  int width = 0, height = 0;
};
std::map<int, SearchPicture> g_search_pictures;
std::set<int> g_search_asked;

/** A search popup's search button, when the popup is one SHARiT lists natively: the search flag
 * on the block, one search field, no preview grid (a data-block picker with pictures stays
 * Blender's), and nothing else but text. */
const ui::ButtonSearch *search_button(const ui::Block &block)
{
  if (!(block.flag & ui::BLOCK_SEARCH_MENU) || ui::block_is_pie_menu(&block)) {
    return nullptr;
  }
  const ui::ButtonSearch *found = nullptr;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    switch (but->type) {
      case ui::ButtonType::SearchMenu:
        if (found != nullptr) {
          return nullptr;
        }
        found = static_cast<const ui::ButtonSearch *>(but.get());
        break;
      case ui::ButtonType::Label:
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
        break;
      default:
        return nullptr;
    }
  }
  /* A preview grid (a data-block picker with pictures: brushes, materials, matcaps) is shown as
   * the native grid unless its switch says otherwise. */
  const bool grid_ok = found != nullptr &&
                       (found->preview_rows == 0 || !SHARIT_DEV_SWITCH("touch_preview_grid_off_"));
  return (found != nullptr && grid_ok && found->items_update_fn != nullptr) ?
             found :
             nullptr;
}

/** One of the box's names as a row: Blender's separator (the shortcut after it) and its menu
 * arrows (the path before the last) go to the secondary text, never shown raw. */
SearchRow search_row(const std::string &raw, const int icon, const int64_t but_flags)
{
  SearchRow row;
  std::string name = raw;
  const size_t sep = name.rfind(UI_SEP_CHAR);
  if (sep != std::string::npos) {
    row.detail = name.substr(sep + 1);
    name = name.substr(0, sep);
  }
  const std::string arrow = " " UI_MENU_ARROW_SEP " ";
  const size_t last = name.rfind(arrow);
  if (last != std::string::npos) {
    std::string path = name.substr(0, last);
    for (size_t at = path.find(arrow); at != std::string::npos; at = path.find(arrow, at + 3)) {
      path.replace(at, arrow.size(), " \xE2\x80\xBA ");
    }
    row.detail = row.detail.empty() ? path : path + "  " + row.detail;
    name = name.substr(last + arrow.size());
  }
  row.name = name;
  row.icon = icon ? icon_name(icon) : std::string();
  row.enabled = (but_flags & (ui::BUT_DISABLED | ui::BUT_INACTIVE)) == 0;
  return row;
}

/** A preview grid item's picture: Blender's preview of it at its large size, read when Blender
 * has finished it (its RGBA rows, bottom first, turned top first) and kept until the preview
 * changes; not finished yet: pending, and its making asked for once (`r_ask`), as Blender's own
 * grid asks when it draws the item. `stamp` gains what was read. */
static void search_picture(const int icon_id, SearchRow &row, std::string &stamp, std::vector<int> &r_ask)
{
  PreviewImage *prv = icon_id ? ui::icon_to_preview(icon_id) : nullptr;
  if (prv == nullptr) {
    stamp += "\x1en";
    return;
  }
  const int size = ICON_SIZE_PREVIEW;
  if (!BKE_previewimg_is_finished(prv, size) || prv->rect[size] == nullptr || prv->w[size] == 0 ||
      prv->h[size] == 0)
  {
    row.picture_pending = true;
    stamp += "\x1e" + std::to_string(icon_id) + "?";
    if (g_search_asked.insert(icon_id).second) {
      r_ask.push_back(icon_id);
    }
    return;
  }
  SearchPicture &pic = g_search_pictures[icon_id];
  if (pic.stamp != prv->changed_timestamp[size] || !pic.pixels) {
    const int w = int(prv->w[size]), h = int(prv->h[size]);
    auto pixels = std::make_shared<std::vector<uint8_t>>(size_t(w) * size_t(h) * 4);
    const uint8_t *src = reinterpret_cast<const uint8_t *>(prv->rect[size]);
    for (int y = 0; y < h; y++) {
      memcpy(pixels->data() + size_t(y) * w * 4, src + size_t(h - 1 - y) * w * 4, size_t(w) * 4);
    }
    pic.pixels = pixels;
    pic.width = w;
    pic.height = h;
    pic.stamp = prv->changed_timestamp[size];
  }
  row.picture = pic.pixels;
  row.picture_width = pic.width;
  row.picture_height = pic.height;
  stamp += "\x1e" + std::to_string(icon_id) + ":" + std::to_string(pic.stamp);
}

/** Hides one of Blender's popup regions behind a native one for good (by its flag: Blender's
 * refresh of a floating region evaluates `visible` again from the flags,
 * `ED_region_floating_init`), and when it showed, the window is drawn again: hiding tags
 * nothing, so the window kept the picture with the region in it (the user, 12-06: Blender's
 * search rows behind the native list, "it looks like an error"). */
static void popup_region_hide(wmWindow *win, ARegion *region)
{
  if (region == nullptr) {
    return;
  }
  const bool was_shown = !(region->flag & RGN_FLAG_HIDDEN) || region->runtime->visible;
  region->flag |= RGN_FLAG_HIDDEN;
  region->runtime->visible = false;
  if (was_shown && win != nullptr) {
    if (bScreen *screen = WM_window_get_active_screen(win)) {
      screen->do_draw = true; /* (What `wm_draw_region_clear` does for a closed popup.) */
    }
  }
}

/** Each tick while a search shows natively: Blender's box (made when its field takes the
 * keyboard) stays unseen, and the list shows what the box holds when that changed. */
void search_tick()
{
  if (g_search_region == nullptr) {
    return;
  }
  NativePopup *p = find(g_search_region);
  if (p == nullptr || !region_alive(*p)) {
    return; /* (#popups_tick drops the record and closes the list.) */
  }
  const ui::Block *block = g_search_region->runtime->uiblocks.first();
  const ui::ButtonSearch *but = block ? search_button(*block) : nullptr;
  ARegion *box = ui::region_searchbox_region_get(g_search_region);
  std::string query = (but && but->editstr) ? but->editstr : "";
  Vector<std::string> names;
  Vector<int> icons;
  Vector<int64_t> flags;
  int active = -1;
  bool more = false;
  if (box != nullptr) {
    popup_region_hide(p->win, box);
    ui::searchbox_native_items(box, names, icons, flags, &active, &more);
  }
  popup_region_hide(p->win, g_search_region);
  std::string stamp = query + "\x1f" + std::to_string(active) + (more ? "+" : "-");
  std::vector<SearchRow> rows;
  std::vector<int> ask;
  for (int64_t i = 0; i < names.size(); i++) {
    rows.push_back(search_row(names[i], g_search_grid ? 0 : icons[i], flags[i]));
    stamp += "\x1f" + names[i] + (rows.back().enabled ? "" : "!");
    if (g_search_grid) {
      search_picture(icons[i], rows.back(), stamp, ask);
    }
  }
  if (!ask.empty()) {
    /* (Blender makes a preview through a job or reads it from its file; the grid's next ticks
     * read it once finished.) */
    enqueue_edit(nullptr, [ask](bContext *C) {
      for (const int icon_id : ask) {
        ui::icon_ensure_deferred(C, icon_id, true);
      }
    });
  }
  if (stamp == g_search_stamp) {
    return;
  }
  g_search_stamp = stamp;
  dispatch_async(dispatch_get_main_queue(), ^{
    search_list_update(query, rows, active, more);
  });
}

/** The search shown natively: the list in SHARiT's overlay, the pick and the cancel given back
 * to Blender as its own keys. */
void present_search(const ui::Block &block, RegionRef region, const CGRect anchor)
{
  const ui::ButtonSearch *but = search_button(block);
  std::string title;
  for (const std::unique_ptr<ui::Button> &b : block.buttons_ptrs) {
    if (b->type == ui::ButtonType::Label && !b->str.empty() && title.empty()) {
      title = b->str;
    }
  }
  if (title.empty() && but != nullptr && but->optype != nullptr) {
    title = WM_operatortype_name(but->optype, but->opptr);
  }
  if (title.empty()) {
    title = IFACE_("Search");
  }
  g_search_region = region;
  /* Blender's search popup stays unseen through its refreshes (see #search_tick). */
  if (ARegion *popup = region) {
    NativePopup *np = find(region);
    wmWindow *win = np ? np->win : nullptr;
    popup_region_hide(win, popup);
    popup_region_hide(win, ui::region_searchbox_region_get(popup));
  }
  g_search_stamp.clear();
  g_search_grid = (but && but->preview_rows > 0) ? std::max(but->preview_cols, 1) : 0;
  g_search_pictures.clear();
  g_search_asked.clear();
  const int grid = g_search_grid;
  trace("popup: a search, native %s (\"%s\")", grid ? "grid" : "list", title.c_str());
  dispatch_async(dispatch_get_main_queue(), ^{
    /* (The anchor, a value copied into the block: the native control that opened the search.) */
    const double from[4] = {anchor.origin.x, anchor.origin.y, anchor.size.width,
                            anchor.size.height};
    const bool shown = search_list_show(
        title,
        CGRectIsNull(anchor) ? nullptr : from,
        [region](const int index) {
          /* The row made active in Blender's box, then Return to Blender's text entry: its own
           * apply, as a click on the row. */
          enqueue_edit(nullptr, [region, index](bContext * /*C*/) {
            NativePopup *p = find(region);
            ARegion *box = (p && region_alive(*p)) ? ui::region_searchbox_region_get(region) :
                                                     nullptr;
            if (box == nullptr || !ui::searchbox_native_set_active(box, index)) {
              trace("popup: the search's pick found no row %d FAIL", index);
              cancelled(region);
              return;
            }
            trace("popup: a search's row %d picked", index);
            /* Return as Blender's own event, to its text entry (as a submenu's button is
             * opened above), not through GHOST's "end the entry": that sends a key down with
             * no key up, which leaves the key held in Blender's event state; the next Esc sent
             * to an eyedropper then did nothing (11-23, the first run of this). */
            wmEvent event = *p->win->runtime->eventstate;
            event.type = EVT_RETKEY;
            event.val = KM_PRESS;
            event.flag = eWM_EventFlag(0);
            event.modifier = wmEventModifierFlag(0);
            event.keymodifier = EVENT_NONE;
            event.custom = 0;
            event.customdata = nullptr;
            event.customdata_free = false;
            event.utf8_buf[0] = '\0';
            WM_event_add(p->win, &event);
          });
        },
        /* Blender's own cancel of the popup: its text entry ends with it and the keyboard goes
         * (no key is sent: see the pick above). */
        [region]() { cancelled(region); },
        grid);
    if (!shown) {
      cancelled(region);
    }
  });
}

/** An operator's settings dialog (`WM_operator_props_dialog_popup`): a popup that stays open
 * whose settings all sit on one operator's own properties, with its confirm and Cancel buttons
 * and nothing else (a list, a search field, a setting of some other data: Blender's dialog).
 * `r_ptr`: those properties. */
bool supported_settings(const ui::Block &block, PointerRNA *r_ptr)
{
  if ((block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU |
                     ui::BLOCK_MOVEMOUSE_QUIT)) ||
      ui::block_is_pie_menu(&block) || ui::block_is_menu(&block) ||
      !(block.flag & ui::BLOCK_KEEP_OPEN))
  {
    return false;
  }
  PointerRNA ptr = {};
  PointerRNA other = {};
  int settings = 0, pushes = 0;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->rnaprop != nullptr) {
      if (but->rnapoin.data == nullptr || but->rnapoin.type == nullptr) {
        return false;
      }
      if (!RNA_struct_is_a(but->rnapoin.type, RNA_OperatorProperties)) {
        /* -=S=- (12-08): a setting of some data-block the operator's own `draw()` shows (an
         * add-on's "Don't ask again" on its scene settings): a row by its path from that
         * data-block; one with no path stays Blender's dialog. */
        PointerRNA owner = but->rnapoin;
        const std::optional<std::string> path =
            owner.owner_id && !(owner.owner_id->flag & ID_FLAG_EMBEDDED_DATA) ?
                RNA_path_from_ID_to_property(&owner, but->rnaprop) :
                std::nullopt;
        if (!path || path->empty()) {
          return false;
        }
        if (other.data == nullptr) {
          other = owner;
        }
        settings++;
        continue;
      }
      if (ptr.data != nullptr && ptr.data != but->rnapoin.data) {
        return false;
      }
      ptr = but->rnapoin;
      settings++;
      continue;
    }
    switch (but->type) {
      case ui::ButtonType::Label:
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
      case ui::ButtonType::Image:
      case ui::ButtonType::Decorator:
        break;
      case ui::ButtonType::But:
        if (but->str.empty() || but->optype != nullptr) {
          return false;
        }
        pushes++;
        break;
      default:
        return false;
    }
  }
  if (settings < 1 || pushes < 1 || pushes > 2) {
    return false;
  }
  /* (No setting of the operator's own: the sheet's rows are known by the first other one's.) */
  *r_ptr = ptr.data ? ptr : other;
  return true;
}

std::string json_text(const std::string &text)
{
  std::string out;
  for (const char c : text) {
    if (c == '"' || c == '\\') {
      out += '\\';
      out += c;
    }
    else if (c == '\n') {
      out += "\\n";
    }
    else if (static_cast<unsigned char>(c) >= 0x20) {
      out += c;
    }
  }
  return out;
}

/** The dialog shown as a settings sheet now (its hidden region), if any. */
RegionRef g_settings_region;

/**
 * The dialog as a settings sheet: its title (the first line), its settings in the block's own
 * order as rows of a panel set made for this dialog (an operator that draws its own settings
 * chooses and orders them: that is kept), a line of text as a label row unless it only names
 * the setting after it (the row carries the name). The confirm button is Blender's own, run as
 * a question's button is; Cancel is Blender's cancel.
 */
void present_settings(bContext * /*C*/,
                      const ui::Block &block,
                      const NativePopup &p,
                      const PointerRNA &ptr)
{
  std::string title, rows, described, pending_label, confirm = IFACE_("OK");
  int confirm_index = -1, count = 0;
  bool confirm_default = false;
  std::set<std::string> listed;
  /* -=S=- (12-08): the rows in runs by their data, in the dialog's order: the operator's own
   * settings (data "", the set's root), or another data-block's (its `py:` path). */
  std::vector<std::pair<std::string, std::string>> runs;
  std::string run_data;
  const auto add_row = [&](const std::string &row) {
    rows += (rows.empty() ? "" : ",\n        ") + row;
    if (runs.empty() || runs.back().first != run_data) {
      runs.emplace_back(run_data, std::string());
    }
    std::string &r = runs.back().second;
    r += (r.empty() ? "" : ", ") + row;
  };
  const auto flush_label = [&]() {
    if (!pending_label.empty()) {
      add_row("{\"label\": \"" + json_text(pending_label) + "\"}");
      pending_label.clear();
    }
  };
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    if (but.rnaprop != nullptr) {
      std::string identifier = RNA_property_identifier(but.rnaprop);
      PointerRNA owner = but.rnapoin;
      if (!RNA_struct_is_a(owner.type, RNA_OperatorProperties)) {
        /* (Another data-block's setting: its path from that data-block, in a run of its own.) */
        const std::optional<std::string> path = RNA_path_from_ID_to_property(&owner, but.rnaprop);
        flush_label();
        run_data = id_data_ref(owner.owner_id); /* (`id:`: no Python, see resolve_data.) */
        identifier = path ? *path : identifier;
      }
      else {
        if (!run_data.empty()) {
          flush_label();
        }
        run_data.clear();
      }
      std::string name = RNA_property_ui_name(but.rnaprop, &owner);
      std::string label = pending_label;
      while (!label.empty() && (label.back() == ':' || label.back() == ' ')) {
        label.pop_back();
      }
      if (label == name) {
        pending_label.clear(); /* (It only names this setting.) */
      }
      flush_label();
      if (listed.insert(identifier).second) {
        std::string text = but.str.substr(0, but.str.find(UI_SEP_CHAR));
        while (!text.empty() && (text.back() == ':' || text.back() == ' ')) {
          text.pop_back();
        }
        add_row("{\"prop\": \"" + json_text(identifier) + "\"" +
                ((text.empty() || text == name || but.type == ui::ButtonType::Row) ?
                     "" :
                     ", \"text\": \"" + json_text(text) + "\"") +
                "}");
        described += (count++ ? ", " : "") + identifier;
      }
    }
    else if (but.type == ui::ButtonType::Label && !but.str.empty()) {
      if (title.empty() && rows.empty() && pending_label.empty()) {
        title = but.str;
      }
      else {
        flush_label();
        pending_label = but.str;
      }
    }
    else if (but.type == ui::ButtonType::But) {
      const bool is_default = (but.flag & ui::BUT_ACTIVE_DEFAULT) != 0;
      if (!button_named(but, {"Cancel"}) && (confirm_index == -1 || is_default)) {
        confirm_index = int(i);
        confirm = but.str;
        confirm_default = is_default;
      }
    }
  }
  (void)confirm_default;
  (void)confirm_index;
  /* (A line of text left at the end, before the buttons, is part of the dialog.) */
  flush_label();
  std::string set = "{\n  \"root\": \"node\", \"needs\": \"\",\n  \"sections\": [\n    {\n"
                    "      \"id\": \"SHARIT_PT_operator_dialog\", \"hide_header\": true,\n"
                    "      \"rows\": [\n        " +
                    rows + "\n      ]\n    }\n  ]\n}\n";
  if (std::any_of(runs.begin(), runs.end(), [](const auto &r) { return !r.first.empty(); })) {
    /* -=S=-: settings of other data-blocks: each run a section of its own, no header, in the
     * dialog's order. */
    std::string children;
    int n = 0;
    for (const auto &[data, run_rows] : runs) {
      children += std::string(n ? ",\n" : "") + "    {\"id\": \"SHARIT_PT_operator_dialog_" +
                  std::to_string(n) + "\", \"hide_header\": true" +
                  (data.empty() ? "" : ", \"data\": \"" + json_text(data) + "\"") +
                  ", \"rows\": [" + run_rows + "]}";
      n++;
    }
    set = "{\n  \"root\": \"node\", \"needs\": \"\",\n  \"sections\": [\n" + children +
          "\n  ]\n}\n";
  }
  /* One set per distinct dialog, named by what it holds: the engine keeps a parsed set by its
   * name, so a name used again for other rows would show the earlier dialog's. */
  const std::string set_name = "sharit_operator_dialog_" +
                               std::to_string(std::hash<std::string>{}(set));
  panel_set_register(set_name, set);
  RegionRef region = p.region;
  wmWindow *win = p.win;
  ScrArea *ctx_area = p.handle()->ctx_area;
  ARegion *ctx_region = p.handle()->ctx_region;
  g_settings_region = region;
  described = "settings [" + described + "]";
  trace("popup: an operator's settings, native sheet (\"%s\", %s)", title.c_str(),
        described.c_str());
  /* What the sheet's rows are bound to is the operator's properties, for as long as Blender's
   * dialog shows them: each time the rows are built (inside Blender's loop) the dialog as it is
   * then is read again, and the rows are only built when its settings still sit on the same
   * properties. Nothing of the popup's buttons is kept (Blender frees and rebuilds a dialog's
   * block whenever it refreshes), and no reference into this function either: a block keeps a
   * C++ reference as a reference, and `ptr` is one, to a local of the caller (11-23, E's first
   * try: the rows were built on what was left of that stack frame, and the app crashed in
   * `rna_path_parse`). These dialogs have no operator on their handle (`popup_op` is null: the
   * iPad's trace of E's second try), so the properties are the identity. */
  const void *properties = ptr.data;
  trace("popup: settings: properties %p (%s), set %s", properties,
        ptr.type ? RNA_struct_identifier(ptr.type) : "?", set_name.c_str());
  const auto build_rows = [region, win, ctx_area, ctx_region, properties,
                           set_name](const float width)
  {
    /* In Blender's main loop, as every rows host is built. */
    enqueue_edit(nullptr, [=](bContext *C) {
      void *view = nullptr;
      NativePopup *q = find(region);
      wmWindowManager *wm = CTX_wm_manager(C);
      const bool alive = q != nullptr && region_alive(*q) && wm != nullptr;
      /* The dialog's settings now: Blender's own pointer to them, from its block as it is. */
      PointerRNA now = {};
      const ui::Block *block = alive ? region->runtime->uiblocks.first() : nullptr;
      const bool same = block != nullptr && supported_settings(*block, &now) &&
                        now.data == properties;
      trace("popup: settings rows: dialog %s, its settings %s (%p, were %p), struct %s, width %.0f",
            alive ? "alive" : "GONE", same ? "the same" : "NOT the same", now.data, properties,
            now.type ? RNA_struct_identifier(now.type) : "?", width);
      if (same) {
        /* (An operator's own settings, owned here by the window manager; or, a dialog with none
         * of its own (-=S=-, 12-08), the data-block's own pointer Blender gave, with its owner, so
         * the rows' root is found by its name.) */
        const PointerRNA op_ptr = RNA_struct_is_a(now.type, RNA_OperatorProperties) ?
                                      RNA_pointer_create_discrete(&wm->id, now.type, now.data) :
                                      now;
        view = panel_rows_view(set_name.c_str(), op_ptr, win, ctx_area, ctx_region, width);
        trace("popup: settings rows: %s", view ? "built" : "NOT built");
      }
      /* The view to the sheet outside Blender's handling (null: the sheet cancels itself). */
      dispatch_async(dispatch_get_main_queue(), ^{
        settings_sheet_set_rows(view, width);
      });
    });
  };
  /* UIKit work outside Blender's event handling. */
  dispatch_async(dispatch_get_main_queue(), ^{
    const bool shown = settings_sheet_show(
        title, confirm, described, build_rows,
        [region]() { picked_confirm(region); },
        [region]() { cancelled(region); });
    if (!shown) {
      cancelled(region);
    }
  });
}

/** An operator button that opens a web page (the links of Blender's About). */
bool is_link(const ui::Button &but)
{
  return but.optype != nullptr && !but.str.empty() &&
         (STREQ(but.optype->idname, "WM_OT_url_open") ||
          STREQ(but.optype->idname, "WM_OT_url_open_preset"));
}

/** An information dialog: a popup that stays open, made of text and links and nothing else
 * (About: the version, the legal notices, where the source is). Shown as a sheet
 * (`sharit_info_sheet.mm`); what it says stays Blender's own popup's. */
bool supported_info(const ui::Block &block)
{
  if ((block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      ui::block_is_pie_menu(&block) || ui::block_is_menu(&block) ||
      !(block.flag & ui::BLOCK_KEEP_OPEN))
  {
    return false;
  }
  bool text = false, link = false;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    switch (but->type) {
      case ui::ButtonType::Label:
        text = text || !but->str.empty();
        break;
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
      case ui::ButtonType::Image:
        break;
      default:
        if (!is_link(*but)) {
          return false; /* A setting, a button that does something here: a dialog, Blender's. */
        }
        link = true;
        break;
    }
  }
  return text && link;
}

/** The information dialog shown natively now (its hidden region), if any. */
RegionRef g_info_region;

void picked(RegionRef region, size_t index, bool at_valid = false, int at_x = 0, int at_y = 0);
void cancelled(RegionRef region);

/** The block's text and links to the sheet: the first line is its title (or, when an image heads
 * the block, About's S mark, the mark is: -=S=-), a separator starts a new paragraph, a link's id
 * is its button's index in the block. */
void present_info(const ui::Block &block, RegionRef region)
{
  std::string title;
  bool marked = false;
  std::vector<std::string> paragraphs(1);
  std::vector<InfoSheetLink> links;
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    if (but.type == ui::ButtonType::Image && title.empty() && paragraphs.size() == 1 &&
        paragraphs.back().empty())
    {
      marked = true;
      continue;
    }
    if (but.type == ui::ButtonType::Label) {
      if (but.str.empty()) {
        continue;
      }
      if (!marked && title.empty() && paragraphs.size() == 1 && paragraphs.back().empty()) {
        title = but.str;
        continue;
      }
      paragraphs.back() += (paragraphs.back().empty() ? "" : "\n") + but.str;
    }
    else if (is_link(but)) {
      links.push_back({but.str.substr(0, but.str.find(UI_SEP_CHAR)), int(i)});
    }
    else if (ELEM(but.type, ui::ButtonType::Sepr, ui::ButtonType::SeprLine,
                  ui::ButtonType::SeprSpacer))
    {
      if (!paragraphs.back().empty()) {
        paragraphs.emplace_back();
      }
    }
  }
  if (paragraphs.back().empty()) {
    paragraphs.pop_back();
  }
  g_info_region = region;
  trace("popup: an information dialog, native sheet (\"%s\"%s, %d paragraphs, %d links)",
        title.c_str(), marked ? ", the S mark" : "", int(paragraphs.size()), int(links.size()));
  /* UIKit work outside Blender's event handling. */
  dispatch_async(dispatch_get_main_queue(), ^{
    const bool shown = info_sheet_show(
        title, marked, paragraphs, links,
        [region](const int id) { picked(region, size_t(id), false, 0, 0); },
        [region]() { cancelled(region); });
    if (!shown) {
      cancelled(region);
    }
  });
}

NSString *ns(const std::string &s)
{
  return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

/** The kit's items for the block: identifier = the button's index in the block. */
/** The native item for one of Blender's buttons (a menu's or a pie's): its label, shortcut,
 * icon, whether it can be picked, and its tick for a toggle or an enum's value. */
SKEnumItem *item_for(ui::Button &but, const size_t i, const Kind k)
{
  /* Blender's label; a shortcut (shown only with a keyboard) follows its separator. */
  std::string label = but.str;
  std::string shortcut;
  const size_t sep = but.drawstr.find(UI_SEP_CHAR);
  if (sep != std::string::npos) {
    shortcut = but.drawstr.substr(sep + 1);
  }
  const size_t label_sep = label.find(UI_SEP_CHAR);
  if (label_sep != std::string::npos) {
    if (shortcut.empty()) {
      shortcut = label.substr(label_sep + 1);
    }
    label.erase(label_sep);
  }
  if (label.empty()) {
    label = icon_item_name(but); /* (An icon grid's item: by its name, with its icon.) */
  }
  const std::string icon = but.icon ? icon_name(int(but.icon)) : std::string();
  SKEnumItem *item = [SKEnumItem itemWithIdentifier:[NSString stringWithFormat:@"%zu", i]
                                               name:ns(label)
                                               icon:icon.empty() ? nil : ns(icon)];
  item.shortcut = shortcut.empty() ? nil : ns(shortcut);
  item.enabled = !(but.flag & ui::BUT_DISABLED);
  /* A submenu's row: the kit shows its arrow and opens it beside the row (a tap, or a hover
   * that rests on it). Blender builds the submenu when it is asked for (#picked). */
  item.opensSubmenu = (k == Kind::Submenu);
  if (k == Kind::Toggle) {
    PointerRNA ptr = but.rnapoin;
    if (but.type == ui::ButtonType::Row) {
      item.checked = RNA_property_enum_get(&ptr, but.rnaprop) == int(but.hardmax);
      return item;
    }
    bool on = RNA_property_array_check(but.rnaprop) ?
                  RNA_property_boolean_get_index(&ptr, but.rnaprop, std::max(but.rnaindex, 0)) :
                  RNA_property_boolean_get(&ptr, but.rnaprop);
    if (ELEM(but.type, ui::ButtonType::ToggleN, ui::ButtonType::IconToggleN,
             ui::ButtonType::CheckboxN))
    {
      on = !on;
    }
    item.checked = on;
  }
  return item;
}

NSArray<SKEnumItem *> *items_for(bContext *C, ui::Block &block)
{
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  const bool only_text = text_only(block);
  if (only_text) {
    for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
      if (but->type == ui::ButtonType::Label && but->str == RPT_("No menu items found")) {
        /* Quick Favorites with none yet (`screen_user_menu.cc`). Its second line says "Right
         * click on buttons", which Touch has no way to do (and no Add to Quick Favorites in its
         * hold menus): the state only, in Touch's words (the master, 12-06; HIG). */
        SKEnumItem *line = [SKEnumItem itemWithIdentifier:@""
                                                     name:@"No Quick Favorites Yet"
                                                     icon:nil];
        line.enabled = NO;
        [items addObject:line];
        return items;
      }
    }
  }
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    const Kind k = kind_of(but);
    if (k == Kind::Separator) {
      [items addObject:[SKEnumItem separatorWithName:nil]];
      continue;
    }
    if (k == Kind::Heading && only_text) {
      /* Nothing to pick: its text as dimmed rows (a tap on one does nothing). */
      SKEnumItem *line = [SKEnumItem itemWithIdentifier:@"" name:ns(but.str) icon:nil];
      line.enabled = NO;
      [items addObject:line];
      continue;
    }
    if (k == Kind::Heading) {
      [items addObject:[SKEnumItem separatorWithName:ns(but.str)]];
      continue;
    }
    if (k == Kind::Skip) {
      continue;
    }
    [items addObject:item_for(but, i, k)];
  }
  (void)C;
  return items;
}

/** Blender's handler closes the popup on its next event; one is sent now. */
void close_through_blender(NativePopup &p, const int retval)
{
  trace("popup: closing through Blender (%s)", retval == ui::RETURN_OK ? "ok" : "cancel");
  p.handle()->menuretval = retval;
  if (p.win) {
    WM_event_add_mousemove(p.win);
  }
}

/** Runs `fn` with the context Blender's popup handler gives its buttons. */
void in_popup_context(bContext *C, NativePopup &p, const std::function<void()> &fn)
{
  const door::Scope scope(
      C, door::Where::given(p.win, p.handle()->ctx_area, p.handle()->ctx_region, p.region));
  fn();
}

/** The native menu's pick: Blender's button, as a click on it in the menu would run it. */
void picked(RegionRef region, const size_t index, const bool at_valid, const int at_x,
            const int at_y)
{
  enqueue_edit(nullptr, [region, index, at_valid, at_x, at_y](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p) || p->handle()->region == nullptr) {
      return;
    }
    if (at_valid && p->win) {
      /* Where the finger picked: what the item opens next (a confirmation, an operator's
       * settings) opens there, as under the pointer on the desktop. */
      p->win->runtime->eventstate->xy[0] = at_x;
      p->win->runtime->eventstate->xy[1] = at_y;
    }
    ui::Block *block = region->runtime->uiblocks.first();
    if (block == nullptr || int64_t(index) >= block->buttons_ptrs.size()) {
      close_through_blender(*p, ui::RETURN_CANCEL);
      return;
    }
    ui::Button *but = block->buttons_ptrs[int64_t(index)].get();
    trace("popup: picked #%zu: type %d \"%s\" operator %s%s%s", index, int(but->type),
          but->str.c_str(), but->optype ? but->optype->idname : "-",
          (but->flag & ui::BUT_DISABLED) ? " (disabled)" : "",
          (but->optype && !WM_operator_poll(C, but->optype)) ? " (poll fails here)" : "");
    if (kind_of(*but) == Kind::Submenu) {
      /* Blender opens the submenu from this (hidden) menu's button, as a click on it does; the
       * submenu comes through the hook again and shows natively as this menu's child. Picking
       * in it closes both through Blender's own path (a submenu's return closes its parent). */
      /* The button made active (as the pointer over it does), then Return, which Blender's
       * menu handler gives the active button: a submenu button opens on it. (Blender's
       * `button_activate_event` doesn't open these: their handler ignores its event.) */
      if (but->flag & ui::BUT_DISABLED) {
        close_through_blender(*p, ui::RETURN_CANCEL);
        return;
      }
      g_opening_child_of = region;
      g_opening_title = but->str.substr(0, but->str.find(UI_SEP_CHAR));
      g_opening_index = index;
      p->opening_ticks = 1;
      p->opening_time = BLI_time_now_seconds();
      /* In the popup's window and context (this runs between events, with no window set:
       * leaving a button clears its tooltip, which needs one). */
      in_popup_context(C, *p, [&]() {
        ui::Button *old = ui::region_find_active_but(region);
        if (old != nullptr && old != but) {
          ui::button_active_free(C, old);
        }
        if (ui::region_find_active_but(region) != but) {
          ui::button_activate_over(C, region, but);
        }
      });
      wmEvent event = *p->win->runtime->eventstate;
      event.type = EVT_RETKEY;
      event.val = KM_PRESS;
      event.flag = eWM_EventFlag(0);
      event.modifier = wmEventModifierFlag(0);
      event.custom = 0;
      event.customdata = nullptr;
      event.customdata_free = false;
      event.utf8_buf[0] = '\0';
      WM_event_add(p->win, &event);
      trace("popup: submenu \"%s\" (type %d): asked of Blender", but->str.c_str(),
            int(but->type));
      return;
    }
    in_popup_context(C, *p, [&]() {
      /* Another row's submenu is open beside this menu: it closes first, as when the pointer
       * leaves its row for this one (Blender closes a submenu with its button's activation). */
      ui::Button *old = ui::region_find_active_but(region);
      if (old != nullptr && old != but) {
        ui::button_active_free(C, old);
      }
      /* A row that starts a tool running on from the cursor (Bevel, Inset: an operator with a
       * modal part): its start is prepared (the cursor beside the selection, not where the
       * finger picked the row). Not for the other rows: what they open (a confirmation, an
       * operator's settings) opens where the finger picked. */
      if (but->optype != nullptr && but->optype->modal != nullptr) {
        door::tool_start(C);
      }
      /* A menu a native control opened (the window bar's, the header's) stands in for the menu
       * Blender's header button opens, which runs its rows' operators with invoke. Opened by
       * `wm.call_menu` (no button), Blender's popup menu gives its rows exec (`popup_menu`'s
       * default for menus of an operator's options): an operator with only an invoke (About,
       * Splash Screen) then ran nothing, and one with both skipped its invoke (a confirmation, a
       * file browser). Only that default is changed; a context the menu's draw set stays. */
      if (!CGRectIsNull(p->anchor) && but->optype != nullptr &&
          but->opcontext == wm::OpCallContext::ExecRegionWin)
      {
        but->opcontext = wm::OpCallContext::InvokeRegionWin;
      }
      ui::button_execute(C, region, but);
    });
    close_through_blender(*p, ui::RETURN_OK);
  });
}

/** A question's button picked in the native alert: Blender's button is run as a click runs it.
 * Its function is run by Blender's handler on that handler's next pass, and closes the popup
 * itself (closing it first would free what the function is given), so nothing is closed here. */
void picked_question(RegionRef region, const size_t index)
{
  enqueue_edit(nullptr, [region, index](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p) || p->handle()->region == nullptr) {
      return;
    }
    ui::Block *block = region->runtime->uiblocks.first();
    if (block == nullptr || int64_t(index) >= block->buttons_ptrs.size()) {
      close_through_blender(*p, ui::RETURN_CANCEL);
      return;
    }
    ui::Button *but = block->buttons_ptrs[int64_t(index)].get();
    trace("popup: a question's button picked: \"%s\"", but->str.c_str());
    in_popup_context(C, *p, [&]() { ui::button_execute(C, region, but); });
    if (NativePopup *q = find(region)) {
      q->executed_ticks = 1;
      if (q->win) {
        WM_event_add_mousemove(q->win);
      }
    }
  });
}

/** A settings sheet's confirm button: Blender's own confirm button of the dialog as it is now
 * (its block is rebuilt on every refresh, so the button is looked up then, not kept): the
 * default one, else the first that isn't Cancel. No such button: cancelled. */
void picked_confirm(RegionRef region)
{
  enqueue_edit(nullptr, [region](bContext * /*C*/) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p)) {
      return;
    }
    const ui::Block *block = region->runtime->uiblocks.first();
    int index = -1;
    for (int64_t i = 0; block && i < block->buttons_ptrs.size(); i++) {
      const ui::Button &but = *block->buttons_ptrs[i];
      if (but.type != ui::ButtonType::But || but.rnaprop != nullptr || but.str.empty() ||
          button_named(but, {"Cancel"}))
      {
        continue;
      }
      if (index == -1 || (but.flag & ui::BUT_ACTIVE_DEFAULT)) {
        index = int(i);
      }
    }
    if (index >= 0) {
      picked_question(region, size_t(index));
    }
    else {
      cancelled(region);
    }
  });
}

/** The native menu's open submenu is to close (the pointer rested on another of its rows):
 * Blender closes a submenu when its button stops being the active one. The menu stays. */
void submenu_close(RegionRef region)
{
  enqueue_edit(nullptr, [region](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p) || p->handle()->region == nullptr || p->handle()->menuretval)
    {
      return;
    }
    if (g_opening_child_of == region) {
      g_opening_child_of = nullptr;
      g_opening_title.clear();
    }
    p->opening_ticks = 0;
    in_popup_context(C, *p, [&]() {
      if (ui::Button *active = ui::region_find_active_but(region)) {
        ui::button_active_free(C, active);
      }
    });
    trace("popup: the open submenu closed (its row is no longer the one rested on)");
  });
}

/** A submenu Blender opened that gets no native menu (its row is no longer the one asked for):
 * it closes alone; its parent's menu stays. */
void cancelled_submenu_only(RegionRef region)
{
  enqueue_edit(nullptr, [region](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p)) {
      return;
    }
    NativePopup *pp = p->parent ? find(p->parent) : nullptr;
    if (pp != nullptr && region_alive(*pp) && pp->handle()->region != nullptr) {
      pp->keeps_menu = true;
      ARegion *parent_region = pp->region;
      in_popup_context(C, *pp, [&]() {
        if (ui::Button *active = ui::region_find_active_but(parent_region)) {
          ui::button_active_free(C, active);
        }
      });
    }
    else {
      close_through_blender(*p, ui::RETURN_CANCEL);
    }
  });
}

void cancelled(RegionRef region)
{
  enqueue_edit(nullptr, [region](bContext *) {
    NativePopup *p = find(region);
    if (p && region_alive(*p)) {
      RegionRef parent = p->parent;
      close_through_blender(*p, ui::RETURN_CANCEL);
      /* A cancelled submenu: Blender would go back to its parent, which is hidden here (its
       * native menu went when the item was picked). The parent closes too. */
      if (NativePopup *pp = parent ? find(parent) : nullptr) {
        if (region_alive(*pp)) {
          close_through_blender(*pp, ui::RETURN_CANCEL);
        }
      }
    }
  });
}

/* -------------------------------------------------------------------- */
/** \name Pies
 *
 * Blender's pie menu shown as the kit's (`SKPieMenu`): Blender's own pie stays open, unseen, as a
 * menu's does; a pick runs Blender's button. What the native pie points at is kept as Blender's
 * active button, so a pie opened by holding a key picks it when the key is let go, by Blender's
 * own handler (`pie_handler`).
 * \{ */

/** The pie shown natively now (one at a time): Blender's own pie's region. */
RegionRef g_pie_region;
__weak SKPieMenu *g_pie_view = nil;
/** The direction the native pie pointed at when last looked at (#pie_tick): the kit's, -1 none. */
int g_pie_pointed = -1;
/** Where the next pie opens (the puck's hold: under the finger), in the window's points. */
CGPoint g_pie_at = {0.0, 0.0};
CFTimeInterval g_pie_at_time = 0.0;
/** The pie shown follows Blender's pointer (opened by a key, not at a place given: #g_pie_at),
 * and the pointer has moved since it opened. */
bool g_pie_follows_pointer = false;
bool g_pie_pointer_moved = false;

/** Blender's direction as the kit's slot: W, E, S, N, NW, NE, SW, SE (the order Blender's pie
 * layout fills them in). */
int pie_slot(const ui::RadialDirection dir)
{
  switch (dir) {
    case ui::UI_RADIAL_W:
      return 0;
    case ui::UI_RADIAL_E:
      return 1;
    case ui::UI_RADIAL_S:
      return 2;
    case ui::UI_RADIAL_N:
      return 3;
    case ui::UI_RADIAL_NW:
      return 4;
    case ui::UI_RADIAL_NE:
      return 5;
    case ui::UI_RADIAL_SW:
      return 6;
    case ui::UI_RADIAL_SE:
      return 7;
    default:
      return -1;
  }
}

/** A pie the kit's pie can show: every button in one of the eight directions, one to a
 * direction, each an item or a toggle. A pie with several buttons in one direction (a column, a
 * box), a submenu or another control stays Blender's. `r_buttons`: the button's index for each
 * of the kit's slots, or -1. */
bool supported_pie(const ui::Block &block, int r_buttons[8], const bool say_why = false)
{
  std::fill_n(r_buttons, 8, -1);
  if (!ui::block_is_pie_menu(&block) || block.pie_data == nullptr ||
      (block.flag & (ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      SHARIT_DEV_SWITCH("touch_pies_off_"))
  {
    return false;
  }
  int count = 0;
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    const Kind k = kind_of(but);
    const int slot = pie_slot(but.pie_dir);
    if (k == Kind::Separator || but.type == ui::ButtonType::Label) {
      if (slot >= 0 && k == Kind::Heading) {
        if (say_why) {
          trace("popup: a pie stays Blender's: a label in a direction (\"%s\")", but.str.c_str());
        }
        return false;
      }
      continue; /* (An empty direction, a spacer, the pie's title.) */
    }
    if (slot < 0 || (k != Kind::Item && k != Kind::Toggle) || r_buttons[slot] != -1) {
      if (say_why) {
        trace("popup: a pie stays Blender's: button type %d \"%s\" (%s)", int(but.type),
              but.str.c_str(),
              slot < 0 ? "in no direction" :
              r_buttons[slot] != -1 ? "a second one in its direction" :
                                      "not an item");
      }
      return false;
    }
    r_buttons[slot] = int(i);
    count++;
  }
  return count > 0;
}

/** The native pie's pick: Blender's button, as a click on it in the pie runs it. */
void picked_pie(RegionRef region, const size_t index)
{
  enqueue_edit(nullptr, [region, index](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || !region_alive(*p) || p->handle()->region == nullptr) {
      return;
    }
    ui::Block *block = region->runtime->uiblocks.first();
    if (block == nullptr || int64_t(index) >= block->buttons_ptrs.size()) {
      close_through_blender(*p, ui::RETURN_CANCEL);
      return;
    }
    ui::Button *but = block->buttons_ptrs[int64_t(index)].get();
    trace("popup: pie picked #%zu: type %d \"%s\" operator %s", index, int(but->type),
          but->str.c_str(), but->optype ? but->optype->idname : "-");
    in_popup_context(C, *p, [&]() {
      /* (What the pie pointed at is Blender's active button, #pie_tick: let go of first,
       * without running it, so the pick runs once.) */
      if (ui::Button *active = ui::region_find_active_but(region)) {
        ui::button_active_free(C, active);
      }
      ui::button_execute(C, region, but);
    });
    close_through_blender(*p, ui::RETURN_OK);
  });
}

void present_pie(ui::Block &block, const NativePopup &p, const int buttons[8])
{
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  int last = -1, count = 0;
  for (int slot = 0; slot < 8; slot++) {
    if (buttons[slot] >= 0) {
      last = slot;
      count++;
    }
  }
  for (int slot = 0; slot <= last; slot++) {
    if (buttons[slot] < 0) {
      [items addObject:[SKEnumItem separatorWithName:nil]]; /* (An empty direction.) */
      continue;
    }
    ui::Button &but = *block.buttons_ptrs[buttons[slot]];
    [items addObject:item_for(but, size_t(buttons[slot]), kind_of(but))];
  }
  const char *pie_title = block.pie_data->title;
  NSString *title = (pie_title && pie_title[0]) ? ns(std::string(pie_title)) : nil;
  RegionRef region = p.region;
  UIWindow *blender = blender_window();
  /* Where: the place given (the puck's hold), else the pointer, where Blender opens its own. */
  const bool at_given = CACurrentMediaTime() - g_pie_at_time < 1.5;
  const CGPoint at = g_pie_at;
  g_pie_at_time = 0.0;
  const CGFloat s = (p.win && blender) ? CGFloat(WM_window_native_pixel_x(p.win)) /
                                             MAX(blender.bounds.size.width, 1.0) :
                                         1.0;
  const CGPoint at_pointer = CGPointMake(
      CGFloat(p.xy[0]) / s,
      p.win ? CGFloat(WM_window_native_pixel_y(p.win) - p.xy[1]) / s : 0.0);
  g_pie_region = region;
  g_pie_view = nil;
  g_pie_pointed = -1;
  g_pie_follows_pointer = !at_given;
  g_pie_pointer_moved = false;
  trace("popup: native pie (%d items%s)", count, at_given ? ", at the place given" : "");
  /* UIKit work outside Blender's event handling. */
  dispatch_async(dispatch_get_main_queue(), ^{
    UIView *container = native_container();
    if (g_pie_region != region) {
      return; /* (Closed already.) */
    }
    if (container == nil) {
      cancelled(region);
      return;
    }
    const CGPoint point = at_given ? [container convertPoint:at fromView:nil] : at_pointer;
    __block BOOL done = NO;
    SKPieMenu *pie = [SKPieMenu presentItems:items
                                       title:title
                                     atPoint:point
                                      inView:container
                                     handler:^(SKEnumItem *item) {
                                       done = YES;
                                       picked_pie(region, size_t(item.identifier.integerValue));
                                     }];
    pie.onCancel = ^{
      if (!done) {
        cancelled(region);
      }
    };
    g_pie_view = pie;
  });
}

/** Each main-loop tick: the direction the native pie points at is made Blender's active button
 * (none: none), as the pointer over an item does in Blender's own pie. */
void pie_tick()
{
  if (g_pie_region == nullptr) {
    return;
  }
  SKPieMenu *pie = g_pie_view;
  const int pointed = pie ? int(pie.pointedDirection) : -1;
  if (pointed == g_pie_pointed) {
    return;
  }
  g_pie_pointed = pointed;
  RegionRef region = g_pie_region;
  enqueue_edit(nullptr, [region, pointed](bContext *C) {
    NativePopup *p = find(region);
    if (p == nullptr || region != g_pie_region || !region_alive(*p) || p->handle()->menuretval) {
      return;
    }
    ui::Block *block = region->runtime->uiblocks.first();
    int buttons[8];
    if (block == nullptr || !supported_pie(*block, buttons)) {
      return;
    }
    ui::Button *want = (pointed >= 0 && pointed < 8 && buttons[pointed] >= 0) ?
                           block->buttons_ptrs[buttons[pointed]].get() :
                           nullptr;
    if (want && (want->flag & ui::BUT_DISABLED)) {
      want = nullptr;
    }
    in_popup_context(C, *p, [&]() {
      ui::Button *old = ui::region_find_active_but(region);
      if (old == want) {
        return;
      }
      if (old) {
        ui::button_active_free(C, old);
      }
      if (want) {
        ui::button_activate_over(C, region, want);
        /* (No tooltip of Blender's for the unseen button.) */
        WM_tooltip_clear(C, p->win);
      }
    });
  });
}

/** A pie opened by holding a key (a hardware keyboard) follows the pointer as Blender's own
 * does: the pointer's moves, held from Blender's unseen pie (#popup_event_held), go to the
 * native pie, which points the way the pointer went. Not once the pie waits for a tap
 * (Blender's click style), and not for a pie opened at a place given. */
void pie_pointer_moved(const NativePopup &p, const wmEvent *event)
{
  const ui::Block *block = p.region->runtime->uiblocks.first();
  SKPieMenu *pie = g_pie_view;
  UIWindow *blender = blender_window();
  if (!g_pie_follows_pointer || block == nullptr || block->pie_data == nullptr || pie == nil ||
      blender == nil || p.win == nullptr || (block->pie_data->flags & ui::PIE_CLICK_STYLE) ||
      !ISKEYBOARD(block->pie_data->event_type))
  {
    return;
  }
  if (!g_pie_pointer_moved) {
    if (std::abs(event->xy[0] - p.xy[0]) + std::abs(event->xy[1] - p.xy[1]) < 4) {
      return; /* (A move with no way gone: one Blender sends itself.) */
    }
    g_pie_pointer_moved = true;
  }
  const CGFloat s = CGFloat(WM_window_native_pixel_x(p.win)) / MAX(blender.bounds.size.width, 1.0);
  const CGPoint in_blender = CGPointMake(
      CGFloat(event->xy[0]) / s, CGFloat(WM_window_native_pixel_y(p.win) - event->xy[1]) / s);
  [pie trackPointInWindow:[blender convertPoint:in_blender toView:nil]];
}

/** The native pie goes (Blender closed its own some other way, or a file load). */
void pie_view_close()
{
  SKPieMenu *pie = g_pie_view;
  g_pie_view = nil;
  if (pie != nil) {
    pie.onCancel = nil;
    if (SKPopover.currentContent == pie) {
      [SKPopover dismissCurrentAnimated:YES];
    }
  }
}

/** \} */

}  // namespace

/** The native menus shown, by their Blender region's serial (so Blender closing one closes it;
 * the address would name the next popup made there). */
static NSMutableDictionary<NSNumber *, SKMenuPopover *> *g_menus;

static NSNumber *menu_key(const RegionRef &region)
{
  return @(region.serial());
}

namespace blender::ed::sharit {

static void context_menu_for_item(NSNumber *key, SKMenuPopover *menu, SKEnumItem *item);

/** Registers the file-load callback once (below, with what it calls). */
void watch_loads_once();

void popups_anchor_next(UIView *view)
{
  g_anchor_view = view;
  g_anchor_time = CACurrentMediaTime();
}

bool popups_anchor_peek(double r_rect[4])
{
  /* The native control just tapped, in the container's points (x, y from the top left, width,
   * height): what it opens that Blender draws is placed from it (#popups_place_newest). */
  UIView *view = g_anchor_view;
  UIView *container = native_container();
  if (view == nil || view.window == nil || container == nil ||
      CACurrentMediaTime() - g_anchor_time > 1.5)
  {
    return false;
  }
  const CGRect r = [view convertRect:view.bounds toView:container];
  r_rect[0] = r.origin.x;
  r_rect[1] = r.origin.y;
  r_rect[2] = r.size.width;
  r_rect[3] = r.size.height;
  return true;
}

static bool g_finger_enter_off = false;

void finger_enter_dev_off(const bool off)
{
  g_finger_enter_off = off;
}

bool finger_move_enters_button()
{
  return !g_finger_enter_off && U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active() &&
         WM_ios_touch_last_is_finger();
}

/* Development (anchor check): which line last answered, and how often it was asked. */
static int g_skip_reason = 0;
static int g_skip_asked = 0;

static bool skips_text_entry_on_open(const bContext *C,
                                    const ARegion *region,
                                    const ui::Block *block)
{
  if (U.interface_style.style != USER_INTERFACE_STYLE_TOUCH || !frame_active()) {
    g_skip_reason = 1;
    return false;
  }
  if (region == nullptr || block == nullptr || region->regiontype != RGN_TYPE_TEMPORARY) {
    g_skip_reason = 2;
    return false; /* Popups only. */
  }
  /* With a hardware keyboard too: the text entry's bar would still lie across the popup. */
  if (block->flag & ui::BLOCK_SEARCH_MENU) {
    g_skip_reason = 4;
    return false; /* A search: there to be typed in. */
  }
  /* Only a field Blender marks as always typing comes here, and only popups with other content
   * have one (the brush and asset popup). No count of that content: on the popup's first layout
   * its assets aren't loaded yet. */
  /* Once the user taps the field in this popup it is Blender's own again (in text entry from
   * then on, the list filtering on every keystroke), until the popup closes. The tap is read
   * from the window's last press: one made after the popup was first seen, on the field. */
  static uint32_t seen_serial = 0; /* (The popup's region by its serial: F2.) */
  static int seen_press[2] = {0, 0};
  static bool tapped = false;
  wmWindow *win = CTX_wm_window(C);
  if (win == nullptr) {
    g_skip_reason = 5;
    return true;
  }
  const wmEvent *state = win->runtime->eventstate;
  /* This is only asked while the field isn't in text entry, so after a tap the same address
   * here again is a new popup at a freed one's place. */
  if (region->runtime->serial != seen_serial || tapped) {
    seen_serial = region->runtime->serial;
    seen_press[0] = state->prev_press_xy[0];
    seen_press[1] = state->prev_press_xy[1];
    tapped = false;
  }
  if (!tapped && state->prev_press_type == LEFTMOUSE &&
      (state->prev_press_xy[0] != seen_press[0] || state->prev_press_xy[1] != seen_press[1]))
  {
    for (const std::unique_ptr<ui::Button> &but : block->buttons_ptrs) {
      if (!(but->flag & ui::BUT_FORCE_SEMI_MODAL_ACTIVE)) {
        continue;
      }
      rctf rect;
      ui::block_to_window_rctf(region, block, &rect, &but->rect);
      if (BLI_rctf_isect_pt(&rect, float(state->prev_press_xy[0]), float(state->prev_press_xy[1])))
      {
        tapped = true;
      }
    }
    if (!tapped) {
      /* A press elsewhere: the next one is compared against this. */
      seen_press[0] = state->prev_press_xy[0];
      seen_press[1] = state->prev_press_xy[1];
    }
  }
  g_skip_reason = 6;
  return !tapped;
}

bool popup_skips_text_entry_on_open(const bContext *C,
                                    const ARegion *region,
                                    const ui::Block *block)
{
  g_skip_asked++;
  return skips_text_entry_on_open(C, region, block);
}

void popups_skip_report(int *r_reason, int *r_asked)
{
  *r_reason = g_skip_reason;
  *r_asked = g_skip_asked;
}

int popups_text_entry(bContext *C, const bool end, rcti *r_field)
{
  /* Development (anchor check): whether a field of one of Blender's popups in the main window
   * is in text entry (1) or not (0), the first text or search field's rectangle in window
   * pixels (empty: none), and with `end` the entry ended. */
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  int active_entry = 0;
  if (r_field) {
    BLI_rcti_init(r_field, 0, 0, 0, 0);
  }
  if (screen == nullptr) {
    return 0;
  }
  const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
  /* (Through the door: the window as the context's, put back when this returns.) */
  const door::Scope scope(C, door::Where::given(win, nullptr, nullptr));
  for (ARegion &region : screen->regionbase) {
    if (&region == tooltip || find(&region) != nullptr) {
      continue;
    }
    for (ui::Block &block : region.runtime->uiblocks) {
      for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
        if (r_field && BLI_rcti_is_empty(r_field) &&
            ELEM(but->type, ui::ButtonType::Text, ui::ButtonType::SearchMenu))
        {
          rctf rect;
          ui::block_to_window_rctf(&region, &block, &rect, &but->rect);
          BLI_rcti_init(r_field, int(rect.xmin), int(rect.xmax), int(rect.ymin), int(rect.ymax));
        }
      }
    }
    /* In text entry: the active button while it is being edited (a button under the pointer is
     * active too, only highlighted), or a field Blender keeps "semi-modal active" (its state is
     * kept beside the active button's, so the active-button lookup doesn't see it). */
    for (ui::Block &block : region.runtime->uiblocks) {
      for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
        if (ELEM(but->type, ui::ButtonType::Text, ui::ButtonType::SearchMenu) &&
            (ui::button_is_editing(but.get()) || but->semi_modal_state))
        {
          active_entry = 1;
          if (end) {
            if (but->semi_modal_state) {
              ui::button_semi_modal_state_free(C, but.get());
            }
            else {
              ui::button_active_free(C, but.get());
            }
          }
        }
      }
    }
  }
  return active_entry;
}

void popups_place_newest(bContext *C,
                         wmWindow *win,
                         const rcti *control,
                         const float pixels_per_point)
{
  /* Blender's newest popup in `win` (the one the control's operator just opened) goes under the
   * control, centred on it; for a control in the left or right column, beside it; inside the
   * window. Moved with Blender's own popup move (as a dragged popup is). */
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return;
  }
  const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
  ARegion *popup = nullptr;
  for (ARegion &region : screen->regionbase) {
    if (&region != tooltip && find(&region) == nullptr) {
      popup = &region;
    }
  }
  ui::Block *block = popup ? popup->runtime->uiblocks.first() : nullptr;
  if (block == nullptr || (block->flag & ui::BLOCK_PIE_MENU)) {
    return;
  }
  (void)C;
  rcti rect;
  rect.xmin = popup->winrct.xmin + int(block->rect.xmin);
  rect.xmax = popup->winrct.xmin + int(block->rect.xmax);
  rect.ymin = popup->winrct.ymin + int(block->rect.ymin);
  rect.ymax = popup->winrct.ymin + int(block->rect.ymax);
  const int w = WM_window_native_pixel_x(win), h = WM_window_native_pixel_y(win);
  const int gap = int(10.0f * pixels_per_point), edge = int(8.0f * pixels_per_point);
  const int width = BLI_rcti_size_x(&rect), height = BLI_rcti_size_y(&rect);
  int x = 0, top = 0;
  if (control->xmax < int(90.0f * pixels_per_point)) {
    x = control->xmax + gap; /* Left column: to its right. */
    top = control->ymax;
  }
  else if (control->xmin > w - int(90.0f * pixels_per_point)) {
    x = control->xmin - gap - width; /* Right column: to its left. */
    top = control->ymax;
  }
  else if (height > control->ymin - gap - edge) {
    /* Too tall to hang under the control: beside it, from the top of the room. */
    x = (control->xmin - gap - width >= edge) ? control->xmin - gap - width : control->xmax + gap;
    top = h - edge;
  }
  else {
    x = BLI_rcti_cent_x(control) - width / 2;
    top = control->ymin - gap;
  }
  x = std::clamp(x, edge, std::max(edge, w - edge - width));
  top = std::clamp(top, std::min(h - edge, edge + height), h - edge);
  const int mdiff[2] = {x - rect.xmin, top - rect.ymax};
  if (mdiff[0] == 0 && mdiff[1] == 0) {
    return;
  }
  ui::popup_translate(popup, mdiff);
  for (ui::Block &b : popup->runtime->uiblocks) {
    if (b.handle) {
      b.handle->popup_create_vars.event_xy[0] += mdiff[0];
      b.handle->popup_create_vars.event_xy[1] += mdiff[1];
    }
  }
  /* The pointer inside it (Blender put the popup at the pointer; it stays so). */
  win->runtime->eventstate->xy[0] = x + width / 2;
  win->runtime->eventstate->xy[1] = top - std::min(height / 2, int(30.0f * pixels_per_point));
}

int popups_blender_rects(rcti *r_rects, const int rects_num, bool *r_other_window)
{
  /* Blender's own popups in the main window (not the tooltip, not the menus shown natively):
   * each one's drawn rectangle in window pixels. */
  int n = 0;
  *r_other_window = false;
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return 0;
  }
  for (wmWindow &win : wm->windows) {
    const bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
    for (const ARegion &region : screen->regionbase) {
      if (&region == tooltip || popup_is_native(&region)) {
        continue;
      }
      if (&win != wm->windows.first()) {
        *r_other_window = true;
        continue;
      }
      rcti rect = region.winrct;
      if (const ui::Block *block = region.runtime->uiblocks.first()) {
        rect.xmin = region.winrct.xmin + int(block->rect.xmin);
        rect.xmax = region.winrct.xmin + int(block->rect.xmax);
        rect.ymin = region.winrct.ymin + int(block->rect.ymin);
        rect.ymax = region.winrct.ymin + int(block->rect.ymax);
      }
      if (n < rects_num) {
        r_rects[n] = rect;
      }
      n++;
    }
  }
  return n;
}

bool popups_dev_pick(const char *label)
{
  /* Development (dock check): the item whose label starts with `label` in the native menu that
   * shows now, picked as a tap on it picks it. */
  for (auto it = g_native.rbegin(); it != g_native.rend(); ++it) {
    if (it->handed_off || !region_alive(*it)) {
      continue;
    }
    ui::Block *block = it->region->runtime->uiblocks.first();
    if (block == nullptr) {
      return false;
    }
    for (size_t i = 0; i < size_t(block->buttons_ptrs.size()); i++) {
      const ui::Button &but = *block->buttons_ptrs[int64_t(i)];
      if (kind_of(but) != Kind::Skip && but.str.rfind(label, 0) == 0) {
        picked(it->region, i);
        return true;
      }
    }
    return false;
  }
  return false;
}

/* Development (the bench's popup key test, `test_popup_keys.py`): a native popup's key kept
 * across its close and the next popup, to show the next one is never taken for it. */
static RegionRef g_dev_remembered;
static uintptr_t g_dev_remembered_address = 0;

static NativePopup *dev_newest()
{
  for (auto it = g_native.rbegin(); it != g_native.rend(); ++it) {
    if (!it->handed_off && region_alive(*it)) {
      return &*it;
    }
  }
  return nullptr;
}

std::string popups_dev_key_probe(const std::string &op)
{
  if (op == "remember") {
    NativePopup *p = dev_newest();
    if (p == nullptr) {
      return "none";
    }
    g_dev_remembered = p->region;
    g_dev_remembered_address = uintptr_t(p->region.get());
    return "remembered";
  }
  if (op == "cancel") {
    return popups_dev_cancel_last() ? "cancelled" : "none";
  }
  if (op.rfind("pick_remembered:", 0) == 0) {
    /* The item of that label in the newest popup, picked through the remembered key: as a tap
     * on the remembered popup's native menu would, had it stayed up after its popup closed. */
    const std::string label = op.substr(16);
    NativePopup *p = dev_newest();
    ui::Block *block = p ? p->region->runtime->uiblocks.first() : nullptr;
    if (block == nullptr) {
      return "none";
    }
    for (size_t i = 0; i < size_t(block->buttons_ptrs.size()); i++) {
      const ui::Button &but = *block->buttons_ptrs[int64_t(i)];
      if (kind_of(but) != Kind::Skip && but.str.rfind(label, 0) == 0) {
        picked(g_dev_remembered, i);
        return "asked";
      }
    }
    return "no item";
  }
  /* "state" */
  NativePopup *p = dev_newest();
  const uintptr_t newest = p ? uintptr_t(p->region.get()) : 0;
  return std::string("remembered_resolves ") + (g_dev_remembered.get() != nullptr ? "1" : "0") +
         " same_address " +
         (newest != 0 && newest == g_dev_remembered_address ? "1" : "0") + " newest_is_remembered " +
         (p != nullptr && p->region == g_dev_remembered ? "1" : "0") + " open " +
         std::to_string(p != nullptr ? 1 : 0);
}

void popups_pie_at_next(const double x, const double y)
{
  g_pie_at = CGPointMake(x, y);
  g_pie_at_time = CACurrentMediaTime();
}

bool popups_pie_frame(double r_rect[4])
{
  /* (editors, 12-07) The native pie up now, in its window's points (x, y from the top left,
   * width, height): a game controller points in it from its middle (#touch_quick_pie_point). */
  SKPieMenu *pie = g_pie_view;
  if (pie == nil || g_pie_region == nullptr || pie.window == nil) {
    return false;
  }
  const CGRect f = [pie convertRect:pie.bounds toView:nil];
  r_rect[0] = f.origin.x;
  r_rect[1] = f.origin.y;
  r_rect[2] = f.size.width;
  r_rect[3] = f.size.height;
  return true;
}

void popups_pie_touch(const double x, const double y, const bool ended)
{
  SKPieMenu *pie = g_pie_view;
  if (pie == nil || g_pie_region == nullptr) {
    return; /* (No native pie up, yet or any more: it waits for a tap when it comes.) */
  }
  if (ended) {
    [pie releaseAtPointInWindow:CGPointMake(x, y)];
  }
  else {
    [pie trackPointInWindow:CGPointMake(x, y)];
  }
}

/** Development: the kit's slot for a direction's name ("W", "NE"), or -1. */
static int pie_dev_slot(const std::string &name)
{
  static const char *names[8] = {"W", "E", "S", "N", "NW", "NE", "SW", "SE"};
  for (int i = 0; i < 8; i++) {
    if (name == names[i]) {
      return i;
    }
  }
  return -1;
}

std::string pie_dev_state()
{
  /* Development (the pie's check): the native pie shown now, its items by direction, what it
   * points at, and Blender's own active button in its unseen pie. */
  NativePopup *p = g_pie_region ? find(g_pie_region) : nullptr;
  if (p == nullptr || !region_alive(*p)) {
    return "no pie";
  }
  const ui::Block *block = g_pie_region->runtime->uiblocks.first();
  int buttons[8];
  if (block == nullptr || !supported_pie(*block, buttons)) {
    return "pie, its block gone FAIL";
  }
  static const char *names[8] = {"W", "E", "S", "N", "NW", "NE", "SW", "SE"};
  SKPieMenu *pie = g_pie_view;
  std::string text = "pie '" +
                     std::string(block->pie_data->title ? block->pie_data->title : "") + "': ";
  bool first = true;
  for (int slot = 0; slot < 8; slot++) {
    if (buttons[slot] < 0) {
      continue;
    }
    const ui::Button &but = *block->buttons_ptrs[buttons[slot]];
    text += std::string(first ? "" : ", ") + names[slot] + " " +
            but.str.substr(0, but.str.find(UI_SEP_CHAR)) +
            ((but.flag & ui::BUT_DISABLED) ? " (off)" : "");
    first = false;
  }
  const int pointed = pie ? int(pie.pointedDirection) : -1;
  text += std::string("; points ") + ((pointed >= 0 && pointed < 8) ? names[pointed] : "nowhere");
  const ui::Button *active = ui::region_find_active_but(g_pie_region);
  text += "; Blender's active '" +
          (active ? active->str.substr(0, active->str.find(UI_SEP_CHAR)) : std::string()) + "'";
  text += (pie != nil && pie.window != nil && SKPopover.currentContent == pie) ? "; shown" :
                                                                               "; NOT shown";
  text += (p->region->runtime->visible) ? "; Blender's own pie VISIBLE" : "; Blender's own unseen";
  return text;
}

bool pie_dev_point(const std::string &direction, const bool release)
{
  /* Development: the touch the puck forwards, from the pie's middle out to a direction (and let
   * go there: the kit's own press-drag-release pick). */
  static const double dx[8] = {-1, 1, 0, 0, -0.7071, 0.7071, -0.7071, 0.7071};
  static const double dy[8] = {0, 0, 1, -1, -0.7071, -0.7071, 0.7071, 0.7071};
  const int slot = pie_dev_slot(direction);
  SKPieMenu *pie = g_pie_view;
  if (slot < 0 || pie == nil || pie.window == nil || g_pie_region == nullptr) {
    return false;
  }
  const CGPoint middle = [pie convertPoint:CGPointMake(CGRectGetMidX(pie.bounds),
                                                         CGRectGetMidY(pie.bounds))
                                    toView:nil];
  const CGPoint out = CGPointMake(middle.x + 110.0 * dx[slot], middle.y + 110.0 * dy[slot]);
  popups_pie_touch(middle.x, middle.y, false);
  popups_pie_touch(out.x, out.y, false);
  if (release) {
    popups_pie_touch(out.x, out.y, true);
  }
  return true;
}

bool pie_dev_cancel()
{
  /* Development: as a tap in the pie's middle or far outside it (the kit's cancel). */
  SKPieMenu *pie = g_pie_view;
  if (pie == nil || SKPopover.currentContent != pie) {
    return false;
  }
  [SKPopover dismissCurrentAnimated:YES];
  return true;
}

int popups_native_count()
{
  return int(g_native.size());
}

void popups_close_blender(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr) {
    return;
  }
  for (wmWindow &win : wm->windows) {
    const door::Scope scope(C, door::Where::given(&win, nullptr, nullptr));
    ui::popup_handlers_remove_all(C, &win.runtime->modalhandlers);
  }
}

/* -------------------------------------------------------------------- */
/** \name Popovers
 *
 * One of Blender's panels shown as a popover (`wm.call_panel`, a popover button in a header or
 * panel Blender draws, `window_manager.popover`): in the kit's popover beside what opened it.
 * Its rows are the panel engine's: the panel's described set when SHARiT has one (the top row's
 * table: `touch_popover_set`), else rows made from Blender's block, each naming its setting by
 * an address (`@id:<session_uid>/<path>`, `property_address`): never a pointer into the block,
 * found again by data-block whenever it is read or set. A block holding anything else (an
 * operator's button, a menu, another popover, a setting outside a data-block) stays Blender's
 * own popover: a setting never goes missing. Those panels are listed to be described.
 * \{ */

/* (Defined below, with the self-test's helpers; declared in `sharit_popups_private.hh`.) */
using popups_private::close_all_blender_popups;
static RegionRef g_popover_region;
/** The block the rows were made from (an undescribed panel's: made again when Blender rebuilds
 * the block), the set shown, the panel. */
static uintptr_t g_popover_block = 0; /* (Its address, a number never read through.) */
static std::string g_popover_set, g_popover_panel;
/** Menu popovers closed by an operator picked in them (the popover request's "read"). */
static int g_menu_popovers_closed = 0;
static bool g_popover_described = false;
/** A new set replacing the shown one: the old popover's dismissal is not a cancel. */
static bool g_popover_replacing = false;
static __weak UIView *g_popover_content = nil;
/** The popover is the asset shelf popover (`ASSETSHELF_PT_popover_panel`): Blender's own shelf
 * for the popup, shown as the native shelf grid instead of rows (found each time it is used:
 * #popover_asset_shelf_now). */
static bool g_popover_is_shelf = false;
/** The asset shelf a popover's block edits (its search field's): Blender's own shelf for the
 * popup. Null: not the shelf popover. */
static AssetShelf *shelf_of_block(const ui::Block &block)
{
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->rnaprop && STREQ(RNA_property_identifier(but->rnaprop), "search_filter") &&
        but->rnapoin.type && RNA_struct_is_a(but->rnapoin.type, RNA_AssetShelf) &&
        but->rnapoin.data)
    {
      return static_cast<AssetShelf *>(but->rnapoin.data);
    }
  }
  return nullptr;
}

/** Where it hangs from, in the container's points (development: the check that it never covers
 * what opened it). */
static CGRect g_popover_from = CGRectNull;
/** Panels kept Blender's (an undescribed panel with something rows can't show), with why. */
static std::map<std::string, std::string> g_popovers_kept;

/** Rows made from an undescribed panel's block, registered as a set; empty (with why) when
 * anything in it can't be a row. */
static std::string popover_set_from_block(const ui::Block &block,
                                          const std::string &panel,
                                          std::string *r_why)
{
  std::string rows;
  std::set<std::string> listed;
  int settings = 0;
  for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
    const ui::Button &but = *but_ptr;
    if (but.rnaprop != nullptr) {
      const std::optional<std::string> address = property_address(but.rnapoin, but.rnaprop);
      if (!address) {
        *r_why = std::string("a setting outside a data-block (") +
                 RNA_property_identifier(but.rnaprop) + ")";
        return "";
      }
      const int index = RNA_property_array_check(but.rnaprop) ? but.rnaindex : -1;
      const std::string key = *address + "#" + std::to_string(index);
      if (!listed.insert(key).second) {
        continue; /* (An expanded enum's other items: one row.) */
      }
      std::string text = but.str.substr(0, but.str.find(UI_SEP_CHAR));
      while (!text.empty() && (text.back() == ':' || text.back() == ' ')) {
        text.pop_back();
      }
      PointerRNA owner = but.rnapoin;
      const std::string name = RNA_property_ui_name(but.rnaprop, &owner);
      rows += std::string(rows.empty() ? "" : ",\n        ") + "{\"prop\": \"" + json_text(*address) +
              "\"" + (index >= 0 ? ", \"index\": " + std::to_string(index) : "") +
              ((text.empty() || text == name || but.type == ui::ButtonType::Row ||
                RNA_property_type(but.rnaprop) == PROP_ENUM) ?
                   "" :
                   ", \"text\": \"" + json_text(text) + "\"") +
              "}";
      settings++;
      continue;
    }
    if (but.optype != nullptr) {
      /* An operator's button: an operator row running the same operator with the button's own
       * settings, in the popover's editor (as the button runs it). Settings a row can't carry
       * (an array, a data-block, a collection) keep the popover Blender's. */
      if (but.func != nullptr || but.apply_func) {
        *r_why = std::string("a button with its own function ('") +
                 but.str.substr(0, but.str.find(UI_SEP_CHAR)) + "')";
        return "";
      }
      std::string props;
      bool carried = true;
      if (but.opptr != nullptr && but.opptr->data != nullptr) {
        PointerRNA *opptr = but.opptr;
        RNA_STRUCT_BEGIN (opptr, oprop) {
          if (!carried || !RNA_property_is_set(opptr, oprop) ||
              STREQ(RNA_property_identifier(oprop), "rna_type"))
          {
            continue;
          }
          const std::string id = RNA_property_identifier(oprop);
          std::string value;
          if (RNA_property_array_check(oprop)) {
            carried = false;
            continue;
          }
          switch (RNA_property_type(oprop)) {
            case PROP_BOOLEAN:
              value = RNA_property_boolean_get(opptr, oprop) ? "true" : "false";
              break;
            case PROP_INT:
              value = std::to_string(RNA_property_int_get(opptr, oprop));
              break;
            case PROP_FLOAT:
              value = std::to_string(RNA_property_float_get(opptr, oprop));
              break;
            case PROP_STRING:
              value = "\"" + json_text(RNA_property_string_get(opptr, oprop)) + "\"";
              break;
            case PROP_ENUM: {
              const char *item = nullptr;
              if (RNA_property_enum_identifier(nullptr, opptr, oprop,
                                               RNA_property_enum_get(opptr, oprop), &item) &&
                  item)
              {
                value = "\"" + json_text(item) + "\"";
              }
              else {
                carried = false;
              }
              break;
            }
            default:
              carried = false;
              break;
          }
          if (carried) {
            props += std::string(props.empty() ? "" : ", ") + "\"" + json_text(id) + "\": " + value;
          }
        }
        RNA_STRUCT_END;
      }
      if (!carried) {
        *r_why = std::string("an operator's setting a row can't carry (") + but.optype->idname + ")";
        return "";
      }
      char py_idname[OP_MAX_TYPENAME];
      WM_operator_py_idname(py_idname, but.optype->idname);
      std::string text = but.str.substr(0, but.str.find(UI_SEP_CHAR));
      if (text.empty()) {
        text = WM_operatortype_name(but.optype, nullptr);
      }
      rows += std::string(rows.empty() ? "" : ",\n        ") + "{\"operator\": \"" +
              json_text(py_idname) + "\", \"text\": \"" + json_text(text) + "\"" +
              (props.empty() ? "" : ", \"props\": {" + props + "}") + "}";
      settings++;
      continue;
    }
    switch (but.type) {
      case ui::ButtonType::Label:
        if (!but.str.empty()) {
          rows += std::string(rows.empty() ? "" : ",\n        ") + "{\"label\": \"" +
                  json_text(but.str) + "\"}";
        }
        break;
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
        break;
      default:
        *r_why = std::string("a button that isn't a setting ('") +
                 but.str.substr(0, but.str.find(UI_SEP_CHAR)) + "')";
        return "";
    }
  }
  if (settings == 0) {
    *r_why = "no setting in it";
    return "";
  }
  const std::string set = "{\n  \"root\": \"scene\", \"needs\": \"\",\n  \"sections\": [\n    {\n"
                          "      \"id\": \"SHARIT_PT_popover_" +
                          json_text(panel) + "\", \"hide_header\": true,\n      \"rows\": [\n        " +
                          rows + "\n      ]\n    }\n  ]\n}\n";
  const std::string name = "sharit_popover_" + std::to_string(std::hash<std::string>{}(set));
  panel_set_register(name, set);
  return name;
}

/**
 * -=S=- (12-08): a popup's rows as the layout reader reads them (`layout_reader_read_block`, as
 * the Properties' add-on panels are read: data-block pickers, inverted checkboxes, buttons on one
 * line), else as the rows reader above reads them. Registered as a set; empty (with why) when
 * neither can show all of it.
 */
static std::string popup_set_from_block(const ui::Block &block,
                                        const std::string &panel,
                                        std::string *r_why)
{
  std::string why;
  if (!SHARIT_DEV_SWITCH("touch_layout_reader_off_")) {
    const ReadPanel read = layout_reader_read_block(
        block, "SHARIT_PT_popover_" + panel, "", false);
    if (read.whole && !read.section_json.empty()) {
      /* (A popover has no header of its own: Blender's has none either.) */
      const std::string section = "{\"hide_header\": true, " + read.section_json.substr(1);
      const std::string set = "{\"root\": \"scene\", \"needs\": \"\", \"sections\": [" +
                              section + "]}";
      const std::string name = "sharit_popover_" + std::to_string(std::hash<std::string>{}(set));
      panel_set_register(name, set);
      static std::set<std::string> traced;
      if (traced.insert(panel).second) {
        trace("popup: %s read by the layout reader", panel.c_str());
      }
      return name;
    }
    for (const std::string &u : read.unread) {
      why += (why.empty() ? "the reader: " : "; ") + u;
    }
  }
  std::string rows_why;
  const std::string set = popover_set_from_block(block, panel, &rows_why);
  if (set.empty()) {
    *r_why = rows_why + (why.empty() ? "" : " (" + why + ")");
  }
  return set;
}

/** Whether a popup is a panel's popover shown natively; its set and height (0: as tall as its
 * rows). */
static bool supported_popover(const ui::PopupBlockHandle *handle,
                              const ui::Block &block,
                              std::string *r_set,
                              float *r_height,
                              std::string *r_panel,
                              bool *r_described)
{
  if (!(block.flag & ui::BLOCK_POPOVER) ||
      (block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_SEARCH_MENU)) || ui::block_is_pie_menu(&block) ||
      SHARIT_DEV_SWITCH("touch_popovers_off_"))
  {
    return false;
  }
  const PanelType *pt = ui::popover_panel_type_get(handle);
  if (pt == nullptr) {
    return false; /* (A popover made in code, not a panel's: Blender's.) */
  }
  *r_panel = pt->idname;
  g_popover_is_shelf = false;
  if (STREQ(pt->idname, "ASSETSHELF_PT_popover_panel")) {
    /* The asset shelf popover (the brushes of Sculpt and the paint modes): Blender's own shelf
     * for the popup, the one its search field edits, as the native shelf grid. */
    if (SHARIT_DEV_SWITCH("touch_shelf_popover_off_")) {
      return false;
    }
    g_popover_is_shelf = shelf_of_block(block) != nullptr;
    if (!g_popover_is_shelf) {
      return false;
    }
    *r_set = "asset shelf";
    *r_height = 0.0f;
    *r_described = true; /* (Not rows: nothing to make again when Blender rebuilds it.) */
    return true;
  }
  float height = 0.0f;
  if (const char *set = touch_popover_set(pt->idname, &height)) {
    *r_set = set;
    *r_height = height;
    *r_described = true;
    return true;
  }
  std::string why;
  const std::string set = popup_set_from_block(block, pt->idname, &why);
  if (set.empty()) {
    if (g_popovers_kept.emplace(pt->idname, why).second) {
      trace("popup: popover %s kept Blender's: %s (to describe)", pt->idname, why.c_str());
    }
    return false;
  }
  *r_set = set;
  *r_height = 0.0f;
  *r_described = false;
  return true;
}

/**
 * A menu the native menu can't show (a field, a search field or a value in it: C2), shown as a
 * popover of its rows when they can all be rows (the popover reader's rules). Its name for the
 * popover machinery is "menu: <its title>". False: Blender's own menu.
 */
static bool supported_rows_menu(const ui::Block &block, std::string *r_set, std::string *r_name)
{
  if (!ui::block_is_menu(&block) || ui::block_is_pie_menu(&block) ||
      (block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      SHARIT_DEV_SWITCH("touch_rows_menus_off_"))
  {
    return false;
  }
  bool has_field = false;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->rnaprop && kind_of(*but) == Kind::Skip) {
      has_field = true; /* (A value or a text in the menu: what the native menu can't show.) */
    }
  }
  if (!has_field) {
    return false;
  }
  const std::string title = block.name;
  const std::string name = "menu: " + title;
  std::string why;
  const std::string set = popover_set_from_block(block, name, &why);
  if (set.empty()) {
    static std::set<std::string> traced;
    if (traced.insert(title + why).second) {
      trace("popup: a menu with fields stays Blender's: %s (%s)", title.c_str(), why.c_str());
    }
    return false;
  }
  *r_set = set;
  *r_name = name;
  return true;
}

/**
 * -=S=- (12-08): an operator's own popup (`invoke_popup`: a layout its `draw()` makes, with no OK
 * or Cancel; an add-on's tool options, a picker of its own), shown as a popover of its rows when
 * they can all be rows (the popover reader's rules). Its name for the popover machinery is
 * "popup: <block's name>". False: Blender's own popup (a dialog with its buttons is the settings
 * sheet's or Blender's).
 */
static bool supported_operator_popup(const ui::Block &block, std::string *r_set, std::string *r_name)
{
  if (!(block.flag & ui::BLOCK_KEEP_OPEN) || ui::block_is_menu(&block) ||
      ui::block_is_pie_menu(&block) ||
      (block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      SHARIT_DEV_SWITCH("touch_operator_popups_off_"))
  {
    return false;
  }
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->type == ui::ButtonType::But && but->optype == nullptr && but->rnaprop == nullptr &&
        !but->str.empty())
    {
      return false; /* (A dialog's own push button: OK, Cancel.) */
    }
  }
  const std::string title = block.name;
  const std::string name = "popup: " + title;
  std::string why;
  const std::string set = popup_set_from_block(block, name, &why);
  if (set.empty()) {
    static std::set<std::string> traced;
    if (traced.insert(title + why).second) {
      trace("popup: an operator's popup stays Blender's: %s (%s)", title.c_str(), why.c_str());
    }
    return false;
  }
  *r_set = set;
  *r_name = name;
  return true;
}

/** The kit's popover for it, beside what opened it: the native control, else Blender's button,
 * else the place of the event. */
static void present_popover(const NativePopup &p, const std::string &set_arg, const float height)
{
  /* (A copy: the block below runs after this returns, and a block keeps a reference parameter as
   * a reference: the host once got an empty set name and no rows.) */
  const std::string set = set_arg;
  g_popover_region = p.region;
  g_popover_set = set;
  RegionRef region = p.region;
  WinRef win = p.win;
  /* The editor it was opened from, by name: the rows are made a run-loop turn later. */
  const keys::Place ctx_place = keys::Place::of(
      p.win, p.handle()->ctx_area, p.handle()->ctx_region);
  CGRect anchor = p.anchor;
  int x = p.xy[0], y = p.xy[1];
  /* A popover opened by a script has no touch behind it: the window's event state can hold a
   * place outside the window. Not used then: the popover hangs from the main editor's top. */
  if (wmWindow *pw = p.win) {
    const int w = WM_window_native_pixel_x(pw), h = WM_window_native_pixel_y(pw);
    if (x < 0 || y < 0 || x > w || y > h) {
      const bScreen *screen = WM_window_get_active_screen(pw);
      const ScrArea *main_area = screen ? frame_main_area(screen) : nullptr;
      x = main_area ? (main_area->totrct.xmin + main_area->totrct.xmax) / 2 : w / 2;
      y = main_area ? main_area->totrct.ymax - int(0.08f * float(h)) : int(0.8f * float(h));
    }
  }
  bool from_button = false;
  rctf but_rect = {};
  if (ui::Button *but = CGRectIsNull(anchor) ? p.handle()->popup_create_vars.but : nullptr) {
    if (ARegion *butregion = p.handle()->popup_create_vars.butregion) {
      ui::block_to_window_rctf(butregion, but->block, &but_rect, &but->rect);
      from_button = true;
    }
  }
  trace("popup: popover %s natively (%s)", g_popover_panel.c_str(), set.c_str());
  const bool shelf = g_popover_is_shelf;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_popover_region != region || win.get() == nullptr) {
      return;
    }
    UIView *container = native_container();
    UIWindow *blender = blender_window();
    UIView *content = nil;
    CGSize shelf_size = CGSizeZero;
    if (container && blender && win && shelf) {
      /* The native shelf grid on Blender's own shelf for the popup (three columns, two and a half
       * rows: the part row says it scrolls); a pick closes it, as Blender's popover does. */
      UITraitCollection *traits = container.traitCollection;
      shelf_size = CGSizeMake([SHAssetShelfView popoverWidthForColumns:3 traits:traits],
                              [SHAssetShelfView popoverHeightForRows:2.5 traits:traits]);
      SHAssetShelfView *view = [[SHAssetShelfView alloc]
          initWithFrame:CGRectMake(0.0, 0.0, shelf_size.width, shelf_size.height)];
      view.inPopover = YES;
      view.popupShelf = YES;
      view.accessibilityLabel = @"Brushes";
      view.onActivate = ^{
        [SKPopover dismissCurrentAnimated:YES];
      };
      if (bContext *C = main_context()) {
        [view refreshWithContext:C];
      }
      content = view;
    }
    else if (container && blender && win) {
      const std::optional<keys::PlaceFound> ctx = ctx_place.resolve(door::context());
      if (ctx && ctx->region != nullptr) {
        content = (__bridge_transfer UIView *)panel_popover_view_in(
            set.c_str(), ctx->win, ctx->area, ctx->region);
      }
    }
    if (content == nil) {
      cancelled(region);
      return;
    }
    const CGFloat s = CGFloat(WM_window_native_pixel_x(win)) / MAX(blender.bounds.size.width, 1.0);
    const CGFloat win_h = CGFloat(WM_window_native_pixel_y(win));
    CGRect from = anchor;
    if (CGRectIsNull(from) && from_button) {
      from = CGRectMake(but_rect.xmin / s, (win_h - but_rect.ymax) / s,
                        BLI_rctf_size_x(&but_rect) / s, BLI_rctf_size_y(&but_rect) / s);
    }
    if (CGRectIsNull(from)) {
      from = CGRectMake(CGFloat(x) / s - 1.0, (win_h - CGFloat(y)) / s - 1.0, 2.0, 2.0);
    }
    const CGFloat h = shelf ? shelf_size.height :
                      height > 0.0f ? CGFloat(height) :
                                      MIN(MAX(content.frame.size.height + 24.0, 120.0), 600.0);
    const CGFloat w = shelf ? shelf_size.width : 340.0;
    g_popover_content = content;
    g_popover_from = from;
    [SKPopover presentContent:content
                preferredSize:CGSizeMake(w, h)
                     fromRect:from
                       inView:container
                      options:(shelf ? SKPopoverOptionPreferSide : SKPopoverOptions(0))
                    onDismiss:^(SKPopoverDismissReason) {
                      /* A tap outside or Esc: Blender's popover closes through its handler. */
                      if (!g_popover_replacing && g_popover_region == region) {
                        cancelled(region);
                      }
                    }];
  });
}

bool popups_is_menu_popover(const char *set)
{
  return set != nullptr && g_popover_region != nullptr && g_popover_set == set &&
         g_popover_panel.rfind("menu: ", 0) == 0;
}

void popups_menu_popover_close(const char *set)
{
  if (!popups_is_menu_popover(set)) {
    return;
  }
  trace("popup: an operator picked in %s: closed", g_popover_panel.c_str());
  g_menu_popovers_closed++;
  UIView *content = g_popover_content;
  dispatch_async(dispatch_get_main_queue(), ^{
    /* (Its dismissal cancels Blender's menu, as a tap outside does.) */
    if (content != nil && SKPopover.currentContent == content) {
      [SKPopover dismissCurrentAnimated:YES];
    }
  });
}

/** An undescribed panel's popover after Blender rebuilt its block: its rows made again; a block
 * that can't be rows any more gives the popover back to Blender (seen again, never missing a
 * setting). */
static void popover_tick()
{
  /* A popover whose record is gone (dropped with every popup's: `close_all_blender_popups`, a
   * file load): let go of it, and of its native view. */
  if (g_popover_region != nullptr && find(g_popover_region) == nullptr) {
    g_popover_region = nullptr;
    g_popover_block = 0;
    g_popover_is_shelf = false;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (g_popover_content != nil && SKPopover.currentContent == g_popover_content) {
        [SKPopover dismissCurrentAnimated:NO];
      }
    });
    return;
  }
  if (g_popover_region != nullptr && g_popover_is_shelf) {
    /* The shelf grid: Blender's shelf read again when something changed, previews made. */
    if (SHAssetShelfView *view = (SHAssetShelfView *)g_popover_content;
        [view isKindOfClass:SHAssetShelfView.class] && view.window != nil)
    {
      if (bContext *C = main_context()) {
        [view refreshWithContext:C];
      }
    }
    return;
  }
  if (g_popover_region == nullptr || g_popover_described) {
    return;
  }
  NativePopup *p = find(g_popover_region);
  if (p == nullptr || !region_alive(*p)) {
    return;
  }
  const ui::Block *block = p->region->runtime->uiblocks.first();
  if (block == nullptr || uintptr_t(block) == g_popover_block) {
    return;
  }
  g_popover_block = uintptr_t(block);
  std::string why;
  const std::string set = popup_set_from_block(*block, g_popover_panel, &why);
  if (set == g_popover_set) {
    return;
  }
  if (set.empty()) {
    g_popovers_kept.emplace(g_popover_panel, why);
    trace("popup: popover %s now holds %s: Blender's own again", g_popover_panel.c_str(),
          why.c_str());
    RegionRef region = p->region;
    region->runtime->visible = true;
    for (auto it = g_native.begin(); it != g_native.end(); ++it) {
      if (it->region == region) {
        g_native.erase(it);
        break;
      }
    }
    g_popover_region = nullptr;
    ED_region_tag_redraw(region);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (SKPopover.currentContent == g_popover_content) {
        [SKPopover dismissCurrentAnimated:YES];
      }
    });
    return;
  }
  g_popover_replacing = true;
  /* (Where it already hangs: the button that opened it may have been rebuilt since, its pointer
   * gone; the anchor is read only when the popover first opens.) */
  if (!CGRectIsNull(g_popover_from)) {
    p->anchor = g_popover_from;
  }
  present_popover(*p, set, 0.0f);
  dispatch_async(dispatch_get_main_queue(), ^{
    g_popover_replacing = false;
  });
}

/** Development (`Documents/touch_popover_request`, "tag|step", answers in
 * `Documents/run/touch_popover.txt`): "read" (the native popover shown: its panel, set and
 * rows, or "none"), "kept" (the panels kept Blender's, with why), "set:<identifier>=<value>" (a
 * row set as a finger sets it), "press:<operator>" (an operator row's button pressed), "close"
 * (as a tap outside). */
static void popover_request_tick()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.3) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_popover_request";
  FILE *f = fopen(request.c_str(), "r");
  if (f == nullptr) {
    return;
  }
  char buf[1024] = {0};
  fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  remove(request.c_str());
  std::string text = buf;
  while (!text.empty() && (text.back() == '\n' || text.back() == ' ')) {
    text.pop_back();
  }
  const size_t bar = text.find('|');
  const std::string tag = text.substr(0, bar);
  const std::string step = bar == std::string::npos ? "read" : text.substr(bar + 1);
  const std::string out_path = documents_dir() + "/run/touch_popover.txt";
  RegionRef region = g_popover_region;
  const std::string panel = g_popover_panel, set = g_popover_set;
  const bool described = g_popover_described;
  std::string kept;
  for (const auto &[name, why] : g_popovers_kept) {
    kept += (kept.empty() ? "" : "; ") + name + " (" + why + ")";
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    std::string answer;
    UIView *content = g_popover_content;
    const bool shown = region != nullptr && content != nil && content.window != nil &&
                       SKPopover.currentContent != nil;
    if (step == "read") {
      if (!shown) {
        answer = "none";
      }
      else {
        std::string labels;
        std::function<void(UIView *)> walk = [&](UIView *v) {
          if (v.hidden) {
            return;
          }
          NSString *t = nil;
          if ([v isKindOfClass:SKPropertyRow.class]) {
            t = ((SKPropertyRow *)v).label;
          }
          else if ([v isKindOfClass:UILabel.class]) {
            t = ((UILabel *)v).text;
          }
          if (t.length) {
            labels += (labels.empty() ? "" : " | ") + std::string(t.UTF8String);
          }
          for (UIView *sub in v.subviews) {
            walk(sub);
          }
        };
        walk(content);
        const CGRect frame = [content convertRect:content.bounds toView:nil];
        const CGRect from = g_popover_from;
        answer = "popover " + panel + " (" + (described ? "described" : "from its block") +
                 ", set " + set + ") at " + std::to_string(int(frame.origin.x)) + "," +
                 std::to_string(int(frame.origin.y)) + " " + std::to_string(int(frame.size.width)) +
                 "x" + std::to_string(int(frame.size.height)) + " from " +
                 std::to_string(int(CGRectGetMidX(from))) + "," +
                 std::to_string(int(CGRectGetMidY(from))) + "; rows " + labels;
      }
    }
    else if (step == "kept") {
      answer = kept.empty() ? "kept: none" : "kept: " + kept;
    }
    else if (step.rfind("set:", 0) == 0) {
      const std::string rest = step.substr(4);
      const size_t eq = rest.find('=');
      UIView *host = nil;
      Class host_class = NSClassFromString(@"SHPanelHost");
      std::function<void(UIView *)> find_host = [&](UIView *v) {
        if (host == nil && host_class && [v isKindOfClass:host_class]) {
          host = v;
        }
        for (UIView *sub in v.subviews) {
          find_host(sub);
        }
      };
      if (shown) {
        find_host(content);
      }
      answer = (host == nil || eq == std::string::npos) ?
                   "no popover rows FAIL" :
                   panel_rows_dev_set((__bridge void *)host, rest.substr(0, eq), rest.substr(eq + 1));
    }
    else if (step == "shelf" || step.rfind("shelf:", 0) == 0) {
      /* The asset shelf popover's grid: "shelf" (its state, as the drawer's check reads it),
       * "shelf:tab:<i>", "shelf:tile:<i>", "shelf:search:<text>". */
      SHAssetShelfView *view = (SHAssetShelfView *)content;
      if (!shown || ![view isKindOfClass:SHAssetShelfView.class]) {
        answer = "no shelf popover FAIL";
      }
      else if (step == "shelf") {
        answer = std::string("shelf popover: ") + view.checkState.UTF8String;
      }
      else if (step == "shelf:drawer") {
        bContext *C = main_context();
        answer = "drawer's shelf: " + (C ? asset_shelf_main_settings(C) : std::string("no context"));
      }
      else if (step.rfind("shelf:tab:", 0) == 0) {
        answer = [view checkTapTab:atoi(step.c_str() + 10)] ? "tapped" : "no such tab FAIL";
      }
      else if (step.rfind("shelf:tile:", 0) == 0) {
        answer = [view checkTapTile:atoi(step.c_str() + 11)] ? "tapped" : "no such tile FAIL";
      }
      else if (step.rfind("shelf:search:", 0) == 0) {
        [view checkSearch:ns(step.substr(13))];
        answer = "searched";
      }
      else {
        answer = "unknown shelf step FAIL";
      }
    }
    else if (step.rfind("press:", 0) == 0) {
      UIView *host = nil;
      Class host_class = NSClassFromString(@"SHPanelHost");
      std::function<void(UIView *)> find_host = [&](UIView *v) {
        if (host == nil && host_class && [v isKindOfClass:host_class]) {
          host = v;
        }
        for (UIView *sub in v.subviews) {
          find_host(sub);
        }
      };
      if (shown) {
        find_host(content);
      }
      answer = host == nil ? "no popover rows FAIL" :
                             panel_rows_dev_press((__bridge void *)host, step.substr(6));
    }
    else if (step == "close") {
      if (shown) {
        [SKPopover dismissCurrentAnimated:NO];
        answer = "closed";
      }
      else {
        /* (A popover kept Blender's: closed by Blender's own close path.) */
        enqueue_edit(nullptr, [](bContext *C) { close_all_blender_popups(C); });
        answer = "closed Blender's";
      }
    }
    else {
      answer = "unknown step '" + step + "' FAIL";
    }
    if (FILE *o = fopen(out_path.c_str(), "a")) {
      fprintf(o, "[popover] %s %s: %s\n", tag.c_str(), step.c_str(), answer.c_str());
      fclose(o);
    }
  });
}

/** \} */

/** A popup's record is gone (Blender freed its region): nothing names the region any more, and
 * the native view shown for it closes. */
static void record_dropped(const RegionRef &region)
{
  const bool was_info = region == g_info_region;
  if (was_info) {
    g_info_region = nullptr;
  }
  const bool was_settings = region == g_settings_region;
  if (was_settings) {
    g_settings_region = nullptr;
  }
  const bool was_pie = region == g_pie_region;
  if (was_pie) {
    g_pie_region = nullptr;
    g_pie_pointed = -1;
  }
  const bool was_popover = region == g_popover_region;
  if (was_popover) {
    g_popover_region = nullptr;
    g_popover_block = 0;
    g_popover_is_shelf = false;
  }
  const bool was_search = region == g_search_region;
  if (was_search) {
    g_search_region = nullptr;
    g_search_stamp.clear();
  }
  /* (Taken now: the block keeps no reference to the caller's key.) */
  NSNumber *key = menu_key(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (was_info && g_info_region == nullptr) {
      /* (Blender closed its dialog some other way: the sheet goes with it.) */
      info_sheet_close();
    }
    if (was_settings && g_settings_region == nullptr) {
      settings_sheet_close();
    }
    if (was_search && g_search_region == nullptr) {
      search_list_close();
    }
    if (was_popover && g_popover_region == nullptr && g_popover_content != nil &&
        SKPopover.currentContent == g_popover_content)
    {
      /* (Blender closed its popover: Esc, a file load, its own button.) */
      [SKPopover dismissCurrentAnimated:YES];
    }
    if (was_pie && g_pie_region == nullptr) {
      /* (Blender closed its pie itself: the key let go, Esc, a number key.) */
      pie_view_close();
    }
    if (SKMenuPopover *menu = g_menus[key]) {
      [g_menus removeObjectForKey:key];
      menu.onCancel = nil;
      /* (The menu, or a submenu beside its menu: the one that shows it goes.) */
      [SKPopover dismissContent:menu animated:YES];
    }
  });
}

bool popup_block_native(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block)
{
  if (U.interface_style.style != USER_INTERFACE_STYLE_TOUCH) {
    return false; /* Classic Desktop and SHARiT's interface: nothing more runs here. */
  }
  /* A new popup at a freed one's address (the allocator hands a just freed region's address to
   * the next one made: a search's result that opens a menu gets the search's): the old record
   * is stale, and so is everything that named its region. Before anything looks at the records
   * (11-29): only the entry was dropped, and only for a popup shown natively, so the search's
   * tick went on reading the new menu's region as the search's and the app crashed ("Add
   * Constraint (with Targets)" picked in Search); and a record known by its region alone (a
   * search, a sheet, a pie, a popover) hid one of Blender's own popups made at its address. */
  if (handle != nullptr && handle->region != nullptr) {
    for (auto it = g_native.begin(); it != g_native.end();) {
      if (it->region == handle->region) {
        it = g_native.erase(it);
        record_dropped(handle->region);
      }
      else {
        ++it;
      }
    }
  }
  /* The submenu a native menu's item asked for: its parent has handed off, whether the submenu
   * shows natively or stays Blender's. */
  RegionRef parent = g_opening_child_of;
  std::string title = std::move(g_opening_title);
  CGRect anchor = CGRectNull;
  g_opening_child_of = nullptr;
  g_opening_title.clear();
  const size_t parent_index = g_opening_index;
  const bool context_menu = g_opening_context;
  g_opening_context = false;
  if (NativePopup *pp = parent ? find(parent) : nullptr) {
    pp->handed_off = true;
    pp->keeps_menu = false;
    pp->opening_ticks = 0;
    anchor = pp->anchor;
  }
  else {
    parent = nullptr;
  }
  wmWindow *win = CTX_wm_window(C);
  wmWindowManager *wm = CTX_wm_manager(C);
  watch_loads_once();
  /* Not a menu, but an information dialog (About): a sheet of its text and links. */
  bool info = false;
  /* Or a question drawn as a dialog ("Save changes before closing?"): a native alert. */
  bool question = false;
  /* Or an operator's settings dialog: a sheet of native rows on the operator's properties. */
  PointerRNA settings_ptr = {};
  bool settings = false;
  /* Or one of Blender's searches: its results in a native list. */
  bool search = false;
  /* Or a pie: the kit's pie. */
  bool pie = false;
  int pie_buttons[8];
  /* Or a panel's popover: the kit's popover of the panel's rows. */
  bool popover = false;
  std::string popover_set, popover_panel;
  float popover_height = 0.0f;
  bool popover_described = false;
  if (!popups_active() || handle == nullptr || block == nullptr || handle->region == nullptr ||
      win == nullptr || wm == nullptr || win != wm->windows.first() ||
      !(supported(*block) || (info = supported_info(*block)) ||
        (question = supported_question(*block)) ||
        (settings = handle->ctx_area != nullptr && handle->ctx_region != nullptr &&
                    supported_settings(*block, &settings_ptr)) ||
        (search = g_search_region == nullptr && search_button(*block) != nullptr) ||
        (pie = g_pie_region == nullptr && supported_pie(*block, pie_buttons, true)) ||
        (popover = g_popover_region == nullptr &&
                   supported_popover(handle, *block, &popover_set, &popover_height,
                                     &popover_panel, &popover_described)) ||
        (popover = g_popover_region == nullptr &&
                   supported_rows_menu(*block, &popover_set, &popover_panel)) ||
        (popover = g_popover_region == nullptr &&
                   supported_operator_popup(*block, &popover_set, &popover_panel))))
  {
    /* Other windows (Preferences' panel is above the native views) keep Blender's menus. */
    return false;
  }
  /* Over one of Blender's own popups (a popover's drop-down): the native views have stepped
   * aside for it, so its menus stay Blender's too. */
  if (bScreen *screen = WM_window_get_active_screen(win)) {
    const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
    for (const ARegion &other : screen->regionbase) {
      if (&other != handle->region && &other != tooltip && find(&other) == nullptr &&
          BLI_rcti_size_x(&other.winrct) > 0)
      {
        return false;
      }
    }
  }
  if (question && !present_question(C, *block, handle->region)) {
    return false; /* (Another question is up, or the checks' switch: Blender's own dialog.) */
  }
  if (parent == nullptr) {
    UIView *view = g_anchor_view;
    if (view != nil && view.window != nil && CACurrentMediaTime() - g_anchor_time < 1.5) {
      anchor = [view convertRect:view.bounds toView:native_container()];
    }
    g_anchor_view = nil;
  }
  NativePopup p;
  p.region = handle->region;
  p.win = win;
  p.parent = parent;
  /* A menu's block tells its popup from a later one at the same address. A dialog's can't:
   * Blender frees and rebuilds a refreshing dialog's block (`popup_block_refresh`; an
   * operator's dialog does at once), so judged by its block the record was dropped as stale
   * while its sheet or alert was still up, and the alert's button then found nothing to run
   * (the iPad's trace of 11-23). A dialog is known by its region alone; an entry at a freed
   * region's address is dropped above when the next popup is made there. */
  p.made_block = uintptr_t(block);
  p.anchor = anchor;
  p.title = title;
  if (p.win) {
    p.xy[0] = p.win->runtime->eventstate->xy[0];
    p.xy[1] = p.win->runtime->eventstate->xy[1];
  }
  /* Blender's popup stays, unseen: its region isn't drawn. */
  p.region->runtime->visible = false;
  /* No item of the unseen menu stays active: Blender activates the item used last (its menu
   * memory), and an active submenu item opens its submenu by itself after a moment. */
  if (ui::Button *active = ui::region_find_active_but(p.region)) {
    ui::button_active_free(C, active);
  }
  g_native.push_back(p);
  /* The door's "the popup that is open" (`door::Where::popup`): the newest one that shows. */
  static bool resolver_given = false;
  if (!resolver_given) {
    resolver_given = true;
    door::popup_resolver_set([](door::Target &r_target) {
      for (auto it = g_native.rbegin(); it != g_native.rend(); ++it) {
        if (it->handed_off || !region_alive(*it) || it->handle() == nullptr) {
          continue;
        }
        r_target.win = it->win;
        r_target.area = it->handle()->ctx_area;
        r_target.region = it->handle()->ctx_region;
        r_target.region_popup = it->region;
        return true;
      }
      return false;
    });
  }
  if (info) {
    present_info(*block, p.region);
    return true;
  }
  if (question) {
    trace("popup: a question, native alert");
    return true;
  }
  if (settings) {
    present_settings(C, *block, p, settings_ptr);
    return true;
  }
  if (search) {
    present_search(*block, p.region, p.anchor);
    return true;
  }
  if (pie) {
    present_pie(*block, p, pie_buttons);
    return true;
  }
  if (popover) {
    g_popover_panel = popover_panel;
    g_popover_described = popover_described;
    g_popover_block = uintptr_t(block);
    g_popover_from = CGRectNull;
    present_popover(p, popover_set, popover_height);
    return true;
  }
  /* A menu of text only that is not Quick Favorites' empty one: Blender's report popup ("Report:
   * Error" and its lines, `UI_popup_menu_reports`). A native menu is modal and took the next
   * touch, so strokes were lost after an error (12-07: Erase Multires on a plain mesh). It closes
   * at once, unseen: Touch's own report capsule shows the report without taking any touch. */
  if (text_only(*block) && !quick_favorites_empty(*block)) {
    /* Blender's report popup (`UI_popup_menu_reports`, its block named after it): the report is
     * in the window manager's list already, the capsule shows it. Another popup of text only (a
     * script's `popup_menu` with a message): its text goes to the capsule as an Info report, so
     * it never vanishes unseen (the master, 12-07). */
    const bool is_report = StringRef(block->name).find("reports") != StringRef::not_found;
    if (!is_report) {
      std::string text;
      for (const std::unique_ptr<ui::Button> &but : block->buttons_ptrs) {
        if (but->type == ui::ButtonType::Label && !but->str.empty()) {
          text += (text.empty() ? "" : "\n") + but->str;
        }
      }
      if (!text.empty()) {
        WM_global_report(RPT_INFO, text.c_str());
      }
    }
    trace("popup: a text-only popup (%s): closed, the report capsule shows it",
          is_report ? "a report" : "a message");
    cancelled(p.region);
    return true;
  }
  NSArray<SKEnumItem *> *items = items_for(C, *block);
  RegionRef region = p.region;
  const int x = p.xy[0], y = p.xy[1];
  NSString *menu_title = title.empty() ? nil : ns(title);
  trace("popup: native menu (%d items%s)", int(items.count), parent ? ", a submenu" : "");
  /* UIKit work outside Blender's event handling. */
  dispatch_async(dispatch_get_main_queue(), ^{
    UIView *container = native_container();
    UIWindow *blender = blender_window();
    if (container == nil || blender == nil || win == nullptr) {
      cancelled(region);
      return;
    }
    const CGFloat s = CGFloat(WM_window_native_pixel_x(win)) /
                      MAX(blender.bounds.size.width, 1.0);
    const CGFloat px = CGFloat(x) / s;
    const CGFloat py = CGFloat(WM_window_native_pixel_y(win) - y) / s;
    const CGRect from = CGRectIsNull(anchor) ? CGRectMake(px - 1.0, py - 1.0, 2.0, 2.0) : anchor;
    if (g_menus == nil) {
      g_menus = [NSMutableDictionary dictionary];
    }
    NSNumber *key = menu_key(region);
    /* A submenu opens beside its parent's row, the parent's menu still shown (decision 14 as
     * changed 12-01: a menu may open one submenu beside the row that owns it). */
    SKMenuPopover *owner = nil;
    SKEnumItem *owner_item = nil;
    BOOL replaces_submenu = NO;
    if (parent != nullptr) {
      owner = g_menus[menu_key(parent)];
      NSString *ident = [NSString stringWithFormat:@"%zu", parent_index];
      for (SKEnumItem *it in owner.items) {
        if ([it.identifier isEqualToString:ident] && (it.opensSubmenu || context_menu)) {
          owner_item = it;
        }
      }
      /* (A row's context menu opens beside it though the row opens no submenu.) */
      if (owner_item == nil || (!context_menu && owner.openSubmenuItem != owner_item)) {
        /* The parent's row is no longer the one asked for (the pointer went on): no native
         * menu for this submenu; Blender's is closed. */
        if (owner != nil) {
          cancelled_submenu_only(region);
          return;
        }
        owner = nil;
      }
      else if (owner.ownerMenu != nil) {
        /* One level deep: a submenu's own submenu takes the submenu's place, beside the same
         * row of the first menu (which stays shown). The submenu's menu going is not a cancel:
         * Blender's stays open under its child. */
        SKMenuPopover *middle = owner;
        middle.onCancel = nil;
        [g_menus removeObjectForKey:menu_key(parent)];
        owner_item = middle.ownerItem;
        owner = middle.ownerMenu;
        replaces_submenu = YES;
      }
    }
    __block BOOL done = NO;
    __block __weak SKMenuPopover *weak_menu = nil;
    const int win_h = WM_window_native_pixel_y(win);
    SKMenuHandler on_pick = ^(SKEnumItem *item) {
                                                done = YES;
                                                [g_menus removeObjectForKey:key];
                                                SKMenuPopover *m = weak_menu;
                                                bool at = false;
                                                int ax = 0, ay = 0;
                                                if (m != nil && m.window != nil) {
                                                  const CGPoint c = [m
                                                      convertPoint:CGPointMake(
                                                                       CGRectGetMidX(m.bounds),
                                                                       CGRectGetMidY(m.bounds))
                                                            toView:container];
                                                  at = true;
                                                  ax = int(c.x * s);
                                                  ay = win_h - int(c.y * s);
                                                }
                                                picked(region,
                                                       size_t(item.identifier.integerValue),
                                                       at, ax, ay);
                                              };
    /* (Beside its own row, lit and still shown, a submenu needs no title; one that took a
     * submenu's place says which it is.) */
    SKMenuPopover *menu = owner != nil ? [SKMenuPopover presentItems:items
                                                               title:replaces_submenu ? menu_title : nil
                                                        asSubmenuOf:owner
                                                                item:owner_item
                                                             handler:on_pick] :
                                         [SKMenuPopover presentItems:items
                                                               title:menu_title
                                                            fromRect:from
                                                              inView:container
                                                             handler:on_pick];
    if (owner != nil && !replaces_submenu) {
      enqueue_edit(nullptr, [parent](bContext *) {
        if (NativePopup *pp = find(parent)) {
          pp->keeps_menu = true;
        }
      });
    }
    weak_menu = menu;
    menu.onCancel = ^{
      if (!done) {
        [g_menus removeObjectForKey:key];
        cancelled(region);
      }
    };
    /* A row that opens a submenu (a tap, or a hover resting on it): asked of Blender, as a pick
     * of it. Resting on another row closes the one open. */
    menu.onSubmenu = ^(SKEnumItem *item) {
      picked(region, size_t(item.identifier.integerValue), false, 0, 0);
    };
    menu.onSubmenuClose = ^{
      submenu_close(region);
    };
    /* A row's context menu (a finger resting on it, VoiceOver's "Options"; the Pencil's squeeze
     * comes through #squeeze_menu_hook): not in a context menu itself. */
    if (!context_menu) {
      __weak SKMenuPopover *weak_own = menu;
      menu.onContextItem = ^(SKEnumItem *item) {
        if (SKMenuPopover *m = weak_own) {
          context_menu_for_item(key, m, item);
        }
      };
    }
    g_menus[key] = menu;
  });
  return true;
}

/* -------------------------------------------------------------------- */
/** \name A menu row's context menu (-=S=- 12-07)
 *
 * The user: "in Blender it would be a right click and you could add it to your quick menu ...
 * if you have something in the menu hovering with your pencil ... squeeze the pencil and then
 * have an option to add it to your quick menu ... or just have the options you would if you
 * were to right click in regular Blender." So the squeeze, with a native menu's row lit by the
 * Pencil's hover, runs Blender's own right-click menu of that button
 * (`popup_context_menu_for_button`, `interface_context_menu.cc`: Add to / Remove from Quick
 * Favorites, Assign Shortcut, Online Manual...), which shows as a native menu beside the row
 * (its items point back at the row's button: the menu stays open under it, as Blender's does).
 * \{ */

static bool g_squeeze_taken = false;

static void context_menu_open(const uint32_t serial, const size_t index, const int x, const int y)
{
  enqueue_edit(nullptr, [serial, index, x, y](bContext *C) {
    NativePopup *p = nullptr;
    for (NativePopup &q : g_native) {
      if (q.region.serial() == serial) {
        p = &q;
      }
    }
    if (p == nullptr || !region_alive(*p) || p->handle()->menuretval) {
      return;
    }
    ARegion *region = p->region;
    ui::Block *block = region->runtime->uiblocks.first();
    if (block == nullptr || index >= size_t(block->buttons_ptrs.size())) {
      return;
    }
    ui::Button *but = block->buttons_ptrs[int64_t(index)].get();
    g_opening_child_of = p->region;
    g_opening_index = index;
    g_opening_context = true;
    bool opened = false;
    in_popup_context(C, *p, [&]() {
      wmEvent event = *p->win->runtime->eventstate;
      event.xy[0] = x;
      event.xy[1] = y;
      event.type = RIGHTMOUSE;
      event.val = KM_PRESS;
      opened = ui::popup_context_menu_for_button(C, but, &event);
    });
    trace("popup: a row's context menu (button %zu)%s", index, opened ? "" : ": none FAIL");
    if (!opened) {
      g_opening_child_of = nullptr;
      g_opening_context = false;
    }
  });
}

/** The context menu of `item`, a row of the native menu `key` (main thread). */
static void context_menu_for_item(NSNumber *key, SKMenuPopover *menu, SKEnumItem *item)
{
  UIView *container = native_container();
  UIWindow *blender = blender_window();
  int x = 0, y = 0;
  const CGRect row = [menu rectForItem:item inView:container];
  NativePopup *found = nullptr;
  for (NativePopup &q : g_native) {
    if (q.region.serial() == key.unsignedIntValue) {
      found = &q;
    }
  }
  if (found && found->win && blender && !CGRectIsNull(row)) {
    const CGFloat s = CGFloat(WM_window_native_pixel_x(found->win)) /
                      MAX(blender.bounds.size.width, 1.0);
    x = int(CGRectGetMaxX(row) * s);
    y = WM_window_native_pixel_y(found->win) - int(CGRectGetMidY(row) * s);
  }
  context_menu_open(key.unsignedIntValue, size_t(item.identifier.integerValue), x, y);
}

/** GHOST's squeeze hook (`GHOST_iosSqueezeMenuHookSet`): a native menu's lit row takes it.
 * Main thread. */
static bool squeeze_menu_hook(const int phase)
{
  if (phase != 0) {
    const bool taken = g_squeeze_taken;
    if (phase >= 2) {
      g_squeeze_taken = false;
    }
    return taken;
  }
  g_squeeze_taken = false;
  if (g_menus.count == 0) {
    return false;
  }
  for (NSNumber *key in g_menus) {
    SKMenuPopover *menu = g_menus[key];
    SKEnumItem *item = menu.window ? menu.highlightedItem : nil;
    /* (A row whose submenu is open hands the squeeze to the submenu's lit row.) */
    if (item == nil || !item.enabled || item.isSeparator || item.identifier.length == 0 ||
        item == menu.openSubmenuItem)
    {
      continue;
    }
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    context_menu_for_item(key, menu, item);
    g_squeeze_taken = true;
    return true;
  }
  return false;
}

/** \} */

/** Self-test only: the guard off, to show the test's pointer move does reach the close. */
bool popups_private::g_hold_off = false;

bool popup_event_held(bContext * /*C*/, ui::PopupBlockHandle *menu, const wmEvent *event)
{
  if (menu == nullptr || event == nullptr || g_native.empty() || g_hold_off) {
    return false;
  }
  NativePopup *p = find(menu->region);
  if (p == nullptr || p->handle() != menu) {
    return false;
  }
  if (!(ISMOUSE(event->type) || ISMOUSE_GESTURE(event->type))) {
    return false; /* Keys, timers, drops: Blender's handler, as on the desktop. */
  }
  if (p->region == g_pie_region && event->type == MOUSEMOVE && !menu->menuretval) {
    pie_pointer_moved(*p, event);
  }
  if (p->executed_ticks > 0) {
    /* A question's button was run: a pointer move goes through, so Blender's handler makes
     * its pass and runs the button's function; presses stay held. */
    if (event->type == MOUSEMOVE) {
      p->pass_seen = true;
      return false;
    }
    return true;
  }
  for (const NativePopup &q : g_native) {
    if (q.handle() && q.handle()->menuretval) {
      return false; /* Closing (a pick, a cancel, a submenu's): Blender's handler finishes it. */
    }
  }
  if (p->opening_ticks > 0) {
    return true; /* Its submenu is on the way (Return queued): the pointer waits. */
  }
  /* The menu showing now: this one, or the last native submenu down from it. A menu that
   * handed off to a submenu that stayed Blender's: that one gets the pointer, as on the
   * desktop. */
  NativePopup *shown = p;
  while (shown->handed_off) {
    NativePopup *child = nullptr;
    for (NativePopup &q : g_native) {
      if (q.parent == shown->region && &q != shown && region_alive(q)) {
        child = &q;
      }
    }
    if (child == nullptr) {
      return false;
    }
    shown = child;
  }
  if (ISMOUSE_BUTTON(event->type) && event->val == KM_PRESS) {
    /* A press that reached Blender (not the native menu, which has its own): the menu closes,
     * as a click outside a menu does (its parents with it), and the native one follows. */
    trace("popup: a pointer press outside the native menu closes it");
    for (NativePopup *q = shown; q != nullptr; q = q->parent ? find(q->parent) : nullptr) {
      if (region_alive(*q)) {
        close_through_blender(*q, ui::RETURN_CANCEL);
      }
    }
  }
  return true;
}

/** Each main-loop tick: popups Blender closed itself (Esc, a key, another popup) close their
 * native menus; regions kept hidden. */
int blender::ed::sharit::search_native_item_count(const bContext * /*C*/)
{
  /* While one of Blender's searches shows as a native list: forty results (the list scrolls
   * them; Blender's "more" flag adds a last line), not the ten Blender's box draws. The box's
   * arrays are this count times the longest name, so it stays small. */
  NativePopup *p = g_search_region ? find(g_search_region) : nullptr;
  return (p != nullptr && region_alive(*p)) ? 40 : 0;
}

bool blender::ed::sharit::popups_dev_cancel_last()
{
  /* Development: the newest native popup cancelled, as a tap outside it does. */
  for (auto it = g_native.rbegin(); it != g_native.rend(); ++it) {
    if (region_alive(*it)) {
      cancelled(it->region);
      return true;
    }
  }
  return false;
}

int blender::ed::sharit::popups_hidden_count()
{
  int count = 0;
  for (const NativePopup &p : g_native) {
    count += region_alive(p) ? 1 : 0;
  }
  return count;
}

int blender::ed::sharit::popups_rebuilt_count()
{
  int count = 0;
  for (const NativePopup &p : g_native) {
    count += (region_alive(p) && uintptr_t(p.region->runtime->uiblocks.first()) != p.made_block) ? 1 : 0;
  }
  return count;
}

bool blender::ed::sharit::popups_info_dialog_open()
{
  NativePopup *p = g_info_region ? find(g_info_region) : nullptr;
  return p != nullptr && region_alive(*p);
}

void records_before_load()
{
  if (g_native.empty()) {
    return;
  }
  trace("popup: %d record(s) dropped before a file load", int(g_native.size()));
  g_native.clear();
  g_opening_child_of = nullptr;
  g_opening_title.clear();
  g_info_region = nullptr;
  g_settings_region = nullptr;
  g_search_region = nullptr;
  g_search_stamp.clear();
  g_pie_region = nullptr;
  g_pie_pointed = -1;
  dispatch_async(dispatch_get_main_queue(), ^{
    [g_menus removeAllObjects];
    pie_view_close();
    [SKPopover dismissCurrentAnimated:NO];
    info_sheet_close();
    settings_sheet_close();
    search_list_close();
  });
}

/** Blender's file-load callback, registered once: every popup dies with the file's interface,
 * so no record of one outlives the load (their windows and regions are freed by it, and a new
 * one may get a freed one's address). */
void watch_loads_once()
{
  static bCallbackFuncStore load_pre = {
      nullptr, nullptr,
      [](Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void * /*arg*/) {
        records_before_load();
      },
      nullptr, 0};
  static bool added = false;
  if (!added) {
    added = true;
    BKE_callback_add(&load_pre, BKE_CB_EVT_LOAD_PRE);
  }
}

extern "C" void GHOST_iosSqueezeMenuHookSet(bool (*hook)(int phase));

void popups_tick()
{
  static bool hook_set = false;
  if (!hook_set) {
    hook_set = true;
    GHOST_iosSqueezeMenuHookSet(squeeze_menu_hook);
  }
  search_tick();
  pie_tick();
  popover_tick();
  popover_request_tick();
  /* A menu that handed off to a submenu, whose submenu is gone (Esc, a key) while it stayed
   * open: it is hidden with no native menu, so it closes too. */
  for (NativePopup &p : g_native) {
    if (p.opening_ticks > 0 && region_alive(p) && !p.handle()->menuretval &&
        (++p.opening_ticks, BLI_time_now_seconds() - p.opening_time > 4.0))
    {
      /* The submenu never opened (its button refused): the hidden menu closes, not stuck. */
      trace("popup: the submenu did not open; closing its menu");
      p.opening_ticks = 0;
      if (g_opening_child_of == p.region) {
        g_opening_child_of = nullptr;
        g_opening_title.clear();
      }
      close_through_blender(p, ui::RETURN_CANCEL);
    }
    if (p.executed_ticks > 0 && region_alive(p) && !p.handle()->menuretval) {
      p.executed_ticks++;
      if (p.executed_ticks % 10 == 0 && p.win) {
        WM_event_add_mousemove(p.win); /* (Blender's handler hasn't made its pass yet.) */
      }
      if (p.executed_ticks > 90 && p.pass_seen) {
        /* Blender's handler made its pass (the function has run) and the dialog is still
         * open: it has no native view any more, so it closes rather than stay unseen. Never
         * before that pass: the function would run on a freed dialog. */
        trace("popup: a question's dialog stayed open after its button; closing it");
        p.executed_ticks = 0;
        p.pass_seen = false;
        close_through_blender(p, ui::RETURN_OK);
      }
      else if (p.executed_ticks == 600) {
        trace("popup: a question's button is still waiting for Blender's handler FAIL");
      }
    }
    if (!p.handed_off || !region_alive(p) || p.handle()->menuretval) {
      continue;
    }
    /* Its submenu (native or Blender's own) is any popup above it in its window. */
    bool child = false;
    if (bScreen *screen = WM_window_get_active_screen(p.win)) {
      for (const ARegion &region : screen->regionbase) {
        child = child || (&region != p.region && region.regiontype == RGN_TYPE_TEMPORARY &&
                          &region != (screen->tool_tip ? screen->tool_tip->region : nullptr));
      }
    }
    if (!child) {
      if (p.keeps_menu) {
        /* Its native menu is still shown: it is the open one again. */
        p.handed_off = false;
        p.keeps_menu = false;
        continue;
      }
      close_through_blender(p, ui::RETURN_CANCEL);
    }
  }
  for (auto it = g_native.begin(); it != g_native.end();) {
    if (region_alive(*it)) {
      it->region->runtime->visible = false;
      ++it;
      continue;
    }
    RegionRef region = it->region;
    it = g_native.erase(it);
    record_dropped(region);
  }
}

/* -------------------------------------------------------------------- */
/** \name Self-test (development: `Documents/touch_popups_check_request`)
 *
 * One of each kind from the main 3D view: a menu (shown natively; an item picked runs Blender's
 * operator and becomes Adjust Last Operation; undo takes it back), the same menu cancelled, and a
 * popover, a confirmation, an operator dialog and an enum search (each still Blender's: the
 * native views step aside, and Blender's own close path closes it with nothing done).
 *
 * Here: what the self-test shares with the bench's other checks, and what it reads and does of
 * this file's own state (`popups_private`). The self-test itself is in `sharit_popups_check.mm`.
 * \{ */

/** Runs `fn` in the main 3D view's context, as its header's buttons would. */
void popups_private::in_main_view(
    bContext *C, const std::function<void(wmWindow *, ScrArea *, ARegion *)> &fn)
{
  const door::Scope scope(C, door::Where::main_view());
  if (!scope.ok()) {
    return;
  }
  wmWindow *win = scope.target().win;
  ScrArea *area = scope.target().area;
  ARegion *region = scope.target().region;
  /* The pointer in the middle of the view (after a relaunch it is nowhere: a popup that closes
   * as the pointer leaves it would open away from it and close at once). */
  win->runtime->eventstate->xy[0] = BLI_rcti_cent_x(&region->winrct);
  win->runtime->eventstate->xy[1] = BLI_rcti_cent_y(&region->winrct);
  fn(win, area, region);
}

/** Each window's popups through Blender's own path, in that window's context (freeing a popup
 * updates the window's status bar, which needs the window: without it, a crash). */
void popups_private::close_all_blender_popups(bContext *C)
{
  /* Nothing of one case left for the next: SHARiT's records go with Blender's popups. */
  g_native.clear();
  g_popover_region = nullptr;
  g_popover_block = 0;
  g_popover_is_shelf = false;
  g_opening_child_of = nullptr;
  g_opening_title.clear();
  g_info_region = nullptr;
  g_settings_region = nullptr;
  g_search_region = nullptr;
  g_search_stamp.clear();
  g_pie_region = nullptr;
  g_pie_pointed = -1;
  dispatch_async(dispatch_get_main_queue(), ^{
    [g_menus removeAllObjects];
    pie_view_close();
    [SKPopover dismissCurrentAnimated:NO];
    info_sheet_close();
    settings_sheet_close();
    search_list_close();
  });
  /* (The splash's native stand-in goes with Blender's popups.) */
  welcome_dismiss();
  wmWindowManager *wm = CTX_wm_manager(C);
  for (wmWindow &win : wm->windows) {
    const door::Scope scope(C, door::Where::given(&win, nullptr, nullptr));
    ui::popup_handlers_remove_all(C, &win.runtime->modalhandlers);
  }
}

/* Development: a preview grid search, Blender's own (`template_common_search_menu` with 3 rows
 * of 8, what `template_ID_preview` opens), over the file's materials with their previews. A pick
 * is Blender's exec of the item, recorded (#search_grid_dev_picked). */
static std::string g_grid_dev_picked;

static void grid_dev_update(
    const bContext * /*C*/, void * /*arg*/, const char *str, ui::SearchItems *items, bool /*is_first*/)
{
  ListBaseT<ID> *lb = which_libbase(G_MAIN, ID_MA);
  if (lb == nullptr) {
    return;
  }
  for (ID &id : *lb) {
    if (str[0] && BLI_strcasestr(id.name + 2, str) == nullptr) {
      continue;
    }
    if (!ui::search_item_add(items, id.name + 2, &id, BKE_icon_id_ensure(&id), 0, 0)) {
      break;
    }
  }
}

static void grid_dev_exec(bContext * /*C*/, void * /*arg*/, void *item)
{
  g_grid_dev_picked = item ? static_cast<ID *>(item)->name + 2 : "";
}

static ui::Block *grid_dev_block(bContext *C, ARegion *region, void * /*arg*/)
{
  return ui::template_common_search_menu(
      C, region, grid_dev_update, nullptr, grid_dev_exec, nullptr, nullptr, 3, 8, 1.0f);
}

std::string search_grid_dev_open(bContext *C)
{
  g_grid_dev_picked.clear();
  bool opened = false;
  in_main_view(C, [&](wmWindow *, ScrArea *, ARegion *) {
    ui::popup_block_invoke(C, grid_dev_block, nullptr, nullptr);
    opened = true;
  });
  return opened ? "opened" : "no main view FAIL";
}

std::string search_grid_dev_picked()
{
  return g_grid_dev_picked.empty() ? "none" : g_grid_dev_picked;
}

/* What the self-test reads and does of this file's own state (the popups shown natively are kept
 * here, with Blender's pointers: the self-test gets them one at a time, never the records). */

bool popups_private::switch_on()
{
  return popups_active();
}

ARegion *popups_private::native_region(const size_t i)
{
  return g_native[i].region;
}

wmWindow *popups_private::native_win(const size_t i)
{
  return g_native[i].win;
}

int popups_private::native_menuretval(const size_t i)
{
  return g_native[i].handle()->menuretval;
}

void popups_private::native_opened_at(const size_t i, int r_xy[2])
{
  r_xy[0] = g_native[i].xy[0];
  r_xy[1] = g_native[i].xy[1];
}

bool popups_private::native_submenu(ARegion **r_region)
{
  const NativePopup *child = nullptr;
  for (const NativePopup &q : g_native) {
    child = q.parent ? &q : child;
  }
  if (child != nullptr) {
    *r_region = child->region;
  }
  return child != nullptr;
}

NSUInteger popups_private::menus_count()
{
  return g_menus.count;
}

void popups_private::native_pick(ARegion *region, const size_t index)
{
  picked(region, index);
}

void popups_private::native_cancel(ARegion *region)
{
  cancelled(region);
}

bool popups_private::native_is_item(const ui::Button &but)
{
  return kind_of(but) == Kind::Item;
}

ARegion *popups_private::pie_region()
{
  return g_pie_region;
}

ARegion *popups_private::popover_region()
{
  return g_popover_region;
}

bool popups_private::popover_described()
{
  return g_popover_described;
}

const std::string &popups_private::popover_panel()
{
  return g_popover_panel;
}

/** \} */

/** Whether `region` is a popup SHARiT shows natively (the native views don't step aside). */
bool popup_is_native(const ARegion *region)
{
  if (find(region) != nullptr) {
    return true;
  }
  /* The results box of the search shown natively: a second region Blender makes when the
   * search's field takes the keyboard, kept unseen (#search_tick) and with no record of its
   * own. Counted as Blender's, it made every native view under it step aside (the node canvas
   * under the search list: brushes and the viewport, 11-23). */
  NativePopup *p = g_search_region ? find(g_search_region) : nullptr;
  return p != nullptr && region_alive(*p) &&
         ui::region_searchbox_region_get(g_search_region) == region;
}

AssetShelf *popover_asset_shelf_now()
{
  if (!g_popover_is_shelf) {
    return nullptr;
  }
  ARegion *region = g_popover_region.get();
  const ui::Block *block = region ? region->runtime->uiblocks.first() : nullptr;
  return block ? shelf_of_block(*block) : nullptr;
}

}  // namespace blender::ed::sharit

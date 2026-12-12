/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * -=S=- Touch on Android: Blender's menus shown as native menus (as `sharit_popups.mm` on the
 * iPad). Blender builds and keeps its menu, its region hidden; the Java menu (`SharitMenus.java`)
 * shows its buttons and a pick runs Blender's button as a click on it would. A submenu is asked
 * of Blender through its button and comes through here again as the menu's child.
 *
 * Blender -> Java: `menu\t<id>\t<parent>\t<title>\t<x>\t<y>` and one line per item:
 *   `<index>\t<kind>\t<flags>\t<icon png>\t<label>\t<shortcut>`
 * kind: i item, t toggle, s submenu, h heading, - separator; flags: d disabled, c checked.
 * `menu_close\t<id>` when Blender's menu is gone.
 *
 * Java -> Blender: `m\tpick\t<id>\t<index>`, `m\tcancel\t<id>`.
 */

#include <algorithm>
#include <initializer_list>
#include <set>
#include <string>
#include <vector>

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_context.hh"
#include "BKE_screen.hh"
#include "DNA_screen_types.h"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"
#include "BLI_time.hh"
#include "BLI_vector.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "../../interface/interface_intern.hh"

#include "sharit_layout_reader.hh"
#include "sharit_panel_desc.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_desc.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

std::string icon_png_id(int icon);
const char *popover_native_set(const char *panel);
void popover_host_set(const std::string &set);
void popover_node_set(const PointerRNA &ptr);

namespace {

struct NativeMenu {
  int id = 0;
  int parent = 0;
  wmWindow *win = nullptr;
  /** Blender's popup region (compared, read only once found among the screen's regions). */
  ARegion *region = nullptr;
  /** A panel's popover shown as the native popover (its rows: #HOST_POPOVER). */
  bool popover = false;
  /** One of Blender's searches shown as the native list (`SharitSearch.java`). */
  bool search = false;
  /** An operator's settings dialog: its confirm button's index (-1: none). */
  int confirm = -1;
  /** A dialog's button was run: main-loop ticks since (Blender's handler runs its function on
   * its next pass, which the pointer's move lets through; the dialog closes itself). */
  int executed_ticks = 0;
  bool pass_seen = false;
  /** What Blender made the popup from: a new popup may get a closed one's region address. */
  const void *create_func = nullptr;
  const void *create_arg = nullptr;
  /** Closed through Blender (a pick or cancel): its region is no longer this menu's. */
  bool closing = false;
};

std::vector<NativeMenu> g_menus;
int g_next_id = 1;
/** A submenu asked of Blender from a native menu: the parent's id and the item's label. */
int g_opening_parent = 0;
std::string g_opening_title;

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
    case ui::ButtonType::ButToggle:
    case ui::ButtonType::Row:
      return but.rnaprop ? Kind::Toggle : Kind::Item;
    case ui::ButtonType::Pulldown:
    case ui::ButtonType::Block:
    case ui::ButtonType::Menu:
      return Kind::Submenu;
    default:
      return Kind::Skip;
  }
}

std::string item_name(const ui::Button &but)
{
  if (but.type == ui::ButtonType::Row && but.rnaprop &&
      RNA_property_type(but.rnaprop) == PROP_ENUM)
  {
    PointerRNA ptr = but.rnapoin;
    const char *name = nullptr;
    if (RNA_property_enum_name_gettexted(nullptr, &ptr, but.rnaprop, int(but.hardmax), &name) &&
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

bool supported(const ui::Block &block)
{
  if ((block.flag & (ui::BLOCK_PIE_MENU | ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)) ||
      ui::block_is_pie_menu(&block) || !ui::block_is_menu(&block))
  {
    return false;
  }
  bool any = false;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    const Kind k = kind_of(*but);
    if (k == Kind::Skip && but->type != ui::ButtonType::Label &&
        but->type != ui::ButtonType::SeprSpacer)
    {
      trace("menu: Blender's own (button type %d \"%s\")", int(but->type), but->str.c_str());
      return false;
    }
    if (ELEM(k, Kind::Item, Kind::Toggle, Kind::Submenu)) {
      if (but->str.empty() && item_name(*but).empty()) {
        return false;
      }
      any = true;
    }
  }
  return any;
}

std::string clean(std::string s)
{
  for (char &c : s) {
    if (c == '\t' || c == '\n') {
      c = ' ';
    }
  }
  return s;
}

std::string line_for(const ui::Button &but, const size_t index, const Kind k)
{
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
    label = item_name(but);
  }
  std::string flags;
  if (but.flag & ui::BUT_DISABLED) {
    flags += 'd';
  }
  if (k == Kind::Toggle) {
    PointerRNA ptr = but.rnapoin;
    bool on = false;
    if (but.type == ui::ButtonType::Row) {
      on = RNA_property_type(but.rnaprop) == PROP_ENUM ?
               RNA_property_enum_get(&ptr, but.rnaprop) == int(but.hardmax) :
               false;
    }
    else if (RNA_property_type(but.rnaprop) == PROP_BOOLEAN) {
      on = RNA_property_array_check(but.rnaprop) ?
               RNA_property_boolean_get_index(&ptr, but.rnaprop, std::max(but.rnaindex, 0)) :
               RNA_property_boolean_get(&ptr, but.rnaprop);
      if (ELEM(but.type,
               ui::ButtonType::ToggleN,
               ui::ButtonType::IconToggleN,
               ui::ButtonType::CheckboxN))
      {
        on = !on;
      }
    }
    if (on) {
      flags += 'c';
    }
  }
  const char kind = k == Kind::Toggle ? 't' : k == Kind::Submenu ? 's' : 'i';
  return std::to_string(index) + "\t" + kind + "\t" + flags + "\t" +
         (but.icon ? icon_png_id(int(but.icon)) : std::string()) + "\t" + clean(label) + "\t" +
         clean(shortcut);
}

/** Blender's handle of the menu's popup while it is open; null once it closed. */
ui::PopupBlockHandle *handle_of(const NativeMenu &m)
{
  if (m.win == nullptr) {
    return nullptr;
  }
  bScreen *screen = WM_window_get_active_screen(m.win);
  if (screen == nullptr) {
    return nullptr;
  }
  for (ARegion &region : screen->regionbase) {
    if (&region == m.region) {
      ui::PopupBlockHandle *h = static_cast<ui::PopupBlockHandle *>(region.regiondata);
      return (h != nullptr && h->region == &region) ? h : nullptr;
    }
  }
  return nullptr;
}

NativeMenu *find(const int id)
{
  for (NativeMenu &m : g_menus) {
    if (m.id == id) {
      return &m;
    }
  }
  return nullptr;
}

void region_hide(wmWindow *win, ARegion *region)
{
  region->flag |= RGN_FLAG_HIDDEN;
  region->runtime->visible = false;
  if (bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr) {
    screen->do_draw = true;
  }
}

void close_through_blender(NativeMenu &m, const int retval)
{
  m.closing = true;
  if (ui::PopupBlockHandle *h = handle_of(m)) {
    h->menuretval = retval;
    WM_event_add_mousemove(m.win);
  }
}

/* -------------------------------------------------------------------- */
/* Operators' settings dialogs (the iPad's `supported_settings` / `present_settings`): the
 * dialog's settings as rows of a panel set made for it, in the native popover with Cancel and
 * Blender's own confirm button. */

/** A dialog that stays open whose settings all sit on one operator's properties, with its
 * confirm and Cancel buttons and nothing else. `r_ptr`: those properties. */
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
  int settings = 0, pushes = 0;
  for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
    if (but->rnaprop != nullptr) {
      if (but->rnapoin.data == nullptr || but->rnapoin.type == nullptr ||
          !RNA_struct_is_a(but->rnapoin.type, RNA_OperatorProperties) ||
          (ptr.data != nullptr && ptr.data != but->rnapoin.data))
      {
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
  *r_ptr = ptr;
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

/** The dialog's panel set (registered under a name made from what it holds), its title, its
 * confirm button's index and label. */
std::string settings_set(const ui::Block &block,
                         std::string &r_title,
                         int &r_confirm,
                         std::string &r_confirm_label)
{
  std::string rows, pending_label;
  std::set<std::string> listed;
  r_confirm = -1;
  r_confirm_label = "OK";
  const auto add_row = [&](const std::string &row) {
    rows += (rows.empty() ? "" : ",\n        ") + row;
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
      const std::string identifier = RNA_property_identifier(but.rnaprop);
      PointerRNA owner = but.rnapoin;
      const std::string name = RNA_property_ui_name(but.rnaprop, &owner);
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
      }
    }
    else if (but.type == ui::ButtonType::Label && !but.str.empty()) {
      if (r_title.empty() && rows.empty() && pending_label.empty()) {
        r_title = but.str;
      }
      else {
        flush_label();
        pending_label = but.str;
      }
    }
    else if (but.type == ui::ButtonType::But) {
      const bool is_default = (but.flag & ui::BUT_ACTIVE_DEFAULT) != 0;
      if (but.str != "Cancel" && (r_confirm == -1 || is_default)) {
        r_confirm = int(i);
        r_confirm_label = but.str;
      }
    }
  }
  flush_label();
  if (!r_title.empty()) {
    rows = "{\"label\": \"" + json_text(r_title) + "\"}" + (rows.empty() ? "" : ",\n        ") +
           rows;
  }
  const std::string set = "{\n  \"root\": \"node\", \"needs\": \"\",\n  \"sections\": [\n    {\n"
                          "      \"id\": \"SHARIT_PT_operator_dialog\", \"hide_header\": true,\n"
                          "      \"rows\": [\n        " +
                          rows + "\n      ]\n    }\n  ]\n}\n";
  const std::string name = "sharit_operator_dialog_" +
                           std::to_string(std::hash<std::string>{}(set));
  panel_set_register(name, set);
  return name;
}

/* -------------------------------------------------------------------- */
/* Questions drawn as dialogs ("Save changes before closing?"): a native alert with Blender's
 * button names; the button picked is Blender's own, run by Blender's handler. */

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

/* -------------------------------------------------------------------- */
/* Information dialogs (the iPad's `supported_info` / `present_info`, `sharit_info_sheet.mm`):
 * a popup that stays open, made of text and links and nothing else (About), as a sheet. */

bool is_link(const ui::Button &but)
{
  return but.optype != nullptr && !but.str.empty() &&
         (STREQ(but.optype->idname, "WM_OT_url_open") ||
          STREQ(but.optype->idname, "WM_OT_url_open_preset"));
}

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
          return false;
        }
        link = true;
        break;
    }
  }
  return text && link;
}

/** `info\t<id>\t<title>\t<marked 0|1>`, then `P\t<paragraph, lines joined by \x1f>` and
 * `L\t<button index>\t<label>` lines in the block's order. */
std::string info_message(const int id, const ui::Block &block)
{
  std::string title, body;
  bool marked = false, paragraph_open = false;
  std::string paragraph;
  auto paragraph_end = [&]() {
    if (!paragraph.empty()) {
      body += "\nP\t" + paragraph;
      paragraph.clear();
    }
    paragraph_open = false;
  };
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    if (but.type == ui::ButtonType::Image && title.empty() && body.empty() && paragraph.empty()) {
      marked = true;
      continue;
    }
    if (but.type == ui::ButtonType::Label) {
      if (but.str.empty()) {
        continue;
      }
      if (!marked && title.empty() && body.empty() && paragraph.empty()) {
        title = but.str;
        continue;
      }
      paragraph += (paragraph.empty() ? "" : "\x1f") + clean(but.str);
      paragraph_open = true;
    }
    else if (is_link(but)) {
      paragraph_end();
      body += "\nL\t" + std::to_string(i) + "\t" +
              clean(but.str.substr(0, but.str.find(UI_SEP_CHAR)));
    }
    else if (ELEM(but.type, ui::ButtonType::Sepr, ui::ButtonType::SeprLine,
                  ui::ButtonType::SeprSpacer))
    {
      paragraph_end();
    }
  }
  paragraph_end();
  (void)paragraph_open;
  return "info\t" + std::to_string(id) + "\t" + clean(title) + "\t" + (marked ? "1" : "0") +
         body;
}

bool button_named(const ui::Button &but, std::initializer_list<const char *> names)
{
  for (const char *name : names) {
    if (but.str == name) {
      return true;
    }
  }
  return false;
}

/** `alert\t<id>\t<title>\t<message, lines joined by \x1f>` and per button
 * `<index>\t<label>\t<flags>` (c: cancel, x: destructive, a: default). */
std::string question_message(const int id, const ui::Block &block)
{
  std::string title, message, buttons;
  for (size_t i = 0; i < size_t(block.buttons_ptrs.size()); i++) {
    const ui::Button &but = *block.buttons_ptrs[int64_t(i)];
    if (but.type == ui::ButtonType::Label && !but.str.empty()) {
      if (title.empty()) {
        title = but.str;
      }
      else {
        message += (message.empty() ? "" : "\x1f") + clean(but.str);
      }
    }
    else if (but.type == ui::ButtonType::But) {
      std::string flags;
      if (button_named(but, {"Cancel"})) {
        flags += 'c';
      }
      if (button_named(
              but, {"Don't Save", "Discard", "Discard Changes", "Delete", "Remove", "Erase", "Revert"}))
      {
        flags += 'x';
      }
      if (but.flag & ui::BUT_ACTIVE_DEFAULT) {
        flags += 'a';
      }
      buttons += "\n" + std::to_string(i) + "\t" + clean(but.str) + "\t" + flags;
    }
  }
  return "alert\t" + std::to_string(id) + "\t" + clean(title) + "\t" + message + buttons;
}

/** Runs a dialog's button as a click runs it. Its function runs on Blender's handler's next
 * pass and closes the dialog itself (closing first would free what the function is given). */
void dialog_button_run(bContext *C, NativeMenu &m, ui::PopupBlockHandle *h, const int64_t index)
{
  ARegion *region = m.region;
  ui::Block *block = region->runtime->uiblocks.first();
  if (block == nullptr || index < 0 || index >= block->buttons_ptrs.size()) {
    close_through_blender(m, ui::RETURN_CANCEL);
    return;
  }
  ui::Button *but = block->buttons_ptrs[index].get();
  {
    const door::Scope scope(C, door::Where::given(m.win, h->ctx_area, h->ctx_region, region));
    if (ui::Button *old = ui::region_find_active_but(region)) {
      ui::button_active_free(C, old);
    }
    ui::button_execute(C, region, but);
  }
  m.executed_ticks = 1;
  m.pass_seen = false;
  WM_event_add_mousemove(m.win);
}

/* -------------------------------------------------------------------- */
/* Pies (the iPad's `supported_pie` / `present_pie`): Blender's pie, unseen, as a native ring of
 * capsules in Blender's eight directions; a pick runs Blender's button. */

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

/** The pie's button per direction (-1: none), when every item sits in a direction of its own. */
bool supported_pie(const ui::Block &block, int r_buttons[8])
{
  std::fill_n(r_buttons, 8, -1);
  if (!ui::block_is_pie_menu(&block) || block.pie_data == nullptr ||
      (block.flag & (ui::BLOCK_POPOVER | ui::BLOCK_SEARCH_MENU)))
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
        return false;
      }
      continue;
    }
    if (slot < 0 || (k != Kind::Item && k != Kind::Toggle) || r_buttons[slot] != -1) {
      trace("pie: Blender's own (button type %d \"%s\")", int(but.type), but.str.c_str());
      return false;
    }
    r_buttons[slot] = int(i);
    count++;
  }
  return count > 0;
}

/* -------------------------------------------------------------------- */
/* Searches (the iPad's `sharit_search_list.mm` and `search_tick`): Blender keeps searching, its
 * own text entry takes the keyboard; the list shows the box's rows, a pick is "that row active,
 * then Return". */

/** The search's button, when the popup is a search the native list shows: the search flag, one
 * search field and nothing else but text. */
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
  return (found != nullptr && found->items_update_fn != nullptr) ? found : nullptr;
}

std::string g_search_stamp;

/** One of the box's names as a row: the shortcut after Blender's separator and the menu path
 * before the last arrow go to the secondary text. `name\tdetail\ticon\tenabled`. */
std::string search_row(const std::string &raw, const int icon, const int64_t but_flags)
{
  std::string name = raw, detail;
  const size_t sep = name.rfind(UI_SEP_CHAR);
  if (sep != std::string::npos) {
    detail = name.substr(sep + 1);
    name = name.substr(0, sep);
  }
  const std::string arrow = " " UI_MENU_ARROW_SEP " ";
  const size_t last = name.rfind(arrow);
  if (last != std::string::npos) {
    std::string path = name.substr(0, last);
    for (size_t at = path.find(arrow); at != std::string::npos; at = path.find(arrow, at + 3)) {
      path.replace(at, arrow.size(), " \xE2\x80\xBA ");
    }
    detail = detail.empty() ? path : path + "  " + detail;
    name = name.substr(last + arrow.size());
  }
  const bool enabled = (but_flags & (ui::BUT_DISABLED | ui::BUT_INACTIVE)) == 0;
  return clean(name) + "\t" + clean(detail) + "\t" + (icon ? icon_png_id(icon) : std::string()) +
         "\t" + (enabled ? "1" : "0");
}

/** Each tick while a search shows natively: Blender's box stays unseen, the list gets what the
 * box holds when that changed. */
void search_tick(NativeMenu &m)
{
  const ui::Block *block = m.region->runtime->uiblocks.first();
  const ui::ButtonSearch *but = block ? search_button(*block) : nullptr;
  ARegion *box = ui::region_searchbox_region_get(m.region);
  const std::string query = (but && but->editstr) ? but->editstr : "";
  Vector<std::string> names;
  Vector<int> icons;
  Vector<int64_t> flags;
  int active = -1;
  bool more = false;
  if (box != nullptr) {
    if (!(box->flag & RGN_FLAG_HIDDEN) || box->runtime->visible) {
      region_hide(m.win, box);
    }
    ui::searchbox_native_items(box, names, icons, flags, &active, &more);
  }
  std::string out = "searchrows\t" + std::to_string(m.id) + "\t" + clean(query) + "\t" +
                    std::to_string(active) + "\t" + (more ? "1" : "0");
  for (int64_t i = 0; i < names.size(); i++) {
    out += "\n" + search_row(names[i], icons[i], flags[i]);
  }
  if (out == g_search_stamp) {
    return;
  }
  g_search_stamp = out;
  GHOST_android_sharit_ui(out.c_str());
}

}  // namespace

const void *create_func_of(const ui::PopupBlockHandle *handle)
{
  const ui::PopupBlockCreate &v = handle->popup_create_vars;
  return v.create_func ? reinterpret_cast<const void *>(v.create_func) :
                         reinterpret_cast<const void *>(v.handle_create_func);
}

bool popup_block_native_impl(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block);

bool popup_block_native(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block)
{
  if (U.interface_style.style != USER_INTERFACE_STYLE_TOUCH || !frame_active() ||
      handle == nullptr || block == nullptr || handle->region == nullptr)
  {
    return false;
  }
  const void *func = create_func_of(handle);
  const void *arg = handle->popup_create_vars.arg;
  for (auto it = g_menus.begin(); it != g_menus.end(); ++it) {
    if (it->region != handle->region) {
      continue;
    }
    if (!it->closing && it->create_func == func && it->create_arg == arg) {
      return true; /* A refresh of a menu shown already. */
    }
    /* A closed menu's region address, reused by a new popup: the old one is gone. */
    if (it->popover) {
      popover_host_set("");
    }
    GHOST_android_sharit_ui(("menu_close\t" + std::to_string(it->id)).c_str());
    g_menus.erase(it);
    break;
  }
  const bool shown = popup_block_native_impl(C, handle, block);
  for (NativeMenu &m : g_menus) {
    if (m.region == handle->region && m.create_func == nullptr) {
      m.create_func = func;
      m.create_arg = arg;
    }
  }
  return shown;
}

bool popup_block_native_impl(bContext *C, ui::PopupBlockHandle *handle, ui::Block *block)
{
  trace("popup: pie %d flag %x buttons %d", int(ui::block_is_pie_menu(block)), unsigned(block->flag),
        int(block->buttons_ptrs.size()));
  if (block->flag & ui::BLOCK_POPOVER) {
    const PanelType *pt = ui::popover_panel_type_get(handle);
    const char *set = pt ? popover_native_set(pt->idname) : nullptr;
    /* -=S=- 1.04 (12-08): a popover without a description, read by the layout reader when
     * it reads it whole (Selectability & Visibility, add-ons' popovers): the iPad's
     * `popup_set_from_block`. */
    static std::string read_set;
    if (set == nullptr && pt != nullptr) {
      const ed::sharit::ReadPanel read = ed::sharit::layout_reader_read_block(
          *block, std::string("SHARIT_PT_popover_") + pt->idname, "", false);
      if (read.whole && !read.section_json.empty()) {
        const std::string section = "{\"hide_header\": true, " + read.section_json.substr(1);
        const std::string json = "{\"root\": \"scene\", \"needs\": \"\", \"sections\": [" +
                                 section + "]}";
        read_set = "sharit_popover_" + std::to_string(std::hash<std::string>{}(json));
        panel_set_register(read_set, json);
        set = read_set.c_str();
        trace("popup: %s read by the layout reader", pt->idname);
      }
      else {
        std::string why;
        for (const std::string &u : read.unread) {
          why += u + "; ";
        }
        trace("popup: %s not read whole: %s", pt->idname, why.c_str());
      }
    }
    wmWindow *win = CTX_wm_window(C);
    if (set == nullptr || win == nullptr) {
      return false;
    }
    /* One native popover at a time: an older one is closed. */
    for (NativeMenu &old : g_menus) {
      if (old.popover) {
        close_through_blender(old, ui::RETURN_CANCEL);
      }
    }
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    m.popover = true;
    g_menus.push_back(m);
    popover_node_set(PointerRNA());
    popover_host_set(set);
    const rcti &r = handle->region->winrct;
    const int height = WM_window_native_pixel_y(win);
    region_hide(win, handle->region);
    const std::string out = "popopen\t" + std::to_string(m.id) + "\t" + std::to_string(r.xmin) +
                            "\t" + std::to_string(height - r.ymax) + "\t" + set;
    GHOST_android_sharit_ui(out.c_str());
    return true;
  }
  if (const ui::ButtonSearch *sbut = search_button(*block)) {
    wmWindow *win = CTX_wm_window(C);
    if (win == nullptr) {
      return false;
    }
    for (NativeMenu &old : g_menus) {
      if (old.search) {
        close_through_blender(old, ui::RETURN_CANCEL);
      }
    }
    std::string title;
    for (const std::unique_ptr<ui::Button> &b : block->buttons_ptrs) {
      if (b->type == ui::ButtonType::Label && !b->str.empty() && title.empty()) {
        title = b->str;
      }
    }
    if (title.empty() && sbut->optype != nullptr) {
      title = WM_operatortype_name(sbut->optype, sbut->opptr);
    }
    if (title.empty()) {
      title = "Search";
    }
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    m.search = true;
    g_menus.push_back(m);
    g_search_stamp.clear();
    region_hide(win, handle->region);
    const int grid = sbut->preview_rows > 0 ? std::max(int(sbut->preview_cols), 1) : 0;
    const std::string out = "search\t" + std::to_string(m.id) + "\t" + clean(title) + "\t" +
                            std::to_string(grid);
    GHOST_android_sharit_ui(out.c_str());
    return true;
  }
  if (supported_info(*block)) {
    wmWindow *win = CTX_wm_window(C);
    if (win == nullptr) {
      return false;
    }
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    g_menus.push_back(m);
    region_hide(win, handle->region);
    trace("popup: an information dialog, native sheet");
    GHOST_android_sharit_ui(info_message(m.id, *block).c_str());
    return true;
  }
  if (supported_question(*block)) {
    wmWindow *win = CTX_wm_window(C);
    if (win == nullptr) {
      return false;
    }
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    g_menus.push_back(m);
    region_hide(win, handle->region);
    GHOST_android_sharit_ui(question_message(m.id, *block).c_str());
    return true;
  }
  PointerRNA settings_ptr = {};
  if (supported_settings(*block, &settings_ptr)) {
    wmWindow *win = CTX_wm_window(C);
    if (win == nullptr) {
      return false;
    }
    for (NativeMenu &old : g_menus) {
      if (old.popover) {
        close_through_blender(old, ui::RETURN_CANCEL);
      }
    }
    std::string title, confirm_label;
    int confirm = -1;
    const std::string set = settings_set(*block, title, confirm, confirm_label);
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    m.popover = true;
    m.confirm = confirm;
    g_menus.push_back(m);
    popover_node_set(settings_ptr);
    popover_host_set(set);
    /* Centred under the top of the window, where Blender centres its dialogs. */
    const int width = WM_window_native_pixel_x(win);
    region_hide(win, handle->region);
    const std::string out = "popopen\t" + std::to_string(m.id) + "\t" +
                            std::to_string(std::max(0, width / 2 - 480)) + "\t" +
                            std::to_string(WM_window_native_pixel_y(win) / 5) + "\t" + set + "\t" +
                            clean(confirm_label);
    trace("dialog: native settings (\"%s\", %s)", title.c_str(), set.c_str());
    GHOST_android_sharit_ui(out.c_str());
    return true;
  }
  int pie_buttons[8];
  if (supported_pie(*block, pie_buttons)) {
    wmWindow *win = CTX_wm_window(C);
    if (win == nullptr) {
      return false;
    }
    NativeMenu m;
    m.id = g_next_id++;
    m.win = win;
    m.region = handle->region;
    g_menus.push_back(m);
    const int height = WM_window_native_pixel_y(win);
    const int *xy = win->runtime->eventstate->xy;
    const char *title = block->pie_data->title;
    std::string out = "pie\t" + std::to_string(m.id) + "\t" + clean(title ? title : "") + "\t" +
                      std::to_string(xy[0]) + "\t" + std::to_string(height - xy[1]);
    for (int slot = 0; slot < 8; slot++) {
      if (pie_buttons[slot] < 0) {
        continue;
      }
      const ui::Button &but = *block->buttons_ptrs[pie_buttons[slot]];
      /* `<slot>\t` + the menu line (`<index>\t<kind>\t<flags>\t<icon>\t<label>\t<shortcut>`). */
      out += "\n" + std::to_string(slot) + "\t" +
             line_for(but, size_t(pie_buttons[slot]), kind_of(but));
    }
    /* The native ring takes the gesture: the key's release must not apply or cancel Blender's
     * pie (a release counts as a drag when Blender moved the pie in from the screen's edge). */
    block->pie_data->flags |= ui::PIE_CLICK_STYLE;
    region_hide(win, handle->region);
    trace("pie: native (%s)", out.c_str());
    GHOST_android_sharit_ui(out.c_str());
    return true;
  }
  if (!supported(*block)) {
    return false;
  }
  wmWindow *win = CTX_wm_window(C);
  if (win == nullptr) {
    return false;
  }
  NativeMenu m;
  m.id = g_next_id++;
  m.parent = g_opening_parent;
  m.win = win;
  m.region = handle->region;
  const std::string title = g_opening_parent ? g_opening_title : std::string();
  g_opening_parent = 0;
  g_opening_title.clear();
  g_menus.push_back(m);

  const rcti &r = handle->region->winrct;
  const int height = WM_window_native_pixel_y(win);
  std::string out = "menu\t" + std::to_string(m.id) + "\t" + std::to_string(m.parent) + "\t" +
                    clean(title) + "\t" + std::to_string(r.xmin) + "\t" +
                    std::to_string(height - r.ymax);
  for (size_t i = 0; i < size_t(block->buttons_ptrs.size()); i++) {
    const ui::Button &but = *block->buttons_ptrs[int64_t(i)];
    const Kind k = kind_of(but);
    if (k == Kind::Skip) {
      continue;
    }
    if (k == Kind::Separator) {
      out += "\n" + std::to_string(i) + "\t-\t\t\t\t";
      continue;
    }
    if (k == Kind::Heading) {
      out += "\n" + std::to_string(i) + "\th\t\t\t" + clean(but.str) + "\t";
      continue;
    }
    out += "\n" + line_for(but, i, k);
  }
  region_hide(win, handle->region);
  GHOST_android_sharit_ui(out.c_str());
  return true;
}

bool popup_event_held(ui::PopupBlockHandle *menu, const wmEvent *event)
{
  if (menu == nullptr || menu->menuretval != 0) {
    return false; /* (Closing: Blender's handler takes the move that closes it.) */
  }
  bool native = false;
  for (NativeMenu &m : g_menus) {
    if (m.region == menu->region && m.executed_ticks > 0) {
      /* A dialog's button was run: a move goes through so Blender's handler makes its pass and
       * runs the button's function; presses stay held. */
      if (event->type == MOUSEMOVE) {
        m.pass_seen = true;
        return false;
      }
      return true;
    }
  }
  for (const NativeMenu &m : g_menus) {
    native = native || m.region == menu->region;
    /* A submenu closing (picked or cancelled): its root menu's handler takes the move. */
    if (const ui::PopupBlockHandle *h = handle_of(m)) {
      if (h->menuretval != 0) {
        return false;
      }
    }
  }
  /* The pointer is the native menu's: a touch elsewhere would hover or pick Blender's hidden
   * buttons (a submenu opening by itself). Keys, timers and Return go through. */
  return native && (ISMOUSE_MOTION(event->type) || ISMOUSE_BUTTON(event->type) ||
                    ISMOUSE_WHEEL(event->type) || event->type == MOUSEPAN ||
                    event->type == MOUSEZOOM || event->type == MOUSEROTATE ||
                    /* A submenu button under the pointer opens itself on a timer. */
                    event->type == TIMER ||
                    /* The native window took the focus: Blender's window is not left (a pie
                     * cancels itself on it). */
                    event->type == WINDEACTIVATE);
}

void popups_tick(bContext * /*C*/)
{
  for (auto it = g_menus.begin(); it != g_menus.end();) {
    if (handle_of(*it) == nullptr) {
      if (it->popover) {
        popover_host_set("");
      }
      GHOST_android_sharit_ui(("menu_close\t" + std::to_string(it->id)).c_str());
      it = g_menus.erase(it);
      continue;
    }
    /* (A refresh may show the region again: it stays hidden.) */
    if (!(it->region->flag & RGN_FLAG_HIDDEN)) {
      region_hide(it->win, it->region);
    }
    if (it->search) {
      search_tick(*it);
    }
    if (it->executed_ticks > 0) {
      ui::PopupBlockHandle *h = handle_of(*it);
      if (h && !h->menuretval) {
        it->executed_ticks++;
        if (it->executed_ticks % 10 == 0) {
          WM_event_add_mousemove(it->win);
        }
        if (it->executed_ticks > 90 && it->pass_seen) {
          /* The function ran and the dialog stayed open: it has no native view any more. */
          it->executed_ticks = 0;
          close_through_blender(*it, ui::RETURN_OK);
        }
      }
    }
    ++it;
  }
}

bool popups_command(bContext *C, const std::string &command)
{
  if (command.size() < 2 || command[0] != 'm' || command[1] != '\t') {
    return false;
  }
  std::vector<std::string> f;
  size_t start = 2;
  while (true) {
    const size_t tab = command.find('\t', start);
    f.push_back(command.substr(start, tab == std::string::npos ? std::string::npos : tab - start));
    if (tab == std::string::npos) {
      break;
    }
    start = tab + 1;
  }
  if (f.size() < 2) {
    return true;
  }
  NativeMenu *m = find(std::atoi(f[1].c_str()));
  if (m == nullptr) {
    return true;
  }
  ui::PopupBlockHandle *h = handle_of(*m);
  if (h == nullptr) {
    return true;
  }
  if (f[0] == "cancel") {
    const int parent = m->parent;
    close_through_blender(*m, ui::RETURN_CANCEL);
    if (NativeMenu *pm = parent ? find(parent) : nullptr) {
      close_through_blender(*pm, ui::RETURN_CANCEL);
    }
    return true;
  }
  if (f[0] == "dlgok") {
    /* The settings dialog's own confirm button. */
    dialog_button_run(C, *m, h, m->confirm);
    return true;
  }
  if (f[0] == "qpick" && f.size() >= 3) {
    /* A question's button. */
    dialog_button_run(C, *m, h, std::atoll(f[2].c_str()));
    return true;
  }
  if (f[0] == "spick" && f.size() >= 3) {
    /* The row made active in Blender's box, then Return to its text entry: its own apply. */
    ARegion *box = ui::region_searchbox_region_get(m->region);
    if (box == nullptr || !ui::searchbox_native_set_active(box, std::atoi(f[2].c_str()))) {
      close_through_blender(*m, ui::RETURN_CANCEL);
      return true;
    }
    wmEvent event = *m->win->runtime->eventstate;
    event.type = EVT_RETKEY;
    event.val = KM_PRESS;
    event.flag = eWM_EventFlag(0);
    event.modifier = wmEventModifierFlag(0);
    event.keymodifier = EVENT_NONE;
    event.custom = 0;
    event.customdata = nullptr;
    event.customdata_free = false;
    event.utf8_buf[0] = '\0';
    WM_event_add(m->win, &event);
    return true;
  }
  if (f[0] != "pick" || f.size() < 3) {
    return true;
  }
  ARegion *region = m->region;
  ui::Block *block = region->runtime->uiblocks.first();
  const int64_t index = std::atoll(f[2].c_str());
  if (block == nullptr || index < 0 || index >= block->buttons_ptrs.size()) {
    close_through_blender(*m, ui::RETURN_CANCEL);
    return true;
  }
  ui::Button *but = block->buttons_ptrs[index].get();
  if (but->flag & ui::BUT_DISABLED) {
    return true;
  }
  const door::Scope scope(C, door::Where::given(m->win, h->ctx_area, h->ctx_region, region));
  ui::Button *old = ui::region_find_active_but(region);
  if (old != nullptr && old != but) {
    ui::button_active_free(C, old);
  }
  if (kind_of(*but) == Kind::Submenu) {
    /* Blender opens the submenu from this (hidden) menu's button: made active, then Return. */
    g_opening_parent = m->id;
    g_opening_title = but->str.substr(0, but->str.find(UI_SEP_CHAR));
    if (ui::region_find_active_but(region) != but) {
      ui::button_activate_over(C, region, but);
    }
    wmEvent event = *m->win->runtime->eventstate;
    event.type = EVT_RETKEY;
    event.val = KM_PRESS;
    event.flag = eWM_EventFlag(0);
    event.modifier = wmEventModifierFlag(0);
    event.custom = 0;
    event.customdata = nullptr;
    event.customdata_free = false;
    event.utf8_buf[0] = '\0';
    WM_event_add(m->win, &event);
    return true;
  }
  if (but->optype != nullptr && but->opcontext == wm::OpCallContext::ExecRegionWin) {
    but->opcontext = wm::OpCallContext::InvokeRegionWin;
  }
  ui::button_execute(C, region, but);
  close_through_blender(*m, ui::RETURN_OK);
  return true;
}

}  // namespace blender::ed::sharit::android

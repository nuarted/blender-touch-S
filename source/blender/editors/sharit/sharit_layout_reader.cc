/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- (12-08): the layout reader, first version (see `sharit_layout_reader.hh`). The design
 * is the 12-07 sizing note (`notes/interface-reader-python-layouts-1207.md`): read the finished
 * block, not the Python calls. A panel's draw (and its sub-panels') goes into a block no region
 * holds, laid out as Blender would, then each button becomes a row:
 *
 * - a property (bool, int, float, enum, string, an ID pointer) by its path from its data-block,
 *   in a section whose data is that data-block (rows of another one go in a sub-section of
 *   their own, no header);
 * - an operator with the properties its button set;
 * - a menu button as `wm.call_menu` with the menu's name;
 * - a label (one before a control on the same line names that control, as
 *   `use_property_split`'s left column does); separators are dropped.
 *
 * Anything else (a list, a popover, a button with a function of its own, a template's picture)
 * is not read: the panel is then not "whole", and is left to Blender's layout (the Properties'
 * "Show in Blender's Layout" row).
 */

#include <algorithm>
#include <dlfcn.h>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "BLT_translation.hh"

#include "BKE_context.hh"
#include "BLI_listbase.hh"
#include "BKE_screen.hh"

#include "DNA_ID.h"
#include "DNA_screen_types.h"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_path.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "UI_interface_c.hh"
#include "UI_interface_layout.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "sharit_layout_reader.hh"
#include "sharit_panel_bind.hh"

namespace blender::ed::sharit {

static std::string json_string(const std::string &s)
{
  std::string out = "\"";
  for (const char c : s) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if ((unsigned char)c < 0x20) {
          char buf[8];
          snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        }
        else {
          out += c;
        }
    }
  }
  return out + "\"";
}

/** An operator's name as Python writes it (`image.new`), as the panel sets do. */
static std::string py_idname(const wmOperatorType *ot)
{
  char py[OP_MAX_TYPENAME];
  WM_operator_py_idname(py, ot->idname);
  return py;
}

static std::string reader_icon_name(const int icon)
{
  if (icon == ICON_NONE) {
    return "";
  }
  const char *id = nullptr;
  if (RNA_enum_identifier(rna_enum_icon_items, icon, &id) && id) {
    return id;
  }
  return "";
}

/** The data-block a section's rows are read from, as the engine's `id:` data. */
static std::string id_data_path(const ID *id)
{
  /* (By its type and name, `id:`, not Python: sets made at run time run no Python.) */
  return id_data_ref(id);
}

/** An operator's set properties as the engine's `props` (JSON values). */
static std::string op_props_json(PointerRNA *opptr, bool *r_ok)
{
  *r_ok = true;
  if (opptr == nullptr || opptr->data == nullptr) {
    return "{}";
  }
  std::string out = "{";
  bool first = true;
  RNA_STRUCT_BEGIN (opptr, prop) {
    if (!RNA_property_is_set(opptr, prop) || STREQ(RNA_property_identifier(prop), "rna_type")) {
      continue;
    }
    std::string value;
    const PropertyType type = RNA_property_type(prop);
    if (RNA_property_array_check(prop)) {
      *r_ok = false; /* (An array setting: not in the engine's props yet.) */
      continue;
    }
    switch (type) {
      case PROP_BOOLEAN:
        value = RNA_property_boolean_get(opptr, prop) ? "true" : "false";
        break;
      case PROP_INT:
        value = std::to_string(RNA_property_int_get(opptr, prop));
        break;
      case PROP_FLOAT: {
        char buf[64];
        snprintf(buf, sizeof(buf), "%.9g", RNA_property_float_get(opptr, prop));
        value = buf;
        if (value.find_first_of(".eE") == std::string::npos) {
          value += ".0";
        }
        break;
      }
      case PROP_STRING:
        value = json_string(RNA_property_string_get(opptr, prop));
        break;
      case PROP_ENUM: {
        const char *id = nullptr;
        const int v = RNA_property_enum_get(opptr, prop);
        if (RNA_property_enum_identifier(nullptr, opptr, prop, v, &id) && id) {
          value = json_string(id);
        }
        else {
          *r_ok = false;
          continue;
        }
        break;
      }
      default:
        *r_ok = false;
        continue;
    }
    out += std::string(first ? "" : ", ") + json_string(RNA_property_identifier(prop)) + ": " + value;
    first = false;
  }
  RNA_STRUCT_END;
  return out + "}";
}

/** One row read, before the rows are put in sections by their data. */
struct ReadRow {
  std::string data; /* (Empty: the section's own; rows with no data: labels, operators.) */
  std::string json;
  /** Its property, to read an expanded enum's several buttons as one row. */
  std::string key;
  /** An operator or a menu button, and its line (Blender's rectangle): operators side by side
   * on one line are one row of buttons, as Blender lays them out. */
  bool op = false;
  float ymin = 0.0f, ymax = 0.0f;
};

/** `template_ID`'s browse button (its menu Blender's `id_search_menu`, a static function: known
 * by its name the first time, by its address after). */
static bool is_id_browse(const ui::Button &but)
{
  static void *known = nullptr;
  if (but.type != ui::ButtonType::Block || but.block_create_func == nullptr ||
      but.func_argN == nullptr)
  {
    return false;
  }
  void *fn = reinterpret_cast<void *>(but.block_create_func);
  if (known) {
    return fn == known;
  }
  Dl_info info = {};
  if (dladdr(fn, &info) && info.dli_sname && strstr(info.dli_sname, "id_search_menu")) {
    known = fn;
    return true;
  }
  return false;
}

static bool same_line(const ui::Button &a, const ui::Button &b)
{
  const float mid_a = 0.5f * (a.rect.ymin + a.rect.ymax);
  return mid_a >= b.rect.ymin && mid_a <= b.rect.ymax;
}

/* (editors, 12-09: the 3D view's Selectability & Visibility, every type twice as a switch row.)
 * A label, then on its line only icon toggles (a boolean's button with an icon, no text and no
 * emboss: Blender's restriction columns): ONE row, the label with its icon and the toggles at its
 * end, `{"label", "icon", "toggles": [{"prop", "icon", "icon_off", "invert", "active"}]}`. A line
 * holding anything else is read as before. */

/** Whether a button is an icon toggle as above. */
static bool is_icon_toggle(const ui::Button &but)
{
  if (but.rnaprop == nullptr || but.rnapoin.data == nullptr ||
      RNA_property_type(but.rnaprop) != PROP_BOOLEAN || !but.str.empty() || but.icon == ICON_NONE ||
      !ELEM(but.emboss, ui::EmbossType::None, ui::EmbossType::NoneOrStatus))
  {
    return false;
  }
  return ELEM(but.type,
              ui::ButtonType::IconToggle,
              ui::ButtonType::IconToggleN,
              ui::ButtonType::Toggle,
              ui::ButtonType::ToggleN);
}

/** An icon's other state by Blender's names (`HIDE_OFF` / `HIDE_ON`, `RESTRICT_SELECT_OFF` /
 * `_ON`); empty when it has none. */
static std::string icon_other_state(const std::string &name)
{
  std::string other;
  if (name.size() > 4 && name.compare(name.size() - 4, 4, "_OFF") == 0) {
    other = name.substr(0, name.size() - 4) + "_ON";
  }
  else if (name.size() > 3 && name.compare(name.size() - 3, 3, "_ON") == 0) {
    other = name.substr(0, name.size() - 3) + "_OFF";
  }
  int value = 0;
  return !other.empty() && RNA_enum_value_from_id(rna_enum_icon_items, other.c_str(), &value) ?
             other :
             std::string();
}

/** An icon's family without its state (`HIDE`, `RESTRICT_SELECT`). */
static std::string icon_family(const std::string &name)
{
  for (const char *end : {"_OFF", "_ON"}) {
    const size_t n = strlen(end);
    if (name.size() > n && name.compare(name.size() - n, n, end) == 0) {
      return name.substr(0, name.size() - n);
    }
  }
  return name;
}

/** The icon toggles on `label`'s line, from `from` on, as one row's JSON (empty: the line holds
 * something else, or none). `r_last`: the line's last button. */
static std::string icon_toggles_row(const ui::Block &block,
                                    const int64_t from,
                                    const ui::Button &label,
                                    std::string *r_data,
                                    std::string *r_key,
                                    int64_t *r_last)
{
  struct Toggle {
    std::string path, icon_on, icon_off, family;
    bool invert = false, value = false, shown_off_icon = false;
  };
  std::vector<Toggle> toggles;
  std::string data;
  int64_t last = from - 1;
  for (int64_t j = from; j < block.buttons_ptrs.size(); j++) {
    const ui::Button &but = *block.buttons_ptrs[j];
    if (!same_line(label, but)) {
      break;
    }
    if (ELEM(but.type, ui::ButtonType::Sepr, ui::ButtonType::SeprLine, ui::ButtonType::SeprSpacer,
             ui::ButtonType::Decorator))
    {
      last = j;
      continue;
    }
    if (!is_icon_toggle(but)) {
      return "";
    }
    PointerRNA ptr = but.rnapoin;
    const std::string d = id_data_path(ptr.owner_id);
    const std::optional<std::string> path = RNA_path_from_ID_to_property(&ptr, but.rnaprop);
    if (d.empty() || !path || path->empty() || (!data.empty() && d != data)) {
      return "";
    }
    data = d;
    Toggle t;
    t.path = *path;
    const bool array = RNA_property_array_check(but.rnaprop);
    if (array && but.rnaindex < 0) {
      return "";
    }
    if (array) {
      t.path += "[" + std::to_string(but.rnaindex) + "]";
    }
    t.value = array ? RNA_property_boolean_get_index(&ptr, but.rnaprop, but.rnaindex) :
                      RNA_property_boolean_get(&ptr, but.rnaprop);
    t.invert = ELEM(but.type, ui::ButtonType::ToggleN, ui::ButtonType::IconToggleN) ||
               (but.drawflag & ui::BUT_CHECKBOX_INVERT);
    /* The icons by the value: the one shown now is the value's, the other by its name (an RNA
     * property's own consecutive icons: the next one is on). */
    if (RNA_property_flag(but.rnaprop) & PROP_ICONS_CONSECUTIVE) {
      t.icon_off = reader_icon_name(but.icon);
      t.icon_on = reader_icon_name(but.icon + 1);
      if (RNA_property_flag(but.rnaprop) & PROP_ICONS_REVERSE) {
        std::swap(t.icon_on, t.icon_off);
      }
    }
    else {
      const std::string shown = reader_icon_name(but.icon);
      std::string other = icon_other_state(shown);
      if (other.empty()) {
        other = shown;
      }
      t.icon_on = t.value ? shown : other;
      t.icon_off = t.value ? other : shown;
    }
    if (t.icon_on.empty() || t.icon_off.empty()) {
      return "";
    }
    t.family = icon_family(t.icon_on);
    /* (`HIDE_OFF`, `RESTRICT_VIEW_OFF`: the open eye, shown while the type is visible.) */
    t.shown_off_icon = t.value ? t.icon_on.size() > 4 &&
                                     t.icon_on.compare(t.icon_on.size() - 4, 4, "_OFF") == 0 :
                                 t.icon_off.size() > 4 &&
                                     t.icon_off.compare(t.icon_off.size() - 4, 4, "_OFF") == 0;
    toggles.push_back(std::move(t));
    last = j;
  }
  if (toggles.empty()) {
    return "";
  }
  /* Blender's rule for its restriction columns (the Outliner's, this popover's `rowsub.active`):
   * selecting greys out while the eye is closed. Read by the icons, the same whatever the values
   * are now (a set that changed with them would be shown again on every tap). */
  std::string visible;
  for (const Toggle &t : toggles) {
    if (ELEM(t.family, "HIDE", "RESTRICT_VIEW")) {
      /* Visible while the value is the one its open eye (`_OFF`) is shown for. */
      const bool visible_when = t.shown_off_icon ? t.value : !t.value;
      visible = (visible_when ? "" : "not ") + t.path;
      break;
    }
  }
  std::string json = "{\"label\": " + json_string(label.str);
  const std::string label_icon = reader_icon_name(label.icon);
  if (!label_icon.empty()) {
    json += ", \"icon\": " + json_string(label_icon);
  }
  json += ", \"toggles\": [";
  for (size_t i = 0; i < toggles.size(); i++) {
    const Toggle &t = toggles[i];
    json += std::string(i ? ", " : "") + "{\"prop\": " + json_string(t.path) +
            ", \"icon\": " + json_string(t.icon_on) + ", \"icon_off\": " + json_string(t.icon_off);
    if (t.invert) {
      json += ", \"invert\": true";
    }
    if (!visible.empty() && t.family == "RESTRICT_SELECT") {
      json += ", \"active\": " + json_string(visible);
    }
    json += "}";
  }
  *r_data = data;
  *r_key = data + "|" + toggles.front().path + "|toggles";
  *r_last = last;
  return json + "]}";
}

/** `pt` laid out `width_px` wide in the context `C` has now, as Blender lays it out (nothing is
 * drawn); the caller frees it. */
static ui::Block *panel_block_make(bContext *C, PanelType *pt, const int width_px)
{
  ui::Block *block = ui::block_begin(
      C, CTX_data_scene(C), CTX_wm_window(C), nullptr, "sharit_layout_reader", ui::EmbossType::Emboss);
  /* (A block made without a region is tagged as a menu; cleared, its buttons are made as in
   * Blender's region blocks, as the Outliner's reader does.) */
  block->flag &= ~ui::BLOCK_LOOP;
  block->auto_open = false;
  const uiStyle *style = ui::style_get_dpi();
  ui::Layout &layout = ui::block_layout(block,
                                        ui::LayoutDirection::Vertical,
                                        ui::LayoutType::Panel,
                                        0,
                                        0,
                                        std::max(width_px, 200),
                                        0,
                                        0,
                                        style);
  ui::UI_paneltype_draw(C, pt, &layout);
  ui::block_layout_resolve(block);
  return block;
}

std::string layout_reader_json_string(const std::string &s)
{
  return json_string(s);
}

ReadPanel layout_reader_read_panel(bContext *C, PanelType *pt, const int width_px)
{
  ReadPanel out;
  if (C == nullptr || pt == nullptr || pt->draw == nullptr) {
    out.whole = false;
    return out;
  }
  ui::Block *block = panel_block_make(C, pt, width_px);
  out = layout_reader_read_block(*block,
                                 pt->idname,
                                 CTX_IFACE_(pt->translation_context, pt->label),
                                 pt->flag & PANEL_TYPE_DEFAULT_CLOSED);
  ui::block_free(C, block);
  return out;
}

bool layout_reader_with_panel_block(bContext *C,
                                    PanelType *pt,
                                    const int width_px,
                                    const FunctionRef<void(ui::Block &block)> fn)
{
  if (C == nullptr || pt == nullptr || pt->draw == nullptr) {
    return false;
  }
  ui::Block *block = panel_block_make(C, pt, width_px);
  fn(*block);
  ui::block_free(C, block);
  return true;
}

/** `region`'s top-level panel type `idname` (null: none). */
static PanelType *region_panel_type(ARegion *region, const std::string &idname)
{
  if (region == nullptr || region->runtime == nullptr || region->runtime->type == nullptr) {
    return nullptr;
  }
  for (PanelType &pt : region->runtime->type->paneltypes) {
    if (pt.parent == nullptr && idname == pt.idname) {
      return &pt;
    }
  }
  return nullptr;
}

/** The width the sidebar's panels are read at (`sidebar_category_read`'s). */
static int region_read_width(const ARegion *region)
{
  return region->winx > 100 ? region->winx : 500;
}

static bool blender_button_is_number(const ui::Button &but)
{
  return ELEM(but.type, ui::ButtonType::Num, ui::ButtonType::NumSlider);
}

std::vector<BlenderButtonValue> layout_reader_button_values(bContext *C,
                                                            ARegion *region,
                                                            const std::string &panel_idname)
{
  std::vector<BlenderButtonValue> out;
  PanelType *pt = region_panel_type(region, panel_idname);
  layout_reader_with_panel_block(C, pt, pt ? region_read_width(region) : 0, [&](ui::Block &block) {
    out.resize(size_t(block.buttons_ptrs.size()));
    for (int64_t i = 0; i < block.buttons_ptrs.size(); i++) {
      ui::Button *but = block.buttons_ptrs[i].get();
      if (but->poin == nullptr || but->rnaprop != nullptr) {
        continue;
      }
      BlenderButtonValue &v = out[size_t(i)];
      v.found = true;
      v.number = blender_button_is_number(*but);
      v.value = v.number ? ui::button_value_get(but) : 0.0;
      v.pushed = v.number ? false : ui::button_is_pushed(but) != 0;
    }
  });
  return out;
}

bool layout_reader_button_apply(bContext *C,
                                ARegion *region,
                                const std::string &panel_idname,
                                const int index,
                                const bool number,
                                const double value,
                                const bool undo)
{
  PanelType *pt = region_panel_type(region, panel_idname);
  bool ran = false;
  /* (Blender's panels take their starting values from the evaluated data as they are drawn: the
   * Transform panel's Dimensions keep the evaluated size and the scale as "before". Between two
   * clicks Blender has redrawn, so evaluated again; two applies in a row here (a drag's moves, a
   * typed value's change then its end) must see the first one's result the same way.) */
  if (pt) {
    CTX_data_ensure_evaluated_depsgraph(C);
  }
  layout_reader_with_panel_block(C, pt, pt ? region_read_width(region) : 0, [&](ui::Block &block) {
    if (index < 0 || index >= block.buttons_ptrs.size()) {
      return;
    }
    ui::Button *but = block.buttons_ptrs[index].get();
    if (but->poin == nullptr || but->rnaprop != nullptr || (but->flag & ui::BUT_DISABLED) ||
        blender_button_is_number(*but) != number)
    {
      return;
    }
    if (!number && (ui::button_is_pushed(but) != 0) == (value != 0.0)) {
      ran = true; /* (Pressed as asked already.) */
      return;
    }
    /* (Blender's execute wants the block in the region's list, for its time: as the Outliner's
     * and the Action editor's native rows run Blender's buttons.) */
    BLI_addtail(&region->runtime->uiblocks, &block);
    if (number) {
      ui::button_execute_value(C, region, but, value);
    }
    else {
      ui::button_execute(C, region, but);
    }
    if (undo) {
      ui::button_undo_queue(but);
    }
    BLI_remlink(&region->runtime->uiblocks, &block);
    /* Its postponed functions now, as after an event: the button's function, the block's handle
     * function (the Transform panel's `do_view3d_region_buttons`) and the undo push. */
    ui::button_funcs_after_apply(C);
    ran = true;
  });
  return ran;
}

ReadPanel layout_reader_read_block(const ui::Block &block_ref,
                                   const std::string &id,
                                   const std::string &title,
                                   const bool closed)
{
  ReadPanel out;
  const ui::Block *block = &block_ref;
  std::vector<ReadRow> rows;
  std::string label;            /* A label waiting for the control on its line. */
  const ui::Button *label_but = nullptr;
  auto flush_label = [&]() {
    /* (A label that only says the panel's name again, as many add-ons draw at the top of their
     * box, is the section's title already.) */
    if (!label.empty() && !(rows.empty() && label == title)) {
      rows.push_back({"", "{\"label\": " + json_string(label) + "}", ""});
    }
    label.clear();
    label_but = nullptr;
  };
  auto unread = [&](const std::string &what) {
    out.whole = false;
    if (std::find(out.unread.begin(), out.unread.end(), what) == out.unread.end()) {
      out.unread.push_back(what);
    }
  };

  /* A `template_ID` read as one ID picker row: its browse button, then the template's other
   * buttons on its line (the name, New, Open, unlink) taken into that row. */
  const ui::Button *template_but = nullptr;
  int template_row = -1;
  int64_t but_index = -1;
  int64_t skip_through = -1; /* (editors, 12-09: an icon toggles row's buttons, read already.) */
  for (const std::unique_ptr<ui::Button> &ptr : block->buttons_ptrs) {
    const ui::Button &but = *ptr;
    out.buttons++;
    but_index++;
    if (but_index <= skip_through) {
      continue;
    }
    if (template_but && same_line(*template_but, but) && but.rect.xmin >= template_but->rect.xmin) {
      if (but.optype) {
        const StringRef op = but.optype->idname;
        const char *key = op.endswith("_new") || op.endswith(".new") ? "new" :
                          op.endswith("open")                         ? "open" :
                          op.find("unlink") != StringRef::not_found  ? "unlink" :
                                                                         nullptr;
        if (key && template_row >= 0) {
          std::string &json = rows[size_t(template_row)].json;
          json.insert(json.size() - 1, std::string(", \"") + key + "\": " + json_string(py_idname(but.optype)));
        }
      }
      continue; /* (The name field, the user count, fake user, the unlink X: the picker's own.) */
    }
    template_but = nullptr;
    if (is_id_browse(but)) {
      /* The browse button's argument is Blender's `TemplateID` (`interface_template_id.cc`,
       * private there), which starts with the owner's pointer, then its property: read now,
       * while the block lives, and not kept. */
      PointerRNA owner = *static_cast<const PointerRNA *>(but.func_argN);
      PropertyRNA *owner_prop = *reinterpret_cast<PropertyRNA *const *>(
          static_cast<const char *>(but.func_argN) + sizeof(PointerRNA));
      const std::string data = id_data_path(owner.owner_id);
      const std::optional<std::string> path = (owner.data && owner_prop) ?
                                                  RNA_path_from_ID_to_property(&owner, owner_prop) :
                                                  std::nullopt;
      if (data.empty() || !path || path->empty()) {
        unread("a data-block picker with no path from its data-block");
        flush_label();
        continue;
      }
      std::string text = "-";
      if (label_but && same_line(*label_but, but)) {
        text = label;
        label.clear();
        label_but = nullptr;
      }
      flush_label();
      rows.push_back({data, "{\"id_picker\": " + json_string(*path) + ", \"text\": " + json_string(text) + "}",
                      data + "|" + *path});
      template_but = &but;
      template_row = int(rows.size()) - 1;
      continue;
    }
    switch (but.type) {
      case ui::ButtonType::Sepr:
      case ui::ButtonType::SeprLine:
      case ui::ButtonType::SeprSpacer:
      case ui::ButtonType::Decorator:
      case ui::ButtonType::Roundbox: /* (A box's outline, `layout.box()`: its rows are read.) */
        continue;
      case ui::ButtonType::Label:
        if (but.rnaprop == nullptr) {
          flush_label();
          if (!but.str.empty()) {
            /* (editors, 12-09) A label and only icon toggles on its line: one row. */
            std::string data, key;
            const std::string json = icon_toggles_row(*block, but_index + 1, but, &data, &key, &skip_through);
            if (!json.empty()) {
              rows.push_back({data, json, key});
              continue;
            }
            label = but.str;
            label_but = &but;
          }
          continue;
        }
        break;
      default:
        break;
    }
    /* A property. */
    if (but.rnaprop && but.rnapoin.data) {
      PointerRNA rnapoin = but.rnapoin;
      const PropertyType type = RNA_property_type(but.rnaprop);
      const bool pointer_to_id = type == PROP_POINTER &&
                                 RNA_struct_is_ID(RNA_property_pointer_type(&rnapoin, but.rnaprop));
      if (!(ELEM(type, PROP_BOOLEAN, PROP_INT, PROP_FLOAT, PROP_ENUM, PROP_STRING) || pointer_to_id) ||
          ELEM(but.type, ui::ButtonType::ListBox, ui::ButtonType::ListRow, ui::ButtonType::ColorBand,
               ui::ButtonType::Curve, ui::ButtonType::CurveProfile, ui::ButtonType::HsvCube,
               ui::ButtonType::HsvCircle))
      {
        unread(std::string("a ") + RNA_property_identifier(but.rnaprop) + " control");
        flush_label();
        continue;
      }
      const std::string data = id_data_path(rnapoin.owner_id);
      const std::optional<std::string> path = RNA_path_from_ID_to_property(&rnapoin, but.rnaprop);
      if (data.empty() || !path || path->empty()) {
        unread("a setting with no path from its data-block");
        flush_label();
        continue;
      }
      const bool array = RNA_property_array_check(but.rnaprop);
      /* (A row is one element only for a number or a toggle with its index (below); any other
       * array button, Blender's icon-only lock toggles drawn one per element, is the whole array:
       * its elements are one row.) -=S=- 12-09 */
      const bool one_element = array && but.rnaindex >= 0 &&
                               ELEM(but.type, ui::ButtonType::Num, ui::ButtonType::NumSlider,
                                    ui::ButtonType::Toggle, ui::ButtonType::Checkbox);
      const int index = one_element ? but.rnaindex : -1;
      const std::string key = data + "|" + *path + "|" + std::to_string(index);
      if (!rows.empty() && rows.back().key == key) {
        continue; /* (An expanded enum's other items, a vector's: one row.) */
      }
      /* (An expanded enum's button says its item, not the setting; Blender draws the row of items
       * with no name of its own, so the row has none: "-".) */
      /* (An enum menu's button says its value; its name, when Blender draws one, is a label
       * beside it: `prop(..., text="")` draws the value alone.) -=S=- 12-09 */
      std::string text = ELEM(but.type, ui::ButtonType::Row, ui::ButtonType::Menu) ?
                             std::string("-") :
                             but.str;
      /* (A number button's text ends in Blender's separator, "Pass Index: ".) */
      while (!text.empty() && (text.back() == ' ' || text.back() == ':')) {
        text.pop_back();
      }
      if (label_but && same_line(*label_but, but)) {
        text = label;
        label.clear();
        label_but = nullptr;
      }
      flush_label();
      std::string json = "{\"prop\": " + json_string(*path);
      if (!text.empty()) {
        json += ", \"text\": " + json_string(text);
      }
      /* (`invert_checkbox=True`: shown on while the value is off.) */
      if (ELEM(but.type, ui::ButtonType::CheckboxN, ui::ButtonType::ToggleN, ui::ButtonType::IconToggleN) ||
          (but.drawflag & ui::BUT_CHECKBOX_INVERT))
      {
        json += ", \"invert\": true";
      }
      if (one_element) {
        json += ", \"index\": " + std::to_string(but.rnaindex);
      }
      json += "}";
      rows.push_back({data, json, key});
      continue;
    }
    /* An operator. */
    if (but.optype) {
      bool props_ok = true;
      const std::string props = op_props_json(but.opptr, &props_ok);
      if (!props_ok) {
        unread("an operator setting the engine can't pass");
        flush_label();
        continue;
      }
      flush_label();
      std::string json = "{\"operator\": " + json_string(py_idname(but.optype)) +
                         ", \"props\": " + props;
      const std::string text = but.str.empty() ? "-" : but.str;
      json += ", \"text\": " + json_string(text);
      const std::string icon = reader_icon_name(but.icon);
      if (!icon.empty()) {
        json += ", \"icon\": " + json_string(icon);
      }
      rows.push_back({"", json + "}", "", true, but.rect.ymin, but.rect.ymax});
      continue;
    }
    /* A menu. */
    if (ELEM(but.type, ui::ButtonType::Pulldown, ui::ButtonType::Menu)) {
      if (MenuType *mt = ui::button_menutype_get(&but)) {
        flush_label();
        /* (`menu(..., text="", icon=...)` with a menu of no label: the icon alone, "-".)
         * -=S=- 12-09 */
        std::string text = but.str.empty() ? std::string(mt->label) : but.str;
        const std::string icon = reader_icon_name(but.icon);
        std::string extra;
        if (text.empty() && !icon.empty()) {
          text = "-";
        }
        if (!icon.empty()) {
          extra = ", \"icon\": " + json_string(icon);
        }
        rows.push_back({"",
                        "{\"operator\": \"wm.call_menu\", \"props\": {\"name\": " +
                            json_string(mt->idname) + "}, \"text\": " + json_string(text) +
                            extra + "}",
                        "",
                        true,
                        but.rect.ymin,
                        but.rect.ymax});
        continue;
      }
    }
    /* Not read. */
    flush_label();
    /* -=S=- (interface, 12-09) Blender's own value button: a number or a toggle on a C pointer
     * (`uiDefButF`, `uiDefButBit`), applied by its function and the block's handle function as
     * Blender's click applies it (the 3D view's Transform: Dimensions, the edit modes' Median,
     * Global / Local). Read as a row the host runs through Blender
     * (`blender_button_apply`): the panel, the button's place in it, and how it shows. Its value
     * isn't in the row: the host reads it live (`blender_button_values`). */
    if (but.poin != nullptr && but.rnaprop == nullptr && but.optype == nullptr &&
        !(but.flag & ui::BUT_DISABLED) &&
        ELEM(but.type, ui::ButtonType::Num, ui::ButtonType::NumSlider, ui::ButtonType::Toggle,
             ui::ButtonType::ToggleN, ui::ButtonType::Checkbox, ui::ButtonType::CheckboxN,
             ui::ButtonType::ButToggle))
    {
      const bool number = ELEM(but.type, ui::ButtonType::Num, ui::ButtonType::NumSlider);
      std::string text = but.str;
      while (!text.empty() && (text.back() == ' ' || text.back() == ':')) {
        text.pop_back();
      }
      if (number && label_but && same_line(*label_but, but)) {
        text = label;
        label.clear();
        label_but = nullptr;
      }
      flush_label();
      char buf[512];
      if (number) {
        const float step = but.type == ui::ButtonType::Num ?
                               static_cast<const ui::ButtonNumber &>(but).step_size :
                               static_cast<const ui::ButtonNumberSlider &>(but).step_size;
        const float precision = but.type == ui::ButtonType::Num ?
                                    static_cast<const ui::ButtonNumber &>(but).precision :
                                    static_cast<const ui::ButtonNumberSlider &>(but).precision;
        const int unit = int(but.unit_type) << 16;
        snprintf(buf, sizeof(buf),
                 ", \"number\": true, \"min\": %g, \"max\": %g, \"soft_min\": %g, "
                 "\"soft_max\": %g, \"step\": %g, \"precision\": %d, \"integer\": %s, "
                 "\"slider\": %s, \"unit\": \"%s\"",
                 double(but.hardmin), double(but.hardmax), double(but.softmin),
                 double(but.softmax), double(step), int(precision),
                 ui::button_is_float(&but) ? "false" : "true",
                 but.type == ui::ButtonType::NumSlider ? "true" : "false",
                 unit == PROP_UNIT_LENGTH   ? "length" :
                 unit == PROP_UNIT_ROTATION ? "rotation" :
                                              "");
      }
      else {
        snprintf(buf, sizeof(buf), ", \"toggle\": true");
      }
      rows.push_back({"",
                      "{\"blender_button\": " + std::to_string(but_index) +
                          ", \"panel\": " + json_string(id) + ", \"text\": " +
                          json_string(text) + buf + "}",
                      ""});
      rows.back().ymin = but.rect.ymin;
      rows.back().ymax = but.rect.ymax;
      continue;
    }
    if (ui::button_paneltype_get(const_cast<ui::Button *>(&but))) {
      unread("a popover");
    }
    else if (but.type == ui::ButtonType::ListBox || but.type == ui::ButtonType::ListRow) {
      unread("a list");
    }
    else if (but.func || but.funcN || but.apply_func) {
      unread("a button with a function of its own");
    }
    else {
      const char *name = but.type == ui::ButtonType::Image       ? "an image" :
                         but.type == ui::ButtonType::PreviewTile ? "a preview" :
                         but.type == ui::ButtonType::SearchMenu  ? "a search field" :
                         but.type == ui::ButtonType::Block       ? nullptr :
                         but.type == ui::ButtonType::Tab         ? "a tab" :
                                                                   nullptr;
      if (but.type == ui::ButtonType::Block) {
        Dl_info info = {};
        const char *fn = (but.block_create_func &&
                          dladdr(reinterpret_cast<void *>(but.block_create_func), &info) && info.dli_sname) ?
                             info.dli_sname :
                             "?";
        unread("a block menu (" + but.str + ", " + fn + ")");
      }
      else {
        unread(name ? name : "a control of kind " + std::to_string(int(but.type)));
      }
    }
  }
  flush_label();

  if (rows.empty()) {
    return out;
  }
  /* Operators on one line, one row of buttons (Blender's `row.operator(...)` calls: a preset's
   * menu with its + and -). */
  {
    std::vector<ReadRow> merged;
    std::vector<std::vector<std::string>> buttons;
    for (ReadRow &r : rows) {
      if (r.op && !merged.empty() && merged.back().op) {
        const float mid = 0.5f * (r.ymin + r.ymax);
        if (mid >= merged.back().ymin && mid <= merged.back().ymax) {
          buttons.back().push_back(r.json);
          continue;
        }
      }
      buttons.push_back(r.op ? std::vector<std::string>{r.json} : std::vector<std::string>{});
      merged.push_back(std::move(r));
    }
    for (size_t i = 0; i < merged.size(); i++) {
      if (buttons[i].size() > 1) {
        std::string json = "{\"buttons\": [";
        for (size_t k = 0; k < buttons[i].size(); k++) {
          json += (k ? ", " : "") + buttons[i][k];
        }
        merged[i].json = json + "]}";
      }
    }
    rows = std::move(merged);
  }
  /* Sections by data: the first row's data is the section's; a run of rows of another goes in a
   * sub-section of its own (no header); rows with no data (labels, operators) stay where they
   * are. */
  std::string section_data;
  for (const ReadRow &r : rows) {
    if (!r.data.empty()) {
      section_data = r.data;
      break;
    }
  }
  std::string own_rows, children;
  std::string run_data, run_rows;
  int child_index = 0;
  auto close_run = [&]() {
    if (!run_rows.empty()) {
      children += std::string(children.empty() ? "" : ", ") + "{\"id\": " +
                  json_string(id + "_" + std::to_string(child_index++)) +
                  ", \"hide_header\": true, \"data\": " + json_string(run_data) +
                  ", \"rows\": [" + run_rows + "]}";
    }
    run_rows.clear();
    run_data.clear();
  };
  for (const ReadRow &r : rows) {
    if (r.data.empty() || r.data == section_data) {
      if (!run_rows.empty() && !r.data.empty()) {
        close_run();
      }
      if (!run_rows.empty()) {
        run_rows += ", " + r.json; /* (A label or operator inside another data's run.) */
        continue;
      }
      own_rows += std::string(own_rows.empty() ? "" : ", ") + r.json;
      continue;
    }
    if (r.data != run_data) {
      close_run();
      run_data = r.data;
    }
    run_rows += std::string(run_rows.empty() ? "" : ", ") + r.json;
  }
  close_run();
  std::string json = "{\"id\": " + json_string(id) +
                     ", \"title\": " + json_string(title) +
                     ", \"data\": " + json_string(section_data) + ", \"rows\": [" + own_rows + "]";
  if (!children.empty()) {
    json += ", \"children\": [" + children + "]";
  }
  if (closed) {
    json += ", \"closed\": true";
  }
  out.section_json = json + "}";
  return out;
}

}  // namespace blender::ed::sharit

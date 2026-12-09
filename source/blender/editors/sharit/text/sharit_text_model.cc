/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Text Editor: the Blender side. Blender's Text stays the source of truth; this
 * file reads it for the native view (its lines, a stamp of its content, the syntax runs from
 * Blender's own formatter) and writes the view's edits and selection back through BKE's text
 * functions, as Blender's own text operators do (`text_ops.cc`): a text undo step, the change,
 * the line formats dropped, the notifier, the undo push.
 */

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_text.h"
#include "BKE_text_suggestions.h"
#include "BKE_wm_runtime.hh"

#include "BLI_hash.hh"
#include "BLI_listbase_iterator.hh"

#include "DNA_space_types.h"
#include "DNA_text_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_text.hh"
#include "ED_undo.hh"

#include "MEM_guardedalloc.h"

#include "WM_api.hh"
#include "WM_keymap.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"
#include "wm_event_types.hh"

#include "text_format.hh"
#include "sharit_text_intern.hh"

namespace blender::ed::sharit {

uint64_t text_stamp(const Text &text)
{
  uint64_t h = 1469598103934665603ull;
  int count = 0;
  for (const TextLine &line : text.lines) {
    for (int i = 0; i < line.len; i++) {
      h = (h ^ uint8_t(line.line[i])) * 1099511628211ull;
    }
    h = (h ^ '\n') * 1099511628211ull;
    count++;
  }
  return h ^ uint64_t(count);
}

TextQuickStamp text_quick_stamp(const Text &text)
{
  TextQuickStamp q;
  q.first = text.lines.first();
  q.last = text.lines.last();
  q.cur = text.curl;
  q.sel = text.sell;
  q.cur_col = text.curc;
  q.sel_col = text.selc;
  for (const TextLine &line : text.lines) {
    q.lines++;
    q.bytes += line.len;
  }
  if (text.curl != nullptr) {
    uint64_t h = 1469598103934665603ull;
    for (int i = 0; i < text.curl->len; i++) {
      h = (h ^ uint8_t(text.curl->line[i])) * 1099511628211ull;
    }
    q.cur_hash = h;
  }
  return q;
}

void text_format_missing(SpaceText *st, Text &text, TextSnapshot &r_changed, Vector<int> &r_line_indices)
{
  r_changed.lines.clear();
  r_changed.runs.clear();
  r_line_indices.clear();
  TextFormatType *tft = st ? ED_text_format_get(&text) : nullptr;
  if (tft == nullptr || !st->showsyntax) {
    return;
  }
  int index = 0;
  for (TextLine &line : text.lines) {
    if (line.format == nullptr) {
      tft->format_line(st, &line, false);
      const int local = int(r_changed.lines.size());
      r_line_indices.append(index);
      r_changed.lines.append(std::string(line.line, size_t(line.len)));
      if (line.format != nullptr) {
        int start = 0;
        for (int i = 1; i <= line.len; i++) {
          if (i == line.len || line.format[i] != line.format[start]) {
            r_changed.runs.append({local, start, i - start, line.format[start]});
            start = i;
          }
        }
      }
    }
    index++;
  }
}

TextSelection text_selection(const Text &text)
{
  TextSelection sel;
  int index = 0;
  for (const TextLine &line : text.lines) {
    if (&line == text.curl) {
      sel.cur_line = index;
    }
    if (&line == text.sell) {
      sel.sel_line = index;
    }
    index++;
  }
  sel.cur_col = text.curc;
  sel.sel_col = text.selc;
  return sel;
}

void text_read(SpaceText *st, Text &text, const bool with_syntax, TextSnapshot &r_snapshot)
{
  r_snapshot.lines.clear();
  r_snapshot.runs.clear();
  TextFormatType *tft = (with_syntax && st != nullptr) ? ED_text_format_get(&text) : nullptr;
  int index = 0;
  for (TextLine &line : text.lines) {
    r_snapshot.lines.append(std::string(line.line, size_t(line.len)));
    if (tft != nullptr) {
      /* Blender's own formatter for the line (as `text_draw.cc` asks it while drawing). */
      if (line.format == nullptr) {
        tft->format_line(st, &line, false);
      }
      if (line.format != nullptr) {
        /* One run per stretch of one format character (the format has one per byte). */
        int start = 0;
        for (int i = 1; i <= line.len; i++) {
          if (i == line.len || line.format[i] != line.format[start]) {
            r_snapshot.runs.append({index, start, i - start, line.format[start]});
            start = i;
          }
        }
      }
    }
    index++;
  }
  r_snapshot.stamp = text_stamp(text);
  r_snapshot.selection = text_selection(text);
}

/** Drops every line's format, so Blender's formatter runs again (`text_update_edited`). */
static void formats_drop(Text &text)
{
  for (TextLine &line : text.lines) {
    MEM_SAFE_DELETE(line.format);
  }
}

void text_replace(bContext &C,
                  Text &text,
                  const int line0,
                  const int col0,
                  const int line1,
                  const int col1,
                  const std::string &replacement)
{
  ED_text_undo_push_init(&C);
  txt_sel_set(&text, line0, col0, line1, col1);
  if (txt_has_sel(&text)) {
    txt_delete_selected(&text);
  }
  if (!replacement.empty()) {
    txt_insert_buf(&text, replacement.c_str(), int(replacement.size()));
  }
  formats_drop(text);
  WM_event_add_notifier(&C, NC_TEXT | NA_EDITED, &text);
  ED_undo_push(&C, replacement.empty() ? "Delete" : "Insert");
}

void text_select(bContext &C, Text &text, const int line0, const int col0, const int line1, const int col1)
{
  txt_sel_set(&text, line0, col0, line1, col1);
  WM_event_add_notifier(&C, NC_TEXT | ND_CURSOR, &text);
}

bool text_autocomplete_list(bContext &C,
                            Vector<std::string> &r_names,
                            std::string &r_prefix,
                            bool &r_completed,
                            const char *op_idname)
{
  r_names.clear();
  r_prefix.clear();
  r_completed = false;
  Text *text = CTX_data_edit_text(&C);
  wmOperatorType *ot = WM_operatortype_find(op_idname, false);
  wmOperatorType *ot_list = WM_operatortype_find("TEXT_OT_autocomplete", false);
  if (text == nullptr || text->curl == nullptr || ot == nullptr || ot_list == nullptr) {
    return false;
  }
  const int start = text_find_identifier_start(text->curl->line, text->curc);
  r_prefix.assign(text->curl->line + start, size_t(text->curc - start));
  const TextQuickStamp before = text_quick_stamp(*text);
  /* Blender's operator decides (`text.indent_or_autocomplete` indents, or starts
   * `text.autocomplete`); only its list, when it opened one, is taken over. */
  WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::InvokeDefault, nullptr, nullptr);
  wmWindowManager *wm = CTX_wm_manager(&C);
  bool list_open = false;
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler_base : win.runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        wmEventHandler_Op *handler = reinterpret_cast<wmEventHandler_Op *>(&handler_base);
        list_open |= handler->op && handler->op->type == ot_list;
      }
    }
  }
  if (!list_open) {
    /* Indented, or one suggestion that Blender completed itself (its own undo step). */
    r_completed = !(text_quick_stamp(*text) == before);
    return r_completed;
  }
  for (SuggItem *item = texttool_suggest_first(); item != nullptr; item = item->next) {
    r_names.append(item->name);
    if (item == texttool_suggest_last()) {
      break;
    }
  }
  /* Close Blender's modal list: its own cancel (frees its data, clears the suggestions), then its
   * handler (the native menu is the list now). */
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler_base : win.runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        wmEventHandler_Op *handler = reinterpret_cast<wmEventHandler_Op *>(&handler_base);
        if (handler->op && handler->op->type == ot_list && ot_list->cancel) {
          ot_list->cancel(&C, handler->op);
        }
      }
    }
  }
  WM_operator_handlers_clear(wm, ot_list);
  return !r_names.is_empty();
}

void text_autocomplete_apply(bContext &C, Text &text, const std::string &name)
{
  if (text.curl == nullptr) {
    return;
  }
  const int start = text_find_identifier_start(text.curl->line, text.curc);
  const int typed = text.curc - start;
  if (typed > int(name.size()) || name.compare(0, size_t(typed), text.curl->line + start, size_t(typed)) != 0) {
    return;
  }
  ED_text_undo_push_init(&C);
  const std::string rest = name.substr(size_t(typed));
  txt_insert_buf(&text, rest.c_str(), int(rest.size()));
  MEM_SAFE_DELETE(text.curl->format);
  WM_event_add_notifier(&C, NC_TEXT | NA_EDITED, &text);
  ED_undo_push(&C, "Text Auto Complete");
}

static std::string key_input(const short type)
{
  if (type >= EVT_AKEY && type <= EVT_ZKEY) {
    return std::string(1, char('a' + (type - EVT_AKEY)));
  }
  if (type >= EVT_ZEROKEY && type <= EVT_NINEKEY) {
    return std::string(1, char('0' + (type - EVT_ZEROKEY)));
  }
  if (type >= EVT_F1KEY && type <= EVT_F24KEY) {
    return "F" + std::to_string(1 + type - EVT_F1KEY);
  }
  switch (type) {
    case EVT_TABKEY: return "\t";
    case EVT_RETKEY: return "\r";
    case EVT_SPACEKEY: return " ";
    case EVT_SLASHKEY: return "/";
    case EVT_BACKSLASHKEY: return "\\";
    case EVT_MINUSKEY: return "-";
    case EVT_EQUALKEY: return "=";
    case EVT_LEFTBRACKETKEY: return "[";
    case EVT_RIGHTBRACKETKEY: return "]";
    case EVT_SEMICOLONKEY: return ";";
    case EVT_PERIODKEY: return ".";
    case EVT_COMMAKEY: return ",";
    case EVT_QUOTEKEY: return "'";
    case EVT_ACCENTGRAVEKEY: return "`";
    case EVT_UPARROWKEY: return "UP";
    case EVT_DOWNARROWKEY: return "DOWN";
    case EVT_LEFTARROWKEY: return "LEFT";
    case EVT_RIGHTARROWKEY: return "RIGHT";
    case EVT_HOMEKEY: return "HOME";
    case EVT_ENDKEY: return "END";
    case EVT_PAGEUPKEY: return "PGUP";
    case EVT_PAGEDOWNKEY: return "PGDN";
    case EVT_ESCKEY: return "ESC";
    case EVT_DELKEY: return "DEL";
    default: return "";
  }
}

Vector<TextKeyBinding> text_key_bindings()
{
  Vector<TextKeyBinding> out;
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return out;
  }
  /* What the system's text view does itself, as the master ruled (moving, selecting, the
   * clipboard, typing, the scroll). */
  static const char *system_ops[] = {"TEXT_OT_move", "TEXT_OT_move_select", "TEXT_OT_copy", "TEXT_OT_cut",
                                     "TEXT_OT_paste", "TEXT_OT_select_all", "TEXT_OT_delete",
                                     "TEXT_OT_insert", "TEXT_OT_line_break", "TEXT_OT_cursor_set",
                                     "TEXT_OT_selection_set", "TEXT_OT_scroll", "TEXT_OT_scroll_bar",
                                     "TEXT_OT_overwrite_toggle", "TEXT_OT_select_word"};
  for (const char *name : {"Text", "Text Generic"}) {
    wmKeyMap *km = WM_keymap_find_all(wm, name, SPACE_TEXT, RGN_TYPE_WINDOW);
    if (km == nullptr) {
      continue;
    }
    for (wmKeyMapItem &kmi : km->items) {
      if ((kmi.flag & KMI_INACTIVE) || kmi.val != KM_PRESS || kmi.idname[0] == '\0') {
        continue;
      }
      bool system = false;
      for (const char *op : system_ops) {
        system |= STREQ(op, kmi.idname);
      }
      if (system) {
        continue;
      }
      const bool fkey = kmi.type >= EVT_F1KEY && kmi.type <= EVT_F24KEY;
      /* Tab's `text.indent_or_autocomplete` too, though it has no modifier (the master, 11-25: Blender
       * decides indent or autocomplete; its list is shown natively). */
      const bool tab_op = STREQ(kmi.idname, "TEXT_OT_indent_or_autocomplete");
      if (!fkey && !tab_op && kmi.ctrl != KM_MOD_HELD && kmi.alt != KM_MOD_HELD && kmi.oskey != KM_MOD_HELD) {
        continue;
      }
      const std::string input = key_input(kmi.type);
      if (input.empty()) {
        continue;
      }
      TextKeyBinding b;
      b.input = input;
      b.shift = kmi.shift == KM_MOD_HELD;
      b.ctrl = kmi.ctrl == KM_MOD_HELD;
      b.alt = kmi.alt == KM_MOD_HELD;
      b.oskey = kmi.oskey == KM_MOD_HELD;
      b.idname = kmi.idname;
      b.keymap = name;
      b.item_id = kmi.id;
      out.append(std::move(b));
    }
  }
  return out;
}

bool text_key_run(bContext &C, const std::string &keymap, const int item_id)
{
  wmWindowManager *wm = CTX_wm_manager(&C);
  wmKeyMap *km = WM_keymap_find_all(wm, keymap.c_str(), SPACE_TEXT, RGN_TYPE_WINDOW);
  wmKeyMapItem *kmi = km ? WM_keymap_item_find_id(km, item_id) : nullptr;
  wmOperatorType *ot = kmi ? WM_operatortype_find(kmi->idname, false) : nullptr;
  if (ot == nullptr) {
    return false;
  }
  const wmOperatorStatus status = WM_operator_name_call_ptr(
      &C, ot, wm::OpCallContext::InvokeDefault, kmi->ptr, nullptr);
  return (status & (OPERATOR_FINISHED | OPERATOR_RUNNING_MODAL)) != 0;
}

}  // namespace blender::ed::sharit

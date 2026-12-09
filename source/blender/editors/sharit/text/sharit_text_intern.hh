/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Text Editor: what its files share.
 */

#pragma once

#include <cstdint>
#include <string>

#include "BLI_vector.hh"

namespace blender {
struct SpaceText;
struct Text;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** Blender's cursor and selection: lines counted from 0, columns in bytes (`Text::curc`). */
struct TextSelection {
  int cur_line = 0, cur_col = 0;
  int sel_line = 0, sel_col = 0;
};

/** A stretch of one syntax format on a line: bytes [start, start + len), a `FMT_TYPE_*`. */
struct TextRun {
  int line;
  int start;
  int len;
  char format;
};

/** What the native view shows of a Text at one moment. */
struct TextSnapshot {
  Vector<std::string> lines;
  Vector<TextRun> runs;
  TextSelection selection;
  uint64_t stamp = 0;
};

/** A hash of the Text's content (its lines), to see when something else changed it. */
uint64_t text_stamp(const Text &text);
/** A cheap stamp of the Text, walking its lines but not their bytes: the line count, their
 * lengths' sum, the first, last and current lines, the cursor and selection, and the current
 * line's bytes. Any of Blender's edits changes it (typing moves the cursor or a length, Python's
 * and undo's whole-text changes make new lines), so a draw with nothing changed costs a walk of
 * the line list (a 5,000-line text: microseconds). */
struct TextQuickStamp {
  const void *first = nullptr, *last = nullptr, *cur = nullptr, *sel = nullptr;
  int lines = 0, cur_col = 0, sel_col = 0;
  int64_t bytes = 0;
  uint64_t cur_hash = 0;
  bool operator==(const TextQuickStamp &o) const
  {
    return first == o.first && last == o.last && cur == o.cur && sel == o.sel && lines == o.lines &&
           cur_col == o.cur_col && sel_col == o.sel_col && bytes == o.bytes && cur_hash == o.cur_hash;
  }
};
TextQuickStamp text_quick_stamp(const Text &text);
/** The lines whose format Blender dropped (an edit), formatted again by Blender's formatter: their
 * indices, texts and runs. Empty when none (nothing to restyle). */
void text_format_missing(SpaceText *st, Text &text, TextSnapshot &r_changed, Vector<int> &r_line_indices);
TextSelection text_selection(const Text &text);
/** The Text's lines, Blender's cursor and, with `with_syntax`, the syntax runs from Blender's
 * own formatter for the Text (the formats are made where missing, as Blender's drawing does). */
void text_read(SpaceText *st, Text &text, bool with_syntax, TextSnapshot &r_snapshot);
/** Replaces lines/columns [line0:col0, line1:col1) with `replacement` as Blender's own text
 * operators do: a text undo step, BKE's text functions, the formats dropped, the notifier and
 * the undo push. */
void text_replace(bContext &C,
                  Text &text,
                  int line0,
                  int col0,
                  int line1,
                  int col1,
                  const std::string &replacement);
/** Blender's cursor and selection set (so its operators act on what the view selected). */
void text_select(bContext &C, Text &text, int line0, int col0, int line1, int col1);
/** Blender's autocomplete (`TEXT_OT_autocomplete`) at the cursor: its suggestions, the text
 * already typed of the identifier, and whether Blender completed it itself (one suggestion).
 * The operator's modal list is closed (its own cancel), the list is the native menu's. */
/** Runs Blender's `op_idname` (`TEXT_OT_autocomplete`, or Tab's `TEXT_OT_indent_or_autocomplete`,
 * which decides itself); when it opened Blender's autocomplete list, that list's suggestions are
 * returned and the list closed (shown natively instead). `r_completed`: the text changed without a
 * list (an indent, or one suggestion completed by Blender). */
bool text_autocomplete_list(bContext &C,
                            Vector<std::string> &r_names,
                            std::string &r_prefix,
                            bool &r_completed,
                            const char *op_idname = "TEXT_OT_autocomplete");
/** A key of Blender's Text Editor keymaps ("Text", "Text Generic"), offered to a hardware keyboard
 * while the native text view has focus. `input`: a character, or "UP", "DOWN", "LEFT", "RIGHT",
 * "HOME", "END", "PGUP", "PGDN", "ESC", "DEL", "F1".."F24". */
struct TextKeyBinding {
  std::string input;
  bool shift = false, ctrl = false, alt = false, oskey = false;
  std::string idname;
  std::string keymap;
  int item_id = 0;
};
/** The keymaps' active items with a modifier (Ctrl, Alt or Cmd) or on a function key, except what
 * the system's text view does itself (moving, selecting, copy, cut, paste, typing). */
Vector<TextKeyBinding> text_key_bindings();
/** Runs a binding's operator as Blender's keymap would (its item's properties), in `C`'s region. */
bool text_key_run(bContext &C, const std::string &keymap, int item_id);

/** Completes the identifier at the cursor with `name`, as Blender's `confirm_suggestion` does,
 * with an undo step. */
void text_autocomplete_apply(bContext &C, Text &text, const std::string &name);

}  // namespace blender::ed::sharit

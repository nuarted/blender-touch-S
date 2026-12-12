/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- (12-08): the layout reader, first version. A panel's own drawing (an add-on's Python
 * `draw()`, its sub-panels) read from the block Blender makes of it, as a native panel set's
 * section: the same JSON an add-on's description file holds (`sharit_panel_desc.cc`), so the
 * panel engine builds its rows with everything it has (bindings by name, number fields, enums).
 */

#pragma once

#include <string>
#include <vector>

#include "BLI_function_ref.hh"

namespace blender {
struct ARegion;
struct bContext;
struct PanelType;
}  // namespace blender

namespace blender::ui {
struct Block;
}  // namespace blender::ui

namespace blender::ed::sharit {

struct ReadPanel {
  /** One section of a panel set, as JSON (empty: nothing to show). */
  std::string section_json;
  /** Every button the panel drew has a native row: the panel can be shown natively whole. */
  bool whole = true;
  int buttons = 0;
  /** What could not be read, by kind ("ListBox", "a button with a function of its own"...). */
  std::vector<std::string> unread;
};

/** Reads `pt` (and its sub-panels whose poll passes) as Blender lays it out `width_px` wide, in
 * the context `C` has now (an editor's region: its object, its tab). Nothing is drawn. */
ReadPanel layout_reader_read_panel(bContext *C, PanelType *pt, int width_px);

/** -=S=- (interface, 12-09) Lays `pt` out as #layout_reader_read_panel does (the same buttons in
 * the same order: a #RowKind::BlenderButton's index is a place in it) and runs `fn` on the block
 * before it is freed. False: no panel. */
bool layout_reader_with_panel_block(bContext *C,
                                    PanelType *pt,
                                    int width_px,
                                    FunctionRef<void(ui::Block &block)> fn);

/** `s` as a JSON string, quoted (for sections made next to the reader's). */
std::string layout_reader_json_string(const std::string &s);

/** -=S=- (interface, 12-09) A #RowKind::BlenderButton's state now: its value (a number) and
 * whether it is pressed (a toggle). `found` false: no such button at that place now. */
struct BlenderButtonValue {
  bool found = false;
  bool number = false;
  double value = 0.0;
  bool pushed = false;
};

/** The states of every button of `region`'s panel `panel_idname`, by their place in its block,
 * laid out in the context `C` has now (the caller's: `region`'s). */
std::vector<BlenderButtonValue> layout_reader_button_values(bContext *C,
                                                            ARegion *region,
                                                            const std::string &panel_idname);

/** Runs `region`'s panel's button at `index` as a click on it runs (a number: set to `value`; a
 * toggle: pressed to `value != 0`), its functions and the block's handle function after it, as
 * Blender's handler; with `undo`, the undo step the click would push. In `region`'s context.
 * False: the button isn't there now, or isn't of that kind. */
bool layout_reader_button_apply(bContext *C,
                                ARegion *region,
                                const std::string &panel_idname,
                                int index,
                                bool number,
                                double value,
                                bool undo);

/** -=S=- (12-08): reads a block Blender made already (a popover's, an operator's own popup's) the
 * same way, as a section named `id` with `title`. */
ReadPanel layout_reader_read_block(const ui::Block &block,
                                   const std::string &id,
                                   const std::string &title,
                                   bool closed);

}  // namespace blender::ed::sharit

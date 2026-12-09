/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Spreadsheet: Blender's own cell text. The drawer Blender made for this redraw
 * makes its cells' buttons into a block that is not the region's (never registered in its block
 * list, never drawn) and freed before this returns; their text, icon and alignment are what the
 * native table shows, so every value is formatted by Blender (precision, grouping, units, icons).
 */

#include <algorithm>

#include "BLI_memory_utils.hh"

#include "BKE_context.hh"

#include "UI_interface.hh"

#include "interface_intern.hh"
#include "spreadsheet_draw.hh"

#include "sharit_spreadsheet_intern.hh"

namespace blender::ed::sharit {

using spreadsheet::CellDrawParams;
using spreadsheet::SpreadsheetDrawer;

/* Joins the buttons a cell made (vectors make one per component) into one cell. */
static SpreadsheetCell cell_from_buttons(ui::Block &block, const int64_t first_button)
{
  SpreadsheetCell cell;
  const int64_t count = block.buttons_ptrs.size();
  for (int64_t i = first_button; i < count; i++) {
    const ui::Button &but = *block.buttons_ptrs[i];
    /* Each component as Blender writes it (vectors and colours start theirs with a space). */
    cell.parts.append(but.str);
    const StringRef trimmed = StringRef(but.str).trim();
    if (!trimmed.is_empty()) {
      if (!cell.text.empty()) {
        cell.text += "  ";
      }
      cell.text += trimmed;
    }
    if (cell.icon == ICON_NONE) {
      cell.icon = but.icon;
    }
    if (but.drawflag & ui::BUT_TEXT_RIGHT) {
      cell.align_right = true;
    }
  }
  return cell;
}

void spreadsheet_cells_read(const bContext *C,
                            const SpreadsheetDrawer &drawer,
                            const int first_row,
                            const int row_count,
                            SpreadsheetCells &r_cells)
{
  r_cells = {};
  r_cells.total_rows = drawer.tot_rows;
  r_cells.total_columns = drawer.tot_columns;
  /* Clamped to Blender's filtered row count: a native request made before a geometry or filter
   * change can't index past the data. */
  const int begin = std::clamp(first_row, 0, drawer.tot_rows);
  const int end = std::clamp(begin + std::max(row_count, 0), begin, drawer.tot_rows);
  r_cells.first_row = begin;

  /* No region: block_begin then neither registers the block in a region's list nor draws it. */
  ui::Block *block = ui::block_begin(
      C, CTX_data_scene(C), CTX_wm_window(C), nullptr, "sharit_spreadsheet_cells", ui::EmbossType::None);
  BLI_SCOPED_DEFER([&]() { ui::block_free(C, block); });
  /* block_begin tags a block made without a region as a menu (BLOCK_LOOP, auto_open), and
   * def_but then left-aligns its buttons; cleared, the buttons are made as in Blender's region
   * blocks. Nothing in the drawers or in def_but, but_update_ex, def_but_icon or the tooltip and
   * drawflag setters reads block->region (audited: evil_C is used only for RNA buttons and ID
   * preview icons, neither made here). */
  block->flag &= ~ui::BLOCK_LOOP;
  block->auto_open = false;

  CellDrawParams params;
  params.block = block;
  params.xmin = 0;
  params.ymin = 0;
  params.height = drawer.row_height;

  for (const int column : IndexRange(drawer.tot_columns)) {
    params.width = drawer.column_width(column);
    const int64_t first = block->buttons_ptrs.size();
    drawer.draw_top_row_cell(column, params);
    r_cells.headers.append(cell_from_buttons(*block, first));
    r_cells.widths.append(params.width);
  }
  for (const int row : IndexRange(begin, end - begin)) {
    params.width = drawer.left_column_width;
    int64_t first = block->buttons_ptrs.size();
    drawer.draw_left_column_cell(row, params);
    r_cells.row_labels.append(cell_from_buttons(*block, first).text);
    for (const int column : IndexRange(drawer.tot_columns)) {
      params.width = drawer.column_width(column);
      first = block->buttons_ptrs.size();
      drawer.draw_content_cell(row, column, params);
      r_cells.cells.append(cell_from_buttons(*block, first));
    }
  }
}

}  // namespace blender::ed::sharit

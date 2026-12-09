/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Spreadsheet: what its files share.
 */

#pragma once

#include <string>

#include "BLI_vector.hh"

#include "UI_resources.hh"

namespace blender {
struct bContext;
namespace ed::spreadsheet {
class SpreadsheetDrawer;
}
}  // namespace blender

namespace blender::ed::sharit {

/** One cell as Blender draws it: its text (a vector's components joined), icon, alignment. */
struct SpreadsheetCell {
  /** The buttons' text in order, unchanged (one per vector or colour component). */
  Vector<std::string> parts;
  /** The parts trimmed and joined, for reading aloud and for a narrow column. */
  std::string text;
  int icon = ICON_NONE;
  bool align_right = false;
};

/** Rows [first_row, first_row + row_labels.size()) of Blender's filtered rows, every column. */
struct SpreadsheetCells {
  int total_rows = 0, total_columns = 0, first_row = 0;
  Vector<SpreadsheetCell> headers;
  Vector<int> widths;
  Vector<std::string> row_labels;
  /** Row-major: `cells[(row - first_row) * total_columns + column]`. */
  Vector<SpreadsheetCell> cells;
};

/** Reads Blender's cells for the rows asked (clamped to the drawer's filtered row count) from a
 * block that is never registered in a region nor drawn, freed before returning. */
void spreadsheet_cells_read(const bContext *C,
                            const ed::spreadsheet::SpreadsheetDrawer &drawer,
                            int first_row,
                            int row_count,
                            SpreadsheetCells &r_cells);

}  // namespace blender::ed::sharit

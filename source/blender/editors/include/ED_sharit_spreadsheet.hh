/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Spreadsheet: what Blender's spreadsheet editor calls.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
namespace ed::spreadsheet {
class SpreadsheetDrawer;
}
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native table owns this main region (its switch on, Touch's editor). */
bool spreadsheet_region_native(const bContext *C, ARegion *region);
/** Shows Blender's cells for this redraw natively; false: Blender draws the region itself. */
bool spreadsheet_region_draw(const bContext *C,
                             ARegion *region,
                             const ed::spreadsheet::SpreadsheetDrawer &drawer);
/** After Blender's panels drew the data set region: the native list over it, when on (or its
 * host removed when off). */
void spreadsheet_dataset_native(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

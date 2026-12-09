/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native File Browser and Asset Browser editors: what Blender's file space calls.
 * (The file selector, Blender asking for a file, is `ED_sharit_frame.hh`'s.)
 */

#pragma once

#include "ED_fileselect.hh" /* FileAttributeColumnType. */

namespace blender {
struct ARegion;
struct FileDirEntry;
struct bContext;

/** Blender's own detail column text for a file (`filelist_get_details_column_string` in
 * `file_draw.cc`, exported there for SHARiT under WITH_APPLE_CROSSPLATFORM). */
const char *sharit_file_details_column_string(FileAttributeColumnType column,
                                              FileDirEntry *file,
                                              bool compact,
                                              bool update_stat_strings);
namespace ui {
struct Button;
}
struct SpaceFile;
/** Sets `but`'s drag to the file at `file_index` as Blender's own file drag buttons set it
 * (`file_draw.cc`, exported for SHARiT under WITH_APPLE_CROSSPLATFORM). False for none. */
bool sharit_file_drag_configure(ui::Button *but, const SpaceFile *sfile, int file_index);
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native file view owns this main region (its switch on, Touch's editor); off, a
 * host left from before is removed. */
bool file_region_native(const bContext *C, ARegion *region);
/** Shows Blender's file list for this redraw natively; false: Blender draws the region itself. */
bool file_region_draw(const bContext *C, ARegion *region);
/** After Blender's panels drew the sidebar (tool region): the native places or catalogs over it,
 * when on (or its host removed when off). */
void file_tools_native(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

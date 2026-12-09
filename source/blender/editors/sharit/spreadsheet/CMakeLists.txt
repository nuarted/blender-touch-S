# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native Spreadsheet (Classic Touch): Blender's cells in a native table, the data sets in
# a native list. iOS only. Its own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../interface
  ../../space_spreadsheet
  ../../../makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager
)

set(INC_SYS
)

set(SRC
  sharit_spreadsheet_canvas.mm
  sharit_spreadsheet_cells.cc

  sharit_spreadsheet_intern.hh

  ../../include/ED_sharit_spreadsheet.hh
)

set(LIB
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::dna
  PRIVATE bf::gpu
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::windowmanager
  bf_editor_sharit
  bf_editor_sharit_node
  bf_intern_sharit_kit
)

blender_add_lib(bf_editor_sharit_spreadsheet "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The Spreadsheet's library calls into this one (the hook in `space_spreadsheet.cc`): said here
# (CMP0079) so Blender's `space_spreadsheet/CMakeLists.txt` stays untouched.
target_link_libraries(bf_editor_space_spreadsheet PRIVATE bf_editor_sharit_spreadsheet)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C.
set_source_files_properties(
  sharit_spreadsheet_canvas.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

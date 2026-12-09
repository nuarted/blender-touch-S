# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native Python Console (Classic Touch): a native scrollback and input line over Blender's
# console. iOS only. Its own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../space_console
  ../../../makesrna
  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager
)

set(INC_SYS
)

set(SRC
  sharit_console_canvas.mm

  ../../include/ED_sharit_console.hh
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

blender_add_lib(bf_editor_sharit_console "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")
# RNA_prototypes.hh (generated; the console's line is set through RNA).
add_dependencies(bf_editor_sharit_console bf_rna)

# The Console's library calls into this one (the hook in `space_console.cc`): said here (CMP0079)
# so Blender's `space_info/CMakeLists.txt` stays untouched.
target_link_libraries(bf_editor_space_console PRIVATE bf_editor_sharit_console)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C.
set_source_files_properties(
  sharit_console_canvas.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native File Browser and Asset Browser editors (Classic Touch): Blender's file list in a
# native collection. iOS only. Its own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../interface
  ../../space_file
  ../../asset
  ../../../asset_system
  ../../../blentranslation
  ../../../imbuf
  ../../../makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager

  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
)

set(INC_SYS
)

set(SRC
  sharit_file_browser.mm
  sharit_file_tools.mm

  ../../include/ED_sharit_file_browser.hh
)

set(LIB
  PRIVATE bf::asset_system
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::blentranslation
  PRIVATE bf::dna
  PRIVATE bf::gpu
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::windowmanager
  bf_editor_sharit
  bf_editor_sharit_node
  bf_intern_sharit_kit
)

blender_add_lib(bf_editor_sharit_file_browser "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The file space's library calls into this one (the hook in `space_file.cc`): said here (CMP0079)
# so Blender's `space_file/CMakeLists.txt` stays untouched.
target_link_libraries(bf_editor_space_file PRIVATE bf_editor_sharit_file_browser)

add_dependencies(bf_editor_sharit_file_browser bf_rna)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C.
set_source_files_properties(
  sharit_file_browser.mm sharit_file_tools.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

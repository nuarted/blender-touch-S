# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native Info editor (Classic Touch): the report list as a native list over Blender's
# reports. iOS only. Its own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../space_info
  ../../../makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager
)

set(INC_SYS
)

set(SRC
  sharit_info_canvas.mm

  ../../include/ED_sharit_info.hh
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

blender_add_lib(bf_editor_sharit_info "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The Info editor's library calls into this one (the hook in `space_info.cc`): said here (CMP0079)
# so Blender's `space_info/CMakeLists.txt` stays untouched.
target_link_libraries(bf_editor_space_info PRIVATE bf_editor_sharit_info)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C.
set_source_files_properties(
  sharit_info_canvas.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

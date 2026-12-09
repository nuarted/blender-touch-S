# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native Text Editor (Classic Touch): the text region's native text view over Blender's
# Text. iOS only. Its own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../space_text
  ../../../makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager
)

set(INC_SYS
)

set(SRC
  sharit_text_canvas.mm
  sharit_text_model.cc

  sharit_text_intern.hh
  ../../include/ED_sharit_text.hh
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

blender_add_lib(bf_editor_sharit_text "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The Text Editor's library calls into this one (the hook in `space_text.cc`): said here (CMP0079)
# so Blender's `space_text/CMakeLists.txt` stays untouched, as the node editor's and the Sequencer's.
target_link_libraries(bf_editor_space_text PRIVATE bf_editor_sharit_text)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C.
set_source_files_properties(
  sharit_text_canvas.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

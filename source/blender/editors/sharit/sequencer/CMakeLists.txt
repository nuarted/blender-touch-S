# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native Video Sequencer (Classic Touch): the timeline drawn by the canvas
# host, Blender's own strip drawing in its targets, everything a finger reads native. iOS only. Its
# own library so the files have one owner.

set(INC
  ..
  ../node
  ../../include
  ../../interface
  ../../space_sequencer
  ../../../gpu
  ../../../makesrna
  ../../../sequencer
  ../../../../../intern/sharit_kit
  ../../../windowmanager

  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
)

set(INC_SYS
)

set(SRC
  sharit_seq_canvas.mm
  sharit_seq_descriptions.cc
  sharit_seq_channels.mm
  sharit_seq_preview.cc
  sharit_seq_strips.cc
  sharit_seq_tools.mm

  sharit_seq_intern.hh

  ../../include/ED_sharit_sequencer.hh
)

set(LIB
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::blentranslation
  PRIVATE bf::dna
  PRIVATE bf::gpu
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::sequencer
  PRIVATE bf::windowmanager
  bf_editor_sharit
  # (The label textures are the node canvas's, `text_texture`, until a second editor's use moves
  # them to `editors/sharit`.)
  bf_editor_sharit_node
  bf_intern_sharit_kit
)

blender_add_lib(bf_editor_sharit_sequencer "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The Sequencer's library calls into this one (the hook in `space_sequencer.cc`) and the app links
# what its libraries link: said here (CMP0079) so Blender's `space_sequencer/CMakeLists.txt` stays
# untouched, as the node editor's.
target_link_libraries(bf_editor_space_sequencer PRIVATE bf_editor_sharit_sequencer)

add_dependencies(bf_editor_sharit_sequencer bf_rna)

# ARC for the UIKit files, as the rest of SHARiT's Objective-C (the kit targets iPadOS 26, see
# `intern/sharit_kit/CMakeLists.txt`). (Without it the channels column's row views, kept in their
# instance variables, were freed: S2b's first device check, 2026-11-25.)
set_source_files_properties(
  sharit_seq_canvas.mm sharit_seq_channels.mm sharit_seq_tools.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

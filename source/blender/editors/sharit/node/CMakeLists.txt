# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's native node editors (Classic Touch): the node canvas over Blender's
# node trees. iOS only. Its own library so the files have one owner (SHARiT's panel system owns
# `editors/sharit`).

set(INC
  ..
  ../../include
  ../../interface
  ../../../gpu
  ../../space_node
  ../../../makesrna
  ../../../../../intern/sharit_kit
  ../../../windowmanager

  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
)

set(INC_SYS
)

set(SRC
  sharit_node_bodies.mm
  sharit_node_backdrop_controls.mm
  sharit_node_body.cc
  sharit_node_body_descriptions.cc
  sharit_node_add_sheet.mm
  sharit_node_canvas.mm
  sharit_node_descriptions.cc
  sharit_node_dev.mm
  sharit_node_draw.cc
  sharit_node_extra_info.cc
  sharit_node_gestures.cc
  sharit_node_inspector.mm
  sharit_node_layout.cc
  sharit_node_markdown.mm
  sharit_node_rows_image.mm
  sharit_node_text.mm
  sharit_node_tools.mm
  sharit_node_warnings.cc
  sharit_node_zones.cc

  sharit_node_dev.hh
  sharit_node_intern.hh
  sharit_node_layout.hh

  ../../include/ED_sharit_node.hh
)

set(LIB
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::blentranslation
  PRIVATE bf::dna
  PRIVATE bf::gpu
  PRIVATE bf::imbuf
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::nodes
  PRIVATE bf::windowmanager
  bf_intern_sharit_kit
  bf_editor_sharit
)

blender_add_lib(bf_editor_sharit_node "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# The node editor calls into this library (the hooks in `space_node.cc`), and the app links what
# its libraries link: so the node editor's library links this one. Said here, in this library's own
# folder (CMake allows it for a target of another folder, policy CMP0079), so Blender's
# `space_node/CMakeLists.txt` stays untouched. Without it the app's link doesn't find
# `node_region_native`, `node_region_draw` and `node_descriptions_register` (2026-11-23).
target_link_libraries(bf_editor_space_node PRIVATE bf_editor_sharit_node)

# RNA_prototypes.hh (the node bodies make RNA pointers to nodes).
add_dependencies(bf_editor_sharit_node bf_rna)

# ARC for the UIKit file, as the rest of SHARiT's Objective-C (the kit targets iPadOS 26, see
# `intern/sharit_kit/CMakeLists.txt`).
set_source_files_properties(
  sharit_node_add_sheet.mm sharit_node_backdrop_controls.mm sharit_node_bodies.mm sharit_node_canvas.mm sharit_node_dev.mm
  sharit_node_inspector.mm sharit_node_markdown.mm sharit_node_rows_image.mm sharit_node_text.mm
  sharit_node_tools.mm
  PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

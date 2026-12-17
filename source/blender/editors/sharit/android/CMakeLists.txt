# SPDX-FileCopyrightText: 2026 Blender Authors
#
# SPDX-License-Identifier: GPL-2.0-or-later

# -=S=- Touch on Android: the platform-neutral half of the iPad's touch controls
# (`../sharit_running_tool.cc`) and Android's bridge to the Java controls.

set(INC
  ..
  ../../include
  ../../interface
  ../../../windowmanager
  ../../../makesrna
  ../../../animrig
  ../../../blenfont
  ../../../imbuf
  ../../../python
  ../../../depsgraph
  ../../../modifiers
  ../../../nodes
  ../../../functions
  ../../../gpu
  ../../../blenloader
  ../../../sequencer
  ../../../bmesh
  ../../asset
  ../../../asset_system
  ../../../../../intern/ghost

  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
)

set(INC_SYS
)

set(SRC
  ../sharit_running_tool.cc
  ../sharit_screen_frame.cc
  ../sharit_panel_desc.cc
  ../sharit_panel_bind.cc
  ../sharit_layout_reader.cc
  ../sharit_keys.cc
  ../sharit_panel_builtin.cc
  ../sharit_header_builtin.cc
  ../sharit_tooltab_builtin.cc
  ../sharit_tooltab2_builtin.cc
  ../sharit_props_more_builtin.cc
  ../sharit_props_drafts_builtin.cc
  ../sharit_strip_builtin.cc
  ../sharit_data_builtin.cc
  ${CMAKE_CURRENT_BINARY_DIR}/sharit_door_android.cc
  sharit_android.cc
  sharit_android_panels.cc
  sharit_android_outliner.cc
  sharit_android_popups.cc
  sharit_android_editors.cc
  sharit_android_numpad.cc
  sharit_android_welcome.cc
  sharit_android_shelf.cc
  sharit_android_files.cc
  sharit_android_drag.cc
  sharit_android_view_text.cc
  sharit_android_strip.cc
  sharit_android_channels.cc
  sharit_android_nodes.cc
  sharit_android_gamepad.cc
  sharit_android_axis.cc
  sharit_android_import.cc
  sharit_android_brushpie.cc

  ../../include/ED_sharit_android.hh
  ../../include/ED_sharit_running_tool.hh
)

# The door (running an edit in the right area and region) is plain C++ in a .mm file: compile a
# copy without its UIKit import.
file(READ ${CMAKE_CURRENT_SOURCE_DIR}/../sharit_door.mm _door)
string(REPLACE "#import <UIKit/UIKit.h>" "" _door "${_door}")
file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/sharit_door_android.cc.tmp "${_door}")
configure_file(${CMAKE_CURRENT_BINARY_DIR}/sharit_door_android.cc.tmp
  ${CMAKE_CURRENT_BINARY_DIR}/sharit_door_android.cc COPYONLY)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/../sharit_door.mm)

set(LIB
  PRIVATE bf::animrig
  PRIVATE bf::blenfont
  PRIVATE bf::blenloader
  PRIVATE bf::depsgraph
  PRIVATE bf::imbuf
  PRIVATE bf::gpu
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::blentranslation
  PRIVATE bf::dna
  PRIVATE bf::intern::clog
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::functions
  PRIVATE bf::nodes
  PRIVATE bf::sequencer
  PRIVATE bf::windowmanager
)

blender_add_lib(bf_editor_sharit_android "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")
add_dependencies(bf_editor_sharit_android bf_rna)

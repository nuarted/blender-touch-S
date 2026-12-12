# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's own panel system (decision 15): panel descriptions, the RNA binding and the native
# views built from the control kit. iOS only.

set(INC
  ../include
  ../asset
  ../../asset_system
  ../../windowmanager
  ../../../../intern/ghost
  ../interface
  ../../makesrna
  ../../animrig
  ../../blenfont
  ../../imbuf
  ../../python
  ../space_outliner
  ../../depsgraph
  ../../modifiers

  # RNA_prototypes.hh
  ${CMAKE_BINARY_DIR}/source/blender/makesrna
)

set(INC_SYS
)

set(SRC
  sharit_app_mark.cc
  sharit_addon_sidebar.cc
  sharit_addon_sidebar.hh
  sharit_asset_shelf.mm
  sharit_panel_bind.cc
  sharit_number_pad.mm
  sharit_panel_builtin.cc
  sharit_layout_reader.cc
  sharit_panel_desc.cc
  sharit_outliner.mm
  sharit_sculpt_rail.hh
  sharit_sculpt_rail.mm
  sharit_popups.mm
  sharit_screen_frame.cc
  sharit_touch_layout.mm
  sharit_door.mm
  sharit_keys.cc
  sharit_field_trace.mm
  sharit_panels.mm
  sharit_curve_bind.mm
  sharit_dialogs.mm
  sharit_drag_feedback.mm
  sharit_welcome.mm
  sharit_view_text.mm
  sharit_info_sheet.mm
  sharit_settings_sheet.mm
  sharit_preferences.mm
  sharit_gamepad_status.mm
  sharit_search_list.mm
  sharit_files.mm
  sharit_header.mm
  sharit_header_builtin.cc
  sharit_tooltab_builtin.cc
  sharit_props_more_builtin.cc
  sharit_props_drafts_builtin.cc
  sharit_strip_builtin.cc
  sharit_data_builtin.cc
  sharit_tooltab2_builtin.cc

  sharit_curve_bind.hh
  sharit_door.hh
  sharit_keys.hh
  sharit_field_trace.hh
  sharit_panel_bind.hh
  sharit_internal.hh
  sharit_layout_reader.hh
  sharit_panel_desc.hh
  sharit_outliner_private.hh
  sharit_outliner_row.hh
  sharit_panels_private.hh
  sharit_popups_private.hh
  sharit_touch_layout_private.hh
  ../include/ED_sharit_dev_bench.hh
  ../include/ED_sharit_dialogs.hh
  ../include/ED_sharit_mark.hh
  ../include/ED_sharit_panels.hh
  ../include/ED_sharit_popups.hh
)

# The native canvas host and the Image and Movie Clip editors (Touch), in a block of their own.
list(APPEND SRC sharit_editor_canvas.mm sharit_image_editor.mm sharit_editor_canvas.hh)
list(APPEND SRC sharit_clip_editor.mm)
list(APPEND SRC sharit_action_editor.mm)
list(APPEND SRC sharit_frame_strip.mm)
# The running tool, read from Blender (T3, the input table's running-tool rows).
list(APPEND SRC sharit_running_tool.cc ../include/ED_sharit_running_tool.hh)
list(APPEND SRC sharit_tool_bar.mm)
# Touch: Sculpt Mode's matcap, following the mode's state (the sculpt worker's file).
list(APPEND SRC sharit_sculpt_matcap.cc)
list(APPEND SRC sharit_sculpt_divide.mm)
set_source_files_properties(sharit_sculpt_divide.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")
# The native bar along a pane's top (the drawer's editor, an editor full screen).
list(APPEND SRC sharit_pane_bar.mm sharit_pane_bar.hh)
# The UV overlay reads edit-mode BMesh (`bmesh.hh`).
list(APPEND INC ../../bmesh)
# The SHARiT style's sculpting interface: the Brush panel (the editors worker's file; found by
# the rail by its class name, `sharit_sculpt_rail.hh`).
list(APPEND SRC sharit_sculpt_brush.mm)
set_source_files_properties(sharit_sculpt_brush.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")
# The SHARiT style's sculpting interface: the Objects panel (the editors worker's file; found by
# the rail by its class name).
list(APPEND SRC sharit_sculpt_objects.mm)
set_source_files_properties(sharit_sculpt_objects.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")
set_source_files_properties(sharit_editor_canvas.mm sharit_image_editor.mm sharit_clip_editor.mm sharit_action_editor.mm sharit_frame_strip.mm sharit_pane_bar.mm sharit_tool_bar.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

# SHARiT: Apple Pay donations, only with WITH_SHARIT_APPLE_PAY (`sharit_apple_pay_config.hh`).
if(WITH_SHARIT_APPLE_PAY)
  list(APPEND SRC sharit_apple_pay.mm sharit_apple_pay.hh sharit_apple_pay_config.hh)
  set_source_files_properties(sharit_apple_pay.mm PROPERTIES COMPILE_FLAGS
    "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")
endif()

set(LIB
  PRIVATE bf::animrig
  PRIVATE bf::blenfont
  PRIVATE bf::blenkernel
  PRIVATE bf::blenlib
  PRIVATE bf::blenloader
  PRIVATE bf::blentranslation
  PRIVATE bf::depsgraph
  PRIVATE bf::draw
  PRIVATE bf::dna
  PRIVATE bf::gpu
  PRIVATE bf::imbuf
  PRIVATE bf::intern::clog
  PRIVATE bf::intern::guardedalloc
  PRIVATE bf::nodes
  PRIVATE bf::render
  PRIVATE bf::sequencer
  PRIVATE bf::windowmanager
  bf_intern_sharit_kit
)
if(WITH_SHARIT_APPLE_PAY)
  list(APPEND LIB "-framework PassKit")
endif()

# F6 (on or out): the test bench and the self-tests, in bench builds only (WITH_SHARIT_BENCH,
# the root CMakeLists). The iPad app gets their entry points as no-ops (`sharit_bench_off.mm`).
if(WITH_SHARIT_BENCH OR NOT WITH_APPLE_CROSSPLATFORM)
  list(APPEND SRC
    sharit_bench.mm
    sharit_dev_bench.mm
    sharit_dock_check.mm
    sharit_outliner_check.mm
    sharit_panel_check.mm
    sharit_panels_check.mm
    sharit_popups_check.mm
    sharit_style_check.cc
    sharit_touch_layout_check.mm
    sharit_workspace_check.mm
  )
else()
  list(APPEND SRC
    sharit_bench_off.mm
  )
endif()

blender_add_lib(bf_editor_sharit "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

set_source_files_properties(sharit_door.mm sharit_bench_off.mm sharit_field_trace.mm sharit_asset_shelf.mm sharit_bench.mm sharit_dev_bench.mm sharit_number_pad.mm sharit_panel_check.mm sharit_panels.mm sharit_curve_bind.mm sharit_outliner.mm sharit_popups.mm sharit_touch_layout.mm sharit_workspace_check.mm sharit_dock_check.mm sharit_outliner_check.mm sharit_panels_check.mm sharit_popups_check.mm sharit_touch_layout_check.mm sharit_header.mm sharit_dialogs.mm sharit_welcome.mm sharit_info_sheet.mm sharit_settings_sheet.mm sharit_preferences.mm sharit_gamepad_status.mm sharit_search_list.mm sharit_files.mm sharit_view_text.mm sharit_drag_feedback.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

# RNA_prototypes.hh dna_type_offsets.h
add_dependencies(bf_editor_sharit bf_rna)

# The SHARiT style's sculpting rail (its panels' files add their own lines).
set_source_files_properties(sharit_sculpt_rail.mm PROPERTIES COMPILE_FLAGS
  "-fobjc-arc -Wno-unguarded-availability-new -Wno-unguarded-availability")

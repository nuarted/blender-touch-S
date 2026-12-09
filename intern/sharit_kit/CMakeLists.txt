# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# SHARiT's control kit: a small UIKit library (Objective-C, ARC) with no Blender dependency.
# Its gallery app (gallery/) builds on its own with gallery/build_gallery.sh.

set(INC
  PUBLIC .
)

set(INC_SYS
)

set(SRC
  SKControl.m
  SKGlass.m
  SKHaptics.m
  SKItems.m
  SKModifiers.m
  SKPanel.m
  SKTheme.m

  SKControl.h
  SKGlass.h
  SKHaptics.h
  SKItems.h
  SKModifiers.h
  SKPanel.h
  SKTheme.h
)

# The controls written for the kit (every .m beside the foundation).
file(GLOB SK_CONTROLS RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/SK*.m)
foreach(f ${SK_CONTROLS})
  list(FIND SRC ${f} found)
  if(found EQUAL -1)
    list(APPEND SRC ${f})
  endif()
endforeach()

set(LIB
)

blender_add_lib(bf_intern_sharit_kit "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

# ARC; the kit targets iPadOS 26 (the oldest supported iPad is the M5 iPad Pro), and the app
# checks for it before creating any kit view, so the deployment-target availability errors
# Blender's build turns on don't apply to this library.
target_compile_options(bf_intern_sharit_kit PRIVATE
  -fobjc-arc
  -Wno-unguarded-availability-new
  -Wno-unguarded-availability
)
# UIKit, QuartzCore, GameController and UniformTypeIdentifiers are already in the iOS link flags
# (build_files/cmake/platform/platform_apple.cmake).

add_subdirectory(gallery)

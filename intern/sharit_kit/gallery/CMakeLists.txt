# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

# The kit's gallery screen, inside SHARiT a hidden developer screen
# (`Documents/sharit_gallery_<n>` "on", see `wm_sharit_gallery.mm`). `SKGalleryMain.m` is only
# for the standalone Simulator app (`build_gallery.sh`) and is not built here.

set(INC
  PUBLIC .
)

set(INC_SYS
)

set(SRC
  SKGalleryBasic.m
  SKGalleryDrawn.m
  SKGalleryOverlays.m
  SKGalleryPanels.m
  SKGalleryQuestions.m
  SKGalleryViewController.m
  SKGalleryViewport.mm

  SKGallery.h
  SKGalleryViewport.h
)

set(LIB
  bf_intern_sharit_kit
)

blender_add_lib(bf_intern_sharit_kit_gallery "${SRC}" "${INC}" "${INC_SYS}" "${LIB}")

target_compile_options(bf_intern_sharit_kit_gallery PRIVATE
  -fobjc-arc
  -Wno-unguarded-availability-new
  -Wno-unguarded-availability
)

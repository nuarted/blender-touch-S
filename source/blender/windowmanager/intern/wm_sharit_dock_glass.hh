/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * Classic Touch's glass dock (interface style 1): the dock's editors float over the 3D view as
 * glass. Native regions leave the view visible for their own UIKit glass; regions Blender draws
 * go over a blurred copy of the view.
 */

#pragma once

#if defined(WITH_APPLE_CROSSPLATFORM) || defined(WITH_GHOST_ANDROID)

namespace blender {

struct bScreen;
struct wmWindow;

/**
 * Puts the floating dock's regions on the window (call where they would be blitted, with the
 * window's viewport set). Returns false, having done nothing, unless Classic Touch's frame is on
 * with its dock open: the caller then blits them as before.
 */
bool wm_sharit_dock_glass_draw(wmWindow *win, bScreen *screen);

}  // namespace blender

#endif

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * SHARiT (plan step F4): "the view is moving" also when the view changed since its last frame,
 * not only while the navigation flag is set. A benchmark's scripted orbit, a smooth view
 * transition or any other programmatic view change then draws the sculpt mesh at the coarser
 * level of detail (`draw_sculpt.cc`), and the first frame whose view didn't change is drawn at
 * full quality again: a frame that moved asks for one more redraw.
 *
 * It doesn't touch #DRWContext::is_navigating, so Workbench's anti-aliasing (its TAA samples and
 * resets) is exactly Blender's. Making it navigating there (2026-11-18 morning) left Workbench's
 * accumulated TAA image changed in a later still frame of the screenshot tests.
 *
 * SHARiT's interface, and Touch's Sculpt Mode frames (plan decision 33); everything else keeps
 * Blender's behavior. Off switch: `view_motion_off_`;
 * `view_motion_log_` logs the moved frames to `Documents/view_motion.log`.
 */

#pragma once

#include <cstdint>

namespace blender {
struct RegionView3D;
}

namespace blender::draw {

/**
 * Called once per viewport draw, before the engines: compares the view with the one this
 * region's last frame was drawn with. Returns true if it changed (in SHARiT's interface, and in a
 * Sculpt Mode frame of Touch).
 */
bool sharit_view_motion_frame_begin(const RegionView3D *rv3d);

/** How many viewport draws have begun (#sharit_view_motion_frame_begin, counted whether view
 * motion is on or not): tells one draw from the next. */
uint64_t sharit_viewport_draw_count();

/** The answer #sharit_view_motion_frame_begin gave for the frame being drawn of \a rv3d. */
bool sharit_view_motion_moved(const RegionView3D *rv3d);

}  // namespace blender::draw

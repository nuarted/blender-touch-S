/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT's own frame (plan step F2), the window manager's half (see `wm_sharit_frame.cc`).
 */

#pragma once

#ifdef WITH_APPLE_CROSSPLATFORM

namespace blender {

struct ARegion;
struct bContext;
struct wmWindow;

/**
 * Draw \a win with SHARiT's frame if it applies; false: Blender's path draws it (and the whole
 * window is tagged for redraw after SHARiT frames).
 */
bool wm_sharit_frame_draw_window(bContext *C, wmWindow *win);

/**
 * Bench mode only (`_sharit_frame.bench(True)`): a benchmark's redraw of \a region alone
 * (`wm.redraw_timer` DRAW, Sculpt Bench's method) drawn by SHARiT's frame when \a region is the
 * region the window's frames are drawn for, into the bench texture, so the benchmark times the
 * frame the user sees. False: not bench mode, another region, or refused (Blender's region draw
 * follows; `_sharit_frame.finish()` gives the reason).
 */
bool wm_sharit_frame_bench_draw_region(bContext *C, wmWindow *win, ARegion *region);

/**
 * Whether \a win's last frame was drawn by SHARiT's frame: straight into the drawable, so the
 * GPU context's back buffer (what Blender's front-buffer reads return) holds an older frame.
 * Window reads then draw offscreen (#WM_window_pixels_read), and the file thumbnail's front-buffer
 * read returns nothing.
 */
bool wm_sharit_frame_front_buffer_stale(const wmWindow *win);

/** Tag every region of \a win for redraw (Blender's window image is stale after SHARiT frames). */
void wm_sharit_frame_window_tag_full_redraw(wmWindow *win);

}  // namespace blender

#endif

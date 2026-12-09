/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame (plan step F2): in SHARiT's interface the sculpt view is drawn in one pass
 * straight into the screen's drawable: the sculpt renderer alone, no overlay engine, no
 * intermediate images, no window composite and no final copy. The window manager decides per
 * frame (`windowmanager/intern/wm_sharit_frame.cc`) and hands Blender's path the frame whenever
 * anything this pass doesn't draw is in the view.
 *
 * This is the state the window manager, the draw manager, the engine and the benchmark hook
 * (`_sharit_frame`) share; all of it is main-thread only.
 */

#pragma once

#include <cstdint>

namespace blender {

struct ARegion;
struct Depsgraph;
struct Object;
struct RegionView3D;
struct Scene;
struct View3D;

namespace gpu {
class Texture;
}

namespace draw::sharit_sculpt {
/**
 * The sculpt renderer's decision outside a draw (defined in `sharit_sculpt_engine.cc`): why it
 * wouldn't draw this view, or nullptr. The scene check is the last drawn frame's ("scene not
 * checked yet" when the depsgraph changed since).
 */
const char *engine_refusal_for_view(const Depsgraph *depsgraph,
                                    const Scene *scene,
                                    const Object *obact,
                                    const View3D *v3d,
                                    const RegionView3D *rv3d,
                                    bool compositor);
}  // namespace draw::sharit_sculpt

namespace draw::sharit_frame {

/**
 * The texture the frame in progress renders into (the drawable, or the bench texture), set by
 * the window manager around the region's draw; nullptr: Blender's path.
 */
void target_set(gpu::Texture *target);
gpu::Texture *target_get();

/** The engine rendered the frame into the target (reset by #target_set). */
void drawn_set();
bool drawn_get();
/** Why the engine didn't render into the target (reset by #target_set; nullptr: no reason). */
void engine_refusal_set(const char *reason);
const char *engine_refusal_get();

/**
 * F2 step 5: draws Blender's paint cursors for the frame's region, as Blender's path draws them
 * after the region (`wm_paintcursor_draw`). The window manager sets it for each frame it hands
 * to the sculpt renderer (nullptr after); the renderer calls it inside the frame's pass, after the
 * overlay merge, onto the display values, with immediate-mode drawing flipped in Y
 * (#GPU_matrix_sharit_flip_y_set).
 */
using PaintCursorDrawFn = void (*)();
void paint_cursor_draw_set(PaintCursorDrawFn fn);
PaintCursorDrawFn paint_cursor_draw_get();

/**
 * Called by the renderer before the frame's pass begins (inside the draw, outside any render
 * pass), for work the paint cursor callback must not do inside the pass: the window manager draws
 * the region's text once into a tiny target there, so the font's glyph uploads (a blit, which
 * would end the frame's pass on Metal) happen first. Set and cleared with the paint cursors.
 */
void pre_pass_draw_set(PaintCursorDrawFn fn);
PaintCursorDrawFn pre_pass_draw_get();

/**
 * The region SHARiT's frame draws (set by the window manager around each frame it hands over;
 * nullptr after), and whether drawing for \a region happens inside SHARiT's frame now: its paint
 * cursors then draw in the frame's pass (immediate mode flipped in Y), where the overlay hook's
 * depth attachment (`sharit_frame_overlay.hh`) can be read. Main thread.
 */
void region_set(const ARegion *region);
bool is_drawing(const ARegion *region);

/**
 * The paint cursor's surface falloff reads the mesh's depth in SHARiT's frame (S4, brushes):
 * #depth_wanted_set (true) asks the next frame's mesh to also write its depth to color attachment
 * 2 (window depth 0..1, `gl_FragCoord.z`; 1 where no mesh), readable as `subpass_in` slot 2 by
 * immediate-mode drawing in the paint cursors (#is_drawing). A request is taken by the next
 * frame's sync, so ask on every draw that wants it. #depth_written: the current frame's mesh
 * wrote it. Main thread.
 */
void depth_wanted_set(bool wanted);
/** Takes the request (the sculpt renderer, at sync). */
bool depth_wanted_take();
void depth_written_set(bool written);
bool depth_written();

/** Bench mode (`_sharit_frame.bench`): the frame renders into an offscreen texture instead. */
void bench_set(bool on);
bool bench_get();

/**
 * The sculpt renderer drew a frame (any path) with \a msaa_samples samples (1: no MSAA);
 * #engine_frames_take counts them, #engine_msaa_take gives the most samples since the last call
 * (1 when none used MSAA or no frame was drawn).
 */
void engine_frame_add(int msaa_samples);
int engine_frames_take();
int engine_msaa_take();

/**
 * F3 ("Redraw only what changed"): frames since the last call whose scene wasn't drawn again (the
 * kept image shown as it is), and frames that drew only a rectangle of it (`_sharit_frame.finish`:
 * "kept" and "partial").
 */
void keep_frame_add(bool partial);
int kept_frames_take();
int partial_frames_take();

/**
 * F3: a window frame went to Blender's path (#other_path_frame, the window manager). The kept
 * image is compared with the count it was made at (#other_path_epoch): anything may have changed
 * in between, so the next frame of SHARiT's draws everything.
 */
void other_path_frame();
uint64_t other_path_epoch();

/**
 * The wake frame: input began after a pause (#wake_request, the window manager), so the next frame
 * of SHARiT's whose scene didn't change draws the scene again (#wake_take, the engine; it clears
 * the request). A request not taken within a quarter of a second is dropped. Once per pause: after
 * a request, the next is refused (false) until a frame drew a changed scene (#wake_rearm, the
 * engine), so a resting palm or the Pencil hovering in and out doesn't draw the scene again and
 * again.
 */
bool wake_request();
bool wake_take();
void wake_rearm();

/**
 * Per region, for Blender's readers of the viewport's depth (the gizmo highlight, Transfer Mode's
 * pivot, the NDOF orbit center: brushes' hooks). SHARiT's frame keeps no depth (memoryless), so
 * a region whose latest frame was SHARiT's has a depth texture that wasn't written by it.
 * - #region_frame_drawn: the window manager, after a frame of \a region (SHARiT's or Blender's).
 * - #region_frame_epoch: 0 when SHARiT's frame never drew \a region, else a number that grows
 *   every time it does (not when Blender's path draws it). A reader that redrew the depth itself
 *   keeps the number and redraws again only when it changed.
 * - #region_last_frame_sharit: \a region's latest frame was SHARiT's.
 * Main thread only. A freed region's entry may be found again by a new region at the same address:
 * at worst one depth redraw more, never one less.
 */
void region_frame_drawn(const ARegion *region, bool sharit);
uint64_t region_frame_epoch(const ARegion *region);
bool region_last_frame_sharit(const ARegion *region);

/** Which path drew the last 3D View frame, and why it fell back (`_sharit_frame.finish`). */
void last_frame_set(bool sharit, const char *fallback_reason);
bool last_frame_sharit();
const char *last_frame_reason();

}  // namespace draw::sharit_frame
}  // namespace blender

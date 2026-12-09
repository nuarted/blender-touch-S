/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame (F2 step 5): drawing into the frame from outside the sculpt renderer.
 * Brushes' sculpt cursor (section S, S4: the falloff laid on the surface) uses this.
 *
 * The frame is one render pass straight into the drawable:
 * 1. the mesh and the background (display values);
 * 2. the overlay layer: the floor grid (`sharit_frame_grid.hh`), scene linear, premultiplied;
 * 3. the merge: the layer into the display values, as Blender's display shader merges the
 *    Overlay engine's color texture;
 * 4. this hook's draws, then Blender's paint cursors (`wm_paintcursor_draw`), onto the display
 *    values: where Blender's path draws its paint cursors (the window, display-encoded).
 *
 * What a hook's draws see (step 4):
 * - Color: fragment output 0 is the frame's display values (extended sRGB, RGBA16F), any blend
 *   state (`DRW_STATE_BLEND_ALPHA`, `DRW_STATE_BLEND_MUL`, ...). Outputs 1 and 2 are masked off.
 *   \a samples samples (1, or 4 on still frames: MSAA).
 * - Depth: the mesh's and the grid's, in tile memory: depth test it (it can't be sampled). For
 *   values, set `info.wants_depth`: the mesh then also writes its depth (the depth attachment's
 *   value, window depth 0..1, `gl_FragCoord.z`) to color attachment 2 (R32F; 1 where the mesh
 *   didn't draw), read in the shader with `[[subpass_input(2, sampler2D)]] float`.
 * - View: \a view, the frame's view with Y flipped to the drawable's rows (top to bottom), so the
 *   winding turns around (cull the other side, if culling). Viewport size: \a target_size pixels.
 * - When: the hook runs at the frame's sync, main thread, once per frame SHARiT's frame draws;
 *   its pass is submitted inside the frame's render pass.
 */

#pragma once

#include "BLI_math_vector_types.hh"

#include "draw_pass.hh"

namespace blender {

struct ARegion;
struct Depsgraph;
struct Object;
struct RegionView3D;
struct Scene;
struct View3D;

namespace draw {
class View;
}

namespace draw::sharit_frame {

struct OverlayInfo {
  const Depsgraph *depsgraph = nullptr;
  const Scene *scene = nullptr;
  const View3D *v3d = nullptr;
  const ARegion *region = nullptr;
  const RegionView3D *rv3d = nullptr;
  /** The active object (in Sculpt Mode). */
  const Object *obact = nullptr;
  /** The frame's size in pixels (the drawable's). */
  float2 target_size = float2(0.0f);
  /** 1, or 4 on still frames (MSAA). */
  int samples = 1;
  /** The view \a ps is submitted with (see above). */
  const View *view = nullptr;
  /**
   * Set by the hook: the mesh's depth goes to color attachment 2 this frame, for the hook's draws
   * or for immediate-mode drawing in step 4 (the paint cursors, #is_drawing); also when the hook
   * records nothing and returns false.
   */
  bool wants_depth = false;
};

/**
 * Records draws for step 4 into \a ps (already initialized: set shaders, state and resources,
 * then draw). Returns whether it recorded any draw.
 */
using OverlayDrawFn = bool (*)(PassSimple &ps, OverlayInfo &info);

/** Sets the hook (nullptr: none). Main thread. */
void overlay_draw_set(OverlayDrawFn fn);
OverlayDrawFn overlay_draw_get();

}  // namespace draw::sharit_frame
}  // namespace blender

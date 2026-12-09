/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame (F2 step 5): the floor grid and axes in the frame's overlay layer, drawn by
 * S4b's smooth grid shader (`overlay_grid_next_smooth`, the one the sculpt renderer's frames on
 * Blender's path use) with the Overlay engine's grid data (`overlay::Grid`) and the theme values
 * that shader reads. The frame's merge then composites the layer as the display shader does.
 */

#pragma once

#include <cstdint>

#include "draw_pass.hh"

namespace blender {

struct ARegion;
struct View3D;
struct Depsgraph;
struct RegionView3D;
struct Scene;

namespace draw::sharit_frame {

class FrameGrid {
  struct Impl;
  Impl *impl_;

 public:
  FrameGrid();
  ~FrameGrid();

  /**
   * Records the grid into \a ps (drawn into the frame's overlay layer, with the frame's view)
   * with \a shader (`overlay_grid_sharit_frame`); nothing when the overlays, the floor and the
   * axes are all off. False: nothing to draw. \a target_size is the frame's size in pixels.
   */
  bool sync(PassSimple &ps,
            gpu::Shader *shader,
            const Depsgraph *depsgraph,
            const Scene *scene,
            const View3D *v3d,
            const ARegion *region,
            const RegionView3D *rv3d,
            const float2 &target_size);

  /**
   * F3: a hash of everything the last #sync that returned true gave the grid's shader (its data,
   * the theme values, the flags): another value means the grid may look different.
   */
  uint64_t state_hash() const;
};

}  // namespace draw::sharit_frame
}  // namespace blender

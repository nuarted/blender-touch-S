/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame, F3 ("Redraw only what changed"): what part of the frame has to be drawn
 * again since the frame before. Sculpting's damage (`BKE_sharit_damage.hh`, object space) is
 * taken once per frame and projected with the frame's view; anything the frame itself sees change
 * (the view, the frame's size, a setting, another object, the tree) makes the whole frame damaged.
 *
 * The sculpt renderer plans each frame of SHARiT's with it (`sharit_sculpt_engine.cc`,
 * `frame_plan`): the whole scene again, a rectangle of it, or nothing but the kept image.
 * `sharit_frame_damage_log_` "on" logs each frame's damage and plan to
 * `Documents/sharit_damage.log`.
 */

#pragma once

#include <cstdint>
#include <optional>

#include "BLI_bounds_types.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_math_vector_types.hh"
#include "DNA_vec_types.h"

namespace blender {

struct Object;

namespace draw::sharit_frame {

/** Why the whole frame is damaged. */
enum class FullReason {
  None,
  FirstFrame,
  Size,
  View,
  Settings,
  Object,
  Tree,
  DrawData,
  Sculpt,
  BehindEye,
};

struct FrameDamage {
  /** Draw the whole frame. */
  bool full = true;
  FullReason reason = FullReason::FirstFrame;
  /** Why the whole frame (static text), for the log. */
  const char *full_reason = "first frame";
  /** Nothing changed (not #full, #rect empty). */
  bool none = false;
  /** Frame pixels (top-left origin, the drawable's rows), inclusive min, exclusive max. */
  rcti rect = {0, 0, 0, 0};
};

class DamageTracker {
  float4x4 persmat_ = float4x4::identity();
  int2 size_ = int2(0);
  uint64_t settings_ = 0;
  const void *object_ = nullptr;
  const void *tree_ = nullptr;
  int64_t tree_nodes_ = -1;
  uint64_t draw_cache_ = 0;
  bool valid_ = false;

 public:
  /**
   * The damage of this frame, and the state it is compared against next frame. \a ob_orig is the
   * sculpted object (original), \a object_to_world its evaluated matrix, \a persmat the frame's
   * view-projection (not flipped), \a size the frame in pixels, \a settings anything else that
   * changes the picture (a hash the caller makes: shading, overlays, the other objects, ...).
   * \a draw_cache, \a draw_all and \a draw_bounds are what the tree's draw data says changed
   * besides moved positions (`draw::pbvh::SharitChanges`: masks, face sets, visibility, ...);
   * \a draw_positions: positions were tagged, which without a box from sculpting's damage means
   * the whole frame (a move nobody bounded).
   * Main thread.
   */
  FrameDamage update(const Object &ob_orig,
                     const float4x4 &object_to_world,
                     const float4x4 &persmat,
                     const int2 &size,
                     uint64_t settings,
                     uint64_t draw_cache,
                     bool draw_all,
                     bool draw_positions,
                     const std::optional<Bounds<float3>> &draw_bounds);

  /** The next frame is full (a frame of Blender's path came between, say). */
  void invalidate()
  {
    valid_ = false;
  }
};

/** Whether the damage log is on (development switch). */
bool damage_log_enabled();
/** One line for \a damage to `Documents/sharit_damage.log`, and what the frame does (\a plan). */
void damage_log(const FrameDamage &damage, const int2 &size, const char *plan);

}  // namespace draw::sharit_frame
}  // namespace blender

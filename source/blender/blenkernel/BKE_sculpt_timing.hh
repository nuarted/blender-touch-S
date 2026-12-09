/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup bke
 *
 * SHARiT: time spent in the stages of sculpting (GPU sculpting plan, phase 0), for benchmarks.
 * Off unless a script sets `bpy.app.debug_value` to #SCULPT_TIMING_ON; setting it to
 * #SCULPT_TIMING_REPORT writes the totals since then to `Documents/sculpt_timing.log` on the next
 * main loop tick, and starts counting again.
 */

#include "BKE_global.hh"
#include "BLI_time.hh"

namespace blender::bke::sculpt_timing {

constexpr int SCULPT_TIMING_ON = 7311;
constexpr int SCULPT_TIMING_REPORT = 7312;

enum Stage {
  Brush = 0,
  Undo,
  Normals,
  Bounds,
  DrawUpload,
  GpuSelect,
  GpuKernel,
  GpuBounds,
  AreaNormalCenter,
  /* Parts of #Normals (multires): the GPU's tiles, the CPU's per-face work, the stitching of
   * faces' boundaries and corners, whole faces. */
  NormalsGpu,
  NormalsTiles,
  NormalsStitch,
  NormalsFull,
  /* A dab's CPU parts: the node search (#calc_brush_node_mask), the stroke's raycast for each
   * step's location, the GPU area sample's setup (sources and tiles). */
  NodeSearch,
  Raycast,
  AreaSetup,
  StageCount
};

struct Totals {
  double seconds[StageCount] = {};
  int64_t dabs = 0;
  int64_t nodes = 0;
  /** Dabs whose brush ran on the GPU (GPU sculpting). */
  int64_t gpu_dabs = 0;
  /** Multires normal updates (#Normals). */
  int64_t normal_updates = 0;
  /** Multires GPU work (`sculpt_gpu.mm`): the GPU's own execution time of the submitted command
   * buffers (Metal's GPU start and end times) and how many were submitted (each one a round
   * trip the CPU waits for). */
  double gpu_exec_seconds = 0.0;
  int64_t gpu_calls = 0;
  /** Of those: the CPU's wait from commit to seeing the work done, the time from commit until the
   * GPU started it, and from the GPU's end until the CPU saw it. */
  double gpu_wait_seconds = 0.0;
  /** -=S=-: waits for a frame still being drawn from the sculpt arrays before a step writes them
   * (#bke::pbvh::direct_draw_wait): how many waited, and for how long. */
  int64_t direct_waits = 0;
  double direct_wait_seconds = 0.0;
  double gpu_start_latency_seconds = 0.0;
  double gpu_end_latency_seconds = 0.0;
  /** Time the GPU sat idle between one sculpt submission's end and the next one's start, within
   * a stroke, and how many such gaps. */
  double gpu_gap_seconds = 0.0;
  int64_t gpu_gaps = 0;
  /** Dabs committed to the queue without waiting (#gpu_sculpt::grids_queue_wanted). */
  int64_t gpu_queued = 0;
  /** Stroke location raycasts done on the GPU (#gpu_sculpt::grids_raycast). */
  int64_t gpu_rays = 0;
  /** Nodes whose tile bounds were copied to the GPU (the queue and the GPU ray). */
  int64_t gpu_bounds_synced = 0;
  /** The multires GPU area sample (#gpu_sculpt::grids_area_sums): its GPU execution and the CPU's
   * wait for it (also in #gpu_exec_seconds and #gpu_wait_seconds), and the CPU's sum of its
   * tiles. */
  double area_exec_seconds = 0.0;
  double area_wait_seconds = 0.0;
  double area_reduce_seconds = 0.0;
  /** Multires mesh and mask filter steps made on the GPU (`sculpt_gpu.mm`'s `grids_filter_*` and
   * `grids_mask_*` steps; Mask Contrast's fused iterations count as one). */
  int64_t gpu_filter_steps = 0;
};
extern Totals g_totals;

inline bool enabled()
{
  return G.debug_value == SCULPT_TIMING_ON;
}

/** Adds the time until the end of the scope to a stage. */
struct Scope {
  Stage stage;
  double start;
  explicit Scope(const Stage stage) : stage(stage), start(enabled() ? BLI_time_now_seconds() : 0.0)
  {
  }
  ~Scope()
  {
    if (start != 0.0) {
      g_totals.seconds[stage] += BLI_time_now_seconds() - start;
    }
  }
};

/** Called each main loop tick: writes and resets the totals when a report was asked for. */
void report_if_requested();

}  // namespace blender::bke::sculpt_timing

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: the Pose brush on the GPU, the part both paths share (brushes owns this file; the
 * multires path is brushes', the dense-mesh path dense's).
 *
 * Per dab every vertex of the stroke's nodes moves to its original position plus the IK chain's
 * translation (`sculpt_pose.cc`, #calc_segment_translations and its callers): for each segment in
 * order, the original position through that segment's `pivot_mat * trans_mat * pivot_mat_inv` for
 * the vertex's symmetry area, minus the original position, times the segment's weight at the
 * vertex, summed from zero; times the vertex's factor (hidden 0, else 1 - mask, times
 * auto-masking); then, as #reset_translations_to_original and #apply_translations do,
 * `position += translation - (position - original)`.
 *
 * #PoseGpuSegments is the per-dab data (built once a dab from the chain, a few KB);
 * #POSE_GPU_MSL is the Metal source of the per-vertex translation, for both paths' kernel
 * sources. Both reproduce the CPU's float operations in order (with `fp contract(off)`), so the
 * results are bit for bit the CPU's.
 */

#pragma once

#ifdef WITH_APPLE_CROSSPLATFORM

#  include "BLI_vector.hh"

namespace blender::ed::sculpt_paint::pose {
struct IKChain;
}

namespace blender::ed::sculpt_paint::gpu_sculpt {

/** The most segments a GPU dab takes (their weights are bound one buffer each); more: the CPU. */
constexpr int POSE_GPU_MAX_SEGMENTS = 8;

/**
 * Per dab, for each segment in order: the 8 symmetry areas' matrices, each the three of
 * #pose::IKChainSegment (`pivot_mat_inv`, `trans_mat`, `pivot_mat`) as 16 floats column-major
 * (#float4x4's memory). `matrices[(segment * 8 + area) * 48 + which * 16 + i]`, `which`: 0
 * `pivot_mat_inv`, 1 `trans_mat`, 2 `pivot_mat`. The weights stay where the chain keeps them
 * (`segment.weights`, by the PBVH's vertex index): each path binds them itself.
 */
struct PoseGpuSegments {
  int segments_num = 0;
  Vector<float> matrices;
};

/** The chain's matrices for this dab. False when it has more than #POSE_GPU_MAX_SEGMENTS
 * segments or none. */
bool pose_gpu_segments_fill(const pose::IKChain &chain, PoseGpuSegments &r_segments);

/**
 * Metal source: `pose_translation(matrices, segments_num, orig, weights)` returns the vertex's
 * summed segment translation (before its factor). `weights[k]` is segment k's weight at the
 * vertex (the caller reads them from its buffers). Needs `#pragma METAL fp contract(off)` in the
 * kernel source, as the CPU build's `-ffp-contract=off`.
 */
extern const char *const POSE_GPU_MSL;

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

#endif /* WITH_APPLE_CROSSPLATFORM */

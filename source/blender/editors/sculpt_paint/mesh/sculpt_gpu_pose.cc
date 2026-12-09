/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: the Pose brush on the GPU, the shared part (see `sculpt_gpu_pose.hh`).
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include "sculpt_gpu_pose.hh"
#  include "sculpt_pose.hh"

namespace blender::ed::sculpt_paint::gpu_sculpt {

bool pose_gpu_segments_fill(const pose::IKChain &chain, PoseGpuSegments &r_segments)
{
  const int segments_num = int(chain.segments.size());
  if (segments_num == 0 || segments_num > POSE_GPU_MAX_SEGMENTS) {
    return false;
  }
  r_segments.segments_num = segments_num;
  r_segments.matrices.resize(int64_t(segments_num) * PAINT_SYMM_AREAS * 48);
  float *dst = r_segments.matrices.data();
  for (const pose::IKChainSegment &segment : chain.segments) {
    for (int area = 0; area < PAINT_SYMM_AREAS; area++) {
      for (const float4x4 *mat :
           {&segment.pivot_mat_inv[area], &segment.trans_mat[area], &segment.pivot_mat[area]})
      {
        const float *src = mat->base_ptr();
        for (int i = 0; i < 16; i++) {
          *dst++ = src[i];
        }
      }
    }
  }
  return true;
}

/* As #math::transform_point: the 3x3 part times the point (columns accumulated from zero, x then
 * y then z, as #MatBase's `operator*`), plus the location. Then #calc_segment_translations and
 * #add_arrays: each segment's (transformed - original) times its weight, added in order. The
 * symmetry area as #get_vertex_symm_area (X 1, Y 2, Z 4, from the original position). */
const char *const POSE_GPU_MSL = R"MSL(
static float3 pose_transform_point(constant float *m, const float3 p)
{
  float3 r = float3(0.0f);
  r += p.x * float3(m[0], m[1], m[2]);
  r += p.y * float3(m[4], m[5], m[6]);
  r += p.z * float3(m[8], m[9], m[10]);
  return r + float3(m[12], m[13], m[14]);
}

static float3 pose_translation(constant float *matrices, const int segments_num, const float3 orig,
                               thread const float *weights)
{
  int area = 0;
  if (orig.x < 0.0f) {
    area |= 1;
  }
  if (orig.y < 0.0f) {
    area |= 2;
  }
  if (orig.z < 0.0f) {
    area |= 4;
  }
  float3 translation = float3(0.0f);
  for (int k = 0; k < segments_num; k++) {
    constant float *m = matrices + (k * 8 + area) * 48;
    float3 position = orig;
    position = pose_transform_point(m, position);
    position = pose_transform_point(m + 16, position);
    position = pose_transform_point(m + 32, position);
    const float3 segment_translation = (position - orig) * weights[k];
    translation += segment_translation;
  }
  return translation;
}
)MSL";

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

#endif /* WITH_APPLE_CROSSPLATFORM */
